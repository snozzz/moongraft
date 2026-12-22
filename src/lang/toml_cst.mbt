///|
fn encode_toml_key_path(segs : Array[String]) -> String {
  let buf = StringBuilder()
  for i = 0; i < segs.length(); i = i + 1 {
    if i > 0 {
      buf.write_char('.')
    }
    let esc = segs[i]
      .replace_all(old="\\", new="\\\\")
      .replace_all(old=".", new="\\.")
    buf.write_string(esc)
  }
  buf.to_string()
}

///|
fn has_seg_prefix(full : Array[String], prefix : Array[String]) -> Bool {
  if full.length() <= prefix.length() {
    return false
  }
  for i = 0; i < prefix.length(); i = i + 1 {
    if full[i] != prefix[i] {
      return false
    }
  }
  true
}

///|
/// Lossless CST parser for TOML (`Cargo.toml`, `pyproject.toml`, config files).
/// - Canonicalizes bare, quoted, and dotted keys (`"port"` == `port`, `[ a . b ]` == `[a.b]`).
/// - Pins root preamble keys (`!00_toml_root`) strictly before all `[table]` sections.
/// - Attaches contextual `[aot.sub]` subtables inside their owning `[[aot]]` element.
pub fn parse_toml_cst(source : String) -> @cst.CstNode {
  let sc = Scanner::new(source)
  let ids = IdGen::new()
  let file_children : Array[@cst.CstNode] = []
  let preamble_entries : Array[@cst.CstNode] = []

  let mut current_section_header : @cst.CstNode? = None
  let mut current_section_kind : @cst.SyntaxKind = @cst.TableSection
  let mut current_section_sig : String? = None
  let mut current_section_lead : Array[@cst.Trivia] = []
  let mut current_section_items : Array[@cst.CstNode] = []

  // Contextual subtable tracking for `[[aot]]` followed by `[aot.sub]`
  let mut active_aot_prefix : Array[String]? = None
  let mut active_subtable_header : @cst.CstNode? = None
  let mut active_subtable_sig : String? = None
  let mut active_subtable_lead : Array[@cst.Trivia] = []
  let mut active_subtable_items : Array[@cst.CstNode] = []

  let array_table_counts : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])

  fn flush_subtable() -> Unit {
    match active_subtable_header {
      Some(shdr) => {
        let sub_all : Array[@cst.CstNode] = [shdr]
        for it in active_subtable_items {
          sub_all.push(it)
        }
        current_section_items.push(
          @cst.CstNode::interior(
            id=ids.alloc(),
            @cst.TableSection,
            sub_all,
            ordering=@cst.CommutativeByKey,
            signature=active_subtable_sig,
            leading_trivia=active_subtable_lead,
          ),
        )
        active_subtable_header = None
        active_subtable_sig = None
        active_subtable_lead = []
        active_subtable_items = []
      }
      None => ()
    }
  }

  fn flush_section() -> Unit {
    flush_subtable()
    match current_section_header {
      Some(hdr) => {
        let all_items : Array[@cst.CstNode] = [hdr]
        for item in current_section_items {
          all_items.push(item)
        }
        file_children.push(
          @cst.CstNode::interior(
            id=ids.alloc(),
            current_section_kind,
            all_items,
            ordering=@cst.CommutativeByKey,
            signature=current_section_sig,
            leading_trivia=current_section_lead,
          ),
        )
        current_section_header = None
        current_section_items = []
        current_section_lead = []
        active_aot_prefix = None
      }
      None =>
        if !preamble_entries.is_empty() {
          file_children.push(
            @cst.CstNode::interior(
              id=ids.alloc(),
              @cst.TableSection,
              preamble_entries.copy(),
              ordering=@cst.CommutativeByKey,
              signature=Some("!00_toml_root"),
            ),
          )
          preamble_entries.clear()
        }
    }
  }

  while !sc.is_eof() {
    let triv = collect_toml_trivia(sc)
    if sc.is_eof() {
      if !triv.is_empty() {
        flush_section()
        let root = @cst.CstNode::interior(
          id=ids.alloc(),
          @cst.SourceFile,
          file_children,
          ordering=@cst.CommutativeByKey,
          trailing_trivia=triv,
          span=@cst.ByteSpan::new(0, source.length()),
        )
        let (reindexed, _) = @cst.reindex_tree(root)
        return reindexed
      }
      break
    }

    if sc.peek() == Some('[') {
      let hdr_start = sc.pos
      let is_array_table = sc.starts_with("[[")
      // Scan header line excluding trailing `# comment`
      let raw_line_start = sc.pos
      while !sc.is_eof() {
        match sc.peek() {
          Some('\n') | Some('\r') | Some('#') => break
          Some('"') | Some('\'') => {
            let _ = skip_toml_string(sc)
          }
          _ => sc.advance()
        }
      }
      let mut hdr_end = sc.pos
      while hdr_end > raw_line_start &&
            (sc.chars[hdr_end - 1] == ' ' || sc.chars[hdr_end - 1] == '\t') {
        hdr_end -= 1
      }
      sc.pos = hdr_end
      let raw_line = sc.slice_chars(raw_line_start, sc.pos)
      let trail = sc.collect_trailing_line_trivia(
        allow_slash_comment=false,
        allow_hash_comment=true,
      )
      let trimmed_hdr = raw_line.trim().to_owned()
      let valid_brackets = if is_array_table {
        trimmed_hdr.length() >= 5 &&
        trimmed_hdr.has_prefix("[[") &&
        trimmed_hdr.has_suffix("]]")
      } else {
        trimmed_hdr.length() >= 3 &&
        trimmed_hdr.has_prefix("[") &&
        trimmed_hdr.has_suffix("]")
      }
      let inner_raw = if is_array_table && trimmed_hdr.length() >= 4 {
        trimmed_hdr[2:trimmed_hdr.length() - 2].trim().to_owned()
      } else if trimmed_hdr.length() >= 2 {
        trimmed_hdr[1:trimmed_hdr.length() - 1].trim().to_owned()
      } else {
        trimmed_hdr
      }
      let parsed_segs = @config_model.parse_toml_key_segments(inner_raw)
      let (canon_name, key_ok) = match parsed_segs {
        Ok(segs) => (encode_toml_key_path(segs), true)
        Err(_) => (inner_raw, false)
      }

      // Check if this `[aot.sub]` header belongs inside the currently open `[[aot]]` element!
      let is_aot_subtable = match
        (!is_array_table, active_aot_prefix, parsed_segs) {
        (true, Some(aot_segs), Ok(segs)) => has_seg_prefix(segs, aot_segs)
        _ => false
      }

      let hdr_leaf = @cst.CstNode::leaf(
        id=ids.alloc(),
        @cst.Keyword,
        raw_line,
        signature=Some("header:" + canon_name),
        trailing_trivia=trail,
        span=@cst.ByteSpan::new(sc.offsets[hdr_start], sc.byte_offset()),
        has_error=!(valid_brackets && key_ok),
      )

      if is_aot_subtable {
        flush_subtable()
        active_subtable_sig = Some("subtable:" + canon_name)
        active_subtable_lead = triv
        active_subtable_header = Some(hdr_leaf)
      } else {
        flush_section()
        current_section_kind = if is_array_table {
          @cst.ArrayOfTablesSection
        } else {
          @cst.TableSection
        }
        if is_array_table {
          let idx = array_table_counts.get(canon_name).unwrap_or(0)
          array_table_counts.set(canon_name, idx + 1)
          current_section_sig = Some(
            "aot:" + canon_name + "#" + idx.to_string(),
          )
          active_aot_prefix = match parsed_segs {
            Ok(segs) => Some(segs)
            Err(_) => None
          }
        } else {
          current_section_sig = Some("table:" + canon_name)
          active_aot_prefix = None
        }
        current_section_lead = triv
        current_section_header = Some(hdr_leaf)
      }
    } else {
      let kv_node = parse_toml_kv(sc, ids, triv)
      match active_subtable_header {
        Some(_) => active_subtable_items.push(kv_node)
        None =>
          match current_section_header {
            Some(_) => current_section_items.push(kv_node)
            None => preamble_entries.push(kv_node)
          }
      }
    }
  }

  flush_section()
  let root = @cst.CstNode::interior(
    id=ids.alloc(),
    @cst.SourceFile,
    file_children,
    ordering=@cst.CommutativeByKey,
    span=@cst.ByteSpan::new(0, source.length()),
  )
  let (reindexed, _) = @cst.reindex_tree(root)
  reindexed
}

///|
fn collect_toml_trivia(sc : Scanner) -> Array[@cst.Trivia] {
  let out : Array[@cst.Trivia] = []
  while !sc.is_eof() {
    match sc.consume_spaces() {
      Some(sp) => {
        out.push(sp)
        continue
      }
      None => ()
    }
    match sc.consume_newline() {
      Some(nl) => {
        out.push(nl)
        continue
      }
      None => ()
    }
    if sc.peek() == Some('#') {
      let text = sc.consume_to_eol(include_newline=true)
      out.push(@cst.Trivia::new(@cst.LineComment, text))
      continue
    }
    break
  }
  out
}

///|
fn parse_toml_kv(
  sc : Scanner,
  ids : IdGen,
  leading : Array[@cst.Trivia],
) -> @cst.CstNode {
  let start_pos = sc.pos
  let key_start = sc.pos
  while !sc.is_eof() {
    match sc.peek() {
      Some('=') | Some('\n') | Some('\r') => break
      Some('"') | Some('\'') => {
        let _ = skip_toml_string(sc)
      }
      _ => sc.advance()
    }
  }
  let raw_key_part = sc.slice_chars(key_start, sc.pos)
  if sc.peek() != Some('=') {
    let rest = sc.consume_to_eol(include_newline=true)
    return @cst.CstNode::leaf(
      id=ids.alloc(),
      @cst.ErrorFragment,
      raw_key_part + rest,
      leading_trivia=leading,
      span=@cst.ByteSpan::new(sc.offsets[start_pos], sc.byte_offset()),
      has_error=true,
    )
  }

  let (canon_key, key_ok) = match
    @config_model.parse_toml_key_segments(raw_key_part) {
    Ok(segs) => (encode_toml_key_path(segs), true)
    Err(_) => (raw_key_part.trim().to_owned(), false)
  }

  let key_leaf = @cst.CstNode::leaf(
    id=ids.alloc(),
    @cst.Identifier,
    raw_key_part,
    has_error=!key_ok,
  )
  sc.advance() // '='
  let eq_spaces = match sc.consume_spaces() {
    Some(sp) => [sp]
    None => []
  }
  let eq_leaf = @cst.CstNode::leaf(
    id=ids.alloc(),
    @cst.Operator,
    "=",
    trailing_trivia=eq_spaces,
  )

  let val_node = parse_toml_value(sc, ids)
  let trail = sc.collect_trailing_line_trivia(
    allow_slash_comment=false,
    allow_hash_comment=true,
  )
  // Verify we actually reached EOL or EOF after trailing line trivia!
  let trailing_garbage = !sc.is_eof() &&
    !@cst.render_trivia(trail).contains("\n") &&
    !@cst.render_trivia(trail).contains("\r")
  @cst.CstNode::interior(
    id=ids.alloc(),
    @cst.KeyValue,
    [key_leaf, eq_leaf, val_node],
    signature=Some("key:" + canon_key),
    leading_trivia=leading,
    trailing_trivia=trail,
    span=@cst.ByteSpan::new(sc.offsets[start_pos], sc.byte_offset()),
    has_error=!key_ok || val_node.has_error || trailing_garbage,
  )
}

///|
/// Scan a quoted TOML token without interpreting it. Literal strings never
/// escape backslashes. A multiline closing run can include two data quotes.
fn skip_toml_string(sc : Scanner) -> Bool {
  let quote = sc.peek().unwrap()
  let multi = sc.peek(delta=1) == Some(quote) && sc.peek(delta=2) == Some(quote)
  sc.advance(count=if multi { 3 } else { 1 })
  while !sc.is_eof() {
    let ch = sc.peek().unwrap()
    if ch == quote {
      if !multi {
        sc.advance()
        return true
      }
      let start = sc.pos
      while sc.peek() == Some(quote) {
        sc.advance()
      }
      if sc.pos - start >= 3 {
        return sc.pos - start <= 5
      }
    } else if ch == '\\' && quote == '"' {
      sc.advance(count=2)
    } else if !multi && (ch == '\n' || ch == '\r') {
      return false
    } else {
      sc.advance()
    }
  }
  false
}

///|
/// Arrays can contain inline tables, nested arrays and multiline strings.
fn skip_toml_collection(sc : Scanner) -> Bool {
  let stack : Array[Char] = []
  while !sc.is_eof() {
    let ch = sc.peek().unwrap()
    match ch {
      '"' | '\'' => if !skip_toml_string(sc) { return false }
      '#' => {
        let _ = sc.consume_to_eol(include_newline=true)
      }
      '[' | '{' => {
        stack.push(if ch == '[' { ']' } else { '}' })
        sc.advance()
      }
      ']' | '}' => {
        sc.advance()
        if stack.pop() != Some(ch) {
          return false
        }
        if stack.is_empty() {
          return true
        }
      }
      _ => sc.advance()
    }
  }
  false
}

///|
fn parse_toml_value(sc : Scanner, ids : IdGen) -> @cst.CstNode {
  match sc.peek() {
    Some('{') => parse_toml_inline_table(sc, ids)
    Some('[') => {
      let s = sc.pos
      let ok = skip_toml_collection(sc)
      @cst.CstNode::leaf(
        id=ids.alloc(),
        @cst.ArrayNode,
        sc.slice_chars(s, sc.pos),
        has_error=!ok,
      )
    }
    Some('"') | Some('\'') => {
      let s = sc.pos
      let closed = skip_toml_string(sc)
      @cst.CstNode::leaf(
        id=ids.alloc(),
        @cst.StringLiteral,
        sc.slice_chars(s, sc.pos),
        has_error=!closed,
      )
    }
    _ => {
      let s = sc.pos
      while !sc.is_eof() {
        match sc.peek() {
          Some('\n') | Some('\r') | Some('#') => break
          _ => sc.advance()
        }
      }
      let mut end_p = sc.pos
      while end_p > s &&
            (sc.chars[end_p - 1] == ' ' || sc.chars[end_p - 1] == '\t') {
        end_p -= 1
      }
      sc.pos = end_p
      let raw = sc.slice_chars(s, sc.pos)
      @cst.CstNode::leaf(
        id=ids.alloc(),
        @cst.Expr,
        raw,
        has_error=raw.trim().is_empty(),
      )
    }
  }
}

///|
fn parse_toml_inline_table(sc : Scanner, ids : IdGen) -> @cst.CstNode {
  let s_off = sc.byte_offset()
  sc.advance() // '{'
  let children : Array[@cst.CstNode] = [
    @cst.CstNode::leaf(id=ids.alloc(), @cst.Punctuation, "{"),
  ]
  let mut has_err = false
  while !sc.is_eof() {
    let triv = collect_toml_trivia(sc)
    if @cst.render_trivia(triv).contains("\n") {
      has_err = true
    }
    if sc.peek() == Some('}') {
      sc.advance()
      // If a comma immediately preceded `}`, TOML 1.0 forbids trailing commas in inline tables
      if children.length() >= 2 &&
        children[children.length() - 1].kind == @cst.Punctuation &&
        children[children.length() - 1].text == "," {
        has_err = true
      }
      children.push(
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.Punctuation,
          "}",
          leading_trivia=triv,
        ),
      )
      return @cst.CstNode::interior(
        id=ids.alloc(),
        @cst.ObjectNode,
        children,
        ordering=@cst.CommutativeByKey,
        span=@cst.ByteSpan::new(s_off, sc.byte_offset()),
        has_error=has_err,
      )
    }
    let k_start = sc.pos
    while !sc.is_eof() {
      match sc.peek() {
        Some('=') | Some('}') | Some(',') | Some('\n') => break
        Some('"') | Some('\'') => {
          let _ = skip_toml_string(sc)
        }
        _ => sc.advance()
      }
    }
    let k_raw = sc.slice_chars(k_start, sc.pos)
    if sc.peek() != Some('=') {
      has_err = true
      if sc.pos == k_start && !sc.is_eof() {
        sc.advance()
      }
      children.push(
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.ErrorFragment,
          sc.slice_chars(k_start, sc.pos),
          leading_trivia=triv,
          has_error=true,
        ),
      )
      continue
    }
    let (k_canon, k_ok) = match @config_model.parse_toml_key_segments(k_raw) {
      Ok(segs) => (encode_toml_key_path(segs), true)
      Err(_) => (k_raw.trim().to_owned(), false)
    }
    if !k_ok {
      has_err = true
    }
    sc.advance() // '='
    let eq_sp = match sc.consume_spaces() {
      Some(sp) => [sp]
      None => []
    }
    let v_start = sc.pos
    while !sc.is_eof() {
      match sc.peek() {
        Some(',') | Some('}') | Some('\n') => break
        Some('[') | Some('{') => {
          let ok = skip_toml_collection(sc)
          if !ok {
            has_err = true
          }
        }
        Some('"') | Some('\'') => {
          let ok = skip_toml_string(sc)
          if !ok {
            has_err = true
          }
        }
        _ => sc.advance()
      }
    }
    let mut v_end = sc.pos
    while v_end > v_start &&
          (sc.chars[v_end - 1] == ' ' || sc.chars[v_end - 1] == '\t') {
      v_end -= 1
    }
    sc.pos = v_end
    let v_raw = sc.slice_chars(v_start, sc.pos)
    let entry = @cst.CstNode::interior(
      id=ids.alloc(),
      @cst.ObjectEntry,
      [
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.Identifier,
          k_raw,
          has_error=!k_ok,
        ),
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.Operator,
          "=",
          trailing_trivia=eq_sp,
        ),
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.Expr,
          v_raw,
          has_error=v_raw.trim().is_empty(),
        ),
      ],
      signature=Some("key:" + k_canon),
      leading_trivia=triv,
    )
    children.push(entry)
    let after_sp = collect_toml_trivia(sc)
    if @cst.render_trivia(after_sp).contains("\n") {
      has_err = true
    }
    if sc.peek() == Some(',') {
      sc.advance()
      children.push(
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.Punctuation,
          ",",
          leading_trivia=after_sp,
        ),
      )
    } else if sc.peek() == Some('}') {
      sc.advance()
      children.push(
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.Punctuation,
          "}",
          leading_trivia=after_sp,
        ),
      )
      return @cst.CstNode::interior(
        id=ids.alloc(),
        @cst.ObjectNode,
        children,
        ordering=@cst.CommutativeByKey,
        span=@cst.ByteSpan::new(s_off, sc.byte_offset()),
        has_error=has_err,
      )
    }
  }
  @cst.CstNode::interior(
    id=ids.alloc(),
    @cst.ObjectNode,
    children,
    ordering=@cst.CommutativeByKey,
    span=@cst.ByteSpan::new(s_off, sc.byte_offset()),
    has_error=true,
  )
}
