///|
test "TOML rejects dotted-key namespace reopened as a table" {
  // [a.b.c] creates an implicit a.b namespace.  Defining b.d through a
  // dotted key makes that namespace dotted-key-owned, so [a.b] is a duplicate
  // declaration even though both branches are individually valid.
  let invalid = "[a.b.c]\nx = 1\n[a]\nb.d = 2\n[a.b]\ne = 3\n"
  let left = "[a.b.c]\nx = 1\n[a]\nb.d = 2\n"
  let right = "[a.b.c]\nx = 1\n[a]\n[a.b]\ne = 3\n"
  assert_true(@config_model.validate_config_strict(left, @cst.Toml).valid)
  assert_true(@config_model.validate_config_strict(right, @cst.Toml).valid)
  assert_false(@config_model.validate_config_strict(invalid, @cst.Toml).valid)
}

///|
test "TOML validates calendar and clock ranges instead of accepting prefixes" {
  let leap = "value = 2024-02-29\n"
  let invalid_date = "value = 2026-02-30\n"
  let invalid_time = "value = 29:00:00junk\n"
  let invalid_time_offset = "value = 23:59:59.123+05:30\n"
  let invalid_datetime = "value = 2024-01-01T12:00:00junk\n"
  let valid_datetime = "value = 2024-02-29 23:59:59.123+05:30\n"
  assert_true(@config_model.validate_config_strict(leap, @cst.Toml).valid)
  assert_true(
    @config_model.validate_config_strict(valid_datetime, @cst.Toml).valid,
  )
  assert_false(
    @config_model.validate_config_strict(invalid_date, @cst.Toml).valid,
  )
  assert_false(
    @config_model.validate_config_strict(invalid_time, @cst.Toml).valid,
  )
  assert_false(
    @config_model.validate_config_strict(invalid_time_offset, @cst.Toml).valid,
  )
  assert_false(
    @config_model.validate_config_strict(invalid_datetime, @cst.Toml).valid,
  )
}

///|
test "TOML rejects signed and non-decimal Int64 overflow" {
  let max_ok = "value = 9223372036854775807\n"
  let min_ok = "value = -9223372036854775808\n"
  let positive_overflow = "value = 9223372036854775808\n"
  let negative_overflow = "value = -9223372036854775809\n"
  let hex_overflow = "value = 0x8000000000000000\n"
  assert_true(@config_model.validate_config_strict(max_ok, @cst.Toml).valid)
  assert_true(@config_model.validate_config_strict(min_ok, @cst.Toml).valid)
  assert_false(
    @config_model.validate_config_strict(positive_overflow, @cst.Toml).valid,
  )
  assert_false(
    @config_model.validate_config_strict(negative_overflow, @cst.Toml).valid,
  )
  assert_false(
    @config_model.validate_config_strict(hex_overflow, @cst.Toml).valid,
  )
}

///|
test "raw controls and broken continuations are invalid even on a fast forward" {
  for raw in ["\u{00}", "\u{08}", "\u{0c}", "\u{1f}", "\u{7f}"] {
    for
      value in [
        "'a" + raw + "'",
        "'''a" + raw + "'''",
        "\"\"\"a" + raw + "\"\"\"",
        "1 # " + raw,
      ] {
      assert_true(
        @config_model.parse_toml_strict("x = " + value + "\n") is Err(_),
      )
    }
  }
  for invalid in ["x = \"\"\"a\\ n\"\"\"", "x = \"\"\"a\\\t\\n\"\"\""] {
    assert_true(@config_model.parse_toml_strict(invalid) is Err(_))
  }
  let good = "x = \"\"\"a\\  \r\n   b\"\"\" # tab\tallowed\n"
  assert_eq(
    @config_model.parse_toml_strict(good),
    Ok(MapVal([("x", StrVal("ab"))])),
  )
  assert_true(@config_model.parse_toml_strict("x = \"\\u0000\"\n") is Ok(_))
}

///|
test "a dotted ancestor permits new descendant headers but cannot itself be reopened" {
  let prefix = "server.host = 'localhost'\n"
  for header in ["[server.tls]", "[[server.routes]]"] {
    assert_true(
      @config_model.parse_toml_strict(prefix + header + "\n") is Ok(_),
    )
  }
  for header in ["[server]", "[[server]]", "[server.host.other]"] {
    assert_true(
      @config_model.parse_toml_strict(prefix + header + "\n") is Err(_),
    )
  }
}
