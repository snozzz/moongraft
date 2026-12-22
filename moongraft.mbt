///|
/// High-level public library entry point: perform syntax-aware 3-way CST merge on `(base, left, right)`.
///
/// # Example
/// ```mbt check
/// test {
///   let base = "import {\n  \"moonbitlang/core/debug\",\n}\n"
///   let ours = "import {\n  \"moonbitlang/core/debug\",\n  \"moonbitlang/core/hashmap\",\n}\n"
///   let theirs = "import {\n  \"moonbitlang/core/debug\",\n  \"moonbitlang/core/json\",\n}\n"
///   let res = @moongraft.merge(base, ours, theirs, path="moon.pkg")
///   inspect(res.conflict_count, content="0")
///   inspect(res.syntax_valid, content="true")
/// }
/// ```
pub fn merge(
  base : String,
  left : String,
  right : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
  labels~ : @diff3.MergeLabels = @diff3.MergeLabels::default(),
) -> @merger.MergeResult {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path, content=left)
  }
  let opts = @merger.MergeOptions::for_language(lang, style~, labels~)
  @merger.merge_3way(base, left, right, opts)
}

///|
/// Resolve inline Git conflict markers (`<<<<<<< / ||||||| / ======= / >>>>>>>`) in `conflicted_text`.
///
/// # Example
/// ```mbt check
/// test {
///   let conflicted = "{\n  \"a\": 1,\n<<<<<<< HEAD\n  \"b\": 2\n=======\n  \"c\": 3\n>>>>>>> branch\n}\n"
///   let solved = @moongraft.solve_conflicts(conflicted, path="config.json")
///   inspect(solved.initial_conflicts, content="1")
///   inspect(solved.remaining_conflicts, content="0")
/// }
/// ```
pub fn solve_conflicts(
  conflicted_text : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
) -> @solver.SolveResult {
  @solver.solve_conflicted_file(
    conflicted_text,
    path~,
    language_override=language,
    style~,
  )
}

///|
/// Compute syntax-aware structural AST edits (including `Moved` and `MovedAndModified` declarations).
///
/// # Example
/// ```mbt check
/// test {
///   let old_src = "{\n  \"a\": 1\n}\n"
///   let new_src = "{\n  \"a\": 1,\n  \"b\": 2\n}\n"
///   let edits = @moongraft.structural_diff(old_src, new_src, path="data.json")
///   inspect(edits.length(), content="1")
/// }
/// ```
pub fn structural_diff(
  old_text : String,
  new_text : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> Array[@matcher.StructuralEdit] {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path, content=new_text)
  }
  let old_cst = @lang.parse_cst(old_text, lang)
  let new_cst = @lang.parse_cst(new_text, lang)
  @matcher.summarize_structural_diff(old_text, old_cst, new_text, new_cst)
}

///|
/// Analyze 3-way branches for declaration renames and cross-branch stale call-site semantic hazards.
pub fn analyze_renames(
  base : String,
  left : String,
  right : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> @refactor.RefactorAnalysis {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path, content=left)
  }
  @refactor.analyze_cross_branch_renames(base, left, right, lang)
}

///|
/// Reconcile `K` parallel AI coding agent file-trees against a shared `base_files` snapshot.
pub fn reconcile_workspaces(
  base_files : Map[String, String],
  agent_trees : Array[Map[String, String]],
  propagate_renames~ : Bool = false,
) -> @workspace.WorkspaceMergePlan {
  @workspace.reconcile_agent_workspaces(
    base_files,
    agent_trees,
    propagate_renames~,
  )
}

///|
/// Parse source into a lossless CST and render its S-expression debug view.
pub fn inspect_cst_sexp(
  source : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> String {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path, content=source)
  }
  let tree = @lang.parse_cst(source, lang)
  @cst.format_sexp(tree)
}

///|
/// Run the built-in 24-case multi-language evaluation benchmark suite.
pub fn evaluate_corpus() -> @report.SuiteSummary {
  @report.run_benchmark_suite()
}

///|
/// Strictly validate a configuration document (`JSON`, `TOML 1.0`, `YAML 1.2`)
/// against specification-level lexical, indentation, table-sealing, and duplicate-key rules.
///
/// # Example
/// ```mbt check
/// test {
///   let ok_rep = @moongraft.validate_config(
///     "[package]\nname = \"demo\"\n",
///     path="Cargo.toml",
///   )
///   inspect(ok_rep.valid, content="true")
///   let bad_rep = @moongraft.validate_config(
///     "serde = { version = \"1.0\", }\n",
///     path="Cargo.toml",
///   )
///   inspect(bad_rep.valid, content="false")
/// }
/// ```
pub fn validate_config(
  source : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> @config_model.ConfigValidationReport {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path, content=source)
  }
  @config_model.validate_config_strict(source, lang)
}

///|
/// Result of checking a proposed configuration merge without changing it.
#derive(Eq, ToJson)
pub(all) struct ConfigMergeReport {
  language : @cst.Language
  passed : Bool
  issues : Array[String]
}

///|
/// Check a candidate produced by a human, Git, or another merge driver.
/// Select the parser by file extension or explicit language. An unknown
/// format cannot establish that edits were preserved.
pub fn verify_config_merge(
  base : String,
  left : String,
  right : String,
  candidate : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> ConfigMergeReport {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path)
  }
  match lang {
    @cst.Json | @cst.Toml | @cst.Yaml => {
      let (passed, issues) = @config_model.verify_3way_config_conservation(
        base, left, right, candidate, lang,
      )
      { language: lang, passed, issues, }
    }
    _ =>
      {
        language: lang,
        passed: false,
        issues: ["Expected a TOML, YAML or JSON configuration path or language"],
      }
  }
}

///|
/// Compute structured path-level semantic differences (`Added`, `Removed`, `Modified`)
/// between two `JSON`, `TOML`, or `YAML` configuration documents.
///
/// # Example
/// ```mbt check
/// test {
///   let d = @moongraft.semantic_config_diff(
///     "port: 80\n",
///     "port: 8080\ntls: true\n",
///     path="app.yaml",
///   )
///   inspect(d is Ok(_), content="true")
/// }
/// ```
pub fn semantic_config_diff(
  old_source : String,
  new_source : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> Result[Array[@config_model.ConfigPathChange], String] {
  let lang = match language {
    Some(l) => l
    None => @lang.detect_language(path, content=new_source)
  }
  let v_old = match @config_model.parse_config_strict(old_source, lang) {
    Ok(v) => v
    Err(e) => return Err("Old config invalid: " + e)
  }
  let v_new = match @config_model.parse_config_strict(new_source, lang) {
    Ok(v) => v
    Err(e) => return Err("New config invalid: " + e)
  }
  Ok(@config_model.diff_config_values(v_old, v_new))
}

///|
/// Extract a portable `StructuralPatch` (CST declaration hunks + semantic config path changes)
/// from `(base -> modified)`.
pub fn extract_patch(
  base : String,
  modified : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
) -> @patch.StructuralPatch {
  @patch.extract_structural_patch(base, modified, path~, language~)
}

///|
/// Apply a `StructuralPatch` onto a diverged `target` revision using 3-way CST & config weaving.
pub fn apply_patch(
  target : String,
  patch : @patch.StructuralPatch,
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
) -> @patch.CherryPickResult {
  @patch.apply_structural_patch(target, patch, style~)
}

///|
/// Perform a syntax-aware 3-way structural cherry-pick of `(commit_base -> commit_modified)`
/// onto `target`.
///
/// # Example
/// ```mbt check
/// test {
///   let c_base = "///|\npub fn f() -> Int {\n  1\n}\n"
///   let c_mod = "///|\npub fn f() -> Int {\n  2\n}\n"
///   let target = "///|\npub fn g() -> Int {\n  10\n}\n\n///|\npub fn f() -> Int {\n  1\n}\n"
///   let cp = @moongraft.cherry_pick(c_base, c_mod, target, path="lib.mbt")
///   inspect(cp.conflict_count, content="0")
///   inspect(cp.syntax_valid, content="true")
/// }
/// ```
pub fn cherry_pick(
  commit_base : String,
  commit_modified : String,
  target : String,
  path~ : StringView = "",
  language~ : @cst.Language? = None,
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
) -> @patch.CherryPickResult {
  @patch.cherry_pick_3way(
    commit_base,
    commit_modified,
    target,
    path~,
    language~,
    style~,
  )
}

///|
/// JSON-in / JSON-out bridge used by the browser playground and external language bindings.
pub fn playground_merge_json(
  path : String,
  base : String,
  left : String,
  right : String,
  style_name : String,
) -> String {
  let style = @diff3.ConflictStyle::from_str(style_name).unwrap_or(@diff3.Diff3)
  let lang = @lang.detect_language(path, content=left)
  let mg_res = merge(base, left, right, path~, language=Some(lang), style~)
  let d3_res = @diff3.merge_lines_diff3(base, left, right, style~)
  let ref_res = analyze_renames(base, left, right, language=Some(lang))
  let sexp = inspect_cst_sexp(mg_res.merged_text, language=Some(lang))
  let payload : Json = {
    "language": lang.slug(),
    "moongraft_text": mg_res.merged_text,
    "moongraft_conflicts": mg_res.conflict_count,
    "diff3_text": d3_res.text,
    "diff3_conflicts": d3_res.conflict_count,
    "syntax_valid": mg_res.syntax_valid,
    "safety_fallback_used": mg_res.safety_fallback_used,
    "events": ToJson::to_json(mg_res.events),
    "renames": ToJson::to_json(ref_res.renames),
    "hazards": ToJson::to_json(ref_res.hazards),
    "merged_cst_sexp": sexp,
  }
  payload.stringify(indent=2)
}
