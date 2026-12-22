///|
test "solver resolves diff3 conflict markers in MoonBit source file" {
  let conflicted =
    #|///|
    #|pub fn base_fn() -> Int {
    #|  42
    #|}
    #|
    #|<<<<<<< HEAD
    #|///|
    #|pub fn agent_left() -> String {
    #|  "left"
    #|}
    #|||||||| merged common ancestors
    #|=======
    #|///|
    #|pub fn agent_right() -> Bool {
    #|  true
    #|}
    #|>>>>>>> feature/right
    #|
  let solved = @solver.solve_conflicted_file(conflicted, path="lib.mbt")
  assert_eq(solved.initial_conflicts, 1)
  assert_eq(solved.remaining_conflicts, 0)
  assert_true(solved.had_diff3_base)
  assert_true(solved.resolved_text.contains("pub fn agent_left()"))
  assert_true(solved.resolved_text.contains("pub fn agent_right()"))
}

///|
test "solver resolves 2-way conflict markers in package.json without diff3 base" {
  let conflicted_json =
    #|{
    #|  "name": "app",
    #|  "dependencies": {
    #|    "react": "^19.0.0",
    #|<<<<<<< HEAD
    #|    "zod": "^3.23.0"
    #|=======
    #|    "swr": "^2.2.5"
    #|>>>>>>> feat-swr
    #|  }
    #|}
    #|
  let solved = @solver.solve_conflicted_file(
    conflicted_json,
    path="package.json",
  )
  assert_eq(solved.initial_conflicts, 1)
  assert_eq(solved.remaining_conflicts, 0)
  assert_false(solved.had_diff3_base)
  assert_true(solved.resolved_text.contains("\"zod\": \"^3.23.0\""))
  assert_true(solved.resolved_text.contains("\"swr\": \"^2.2.5\""))
  let (valid, _) = @lang.verify_well_formed(solved.resolved_text, @cst.Json)
  assert_true(valid)
}

///|
test "configuration conflicts round-trip through solve with full source lines" {
  for style in [@diff3.Merge, @diff3.Diff3, @diff3.ZDiff3] {
    for
      (path, base, left, right) in [
        ("app.toml", "port = 80\n", "port = 8080\n", "port = 9090\n"),
        ("app.toml", "arr = [1]", "arr = [2]", "arr = [3]"),
        (
          "app.json", "{\"port\":80}\n", "{\"port\":8080}\n", "{\"port\":9090}\n",
        ),
        ("app.yaml", "port: 80\r\n", "port: 8080\r\n", "port: 9090\r\n"),
      ] {
      let result = @merger.merge_files_content(path, base, left, right, style~)
      assert_false(result.is_clean())
      assert_true(result.merged_text.has_prefix("<<<<<<< OURS\n"))
      assert_true(result.merged_text.contains(left))
      assert_true(result.merged_text.contains(right))
      let solved = @solver.solve_conflicted_file(
        result.merged_text,
        path~,
        style~,
      )
      assert_eq(solved.initial_conflicts, 1)
      assert_eq(solved.remaining_conflicts, 1)
      assert_eq(solved.resolved_text, result.merged_text)
    }
  }
}

///|
test "legacy inline markers and incomplete config conflicts are preserved" {
  for
    broken in [
      "port = <<<<<<< OURS\n8080\n||||||| BASE\n80\n=======\n9090\n>>>>>>> THEIRS\n",
      "<<<<<<< left\nport = 80\n=======\nport = 90\n", "<<<<<<< left\n=======\nport = 90\n>>>>>>> right\n",
    ] {
    let result = @solver.solve_conflicted_file(broken, path="app.toml")
    assert_true(result.remaining_conflicts > 0)
    assert_eq(result.resolved_text, broken)
  }
  let literal = "note = '<<<<<<< OURS'\n"
  let result = @solver.solve_conflicted_file(literal, path="app.toml")
  assert_eq(result.remaining_conflicts, 0)
  assert_eq(result.resolved_text, literal)
}

///|
test "forced safety conflict survives zdiff3 even for identical invalid sides" {
  for
    (path, bad) in [
      ("app.toml", "v = 'broken\n"),
      ("app.yaml", "key: 1\nkey: 2\n"),
      ("app.json", "{\"x\":}"),
    ] {
    let res = @merger.merge_files_content(
      path,
      bad,
      bad,
      bad,
      style=@diff3.ZDiff3,
    )
    assert_false(res.is_clean())
    assert_false(res.syntax_valid)
    assert_true(res.conflict_count > 0)
    assert_true(res.merged_text.has_prefix("<<<<<<<"))
  }
}

///|
test "solve keeps an ambiguous marker block inside a TOML string intact" {
  let source = "note = \"\"\"\n<<<<<<< a\nfoo = 1\n||||||| base\n=======\nbar = 2\n>>>>>>> b\n\"\"\"\n"
  let result = @solver.solve_conflicted_file(source, path="file.toml")
  assert_eq(result.resolved_text, source)
  assert_false(result.is_clean())
  let invalid = @solver.solve_conflicted_file("port = \n", path="file.toml")
  assert_eq(invalid.initial_conflicts, 0)
  assert_false(invalid.syntax_valid)
  assert_false(invalid.is_clean())
}

///|
test "non-overlapping additions in a TOML marker block still solve" {
  let source = "[server]\n<<<<<<< a\nhost = 'local'\n||||||| base\n=======\nport = 80\n>>>>>>> b\n"
  let result = @solver.solve_conflicted_file(source, path="file.toml")
  assert_true(result.is_clean())
  assert_true(result.resolved_text.contains("port = 80"))
  assert_true(result.resolved_text.contains("host = 'local'"))
}
