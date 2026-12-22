///|
test "4-agent parallel Octopus CST merge reconciles MoonBit module and moon.pkg cleanly" {
  let base_ws : Map[String, String] = {
    "moon.pkg": "import {\n  \"moonbitlang/core/debug\",\n}\n",
    "src/lib.mbt": "///|\npub fn core_version() -> String {\n  \"0.1.0\"\n}\n",
  }

  let agent1 : Map[String, String] = {
    "moon.pkg": "import {\n  \"moonbitlang/core/debug\",\n  \"moonbitlang/core/hashmap\",\n}\n",
    "src/lib.mbt": "///|\npub fn core_version() -> String {\n  \"0.1.0\"\n}\n\n///|\npub fn metric_a() -> Int {\n  10\n}\n",
    "src/agent1_only.mbt": "///|\npub fn a1() -> Bool {\n  true\n}\n",
  }

  let agent2 : Map[String, String] = {
    "moon.pkg": "import {\n  \"moonbitlang/core/debug\",\n  \"moonbitlang/core/json\",\n}\n",
    "src/lib.mbt": "///|\npub fn core_version() -> String {\n  \"0.1.0\"\n}\n\n///|\npub fn metric_b() -> Int {\n  20\n}\n",
  }

  let agent3 : Map[String, String] = {
    "moon.pkg": "import {\n  \"moonbitlang/core/debug\",\n  \"moonbitlang/core/argparse\",\n}\n",
    "src/lib.mbt": "///|\npub fn core_version() -> String {\n  \"0.1.0\"\n}\n\n///|\npub fn metric_c() -> Int {\n  30\n}\n",
  }

  let plan = @workspace.reconcile_agent_workspaces(base_ws, [
    agent1, agent2, agent3,
  ])
  assert_eq(plan.agent_count, 3)
  assert_eq(plan.total_files, 3)
  assert_eq(plan.conflicted_files, 0)
  assert_eq(plan.clean_files, 3)
  assert_true(plan.diff3_conflicts_saved >= 2)

  let merged_pkg = plan.merged_files["moon.pkg"]
  assert_true(merged_pkg.contains("\"moonbitlang/core/hashmap\""))
  assert_true(merged_pkg.contains("\"moonbitlang/core/json\""))
  assert_true(merged_pkg.contains("\"moonbitlang/core/argparse\""))

  let merged_lib = plan.merged_files["src/lib.mbt"]
  assert_true(merged_lib.contains("pub fn metric_a()"))
  assert_true(merged_lib.contains("pub fn metric_b()"))
  assert_true(merged_lib.contains("pub fn metric_c()"))
}

///|
test "reconcile_agent_workspaces auto-propagates cross-branch rename when enabled" {
  let base_ws : Map[String, String] = {
    "src/cfg.mbt": "///|\npub fn read_port(s : String) -> Int {\n  if s.is_empty() { 80 } else { 443 }\n}\n",
  }
  let agent_renamer : Map[String, String] = {
    "src/cfg.mbt": "///|\npub fn parse_port(s : String) -> Int {\n  if s.is_empty() { 80 } else { 443 }\n}\n",
  }
  let agent_caller : Map[String, String] = {
    "src/cfg.mbt": "///|\npub fn read_port(s : String) -> Int {\n  if s.is_empty() { 80 } else { 443 }\n}\n\n///|\npub fn default_port() -> Int {\n  read_port(\"\")\n}\n",
  }

  let plan = @workspace.reconcile_agent_workspaces(
    base_ws,
    [agent_renamer, agent_caller],
    propagate_renames=true,
  )
  assert_eq(plan.conflicted_files, 0)
  let out = plan.merged_files["src/cfg.mbt"]
  assert_true(out.contains("pub fn parse_port"))
  assert_true(out.contains("parse_port(\"\")"))
  assert_false(out.contains("read_port(\"\")"))
}

///|
test "single-agent TOML workspace modification goes through the config safety gate" {
  let base_ws : Map[String, String] = {
    "Cargo.toml": "[server]\nport = 8080\n",
  }
  let invalid_agent : Map[String, String] = {
    "Cargo.toml": "[server]\nsettings = { tls = true, }\n",
  }
  let plan = @workspace.reconcile_agent_workspaces(base_ws, [invalid_agent])
  assert_eq(plan.clean_files, 0)
  assert_eq(plan.conflicted_files, 1)
  let report = plan.file_reports[0]
  assert_eq(report.status, @workspace.ConflictedFile)
  assert_true(report.conflict_count > 0)
  match report.merged_content {
    Some(text) => assert_true(text.contains("<<<<<<<"))
    None => assert_true(false)
  }
}

///|
test "a deletion must not hide any of the other agents' edits" {
  let base = { "app.toml": "a = 1\nb = 2\n" }
  let left = { "app.toml": "a = 3\nb = 2\n" }
  let right = { "app.toml": "a = 1\nb = 4\n" }
  let other = { "app.toml": "a = 5\nb = 2\n" }
  for versions in [[Map([]), left, right], [left, right, Map([]), other]] {
    let plan = @workspace.reconcile_agent_workspaces(base, versions)
    assert_eq(plan.conflicted_files, 1)
    let text = plan.merged_files["app.toml"]
    assert_true(text.contains("DELETED_BY_AGENT"))
    assert_true(text.contains("a = 3"))
    assert_true(text.contains("b = 4"))
    if versions.length() == 4 {
      assert_true(text.contains("a = 5"))
    }
  }
}

///|
test "workspace validates unchanged configs and newly added JSON documents" {
  let base = { "bad.toml": "v = 'broken\n", "ok.yml": "k: abc\n" }
  let plan = @workspace.reconcile_agent_workspaces(base, [base])
  assert_eq(plan.conflicted_files, 1)
  assert_eq(plan.clean_files, 1)
  assert_true(plan.merged_files["bad.toml"].contains("<<<<<<<"))
  let json = { "a.json": "{\"k\":1}", "b.json": "[1,2]" }
  let added = @workspace.reconcile_agent_workspaces(Map([]), [json])
  assert_eq(added.clean_files, 2)
  assert_eq(added.merged_files["b.json"], "[1,2]")
  let invalid = @workspace.reconcile_agent_workspaces(Map([]), [
    { "a.json": "{\"k\":" },
  ])
  assert_eq(invalid.conflicted_files, 1)
}

///|
test "independent JSON object additions combine keys but never choose a contested value" {
  let a = { "config.json": "{\"port\":80}\n" }
  let b = { "config.json": "{\"host\":\"local\"}\n" }
  let c = { "config.json": "{\"port\":8080}\n" }
  let ok = @workspace.reconcile_agent_workspaces(Map([]), [a, b])
  assert_eq(ok.clean_files, 1)
  let text = ok.merged_files["config.json"]
  assert_true(text.contains("\"port\""))
  assert_true(text.contains("\"host\""))
  let clash = @workspace.reconcile_agent_workspaces(Map([]), [a, c])
  assert_eq(clash.conflicted_files, 1)
  assert_true(clash.merged_files["config.json"].contains("<<<<<<<"))
}
