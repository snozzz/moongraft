///|
/// Parse a configuration file according to `lang` (`Json`, `Toml`, `Yaml`).
pub fn parse_config_strict(
  source : String,
  lang : @cst.Language,
) -> Result[ConfigValue, String] {
  match lang {
    @cst.Json => parse_json_strict(source)
    @cst.Toml => parse_toml_strict(source)
    @cst.Yaml => parse_yaml_strict(source)
    _ => Err("Language '\{lang.slug()}' is not a structured data config format")
  }
}

///|
/// Validate a configuration document against its strict format specification.
pub fn validate_config_strict(
  source : String,
  lang : @cst.Language,
) -> ConfigValidationReport {
  match parse_config_strict(source, lang) {
    Ok(MultiDocVal(docs)) =>
      {
        valid: true,
        language: lang,
        document_count: docs.length(),
        errors: [],
      }
    Ok(_) => { valid: true, language: lang, document_count: 1, errors: [], }
    Err(e) => { valid: false, language: lang, document_count: 0, errors: [e], }
  }
}

///|
/// Compute path-level semantic differences between two `ConfigValue` trees.
pub fn diff_config_values(
  old_val : ConfigValue,
  new_val : ConfigValue,
  prefix~ : String = "",
) -> Array[ConfigPathChange] {
  let out : Array[ConfigPathChange] = []
  collect_diff(old_val, new_val, prefix, out)
  out
}

///|
fn join_path(prefix : String, seg : String) -> String {
  let escaped = if seg.is_empty() ||
    seg.contains(".") ||
    seg.contains(" ") ||
    seg.contains("/") ||
    seg.contains("[") ||
    seg.contains("]") ||
    seg.contains("\"") ||
    seg.contains("\\") ||
    seg.contains("\n") ||
    seg.contains("\t") ||
    seg.contains("\r") {
    StrVal(seg).canonical_repr()
  } else {
    seg
  }
  if prefix.is_empty() {
    escaped
  } else {
    prefix + "." + escaped
  }
}

///|
fn collect_diff(
  old_v : ConfigValue,
  new_v : ConfigValue,
  path : String,
  out : Array[ConfigPathChange],
) -> Unit {
  if old_v.semantic_eq(new_v) {
    return
  }
  match (old_v, new_v) {
    (MapVal(om), MapVal(nm)) => {
      let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
      for p in om {
        seen.set(p.0, true)
        let sub = join_path(path, p.0)
        match map_lookup(nm, p.0) {
          Some(nv) => collect_diff(p.1, nv, sub, out)
          None =>
            out.push({
              kind: Removed,
              path: sub,
              old_value: Some(p.1.canonical_repr()),
              new_value: None,
            })
        }
      }
      for p in nm {
        if !seen.contains(p.0) {
          let sub = join_path(path, p.0)
          out.push({
            kind: Added,
            path: sub,
            old_value: None,
            new_value: Some(p.1.canonical_repr()),
          })
        }
      }
    }
    (MultiDocVal(od), MultiDocVal(nd)) => {
      let max_len = if od.length() > nd.length() {
        od.length()
      } else {
        nd.length()
      }
      for i = 0; i < max_len; i = i + 1 {
        let doc_path = if path.is_empty() {
          "doc[\{i}]"
        } else {
          "\{path}.doc[\{i}]"
        }
        if i >= od.length() {
          out.push({
            kind: Added,
            path: doc_path,
            old_value: None,
            new_value: Some(nd[i].canonical_repr()),
          })
        } else if i >= nd.length() {
          out.push({
            kind: Removed,
            path: doc_path,
            old_value: Some(od[i].canonical_repr()),
            new_value: None,
          })
        } else {
          collect_diff(od[i], nd[i], doc_path, out)
        }
      }
    }
    _ => {
      let p = if path.is_empty() { "$" } else { path }
      out.push({
        kind: Modified,
        path: p,
        old_value: Some(old_v.canonical_repr()),
        new_value: Some(new_v.canonical_repr()),
      })
    }
  }
}

///|
/// Parse all four configurations and compare supported semantic values.
/// Non-config source languages skip this stage of the structural merger.
pub fn verify_3way_config_conservation(
  base_src : String,
  left_src : String,
  right_src : String,
  merged_src : String,
  lang : @cst.Language,
) -> (Bool, Array[String]) {
  match lang {
    @cst.Json | @cst.Toml | @cst.Yaml => ()
    _ => return (true, [])
  }

  let vm = match parse_config_strict(merged_src, lang) {
    Ok(v) => v
    Err(e) => return (false, ["Merged config failed strict validation: " + e])
  }
  let vb = match parse_config_strict(base_src, lang) {
    Ok(v) => v
    Err(e) => return (false, ["Base config failed strict validation: " + e])
  }
  let vl = match parse_config_strict(left_src, lang) {
    Ok(v) => v
    Err(e) => return (false, ["Left config failed strict validation: " + e])
  }
  let vr = match parse_config_strict(right_src, lang) {
    Ok(v) => v
    Err(e) => return (false, ["Right config failed strict validation: " + e])
  }

  let issues : Array[String] = []
  check_conservation_node("$", vb, vl, vr, vm, issues)
  (issues.is_empty(), issues)
}

///|
/// Return the stable identity and value of every mapping item in an array.
/// The returned array deliberately preserves the source order.  A map keyed by
/// `name`/`id` is insufficient here because YAML sequence order is semantic and
/// carries insertion-position information.
fn extract_unique_item_keys(
  items : Array[ConfigValue],
) -> Array[(String, ConfigValue)]? {
  let out : Array[(String, ConfigValue)] = []
  let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  for it in items {
    match it {
      MapVal(entries) => {
        let key_opt = match map_lookup(entries, "name") {
          Some(StrVal(s)) =>
            if !s.is_empty() {
              Some("name=" + s)
            } else {
              None
            }
          _ =>
            match map_lookup(entries, "id") {
              Some(StrVal(s)) =>
                if !s.is_empty() {
                  Some("id=" + s)
                } else {
                  None
                }
              Some(IntVal(n)) => Some("id=" + n.to_string())
              _ => None
            }
        }
        match key_opt {
          Some(k) => {
            if seen.contains(k) {
              return None
            }
            seen.set(k, true)
            out.push((k, it))
          }
          None => return None
        }
      }
      _ => return None
    }
  }
  Some(out)
}

///|
/// Find an item in an identity-preserving sequence.
fn keyed_item_lookup(
  items : Array[(String, ConfigValue)],
  key : String,
) -> ConfigValue? {
  for item in items {
    if item.0 == key {
      return Some(item.1)
    }
  }
  None
}

///|
/// Return the identity sequence only.
fn keyed_item_keys(items : Array[(String, ConfigValue)]) -> Array[String] {
  let out : Array[String] = []
  for item in items {
    out.push(item.0)
  }
  out
}

///|
fn array_has_key(keys : Array[String], key : String) -> Bool {
  for k in keys {
    if k == key {
      return true
    }
  }
  false
}

///|
fn array_index_of_key(keys : Array[String], key : String) -> Int32? {
  for i = 0; i < keys.length(); i = i + 1 {
    if keys[i] == key {
      return Some(i)
    }
  }
  None
}

///|
/// Check that `candidate` preserves the order of all keys that are available
/// in both sequences.  Keys deleted by the other side are intentionally
/// skipped.  The per-key conservation checks decide whether that deletion is
/// legal.
fn keyed_sequence_is_subsequence(
  expected : Array[String],
  candidate : Array[String],
) -> Bool {
  let mut next = 0
  for key in expected {
    match array_index_of_key(candidate, key) {
      Some(i) => {
        if i < next {
          return false
        }
        next = i + 1
      }
      None => ()
    }
  }
  true
}

///|
/// Compare a branch's layout with the base after removing keys the branch
/// deleted.  A value-only edit therefore leaves the layout unchanged, while a
/// reorder or insertion becomes an explicit order constraint.
fn keyed_layout_changed(
  base_keys : Array[String],
  branch_keys : Array[String],
) -> Bool {
  let base_survivors : Array[String] = []
  for key in base_keys {
    if array_has_key(branch_keys, key) {
      base_survivors.push(key)
    }
  }
  if base_survivors.length() != branch_keys.length() {
    return true
  }
  for i = 0; i < branch_keys.length(); i = i + 1 {
    if branch_keys[i] != base_survivors[i] {
      return true
    }
  }
  false
}

///|
fn check_keyed_array_conservation(
  path : String,
  base : Array[(String, ConfigValue)],
  left : Array[(String, ConfigValue)],
  right : Array[(String, ConfigValue)],
  merged : Array[(String, ConfigValue)],
  issues : Array[String],
) -> Unit {
  let base_keys = keyed_item_keys(base)
  let left_keys = keyed_item_keys(left)
  let right_keys = keyed_item_keys(right)
  let merged_keys = keyed_item_keys(merged)

  let left_layout_changed = keyed_layout_changed(base_keys, left_keys)
  let right_layout_changed = keyed_layout_changed(base_keys, right_keys)
  // If neither branch changed layout, a candidate reorder is an unrequested
  // mutation. Once a branch explicitly reorders or inserts, its sequence is
  // the authoritative order constraint and the untouched base order must not
  // veto that valid edit.
  if !left_layout_changed &&
    !right_layout_changed &&
    !keyed_sequence_is_subsequence(base_keys, merged_keys) {
    issues.push("Keyed YAML sequence reordered surviving base items at \{path}")
  }
  // A branch that inserted or reordered items contributes an insertion/order
  // constraint.  A value-only branch must not prevent the other side from
  // reordering the sequence.
  if left_layout_changed &&
    !keyed_sequence_is_subsequence(left_keys, merged_keys) {
    issues.push(
      "Left YAML sequence insertion/order was not preserved at \{path}",
    )
  }
  if right_layout_changed &&
    !keyed_sequence_is_subsequence(right_keys, merged_keys) {
    issues.push(
      "Right YAML sequence insertion/order was not preserved at \{path}",
    )
  }

  let all_keys : Array[String] = []
  let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  for keys in [base_keys, left_keys, right_keys, merged_keys] {
    for key in keys {
      if !seen.contains(key) {
        seen.set(key, true)
        all_keys.push(key)
      }
    }
  }
  for key in all_keys {
    let sub = path + "[" + key + "]"
    match
      (
        keyed_item_lookup(base, key),
        keyed_item_lookup(left, key),
        keyed_item_lookup(right, key),
        keyed_item_lookup(merged, key),
      ) {
      (Some(b), Some(l), Some(r), Some(m)) =>
        check_conservation_node(sub, b, l, r, m, issues)
      (Some(_), Some(_), Some(_), None) =>
        issues.push(
          "Existing keyed sequence item unexpectedly dropped at \{sub}",
        )
      (Some(b), None, Some(r), m_opt) =>
        if b.semantic_eq(r) {
          if m_opt != None {
            issues.push(
              "Left deletion of keyed sequence item was not preserved at \{sub}",
            )
          }
        } else {
          issues.push("Delete-modify conflict silently resolved at \{sub}")
        }
      (Some(b), Some(l), None, m_opt) =>
        if b.semantic_eq(l) {
          if m_opt != None {
            issues.push(
              "Right deletion of keyed sequence item was not preserved at \{sub}",
            )
          }
        } else {
          issues.push("Modify-delete conflict silently resolved at \{sub}")
        }
      (Some(_), None, None, m_opt) =>
        if m_opt != None {
          issues.push(
            "Keyed sequence item deleted by both branches reappeared at \{sub}",
          )
        }
      (None, Some(l), None, Some(m)) =>
        if !m.semantic_eq(l) {
          issues.push("Left newly added keyed item altered at \{sub}")
        }
      (None, Some(_), None, None) =>
        issues.push("Left newly added keyed item lost at \{sub}")
      (None, None, Some(r), Some(m)) =>
        if !m.semantic_eq(r) {
          issues.push("Right newly added keyed item altered at \{sub}")
        }
      (None, None, Some(_), None) =>
        issues.push("Right newly added keyed item lost at \{sub}")
      (None, Some(l), Some(r), Some(m)) =>
        if l.semantic_eq(r) {
          if !m.semantic_eq(l) {
            issues.push("Identical concurrent keyed addition altered at \{sub}")
          }
        } else {
          match (l, r, m) {
            (MapVal(_), MapVal(_), MapVal(_)) =>
              check_conservation_node(sub, MapVal([]), l, r, m, issues)
            _ =>
              issues.push(
                "Conflicting concurrent keyed additions silently merged at \{sub}",
              )
          }
        }
      (None, Some(_), Some(_), None) =>
        issues.push("Concurrent keyed sequence addition lost at \{sub}")
      (None, None, None, Some(_)) =>
        issues.push("Phantom keyed sequence item synthesized at \{sub}")
      (None, None, None, None) => ()
    }
  }
}

///|
/// An unchanged side can short-circuit a whole subtree. When that subtree
/// differs, report the affected paths rather than just the document root.
fn check_expected_value(
  path : String,
  expected : ConfigValue,
  actual : ConfigValue,
  reason : String,
  issues : Array[String],
) -> Unit {
  if !expected.semantic_eq(actual) {
    for change in diff_config_values(expected, actual, prefix=path) {
      issues.push(reason + " at " + change.path)
    }
  }
}

///|
fn check_conservation_node(
  path : String,
  vb : ConfigValue,
  vl : ConfigValue,
  vr : ConfigValue,
  vm : ConfigValue,
  issues : Array[String],
) -> Unit {
  if vl.semantic_eq(vr) {
    check_expected_value(path, vl, vm, "Identical branch value altered", issues)
    return
  }
  if vb.semantic_eq(vl) {
    check_expected_value(
      path, vr, vm, "Right branch modification lost or altered", issues,
    )
    return
  }
  if vb.semantic_eq(vr) {
    check_expected_value(
      path, vl, vm, "Left branch modification lost or altered", issues,
    )
    return
  }

  // Both Left and Right diverged semantically from Base
  match (vb, vl, vr, vm) {
    (MapVal(mb), MapVal(ml), MapVal(mr), MapVal(mm)) => {
      let all_keys : Array[String] = []
      let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
      for list in [mb, ml, mr, mm] {
        for p in list {
          if !seen.contains(p.0) {
            seen.set(p.0, true)
            all_keys.push(p.0)
          }
        }
      }
      for k in all_keys {
        let sub = join_path(path, k)
        match
          (
            map_lookup(mb, k),
            map_lookup(ml, k),
            map_lookup(mr, k),
            map_lookup(mm, k),
          ) {
          (Some(b), Some(l), Some(r), Some(m)) =>
            check_conservation_node(sub, b, l, r, m, issues)
          (Some(_), Some(_), Some(_), None) =>
            issues.push("Existing key unexpectedly dropped at \{sub}")
          (Some(b), None, Some(r), m_opt) =>
            if b.semantic_eq(r) {
              if m_opt != None {
                issues.push("Left deletion of \{sub} was not preserved")
              }
            } else {
              issues.push("Delete-Modify conflict silently resolved at \{sub}")
            }
          (Some(b), Some(l), None, m_opt) =>
            if b.semantic_eq(l) {
              if m_opt != None {
                issues.push("Right deletion of \{sub} was not preserved")
              }
            } else {
              issues.push("Modify-Delete conflict silently resolved at \{sub}")
            }
          (Some(_), None, None, m_opt) =>
            if m_opt != None {
              issues.push("Key deleted by both branches reappeared at \{sub}")
            }
          (None, Some(l), None, Some(m)) =>
            if !m.semantic_eq(l) {
              issues.push("Left newly added value altered at \{sub}")
            }
          (None, Some(_), None, None) =>
            issues.push("Left newly added key lost at \{sub}")
          (None, None, Some(r), Some(m)) =>
            if !m.semantic_eq(r) {
              issues.push("Right newly added value altered at \{sub}")
            }
          (None, None, Some(_), None) =>
            issues.push("Right newly added key lost at \{sub}")
          (None, Some(l), Some(r), Some(m)) =>
            if l.semantic_eq(r) {
              if !m.semantic_eq(l) {
                issues.push("Deduplicated addition altered at \{sub}")
              }
            } else {
              match (l, r, m) {
                (MapVal(_), MapVal(_), MapVal(_)) =>
                  check_conservation_node(sub, MapVal([]), l, r, m, issues)
                _ =>
                  issues.push(
                    "Conflicting concurrent additions silently merged at \{sub}",
                  )
              }
            }
          (None, Some(_), Some(_), None) =>
            issues.push("Concurrent key addition lost at \{sub}")
          (None, None, None, Some(_)) =>
            issues.push("Phantom key synthesized at \{sub}")
          (None, None, None, None) => ()
        }
      }
    }
    (MultiDocVal(db), MultiDocVal(dl), MultiDocVal(dr), MultiDocVal(dm)) =>
      if db.length() == dl.length() &&
        db.length() == dr.length() &&
        db.length() == dm.length() {
        for i = 0; i < db.length(); i = i + 1 {
          check_conservation_node(
            "\{path}[\{i}]",
            db[i],
            dl[i],
            dr[i],
            dm[i],
            issues,
          )
        }
      } else {
        issues.push("YAML multi-document count mismatch at \{path}")
      }
    (NullVal, MapVal(_), MapVal(_), MapVal(_)) =>
      check_conservation_node(path, MapVal([]), vl, vr, vm, issues)
    (ArrayVal(ab), ArrayVal(al), ArrayVal(ar), ArrayVal(am)) =>
      match
        (
          extract_unique_item_keys(ab),
          extract_unique_item_keys(al),
          extract_unique_item_keys(ar),
          extract_unique_item_keys(am),
        ) {
        (Some(kb), Some(kl), Some(kr), Some(km)) =>
          check_keyed_array_conservation(path, kb, kl, kr, km, issues)
        _ =>
          if !verify_unkeyed_array_conservation(ab, al, ar, am) {
            issues.push(
              "Concurrent unkeyed array modification lost, reordered, or corrupted items at \{path}",
            )
          }
      }
    _ =>
      issues.push(
        "Incompatible concurrent scalar/type modifications silently merged at \{path}",
      )
  }
}

///|
fn canonical_sequence(items : Array[ConfigValue]) -> Array[String] {
  let out : Array[String] = []
  for item in items {
    out.push(item.canonical_repr())
  }
  out
}

///|
/// The contents of each original slot after one branch's changes (None
/// denotes deletion), plus insertions in the gaps before slots 0..length.
priv struct SequenceEdits {
  slots : Array[String?]
  gaps : Map[Int32, Array[String]]
}

///|
/// Align a branch on surviving, unique base values. We cannot assign an
/// identity after a move, a deletion among duplicates, or a replacement of
/// one span by a different number of values. Refuse those concurrent edits.
fn align_sequence(
  base : Array[String],
  branch : Array[String],
  positions : Map[String, Int32],
) -> SequenceEdits? {
  let slots : Array[String?] = Array::make(base.length(), None)
  let gaps : Map[Int32, Array[String]] = Map([])
  if base.length() == branch.length() {
    for i, token in branch {
      if token != base[i] && positions.contains(token) {
        return None
      }
      slots[i] = Some(token)
    }
    return Some({ slots, gaps, })
  }
  if positions.length() != base.length() {
    return None
  }
  let mut base_start = 0
  let mut branch_start = 0
  for j = 0; j <= branch.length(); j = j + 1 {
    // The sentinel at EOF also checks trailing deletions and additions.
    let anchor = if j == branch.length() {
      base.length()
    } else {
      match positions.get(branch[j]) {
        Some(i) => i
        None => continue
      }
    }
    if anchor < base_start {
      return None
    }
    let removed = anchor - base_start
    let added = j - branch_start
    if added > 0 {
      if removed == 0 {
        gaps[anchor] = branch[branch_start:j].to_owned()
      } else if removed == added {
        for i = 0; i < added; i = i + 1 {
          slots[base_start + i] = Some(branch[branch_start + i])
        }
      } else {
        return None
      }
    }
    if j < branch.length() {
      slots[anchor] = Some(branch[j])
      base_start = anchor + 1
      branch_start = j + 1
    }
  }
  Some({ slots, gaps, })
}

///|
/// Identical inserts at the same gap appear once. Distinct inserts may
/// interleave, but must preserve branch order. A partially shared group
/// would require guessing which copies to deduplicate.
fn consume_insertions(
  l : Array[String],
  r : Array[String],
  candidate : Array[String],
  start : Int32,
) -> Int32? {
  if l == r || l.is_empty() || r.is_empty() {
    let group = if l.is_empty() { r } else { l }
    for i, token in group {
      if start + i >= candidate.length() || candidate[start + i] != token {
        return None
      }
    }
    return Some(start + group.length())
  }
  let seen : Map[String, Bool] = Map([])
  for token in l {
    seen[token] = true
  }
  for token in r {
    if seen.contains(token) {
      return None
    }
  }
  let mut li = 0
  let mut ri = 0
  while li < l.length() || ri < r.length() {
    let idx = start + li + ri
    if idx >= candidate.length() {
      return None
    }
    if li < l.length() && candidate[idx] == l[li] {
      li += 1
    } else if ri < r.length() && candidate[idx] == r[ri] {
      ri += 1
    } else {
      return None
    }
  }
  Some(start + li + ri)
}

///|
/// Only reached when both revisions diverge from the ancestor and each
/// other. Check the entire proposed sequence, including ordering and counts.
fn verify_unkeyed_array_conservation(
  ab : Array[ConfigValue],
  al : Array[ConfigValue],
  ar : Array[ConfigValue],
  am : Array[ConfigValue],
) -> Bool {
  let base = canonical_sequence(ab)
  let positions : Map[String, Int32] = Map([])
  for i, token in base {
    positions[token] = i
  }
  let left = match align_sequence(base, canonical_sequence(al), positions) {
    Some(edits) => edits
    None => return false
  }
  let right = match align_sequence(base, canonical_sequence(ar), positions) {
    Some(edits) => edits
    None => return false
  }
  // If the same new item was added at different positions there is no
  // single safe insertion point. Duplicating it could run a step twice.
  let insertion_points : Map[String, Int32] = Map([])
  for gaps in [left.gaps, right.gaps] {
    for gap, items in gaps {
      for token in items {
        if insertion_points.get(token).unwrap_or(gap) != gap {
          return false
        }
        insertion_points[token] = gap
      }
    }
  }
  let candidate = canonical_sequence(am)
  let mut next = 0
  for i = 0; i <= base.length(); i = i + 1 {
    if left.gaps.contains(i) || right.gaps.contains(i) {
      next = match
        consume_insertions(
          left.gaps.get(i).unwrap_or([]),
          right.gaps.get(i).unwrap_or([]),
          candidate,
          next,
        ) {
        Some(after) => after
        None => return false
      }
    }
    if i == base.length() {
      break
    }
    let l = left.slots[i]
    let r = right.slots[i]
    let winner = if l == r || r == Some(base[i]) {
      l
    } else if l == Some(base[i]) {
      r
    } else {
      // Includes deletion on one side and replacement on the other.
      return false
    }
    if winner is Some(token) {
      if next >= candidate.length() || candidate[next] != token {
        return false
      }
      next += 1
    }
  }
  next == candidate.length()
}
