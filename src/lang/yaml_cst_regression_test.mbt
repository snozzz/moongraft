///|
test "YAML CST retains inline document bodies" {
  let source = "--- {a: 1}\n---\nb: 2\n"
  let cst = @lang.parse_cst(source, @cst.Yaml)
  assert_eq(cst.unparse(), source)
  assert_false(cst.has_error)
}

///|
test "YAML CST parses a flow mapping document root" {
  let source = "{a: 1, b: 2}\n"
  let cst = @lang.parse_cst(source, @cst.Yaml)
  assert_eq(cst.unparse(), source)
  assert_false(cst.has_error)
}
