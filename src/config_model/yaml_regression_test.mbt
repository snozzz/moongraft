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
