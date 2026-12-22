///|
/// Table mutability/definition state for full TOML 1.0 hierarchy validation.
priv enum TomlTableOrigin {
  ImplicitSuper
  DottedInScope(Int32)
  ExplicitHeader(Int32)
  InlineSealed
}

///|
priv enum TomlNode {
  Scalar(ConfigValue)
  StaticArray(Array[TomlNode])
  Table(entries~ : Array[(String, TomlNode)], mut origin~ : TomlTableOrigin)
  ArrayOfTables(Array[TomlNode])
}

///|
priv struct TomlCursor {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut line : Int32
}

///|
fn TomlCursor::new(source : String) -> TomlCursor {
  let chars : Array[Char] = Array(capacity=source.length())
  for ch in source {
    chars.push(ch)
  }
  { chars, len: chars.length(), pos: 0, line: 1, }
}

///|
fn TomlCursor::is_eof(self : TomlCursor) -> Bool {
  self.pos >= self.len
}

///|
fn TomlCursor::peek(self : TomlCursor, delta~ : Int32 = 0) -> Char? {
  let idx = self.pos + delta
  if idx >= 0 && idx < self.len {
    Some(self.chars[idx])
  } else {
    None
  }
}

///|
fn TomlCursor::advance(self : TomlCursor, count~ : Int32 = 1) -> Unit {
  for _k = 0; _k < count; _k = _k + 1 {
    if self.pos < self.len {
      if self.chars[self.pos] == '\n' {
        self.line += 1
      }
      self.pos += 1
    }
  }
}

///|
fn TomlCursor::skip_hspace(self : TomlCursor) -> Unit {
  while !self.is_eof() {
    match self.peek() {
      Some(' ') | Some('\t') => self.advance()
      _ => break
    }
  }
}

///|
fn toml_invalid_control(ch : Char) -> Bool {
  let code = ch.to_int()
  (code < 32 && ch != '\t' && ch != '\n') || code == 127
}

///|
fn TomlCursor::skip_ws_and_comments(self : TomlCursor) -> Result[Unit, String] {
  while !self.is_eof() {
    match self.peek() {
      Some(' ') | Some('\t') | Some('\n') => self.advance()
      Some('\r') =>
        if self.peek(delta=1) == Some('\n') {
          self.advance(count=2)
        } else {
          return Err("Bare CR is not allowed in TOML 1.0 (line \{self.line})")
        }
      Some('#') => {
        self.advance()
        while !self.is_eof() {
          match self.peek() {
            Some('\n') => {
              self.advance()
              break
            }
            Some('\r') =>
              if self.peek(delta=1) == Some('\n') {
                self.advance(count=2)
                break
              } else {
                return Err(
                  "Bare CR in TOML comment is invalid (line \{self.line})",
                )
              }
            Some(c) => {
              if toml_invalid_control(c) {
                return Err(
                  "Control character in TOML comment (line \{self.line})",
                )
              }
              self.advance()
            }
            None => break
          }
        }
      }
      _ => break
    }
  }
  Ok(())
}

///|
fn TomlCursor::expect_eol_or_eof(self : TomlCursor) -> Result[Unit, String] {
  self.skip_hspace()
  if self.is_eof() {
    return Ok(())
  }
  match self.peek() {
    Some('#') => self.skip_ws_and_comments()
    Some('\n') => {
      self.advance()
      Ok(())
    }
    Some('\r') =>
      if self.peek(delta=1) == Some('\n') {
        self.advance(count=2)
        Ok(())
      } else {
        Err("Bare CR at end of line (line \{self.line})")
      }
    Some(ch) =>
      Err(
        "Unexpected trailing character '\{ch}' after TOML statement (line \{self.line})",
      )
    None => Ok(())
  }
}

///|
fn is_toml_bare_key_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '_' ||
  ch == '-'
}

///|
fn hex_val(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 'a'.to_int() + 10)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn parse_toml_unicode_escape(
  cur : TomlCursor,
  digits : Int32,
) -> Result[Char, String] {
  let mut code = 0
  for _i = 0; _i < digits; _i = _i + 1 {
    match cur.peek() {
      Some(c) =>
        match hex_val(c) {
          Some(v) => {
            code = (code << 4) | v
            cur.advance()
          }
          None =>
            return Err(
              "Invalid hex digit in TOML unicode escape (line \{cur.line})",
            )
        }
      None =>
        return Err("Unexpected EOF in TOML unicode escape (line \{cur.line})")
    }
  }
  if (code >= 0xD800 && code <= 0xDFFF) || code > 0x10FFFF {
    return Err("Invalid Unicode scalar value in TOML escape (line \{cur.line})")
  }
  match code.to_char() {
    Some(ch) => Ok(ch)
    None => Err("Invalid Unicode scalar in TOML escape (line \{cur.line})")
  }
}

///|
fn parse_toml_basic_string(
  cur : TomlCursor,
  multiline~ : Bool,
) -> Result[String, String] {
  let buf = StringBuilder()
  if multiline {
    cur.advance(count=3)
    // Immediate newline after opening `"""` is trimmed per TOML 1.0
    if cur.peek() == Some('\n') {
      cur.advance()
    } else if cur.peek() == Some('\r') && cur.peek(delta=1) == Some('\n') {
      cur.advance(count=2)
    }
    while !cur.is_eof() {
      if cur.peek() == Some('"') &&
        cur.peek(delta=1) == Some('"') &&
        cur.peek(delta=2) == Some('"') {
        cur.advance(count=3)
        // Up to 2 extra quotes allowed (`""""` or `"""""`)
        let mut extra = 0
        while extra < 2 && cur.peek() == Some('"') {
          buf.write_char('"')
          cur.advance()
          extra += 1
        }
        if cur.peek() == Some('"') {
          return Err(
            "Too many consecutive quotes closing TOML multiline string (line \{cur.line})",
          )
        }
        return Ok(buf.to_string())
      }
      let ch = cur.peek().unwrap()
      if ch == '\\' {
        cur.advance()
        // Horizontal space is permitted only when followed by a line break.
        let escape_start = cur.pos
        cur.skip_hspace()
        if cur.peek() == Some('\n') ||
          (cur.peek() == Some('\r') && cur.peek(delta=1) == Some('\n')) {
          while !cur.is_eof() {
            match cur.peek() {
              Some(' ') | Some('\t') | Some('\n') => cur.advance()
              Some('\r') =>
                if cur.peek(delta=1) == Some('\n') {
                  cur.advance(count=2)
                } else {
                  return Err("Bare CR in multiline string (line \{cur.line})")
                }
              _ => break
            }
          }
          continue
        }
        if cur.pos != escape_start {
          return Err(
            "Whitespace in TOML escape without a line break (line \{cur.line})",
          )
        }
        match parse_toml_escape_char(cur) {
          Ok(ec) => buf.write_char(ec)
          Err(e) => return Err(e)
        }
      } else if ch == '\r' {
        if cur.peek(delta=1) == Some('\n') {
          buf.write_char('\n')
          cur.advance(count=2)
        } else {
          return Err("Bare CR in TOML multiline string (line \{cur.line})")
        }
      } else {
        if toml_invalid_control(ch) {
          return Err(
            "Unescaped control character in TOML multiline string (line \{cur.line})",
          )
        }
        buf.write_char(ch)
        cur.advance()
      }
    }
    Err("Unclosed TOML multiline basic string (line \{cur.line})")
  } else {
    cur.advance() // '"'
    while !cur.is_eof() {
      let ch = cur.peek().unwrap()
      if ch == '"' {
        cur.advance()
        return Ok(buf.to_string())
      }
      if ch == '\n' || ch == '\r' {
        return Err("Unclosed single-line TOML basic string (line \{cur.line})")
      }
      if ch == '\\' {
        cur.advance()
        match parse_toml_escape_char(cur) {
          Ok(ec) => buf.write_char(ec)
          Err(e) => return Err(e)
        }
      } else {
        if toml_invalid_control(ch) {
          return Err(
            "Unescaped control character in TOML basic string (line \{cur.line})",
          )
        }
        buf.write_char(ch)
        cur.advance()
      }
    }
    Err("Unclosed TOML basic string at EOF (line \{cur.line})")
  }
}

///|
fn parse_toml_escape_char(cur : TomlCursor) -> Result[Char, String] {
  match cur.peek() {
    Some('b') => {
      cur.advance()
      Ok('\u{08}')
    }
    Some('t') => {
      cur.advance()
      Ok('\t')
    }
    Some('n') => {
      cur.advance()
      Ok('\n')
    }
    Some('f') => {
      cur.advance()
      Ok('\u{0c}')
    }
    Some('r') => {
      cur.advance()
      Ok('\r')
    }
    Some('"') => {
      cur.advance()
      Ok('"')
    }
    Some('\\') => {
      cur.advance()
      Ok('\\')
    }
    Some('u') => {
      cur.advance()
      parse_toml_unicode_escape(cur, 4)
    }
    Some('U') => {
      cur.advance()
      parse_toml_unicode_escape(cur, 8)
    }
    Some(c) =>
      Err("Invalid escape '\\\{c}' in TOML basic string (line \{cur.line})")
    None => Err("Unexpected EOF after '\\' in TOML string (line \{cur.line})")
  }
}

///|
fn parse_toml_literal_string(
  cur : TomlCursor,
  multiline~ : Bool,
) -> Result[String, String] {
  let buf = StringBuilder()
  if multiline {
    cur.advance(count=3)
    if cur.peek() == Some('\n') {
      cur.advance()
    } else if cur.peek() == Some('\r') && cur.peek(delta=1) == Some('\n') {
      cur.advance(count=2)
    }
    while !cur.is_eof() {
      if cur.peek() == Some('\'') &&
        cur.peek(delta=1) == Some('\'') &&
        cur.peek(delta=2) == Some('\'') {
        cur.advance(count=3)
        let mut extra = 0
        while extra < 2 && cur.peek() == Some('\'') {
          buf.write_char('\'')
          cur.advance()
          extra += 1
        }
        if cur.peek() == Some('\'') {
          return Err(
            "Too many quotes closing TOML multiline literal string (line \{cur.line})",
          )
        }
        return Ok(buf.to_string())
      }
      let ch = cur.peek().unwrap()
      if ch == '\r' {
        if cur.peek(delta=1) == Some('\n') {
          buf.write_char('\n')
          cur.advance(count=2)
        } else {
          return Err("Bare CR in TOML literal string (line \{cur.line})")
        }
      } else {
        if toml_invalid_control(ch) {
          return Err(
            "Unescaped control character in TOML multiline string (line \{cur.line})",
          )
        }
        buf.write_char(ch)
        cur.advance()
      }
    }
    Err("Unclosed TOML multiline literal string (line \{cur.line})")
  } else {
    cur.advance() // '\''
    while !cur.is_eof() {
      let ch = cur.peek().unwrap()
      if ch == '\'' {
        cur.advance()
        return Ok(buf.to_string())
      }
      if ch == '\n' || ch == '\r' {
        return Err("Unclosed TOML literal string (line \{cur.line})")
      }
      if toml_invalid_control(ch) {
        return Err(
          "Control character in TOML literal string (line \{cur.line})",
        )
      }
      buf.write_char(ch)
      cur.advance()
    }
    Err("Unclosed TOML literal string at EOF (line \{cur.line})")
  }
}

///|
/// Parse a canonical TOML 1.0 dotted key (`a . "b.c" . 'd'`) into its path segments.
pub fn parse_toml_key_segments(
  raw_key : String,
) -> Result[Array[String], String] {
  let cur = TomlCursor::new(raw_key)
  let segs = parse_toml_dotted_key(cur)
  match segs {
    Ok(s) => {
      cur.skip_hspace()
      if !cur.is_eof() {
        Err("Trailing characters in TOML key: \{raw_key}")
      } else {
        Ok(s)
      }
    }
    Err(e) => Err(e)
  }
}

///|
fn parse_toml_dotted_key(cur : TomlCursor) -> Result[Array[String], String] {
  let segments : Array[String] = []
  while true {
    cur.skip_hspace()
    match cur.peek() {
      Some('"') => {
        if cur.peek(delta=1) == Some('"') && cur.peek(delta=2) == Some('"') {
          return Err(
            "Multiline strings cannot be used as TOML keys (line \{cur.line})",
          )
        }
        match parse_toml_basic_string(cur, multiline=false) {
          Ok(k) => segments.push(k)
          Err(e) => return Err(e)
        }
      }
      Some('\'') => {
        if cur.peek(delta=1) == Some('\'') && cur.peek(delta=2) == Some('\'') {
          return Err(
            "Multiline literal strings cannot be used as TOML keys (line \{cur.line})",
          )
        }
        match parse_toml_literal_string(cur, multiline=false) {
          Ok(k) => segments.push(k)
          Err(e) => return Err(e)
        }
      }
      Some(c) =>
        if is_toml_bare_key_char(c) {
          let buf = StringBuilder()
          while !cur.is_eof() {
            match cur.peek() {
              Some(bc) =>
                if is_toml_bare_key_char(bc) {
                  buf.write_char(bc)
                  cur.advance()
                } else {
                  break
                }
              None => break
            }
          }
          segments.push(buf.to_string())
        } else {
          return Err(
            "Invalid character '\{c}' starting TOML key (line \{cur.line})",
          )
        }
      None =>
        return Err("Unexpected EOF while parsing TOML key (line \{cur.line})")
    }
    cur.skip_hspace()
    if cur.peek() == Some('.') {
      cur.advance()
      continue
    }
    break
  }
  if segments.is_empty() {
    Err("Empty TOML key (line \{cur.line})")
  } else {
    Ok(segments)
  }
}

///|
fn parse_toml_value_node(cur : TomlCursor) -> Result[TomlNode, String] {
  cur.skip_hspace()
  match cur.peek() {
    Some('"') => {
      let ml = cur.peek(delta=1) == Some('"') && cur.peek(delta=2) == Some('"')
      match parse_toml_basic_string(cur, multiline=ml) {
        Ok(s) => Ok(Scalar(StrVal(s)))
        Err(e) => Err(e)
      }
    }
    Some('\'') => {
      let ml = cur.peek(delta=1) == Some('\'') &&
        cur.peek(delta=2) == Some('\'')
      match parse_toml_literal_string(cur, multiline=ml) {
        Ok(s) => Ok(Scalar(StrVal(s)))
        Err(e) => Err(e)
      }
    }
    Some('[') => parse_toml_array_node(cur)
    Some('{') => parse_toml_inline_table_node(cur)
    Some(_) => parse_toml_atom_scalar(cur)
    None => Err("Expected TOML value before EOF (line \{cur.line})")
  }
}

///|
fn parse_toml_array_node(cur : TomlCursor) -> Result[TomlNode, String] {
  cur.advance() // '['
  let items : Array[TomlNode] = []
  while true {
    match cur.skip_ws_and_comments() {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    if cur.peek() == Some(']') {
      cur.advance()
      return Ok(StaticArray(items))
    }
    match parse_toml_value_node(cur) {
      Ok(v) => items.push(v)
      Err(e) => return Err(e)
    }
    match cur.skip_ws_and_comments() {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    if cur.peek() == Some(',') {
      cur.advance()
      continue
    } else if cur.peek() == Some(']') {
      cur.advance()
      return Ok(StaticArray(items))
    } else {
      return Err("Expected ',' or ']' in TOML array (line \{cur.line})")
    }
  }
  Err("Unclosed TOML array")
}

///|
/// Parse a TOML 1.0 inline table `{ k = v, ... }`:
/// - Single-line ONLY (no `\n` or `\r` allowed inside `{ ... }` in TOML 1.0!)
/// - NO trailing comma allowed (`{ a = 1, }` is a TOML 1.0 syntax error!)
/// - Resulting table and all subtables created inside it are `InlineSealed`!
fn parse_toml_inline_table_node(cur : TomlCursor) -> Result[TomlNode, String] {
  let scope_id = -cur.pos - 100
  cur.advance() // '{'
  cur.skip_hspace()
  let root = Table(entries=[], origin=InlineSealed)
  if cur.peek() == Some('}') {
    cur.advance()
    return Ok(root)
  }
  while true {
    cur.skip_hspace()
    if cur.peek() == Some('}') {
      return Err(
        "Trailing comma is not allowed in TOML 1.0 inline tables (line \{cur.line})",
      )
    }
    if cur.peek() == Some('\n') ||
      cur.peek() == Some('\r') ||
      cur.peek() == Some('#') {
      return Err(
        "Newlines and comments are not allowed inside TOML 1.0 inline tables (line \{cur.line})",
      )
    }
    let key_segs = match parse_toml_dotted_key(cur) {
      Ok(k) => k
      Err(e) => return Err(e)
    }
    cur.skip_hspace()
    if cur.peek() != Some('=') {
      return Err("Expected '=' in TOML inline table (line \{cur.line})")
    }
    cur.advance()
    cur.skip_hspace()
    let val_node = match parse_toml_value_node(cur) {
      Ok(v) => seal_inline_tree(v)
      Err(e) => return Err(e)
    }
    match
      insert_dotted_kv(
        root,
        key_segs,
        val_node,
        scope_id,
        cur.line,
        allow_sealed_root=true,
      ) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    cur.skip_hspace()
    if cur.peek() == Some(',') {
      cur.advance()
      continue
    } else if cur.peek() == Some('}') {
      cur.advance()
      return seal_inline_tree_ok(root)
    } else {
      return Err("Expected ',' or '}' in TOML inline table (line \{cur.line})")
    }
  }
  Err("Unclosed TOML inline table")
}

///|
fn seal_inline_tree(node : TomlNode) -> TomlNode {
  match node {
    Table(entries~, ..) => {
      let sealed_entries : Array[(String, TomlNode)] = Array(
        capacity=entries.length(),
      )
      for p in entries {
        sealed_entries.push((p.0, seal_inline_tree(p.1)))
      }
      Table(entries=sealed_entries, origin=InlineSealed)
    }
    StaticArray(items) => {
      let out : Array[TomlNode] = Array(capacity=items.length())
      for it in items {
        out.push(seal_inline_tree(it))
      }
      StaticArray(out)
    }
    other => other
  }
}

///|
fn seal_inline_tree_ok(node : TomlNode) -> Result[TomlNode, String] {
  Ok(seal_inline_tree(node))
}

///|
fn parse_toml_atom_scalar(cur : TomlCursor) -> Result[TomlNode, String] {
  let start = cur.pos
  while !cur.is_eof() {
    match cur.peek() {
      Some(' ')
      | Some('\t')
      | Some('\n')
      | Some('\r')
      | Some('#')
      | Some(',')
      | Some(']')
      | Some('}') => break
      _ => cur.advance()
    }
  }
  // Note: RFC 3339 space-separated datetime `2026-11-25 10:20:30Z`
  if cur.pos - start == 10 &&
    cur.peek() == Some(' ') &&
    cur.peek(delta=1).map_or(false, fn(c) { c >= '0' && c <= '9' }) {
    let probe = cur.pos
    cur.advance() // ' '
    while !cur.is_eof() {
      match cur.peek() {
        Some(' ')
        | Some('\t')
        | Some('\n')
        | Some('\r')
        | Some('#')
        | Some(',')
        | Some(']')
        | Some('}') => break
        _ => cur.advance()
      }
    }
    if cur.pos == probe + 1 {
      cur.pos = probe
    }
  }
  let buf = StringBuilder()
  for i = start; i < cur.pos; i = i + 1 {
    buf.write_char(cur.chars[i])
  }
  let raw = buf.to_string()
  if raw.is_empty() {
    return Err("Missing TOML value (line \{cur.line})")
  }
  if raw == "true" {
    return Ok(Scalar(BoolVal(true)))
  }
  if raw == "false" {
    return Ok(Scalar(BoolVal(false)))
  }
  if raw == "inf" || raw == "+inf" {
    return Ok(Scalar(FloatVal("inf")))
  }
  if raw == "-inf" {
    return Ok(Scalar(FloatVal("-inf")))
  }
  if raw == "nan" || raw == "+nan" || raw == "-nan" {
    return Ok(Scalar(FloatVal("nan")))
  }
  if looks_like_toml_datetime(raw) {
    return Ok(Scalar(DateTimeVal(raw)))
  }
  match parse_toml_int64(raw) {
    Some(n) => return Ok(Scalar(IntVal(n)))
    None => ()
  }
  if is_valid_toml_float(raw) {
    let cleaned = raw.replace_all(old="_", new="")
    return Ok(Scalar(FloatVal(cleaned)))
  }
  Err("Invalid TOML scalar literal '\{raw}' (line \{cur.line})")
}

///|
fn parse_toml_int64(raw : String) -> Int64? {
  if raw.is_empty() {
    return None
  }
  let chars : Array[Char] = []
  for c in raw {
    chars.push(c)
  }
  let mut idx = 0
  let mut neg = false
  if chars[0] == '+' || chars[0] == '-' {
    if chars.length() == 1 {
      return None
    }
    neg = chars[0] == '-'
    idx = 1
  }
  // Base prefixes `0x`, `0o`, `0b` (no sign allowed in TOML 1.0 on non-decimal!)
  if idx == 0 && chars.length() >= 3 && chars[0] == '0' {
    let p = chars[1]
    if p == 'x' || p == 'o' || p == 'b' {
      let radix : Int64 = if p == 'x' {
        16L
      } else if p == 'o' {
        8L
      } else {
        2L
      }
      if chars[2] == '_' || chars[chars.length() - 1] == '_' {
        return None
      }
      let max_int64 : Int64 = 9223372036854775807L
      let mut acc = 0L
      let mut prev_u = false
      for k = 2; k < chars.length(); k = k + 1 {
        let ch = chars[k]
        if ch == '_' {
          if prev_u {
            return None
          }
          prev_u = true
          continue
        }
        prev_u = false
        let dv = match hex_val(ch) {
          Some(v) => v.to_int64()
          None => return None
        }
        if dv >= radix {
          return None
        }
        // ConfigValue stores TOML integers as signed Int64.  Do the bound
        // check before multiplying so an oversized literal cannot wrap and
        // be reported as a successful merge.
        if acc > (max_int64 - dv) / radix {
          return None
        }
        acc = acc * radix + dv
      }
      return Some(acc)
    }
  }
  // Decimal integer: no leading zeros (`01` invalid), `_` must sit between digits
  if chars.length() - idx > 1 && chars[idx] == '0' {
    return None
  }
  if chars[idx] == '_' || chars[chars.length() - 1] == '_' {
    return None
  }
  let max_int64 : Int64 = 9223372036854775807L
  let min_int64 : Int64 = -9223372036854775807L - 1L
  let mut acc = 0L
  let mut prev_u = false
  for k = idx; k < chars.length(); k = k + 1 {
    let ch = chars[k]
    if ch == '_' {
      if prev_u {
        return None
      }
      prev_u = true
      continue
    }
    prev_u = false
    if ch < '0' || ch > '9' {
      return None
    }
    let d = (ch.to_int() - '0'.to_int()).to_int64()
    if neg {
      // Keep the accumulator negative so Int64.min_value can be represented
      // exactly.  The limit is checked before the multiply/subtract.
      if acc < (min_int64 + d) / 10L {
        return None
      }
      acc = acc * 10L - d
    } else {
      if acc > (max_int64 - d) / 10L {
        return None
      }
      acc = acc * 10L + d
    }
  }
  Some(acc)
}

///|
fn is_valid_toml_float(raw : String) -> Bool {
  if !raw.contains(".") && !raw.contains("e") && !raw.contains("E") {
    return false
  }
  let chars : Array[Char] = []
  for c in raw {
    chars.push(c)
  }
  let n = chars.length()
  let mut i = 0
  if i < n && (chars[i] == '+' || chars[i] == '-') {
    i += 1
  }
  if i >= n {
    return false
  }
  let mut saw_dot = false
  let mut saw_exp = false
  let int_start = i
  let mut int_digits = 0
  let mut prev_u = false
  while i < n {
    let c = chars[i]
    if c >= '0' && c <= '9' {
      if !saw_dot && !saw_exp {
        int_digits += 1
      }
      prev_u = false
      i += 1
    } else if c == '_' {
      if prev_u || i == int_start || i + 1 >= n {
        return false
      }
      let nxt = chars[i + 1]
      if nxt < '0' || nxt > '9' {
        return false
      }
      prev_u = true
      i += 1
    } else if c == '.' {
      if saw_dot || saw_exp || prev_u || int_digits == 0 || i + 1 >= n {
        return false
      }
      let nxt = chars[i + 1]
      if nxt < '0' || nxt > '9' {
        return false
      }
      saw_dot = true
      i += 1
    } else if c == 'e' || c == 'E' {
      if saw_exp || prev_u || int_digits == 0 || i + 1 >= n {
        return false
      }
      saw_exp = true
      i += 1
      if i < n && (chars[i] == '+' || chars[i] == '-') {
        i += 1
      }
      if i >= n || chars[i] < '0' || chars[i] > '9' {
        return false
      }
    } else {
      return false
    }
  }
  if int_digits > 1 && chars[int_start] == '0' {
    return false
  }
  !prev_u
}

///|
fn toml_is_digit_range(cs : Array[Char], start : Int32, count : Int32) -> Bool {
  if start < 0 || count < 0 || start + count > cs.length() {
    return false
  }
  for i = start; i < start + count; i = i + 1 {
    if cs[i] < '0' || cs[i] > '9' {
      return false
    }
  }
  true
}

///|
fn toml_digits_value(cs : Array[Char], start : Int32, count : Int32) -> Int32 {
  let mut value = 0
  for i = start; i < start + count; i = i + 1 {
    value = value * 10 + cs[i].to_int() - '0'.to_int()
  }
  value
}

///|
fn toml_is_leap_year(year : Int32) -> Bool {
  year % 400 == 0 || (year % 4 == 0 && year % 100 != 0)
}

///|
fn toml_valid_date(cs : Array[Char], start : Int32) -> Bool {
  if !toml_is_digit_range(cs, start, 4) ||
    start + 10 > cs.length() ||
    cs[start + 4] != '-' ||
    cs[start + 7] != '-' ||
    !toml_is_digit_range(cs, start + 5, 2) ||
    !toml_is_digit_range(cs, start + 8, 2) {
    return false
  }
  let year = toml_digits_value(cs, start, 4)
  let month = toml_digits_value(cs, start + 5, 2)
  let day = toml_digits_value(cs, start + 8, 2)
  // RFC 3339/TOML use a four-digit year and have no year zero.
  if year == 0 || month < 1 || month > 12 || day < 1 {
    return false
  }
  let days = if month == 2 {
    if toml_is_leap_year(year) {
      29
    } else {
      28
    }
  } else if month == 4 || month == 6 || month == 9 || month == 11 {
    30
  } else {
    31
  }
  day <= days
}

///|
fn toml_valid_time_end(
  cs : Array[Char],
  start : Int32,
  allow_offset~ : Bool,
) -> Int32? {
  if start < 0 ||
    start + 8 > cs.length() ||
    cs[start + 2] != ':' ||
    cs[start + 5] != ':' ||
    !toml_is_digit_range(cs, start, 2) ||
    !toml_is_digit_range(cs, start + 3, 2) ||
    !toml_is_digit_range(cs, start + 6, 2) {
    return None
  }
  let hour = toml_digits_value(cs, start, 2)
  let minute = toml_digits_value(cs, start + 3, 2)
  let second = toml_digits_value(cs, start + 6, 2)
  if hour > 23 || minute > 59 || second > 59 {
    return None
  }
  let mut pos = start + 8
  // Optional fractional seconds.  At least one digit is required after '.'.
  if pos < cs.length() && cs[pos] == '.' {
    pos += 1
    let fraction_start = pos
    while pos < cs.length() && cs[pos] >= '0' && cs[pos] <= '9' {
      pos += 1
    }
    if pos == fraction_start {
      return None
    }
  }
  if allow_offset {
    if pos < cs.length() && (cs[pos] == 'Z' || cs[pos] == 'z') {
      pos += 1
    } else if pos < cs.length() && (cs[pos] == '+' || cs[pos] == '-') {
      if pos + 6 > cs.length() ||
        cs[pos + 3] != ':' ||
        !toml_is_digit_range(cs, pos + 1, 2) ||
        !toml_is_digit_range(cs, pos + 4, 2) {
        return None
      }
      let offset_hour = toml_digits_value(cs, pos + 1, 2)
      let offset_minute = toml_digits_value(cs, pos + 4, 2)
      if offset_hour > 23 || offset_minute > 59 {
        return None
      }
      pos += 6
    }
  }
  if pos == cs.length() {
    Some(pos)
  } else {
    None
  }
}

///|
fn looks_like_toml_datetime(raw : String) -> Bool {
  let cs : Array[Char] = []
  for c in raw {
    cs.push(c)
  }
  let n = cs.length()
  // Local time `HH:MM:SS`
  if n >= 8 && cs[2] == ':' && cs[5] == ':' {
    match toml_valid_time_end(cs, 0, allow_offset=false) {
      Some(_) => return true
      None => return false
    }
  }
  // Date or DateTime `YYYY-MM-DD...`
  if !toml_valid_date(cs, 0) {
    return false
  }
  if n == 10 {
    return true
  }
  let sep = cs[10]
  if sep == 'T' || sep == 't' || sep == ' ' {
    match toml_valid_time_end(cs, 11, allow_offset=true) {
      Some(_) => return true
      None => return false
    }
  }
  false
}

///|
fn toml_table_find_idx(
  entries : Array[(String, TomlNode)],
  key : String,
) -> Int32? {
  for i = 0; i < entries.length(); i = i + 1 {
    if entries[i].0 == key {
      return Some(i)
    }
  }
  None
}

///|
fn insert_dotted_kv(
  target_table : TomlNode,
  segs : Array[String],
  value : TomlNode,
  scope_id : Int32,
  line : Int32,
  allow_sealed_root~ : Bool = false,
) -> Result[Unit, String] {
  let mut cur_node = target_table
  for i = 0; i < segs.length() - 1; i = i + 1 {
    let seg = segs[i]
    match cur_node {
      Table(entries~, origin~) => {
        if !allow_sealed_root || i > 0 {
          match origin {
            InlineSealed =>
              return Err(
                "Cannot extend immutable inline table at '\{seg}' (line \{line})",
              )
            _ => ()
          }
        }
        match toml_table_find_idx(entries, seg) {
          Some(idx) => {
            let child = entries[idx].1
            match child {
              Table(origin=child_origin, ..) as child_table =>
                match child_origin {
                  InlineSealed =>
                    return Err(
                      "Cannot mutate inline table '\{seg}' via dotted key (line \{line})",
                    )
                  ExplicitHeader(h_scope) =>
                    if h_scope != scope_id {
                      return Err(
                        "Cannot add dotted key to explicitly defined table '\{seg}' from outer scope (line \{line})",
                      )
                    }
                  DottedInScope(d_scope) =>
                    if d_scope != scope_id {
                      return Err(
                        "Cannot reopen dotted-key table '\{seg}' from another scope (line \{line})",
                      )
                    }
                  // An implicit parent created by a previous header is still
                  // available for normal child headers, but using it through
                  // a dotted key makes that namespace a dotted-key table.
                  // TOML then forbids reopening the same namespace with a
                  // later `[table]` header.  Keep the origin so the header
                  // validator can reject that otherwise-invalid merge.
                  ImplicitSuper => child_table.origin = DottedInScope(scope_id)
                }
              _ =>
                return Err(
                  "Cannot redefine non-table key '\{seg}' as dotted subtable (line \{line})",
                )
            }
            cur_node = child
          }
          None => {
            let sub = Table(entries=[], origin=DottedInScope(scope_id))
            entries.push((seg, sub))
            cur_node = sub
          }
        }
      }
      _ => return Err("Invalid target container for dotted key (line \{line})")
    }
  }

  let leaf_key = segs[segs.length() - 1]
  match cur_node {
    Table(entries~, origin~) => {
      if !allow_sealed_root && segs.length() == 1 {
        match origin {
          InlineSealed =>
            return Err(
              "Cannot mutate immutable inline table with '\{leaf_key}' (line \{line})",
            )
          _ => ()
        }
      }
      match toml_table_find_idx(entries, leaf_key) {
        Some(_) =>
          Err("Duplicate or overwritten TOML key '\{leaf_key}' (line \{line})")
        None => {
          entries.push((leaf_key, value))
          Ok(())
        }
      }
    }
    _ => Err("Invalid table container (line \{line})")
  }
}

///|
fn navigate_table_header(
  root : TomlNode,
  segs : Array[String],
  is_aot : Bool,
  scope_id : Int32,
  line : Int32,
) -> Result[TomlNode, String] {
  let mut cur = root
  for i = 0; i < segs.length() - 1; i = i + 1 {
    let seg = segs[i]
    match cur {
      Table(entries~, ..) =>
        match toml_table_find_idx(entries, seg) {
          Some(idx) =>
            match entries[idx].1 {
              Table(origin~, ..) as t =>
                match origin {
                  InlineSealed =>
                    return Err(
                      "Cannot extend inline table '\{seg}' with subtable header (line \{line})",
                    )
                  // Dotted keys define their parent, but a new descendant
                  // may still be declared. Only the final segment is reopened.
                  _ => cur = t
                }
              ArrayOfTables(arr) => cur = arr[arr.length() - 1]
              _ =>
                return Err(
                  "Cannot overwrite scalar/array '\{seg}' with table header (line \{line})",
                )
            }
          None => {
            let sup = Table(entries=[], origin=ImplicitSuper)
            entries.push((seg, sup))
            cur = sup
          }
        }
      _ => return Err("Invalid parent in TOML header path (line \{line})")
    }
  }

  let last = segs[segs.length() - 1]
  match cur {
    Table(entries~, ..) =>
      if is_aot {
        match toml_table_find_idx(entries, last) {
          Some(idx) =>
            match entries[idx].1 {
              ArrayOfTables(arr) => {
                let elem = Table(entries=[], origin=ExplicitHeader(scope_id))
                arr.push(elem)
                Ok(elem)
              }
              _ =>
                Err(
                  "Cannot redefine existing key/table '\{last}' as [[array_of_tables]] (line \{line})",
                )
            }
          None => {
            let elem = Table(entries=[], origin=ExplicitHeader(scope_id))
            entries.push((last, ArrayOfTables([elem])))
            Ok(elem)
          }
        }
      } else {
        match toml_table_find_idx(entries, last) {
          Some(idx) =>
            match entries[idx].1 {
              Table(entries=t_entries, origin~) as existing =>
                match origin {
                  ImplicitSuper => {
                    existing.origin = ExplicitHeader(scope_id)
                    let _ = t_entries
                    Ok(existing)
                  }
                  _ =>
                    Err(
                      "Duplicate or conflicting TOML table '[...\{last}]' (line \{line})",
                    )
                }
              _ =>
                Err(
                  "Cannot redefine non-table '\{last}' as [table] (line \{line})",
                )
            }
          None => {
            let tbl = Table(entries=[], origin=ExplicitHeader(scope_id))
            entries.push((last, tbl))
            Ok(tbl)
          }
        }
      }
    _ => Err("Invalid parent container for table header (line \{line})")
  }
}

///|
fn toml_node_to_config_value(node : TomlNode) -> ConfigValue {
  match node {
    Scalar(v) => v
    StaticArray(items) => {
      let out : Array[ConfigValue] = Array(capacity=items.length())
      for it in items {
        out.push(toml_node_to_config_value(it))
      }
      ArrayVal(out)
    }
    ArrayOfTables(items) => {
      let out : Array[ConfigValue] = Array(capacity=items.length())
      for it in items {
        out.push(toml_node_to_config_value(it))
      }
      ArrayVal(out)
    }
    Table(entries~, ..) => {
      let out : Array[(String, ConfigValue)] = Array(capacity=entries.length())
      for p in entries {
        out.push((p.0, toml_node_to_config_value(p.1)))
      }
      MapVal(out)
    }
  }
}

///|
/// Parse and strictly validate a TOML 1.0 document into canonical `ConfigValue`.
pub fn parse_toml_strict(source : String) -> Result[ConfigValue, String] {
  let cur = TomlCursor::new(source)
  let root = Table(entries=[], origin=ExplicitHeader(0))
  let mut active_table = root
  let mut scope_counter = 0

  while true {
    match cur.skip_ws_and_comments() {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    if cur.is_eof() {
      break
    }

    if cur.peek() == Some('[') {
      scope_counter += 1
      let is_aot = cur.peek(delta=1) == Some('[')
      cur.advance(count=if is_aot { 2 } else { 1 })
      let segs = match parse_toml_dotted_key(cur) {
        Ok(s) => s
        Err(e) => return Err(e)
      }
      cur.skip_hspace()
      if is_aot {
        if cur.peek() != Some(']') || cur.peek(delta=1) != Some(']') {
          return Err(
            "Expected closing ']]' on array-of-tables header (line \{cur.line})",
          )
        }
        cur.advance(count=2)
      } else {
        if cur.peek() != Some(']') {
          return Err("Expected closing ']' on table header (line \{cur.line})")
        }
        cur.advance()
      }
      match cur.expect_eol_or_eof() {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match navigate_table_header(root, segs, is_aot, scope_counter, cur.line) {
        Ok(tbl) => active_table = tbl
        Err(e) => return Err(e)
      }
    } else {
      let segs = match parse_toml_dotted_key(cur) {
        Ok(s) => s
        Err(e) => return Err(e)
      }
      cur.skip_hspace()
      if cur.peek() != Some('=') {
        return Err("Expected '=' after TOML key (line \{cur.line})")
      }
      cur.advance()
      cur.skip_hspace()
      let val_node = match parse_toml_value_node(cur) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      match
        insert_dotted_kv(active_table, segs, val_node, scope_counter, cur.line) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match cur.expect_eol_or_eof() {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    }
  }

  Ok(toml_node_to_config_value(root))
}
