///|
/// Line record pre-parsed for indentation-sensitive lossless YAML CST construction.
priv struct YamlLine {
  raw : String
  indent : Int32
  has_tab_indent : Bool
  trimmed : String
  is_blank_or_comment : Bool
  is_doc_start : Bool
  is_doc_end : Bool
}

///|
fn split_yaml_lines(source : String) -> Array[YamlLine] {
  let out : Array[YamlLine] = []
  let sc = Scanner::new(source)
  while !sc.is_eof() {
    let raw = sc.consume_to_eol(include_newline=true)
    let mut indent = 0
    let mut has_tab_indent = false
    for ch in raw {
      if ch == ' ' {
        indent += 1
      } else if ch == '\t' {
        has_tab_indent = true
        indent += 2
      } else {
        break
      }
    }
    let trimmed = raw.trim().to_owned()
    let is_doc_start = indent == 0 &&
      (
        trimmed == "---" ||
        trimmed.has_prefix("--- ") ||
        trimmed.has_prefix("---\t") ||
        trimmed.has_prefix("---#")
      )
    let is_doc_end = indent == 0 &&
      (
        trimmed == "..." ||
        trimmed.has_prefix("... ") ||
        trimmed.has_prefix("...\t") ||
        trimmed.has_prefix("...#")
      )
    let is_blank_or_comment = trimmed.is_empty() || trimmed.has_prefix("#")
    out.push({
      raw,
      indent,
      has_tab_indent,
      trimmed,
      is_blank_or_comment,
      is_doc_start,
      is_doc_end,
    })
  }
  out
}

///|
fn yaml_inline_line(raw : String) -> YamlLine {
  let mut indent = 0
  let mut has_tab_indent = false
  for ch in raw {
    if ch == ' ' {
      indent += 1
    } else if ch == '\t' {
      has_tab_indent = true
      indent += 2
    } else {
      break
    }
  }
  let trimmed = raw.trim().to_owned()
  {
    raw,
    indent,
    has_tab_indent,
    trimmed,
    is_blank_or_comment: trimmed.is_empty() || trimmed.has_prefix("#"),
    is_doc_start: false,
    is_doc_end: false,
  }
}

///|
/// Lossless indentation-aware YAML 1.2 CST parser supporting:
/// - Multi-document YAML streams (`---` / `...` document boundaries preserved as distinct `ModuleBlock`s!)
/// - Canonicalized mapping keys (`"port"` == `'port'` == `port`)
/// - Block scalars (`|`, `>`, `|-`, `|+`, `|2`, `| # comment`) with exact whitespace/newline conservation
/// - Structured sequence-of-mappings (`- name: ...\n  run: ...`) and flow collections (`{ ... }`, `[ ... ]`).
pub fn parse_yaml_cst(source : String) -> @cst.CstNode {
  let ids = IdGen::new()
  if source.is_empty() {
    return @cst.CstNode::leaf(id=ids.alloc(), @cst.SourceFile, "")
  }
  let lines = split_yaml_lines(source)
  let has_doc_markers = lines
    .iter()
    .any(fn(l) { l.is_doc_start || l.is_doc_end })

  if !has_doc_markers {
    let (block_node, next_idx) = parse_yaml_block(lines, 0, -1, ids)
    let children : Array[@cst.CstNode] = [block_node]
    if next_idx < lines.length() {
      let rem_buf = StringBuilder()
      let mut has_non_triv = false
      for i = next_idx; i < lines.length(); i = i + 1 {
        if !lines[i].is_blank_or_comment {
          has_non_triv = true
        }
        rem_buf.write_string(lines[i].raw)
      }
      children.push(
        @cst.CstNode::leaf(
          id=ids.alloc(),
          if has_non_triv {
            @cst.ErrorFragment
          } else {
            @cst.RawLine
          },
          rem_buf.to_string(),
          has_error=has_non_triv,
        ),
      )
    }
    let root = @cst.CstNode::interior(
      id=ids.alloc(),
      @cst.SourceFile,
      children,
      span=@cst.ByteSpan::new(0, source.length()),
    )
    let (reindexed, _) = @cst.reindex_tree(root)
    return reindexed
  }

  // Multi-document YAML stream: split cleanly at column-0 `---` / `...` boundaries!
  let doc_nodes : Array[@cst.CstNode] = []
  let n = lines.length()
  let mut idx = 0
  let mut doc_idx = 0

  while idx < n {
    let doc_children : Array[@cst.CstNode] = []
    // Collect any leading blank/comment lines before `---`
    let pre_triv : Array[@cst.Trivia] = []
    while idx < n && lines[idx].is_blank_or_comment {
      let kind = if lines[idx].trimmed.has_prefix("#") {
        @cst.LineComment
      } else {
        @cst.Whitespace
      }
      pre_triv.push(@cst.Trivia::new(kind, lines[idx].raw))
      idx += 1
    }
    if idx >= n {
      if !pre_triv.is_empty() {
        doc_nodes.push(
          @cst.CstNode::leaf(
            id=ids.alloc(),
            @cst.RawLine,
            "",
            leading_trivia=pre_triv,
          ),
        )
      }
      break
    }

    let seg_lines : Array[YamlLine] = []
    if lines[idx].is_doc_start {
      let marker = lines[idx]
      let marker_rest = if marker.raw.length() > 3 {
        marker.raw[3:].to_owned()
      } else {
        ""
      }
      let rest_trimmed = marker_rest.trim().to_owned()
      if !rest_trimmed.is_empty() && !rest_trimmed.has_prefix("#") {
        // Keep the marker and its inline body as separate CST nodes. Their
        // concatenation remains byte-for-byte identical to the original line.
        doc_children.push(
          @cst.CstNode::leaf(
            id=ids.alloc(),
            @cst.Keyword,
            marker.raw[:3].to_owned(),
            leading_trivia=pre_triv,
          ),
        )
        seg_lines.push(yaml_inline_line(marker_rest))
      } else {
        doc_children.push(
          @cst.CstNode::leaf(
            id=ids.alloc(),
            @cst.Keyword,
            marker.raw,
            leading_trivia=pre_triv,
          ),
        )
      }
      idx += 1
    }

    // Slice lines up to next `---` or `...`
    while idx < n && !lines[idx].is_doc_start && !lines[idx].is_doc_end {
      seg_lines.push(lines[idx])
      idx += 1
    }

    if !seg_lines.is_empty() {
      let (body_node, consumed) = parse_yaml_block(seg_lines, 0, -1, ids)
      let body_with_lead = if doc_children.is_empty() && !pre_triv.is_empty() {
        let merged_lead = pre_triv.copy()
        for t in body_node.leading_trivia {
          merged_lead.push(t)
        }
        body_node.with_trivia(leading_trivia=merged_lead)
      } else {
        body_node
      }
      doc_children.push(body_with_lead)
      if consumed < seg_lines.length() {
        let rem = StringBuilder()
        let mut bad = false
        for r = consumed; r < seg_lines.length(); r = r + 1 {
          if !seg_lines[r].is_blank_or_comment {
            bad = true
          }
          rem.write_string(seg_lines[r].raw)
        }
        doc_children.push(
          @cst.CstNode::leaf(
            id=ids.alloc(),
            if bad {
              @cst.ErrorFragment
            } else {
              @cst.RawLine
            },
            rem.to_string(),
            has_error=bad,
          ),
        )
      }
    }

    if idx < n && lines[idx].is_doc_end {
      doc_children.push(
        @cst.CstNode::leaf(id=ids.alloc(), @cst.Punctuation, lines[idx].raw),
      )
      idx += 1
    }

    doc_nodes.push(
      @cst.CstNode::interior(
        id=ids.alloc(),
        @cst.ModuleBlock,
        doc_children,
        ordering=@cst.Sequential,
        signature=Some("yamldoc#" + doc_idx.to_string()),
      ),
    )
    doc_idx += 1
  }

  let root = @cst.CstNode::interior(
    id=ids.alloc(),
    @cst.SourceFile,
    doc_nodes,
    ordering=@cst.Sequential,
    span=@cst.ByteSpan::new(0, source.length()),
  )
  let (reindexed, _) = @cst.reindex_tree(root)
  reindexed
}

///|
fn parse_yaml_block(
  lines : Array[YamlLine],
  start_idx : Int32,
  parent_indent : Int32,
  ids : IdGen,
) -> (@cst.CstNode, Int32) {
  let n = lines.length()
  let mut probe = start_idx
  while probe < n && lines[probe].is_blank_or_comment {
    probe += 1
  }
  if probe >= n || lines[probe].indent <= parent_indent {
    let triv : Array[@cst.Trivia] = []
    for i = start_idx; i < probe; i = i + 1 {
      let kind = if lines[i].trimmed.has_prefix("#") {
        @cst.LineComment
      } else {
        @cst.Whitespace
      }
      triv.push(@cst.Trivia::new(kind, lines[i].raw))
    }
    return (
      @cst.CstNode::leaf(id=ids.alloc(), @cst.RawLine, "", leading_trivia=triv),
      probe,
    )
  }

  let block_indent = lines[probe].indent
  let is_seq = lines[probe].trimmed == "-" ||
    lines[probe].trimmed.has_prefix("- ")
  if is_seq {
    parse_yaml_sequence(lines, start_idx, block_indent, ids)
  } else if lines[probe].trimmed.has_prefix("{") &&
    lines[probe].trimmed.has_suffix("}") {
    // A flow mapping is also a valid document root.  Keeping its entries as
    // an ObjectNode lets `--- {a: 1}` participate in structural merging.
    match parse_yaml_inline_flow_map_cst(lines[probe].raw, ids) {
      Some(flow) => (flow, probe + 1)
      None => parse_yaml_mapping(lines, start_idx, block_indent, ids)
    }
  } else if lines[probe].trimmed.has_prefix("[") &&
    lines[probe].trimmed.has_suffix("]") {
    (
      @cst.CstNode::leaf(id=ids.alloc(), @cst.SequenceItem, lines[probe].raw),
      probe + 1,
    )
  } else {
    parse_yaml_mapping(lines, start_idx, block_indent, ids)
  }
}

///|
fn extract_yaml_key(trimmed : String) -> (String, String, Bool)? {
  match @config_model.split_yaml_key_colon(trimmed) {
    Some((raw_k, rhs)) =>
      match @config_model.canonicalize_yaml_key(raw_k) {
        Ok(canon_k) => Some((canon_k, rhs, true))
        Err(_) => Some((raw_k, rhs, false))
      }
    None => None
  }
}

///|
fn parse_yaml_inline_flow_map_cst(
  raw_line : String,
  ids : IdGen,
) -> @cst.CstNode? {
  // Split `<prefix_up_to_brace>{<entries>}<suffix_after_brace>`
  let open_idx = match raw_line.find("{") {
    Some(i) => i
    None => return None
  }
  let close_idx = match raw_line.rev_find("}") {
    Some(i) => i
    None => return None
  }
  if close_idx <= open_idx {
    return None
  }
  let prefix = raw_line[:open_idx + 1].to_owned()
  let inner = raw_line[open_idx + 1:close_idx].to_owned()
  let suffix = raw_line[close_idx:].to_owned()
  // Reject nested braces for simple inline flow map CST
  if inner.contains("{") || inner.contains("[") {
    return None
  }
  let children : Array[@cst.CstNode] = [
    @cst.CstNode::leaf(id=ids.alloc(), @cst.Punctuation, prefix),
  ]
  if !inner.trim().is_empty() {
    let parts : Array[String] = []
    for seg in inner.split(",") {
      parts.push(seg.to_owned())
    }
    for i = 0; i < parts.length(); i = i + 1 {
      let part = parts[i]
      if part.trim().is_empty() {
        continue
      }
      let sig_opt = match extract_yaml_key(part.trim().to_owned()) {
        Some((ck, _, true)) => if ck == "<<" { None } else { Some("key:" + ck) }
        _ => None
      }
      // Keep leading spaces in leading_trivia so comma synthesis works cleanly
      let mut sp_len = 0
      for ch in part {
        if ch == ' ' || ch == '\t' {
          sp_len += 1
        } else {
          break
        }
      }
      let lead = if sp_len > 0 {
        [@cst.Trivia::spaces(part[:sp_len].to_owned())]
      } else {
        []
      }
      let body = part[sp_len:].to_owned()
      children.push(
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.ObjectEntry,
          body,
          signature=sig_opt,
          leading_trivia=lead,
        ),
      )
      if i + 1 < parts.length() {
        children.push(@cst.CstNode::leaf(id=ids.alloc(), @cst.Punctuation, ","))
      }
    }
  }
  children.push(@cst.CstNode::leaf(id=ids.alloc(), @cst.Punctuation, suffix))
  Some(
    @cst.CstNode::interior(
      id=ids.alloc(),
      @cst.ObjectNode,
      children,
      ordering=@cst.CommutativeByKey,
    ),
  )
}

///|
fn parse_yaml_mapping(
  lines : Array[YamlLine],
  start_idx : Int32,
  map_indent : Int32,
  ids : IdGen,
) -> (@cst.CstNode, Int32) {
  let n = lines.length()
  let entries : Array[@cst.CstNode] = []
  let mut idx = start_idx

  while idx < n {
    let lead_triv : Array[@cst.Trivia] = []
    let saved = idx
    while idx < n && lines[idx].is_blank_or_comment {
      let kind = if lines[idx].trimmed.has_prefix("#") {
        @cst.LineComment
      } else {
        @cst.Whitespace
      }
      lead_triv.push(@cst.Trivia::new(kind, lines[idx].raw))
      idx += 1
    }
    if idx >= n || lines[idx].indent < map_indent {
      idx = saved
      break
    }
    if lines[idx].has_tab_indent || lines[idx].indent > map_indent {
      entries.push(
        @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.ErrorFragment,
          lines[idx].raw,
          leading_trivia=lead_triv,
          has_error=true,
        ),
      )
      idx += 1
      continue
    }
    if lines[idx].trimmed == "-" || lines[idx].trimmed.has_prefix("- ") {
      idx = saved
      break
    }

    match extract_yaml_key(lines[idx].trimmed) {
      Some((key, inline_val, key_ok)) => {
        // Strip optional `&anchor` prefix when checking if nested block follows
        let mut effective_inline = inline_val
        if effective_inline.has_prefix("&") {
          match effective_inline.find(" ") {
            Some(sp) =>
              effective_inline = effective_inline[sp + 1:].trim().to_owned()
            None => effective_inline = ""
          }
        }

        // Single-line flow map `env: { A: 1, B: 2 }` -> parse as commutative `ObjectNode`!
        if effective_inline.has_prefix("{") && effective_inline.has_suffix("}") {
          match parse_yaml_inline_flow_map_cst(lines[idx].raw, ids) {
            Some(flow_obj) => {
              idx += 1
              entries.push(
                @cst.CstNode::interior(
                  id=ids.alloc(),
                  @cst.MappingEntry,
                  [flow_obj],
                  signature=Some("key:" + key),
                  leading_trivia=lead_triv,
                  has_error=!key_ok,
                ),
              )
              continue
            }
            None => ()
          }
        }

        let header_leaf = @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.KeyValue,
          lines[idx].raw,
          has_error=!key_ok,
        )
        idx += 1
        let entry_children : Array[@cst.CstNode] = [header_leaf]

        if @config_model.parse_yaml_block_scalar_header(effective_inline) !=
          None {
          let scalar_buf = StringBuilder()
          while idx < n {
            if lines[idx].trimmed.is_empty() || lines[idx].indent > map_indent {
              scalar_buf.write_string(lines[idx].raw)
              idx += 1
            } else {
              break
            }
          }
          let s_text = scalar_buf.to_string()
          if !s_text.is_empty() {
            entry_children.push(
              @cst.CstNode::leaf(id=ids.alloc(), @cst.StringLiteral, s_text),
            )
          }
        } else if effective_inline.is_empty() {
          let mut peek_i = idx
          while peek_i < n && lines[peek_i].is_blank_or_comment {
            peek_i += 1
          }
          if peek_i < n && lines[peek_i].indent > map_indent {
            let (nested, after_nested) = parse_yaml_block(
              lines, idx, map_indent, ids,
            )
            entry_children.push(nested)
            idx = after_nested
          }
        } else if (
            effective_inline.has_prefix("[") &&
            !effective_inline.has_suffix("]")
          ) ||
          (
            effective_inline.has_prefix("{") &&
            !effective_inline.has_suffix("}")
          ) {
          // Multiline flow collection `[ ... \n ... ]`
          let flow_buf = StringBuilder()
          let mut depth = 0
          for c in effective_inline {
            if c == '[' || c == '{' {
              depth += 1
            } else if c == ']' || c == '}' {
              depth -= 1
            }
          }
          while idx < n && depth > 0 {
            flow_buf.write_string(lines[idx].raw)
            for c in lines[idx].trimmed {
              if c == '[' || c == '{' {
                depth += 1
              } else if c == ']' || c == '}' {
                depth -= 1
              }
            }
            idx += 1
          }
          let f_txt = flow_buf.to_string()
          if !f_txt.is_empty() {
            entry_children.push(
              @cst.CstNode::leaf(
                id=ids.alloc(),
                @cst.Expr,
                f_txt,
                has_error=depth != 0,
              ),
            )
          }
        } else {
          // Plain multiline continuation lines (without `:` or `- `)
          let cont_buf = StringBuilder()
          while idx < n {
            let mut next = idx
            while next < n && lines[next].trimmed.is_empty() {
              next += 1
            }
            if next == n ||
              lines[next].is_blank_or_comment ||
              lines[next].indent <= map_indent ||
              extract_yaml_key(lines[next].trimmed) != None ||
              lines[next].trimmed == "-" ||
              lines[next].trimmed.has_prefix("- ") {
              break
            }
            // Only consume the blank lines when another content line follows.
            while idx <= next {
              cont_buf.write_string(lines[idx].raw)
              idx += 1
            }
          }
          let c_txt = cont_buf.to_string()
          if !c_txt.is_empty() {
            entry_children.push(
              @cst.CstNode::leaf(id=ids.alloc(), @cst.StringLiteral, c_txt),
            )
          }
        }

        let sig = if key == "<<" { None } else { Some("key:" + key) }
        entries.push(
          @cst.CstNode::interior(
            id=ids.alloc(),
            @cst.MappingEntry,
            entry_children,
            signature=sig,
            leading_trivia=lead_triv,
            has_error=!key_ok,
          ),
        )
      }
      None => {
        entries.push(
          @cst.CstNode::leaf(
            id=ids.alloc(),
            @cst.ErrorFragment,
            lines[idx].raw,
            leading_trivia=lead_triv,
            has_error=true,
          ),
        )
        idx += 1
      }
    }
  }

  (
    @cst.CstNode::interior(
      id=ids.alloc(),
      @cst.MappingNode,
      entries,
      ordering=@cst.CommutativeByKey,
    ),
    idx,
  )
}

///|
fn parse_yaml_sequence(
  lines : Array[YamlLine],
  start_idx : Int32,
  seq_indent : Int32,
  ids : IdGen,
) -> (@cst.CstNode, Int32) {
  let n = lines.length()
  let raw_items : Array[(Array[@cst.Trivia], Int32, Int32, String?)] = []
  let sig_counts : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  let mut idx = start_idx

  while idx < n {
    let lead_triv : Array[@cst.Trivia] = []
    let saved = idx
    while idx < n && lines[idx].is_blank_or_comment {
      let kind = if lines[idx].trimmed.has_prefix("#") {
        @cst.LineComment
      } else {
        @cst.Whitespace
      }
      lead_triv.push(@cst.Trivia::new(kind, lines[idx].raw))
      idx += 1
    }
    if idx >= n || lines[idx].indent < seq_indent {
      idx = saved
      break
    }
    if lines[idx].indent != seq_indent ||
      !(lines[idx].trimmed == "-" || lines[idx].trimmed.has_prefix("- ")) {
      idx = saved
      break
    }

    let item_start = idx
    let first_line = lines[idx]
    let after_dash = if first_line.trimmed.length() >= 2 {
      first_line.trimmed[2:].trim().to_owned()
    } else {
      ""
    }
    let mut cand_sig : String? = match extract_yaml_key(after_dash) {
      Some((k, v, true)) =>
        if (k == "name" || k == "id") && !v.is_empty() {
          Some("item:" + k + "=" + v)
        } else {
          None
        }
      _ => None
    }

    idx += 1
    while idx < n {
      if lines[idx].is_blank_or_comment {
        // Script data may look like trivia right up to the next dash.
        // Include blank lines for |+ and keep indented '#' lines with the item.
        if lines[idx].trimmed.is_empty() || lines[idx].indent > seq_indent {
          idx += 1
          continue
        }
        let mut look = idx
        while look < n && lines[look].is_blank_or_comment {
          look += 1
        }
        if look < n && lines[look].indent > seq_indent {
          idx += 1
          continue
        } else {
          break
        }
      }
      if lines[idx].indent > seq_indent {
        if cand_sig == None {
          match extract_yaml_key(lines[idx].trimmed) {
            Some((k, v, true)) =>
              if (k == "name" || k == "id") && !v.is_empty() {
                cand_sig = Some("item:" + k + "=" + v)
              }
            _ => ()
          }
        }
        idx += 1
      } else {
        break
      }
    }

    match cand_sig {
      Some(s) => sig_counts.set(s, sig_counts.get(s).unwrap_or(0) + 1)
      None => ()
    }
    raw_items.push((lead_triv, item_start, idx, cand_sig))
  }

  let items : Array[@cst.CstNode] = Array(capacity=raw_items.length())
  for tup in raw_items {
    let (lead_triv, i_start, i_end, cand_sig) = tup
    // Only keep `item:...` signature if unique within this sequence!
    let unique_sig = match cand_sig {
      Some(s) =>
        if sig_counts.get(s).unwrap_or(0) == 1 {
          Some(s)
        } else {
          None
        }
      None => None
    }
    let first_ln = lines[i_start]
    let after_dash = if first_ln.trimmed.length() >= 2 {
      first_ln.trimmed[2:].trim().to_owned()
    } else {
      ""
    }
    let starts_with_id_header = match
      (unique_sig, extract_yaml_key(after_dash)) {
      (Some(_), Some((fk, fv, true))) =>
        (fk == "name" || fk == "id") && !fv.is_empty()
      _ => false
    }

    if starts_with_id_header && i_end > i_start + 1 {
      // Parse `- name: build` as fixed tuple `[KeyValue(first_line), MappingNode(rest_props)]`
      // so disjoint edits to `run:` and `env:` inside the same step merge cleanly!
      let sub_lines : Array[YamlLine] = []
      for k = i_start + 1; k < i_end; k = k + 1 {
        sub_lines.push(lines[k])
      }
      let (rest_map, consumed) = parse_yaml_block(sub_lines, 0, seq_indent, ids)
      if consumed == sub_lines.length() && rest_map.kind == @cst.MappingNode {
        let hdr_leaf = @cst.CstNode::leaf(
          id=ids.alloc(),
          @cst.KeyValue,
          first_ln.raw,
        )
        items.push(
          @cst.CstNode::interior(
            id=ids.alloc(),
            @cst.SequenceItem,
            [hdr_leaf, rest_map],
            ordering=@cst.Sequential,
            signature=unique_sig,
            leading_trivia=lead_triv,
          ),
        )
        continue
      }
    }

    let item_lines_buf = StringBuilder()
    for k = i_start; k < i_end; k = k + 1 {
      item_lines_buf.write_string(lines[k].raw)
    }
    items.push(
      @cst.CstNode::leaf(
        id=ids.alloc(),
        @cst.SequenceItem,
        item_lines_buf.to_string(),
        signature=unique_sig,
        leading_trivia=lead_triv,
      ),
    )
  }

  (
    @cst.CstNode::interior(
      id=ids.alloc(),
      @cst.SequenceNode,
      items,
      ordering=@cst.Sequential,
    ),
    idx,
  )
}
