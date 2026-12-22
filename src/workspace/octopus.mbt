///|
/// File-level status in a multi-agent workspace reconciliation plan.
#derive(Eq, @debug.Debug, Hash, ToJson)
pub(all) enum FileMergeStatus {
  Unchanged
  AddedCleanly
  DeletedCleanly
  ModifiedSingleAgent
  MergedStructurallyClean
  ConflictedFile
}

///|
/// Per-file outcome when reconciling 2 or more parallel AI agent workspaces.
#derive(Eq, @debug.Debug, ToJson)
pub(all) struct FileReconcileReport {
  path : String
  language : String
  status : FileMergeStatus
  conflict_count : Int32
  line_diff3_conflicts : Int32
  merged_content : String?
  semantic_hazards : Array[@refactor.SemanticHazard]
}

///|
/// Aggregate result of reconciling `K` parallel agent branches (`Octopus CST Merge`!).
#derive(Eq, @debug.Debug, ToJson)
pub(all) struct WorkspaceMergePlan {
  agent_count : Int32
  total_files : Int32
  clean_files : Int32
  conflicted_files : Int32
  diff3_conflicts_saved : Int32
  merged_files : Map[String, String]
  file_reports : Array[FileReconcileReport]
}

///|
/// Perform N-way Octopus CST Merge on a single file across `K >= 1` parallel agent edits
/// sharing `base_text` as common ancestor!
/// Iteratively folds agent revisions `(acc, agent_i)` over `base_text` while optionally
/// propagating unambiguous symbol renames when `propagate_renames == true`.
pub fn merge_n_way_file(
  path : StringView,
  base_text : String,
  agent_versions : Array[String],
  style~ : @diff3.ConflictStyle = @diff3.Diff3,
  propagate_renames~ : Bool = false,
) -> (@merger.MergeResult, Array[@refactor.SemanticHazard]) {
  let lang = @lang.detect_language(path, content=base_text)
  let opts = @merger.MergeOptions::for_language(lang, style~)
  if agent_versions.is_empty() {
    return (@merger.merge_3way(base_text, base_text, base_text, opts), [])
  }
  if agent_versions.length() == 1 {
    let single = @merger.merge_3way(
      base_text,
      agent_versions[0],
      base_text,
      opts,
    )
    return (single, [])
  }

  let mut acc_text = agent_versions[0]
  let mut total_conflicts = 0
  let mut total_d3_conflicts = 0
  let all_events : Array[@merger.ResolutionEvent] = []
  let all_hazards : Array[@refactor.SemanticHazard] = []
  let mut all_valid = true
  let mut any_fallback = false

  for i = 1; i < agent_versions.length(); i = i + 1 {
    let mut rhs = agent_versions[i]
    let ref_info = @refactor.analyze_cross_branch_renames(
      base_text, acc_text, rhs, lang,
    )
    for h in ref_info.hazards {
      if propagate_renames {
        if h.referencing_branch == "right" {
          let (rewritten, _) = @refactor.rewrite_identifier_lossless(
            rhs,
            h.rename.old_identifier,
            h.rename.new_identifier,
          )
          rhs = rewritten
        } else {
          let (rewritten, _) = @refactor.rewrite_identifier_lossless(
            acc_text,
            h.rename.old_identifier,
            h.rename.new_identifier,
          )
          acc_text = rewritten
        }
      } else {
        all_hazards.push(h)
      }
    }

    let step = @merger.merge_3way(base_text, acc_text, rhs, opts)
    acc_text = step.merged_text
    total_conflicts += step.conflict_count
    total_d3_conflicts += step.line_diff3_conflicts
    if !step.syntax_valid {
      all_valid = false
    }
    if step.safety_fallback_used {
      any_fallback = true
    }
    for ev in step.events {
      all_events.push(ev)
    }
    // If unresolved conflict markers were emitted, stop folding further clean CST passes on broken text
    if step.conflict_count > 0 {
      for k = i + 1; k < agent_versions.length(); k = k + 1 {
        let d3 = @diff3.merge_lines_diff3(
          base_text,
          acc_text,
          agent_versions[k],
          style~,
        )
        acc_text = d3.text
        total_conflicts += d3.conflict_count
        total_d3_conflicts += d3.conflict_count
      }
      break
    }
  }

  (
    {
      merged_text: acc_text,
      conflict_count: total_conflicts,
      line_diff3_conflicts: total_d3_conflicts,
      language: lang,
      syntax_valid: all_valid && total_conflicts == 0,
      safety_fallback_used: any_fallback,
      events: all_events,
    },
    all_hazards,
  )
}

///|
/// Reconcile `K` parallel AI agent file-trees (`Array[Map[String, String]]`) against a
/// common `base_files` snapshot (`Map[String, String]`), handling file creations, deletions,
/// and N-way structural CST file merges across the entire repository!
pub fn reconcile_agent_workspaces(
  base_files : Map[String, String],
  agent_trees : Array[Map[String, String]],
  propagate_renames~ : Bool = false,
) -> WorkspaceMergePlan {
  let path_set : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  for p, _ in base_files {
    path_set.set(p, true)
  }
  for tree in agent_trees {
    for p, _ in tree {
      path_set.set(p, true)
    }
  }

  let all_paths : Array[String] = []
  path_set.each(fn(p, _) { all_paths.push(p) })
  all_paths.sort()

  let merged_files : Map[String, String] = Map([])
  let reports : Array[FileReconcileReport] = []
  let mut clean_files = 0
  let mut conflicted_files = 0
  let mut diff3_saved = 0

  for path in all_paths {
    let base = base_files.get(path)
    let mut deleted = false
    let changes : Array[String] = []
    for tree in agent_trees {
      match tree.get(path) {
        None => if base != None { deleted = true }
        Some(v) => if base != Some(v) { changes.push(v) }
      }
    }
    let sample = if changes.is_empty() {
      base.unwrap_or("")
    } else {
      changes[0]
    }
    let lang = @lang.detect_language(path, content=sample)
    if deleted && changes.is_empty() {
      clean_files += 1
      reports.push({
        path,
        language: lang.slug(),
        status: DeletedCleanly,
        conflict_count: 0,
        line_diff3_conflicts: 0,
        merged_content: None,
        semantic_hazards: [],
      })
      continue
    }
    if deleted {
      // A deletion conflicts with each distinct edited snapshot. Keep all
      // revisions in separate, complete hunks even if they disagree.
      let hunks : Array[@diff3.Hunk3] = []
      let seen : Map[String, Bool] = Map([])
      let original = @diff3.split_lines_lossless(base.unwrap())
      for text in changes {
        if !seen.contains(text) {
          seen[text] = true
          hunks.push(
            @diff3.Conflict(
              base=original,
              left=[],
              right=@diff3.split_lines_lossless(text),
            ),
          )
        }
      }
      let (text, count) = @diff3.render_hunks(
        hunks,
        @diff3.Diff3,
        @diff3.MergeLabels::new("BASE", "DELETED_BY_AGENT", "MODIFIED_BY_AGENT"),
      )
      merged_files[path] = text
      conflicted_files += 1
      reports.push({
        path,
        language: lang.slug(),
        status: ConflictedFile,
        conflict_count: count,
        line_diff3_conflicts: count,
        merged_content: Some(text),
        semantic_hazards: [],
      })
      continue
    }

    // Keep untouched source files byte-for-byte. Configurations must pass
    // validation even when no agent modified the original.
    if changes.is_empty() &&
      lang != @cst.Toml &&
      lang != @cst.Yaml &&
      lang != @cst.Json {
      merged_files[path] = sample
      clean_files += 1
      reports.push({
        path,
        language: lang.slug(),
        status: Unchanged,
        conflict_count: 0,
        line_diff3_conflicts: 0,
        merged_content: Some(sample),
        semantic_hazards: [],
      })
      continue
    }
    let ancestor = match base {
      Some(text) => text
      // An absent JSON file is not a document containing zero bytes.
      // Validate identical additions directly. Independent object creations
      // use an empty object as their common set of keys.
      None if lang == @cst.Json && changes.iter().all(fn(v) { v == sample }) =>
        sample
      None if lang == @cst.Json &&
        changes.iter().all(fn(v) { v.trim_start().has_prefix("{") }) => "{}"
      None => ""
    }
    let (result, hazards) = merge_n_way_file(
      path,
      ancestor,
      changes,
      propagate_renames~,
    )
    merged_files[path] = result.merged_text
    let status = if !result.is_clean() {
      conflicted_files += 1
      ConflictedFile
    } else {
      clean_files += 1
      diff3_saved += result.line_diff3_conflicts
      if base == None {
        AddedCleanly
      } else if changes.is_empty() {
        Unchanged
      } else if changes.length() == 1 {
        ModifiedSingleAgent
      } else {
        MergedStructurallyClean
      }
    }
    reports.push({
      path,
      language: lang.slug(),
      status,
      conflict_count: result.conflict_count,
      line_diff3_conflicts: result.line_diff3_conflicts,
      merged_content: Some(result.merged_text),
      semantic_hazards: hazards,
    })
  }

  {
    agent_count: agent_trees.length(),
    total_files: all_paths.length(),
    clean_files,
    conflicted_files,
    diff3_conflicts_saved: diff3_saved,
    merged_files,
    file_reports: reports,
  }
}
