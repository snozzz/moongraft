///|
test "top-level facade merge, structural_diff, solve_conflicts, and snapshot inspection" {
  let base = "import {\n  \"moonbitlang/core/json\",\n}\n"
  let left = "import {\n  \"moonbitlang/core/json\",\n  \"moonbitlang/core/bench\",\n}\n"
  let right = "import {\n  \"moonbitlang/core/json\",\n  \"moonbitlang/core/env\",\n}\n"

  let res = @moongraft.merge(base, left, right, path="moon.pkg")
  assert_true(res.is_clean())
  inspect(
    res.merged_text,
    content=(
      #|import {
      #|  "moonbitlang/core/json",
      #|  "moonbitlang/core/env",
      #|  "moonbitlang/core/bench",
      #|}
      #|
    ),
  )

  let edits = @moongraft.structural_diff(base, res.merged_text, path="moon.pkg")
  json_inspect(edits, content=[
    {
      "kind": "Inserted",
      "syntax_kind": "ImportItem",
      "signature": "import:moonbitlang/core/env",
      "new_line": 1,
      "summary": "Inserted ImportItem `import:moonbitlang/core/env`",
    },
    {
      "kind": "Inserted",
      "syntax_kind": "ImportItem",
      "signature": "import:moonbitlang/core/bench",
      "new_line": 1,
      "summary": "Inserted ImportItem `import:moonbitlang/core/bench`",
    },
  ])

  let json_str = @moongraft.playground_merge_json(
    "moon.pkg", base, left, right, "diff3",
  )
  assert_true(json_str.contains("\"moongraft_conflicts\": 0"))
}

///|
test "toml 1.0 soundness: inline tables, root preamble vs uppercase headers, aot subtables, and cross-form conflicts" {
  // 1. Inline table concurrent key addition: single-line, NO trailing comma
  let b1 = "[dependencies]\nserde = { version = \"1.0\" }\n"
  let l1 = "[dependencies]\nserde = { version = \"1.0\", features = [\"derive\"] }\n"
  let r1 = "[dependencies]\nserde = { version = \"1.0\", optional = true }\n"
  let res1 = @moongraft.merge(b1, l1, r1, path="Cargo.toml")
  assert_true(res1.is_clean())
  assert_true(
    @moongraft.validate_config(res1.merged_text, path="Cargo.toml").valid,
  )
  assert_false(res1.merged_text.contains(", }"))

  // 2. Root preamble keys stay at root even when uppercase `[Auth]` section is added
  let b2 = "title = \"demo\"\n\n[server]\nport = 8080\n"
  let l2 = "title = \"demo\"\ndebug = true\n\n[server]\nport = 8080\n"
  let r2 = "title = \"demo\"\n\n[Auth]\nenabled = true\n\n[server]\nport = 8080\n"
  let res2 = @moongraft.merge(b2, l2, r2, path="config.toml")
  assert_true(res2.is_clean())
  assert_true(
    @moongraft.validate_config(res2.merged_text, path="config.toml").valid,
  )
  let root_diffs = @moongraft.semantic_config_diff(
    b2,
    res2.merged_text,
    path="config.toml",
  )
  assert_eq(root_diffs.unwrap().length(), 2)

  // 3. Multiple `[[fruits]]` entries with contextual `[fruits.physical]` subtables
  let b3 = "[[fruits]]\nname = \"apple\"\n\n[fruits.physical]\ncolor = \"red\"\n\n[[fruits]]\nname = \"banana\"\n\n[fruits.physical]\ncolor = \"yellow\"\n"
  let l3 = "[[fruits]]\nname = \"apple\"\n\n[fruits.physical]\ncolor = \"red\"\nshape = \"round\"\n\n[[fruits]]\nname = \"banana\"\n\n[fruits.physical]\ncolor = \"yellow\"\n"
  let r3 = "[[fruits]]\nname = \"apple\"\n\n[fruits.physical]\ncolor = \"red\"\n\n[[fruits]]\nname = \"banana\"\n\n[fruits.physical]\ncolor = \"yellow\"\nweight = 120\n"
  let res3 = @moongraft.merge(b3, l3, r3, path="fruits.toml")
  assert_true(res3.is_clean())
  assert_true(
    @moongraft.validate_config(res3.merged_text, path="fruits.toml").valid,
  )

  // 4. Cross-container TOML 1.0 conflicts MUST report conflict_count >= 1 (even if line diff3 is clean!)
  let b4 = "[dependencies]\ntokio = \"1.0\"\n"
  let l4 = "[dependencies]\ntokio = \"1.0\"\nserde = \"1.0\"\n"
  let r4 = "[dependencies]\ntokio = \"1.0\"\n\n[dependencies.serde]\nversion = \"1.0\"\nfeatures = [\"derive\"]\n"
  let res4 = @moongraft.merge(b4, l4, r4, path="Cargo.toml")
  assert_false(res4.is_clean())
  assert_true(res4.conflict_count >= 1)

  // 5. Sealed inline table extension via dotted key / subtable MUST conflict
  let b5 = "point = { x = 1 }\n"
  let l5 = "point = { x = 1, y = 2 }\n"
  let r5 = "point = { x = 1 }\npoint.z = 3\n"
  let res5 = @moongraft.merge(b5, l5, r5, path="point.toml")
  assert_false(res5.is_clean())
  assert_true(res5.conflict_count >= 1)
}

///|
test "yaml 1.2 soundness: multi-doc streams, block scalar whitespace, flow maps, named steps, and duplicate-key conflicts" {
  // 1. Multi-document Kubernetes stream (`---`) preserves edits in every document
  let yb1 = "apiVersion: v1\nkind: Service\nmetadata:\n  name: web\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: web\nspec:\n  replicas: 2\n"
  let yl1 = "apiVersion: v1\nkind: Service\nmetadata:\n  name: web\n  namespace: prod\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: web\nspec:\n  replicas: 2\n"
  let yr1 = "apiVersion: v1\nkind: Service\nmetadata:\n  name: web\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: web\nspec:\n  replicas: 5\n"
  let yres1 = @moongraft.merge(yb1, yl1, yr1, path="k8s.yaml")
  assert_true(yres1.is_clean())
  assert_true(
    @moongraft.validate_config(yres1.merged_text, path="k8s.yaml").valid,
  )
  assert_true(yres1.merged_text.contains("namespace: prod"))
  assert_true(yres1.merged_text.contains("replicas: 5"))

  // 2. Block scalar indentation + chomping header `|2` + blank line edits are strictly conserved
  let yb2 = "script: |2\n    echo start\n    echo end\ntimeout: 30\n"
  let yl2 = "script: |2\n    echo start\n\n      echo indented\n    echo end\ntimeout: 30\n"
  let yr2 = "script: |2\n    echo start\n    echo end\ntimeout: 60\n"
  let yres2 = @moongraft.merge(yb2, yl2, yr2, path="ci.yaml")
  assert_true(yres2.is_clean())
  assert_true(
    @moongraft.validate_config(yres2.merged_text, path="ci.yaml").valid,
  )
  assert_true(yres2.merged_text.contains("\n\n      echo indented\n"))
  assert_true(yres2.merged_text.contains("timeout: 60"))

  // 3. Empty mapping header (`config:\n`) populated independently on both sides
  let yb3 = "name: svc\nconfig:\n"
  let yl3 = "name: svc\nconfig:\n  host: localhost\n"
  let yr3 = "name: svc\nconfig:\n  port: 9000\n"
  let yres3 = @moongraft.merge(yb3, yl3, yr3, path="svc.yaml")
  assert_true(yres3.is_clean())
  assert_true(
    @moongraft.validate_config(yres3.merged_text, path="svc.yaml").valid,
  )
  assert_true(yres3.merged_text.contains("host: localhost"))
  assert_true(yres3.merged_text.contains("port: 9000"))

  // 4. Competing YAML scalar edits (`app:v2` vs `worker:v1`) NEVER sub-line splice into `worker:v2`
  let yb4 = "image: app:v1\n"
  let yl4 = "image: app:v2\n"
  let yr4 = "image: worker:v1\n"
  let yres4 = @moongraft.merge(yb4, yl4, yr4, path="deploy.yaml")
  assert_false(yres4.is_clean())
  assert_true(yres4.conflict_count >= 1)

  // 5. Quoted `"port"` vs unquoted `port` with different values MUST conflict, never emit duplicate keys
  let yb5 = "service:\n  host: 0.0.0.0\n"
  let yl5 = "service:\n  host: 0.0.0.0\n  \"port\": 8080\n"
  let yr5 = "service:\n  host: 0.0.0.0\n  port: 9090\n"
  let yres5 = @moongraft.merge(yb5, yl5, yr5, path="service.yaml")
  assert_false(yres5.is_clean())
  assert_true(yres5.conflict_count >= 1)
}

///|
test "top-level facade extract_patch, apply_patch, and cherry_pick on diverged config and code" {
  let c_base = "[server]\nhost = \"127.0.0.1\"\nport = 8080\n"
  let c_mod = "[server]\nhost = \"127.0.0.1\"\nport = 9090\ntls = true\n"
  let target = "title = \"prod\"\n\n[logging]\nlevel = \"info\"\n\n[server]\nhost = \"127.0.0.1\"\nport = 8080\n"

  let patch = @moongraft.extract_patch(c_base, c_mod, path="app.toml")
  assert_eq(patch.config_changes.length(), 2)

  let cp = @moongraft.apply_patch(target, patch)
  assert_true(cp.is_clean())
  assert_true(@moongraft.validate_config(cp.merged_text, path="app.toml").valid)
  assert_true(cp.merged_text.contains("port = 9090"))
  assert_true(cp.merged_text.contains("tls = true"))
  assert_true(cp.merged_text.contains("level = \"info\""))
}

///|
test "invalid TOML cannot be fast-forwarded, picked or added as a new file" {
  let base = "x = 1\n"
  let bad = "x = 2 # bad\u{7f}\n"
  for (l, r) in [(base, bad), (bad, base), (bad, bad)] {
    let result = @moongraft.merge(base, l, r, path="app.toml")
    assert_false(result.is_clean())
    assert_false(result.syntax_valid)
    assert_true(result.merged_text.contains("<<<<<<<"))
  }
  let picked = @moongraft.cherry_pick(base, bad, base, path="app.toml")
  assert_false(picked.is_clean())
  let plan = @moongraft.reconcile_workspaces({}, [{ "app.toml": bad }])
  assert_eq(plan.conflicted_files, 1)
}

///|
test "nested YAML script data survives edits to the following step in either branch order" {
  let base = "steps:\n  - run: |\n      hello\n      # a\n  - run: end\n"
  let left = base.replace_all(old="# a", new="# b")
  let right = base.replace_all(old="end", new="last")
  let expected = left.replace_all(old="end", new="last")
  for (l, r) in [(left, right), (right, left)] {
    let result = @moongraft.merge(base, l, r, path="workflow.yml")
    assert_true(result.is_clean())
    assert_eq(result.merged_text, expected)
  }
  let picked = @moongraft.cherry_pick(base, left, right, path="workflow.yml")
  assert_true(picked.is_clean())
  assert_eq(picked.merged_text, expected)
  let conflict = @moongraft.merge(
    base,
    left,
    base.replace_all(old="# a", new="# c"),
    path="workflow.yml",
  )
  assert_false(conflict.is_clean())
  assert_true(conflict.merged_text.contains("# b"))
  assert_true(conflict.merged_text.contains("# c"))
}

///|
test "verify_config_merge pinpoints silent changes including keys containing dots" {
  let b = "app:\n  api.v1: prod\n  port: 80\n"
  let l = b.replace_all(old="prod", new="test")
  let r = b.replace_all(old="80", new="443")
  let m = l.replace_all(old="80", new="443")
  let ok = @moongraft.verify_config_merge(b, l, r, m, path="app.yml")
  assert_true(ok.passed)
  assert_eq(ok.issues, [])
  for (other, candidate) in [(r, r), (b, b)] {
    let lost = @moongraft.verify_config_merge(
      b,
      l,
      other,
      candidate,
      path="app.yml",
    )
    assert_false(lost.passed)
    assert_eq(lost.issues, [
      "Left branch modification lost or altered at $.app.\"api.v1\"",
    ])
  }
}

///|
test "verify_config_merge fails closed on malformed input, unsupported formats and incompatible edits" {
  let b = "k = 1\n"
  let bad = "k = 2\nk = 3\n"
  for
    (base, left, right, candidate, who) in [
      (bad, b, b, b, "Base"),
      (b, bad, b, b, "Left"),
      (b, b, bad, b, "Right"),
      (b, b, b, bad, "Merged"),
    ] {
    let report = @moongraft.verify_config_merge(
      base,
      left,
      right,
      candidate,
      path="app.toml",
    )
    assert_false(report.passed)
    assert_true(report.issues[0].has_prefix(who))
  }
  assert_false(
    @moongraft.verify_config_merge(b, b, b, b, path="notes.txt").passed,
  )
  assert_false(
    @moongraft.verify_config_merge(
      "{}",
      "{\"k\":1}",
      "{\"k\":2}",
      "{\"k\":1}",
      path="a.json",
    ).passed,
  )
  assert_true(
    @moongraft.verify_config_merge(
      "{}",
      "{\"k\":1}",
      "{\"j\":2}",
      "{\"j\":2,\"k\":1}",
      path="a.json",
    ).passed,
  )
}

///|
test "invalid plain YAML cannot pass a clean fast-forward or a candidate audit" {
  let good = "message: hello\n"
  let bad = "message: build: release\n"
  for (l, r) in [(good, bad), (bad, good), (bad, bad)] {
    let result = @moongraft.merge(good, l, r, path="msg.yml")
    assert_false(result.is_clean())
    assert_true(result.merged_text.contains("<<<<<<<"))
    assert_false(
      @moongraft.verify_config_merge(good, l, r, bad, path="msg.yml").passed,
    )
  }
  assert_false(
    @moongraft.cherry_pick(good, bad, good, path="msg.yml").is_clean(),
  )
  assert_false(@moongraft.solve_conflicts(bad, path="msg.yml").is_clean())
}

///|
test "verify-merge detects missing YAML paragraph breaks in both directions" {
  for prefix in ["a:\n  - ", "a: ", "list:\n  - name: build\n    run: "] {
    let b = prefix + "foo\n      bar\nother: 1\n"
    let l = b.replace_all(old="foo\n", new="foo\n\n")
    let r = b.replace_all(old="other: 1", new="other: 2")
    let expected = l.replace_all(old="other: 1", new="other: 2")
    for (left, right) in [(l, r), (r, l)] {
      assert_false(
        @moongraft.verify_config_merge(b, left, right, r, path="app.yaml").passed,
      )
      assert_true(
        @moongraft.verify_config_merge(
          b,
          left,
          right,
          expected,
          path="app.yaml",
        ).passed,
      )
      let result = @moongraft.merge(b, left, right, path="app.yaml")
      assert_true(result.is_clean())
      assert_eq(result.merged_text, expected)
    }
  }
}

///|
test "configuration delimiters are interpreted in the YAML context" {
  for
    source in [
      "message: don't # annotation\n", "steps:\n  - run: |\n      echo [\n      echo it's ok\n",
      "defaults: &a \"a # b\"\nvalue: *a\n", "url: https://example.org/hello(foo\n",
    ] {
    let result = @moongraft.merge(source, source, source, path="app.yml")
    assert_true(result.is_clean())
    assert_eq(result.merged_text, source)
  }
  for source in ["a: [1, 2\n", "values: {a: [1, 2}\n", "k: \"unclosed\n"] {
    assert_false(
      @moongraft.merge(source, source, source, path="app.yml").is_clean(),
    )
  }
}
