///|
/// Primary 3-way syntax-aware CST merge entry point!
/// 1. Computes baseline line-`diff3` conflict count for side-by-side metrics.
/// 2. Checks algebraic fast-paths (`Left == Right`, `Base == Left`, `Base == Right`).
/// 3. Parses `(Base, Left, Right)` into lossless CSTs and executes recursive structural
///    3-way CST merging (`CommutativeByKey`, `CommutativeBlocks`, `Sequential`, sub-line token merge).
/// 4. Runs the **Post-Merge Syntactic & Duplicate-Key Soundness Gate**: if `MoonGraft` produces
///    a conflict-free output, it re-parses and validates the merged document; if any syntax or
///    duplicate-signature invariant is violated, it safely falls back to `diff3`!
pub fn merge_3way(
  base_text : String,
  left_text : String,
  right_text : String,
  options : MergeOptions,
) -> MergeResult {
  let baseline_d3 = @diff3.merge_lines_diff3(
    base_text,
    left_text,
    right_text,
    style=options.style,
    labels=options.labels,
  )
  let line_conflicts = baseline_d3.conflict_count
  let events : Array[ResolutionEvent] = []

  // Algebraic Law 1: Idempotency (`merge(O, A, A) == A`)
  if left_text == right_text {
    events.push({
      kind: FastPathIdentical,
      target: "file",
      detail: "Left and Right revisions are byte-for-byte identical",
    })
    if should_verify_clean_output(options.language, options.verify_syntax) {
      let (ok, issues) = verify_clean_candidate(
        base_text,
        left_text,
        right_text,
        left_text,
        options.language,
      )
      if !ok {
        events.push({
          kind: SafetyFallbackToDiff3,
          target: "fast-path-identical",
          detail: "Fast-path candidate rejected by syntax/conservation gate (" +
          issues.join("; ") +
          ")",
        })
        return safe_fallback_result(
          base_text,
          left_text,
          right_text,
          baseline_d3.text,
          baseline_d3.conflict_count,
          line_conflicts,
          options,
          events,
        )
      }
    }
    return {
      merged_text: left_text,
      conflict_count: 0,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: true,
      safety_fallback_used: false,
      events,
    }
  }

  // Algebraic Law 2: Identity (`merge(O, O, B) == B` and `merge(O, A, O) == A`)
  if base_text == left_text {
    events.push({
      kind: FastPathTrivialSide,
      target: "file",
      detail: "Left matches Base; fast-forwarded to Right",
    })
    if should_verify_clean_output(options.language, options.verify_syntax) {
      let (ok, issues) = verify_clean_candidate(
        base_text,
        left_text,
        right_text,
        right_text,
        options.language,
      )
      if !ok {
        events.push({
          kind: SafetyFallbackToDiff3,
          target: "fast-path-left-is-base",
          detail: "Fast-path candidate rejected by syntax/conservation gate (" +
          issues.join("; ") +
          ")",
        })
        return safe_fallback_result(
          base_text,
          left_text,
          right_text,
          baseline_d3.text,
          baseline_d3.conflict_count,
          line_conflicts,
          options,
          events,
        )
      }
    }
    return {
      merged_text: right_text,
      conflict_count: 0,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: true,
      safety_fallback_used: false,
      events,
    }
  }
  if base_text == right_text {
    events.push({
      kind: FastPathTrivialSide,
      target: "file",
      detail: "Right matches Base; fast-forwarded to Left",
    })
    if should_verify_clean_output(options.language, options.verify_syntax) {
      let (ok, issues) = verify_clean_candidate(
        base_text,
        left_text,
        right_text,
        left_text,
        options.language,
      )
      if !ok {
        events.push({
          kind: SafetyFallbackToDiff3,
          target: "fast-path-right-is-base",
          detail: "Fast-path candidate rejected by syntax/conservation gate (" +
          issues.join("; ") +
          ")",
        })
        return safe_fallback_result(
          base_text,
          left_text,
          right_text,
          baseline_d3.text,
          baseline_d3.conflict_count,
          line_conflicts,
          options,
          events,
        )
      }
    }
    return {
      merged_text: left_text,
      conflict_count: 0,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: true,
      safety_fallback_used: false,
      events,
    }
  }

  if options.language == @cst.PlainText {
    let pt_d3 = @diff3.merge_lines_diff3(
      base_text,
      left_text,
      right_text,
      style=options.style,
      labels=options.labels,
      enable_subline=options.enable_subline,
    )
    return {
      merged_text: pt_d3.text,
      conflict_count: pt_d3.conflict_count,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: pt_d3.conflict_count == 0,
      safety_fallback_used: false,
      events,
    }
  }

  let base_cst = @lang.parse_cst(base_text, options.language)
  let left_cst = @lang.parse_cst(left_text, options.language)
  let right_cst = @lang.parse_cst(right_text, options.language)

  let input_strict_invalid = match options.language {
    @cst.Json | @cst.Toml | @cst.Yaml =>
      !@config_model.validate_config_strict(base_text, options.language).valid ||
      !@config_model.validate_config_strict(left_text, options.language).valid ||
      !@config_model.validate_config_strict(right_text, options.language).valid
    _ => false
  }

  // If any input already has severe syntax errors before merging, fall back conservatively to `diff3`
  if base_cst.has_error ||
    left_cst.has_error ||
    right_cst.has_error ||
    input_strict_invalid {
    events.push({
      kind: SafetyFallbackToDiff3,
      target: "file",
      detail: "Input revision contained syntax errors; used conservative line diff3",
    })
    return safe_fallback_result(
      base_text,
      left_text,
      right_text,
      baseline_d3.text,
      baseline_d3.conflict_count,
      line_conflicts,
      options,
      events,
    )
  }

  let (merged_cst, cst_conflicts) = merge_cst_node(
    base_cst, left_cst, right_cst, options, events,
  )
  // A CST leaf can begin halfway through a line, e.g. after "port = ".
  // Git and solve both require markers at column zero. Re-render these
  // conflicts from complete lines, never suppressing a structural conflict.
  if cst_conflicts > 0 &&
    (
      options.language == @cst.Toml ||
      options.language == @cst.Yaml ||
      options.language == @cst.Json
    ) {
    events.push({
      kind: SafetyFallbackToDiff3,
      target: "config-conflict",
      detail: "Preserved conflicting configuration edits on complete lines",
    })
    let (text, count) = if line_conflicts > 0 {
      (baseline_d3.text, line_conflicts)
    } else {
      let (node, count) = make_conflict_node(
        base_text, left_text, right_text, options,
      )
      (node.unparse(), count)
    }
    return {
      merged_text: text,
      conflict_count: count,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: false,
      safety_fallback_used: true,
      events,
    }
  }
  let merged_text = merged_cst.unparse()

  if cst_conflicts == 0 &&
    should_verify_clean_output(options.language, options.verify_syntax) {
    let (ok, all_issues) = verify_clean_candidate(
      base_text,
      left_text,
      right_text,
      merged_text,
      options.language,
    )
    if !ok {
      events.push({
        kind: SafetyFallbackToDiff3,
        target: "post-merge-verifier",
        detail: "Post-merge soundness/conservation gate rejected candidate (" +
        all_issues.join("; ") +
        "); fell back conservatively",
      })
      return safe_fallback_result(
        base_text,
        left_text,
        right_text,
        baseline_d3.text,
        baseline_d3.conflict_count,
        line_conflicts,
        options,
        events,
      )
    }
    return {
      merged_text,
      conflict_count: 0,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: true,
      safety_fallback_used: false,
      events,
    }
  }

  {
    merged_text,
    conflict_count: cst_conflicts,
    line_diff3_conflicts: line_conflicts,
    language: options.language,
    syntax_valid: cst_conflicts == 0,
    safety_fallback_used: false,
    events,
  }
}

///|
/// Whether a clean candidate must pass the post-merge safety gate.
///
/// Structured configuration formats are always verified, even when callers
/// disable the optional source-language verifier. A clean TOML/YAML/JSON
/// result must never bypass strict parsing or three-way conservation.
fn should_verify_clean_output(
  language : @cst.Language,
  requested : Bool,
) -> Bool {
  match language {
    @cst.Json | @cst.Toml | @cst.Yaml => true
    _ => requested
  }
}

///|
/// Run the complete clean-output gate for one merge candidate.
fn verify_clean_candidate(
  base_text : String,
  left_text : String,
  right_text : String,
  merged_text : String,
  language : @cst.Language,
) -> (Bool, Array[String]) {
  let (ok_wf, wf_issues) = @lang.verify_well_formed(merged_text, language)
  let (ok_cons, cons_issues) = @config_model.verify_3way_config_conservation(
    base_text, left_text, right_text, merged_text, language,
  )
  let all_issues = wf_issues.copy()
  for ci in cons_issues {
    all_issues.push(ci)
  }
  (ok_wf && ok_cons, all_issues)
}

///|
/// Recursive 3-way CST node merger dispatching on `exact_hash`, `structural_hash`,
/// `CommutativeByKey`, `CommutativeBlocks`, `Sequential`, and leaf token/line `diff3`.
pub fn merge_cst_node(
  base : @cst.CstNode,
  left : @cst.CstNode,
  right : @cst.CstNode,
  options : MergeOptions,
  events : Array[ResolutionEvent],
) -> (@cst.CstNode, Int32) {
  if left.exact_hash == right.exact_hash {
    return (left, 0)
  }
  if base.exact_hash == left.exact_hash {
    return (right, 0)
  }
  if base.exact_hash == right.exact_hash {
    return (left, 0)
  }
  if base.structural_hash == left.structural_hash &&
    base.structural_hash != right.structural_hash {
    return (right, 0)
  }
  if base.structural_hash == right.structural_hash &&
    base.structural_hash != left.structural_hash {
    return (left, 0)
  }

  // Interior container merge (including initially-empty or emptied containers where `text == ""`)
  let is_container_or_empty = fn(n : @cst.CstNode) -> Bool {
    !n.is_leaf() || n.text.is_empty()
  }
  if is_container_or_empty(base) &&
    is_container_or_empty(left) &&
    is_container_or_empty(right) &&
    (!base.is_leaf() || !left.is_leaf() || !right.is_leaf()) &&
    left.kind == right.kind &&
    base.kind == left.kind {
    let recurse = fn(
      b : @cst.CstNode,
      l : @cst.CstNode,
      r : @cst.CstNode,
    ) -> (@cst.CstNode, Int32) {
      merge_cst_node(b, l, r, options, events)
    }
    let ord = if !left.is_leaf() {
      left.ordering
    } else if !right.is_leaf() {
      right.ordering
    } else {
      base.ordering
    }
    match ord {
      @cst.CommutativeByKey | @cst.CommutativeBlocks =>
        return merge_commutative_containers(
          base, left, right, options, events, recurse,
        )
      @cst.Sequential =>
        return merge_sequential_containers(
          base, left, right, options, events, recurse,
        )
    }
  }

  // Leaf or incompatible kind modification: attempt subline/line `diff3`
  let b_txt = base.unparse()
  let l_txt = left.unparse()
  let r_txt = right.unparse()
  let d3 = @diff3.merge_lines_diff3(
    b_txt,
    l_txt,
    r_txt,
    style=options.style,
    labels=options.labels,
    enable_subline=options.enable_subline,
  )
  if d3.subline_resolved > 0 && d3.conflict_count == 0 {
    events.push({
      kind: SublineTokenMerge,
      target: left.signature.unwrap_or(left.kind.label()),
      detail: "Merged disjoint intra-line token changes",
    })
  } else if d3.conflict_count > 0 {
    events.push({
      kind: ConflictLocalized,
      target: left.signature.unwrap_or(left.kind.label()),
      detail: "Localized true conflict to AST leaf span",
    })
  }
  (
    @cst.CstNode::leaf(
      id=0,
      if d3.conflict_count > 0 {
        @cst.ConflictBlock
      } else {
        left.kind
      },
      d3.text,
      signature=left.signature,
      has_error=d3.conflict_count > 0,
    ),
    d3.conflict_count,
  )
}

///|
/// Convenience helper auto-detecting language from `path` and running `merge_3way`.
pub fn merge_files_content(
  path : StringView,
  base_text : String,
  left_text : String,
  right_text : String,
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
  labels~ : @diff3.MergeLabels = @diff3.MergeLabels::default(),
) -> MergeResult {
  let lang = @lang.detect_language(path, content=left_text)
  let opts = MergeOptions::for_language(lang, style~, labels~)
  merge_3way(base_text, left_text, right_text, opts)
}

///|
/// Produce a sound fallback `MergeResult` when CST merging is rejected:
/// - If line `diff3` already flagged conflicts (`baseline_d3.conflict_count > 0`), return `baseline_d3`.
/// - If line `diff3` produced 0 conflicts (non-overlapping lines), verify whether `baseline_d3.text`
///   is itself valid & semantically sound! If NOT (e.g. `serde = "1.0"` at top vs `[dependencies.serde]`
///   at bottom, or `"port": 80` vs `port: 90`), synthesize an explicit conflict hunk so `conflict_count >= 1`
///   and `MoonGraft` NEVER reports clean success on invalid or lossy output!
fn safe_fallback_result(
  base_text : String,
  left_text : String,
  right_text : String,
  d3_text : String,
  d3_conflicts : Int32,
  line_conflicts : Int32,
  options : MergeOptions,
  events : Array[ResolutionEvent],
) -> MergeResult {
  if d3_conflicts > 0 {
    return {
      merged_text: d3_text,
      conflict_count: d3_conflicts,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: false,
      safety_fallback_used: true,
      events,
    }
  }
  let (d3_wf, _) = @lang.verify_well_formed(d3_text, options.language)
  let (d3_cons, _) = @config_model.verify_3way_config_conservation(
    base_text,
    left_text,
    right_text,
    d3_text,
    options.language,
  )
  if d3_wf && d3_cons {
    return {
      merged_text: d3_text,
      conflict_count: 0,
      line_diff3_conflicts: line_conflicts,
      language: options.language,
      syntax_valid: true,
      safety_fallback_used: true,
      events,
    }
  }
  // Synthesize explicit semantic conflict block because even line diff3 produced invalid/lossy config!
  let (cnode, cc) = make_conflict_node(
    base_text, left_text, right_text, options,
  )
  {
    merged_text: cnode.unparse(),
    conflict_count: cc,
    line_diff3_conflicts: line_conflicts,
    language: options.language,
    syntax_valid: false,
    safety_fallback_used: true,
    events,
  }
}
