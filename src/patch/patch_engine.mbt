///|
/// Extract a portable `StructuralPatch` from `(base_source -> modified_source)`.
/// Combines syntax-aware CST GumTree edit extraction with canonical path-level
/// configuration diffs (`Added` / `Removed` / `Modified` paths) for JSON, TOML, and YAML.
pub fn extract_structural_patch(
  base_source : String,
  modified_source : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> StructuralPatch {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path, content=modified_source)
  }
  let base_cst = @lang.parse_cst(base_source, lang)
  let mod_cst = @lang.parse_cst(modified_source, lang)
  let raw_edits = @matcher.summarize_structural_diff(
    base_source, base_cst, modified_source, mod_cst,
  )

  let base_by_sig : @hashmap.HashMap[String, String] = @hashmap.HashMap([])
  let mod_by_sig : @hashmap.HashMap[String, String] = @hashmap.HashMap([])
  collect_signed_snippets(base_cst, base_by_sig)
  collect_signed_snippets(mod_cst, mod_by_sig)

  let hunks : Array[StructuralHunk] = Array(capacity=raw_edits.length())
  for ed in raw_edits {
    let op = match ed.kind {
      @matcher.Inserted => InsertDeclaration
      @matcher.Deleted => DeleteDeclaration
      @matcher.Modified => ModifyDeclaration
      @matcher.Moved => ReorderDeclaration
      @matcher.MovedAndModified => MoveAndModifyDeclaration
      @matcher.FormattingChanged => ReformatDeclaration
    }
    let before_snip = match ed.signature {
      Some(s) => base_by_sig.get(s)
      None => None
    }
    let after_snip = match ed.signature {
      Some(s) => mod_by_sig.get(s)
      None => None
    }
    hunks.push({
      op,
      syntax_kind: ed.syntax_kind,
      signature: ed.signature,
      old_line: ed.old_line,
      new_line: ed.new_line,
      before_snippet: before_snip,
      after_snippet: after_snip,
      summary: ed.summary,
    })
  }

  let config_changes : Array[@config_model.ConfigPathChange] = match lang {
    @cst.Json | @cst.Toml | @cst.Yaml =>
      match
        (
          @config_model.parse_config_strict(base_source, lang),
          @config_model.parse_config_strict(modified_source, lang),
        ) {
        (Ok(vb), Ok(vm)) => @config_model.diff_config_values(vb, vm)
        _ => []
      }
    _ => []
  }

  {
    language: lang,
    path_hint: path.to_owned(),
    base_hash: base_cst.exact_hash,
    modified_hash: mod_cst.exact_hash,
    base_source,
    modified_source,
    hunks,
    config_changes,
  }
}

///|
fn collect_signed_snippets(
  node : @cst.CstNode,
  out : @hashmap.HashMap[String, String],
) -> Unit {
  match node.signature {
    Some(sig) => if !out.contains(sig) { out.set(sig, node.trimmed_source()) }
    None => ()
  }
  for child in node.children {
    collect_signed_snippets(child, out)
  }
}

///|
/// Apply a `StructuralPatch` onto `target_source` using 3-way CST & semantic config weaving
/// (`merge_3way(patch.base_source, target_source, patch.modified_source)`).
/// Because `MoonGraft` matches declarations by signature and subtree structure rather than line
/// offsets, patches apply cleanly even when `target_source` moved functions, reformatted blocks,
/// or added neighboring dependencies/config sections!
pub fn apply_structural_patch(
  target_source : String,
  patch : StructuralPatch,
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
  labels~ : @diff3.MergeLabels = @diff3.MergeLabels::new(
    "PATCH_BASE", "TARGET", "PATCH",
  ),
) -> CherryPickResult {
  let opts = @merger.MergeOptions::for_language(patch.language, style~, labels~)
  let res = @merger.merge_3way(
    patch.base_source,
    target_source,
    patch.modified_source,
    opts,
  )
  let applied = if patch.hunks.is_empty() &&
    patch.base_source != patch.modified_source {
    1
  } else {
    patch.hunks.length()
  }
  {
    merged_text: res.merged_text,
    conflict_count: res.conflict_count,
    line_diff3_conflicts: res.line_diff3_conflicts,
    language: res.language,
    syntax_valid: res.syntax_valid,
    safety_fallback_used: res.safety_fallback_used,
    applied_hunks: if res.conflict_count == 0 {
      applied
    } else {
      0
    },
    events: res.events,
  }
}

///|
/// Perform a 3-way structural cherry-pick of `(commit_base -> commit_modified)` onto `target_source`.
pub fn cherry_pick_3way(
  commit_base : String,
  commit_modified : String,
  target_source : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
) -> CherryPickResult {
  let patch = extract_structural_patch(
    commit_base,
    commit_modified,
    path~,
    language~,
  )
  apply_structural_patch(target_source, patch, style~)
}

///|
/// Format a human-readable Markdown summary of a `StructuralPatch` for CLI inspection and PR reviews.
pub fn format_patch_summary(patch : StructuralPatch) -> String {
  let buf = StringBuilder()
  buf.write_string("## Structural Patch (`")
  buf.write_string(patch.language.slug())
  buf.write_string("`)\n")
  buf.write_string("- **CST Declaration Hunks**: ")
  buf.write_string(patch.hunks.length().to_string())
  buf.write_char('\n')
  for h in patch.hunks {
    buf.write_string("  - ")
    buf.write_string(h.summary)
    buf.write_char('\n')
  }
  if !patch.config_changes.is_empty() {
    buf.write_string("- **Semantic Config Path Changes**: ")
    buf.write_string(patch.config_changes.length().to_string())
    buf.write_char('\n')
    for chg in patch.config_changes {
      let tag = match chg.kind {
        @config_model.Added => "+"
        @config_model.Removed => "-"
        @config_model.Modified => "~"
      }
      buf.write_string("  - `[")
      buf.write_string(tag)
      buf.write_string("]` `")
      buf.write_string(chg.path)
      buf.write_string("`: ")
      match (chg.old_value, chg.new_value) {
        (None, Some(nv)) => buf.write_string(nv)
        (Some(ov), None) => buf.write_string(ov + " -> (deleted)")
        (Some(ov), Some(nv)) => buf.write_string(ov + " -> " + nv)
        (None, None) => ()
      }
      buf.write_char('\n')
    }
  }
  buf.to_string()
}
