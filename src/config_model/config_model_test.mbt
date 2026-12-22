///|
test "TOML 1.0 strict validator catches trailing inline comma, dotted-vs-table clash, and sealed inline tables" {
  // 1. Trailing comma inside inline table is invalid in TOML 1.0
  let bad_inline = "[deps]\nserde = { version = \"1.0\", }\n"
  assert_false(
    @config_model.validate_config_strict(bad_inline, @cst.Toml).valid,
  )

  // 2. Dotted key vs [dependencies.serde] redefinition is invalid in TOML 1.0
  let bad_clash = "[dependencies]\nserde = \"1.0\"\n\n[dependencies.serde]\nversion = \"1.0\"\n"
  assert_false(@config_model.validate_config_strict(bad_clash, @cst.Toml).valid)

  // 3. Extending inline table via dotted key or [header] is invalid in TOML 1.0
  let bad_sealed = "point = { x = 1, y = 2 }\npoint.z = 3\n"
  assert_false(
    @config_model.validate_config_strict(bad_sealed, @cst.Toml).valid,
  )

  // 4. Valid super-table after sub-table IS allowed in TOML 1.0
  let ok_super = "[a.b]\nx = 1\n[a]\nz = 3\n"
  assert_true(@config_model.validate_config_strict(ok_super, @cst.Toml).valid)

  // 5. Valid contextual subtable after [[fruits]] AOT
  let ok_aot = "[[fruits]]\nname = \"apple\"\n[fruits.physical]\ncolor = \"red\"\n[[fruits]]\nname = \"pear\"\n[fruits.physical]\ncolor = \"green\"\n"
  assert_true(@config_model.validate_config_strict(ok_aot, @cst.Toml).valid)
}

///|
test "YAML 1.2 strict validator catches duplicate quoted/unquoted keys, multi-doc conservation, and block scalars" {
  // 1. Quoted vs unquoted duplicate key rejected
  let dup_yaml = "app:\n  env: dev\n  \"env\": prod\n"
  assert_false(@config_model.validate_config_strict(dup_yaml, @cst.Yaml).valid)

  // 2. Multi-document YAML preserves document count
  let multi = "---\nkind: Service\nname: svc\n---\nkind: Deployment\nreplicas: 3\n"
  let rep = @config_model.validate_config_strict(multi, @cst.Yaml)
  assert_true(rep.valid)
  assert_eq(rep.document_count, 2)

  // 3. Conservation gate catches silent loss of block scalar indentation change
  let b = "script: |\n  def f():\n    return 1\nother: a\n"
  let l = "script: |\n  def f():\n      return 1\nother: a\n"
  let r = "script: |\n  def f():\n    return 1\nother: b\n"
  let bad_merged = "script: |\n  def f():\n    return 1\nother: b\n"
  let (ok_bad, _) = @config_model.verify_3way_config_conservation(
    b,
    l,
    r,
    bad_merged,
    @cst.Yaml,
  )
  assert_false(ok_bad)

  let good_merged = "script: |\n  def f():\n      return 1\nother: b\n"
  let (ok_good, issues) = @config_model.verify_3way_config_conservation(
    b,
    l,
    r,
    good_merged,
    @cst.Yaml,
  )
  assert_true(ok_good)
  assert_eq(issues.length(), 0)
}

///|
test "escaped supplementary characters are distinct and equal to literal characters" {
  let rocket = "{\"symbol\":\"\\ud83d\\ude80\"}"
  let moon = "{\"symbol\":\"\\ud83c\\udf19\"}"
  assert_eq(
    @config_model.parse_json_strict(rocket),
    Ok(MapVal([("symbol", StrVal("🚀"))])),
  )
  assert_true(
    @config_model.parse_json_strict("{\"🚀\":0,\"\\ud83d\\ude80\":1}")
    is Err(_),
  )
  for value in ["\"\\ud800\"", "\"\\udfff\"", "\"\\ud800\\u0041\""] {
    assert_true(@config_model.parse_json_strict(value) is Err(_))
  }
  let (ok, _) = @config_model.verify_3way_config_conservation(
    rocket,
    moon,
    rocket,
    rocket,
    @cst.Json,
  )
  assert_false(ok)
}

///|
test "JSON numbers do not inherit TOML-only syntax" {
  for value in ["+1", "0x10", "0b11", "0o7", "4_000", "1.2_3", "+1.0"] {
    assert_true(@config_model.parse_json_strict(value) is Err(_))
  }
  assert_true(@config_model.parse_json_strict("[-1, 0, 1.0e+4]") is Ok(_))
}

///|
test "anonymous arrays detect delete versus replace regardless of syntax and branch order" {
  for
    (lang, b, l, r) in [
      (@cst.Json, "[1]", "[]", "[2]"),
      (@cst.Toml, "x = [1,2,3]\n", "x = [1,3]\n", "x = [1,4,3]\n"),
      (
        @cst.Yaml,
        "steps:\n  - run: old\n  - run: keep\n",
        "steps:\n  - run: keep\n",
        "steps:\n  - run: new\n  - run: keep\n",
      ),
    ] {
    for (left, right) in [(l, r), (r, l)] {
      for candidate in [b, l, r] {
        let (passed, _) = @config_model.verify_3way_config_conservation(
          b, left, right, candidate, lang,
        )
        assert_false(passed)
      }
    }
  }
}

///|
test "anonymous arrays preserve independent edits, insertion gaps and multiplicity" {
  for
    (b, l, r, expected, wrong) in [
      ("[1,2,3]", "[1,3]", "[1,2,4]", "[1,4]", "[4,1]"),
      ("[1,2,3]", "[2,3]", "[1,2]", "[2]", "[]"),
      ("[1,2]", "[1,3,2]", "[1,4]", "[1,3,4]", "[1,4,3]"),
      ("[1,2]", "[3,2]", "[1,3]", "[3,3]", "[3]"),
      ("[1,2]", "[1,3,2]", "[1,4,2]", "[1,3,4,2]", "[1,4,3,3,2]"),
      ("[1,2]", "[1,3,2]", "[1,3,2,4]", "[1,3,2,4]", "[1,3,3,2,4]"),
      ("[1,2,3]", "[1,4,2,3]", "[1,2,3,5]", "[1,4,2,3,5]", "[1,2,4,3,5]"),
    ] {
    for (left, right) in [(l, r), (r, l)] {
      let (ok, _) = @config_model.verify_3way_config_conservation(
        b,
        left,
        right,
        expected,
        @cst.Json,
      )
      let (bad, _) = @config_model.verify_3way_config_conservation(
        b,
        left,
        right,
        wrong,
        @cst.Json,
      )
      assert_true(ok)
      assert_false(bad)
    }
  }
}

///|
test "ambiguous anonymous replacements, moves and duplicate deletions stay unresolved" {
  for
    (b, l, r, m) in [
      ("[1,2]", "[2,1]", "[1,3]", "[3,1]"),
      ("[1,2]", "[3,1,2]", "[1,3,2]", "[3,1,3,2]"),
      ("[1,1,2]", "[1,2]", "[3,1,2]", "[3,2]"),
      ("[1,2]", "[2]", "[8,9,2]", "[8,9,2]"),
    ] {
    let (ok, _) = @config_model.verify_3way_config_conservation(
      b,
      l,
      r,
      m,
      @cst.Json,
    )
    assert_false(ok)
  }
}

///|
test "delete and edit every pair of positions in anonymous arrays up to six elements" {
  fn render(n : Int32, deleted : Int32, edited : Int32) -> String {
    let parts : Array[String] = []
    for i = 0; i < n; i = i + 1 {
      if i != deleted {
        parts.push(if i == edited { "99" } else { i.to_string() })
      }
    }
    "[" + parts.join(",") + "]"
  }
  for n = 1; n <= 6; n = n + 1 {
    let base = render(n, -1, -1)
    for deletion = 0; deletion < n; deletion = deletion + 1 {
      let remove = render(n, deletion, -1)
      for edit = 0; edit < n; edit = edit + 1 {
        let replace = render(n, -1, edit)
        let both = render(n, deletion, edit)
        for (l, r) in [(remove, replace), (replace, remove)] {
          for
            (candidate, expected) in [
              (both, deletion != edit),
              (remove, false),
              (replace, false),
            ] {
            let (ok, _) = @config_model.verify_3way_config_conservation(
              base,
              l,
              r,
              candidate,
              @cst.Json,
            )
            assert_eq(ok, expected)
          }
        }
      }
    }
  }
}
