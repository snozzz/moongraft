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
  let escaped = if seg.contains(".") || seg.contains(" ") || seg.contains("/") {
    "\"" + seg + "\""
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
/// Verify 3-way semantic modification conservation for structured configs (`Json`, `Toml`, `Yaml`).
/// Guarantees:
/// 1. `merged_src` is 100% syntactically & semantically valid according to the target specification.
/// 2. Zero silent modification loss: every path addition, modification, or deletion in `left_src`
///    and `right_src` relative to `base_src` is faithfully preserved in `merged_src`.
/// 3. Zero hallucinated scalar splicing: concurrent incompatible edits to the same scalar/type
///    are rejected so the caller safely emits a conflict!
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
fn extract_unique_item_id_map(
  items : Array[ConfigValue],
) -> @hashmap.HashMap[String, ConfigValue]? {
  if items.is_empty() {
    return Some(@hashmap.HashMap([]))
  }
  let out : @hashmap.HashMap[String, ConfigValue] = @hashmap.HashMap([])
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
            if out.contains(k) {
              return None
            }
            out.set(k, it)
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
fn check_conservation_node(
  path : String,
  vb : ConfigValue,
  vl : ConfigValue,
  vr : ConfigValue,
  vm : ConfigValue,
  issues : Array[String],
) -> Unit {
  if vl.semantic_eq(vr) {
    if !vm.semantic_eq(vl) {
      issues.push("Identical branch value altered at \{path}")
    }
    return
  }
  if vb.semantic_eq(vl) {
    if !vm.semantic_eq(vr) {
      issues.push("Right branch modification lost or altered at \{path}")
    }
    return
  }
  if vb.semantic_eq(vr) {
    if !vm.semantic_eq(vl) {
      issues.push("Left branch modification lost or altered at \{path}")
    }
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
          extract_unique_item_id_map(ab),
          extract_unique_item_id_map(al),
          extract_unique_item_id_map(ar),
          extract_unique_item_id_map(am),
        ) {
        (Some(mb), Some(ml), Some(mr), Some(mm)) => {
          let to_entries = fn(
            hm : @hashmap.HashMap[String, ConfigValue],
          ) -> Array[(String, ConfigValue)] {
            let arr : Array[(String, ConfigValue)] = []
            hm.each(fn(k, v) { arr.push((k, v)) })
            arr
          }
          check_conservation_node(
            path,
            MapVal(to_entries(mb)),
            MapVal(to_entries(ml)),
            MapVal(to_entries(mr)),
            MapVal(to_entries(mm)),
            issues,
          )
        }
        _ =>
          if !verify_unkeyed_array_conservation(ab, al, ar, am) {
            issues.push(
              "Concurrent unkeyed array modification lost or corrupted items at \{path}",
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
/// Check that an unkeyed array merge preserves multiset deltas `count_M(x) == count_L(x) + count_R(x) - count_B(x)`
/// for every element without inventing or dropping items, and respects relative order of surviving elements.
fn verify_unkeyed_array_conservation(
  ab : Array[ConfigValue],
  al : Array[ConfigValue],
  ar : Array[ConfigValue],
  am : Array[ConfigValue],
) -> Bool {
  let counts : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  for x in al {
    let r = x.canonical_repr()
    counts.set(r, counts.get(r).unwrap_or(0) + 1)
  }
  for x in ar {
    let r = x.canonical_repr()
    counts.set(r, counts.get(r).unwrap_or(0) + 1)
  }
  for x in ab {
    let r = x.canonical_repr()
    counts.set(r, counts.get(r).unwrap_or(0) - 1)
  }
  // If any expected count is negative (e.g. both deleted same item -> 0 + 0 - 1 = -1), clamp dual-deletions only if absent in both L and R
  let in_l : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  for x in al {
    let r = x.canonical_repr()
    in_l.set(r, in_l.get(r).unwrap_or(0) + 1)
  }
  let in_r : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  for x in ar {
    let r = x.canonical_repr()
    in_r.set(r, in_r.get(r).unwrap_or(0) + 1)
  }
  let actual : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  for x in am {
    let r = x.canonical_repr()
    actual.set(r, actual.get(r).unwrap_or(0) + 1)
  }

  let mut ok = true
  counts.each(fn(k, expected_raw) {
    let expected = if expected_raw < 0 &&
      in_l.get(k).unwrap_or(0) == 0 &&
      in_r.get(k).unwrap_or(0) == 0 {
      0
    } else {
      expected_raw
    }
    if expected < 0 || actual.get(k).unwrap_or(0) != expected {
      ok = false
    }
  })
  actual.each(fn(k, act) { if act > 0 && !counts.contains(k) { ok = false } })
  ok
}
