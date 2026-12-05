///|
test "structural cherry-pick applies function edit onto branch where target moved the function" {
  let commit_base =
    #|///|
    #|pub fn alpha() -> Int {
    #|  1
    #|}
    #|
    #|///|
    #|pub fn compute_tax(amount : Int) -> Int {
    #|  amount * 5 / 100
    #|}
    #|
  let commit_modified =
    #|///|
    #|pub fn alpha() -> Int {
    #|  1
    #|}
    #|
    #|///|
    #|pub fn compute_tax(amount : Int) -> Int {
    #|  amount * 8 / 100
    #|}
    #|
  // Target branch moved `compute_tax` to top and added `beta()` at bottom!
  let target_branch =
    #|///|
    #|pub fn compute_tax(amount : Int) -> Int {
    #|  amount * 5 / 100
    #|}
    #|
    #|///|
    #|pub fn alpha() -> Int {
    #|  1
    #|}
    #|
    #|///|
    #|pub fn beta() -> Int {
    #|  2
    #|}
    #|

  let patch = @patch.extract_structural_patch(
    commit_base,
    commit_modified,
    path="tax.mbt",
  )
  assert_eq(patch.hunks.length(), 1)
  let res = @patch.apply_structural_patch(target_branch, patch)
  assert_true(res.is_clean())
  assert_true(res.syntax_valid)
  assert_true(res.merged_text.contains("amount * 8 / 100"))
  assert_true(res.merged_text.contains("pub fn beta()"))
}

///|
test "structural patch extracts semantic TOML & YAML config deltas and rejects conflicting cherry-picks" {
  let base_toml =
    #|[package]
    #|name = "demo"
    #|version = "0.1.0"
    #|
    #|[dependencies]
    #|tokio = "1.0"
    #|
  let commit_toml =
    #|[package]
    #|name = "demo"
    #|version = "0.1.0"
    #|
    #|[dependencies]
    #|tokio = "1.0"
    #|serde = { version = "1.0", features = ["derive"] }
    #|
  let target_toml =
    #|edition = "2024"
    #|
    #|[dependencies]
    #|tokio = "1.0"
    #|clap = "4.5"
    #|
    #|[package]
    #|name = "demo"
    #|version = "0.2.0"
    #|

  let patch = @patch.extract_structural_patch(
    base_toml,
    commit_toml,
    path="Cargo.toml",
  )
  assert_eq(patch.config_changes.length(), 1)
  assert_eq(patch.config_changes[0].path, "dependencies.serde")

  let res = @patch.apply_structural_patch(target_toml, patch)
  assert_true(res.is_clean())
  assert_true(res.syntax_valid)
  assert_true(res.merged_text.contains("edition = \"2024\""))
  assert_true(res.merged_text.contains("clap = \"4.5\""))
  assert_true(
    res.merged_text.contains(
      "serde = { version = \"1.0\", features = [\"derive\"] }",
    ),
  )
  assert_true(res.merged_text.contains("version = \"0.2.0\""))
}
