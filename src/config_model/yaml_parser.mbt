///|
priv struct YLine {
  line_no : Int32
  raw_no_nl : String
  has_break : Bool
  indent : Int32
  has_tab_indent : Bool
  trimmed : String
  is_blank_or_comment : Bool
}

///|
fn split_strict_yaml_lines(source : String) -> Array[YLine] {
  let out : Array[YLine] = []
  let chars : Array[Char] = Array(capacity=source.length())
  for c in source {
    chars.push(c)
  }
  let n = chars.length()
  let mut i = 0
  let mut line_no = 1
  while i < n {
    let start = i
    while i < n && chars[i] != '\n' && chars[i] != '\r' {
      i += 1
    }
    let buf = StringBuilder()
    for k = start; k < i; k = k + 1 {
      buf.write_char(chars[k])
    }
    let has_break = i < n
    if i < n && chars[i] == '\r' {
      i += 1
    }
    if i < n && chars[i] == '\n' {
      i += 1
    }
    let raw_no_nl = buf.to_string()
    let mut indent = 0
    let mut has_tab_indent = false
    for ch in raw_no_nl {
      if ch == ' ' {
        indent += 1
      } else if ch == '\t' {
        has_tab_indent = true
        break
      } else {
        break
      }
    }
    let trimmed = raw_no_nl.trim().to_owned()
    let is_blank_or_comment = trimmed.is_empty() || trimmed.has_prefix("#")
    out.push({
      line_no,
      raw_no_nl,
      has_break,
      indent,
      has_tab_indent,
      trimmed,
      is_blank_or_comment,
    })
    line_no += 1
  }
  out
}

///|
/// Unquote and unescape a YAML key (`"port"`, `'port'`, `port` -> `"port"`).
pub fn canonicalize_yaml_key(raw_key : String) -> Result[String, String] {
  let t = raw_key.trim().to_owned()
  if t.is_empty() {
    return Err("Empty YAML key")
  }
  if t.has_prefix("\"") {
    let jcur = JsonCur::new(t)
    match parse_json_string(jcur) {
      Ok(s) =>
        if jcur.is_eof() {
          Ok(s)
        } else {
          Err("Unexpected trailing characters in double-quoted YAML key: \{t}")
        }
      Err(e) => Err(e)
    }
  } else if t.has_prefix("'") {
    if t.length() < 2 || !t.has_suffix("'") {
      return Err("Unclosed single-quoted YAML key: \{t}")
    }
    parse_yaml_single_quoted(t)
  } else {
    // MapVal represents string keys only. A YAML boolean or numeric key
    // cannot safely be compared with its quoted spelling.
    match parse_yaml_plain_value(t) {
      Ok(StrVal(key)) => Ok(key)
      _ => Err("Unsupported YAML key '\{t}'. Quote string keys explicitly")
    }
  }
}

///|
fn parse_yaml_single_quoted(raw : String) -> Result[String, String] {
  if raw.length() < 2 || !raw.has_suffix("'") {
    return Err("Unclosed YAML single-quoted string")
  }
  let inner = raw[1:raw.length() - 1].to_owned()
  if inner.replace_all(old="''", new="").contains("'") {
    return Err("Unexpected quote inside YAML single-quoted string")
  }
  Ok(inner.replace_all(old="''", new="'"))
}

///|
/// A quote embedded in a plain word (e.g. don't) is data. A quoted
/// token can begin at the start of a field or inside a flow collection.
fn begins_yaml_quote(chars : Array[Char], i : Int32) -> Bool {
  let mut k = i - 1
  while k >= 0 && (chars[k] == ' ' || chars[k] == '\t') {
    k -= 1
  }
  if k + 1 < i {
    // A quoted scalar may follow an anchor or a sequence indicator.
    let mut start = k
    while start > 0 && chars[start - 1] != ' ' && chars[start - 1] != '\t' {
      start -= 1
    }
    if start >= 0 &&
      (chars[start] == '&' || (start == k && chars[start] == '-')) {
      return true
    }
  }
  k < 0 ||
  chars[k] == ':' ||
  chars[k] == '[' ||
  chars[k] == '{' ||
  chars[k] == ','
}

///|
/// Strip inline `# comment` outside single/double quotes (YAML requires whitespace before `#`).
fn strip_yaml_inline_comment(s : String) -> String {
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let mut quote : Char? = None
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    match quote {
      Some(q) =>
        if q == '"' && ch == '\\' {
          i += 2
          continue
        } else if q == '\'' &&
          ch == '\'' &&
          i + 1 < chars.length() &&
          chars[i + 1] == '\'' {
          i += 2
          continue
        } else if ch == q {
          quote = None
        }
      None =>
        if (ch == '"' || ch == '\'') && begins_yaml_quote(chars, i) {
          quote = Some(ch)
        } else if ch == '#' &&
          (i == 0 || chars[i - 1] == ' ' || chars[i - 1] == '\t') {
          let buf = StringBuilder()
          for k = 0; k < i; k = k + 1 {
            buf.write_char(chars[k])
          }
          return buf.to_string().trim_end().to_owned()
        }
    }
    i += 1
  }
  s.trim_end().to_owned()
}

///|
/// Split a YAML mapping line into `(raw_key, raw_rhs_without_comment)?` outside quotes/brackets.
pub fn split_yaml_key_colon(trimmed : String) -> (String, String)? {
  let chars : Array[Char] = []
  for c in trimmed {
    chars.push(c)
  }
  let n = chars.length()
  let mut quote : Char? = None
  let mut flow_depth = 0
  let mut i = 0
  while i < n {
    let ch = chars[i]
    match quote {
      Some(q) =>
        if q == '"' && ch == '\\' {
          i += 2
          continue
        } else if q == '\'' && ch == '\'' && i + 1 < n && chars[i + 1] == '\'' {
          i += 2
          continue
        } else if ch == q {
          quote = None
        }
      None =>
        if (ch == '"' || ch == '\'') && begins_yaml_quote(chars, i) {
          quote = Some(ch)
        } else if ch == '[' || ch == '{' {
          flow_depth += 1
        } else if (ch == ']' || ch == '}') && flow_depth > 0 {
          flow_depth -= 1
        } else if ch == ':' && flow_depth == 0 {
          let valid_after = i + 1 == n ||
            chars[i + 1] == ' ' ||
            chars[i + 1] == '\t'
          if valid_after {
            let kbuf = StringBuilder()
            for k = 0; k < i; k = k + 1 {
              kbuf.write_char(chars[k])
            }
            let vbuf = StringBuilder()
            for k = i + 1; k < n; k = k + 1 {
              vbuf.write_char(chars[k])
            }
            let k_str = kbuf.to_string().trim().to_owned()
            let v_str = strip_yaml_inline_comment(vbuf.to_string())
              .trim()
              .to_owned()
            if !k_str.is_empty() {
              return Some((k_str, v_str))
            }
          }
        }
    }
    i += 1
  }
  None
}

///|
/// Parse YAML block scalar header (`|`, `>`, `|-`, `|+`, `|2`, `>2-`, etc.).
/// Returns `(is_folded, chomp_mode: -1 strip | 0 clip | 1 keep, explicit_indent: Int32)`.
pub fn parse_yaml_block_scalar_header(rhs : String) -> (Bool, Int32, Int32)? {
  let clean = strip_yaml_inline_comment(rhs).trim().to_owned()
  if clean.is_empty() {
    return None
  }
  let chars : Array[Char] = []
  for c in clean {
    chars.push(c)
  }
  let first = chars[0]
  if first != '|' && first != '>' {
    return None
  }
  let is_folded = first == '>'
  let mut chomp = 0
  let mut explicit_indent = 0
  for i = 1; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if (c == '-' || c == '+') && chomp == 0 {
      chomp = if c == '-' { -1 } else { 1 }
    } else if c >= '1' && c <= '9' && explicit_indent == 0 {
      explicit_indent = c.to_int() - '0'.to_int()
    } else {
      return None
    }
  }
  Some((is_folded, chomp, explicit_indent))
}

///|
/// Resolve plain scalars separately from quoted strings and block content.
/// Colons followed by separation or end-of-line are mapping indicators.
fn parse_yaml_plain_value(s : String) -> Result[ConfigValue, String] {
  if s.contains(": ") ||
    s.contains(":\t") ||
    s.contains(":\n") ||
    s.has_suffix(":") ||
    s == "-" ||
    s == "?" ||
    s.has_prefix("- ") ||
    s.has_prefix("-\t") ||
    s.has_prefix("? ") ||
    s.has_prefix("?\t") ||
    s.has_prefix("@") ||
    s.has_prefix("`") ||
    s.has_prefix("%") ||
    s.has_prefix("!") ||
    s.has_prefix(",") ||
    s.has_prefix("]") ||
    s.has_prefix("}") ||
    s.has_prefix("[") ||
    s.has_prefix("{") ||
    s.has_prefix("*") ||
    s.has_prefix("&") ||
    s.has_prefix("|") ||
    s.has_prefix(">") {
    return Err("Invalid or unsupported plain YAML scalar")
  }
  match s {
    "" | "null" | "Null" | "NULL" | "~" => Ok(NullVal)
    "true" | "True" | "TRUE" => Ok(BoolVal(true))
    "false" | "False" | "FALSE" => Ok(BoolVal(false))
    ".inf" | "+.inf" | ".Inf" | "+.Inf" | ".INF" | "+.INF" =>
      Ok(FloatVal("inf"))
    "-.inf" | "-.Inf" | "-.INF" => Ok(FloatVal("-inf"))
    ".nan" | ".NaN" | ".NAN" => Ok(FloatVal("nan"))
    _ =>
      // Keep lexical distinctions when numeric conversion is ambiguous.
      if s =~ re"^([\-+]?[0-9]+|0x[0-9a-fA-F]+|0o[0-7]+)$" {
        let mut normalized = s
        if s =~ re"^[\-+]?0[0-9]+$" {
          let mut start = if s.has_prefix("-") || s.has_prefix("+") {
            1
          } else {
            0
          }
          while start + 1 < s.length() && s[start] == '0' {
            start += 1
          }
          normalized = (if s.has_prefix("-") { "-" } else { "" }) +
            s[start:].to_owned()
        }
        match parse_toml_int64(normalized) {
          Some(n) => Ok(IntVal(n))
          None => Err("YAML integer outside supported Int64 range")
        }
      } else if s =~ re"^[\-+]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][\-+]?[0-9]+)?$" {
        Ok(FloatVal(s))
      } else {
        Ok(StrVal(s))
      }
  }
}

///|
fn valid_yaml_anchor(name : String) -> Bool {
  name =~ re"^[A-Za-z0-9_\-]+$"
}

///|
fn parse_yaml_scalar_value(
  raw : String,
  anchors : @hashmap.HashMap[String, ConfigValue],
  line_no : Int32,
  in_flow~ : Bool = false,
) -> Result[ConfigValue, String] {
  let mut s = strip_yaml_inline_comment(raw).trim().to_owned()
  let mut anchor_name : String? = None
  if s.has_prefix("&") {
    let sp_idx = find_char_idx(s, ' ')
    match sp_idx {
      Some(idx) => {
        anchor_name = Some(s[1:idx].to_owned())
        s = s[idx + 1:].trim().to_owned()
      }
      None => {
        anchor_name = Some(s[1:].to_owned())
        s = ""
      }
    }
  }
  if anchor_name is Some(name) && !valid_yaml_anchor(name) {
    return Err("Invalid or unsupported anchor (line \{line_no})")
  }
  if s.has_prefix("*") {
    let alias_name = s[1:].trim().to_owned()
    if !valid_yaml_anchor(alias_name) || anchor_name != None {
      return Err("Invalid or unsupported alias (line \{line_no})")
    }
    return match anchors.get(alias_name) {
      Some(v) => Ok(v)
      None => Err("Undefined YAML alias '*\{alias_name}' (line \{line_no})")
    }
  }

  let res : Result[ConfigValue, String] = if s.has_prefix("\"") {
    let jcur = JsonCur::new(s)
    match parse_json_string(jcur) {
      Ok(unq) =>
        if jcur.is_eof() {
          Ok(StrVal(unq))
        } else {
          Err("Trailing characters after quoted YAML string (line \{line_no})")
        }
      Err(e) => Err(e)
    }
  } else if s.has_prefix("'") {
    match parse_yaml_single_quoted(s) {
      Ok(value) => Ok(StrVal(value))
      Err(e) => Err("\{e} (line \{line_no})")
    }
  } else if s.has_prefix("|") || s.has_prefix(">") {
    Err("Invalid or unsupported YAML block scalar header (line \{line_no})")
  } else if s.has_prefix("[") || s.has_prefix("{") {
    parse_yaml_flow_value(s, anchors, line_no)
  } else if in_flow &&
    (s.contains("[") || s.contains("]") || s.contains("{") || s.contains("}")) {
    Err("Unexpected flow delimiter in plain scalar (line \{line_no})")
  } else {
    match parse_yaml_plain_value(s) {
      Ok(v) => Ok(v)
      Err(e) => Err("\{e} (line \{line_no})")
    }
  }

  match (res, anchor_name) {
    (Ok(v), Some(aname)) => {
      anchors.set(aname, v)
      Ok(v)
    }
    (r, _) => r
  }
}

///|
fn find_char_idx(s : String, target : Char) -> Int32? {
  let mut idx = 0
  for ch in s {
    if ch == target {
      return Some(idx)
    }
    idx += ch.utf16_len()
  }
  None
}

///|
fn parse_yaml_flow_value(
  raw : String,
  anchors : @hashmap.HashMap[String, ConfigValue],
  line_no : Int32,
) -> Result[ConfigValue, String] {
  let t = raw.trim().to_owned()
  if t.has_prefix("[") {
    if !t.has_suffix("]") {
      return Err("Unclosed YAML flow sequence (line \{line_no})")
    }
    let inner = t[1:t.length() - 1].trim().to_owned()
    if inner.is_empty() {
      return Ok(ArrayVal([]))
    }
    let parts = match split_top_level_commas(inner) {
      Some(p) => p
      None => return Err("Unbalanced YAML flow collection (line \{line_no})")
    }
    let out : Array[ConfigValue] = []
    for i, p in parts {
      let pt = p.trim().to_owned()
      if pt.is_empty() {
        if i != parts.length() - 1 {
          return Err("Empty YAML flow entry (line \{line_no})")
        }
        continue
      }
      match parse_yaml_scalar_value(pt, anchors, line_no, in_flow=true) {
        Ok(v) => out.push(v)
        Err(e) => return Err(e)
      }
    }
    Ok(ArrayVal(out))
  } else if t.has_prefix("{") {
    if !t.has_suffix("}") {
      return Err("Unclosed YAML flow mapping (line \{line_no})")
    }
    let inner = t[1:t.length() - 1].trim().to_owned()
    if inner.is_empty() {
      return Ok(MapVal([]))
    }
    let parts = match split_top_level_commas(inner) {
      Some(p) => p
      None => return Err("Unbalanced YAML flow collection (line \{line_no})")
    }
    let entries : Array[(String, ConfigValue)] = []
    let seen : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
    let explicit_seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
    let mut merge_seen = false
    for i, p in parts {
      let pt = p.trim().to_owned()
      if pt.is_empty() {
        if i != parts.length() - 1 {
          return Err("Empty YAML flow entry (line \{line_no})")
        }
        continue
      }
      match split_yaml_key_colon(pt) {
        Some((rk, rv)) => {
          let ck = match canonicalize_yaml_key(rk) {
            Ok(k) => k
            Err(e) => return Err(e)
          }
          if rk != "<<" && explicit_seen.contains(ck) {
            return Err(
              "Duplicate key '\{ck}' in YAML flow mapping (line \{line_no})",
            )
          }
          let val = match
            parse_yaml_scalar_value(rv, anchors, line_no, in_flow=true) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          if rk == "<<" {
            if merge_seen {
              return Err("Duplicate YAML merge key (line \{line_no})")
            }
            merge_seen = true
            match merge_yaml_mapping_value(val, seen, entries, line_no) {
              Ok(_) => ()
              Err(e) => return Err(e)
            }
          } else {
            explicit_seen.set(ck, true)
            match seen.get(ck) {
              Some(existing_idx) => entries[existing_idx] = (ck, val)
              None => {
                seen.set(ck, entries.length())
                entries.push((ck, val))
              }
            }
          }
        }
        None =>
          return Err(
            "Invalid entry '\{pt}' in YAML flow mapping (line \{line_no})",
          )
      }
    }
    Ok(MapVal(entries))
  } else {
    Err("Invalid YAML flow collection (line \{line_no})")
  }
}

///|
fn split_top_level_commas(s : String) -> Array[String]? {
  let out : Array[String] = []
  let buf = StringBuilder()
  let mut quote : Char? = None
  let closing : Array[Char] = []
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    match quote {
      Some(q) => {
        buf.write_char(ch)
        if q == '"' && ch == '\\' && i + 1 < chars.length() {
          i += 1
          buf.write_char(chars[i])
        } else if ch == q {
          quote = None
        }
      }
      None =>
        if (ch == '"' || ch == '\'') && begins_yaml_quote(chars, i) {
          quote = Some(ch)
          buf.write_char(ch)
        } else if ch == '[' || ch == '{' {
          closing.push(if ch == '[' { ']' } else { '}' })
          buf.write_char(ch)
        } else if ch == ']' || ch == '}' {
          if closing.pop() != Some(ch) {
            return None
          }
          buf.write_char(ch)
        } else if ch == ',' && closing.is_empty() {
          out.push(buf.to_string())
          buf.reset()
        } else {
          buf.write_char(ch)
        }
    }
    i += 1
  }
  if !closing.is_empty() || quote != None {
    return None
  }
  out.push(buf.to_string())
  Some(out)
}

///|
fn consume_block_scalar(
  lines : Array[YLine],
  start_idx : Int32,
  parent_indent : Int32,
  is_folded : Bool,
  chomp : Int32,
  explicit_indent : Int32,
) -> Result[(String, Int32), String] {
  // Only spaces count towards indentation. Once the content column is
  // known, every subsequent character (including a tab or '#') is data.
  let mut column = if explicit_indent > 0 {
    parent_indent + explicit_indent
  } else {
    0
  }
  let mut idx = start_idx
  let mut leading_spaces = 0
  let body : Array[String] = []
  let mut last = -1
  while idx < lines.length() {
    let ln = lines[idx]
    let spaces_only = ln.indent == ln.raw_no_nl.length()
    if !spaces_only {
      if ln.indent <= parent_indent {
        break
      }
      if column == 0 {
        column = ln.indent
        if leading_spaces > column {
          return Err(
            "Over-indented leading blank line in YAML scalar (line \{ln.line_no})",
          )
        }
      }
      if ln.indent < column {
        if ln.trimmed.has_prefix("#") {
          break
        }
        return Err("Under-indented YAML block scalar (line \{ln.line_no})")
      }
    } else if column == 0 && ln.indent > leading_spaces {
      leading_spaces = ln.indent
    }
    if column > 0 && ln.raw_no_nl.length() > column {
      last = body.length()
      body.push(ln.raw_no_nl[column:].to_owned())
    } else {
      body.push("")
    }
    idx += 1
  }

  let buf = StringBuilder()
  // Between two normal text lines YAML folds one break to a space, or
  // N+1 breaks to N newlines. More-indented text keeps all breaks.
  let mut prev = -1
  let mut prev_plain = false
  for i = 0; i <= last; i = i + 1 {
    if body[i].is_empty() {
      continue
    }
    let plain = !body[i].has_prefix(" ") && !body[i].has_prefix("\t")
    if prev < 0 {
      buf.write_string("\n".repeat(i))
    } else if is_folded && prev_plain && plain {
      buf.write_string(
        if i == prev + 1 {
          " "
        } else {
          "\n".repeat(i - prev - 1)
        },
      )
    } else {
      buf.write_string("\n".repeat(i - prev))
    }
    buf.write_string(body[i])
    prev = i
    prev_plain = plain
  }
  // A final line without a physical line ending contributes no break.
  if chomp == 1 {
    for i = start_idx + (if last < 0 { 0 } else { last }); i < idx; i = i + 1 {
      if lines[i].has_break {
        buf.write_char('\n')
      }
    }
  } else if chomp == 0 && last >= 0 && lines[start_idx + last].has_break {
    buf.write_char('\n')
  }
  Ok((buf.to_string(), idx))
}

///|
/// Flow folding for plain scalars in all three block contexts. A single
/// break folds to a space. N blank lines between content lines give N line
/// feeds. Leave trailing trivia to the enclosing collection.
fn parse_yaml_continued_scalar(
  first : String,
  lines : Array[YLine],
  start : Int32,
  min_indent : Int32,
  anchors : @hashmap.HashMap[String, ConfigValue],
) -> Result[(ConfigValue, Int32), String] {
  let buf = StringBuilder()
  buf.write_string(first)
  let mut idx = start
  while idx < lines.length() {
    let mut next = idx
    while next < lines.length() && lines[next].trimmed.is_empty() {
      next += 1
    }
    if next == lines.length() ||
      lines[next].indent < min_indent ||
      lines[next].is_blank_or_comment {
      break
    }
    let ln = lines[next]
    if idx == start &&
      strip_yaml_inline_comment(lines[start - 1].trimmed) !=
      lines[start - 1].trimmed {
      return Err("Cannot continue a commented scalar (line \{ln.line_no})")
    }
    if ln.has_tab_indent ||
      split_yaml_key_colon(ln.trimmed) != None ||
      ln.trimmed == "-" ||
      ln.trimmed.has_prefix("- ") {
      return Err(
        "Unexpected nested YAML content after scalar (line \{ln.line_no})",
      )
    }
    buf.write_string(if next == idx { " " } else { "\n".repeat(next - idx) })
    let content = strip_yaml_inline_comment(ln.trimmed)
    buf.write_string(content)
    idx = next + 1
    if content != ln.trimmed {
      break
    }
  }
  match
    parse_yaml_scalar_value(buf.to_string(), anchors, lines[start - 1].line_no) {
    Ok(v) => Ok((v, idx))
    Err(e) => Err(e)
  }
}

///|
fn parse_yaml_block_node(
  lines : Array[YLine],
  start_idx : Int32,
  min_indent : Int32,
  anchors : @hashmap.HashMap[String, ConfigValue],
) -> Result[(ConfigValue, Int32), String] {
  let n = lines.length()
  let mut idx = start_idx
  while idx < n && lines[idx].is_blank_or_comment {
    idx += 1
  }
  if idx >= n || lines[idx].indent < min_indent {
    return Ok((NullVal, idx))
  }
  if lines[idx].has_tab_indent {
    return Err(
      "Tab characters cannot be used for YAML indentation (line \{lines[idx].line_no})",
    )
  }
  if lines[idx].trimmed.has_prefix("<<<<<<<") ||
    lines[idx].trimmed.has_prefix("=======") ||
    lines[idx].trimmed.has_prefix(">>>>>>>") {
    return Err(
      "Unresolved conflict marker in YAML (line \{lines[idx].line_no})",
    )
  }

  let block_indent = lines[idx].indent
  let tr = lines[idx].trimmed
  if tr == "-" || tr.has_prefix("- ") {
    parse_yaml_seq_node(lines, idx, block_indent, anchors)
  } else if split_yaml_key_colon(tr) != None {
    parse_yaml_map_node(lines, idx, block_indent, anchors)
  } else if tr.has_prefix("[") || tr.has_prefix("{") {
    // Possibly multiline flow collection
    let flow_buf = StringBuilder()
    let mut depth = 0
    let start_ln = lines[idx].line_no
    while idx < n {
      let piece = strip_yaml_inline_comment(lines[idx].raw_no_nl)
        .trim()
        .to_owned()
      flow_buf.write_string(piece)
      for c in piece {
        if c == '[' || c == '{' {
          depth += 1
        } else if c == ']' || c == '}' {
          depth -= 1
        }
      }
      idx += 1
      if depth <= 0 {
        break
      }
      flow_buf.write_char(' ')
    }
    match parse_yaml_flow_value(flow_buf.to_string(), anchors, start_ln) {
      Ok(v) => Ok((v, idx))
      Err(e) => Err(e)
    }
  } else {
    parse_yaml_continued_scalar(
      strip_yaml_inline_comment(tr),
      lines,
      idx + 1,
      block_indent,
      anchors,
    )
  }
}

///|
/// Apply YAML merge-key sources to a mapping. Merge sources are ordered and
/// first-wins. Explicit mapping entries already present in `seen` therefore
/// take precedence whether they appear before or after `<<`.
fn merge_yaml_mapping_value(
  value : ConfigValue,
  seen : @hashmap.HashMap[String, Int32],
  entries : Array[(String, ConfigValue)],
  line_no : Int32,
) -> Result[Unit, String] {
  let apply_map = fn(pairs : Array[(String, ConfigValue)]) -> Unit {
    for pair in pairs {
      if !seen.contains(pair.0) {
        seen.set(pair.0, entries.length())
        entries.push(pair)
      }
    }
  }
  match value {
    MapVal(pairs) => {
      apply_map(pairs)
      Ok(())
    }
    ArrayVal(sources) => {
      for source in sources {
        match source {
          MapVal(pairs) => apply_map(pairs)
          _ =>
            return Err(
              "YAML merge key sequence must contain only mappings (line \{line_no})",
            )
        }
      }
      Ok(())
    }
    _ =>
      Err(
        "YAML merge key must reference a mapping or mapping sequence (line \{line_no})",
      )
  }
}

///|
fn parse_yaml_map_node(
  lines : Array[YLine],
  start_idx : Int32,
  map_indent : Int32,
  anchors : @hashmap.HashMap[String, ConfigValue],
) -> Result[(ConfigValue, Int32), String] {
  let n = lines.length()
  let mut idx = start_idx
  let entries : Array[(String, ConfigValue)] = []
  let seen : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  let explicit_seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  let mut merge_seen = false

  while idx < n {
    let saved = idx
    while idx < n && lines[idx].is_blank_or_comment {
      idx += 1
    }
    if idx >= n || lines[idx].indent < map_indent {
      idx = saved
      break
    }
    if lines[idx].has_tab_indent {
      return Err(
        "Tab indentation is invalid in YAML (line \{lines[idx].line_no})",
      )
    }
    if lines[idx].indent > map_indent {
      return Err(
        "Unexpected over-indented line in YAML mapping (expected \{map_indent} spaces, got \{lines[idx].indent} on line \{lines[idx].line_no})",
      )
    }
    let ln = lines[idx]
    if ln.trimmed.has_prefix("<<<<<<<") ||
      ln.trimmed.has_prefix("=======") ||
      ln.trimmed.has_prefix(">>>>>>>") {
      return Err("Unresolved conflict marker in YAML (line \{ln.line_no})")
    }
    if ln.trimmed == "-" || ln.trimmed.has_prefix("- ") {
      idx = saved
      break
    }

    let (raw_k, raw_rhs) = match split_yaml_key_colon(ln.trimmed) {
      Some(pair) => pair
      None =>
        return Err(
          "Expected 'key: value' inside YAML mapping (line \{ln.line_no})",
        )
    }
    let canon_key = match canonicalize_yaml_key(raw_k) {
      Ok(k) => k
      Err(e) => return Err(e)
    }
    if raw_k != "<<" && explicit_seen.contains(canon_key) {
      return Err(
        "Duplicate YAML mapping key '\{canon_key}' (line \{ln.line_no})",
      )
    }
    idx += 1

    // Check optional `&anchor` prefix on empty/block header (`defaults: &def`)
    let mut header_anchor : String? = None
    let mut effective_rhs = raw_rhs
    if effective_rhs.has_prefix("&") {
      match find_char_idx(effective_rhs, ' ') {
        Some(sp) => {
          header_anchor = Some(effective_rhs[1:sp].to_owned())
          effective_rhs = effective_rhs[sp + 1:].trim().to_owned()
        }
        None => {
          header_anchor = Some(effective_rhs[1:].to_owned())
          effective_rhs = ""
        }
      }
    }

    if header_anchor is Some(name) &&
      (
        !valid_yaml_anchor(name) ||
        effective_rhs.has_prefix("*") ||
        effective_rhs.has_prefix("&")
      ) {
      return Err("Invalid or unsupported anchor (line \{ln.line_no})")
    }
    let val : ConfigValue = match
      parse_yaml_block_scalar_header(effective_rhs) {
      Some((is_folded, chomp, explicit_ind)) => {
        let (s, next_i) = match
          consume_block_scalar(
            lines, idx, map_indent, is_folded, chomp, explicit_ind,
          ) {
          Ok(pair) => pair
          Err(e) => return Err(e)
        }
        idx = next_i
        StrVal(s)
      }
      None =>
        if effective_rhs.is_empty() {
          let mut peek = idx
          while peek < n && lines[peek].is_blank_or_comment {
            peek += 1
          }
          if peek < n && lines[peek].indent > map_indent {
            match parse_yaml_block_node(lines, idx, map_indent + 1, anchors) {
              Ok((nested, after_i)) => {
                idx = after_i
                nested
              }
              Err(e) => return Err(e)
            }
          } else {
            NullVal
          }
        } else if (
            effective_rhs.has_prefix("[") && !effective_rhs.has_suffix("]")
          ) ||
          (effective_rhs.has_prefix("{") && !effective_rhs.has_suffix("}")) {
          let flow_buf = StringBuilder()
          flow_buf.write_string(effective_rhs)
          let mut depth = 0
          for c in effective_rhs {
            if c == '[' || c == '{' {
              depth += 1
            } else if c == ']' || c == '}' {
              depth -= 1
            }
          }
          while idx < n && depth > 0 {
            let piece = strip_yaml_inline_comment(lines[idx].raw_no_nl)
              .trim()
              .to_owned()
            flow_buf.write_char(' ')
            flow_buf.write_string(piece)
            for c in piece {
              if c == '[' || c == '{' {
                depth += 1
              } else if c == ']' || c == '}' {
                depth -= 1
              }
            }
            idx += 1
          }
          match
            parse_yaml_flow_value(flow_buf.to_string(), anchors, ln.line_no) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
        } else {
          match
            parse_yaml_continued_scalar(
              effective_rhs,
              lines,
              idx,
              map_indent + 1,
              anchors,
            ) {
            Ok((value, after)) => {
              idx = after
              value
            }
            Err(e) => return Err(e)
          }
        }
    }

    match header_anchor {
      Some(aname) => anchors.set(aname, val)
      None => ()
    }

    if raw_k == "<<" {
      if merge_seen {
        return Err("Duplicate YAML merge key (line \{ln.line_no})")
      }
      merge_seen = true
      match merge_yaml_mapping_value(val, seen, entries, ln.line_no) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    } else {
      explicit_seen.set(canon_key, true)
      match seen.get(canon_key) {
        Some(existing_idx) => entries[existing_idx] = (canon_key, val)
        None => {
          seen.set(canon_key, entries.length())
          entries.push((canon_key, val))
        }
      }
    }
  }

  Ok((MapVal(entries), idx))
}

///|
fn parse_yaml_seq_node(
  lines : Array[YLine],
  start_idx : Int32,
  seq_indent : Int32,
  anchors : @hashmap.HashMap[String, ConfigValue],
) -> Result[(ConfigValue, Int32), String] {
  let n = lines.length()
  let mut idx = start_idx
  let items : Array[ConfigValue] = []

  while idx < n {
    let saved = idx
    while idx < n && lines[idx].is_blank_or_comment {
      idx += 1
    }
    if idx >= n || lines[idx].indent < seq_indent {
      idx = saved
      break
    }
    if lines[idx].has_tab_indent {
      return Err(
        "Tab indentation is invalid in YAML sequence (line \{lines[idx].line_no})",
      )
    }
    if lines[idx].indent > seq_indent {
      return Err(
        "Misaligned YAML sequence item indentation (expected \{seq_indent}, got \{lines[idx].indent} on line \{lines[idx].line_no})",
      )
    }
    let ln = lines[idx]
    if !(ln.trimmed == "-" || ln.trimmed.has_prefix("- ")) {
      idx = saved
      break
    }

    let after_dash = if ln.trimmed.length() >= 2 {
      ln.trimmed[2:].to_owned()
    } else {
      ""
    }
    // Collect all child lines belonging to this sequence item (`indent > seq_indent`)
    let item_end_start = idx + 1
    let mut item_end = item_end_start
    // A trailing blank or indented '#' line can be literal script
    // content. Let the nested parser decide which lines are trivia.
    while item_end < n &&
          (
            lines[item_end].is_blank_or_comment ||
            lines[item_end].indent > seq_indent
          ) {
      item_end += 1
    }

    let clean_after = strip_yaml_inline_comment(after_dash).trim().to_owned()
    if clean_after.is_empty() {
      if item_end == item_end_start {
        items.push(NullVal)
      } else {
        let sub_slice : Array[YLine] = []
        for k = item_end_start; k < item_end; k = k + 1 {
          sub_slice.push(lines[k])
        }
        match parse_yaml_block_node(sub_slice, 0, seq_indent + 1, anchors) {
          Ok((v, consumed)) => {
            for r = consumed; r < sub_slice.length(); r = r + 1 {
              if !sub_slice[r].is_blank_or_comment {
                return Err(
                  "Trailing unparsed line inside YAML sequence item (line \{sub_slice[r].line_no})",
                )
              }
            }
            items.push(v)
          }
          Err(e) => return Err(e)
        }
      }
    } else if split_yaml_key_colon(clean_after) != None {
      // Inline mapping start `- key: val`: replace `- ` with spaces so virtual indent is `seq_indent + 2` (or exact column of key!)
      let raw_rest = ln.raw_no_nl[seq_indent + 2:].to_owned()
      let mut lead_extra = 0
      for ch in raw_rest {
        if ch == ' ' {
          lead_extra += 1
        } else {
          break
        }
      }
      let virt_indent = seq_indent + 2 + lead_extra
      let pad = " ".repeat(virt_indent)
      let trimmed_rest = raw_rest.trim_start().to_owned()
      let synth_first : YLine = {
        line_no: ln.line_no,
        raw_no_nl: pad + trimmed_rest,
        has_break: ln.has_break,
        indent: virt_indent,
        has_tab_indent: false,
        trimmed: trimmed_rest,
        is_blank_or_comment: false,
      }
      let sub_slice : Array[YLine] = [synth_first]
      for k = item_end_start; k < item_end; k = k + 1 {
        sub_slice.push(lines[k])
      }
      match parse_yaml_block_node(sub_slice, 0, virt_indent, anchors) {
        Ok((v, consumed)) => {
          for r = consumed; r < sub_slice.length(); r = r + 1 {
            if !sub_slice[r].is_blank_or_comment {
              return Err(
                "Misaligned key inside YAML sequence mapping item (line \{sub_slice[r].line_no})",
              )
            }
          }
          items.push(v)
        }
        Err(e) => return Err(e)
      }
    } else {
      match parse_yaml_block_scalar_header(clean_after) {
        Some((is_f, chomp, exp_i)) =>
          match
            consume_block_scalar(
              lines, item_end_start, seq_indent, is_f, chomp, exp_i,
            ) {
            Ok((value, after)) => {
              items.push(StrVal(value))
              item_end = after
            }
            Err(e) => return Err(e)
          }
        None =>
          match
            parse_yaml_continued_scalar(
              clean_after,
              lines,
              item_end_start,
              seq_indent + 1,
              anchors,
            ) {
            Ok((value, after)) => {
              items.push(value)
              item_end = after
            }
            Err(e) => return Err(e)
          }
      }
    }

    idx = item_end
  }

  Ok((ArrayVal(items), idx))
}

///|
/// Split YAML lines into top-level documents separated by column-0 `---` / `...`
/// (ignoring `---` that appear indented inside block scalars!).
fn yaml_inline_document_line(
  raw : String,
  line_no : Int32,
  has_break : Bool,
) -> YLine {
  let mut indent = 0
  let mut has_tab_indent = false
  for ch in raw {
    if ch == ' ' {
      indent += 1
    } else if ch == '\t' {
      has_tab_indent = true
      indent += 1
    } else {
      break
    }
  }
  let trimmed = raw.trim().to_owned()
  {
    line_no,
    raw_no_nl: raw,
    has_break,
    indent,
    has_tab_indent,
    trimmed,
    is_blank_or_comment: trimmed.is_empty() || trimmed.has_prefix("#"),
  }
}

///|
fn split_yaml_documents(
  lines : Array[YLine],
) -> Result[Array[Array[YLine]], String] {
  let docs : Array[Array[YLine]] = []
  let mut cur : Array[YLine] = []
  let mut explicit_doc_started = false
  let mut ended = false
  let n = lines.length()
  let mut i = 0
  while i < n {
    let ln = lines[i]
    if ln.indent == 0 &&
      (
        ln.trimmed == "---" ||
        ln.trimmed.has_prefix("--- ") ||
        ln.trimmed.has_prefix("---\t")
      ) {
      if explicit_doc_started ||
        cur.iter().any(fn(x) { !x.is_blank_or_comment }) {
        docs.push(cur)
        cur = []
      }
      explicit_doc_started = true
      ended = false
      // YAML permits a document body on the same line as `---`, for example
      // `--- {kind: Service}`. Keep that body instead of silently discarding
      // it as a marker suffix.
      let marker_rest = if ln.raw_no_nl.length() > 3 {
        ln.raw_no_nl[3:].to_owned()
      } else {
        ""
      }
      let rest_trimmed = marker_rest.trim().to_owned()
      if !rest_trimmed.is_empty() && !rest_trimmed.has_prefix("#") {
        cur.push(
          yaml_inline_document_line(marker_rest, ln.line_no, ln.has_break),
        )
      }
      i += 1
      continue
    }
    if ln.indent == 0 &&
      (
        ln.trimmed == "..." ||
        ln.trimmed.has_prefix("... ") ||
        ln.trimmed.has_prefix("...\t")
      ) {
      if strip_yaml_inline_comment(ln.trimmed) != "..." {
        return Err(
          "Unexpected data after YAML document end (line \{ln.line_no})",
        )
      }
      if !ended {
        docs.push(cur)
      }
      cur = []
      explicit_doc_started = false
      ended = true
      i += 1
      continue
    }
    if ended && !ln.is_blank_or_comment {
      return Err("Expected '---' after YAML document end (line \{ln.line_no})")
    }
    cur.push(ln)
    i += 1
  }
  if explicit_doc_started ||
    cur.iter().any(fn(x) { !x.is_blank_or_comment }) ||
    docs.is_empty() {
    docs.push(cur)
  }
  Ok(docs)
}

///|
/// Parse and strictly validate a single- or multi-document YAML 1.2 configuration file.
pub fn parse_yaml_strict(source : String) -> Result[ConfigValue, String] {
  for ch in source {
    if (ch.to_int() < 32 && ch != '\n' && ch != '\r' && ch != '\t') ||
      (ch.to_int() >= 127 && ch.to_int() <= 159 && ch.to_int() != 133) {
      return Err("Invalid raw control character in YAML")
    }
  }
  let all_lines = split_strict_yaml_lines(source)
  let doc_slices = match split_yaml_documents(all_lines) {
    Ok(docs) => docs
    Err(e) => return Err(e)
  }
  let parsed_docs : Array[ConfigValue] = []

  for dlines in doc_slices {
    let anchors : @hashmap.HashMap[String, ConfigValue] = @hashmap.HashMap([])
    match parse_yaml_block_node(dlines, 0, 0, anchors) {
      Ok((val, next_i)) => {
        for r = next_i; r < dlines.length(); r = r + 1 {
          if !dlines[r].is_blank_or_comment {
            return Err(
              "Unparsed or misaligned trailing YAML content on line \{dlines[r].line_no}: \{dlines[r].trimmed}",
            )
          }
        }
        parsed_docs.push(val)
      }
      Err(e) => return Err(e)
    }
  }

  if parsed_docs.length() == 1 {
    Ok(parsed_docs[0])
  } else {
    Ok(MultiDocVal(parsed_docs))
  }
}
