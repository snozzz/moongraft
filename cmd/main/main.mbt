///|
fn build_cli() -> @argparse.Command {
  let merge_cmd = @argparse.Command(
    "merge",
    about="Syntax-aware 3-way CST merge (drop-in Git merge.driver)",
    options=[
      @argparse.OptionArg(
        "output",
        short='o',
        long="output",
        about="Write merged output to file (e.g. %A in Git merge driver)",
      ),
      @argparse.OptionArg("out", long="out", about="Alias for --output"),
      @argparse.OptionArg(
        "path",
        short='p',
        long="path",
        about="Logical file path %P for language detection",
      ),
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit language override (moonbit, moon-manifest, json, toml, yaml, ts, py, rs)",
      ),
      @argparse.OptionArg(
        "style",
        short='s',
        long="style",
        about="Conflict marker style: diff3 (default), zdiff3, or merge",
        default_values=["diff3"],
      ),
      @argparse.OptionArg(
        "label",
        short='L',
        long="label",
        action=@argparse.Append,
        about="Conflict labels (up to 3: OURS, BASE, THEIRS)",
      ),
    ],
    flags=[
      @argparse.FlagArg(
        "json",
        long="json",
        about="Emit structured JSON merge report instead of raw merged text",
      ),
    ],
    positionals=[
      @argparse.PositionArg("base", about="Ancestor file (%O)"),
      @argparse.PositionArg("left", about="Current branch file (%A)"),
      @argparse.PositionArg("right", about="Other branch file (%B)"),
    ],
  )

  let solve_cmd = @argparse.Command(
    "solve",
    about="Structurally resolve existing Git conflict markers inside a file",
    options=[
      @argparse.OptionArg(
        "output",
        short='o',
        long="output",
        about="Write resolved output to file",
      ),
      @argparse.OptionArg("out", long="out", about="Alias for --output"),
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit language override",
      ),
      @argparse.OptionArg(
        "style",
        short='s',
        long="style",
        about="Conflict style for any remaining true conflicts",
        default_values=["diff3"],
      ),
    ],
    flags=[
      @argparse.FlagArg(
        "in_place",
        short='i',
        long="in-place",
        about="Rewrite the conflicted file in place",
      ),
      @argparse.FlagArg(
        "json",
        long="json",
        about="Emit JSON resolution summary",
      ),
    ],
    positionals=[
      @argparse.PositionArg("file", about="Path to file with conflict markers"),
    ],
  )

  let diff_cmd = @argparse.Command(
    "diff",
    about="Syntax-aware structural AST diff (detects Moves, Move+Modifies, Reformats)",
    options=[
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit language override",
      ),
    ],
    flags=[@argparse.FlagArg("json", long="json", about="Emit JSON edit list")],
    positionals=[
      @argparse.PositionArg("old", about="Old file path"),
      @argparse.PositionArg("new", about="New file path"),
    ],
  )

  let inspect_cmd = @argparse.Command(
    "inspect",
    about="Dump lossless CST S-expression for a source file",
    options=[
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit language override",
      ),
    ],
    positionals=[@argparse.PositionArg("file", about="Source file to inspect")],
  )

  let bench_cmd = @argparse.Command(
    "bench-suite",
    about="Run built-in 24-case multi-language benchmark comparing MoonGraft vs line diff3",
    flags=[
      @argparse.FlagArg(
        "json",
        long="json",
        about="Emit machine-readable JSON summary",
      ),
    ],
  )

  let setup_cmd = @argparse.Command(
    "setup",
    about="Print Git .gitattributes and .gitconfig snippets for MoonGraft",
  )

  let rename_cmd = @argparse.Command(
    "analyze-renames",
    about="Detect cross-branch declaration renames and stale call-site semantic hazards",
    options=[
      @argparse.OptionArg(
        "path",
        short='p',
        long="path",
        about="Logical file path for language detection",
      ),
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit language override",
      ),
    ],
    flags=[
      @argparse.FlagArg(
        "json",
        long="json",
        about="Emit machine-readable JSON rename & hazard report",
      ),
      @argparse.FlagArg(
        "fail_on_hazard",
        long="fail-on-hazard",
        about="Exit with status 1 when cross-branch stale references are detected",
      ),
    ],
    positionals=[
      @argparse.PositionArg("base", about="Ancestor file (%O)"),
      @argparse.PositionArg("left", about="Current branch file (%A)"),
      @argparse.PositionArg("right", about="Other branch file (%B)"),
    ],
  )

  let validate_cmd = @argparse.Command(
    "validate-config",
    about="Strictly validate JSON, TOML 1.0, or YAML 1.2 configuration files",
    options=[
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit config language override (json, toml, yaml)",
      ),
    ],
    flags=[
      @argparse.FlagArg(
        "json",
        long="json",
        about="Emit JSON validation report",
      ),
    ],
    positionals=[@argparse.PositionArg("file", about="Configuration file path")],
  )

  let verify_cmd = @argparse.Command(
    "verify-merge",
    about="Check a proposed configuration merge for invalid syntax and lost edits without writing files",
    options=[
      @argparse.OptionArg(
        "path",
        short='p',
        long="path",
        about="Logical path (defaults to candidate)",
      ),
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Config language override (json, toml, yaml)",
      ),
    ],
    flags=[
      @argparse.FlagArg(
        "json",
        long="json",
        about="Emit a JSON verification report",
      ),
    ],
    positionals=[
      @argparse.PositionArg("base", about="Common ancestor"),
      @argparse.PositionArg("left", about="Left revision"),
      @argparse.PositionArg("right", about="Right revision"),
      @argparse.PositionArg("candidate", about="Proposed merged file"),
    ],
  )

  let cfg_diff_cmd = @argparse.Command(
    "config-diff",
    about="Compute semantic path-level diff between two JSON/TOML/YAML configs",
    options=[
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit config language override (json, toml, yaml)",
      ),
    ],
    flags=[
      @argparse.FlagArg("json", long="json", about="Emit JSON path-change list"),
    ],
    positionals=[
      @argparse.PositionArg("old", about="Old configuration file"),
      @argparse.PositionArg("new", about="New configuration file"),
    ],
  )

  let cherry_pick_cmd = @argparse.Command(
    "cherry-pick",
    about="Structurally cherry-pick AST & config changes from (base -> commit) onto target",
    options=[
      @argparse.OptionArg(
        "output",
        short='o',
        long="output",
        about="Write cherry-picked output to file",
      ),
      @argparse.OptionArg("out", long="out", about="Alias for --output"),
      @argparse.OptionArg(
        "path",
        short='p',
        long="path",
        about="Logical file path for language detection",
      ),
      @argparse.OptionArg(
        "lang",
        long="lang",
        about="Explicit language override",
      ),
      @argparse.OptionArg(
        "style",
        short='s',
        long="style",
        about="Conflict marker style: diff3 (default), zdiff3, or merge",
        default_values=["diff3"],
      ),
    ],
    flags=[
      @argparse.FlagArg(
        "json",
        long="json",
        about="Emit JSON cherry-pick report",
      ),
    ],
    positionals=[
      @argparse.PositionArg("base", about="Commit parent file"),
      @argparse.PositionArg("commit", about="Commit modified file"),
      @argparse.PositionArg("target", about="Target branch file"),
    ],
  )

  @argparse.Command(
    "moongraft",
    version="0.4.0",
    about="MoonGraft: Syntax-aware 3-way CST merge engine, strict config guard & Git merge driver",
    subcommand_required=true,
    arg_required_else_help=true,
    subcommands=[
      merge_cmd, solve_cmd, diff_cmd, cherry_pick_cmd, validate_cmd, verify_cmd,
      cfg_diff_cmd, inspect_cmd, rename_cmd, bench_cmd, setup_cmd,
    ],
  )
}

///|
fn first_val(m : @argparse.Matches, key : String) -> String? {
  match m.values.get(key) {
    Some(arr) => if !arr.is_empty() { Some(arr[0]) } else { None }
    None => None
  }
}

///|
/// Resolve the canonical output option and its short `--out` compatibility alias.
fn first_output_val(m : @argparse.Matches) -> String? {
  match first_val(m, "output") {
    Some(v) => Some(v)
    None => first_val(m, "out")
  }
}

///|
fn flag_on(m : @argparse.Matches, key : String) -> Bool {
  m.flags.get(key).unwrap_or(false)
}

///|
fn parse_lang_opt(m : @argparse.Matches) -> @cst.Language? {
  match first_val(m, "lang") {
    Some(s) =>
      match @cst.Language::from_slug(s) {
        Some(lang) => Some(lang)
        None => {
          io_eprintln("moongraft: unknown --lang '\{s}'")
          @env.exit(2)
        }
      }
    None => None
  }
}

///|
fn parse_style(m : @argparse.Matches) -> @diff3.ConflictStyle {
  let name = first_val(m, "style").unwrap_or("diff3")
  match @diff3.ConflictStyle::from_str(name) {
    Some(style) => style
    None => {
      io_eprintln("moongraft: unknown --style '\{name}'")
      @env.exit(2)
    }
  }
}

///|
fn main {
  if maybe_init_browser_mode() {
    return
  }
  let raw_args = @env.args()
  // Strip executable / script prefix (`node`, `main.js` or `./moongraft`)
  let user_argv : Array[String] = if raw_args.length() >= 2 &&
    (raw_args[0].has_suffix("node") || raw_args[0].has_suffix("nodejs")) {
    let slice : Array[String] = []
    for i = 2; i < raw_args.length(); i = i + 1 {
      slice.push(raw_args[i])
    }
    slice
  } else if raw_args.length() >= 1 {
    let slice : Array[String] = []
    for i = 1; i < raw_args.length(); i = i + 1 {
      slice.push(raw_args[i])
    }
    slice
  } else {
    []
  }

  let cmd = build_cli()
  match cmd.parse_outcome(argv=user_argv[:]) {
    @argparse.Help(text) => {
      io_print_raw(text)
      if !text.has_suffix("\n") {
        io_print_raw("\n")
      }
    }
    @argparse.Version(ver) => {
      io_print_raw(ver)
      if !ver.has_suffix("\n") {
        io_print_raw("\n")
      }
    }
    @argparse.Failed(err) => {
      io_eprintln("error: " + err.to_string())
      @env.exit(2)
    }
    @argparse.Parsed(matches) =>
      match matches.subcommand {
        Some(("merge", sub)) => run_merge_subcommand(sub)
        Some(("solve", sub)) => run_solve_subcommand(sub)
        Some(("diff", sub)) => run_diff_subcommand(sub)
        Some(("cherry-pick", sub)) => run_cherry_pick_subcommand(sub)
        Some(("verify-merge", sub)) => run_verify_merge_subcommand(sub)
        Some(("validate-config", sub)) => run_validate_config_subcommand(sub)
        Some(("config-diff", sub)) => run_config_diff_subcommand(sub)
        Some(("inspect", sub)) => run_inspect_subcommand(sub)
        Some(("analyze-renames", sub)) => run_analyze_renames_subcommand(sub)
        Some(("bench-suite", sub)) => run_bench_suite_subcommand(sub)
        Some(("setup", _)) => {
          io_print_raw("# --- .gitattributes ---\n")
          io_print_raw(@report.generate_gitattributes_snippet())
          io_print_raw("\n# --- .gitconfig / ~/.gitconfig ---\n")
          io_print_raw(@report.generate_gitconfig_snippet())
        }
        _ => io_print_raw(cmd.render_help() + "\n")
      }
  }
}

///|
fn run_merge_subcommand(sub : @argparse.Matches) -> Unit {
  let base_path = first_val(sub, "base").unwrap_or("")
  let left_path = first_val(sub, "left").unwrap_or("")
  let right_path = first_val(sub, "right").unwrap_or("")

  let base_src = match io_read_file(base_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let left_src = match io_read_file(left_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let right_src = match io_read_file(right_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }

  let logical_path = first_val(sub, "path").unwrap_or(left_path)
  let lang_opt = parse_lang_opt(sub)
  let style = parse_style(sub)

  let labels = match sub.values.get("label") {
    Some(ls) =>
      if ls.length() >= 3 {
        // Git merge-driver labels use stable ours/base/theirs names while
        // `%P` supplies the logical path for language detection.
        @diff3.MergeLabels::new(ls[1], ls[0], ls[2])
      } else if ls.length() == 2 {
        @diff3.MergeLabels::new("BASE", ls[0], ls[1])
      } else if ls.length() == 1 {
        @diff3.MergeLabels::new("BASE", ls[0], "THEIRS")
      } else {
        @diff3.MergeLabels::default()
      }
    None => @diff3.MergeLabels::default()
  }

  let result = @moongraft.merge(
    base_src,
    left_src,
    right_src,
    path=logical_path,
    language=lang_opt,
    style~,
    labels~,
  )

  let output_path = first_output_val(sub)
  match output_path {
    Some(out_path) =>
      match io_write_file(out_path, result.merged_text) {
        Ok(_) => ()
        Err(e) => {
          io_eprintln("moongraft: " + e)
          @env.exit(2)
        }
      }
    None => if !flag_on(sub, "json") { io_print_raw(result.merged_text) }
  }

  if flag_on(sub, "json") {
    let j : Json = ToJson::to_json(result)
    io_print_raw(j.stringify(indent=2) + "\n")
  }

  // Standard Git merge driver exit protocol: 0 = clean merge, 1 = conflicts remain
  if !result.is_clean() {
    io_set_failure()
  }
}

///|
fn run_solve_subcommand(sub : @argparse.Matches) -> Unit {
  let file_path = first_val(sub, "file").unwrap_or("")
  let src = match io_read_file(file_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let lang_opt = parse_lang_opt(sub)
  let style = parse_style(sub)
  let solved = @moongraft.solve_conflicts(
    src,
    path=file_path,
    language=lang_opt,
    style~,
  )

  let target_out : String? = if flag_on(sub, "in_place") {
    Some(file_path)
  } else {
    first_output_val(sub)
  }
  match target_out {
    Some(out_p) =>
      match io_write_file(out_p, solved.resolved_text) {
        Ok(_) => ()
        Err(e) => {
          io_eprintln("moongraft: " + e)
          @env.exit(2)
        }
      }
    None => if !flag_on(sub, "json") { io_print_raw(solved.resolved_text) }
  }

  if flag_on(sub, "json") {
    let j : Json = ToJson::to_json(solved)
    io_print_raw(j.stringify(indent=2) + "\n")
  }

  if !solved.is_clean() {
    io_set_failure()
  }
}

///|
fn run_diff_subcommand(sub : @argparse.Matches) -> Unit {
  let old_path = first_val(sub, "old").unwrap_or("")
  let new_path = first_val(sub, "new").unwrap_or("")
  let old_src = match io_read_file(old_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let new_src = match io_read_file(new_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let lang = match parse_lang_opt(sub) {
    Some(l) => l
    None => @lang.detect_language(new_path, content=new_src)
  }
  let edits = @moongraft.structural_diff(
    old_src,
    new_src,
    path=new_path,
    language=Some(lang),
  )
  if flag_on(sub, "json") {
    let j : Json = ToJson::to_json(edits)
    io_print_raw(j.stringify(indent=2) + "\n")
  } else {
    io_print_raw(
      @report.render_structural_diff(old_path, new_path, lang, edits),
    )
  }
}

///|
fn run_inspect_subcommand(sub : @argparse.Matches) -> Unit {
  let file_path = first_val(sub, "file").unwrap_or("")
  let src = match io_read_file(file_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let sexp = @moongraft.inspect_cst_sexp(
    src,
    path=file_path,
    language=parse_lang_opt(sub),
  )
  io_print_raw(sexp)
}

///|
fn run_bench_suite_subcommand(sub : @argparse.Matches) -> Unit {
  let summary = @moongraft.evaluate_corpus()
  if flag_on(sub, "json") {
    let j : Json = ToJson::to_json(summary)
    io_print_raw(j.stringify(indent=2) + "\n")
  } else {
    io_print_raw(@report.render_suite_markdown(summary))
  }
  if !summary.all_assertions_passed {
    io_set_failure()
  }
}

///|
fn run_analyze_renames_subcommand(sub : @argparse.Matches) -> Unit {
  let base_path = first_val(sub, "base").unwrap_or("")
  let left_path = first_val(sub, "left").unwrap_or("")
  let right_path = first_val(sub, "right").unwrap_or("")

  let base_src = match io_read_file(base_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let left_src = match io_read_file(left_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let right_src = match io_read_file(right_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }

  let logical_path = first_val(sub, "path").unwrap_or(left_path)
  let analysis = @moongraft.analyze_renames(
    base_src,
    left_src,
    right_src,
    path=logical_path,
    language=parse_lang_opt(sub),
  )

  if flag_on(sub, "json") {
    let j : Json = ToJson::to_json(analysis)
    io_print_raw(j.stringify(indent=2) + "\n")
  } else {
    if analysis.renames.is_empty() {
      io_print_raw("No declaration renames detected across branches.\n")
    } else {
      io_print_raw("Detected declaration renames:\n")
      for r in analysis.renames {
        io_print_raw(
          "  - [" +
          r.branch +
          "] " +
          r.syntax_kind +
          " `" +
          r.old_identifier +
          "` -> `" +
          r.new_identifier +
          "` (" +
          r.similarity_pct.to_string() +
          "% body Dice similarity)\n",
        )
      }
    }
    if !analysis.hazards.is_empty() {
      io_print_raw("\nSemantic stale-reference hazards:\n")
      for h in analysis.hazards {
        io_print_raw("  ! " + h.suggestion + "\n")
      }
    }
  }

  if flag_on(sub, "fail_on_hazard") && !analysis.hazards.is_empty() {
    io_set_failure()
  }
}

///|
fn run_validate_config_subcommand(sub : @argparse.Matches) -> Unit {
  let file_path = first_val(sub, "file").unwrap_or("")
  let src = match io_read_file(file_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let rep = @moongraft.validate_config(
    src,
    path=file_path,
    language=parse_lang_opt(sub),
  )
  if flag_on(sub, "json") {
    let j : Json = ToJson::to_json(rep)
    io_print_raw(j.stringify(indent=2) + "\n")
  } else if rep.valid {
    io_print_raw(
      "OK: \{file_path} (\{rep.language.slug()}, \{rep.document_count} document(s)) is strictly valid.\n",
    )
  } else {
    io_eprintln("INVALID (\{rep.language.slug()}): " + rep.errors.join("; "))
  }
  if !rep.valid {
    io_set_failure()
  }
}

///|
fn run_verify_merge_subcommand(sub : @argparse.Matches) -> Unit {
  let language = parse_lang_opt(sub)
  fn read_input(key : String) -> String {
    match io_read_file(first_val(sub, key).unwrap_or("")) {
      Ok(s) => s
      Err(e) => {
        io_eprintln("moongraft verify-merge: " + key + ": " + e)
        @env.exit(2)
      }
    }
  }
  let path = first_val(sub, "path").unwrap_or(
    first_val(sub, "candidate").unwrap_or(""),
  )
  let report = @moongraft.verify_config_merge(
    read_input("base"),
    read_input("left"),
    read_input("right"),
    read_input("candidate"),
    path~,
    language~,
  )
  if flag_on(sub, "json") {
    io_print_raw(ToJson::to_json(report).stringify(indent=2) + "\n")
  } else if report.passed {
    io_print_raw(
      "OK: \{path} preserves both branches' configuration changes.\n",
    )
  } else {
    for issue in report.issues {
      io_eprintln("REJECTED: " + issue)
    }
  }
  if !report.passed {
    io_set_failure()
  }
}

///|
fn run_config_diff_subcommand(sub : @argparse.Matches) -> Unit {
  let old_path = first_val(sub, "old").unwrap_or("")
  let new_path = first_val(sub, "new").unwrap_or("")
  let old_src = match io_read_file(old_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let new_src = match io_read_file(new_path) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  match
    @moongraft.semantic_config_diff(
      old_src,
      new_src,
      path=new_path,
      language=parse_lang_opt(sub),
    ) {
    Ok(changes) =>
      if flag_on(sub, "json") {
        let j : Json = ToJson::to_json(changes)
        io_print_raw(j.stringify(indent=2) + "\n")
      } else if changes.is_empty() {
        io_print_raw("No semantic configuration changes.\n")
      } else {
        for chg in changes {
          let sym = match chg.kind {
            @config_model.Added => "+"
            @config_model.Removed => "-"
            @config_model.Modified => "~"
          }
          let detail = match (chg.old_value, chg.new_value) {
            (None, Some(nv)) => nv
            (Some(ov), None) => ov + " -> (deleted)"
            (Some(ov), Some(nv)) => ov + " -> " + nv
            (None, None) => ""
          }
          io_print_raw("[\{sym}] \{chg.path}: \{detail}\n")
        }
      }
    Err(msg) => {
      io_eprintln("moongraft config-diff: " + msg)
      io_set_failure()
    }
  }
}

///|
fn run_cherry_pick_subcommand(sub : @argparse.Matches) -> Unit {
  let base_p = first_val(sub, "base").unwrap_or("")
  let commit_p = first_val(sub, "commit").unwrap_or("")
  let target_p = first_val(sub, "target").unwrap_or("")
  let base_src = match io_read_file(base_p) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let commit_src = match io_read_file(commit_p) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let target_src = match io_read_file(target_p) {
    Ok(s) => s
    Err(e) => {
      io_eprintln("moongraft: " + e)
      @env.exit(2)
    }
  }
  let logical_path = first_val(sub, "path").unwrap_or(target_p)
  let style = parse_style(sub)
  let patch = @moongraft.extract_patch(
    base_src,
    commit_src,
    path=logical_path,
    language=parse_lang_opt(sub),
  )
  let res = @patch.apply_structural_patch(target_src, patch, style~)

  let output_path = first_output_val(sub)
  match output_path {
    Some(out_p) =>
      match io_write_file(out_p, res.merged_text) {
        Ok(_) => ()
        Err(e) => {
          io_eprintln("moongraft: " + e)
          @env.exit(2)
        }
      }
    None => if !flag_on(sub, "json") { io_print_raw(res.merged_text) }
  }
  if flag_on(sub, "json") {
    let j : Json = ToJson::to_json(res)
    io_print_raw(j.stringify(indent=2) + "\n")
  }
  if !res.is_clean() {
    io_set_failure()
  }
}
