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
fn canonical_sequence_equal(
  left : Array[String],
  right : Array[String],
) -> Bool {
  if left.length() != right.length() {
    return false
  }
  for i = 0; i < left.length(); i = i + 1 {
    if left[i] != right[i] {
      return false
    }
  }
  true
}

///|
fn canonical_multiset(items : Array[String]) -> @hashmap.HashMap[String, Int32] {
  let out : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  for item in items {
    out.set(item, out.get(item).unwrap_or(0) + 1)
  }
  out
}

///|
fn canonical_multiset_equal(
  left : @hashmap.HashMap[String, Int32],
  right : @hashmap.HashMap[String, Int32],
) -> Bool {
  let mut ok = true
  left.each(fn(k, v) { if right.get(k).unwrap_or(0) != v { ok = false } })
  right.each(fn(k, v) { if left.get(k).unwrap_or(0) != v { ok = false } })
  ok
}

///|
/// Project a sequence onto a multiset of values.  This gives a deterministic
/// view of the values that survived a deletion on the other branch while still
/// retaining their relative order.
fn project_sequence_to_multiset(
  sequence : Array[String],
  target : @hashmap.HashMap[String, Int32],
) -> Array[String] {
  let remaining : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  target.each(fn(k, v) { remaining.set(k, v) })
  let out : Array[String] = []
  for item in sequence {
    let count = remaining.get(item).unwrap_or(0)
    if count > 0 {
      out.push(item)
      remaining.set(item, count - 1)
    }
  }
  out
}

///|
fn string_sequence_is_subsequence(
  expected : Array[String],
  candidate : Array[String],
) -> Bool {
  let mut next = 0
  for item in candidate {
    if next < expected.length() && expected[next] == item {
      next += 1
    }
  }
  next == expected.length()
}

///|
/// When all branches retain the same array length and no branch reordered the
/// multiset, validate value edits by position.  This catches two branches that
/// replace the same scalar with different values, a conflict that a pure
/// multiset check would otherwise accept as two additions.
fn verify_unkeyed_positional_edits(
  ab : Array[ConfigValue],
  al : Array[ConfigValue],
  ar : Array[ConfigValue],
  am : Array[ConfigValue],
) -> Bool {
  if ab.length() != al.length() || ab.length() != ar.length() {
    return true
  }
  // Two competing replacements must not become two separate insertions.
  if ab.length() != am.length() {
    return false
  }
  let b_tokens = canonical_sequence(ab)
  let l_tokens = canonical_sequence(al)
  let r_tokens = canonical_sequence(ar)
  let left_reordered = canonical_multiset_equal(
      canonical_multiset(b_tokens),
      canonical_multiset(l_tokens),
    ) &&
    !canonical_sequence_equal(b_tokens, l_tokens)
  let right_reordered = canonical_multiset_equal(
      canonical_multiset(b_tokens),
      canonical_multiset(r_tokens),
    ) &&
    !canonical_sequence_equal(b_tokens, r_tokens)
  if left_reordered || right_reordered {
    return true
  }
  for i = 0; i < ab.length(); i = i + 1 {
    let left_changed = !ab[i].semantic_eq(al[i])
    let right_changed = !ab[i].semantic_eq(ar[i])
    if left_changed && right_changed && !al[i].semantic_eq(ar[i]) {
      return false
    }
    let expected = if left_changed {
      al[i]
    } else if right_changed {
      ar[i]
    } else {
      ab[i]
    }
    if !am[i].semantic_eq(expected) {
      return false
    }
  }
  true
}

///|
/// Compute the expected count for one scalar token.  If both branches changed
/// the same token to different counts, the identity of the affected duplicate
/// items is ambiguous, so the safe result is a conflict.
fn expected_unkeyed_count(base : Int32, left : Int32, right : Int32) -> Int32? {
  if base == 0 {
    if left == right {
      Some(left)
    } else {
      Some(left + right)
    }
  } else if left == base && right == base {
    Some(base)
  } else if left == base {
    Some(right)
  } else if right == base {
    Some(left)
  } else if left == right {
    Some(left)
  } else {
    None
  }
}

///|
/// Check that an unkeyed array merge preserves counts, order of surviving
/// values, and insertion positions.  Repeated scalar values are handled by
/// occurrence counts and stable sequence projections.
fn verify_unkeyed_array_conservation(
  ab : Array[ConfigValue],
  al : Array[ConfigValue],
  ar : Array[ConfigValue],
  am : Array[ConfigValue],
) -> Bool {
  if !verify_unkeyed_positional_edits(ab, al, ar, am) {
    return false
  }
  let b_tokens = canonical_sequence(ab)
  let l_tokens = canonical_sequence(al)
  let r_tokens = canonical_sequence(ar)
  let m_tokens = canonical_sequence(am)
  let base_counts = canonical_multiset(b_tokens)
  let left_counts = canonical_multiset(l_tokens)
  let right_counts = canonical_multiset(r_tokens)
  let actual_counts = canonical_multiset(m_tokens)
  let left_reordered = canonical_multiset_equal(base_counts, left_counts) &&
    !canonical_sequence_equal(b_tokens, l_tokens)
  let right_reordered = canonical_multiset_equal(base_counts, right_counts) &&
    !canonical_sequence_equal(b_tokens, r_tokens)
  // An unkeyed scalar has no stable identity across a reorder. Combining that
  // reorder with a value replacement on the other branch would guess which
  // occurrence was edited. Reject the ambiguous candidate and let the merger
  // emit a conflict marker.
  if (left_reordered && !canonical_multiset_equal(base_counts, right_counts)) ||
    (right_reordered && !canonical_multiset_equal(base_counts, left_counts)) {
    return false
  }

  let all_tokens : Array[String] = []
  let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  for counts in [base_counts, left_counts, right_counts, actual_counts] {
    counts.each(fn(k, _) {
      if !seen.contains(k) {
        seen.set(k, true)
        all_tokens.push(k)
      }
    })
  }
  for token in all_tokens {
    let expected = match
      expected_unkeyed_count(
        base_counts.get(token).unwrap_or(0),
        left_counts.get(token).unwrap_or(0),
        right_counts.get(token).unwrap_or(0),
      ) {
      Some(v) => v
      None => return false
    }
    if expected < 0 || actual_counts.get(token).unwrap_or(0) != expected {
      return false
    }
  }

  // Project each branch and the base onto values that survived in the merged
  // result.  Every surviving branch subsequence must appear in the candidate
  // in the same order.  This enforces insertion points and rejects a silent
  // reorder even when the multiset is unchanged.
  let projected_left = project_sequence_to_multiset(l_tokens, actual_counts)
  let projected_right = project_sequence_to_multiset(r_tokens, actual_counts)
  if !string_sequence_is_subsequence(projected_left, m_tokens) ||
    !string_sequence_is_subsequence(projected_right, m_tokens) {
    return false
  }
  true
}
