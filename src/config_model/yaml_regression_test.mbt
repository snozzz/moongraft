///|
test "YAML inline document bodies are retained" {
  let parsed = @config_model.parse_yaml_strict("--- {a: 1}\n---\nb: 2\n")
  match parsed {
    Ok(MultiDocVal(docs)) => {
      assert_eq(docs.length(), 2)
      match docs[0] {
        MapVal(entries) =>
          assert_true(
            @config_model.map_lookup(entries, "a") == Some(IntVal(1L)),
          )
        _ => assert_true(false)
      }
      match docs[1] {
        MapVal(entries) =>
          assert_true(
            @config_model.map_lookup(entries, "b") == Some(IntVal(2L)),
          )
        _ => assert_true(false)
      }
    }
    _ => assert_true(false)
  }
}

///|
test "YAML block scalar rejects under-indented nonblank edits" {
  let malformed = "script: |\n  first\n bad\n"
  assert_false(@config_model.validate_config_strict(malformed, @cst.Yaml).valid)
}

///|
test "YAML block scalar chomping and folding retain terminal newlines" {
  let source = "literal: |\n  one\n  two\nstripped: |-\n  one\n  two\nkept: |+\n  one\n\nfolded: >\n  one\n  two\n"
  match @config_model.parse_yaml_strict(source) {
    Ok(MapVal(root)) => {
      assert_eq(
        @config_model.map_lookup(root, "literal"),
        Some(StrVal("one\ntwo\n")),
      )
      assert_eq(
        @config_model.map_lookup(root, "stripped"),
        Some(StrVal("one\ntwo")),
      )
      assert_eq(@config_model.map_lookup(root, "kept"), Some(StrVal("one\n\n")))
      assert_eq(
        @config_model.map_lookup(root, "folded"),
        Some(StrVal("one two\n")),
      )
    }
    _ => assert_true(false)
  }
}

///|
test "YAML merge keys preserve explicit overrides and merge sequences" {
  let source = "defaults: &defaults\n  retries: 3\n  mode: safe\n" +
    "first: &first\n  host: one\n" +
    "second: &second\n  port: 80\n" +
    "service:\n  <<: [*first, *second]\n  retries: 5\n" +
    "  mode: strict\n"
  match @config_model.parse_yaml_strict(source) {
    Ok(MapVal(root)) =>
      match @config_model.map_lookup(root, "service") {
        Some(MapVal(service)) => {
          assert_eq(
            @config_model.map_lookup(service, "host"),
            Some(StrVal("one")),
          )
          assert_eq(
            @config_model.map_lookup(service, "port"),
            Some(IntVal(80L)),
          )
          assert_eq(
            @config_model.map_lookup(service, "retries"),
            Some(IntVal(5L)),
          )
          assert_eq(
            @config_model.map_lookup(service, "mode"),
            Some(StrVal("strict")),
          )
        }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "YAML flow merge key preserves explicit override" {
  let source = "defaults: &d {a: 1, b: 2}\nservice: {<<: *d, b: 3}\n"
  match @config_model.parse_yaml_strict(source) {
    Ok(MapVal(root)) =>
      match @config_model.map_lookup(root, "service") {
        Some(MapVal(service)) => {
          assert_eq(@config_model.map_lookup(service, "a"), Some(IntVal(1L)))
          assert_eq(@config_model.map_lookup(service, "b"), Some(IntVal(3L)))
        }
        _ => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "YAML keyed sequence conservation retains reorder and value edit" {
  let base = "items:\n" +
    "  - name: a\n" +
    "    value: 1\n" +
    "  - name: b\n" +
    "    value: 2\n"
  let left = "items:\n" +
    "  - name: b\n" +
    "    value: 2\n" +
    "  - name: a\n" +
    "    value: 1\n"
  let right = "items:\n" +
    "  - name: a\n" +
    "    value: 3\n" +
    "  - name: b\n" +
    "    value: 2\n"
  let merged = "items:\n" +
    "  - name: b\n" +
    "    value: 2\n" +
    "  - name: a\n" +
    "    value: 3\n"
  let (ok, issues) = @config_model.verify_3way_config_conservation(
    base,
    left,
    right,
    merged,
    @cst.Yaml,
  )
  assert_true(ok)
  assert_eq(issues.length(), 0)
}

///|
test "YAML keyed sequence conservation rejects lost insertion position" {
  let base = "items:\n  - name: a\n  - name: b\n"
  let left = "items:\n  - name: a\n  - name: x\n  - name: b\n"
  let right = base
  let misplaced = "items:\n  - name: x\n  - name: a\n  - name: b\n"
  let (ok, _) = @config_model.verify_3way_config_conservation(
    base,
    left,
    right,
    misplaced,
    @cst.Yaml,
  )
  assert_false(ok)
}

///|
test "block scalars distinguish EOF, blank lines, indentation and paragraph breaks" {
  for
    (raw, expected) in [
      ("|\n  hello", "hello"),
      ("|\r\n  hello\r\n", "hello\n"),
      ("|+\n\n\n", "\n\n"),
      ("|+\n  echo\n\n\n", "echo\n\n\n"),
      ("|\n  hello\n   \n", "hello\n \n"),
      ("|\n  hello\n # outside\n", "hello\n"),
      ("|-\n  \tkeep tab\n", "\tkeep tab"),
      (">\n  one\n\n  two\n", "one\ntwo\n"),
      (
        ">-\n\n  one\n\n\n  two\n    code\n  three\n", "\none\n\ntwo\n  code\nthree",
      ),
      (">+\n  one\n  two\n\n", "one two\n\n"),
    ] {
    assert_eq(
      @config_model.parse_yaml_strict("script: " + raw),
      Ok(MapVal([("script", StrVal(expected))])),
    )
  }
}

///|
test "a sequence item owns its block body including hash-prefixed text and trailing newlines" {
  let source = "steps:\n  - run: |+\n      echo ok\n      # keep\n\n  - |\n    # also data\n  - |\n"
  let items : @config_model.ConfigValue = ArrayVal([
    MapVal([("run", StrVal("echo ok\n# keep\n\n"))]),
    StrVal("# also data\n"),
    StrVal(""),
  ])
  assert_eq(
    @config_model.parse_yaml_strict(source),
    Ok(MapVal([("steps", items)])),
  )
}

///|
test "conservation observes nested script changes and final line termination" {
  for
    (old, changed) in [
      ("items:\n  - |\n    # old\n", "items:\n  - |\n    # new\n"),
      ("script: |\n  x\n", "script: |\n  x"),
      ("script: |+\n\n", "script: |+\n\n\n"),
      ("steps:\n  - run: |+\n      x\n\n", "steps:\n  - run: |+\n      x\n\n\n"),
    ] {
    let (ok, _) = @config_model.verify_3way_config_conservation(
      old,
      changed,
      old,
      old,
      @cst.Yaml,
    )
    assert_false(ok)
  }
}

///|
test "quoted merge keys are data and never silently flattened" {
  let nested : @config_model.ConfigValue = MapVal([("x", IntVal(1L))])
  for source in ["'<<': {x: 1}\n", "{\"<<\": {x: 1}}\n"] {
    assert_eq(
      @config_model.parse_yaml_strict(source),
      Ok(MapVal([("<<", nested)])),
    )
  }
  for
    bad in [
      "<<: {x: 1}\n<<: {y: 2}\n", "{<<: {x: 1}, <<: {y: 2}}\n", "'<<': 1\n\"<<\": 2\n",
    ] {
    assert_true(@config_model.parse_yaml_strict(bad) is Err(_))
  }
}

///|
test "malformed flow entries, invalid block headers and trailing document data are not discarded" {
  for
    bad in [
      "x: [one,,two]\n", "x: {,a: b}\n", "x: |0\n  data\n", "x: |++\n", "x: 'a'b'\n",
      "x: 1\n... lost\n", "x: 1\n...\ny: 2\n", "x: a\u{00}b\n",
    ] {
    assert_true(@config_model.parse_yaml_strict(bad) is Err(_))
  }
  assert_true(
    @config_model.parse_yaml_strict(
      "x: [one, two,]\n... # end\n---\ny: 'it''s ok'\n",
    )
    is Ok(_),
  )
}

///|
test "concurrent replacements of an anonymous item cannot be concatenated" {
  let (ok, _) = @config_model.verify_3way_config_conservation(
    "steps: [old]\n",
    "steps: [left]\n",
    "steps: [right]\n",
    "steps: [left, right]\n",
    @cst.Yaml,
  )
  assert_false(ok)
}

///|
test "plain YAML scalar folding preserves each intervening empty line" {
  for
    (gap, expected) in [
      ("\n", "one two"),
      ("\n\n", "one\ntwo"),
      ("\r\n  \r\n\r\n", "one\n\ntwo"),
    ] {
    let text = "one" + gap + "    two\n"
    let value : @config_model.ConfigValue = StrVal(expected)
    assert_eq(
      @config_model.parse_yaml_strict("a:\n  - " + text + "\n  - end\n"),
      Ok(MapVal([("a", ArrayVal([value, StrVal("end")]))])),
    )
    assert_eq(
      @config_model.parse_yaml_strict("a: " + text + "\nnext: 2\n"),
      Ok(MapVal([("a", value), ("next", IntVal(2L))])),
    )
    assert_eq(@config_model.parse_yaml_strict(text), Ok(value))
  }
}

///|
test "plain YAML rejects embedded mapping indicators but preserves quoted and URL colons" {
  for
    bad in [
      "message: build: release\n", "message: build:\trelease\n", "message: build:\n",
      "steps:\n  - run: echo 'a: b'\n", "x: {msg: a: b}\n", "x: - item\n", "x: [a, b]]\n",
      "x: {foo: test]}\n", "x: [a, {foo: 1]\n", "x: @invalid\n", "x: one\n  # end\n  two\n",
    ] {
    assert_true(@config_model.parse_yaml_strict(bad) is Err(_))
  }
  for
    good in [
      "message: 'build: release'\n", "message: \"build: release\"\n", "x: app:latest\n",
      "x: https://example.org:8443/foo#anchor\n", "x: {msg: 'a: b', nested: [\"a,b\", {key: ok}]}\n",
      "x: abc # comment: also valid\n", "x: |\n  a: b\n", "x: 12:34:56\n",
    ] {
    assert_true(@config_model.parse_yaml_strict(good) is Ok(_))
  }
}

///|
test "YAML string-key model never silently merges boolean or numeric keys into quoted keys" {
  for key in ["true", "42", "null", "~", "0x1", "-23", "1.5"] {
    let plain = key + ": value\n"
    let quoted = "'" + key + "': value\n"
    let (ok, _) = @config_model.verify_3way_config_conservation(
      plain,
      quoted,
      plain,
      plain,
      @cst.Yaml,
    )
    assert_false(ok)
    assert_true(@config_model.parse_yaml_strict(quoted) is Ok(_))
  }
  assert_true(@config_model.parse_yaml_strict("on: push\n") is Ok(_))
}

///|
test "malformed anchors, flow tokens and post-comment continuations fail closed" {
  for
    invalid in [
      "x: foo # comment\n  hidden\n", "x: &\n", "x: &foo: bar\n", "x: {k: a[6]}\n",
      "x: [a{b}]\n", "x: &test abc\ny: &second *test\n",
    ] {
    assert_true(@config_model.parse_yaml_strict(invalid) is Err(_))
  }
  assert_eq(
    @config_model.parse_yaml_strict("x: don't # extra: detail\n"),
    Ok(MapVal([("x", StrVal("don't"))])),
  )
  assert_true(
    @config_model.parse_yaml_strict("x: [hello, it's fine]\n") is Ok(_),
  )
}

///|
test "YAML scalar types stay distinct across quoted strings and numbers" {
  let input = "v: [01, -0012, .5, 1., 4.5e+2, '1', 1_000, 0b10]\n"
  let values : @config_model.ConfigValue = ArrayVal([
    IntVal(1L),
    IntVal(-12L),
    FloatVal(".5"),
    FloatVal("1."),
    FloatVal("4.5e+2"),
    StrVal("1"),
    StrVal("1_000"),
    StrVal("0b10"),
  ])
  assert_eq(@config_model.parse_yaml_strict(input), Ok(MapVal([("v", values)])))
}
