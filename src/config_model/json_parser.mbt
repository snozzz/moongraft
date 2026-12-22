///|
priv struct JsonCur {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut line : Int32
  allow_comments_and_trailing_comma : Bool
}

///|
fn JsonCur::new(source : String, jsonc~ : Bool = false) -> JsonCur {
  let chars : Array[Char] = Array(capacity=source.length())
  for c in source {
    chars.push(c)
  }
  {
    chars,
    len: chars.length(),
    pos: 0,
    line: 1,
    allow_comments_and_trailing_comma: jsonc,
  }
}

///|
fn JsonCur::is_eof(self : JsonCur) -> Bool {
  self.pos >= self.len
}

///|
fn JsonCur::peek(self : JsonCur, delta~ : Int32 = 0) -> Char? {
  let idx = self.pos + delta
  if idx >= 0 && idx < self.len {
    Some(self.chars[idx])
  } else {
    None
  }
}

///|
fn JsonCur::advance(self : JsonCur, count~ : Int32 = 1) -> Unit {
  for _i = 0; _i < count; _i = _i + 1 {
    if self.pos < self.len {
      if self.chars[self.pos] == '\n' {
        self.line += 1
      }
      self.pos += 1
    }
  }
}

///|
fn JsonCur::skip_ws(self : JsonCur) -> Result[Unit, String] {
  while !self.is_eof() {
    match self.peek() {
      Some(' ') | Some('\t') | Some('\n') | Some('\r') => self.advance()
      Some('/') =>
        if self.allow_comments_and_trailing_comma &&
          self.peek(delta=1) == Some('/') {
          self.advance(count=2)
          while !self.is_eof() && self.peek() != Some('\n') {
            self.advance()
          }
        } else if self.allow_comments_and_trailing_comma &&
          self.peek(delta=1) == Some('*') {
          self.advance(count=2)
          let mut closed = false
          while !self.is_eof() {
            if self.peek() == Some('*') && self.peek(delta=1) == Some('/') {
              self.advance(count=2)
              closed = true
              break
            }
            self.advance()
          }
          if !closed {
            return Err("Unclosed block comment in JSONC (line \{self.line})")
          }
        } else {
          break
        }
      _ => break
    }
  }
  Ok(())
}

///|
fn json_hex_unit(cur : JsonCur) -> Result[Int32, String] {
  let mut code = 0
  for _i = 0; _i < 4; _i = _i + 1 {
    let digit = match cur.peek() {
      Some(ch) => hex_val(ch)
      None => None
    }
    match digit {
      Some(d) => code = (code << 4) | d
      None => return Err("Invalid \\uXXXX escape (line \{cur.line})")
    }
    cur.advance()
  }
  Ok(code)
}

///|
/// A supplementary scalar uses a UTF-16 pair. Replacing halves with U+FFFD
/// would conflate unrelated configuration keys and values.
fn json_unicode_scalar(cur : JsonCur) -> Result[Char, String] {
  let first = match json_hex_unit(cur) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let code = if first >= 0xd800 && first <= 0xdbff {
    if cur.peek() != Some('\\') || cur.peek(delta=1) != Some('u') {
      return Err("Missing low surrogate (line \{cur.line})")
    }
    cur.advance(count=2)
    let second = match json_hex_unit(cur) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if second < 0xdc00 || second > 0xdfff {
      return Err("Invalid low surrogate (line \{cur.line})")
    }
    0x10000 + ((first - 0xd800) << 10) + (second - 0xdc00)
  } else {
    first
  }
  match code.to_char() {
    Some(ch) => Ok(ch)
    None => Err("Invalid Unicode scalar (line \{cur.line})")
  }
}

///|
fn parse_json_string(cur : JsonCur) -> Result[String, String] {
  cur.advance() // '"'
  let buf = StringBuilder()
  while !cur.is_eof() {
    let ch = cur.peek().unwrap()
    if ch == '"' {
      cur.advance()
      return Ok(buf.to_string())
    }
    if ch.to_int() < 0x20 {
      return Err(
        "Unescaped control character in JSON string (line \{cur.line})",
      )
    }
    if ch == '\\' {
      cur.advance()
      match cur.peek() {
        Some('"') => {
          buf.write_char('"')
          cur.advance()
        }
        Some('\\') => {
          buf.write_char('\\')
          cur.advance()
        }
        Some('/') => {
          buf.write_char('/')
          cur.advance()
        }
        Some('b') => {
          buf.write_char('\u{08}')
          cur.advance()
        }
        Some('f') => {
          buf.write_char('\u{0c}')
          cur.advance()
        }
        Some('n') => {
          buf.write_char('\n')
          cur.advance()
        }
        Some('r') => {
          buf.write_char('\r')
          cur.advance()
        }
        Some('t') => {
          buf.write_char('\t')
          cur.advance()
        }
        Some('u') => {
          cur.advance()
          match json_unicode_scalar(cur) {
            Ok(uc) => buf.write_char(uc)
            Err(e) => return Err(e)
          }
        }
        _ => return Err("Invalid escape in JSON string (line \{cur.line})")
      }
    } else {
      buf.write_char(ch)
      cur.advance()
    }
  }
  Err("Unclosed JSON string at EOF (line \{cur.line})")
}

///|
fn parse_json_val(cur : JsonCur) -> Result[ConfigValue, String] {
  match cur.skip_ws() {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  match cur.peek() {
    Some('"') =>
      match parse_json_string(cur) {
        Ok(s) => Ok(StrVal(s))
        Err(e) => Err(e)
      }
    Some('{') => {
      cur.advance()
      match cur.skip_ws() {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let entries : Array[(String, ConfigValue)] = []
      let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
      if cur.peek() == Some('}') {
        cur.advance()
        return Ok(MapVal(entries))
      }
      while true {
        match cur.skip_ws() {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        if cur.allow_comments_and_trailing_comma && cur.peek() == Some('}') {
          cur.advance()
          return Ok(MapVal(entries))
        }
        if cur.peek() != Some('"') {
          return Err("Expected quoted key in JSON object (line \{cur.line})")
        }
        let k = match parse_json_string(cur) {
          Ok(s) => s
          Err(e) => return Err(e)
        }
        if seen.contains(k) {
          return Err("Duplicate JSON object key '\{k}' (line \{cur.line})")
        }
        seen.set(k, true)
        match cur.skip_ws() {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        if cur.peek() != Some(':') {
          return Err("Expected ':' after JSON key '\{k}' (line \{cur.line})")
        }
        cur.advance()
        let v = match parse_json_val(cur) {
          Ok(val) => val
          Err(e) => return Err(e)
        }
        entries.push((k, v))
        match cur.skip_ws() {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        if cur.peek() == Some(',') {
          cur.advance()
          continue
        } else if cur.peek() == Some('}') {
          cur.advance()
          return Ok(MapVal(entries))
        } else {
          return Err("Expected ',' or '}' in JSON object (line \{cur.line})")
        }
      }
      Err("Unclosed JSON object")
    }
    Some('[') => {
      cur.advance()
      match cur.skip_ws() {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let items : Array[ConfigValue] = []
      if cur.peek() == Some(']') {
        cur.advance()
        return Ok(ArrayVal(items))
      }
      while true {
        match cur.skip_ws() {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        if cur.allow_comments_and_trailing_comma && cur.peek() == Some(']') {
          cur.advance()
          return Ok(ArrayVal(items))
        }
        let v = match parse_json_val(cur) {
          Ok(val) => val
          Err(e) => return Err(e)
        }
        items.push(v)
        match cur.skip_ws() {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        if cur.peek() == Some(',') {
          cur.advance()
          continue
        } else if cur.peek() == Some(']') {
          cur.advance()
          return Ok(ArrayVal(items))
        } else {
          return Err("Expected ',' or ']' in JSON array (line \{cur.line})")
        }
      }
      Err("Unclosed JSON array")
    }
    Some(_) => {
      let s = cur.pos
      while !cur.is_eof() {
        match cur.peek() {
          Some(' ')
          | Some('\t')
          | Some('\n')
          | Some('\r')
          | Some(',')
          | Some(']')
          | Some('}')
          | Some('/') => break
          _ => cur.advance()
        }
      }
      let buf = StringBuilder()
      for i = s; i < cur.pos; i = i + 1 {
        buf.write_char(cur.chars[i])
      }
      let tok = buf.to_string()
      if tok == "true" {
        Ok(BoolVal(true))
      } else if tok == "false" {
        Ok(BoolVal(false))
      } else if tok == "null" {
        Ok(NullVal)
      } else {
        if tok.has_prefix("+") ||
          tok.contains("_") ||
          tok.has_prefix("0x") ||
          tok.has_prefix("0o") ||
          tok.has_prefix("0b") {
          return Err("Invalid JSON number (line \{cur.line})")
        }
        match parse_toml_int64(tok) {
          Some(n) => Ok(IntVal(n))
          None =>
            if is_valid_toml_float(tok) {
              Ok(FloatVal(tok))
            } else {
              Err("Invalid JSON token '\{tok}' (line \{cur.line})")
            }
        }
      }
    }
    None => Err("Unexpected EOF in JSON value")
  }
}

///|
/// Parse and strictly validate JSON (or JSONC when `allow_jsonc=true`), rejecting duplicate object keys.
pub fn parse_json_strict(
  source : String,
  allow_jsonc~ : Bool = true,
) -> Result[ConfigValue, String] {
  let cur = JsonCur::new(source, jsonc=allow_jsonc)
  let v = match parse_json_val(cur) {
    Ok(val) => val
    Err(e) => return Err(e)
  }
  match cur.skip_ws() {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  if !cur.is_eof() {
    Err("Trailing characters after root JSON value (line \{cur.line})")
  } else {
    Ok(v)
  }
}
