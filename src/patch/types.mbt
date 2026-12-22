///|
/// Operation kind inside a portable `StructuralPatch`.
#derive(Eq, @debug.Debug, Hash, ToJson)
pub(all) enum PatchOpKind {
  InsertDeclaration
  ModifyDeclaration
  DeleteDeclaration
  MoveAndModifyDeclaration
  ReorderDeclaration
  ReformatDeclaration
}

///|
/// A single declaration- or config-entry-level operation extracted from `(base -> modified)`.
#derive(Eq, @debug.Debug, ToJson)
pub(all) struct StructuralHunk {
  op : PatchOpKind
  syntax_kind : String
  signature : String?
  old_line : Int32?
  new_line : Int32?
  before_snippet : String?
  after_snippet : String?
  summary : String
}

///|
/// Portable structural patch capturing AST declaration hunks, semantic config-path deltas,
/// and origin snapshots so changes can be audited or cherry-picked onto diverged branches.
#derive(Eq, @debug.Debug, ToJson)
pub(all) struct StructuralPatch {
  language : @cst.Language
  path_hint : String
  base_hash : UInt64
  modified_hash : UInt64
  base_source : String
  modified_source : String
  hunks : Array[StructuralHunk]
  config_changes : Array[@config_model.ConfigPathChange]
}

///|
/// Result of applying a `StructuralPatch` or performing a 3-way structural cherry-pick
/// onto a target revision.
#derive(Eq, @debug.Debug, ToJson)
pub(all) struct CherryPickResult {
  merged_text : String
  conflict_count : Int32
  line_diff3_conflicts : Int32
  language : @cst.Language
  syntax_valid : Bool
  safety_fallback_used : Bool
  applied_hunks : Int32
  events : Array[@merger.ResolutionEvent]
}

///|
/// True if the structural patch / cherry-pick applied with zero conflicts.
pub fn CherryPickResult::is_clean(self : CherryPickResult) -> Bool {
  self.conflict_count == 0 && self.syntax_valid
}
