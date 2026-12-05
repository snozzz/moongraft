///|
/// Canonical semantic representation of structured configuration documents
/// (`JSON`, `TOML 1.0`, `YAML 1.2`, and `moon.pkg` / `moon.mod` manifests).
#derive(Eq, @debug.Debug, ToJson)
pub(all) enum ConfigValue {
  NullVal
  BoolVal(Bool)
  IntVal(Int64)
  FloatVal(String)
  StrVal(String)
  DateTimeVal(String)
  ArrayVal(Array[ConfigValue])
  MapVal(Array[(String, ConfigValue)])
  MultiDocVal(Array[ConfigValue])
}

///|
/// Kind of semantic mutation at a configuration key path.
#derive(Eq, @debug.Debug, Hash, ToJson)
pub(all) enum ConfigDiffKind {
  Added
  Removed
  Modified
}

///|
/// Structured path-level semantic change between two configuration documents.
#derive(Eq, @debug.Debug, ToJson)
pub(all) struct ConfigPathChange {
  kind : ConfigDiffKind
  path : String
  old_value : String?
  new_value : String?
}

///|
/// Result of strict specification validation on a configuration document.
#derive(Eq, @debug.Debug, ToJson)
pub(all) struct ConfigValidationReport {
  valid : Bool
  language : @cst.Language
  document_count : Int32
  errors : Array[String]
}

///|
/// Look up a key inside a `MapVal` entry array.
pub fn map_lookup(
  entries : Array[(String, ConfigValue)],
  key : String,
) -> ConfigValue? {
  for pair in entries {
    if pair.0 == key {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Order-independent semantic equality on `ConfigValue` (`MapVal` compares key sets
/// and values independent of key insertion order; `ArrayVal` and `MultiDocVal` preserve order).
pub fn ConfigValue::semantic_eq(
  self : ConfigValue,
  other : ConfigValue,
) -> Bool {
  match (self, other) {
    (NullVal, NullVal) => true
    (BoolVal(a), BoolVal(b)) => a == b
    (IntVal(a), IntVal(b)) => a == b
    (FloatVal(a), FloatVal(b)) => a == b
    (StrVal(a), StrVal(b)) => a == b
    (DateTimeVal(a), DateTimeVal(b)) => a == b
    (ArrayVal(xs), ArrayVal(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i = 0; i < xs.length(); i = i + 1 {
        if !xs[i].semantic_eq(ys[i]) {
          return false
        }
      }
      true
    }
    (MultiDocVal(xs), MultiDocVal(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i = 0; i < xs.length(); i = i + 1 {
        if !xs[i].semantic_eq(ys[i]) {
          return false
        }
      }
      true
    }
    (MapVal(xs), MapVal(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for pair in xs {
        match map_lookup(ys, pair.0) {
          Some(yv) => if !pair.1.semantic_eq(yv) { return false }
          None => return false
        }
      }
      true
    }
    _ => false
  }
}

///|
/// Render a compact canonical string representation of `ConfigValue` for diff reports
/// and sequence element comparison.
pub fn ConfigValue::canonical_repr(self : ConfigValue) -> String {
  let buf = StringBuilder()
  write_canonical(self, buf)
  buf.to_string()
}

///|
fn write_canonical(v : ConfigValue, buf : StringBuilder) -> Unit {
  match v {
    NullVal => buf.write_string("null")
    BoolVal(b) => buf.write_string(if b { "true" } else { "false" })
    IntVal(n) => buf.write_string(n.to_string())
    FloatVal(f) => buf.write_string("float(" + f + ")")
    StrVal(s) => {
      buf.write_char('"')
      for ch in s {
        match ch {
          '"' => buf.write_string("\\\"")
          '\\' => buf.write_string("\\\\")
          '\n' => buf.write_string("\\n")
          '\r' => buf.write_string("\\r")
          '\t' => buf.write_string("\\t")
          _ => buf.write_char(ch)
        }
      }
      buf.write_char('"')
    }
    DateTimeVal(dt) => buf.write_string("dt(" + dt + ")")
    ArrayVal(items) => {
      buf.write_char('[')
      for i = 0; i < items.length(); i = i + 1 {
        if i > 0 {
          buf.write_string(", ")
        }
        write_canonical(items[i], buf)
      }
      buf.write_char(']')
    }
    MapVal(entries) => {
      let keys : Array[String] = Array(capacity=entries.length())
      for p in entries {
        keys.push(p.0)
      }
      keys.sort()
      buf.write_char('{')
      for i = 0; i < keys.length(); i = i + 1 {
        if i > 0 {
          buf.write_string(", ")
        }
        let k = keys[i]
        write_canonical(StrVal(k), buf)
        buf.write_string(": ")
        match map_lookup(entries, k) {
          Some(val) => write_canonical(val, buf)
          None => buf.write_string("null")
        }
      }
      buf.write_char('}')
    }
    MultiDocVal(docs) => {
      buf.write_string("docs(")
      for i = 0; i < docs.length(); i = i + 1 {
        if i > 0 {
          buf.write_string(" --- ")
        }
        write_canonical(docs[i], buf)
      }
      buf.write_char(')')
    }
  }
}
