/// - **Overlay**: sum-view — Draft 2020-12 (and Draft-07) JSON Schema export with `$defs` cycle handling.

///|
/// The JSON Schema Draft 2020-12 meta-schema URI.
pub let draft_2020_12_uri : String = "https://json-schema.org/draft/2020-12/schema"

///|
/// The JSON Schema Draft-07 meta-schema URI.
pub let draft_07_uri : String = "http://json-schema.org/draft-07/schema#"

///|
/// A JSON Schema Draft 2020-12 document separated into its root `schema` and shared
/// `$defs` `definitions` map (Effect `JsonSchema.Document<"draft-2020-12">`).
#derive(Eq)
pub(all) struct JsonSchemaDocument {
  schema : Json
  definitions : Map[String, Json]
}

///|
priv struct JsBuilder {
  defs : Map[String, Json]
  active : Array[(SuspendCell, String)]
  mut next_id : Int32
}

///|
fn JsBuilder::make() -> JsBuilder {
  { defs: Map([]), active: [], next_id: 1, }
}

///|
fn JsBuilder::alloc_name(self : JsBuilder, hint : String?) -> String {
  match hint {
    Some(name) if name.length() > 0 => {
      if !self.defs.contains(name) {
        return name
      }
      let mut suffix = 2
      while self.defs.contains("\{name}_\{suffix}") {
        suffix += 1
      }
      "\{name}_\{suffix}"
    }
    _ => {
      let mut name = "Def\{self.next_id}"
      self.next_id += 1
      while self.defs.contains(name) {
        name = "Def\{self.next_id}"
        self.next_id += 1
      }
      name
    }
  }
}

///|
fn JsBuilder::find_active(self : JsBuilder, cell : SuspendCell) -> String? {
  for entry in self.active {
    if physical_equal(entry.0, cell) {
      return Some(entry.1)
    }
  }
  None
}

///|
/// Local `$ref` to the `$defs` entry `name`: the key is JSON-Pointer escaped
/// (`~` → `~0`, `/` → `~1`) and percent-encoded for a URI fragment, as Effect's
/// `formatUriFragmentToken` does, so identifiers such as `"a/b c"` stay resolvable.
fn defs_ref(name : String) -> String {
  "#/$defs/" + @Data.JsonPointer::format_uri_fragment_token(name)
}

///|
fn ref_json(name : String) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["$ref"] = Json::string(defs_ref(name))
  Json::object(obj)
}

///|
fn apply_annotations(obj : Map[String, Json], ann : Annotations) -> Unit {
  if ann.title is Some(t) {
    obj["title"] = Json::string(t)
  }
  if ann.description is Some(d) {
    obj["description"] = Json::string(d)
  }
  if ann.examples.length() > 0 {
    obj["examples"] = Json::array(ann.examples)
  }
  if ann.default is Some(d) {
    obj["default"] = d
  }
}

///|
fn apply_checks(
  obj : Map[String, Json],
  ast : Ast,
  checks : Array[CheckMeta],
) -> Unit {
  for c in checks {
    match c {
      MinLength(n) =>
        match ast {
          AString => obj["minLength"] = Json::number(n.to_double())
          AArray(_) | ATuple(_) => obj["minItems"] = Json::number(n.to_double())
          ARecord(_, _) | AObject(_) =>
            obj["minProperties"] = Json::number(n.to_double())
          _ => ()
        }
      MaxLength(n) =>
        match ast {
          AString => obj["maxLength"] = Json::number(n.to_double())
          AArray(_) | ATuple(_) => obj["maxItems"] = Json::number(n.to_double())
          ARecord(_, _) | AObject(_) =>
            obj["maxProperties"] = Json::number(n.to_double())
          _ => ()
        }
      Format(f) => obj["format"] = Json::string(f)
      Unique =>
        if ast is (AArray(_) | ATuple(_)) {
          obj["uniqueItems"] = Json::boolean(true)
        }
      Minimum(d, exclusive) =>
        if exclusive {
          obj["exclusiveMinimum"] = Json::number(d)
        } else {
          obj["minimum"] = Json::number(d)
        }
      Maximum(d, exclusive) =>
        if exclusive {
          obj["exclusiveMaximum"] = Json::number(d)
        } else {
          obj["maximum"] = Json::number(d)
        }
      MultipleOf(d) => obj["multipleOf"] = Json::number(d)
      Integral => if ast is ANumber { obj["type"] = Json::string("integer") }
      Pattern(pat) => add_json_schema_pattern(obj, pat)
      StartsWith(prefix) =>
        if prefix != "" {
          add_json_schema_pattern(obj, "^" + escape_json_schema_regex(prefix))
        }
      EndsWith(suffix) =>
        if suffix != "" {
          add_json_schema_pattern(obj, escape_json_schema_regex(suffix) + "$")
        }
      Includes(part) =>
        if part != "" {
          add_json_schema_pattern(obj, escape_json_schema_regex(part))
        }
      Trimmed => add_json_schema_pattern(obj, "^\\S[\\s\\S]*\\S$|^\\S$|^$")
      Uppercased => add_json_schema_pattern(obj, "^[^a-z]*$")
      Lowercased => add_json_schema_pattern(obj, "^[^A-Z]*$")
      Capitalized => add_json_schema_pattern(obj, "^(?:[^a-z][\\s\\S]*)?$")
      Uncapitalized => add_json_schema_pattern(obj, "^(?:[^A-Z][\\s\\S]*)?$")
      Ascii => ()
    }
  }
}

///|
/// JSON type name of a literal value, as Effect's JSON Schema output uses it.
fn literal_json_type(v : Json) -> String {
  match v {
    String(_) => "string"
    Number(_, ..) => "number"
    True | False => "boolean"
    Null => "null"
    Array(_) => "array"
    Object(_) => "object"
  }
}

///|
/// Set `pattern`, or add it to `allOf` when the schema already has one
/// (Effect's layout for several pattern checks).
fn add_json_schema_pattern(obj : Map[String, Json], pattern : String) -> Unit {
  if !obj.contains("pattern") {
    obj["pattern"] = Json::string(pattern)
    return
  }
  let entry : Json = { "pattern": Json::string(pattern) }
  match obj.get("allOf") {
    Some(Array(items)) => items.push(entry)
    _ => obj["allOf"] = Json::array([entry])
  }
}

///|
/// Escape regular-expression metacharacters (Effect `RegExp.escape`).
fn escape_json_schema_regex(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if "/\\^$*+?.()|[]{}".contains_char(c) {
      buf.write_char('\\')
    }
    buf.write_char(c)
  }
  buf.to_string()
}

///|
fn ref_json_with_site(name : String, node : Node, target_ast : Ast) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["$ref"] = Json::string(defs_ref(name))
  apply_checks(obj, target_ast, node.checks)
  apply_annotations(obj, node.ann)
  Json::object(obj)
}

///|
fn ref_json_with_site_diff(
  name : String,
  node : Node,
  def_json : Json?,
) -> Json {
  let site : Map[String, Json] = Map([])
  apply_checks(site, node.ast, node.checks)
  apply_annotations(site, node.ann)
  let obj : Map[String, Json] = Map([])
  obj["$ref"] = Json::string(defs_ref(name))
  match def_json {
    Some(Object(def_map)) =>
      for k, v in site {
        if def_map.get(k) != Some(v) {
          obj[k] = v
        }
      }
    _ =>
      for k, v in site {
        obj[k] = v
      }
  }
  Json::object(obj)
}

///|
fn JsBuilder::emit_node(self : JsBuilder, node : Node, is_root : Bool) -> Json {
  match node.ast {
    ASuspend(cell) => {
      match self.find_active(cell) {
        Some(name) => {
          let target_ast = match cell.cached {
            Some(t) => t.ast
            None => cell.force().ast
          }
          return ref_json_with_site(name, node, target_ast)
        }
        None => ()
      }
      let target = cell.force()
      let hint = match node.ann.identifier {
        Some(id) => Some(id)
        None => target.ann.identifier
      }
      let name = self.alloc_name(hint)
      self.active.push((cell, name))
      // Insert placeholder so sibling references see the name as taken.
      self.defs[name] = Json::empty_object()
      // Preserve non-object emitted schemas (e.g. `never` -> `false`) verbatim.
      self.defs[name] = self.emit_node_body(target)
      return ref_json_with_site(name, node, target.ast)
    }
    _ => ()
  }
  if !is_root && node.ann.identifier is Some(id) && id.length() > 0 {
    if !self.defs.contains(id) {
      self.defs[id] = Json::empty_object()
      self.defs[id] = self.emit_node_body(node)
      return ref_json(id)
    }
    return ref_json_with_site_diff(id, node, self.defs.get(id))
  }
  self.emit_node_body(node)
}

///|
fn JsBuilder::emit_node_body(self : JsBuilder, node : Node) -> Json {
  let obj : Map[String, Json] = Map([])
  match node.ast {
    AString => obj["type"] = Json::string("string")
    ANumber => obj["type"] = Json::string("number")
    AInteger => obj["type"] = Json::string("integer")
    ABoolean => obj["type"] = Json::string("boolean")
    ANull => obj["type"] = Json::string("null")
    AUnknown => ()
    ALiteral(values) => {
      // Effect's form: `{"type": t, "enum": [...]}` when every value has the
      // same JSON type, otherwise an `anyOf` of one such schema per value.
      if values.is_empty() {
        return Json::boolean(false)
      }
      let types = values.map(literal_json_type)
      if types.iter().all(t => t == types[0]) {
        obj["type"] = Json::string(types[0])
        obj["enum"] = Json::array(values)
      } else {
        obj["anyOf"] = Json::array(
          values.mapi((i, v) => {
            "type": Json::string(types[i]),
            "enum": Json::array([v]),
          }),
        )
      }
    }
    AArray(elem) => {
      obj["type"] = Json::string("array")
      obj["items"] = self.emit_node(elem, false)
    }
    ATuple(elems) => {
      obj["type"] = Json::string("array")
      obj["prefixItems"] = Json::array(elems.map(e => self.emit_node(e, false)))
      obj["items"] = Json::boolean(false)
      let n = elems.length().to_double()
      obj["minItems"] = Json::number(n)
      obj["maxItems"] = Json::number(n)
    }
    ARecord(val, key_opt) => {
      obj["type"] = Json::string("object")
      obj["additionalProperties"] = self.emit_node(val, false)
      match key_opt {
        Some(kn) => obj["propertyNames"] = self.emit_node(kn, false)
        None => ()
      }
    }
    AObject(props) => {
      obj["type"] = Json::string("object")
      let properties : Map[String, Json] = Map([])
      let required : Array[Json] = []
      for p in props {
        let prop_json = self.emit_node(p.node, false)
        let prop_final = match p.default {
          Some(d) =>
            match prop_json {
              Object(m) => {
                let copy = m.copy()
                if !copy.contains("default") {
                  copy["default"] = d
                }
                Json::object(copy)
              }
              _ => prop_json
            }
          None => prop_json
        }
        properties[p.key] = prop_final
        if p.required {
          required.push(Json::string(p.key))
        }
      }
      obj["properties"] = Json::object(properties)
      if required.length() > 0 {
        obj["required"] = Json::array(required)
      }
      obj["additionalProperties"] = Json::boolean(false)
    }
    AUnion(members, one_of) => {
      let keyword = if one_of { "oneOf" } else { "anyOf" }
      obj[keyword] = Json::array(members.map(m => self.emit_node(m, false)))
    }
    ASuspend(cell) => return self.emit_node(cell.force(), false)
    ADeclare(custom) =>
      match custom {
        Some(Object(m)) =>
          for k, v in m {
            obj[k] = v
          }
        Some(other) => return other
        None => ()
      }
  }
  apply_checks(obj, node.ast, node.checks)
  apply_annotations(obj, node.ann)
  Json::object(obj)
}

///|
/// Export this schema as a Draft 2020-12 `JsonSchemaDocument` (Effect `Schema.toJsonSchemaDocument`).
pub fn[A] Schema::to_json_schema_document(
  self : Schema[A],
) -> JsonSchemaDocument {
  let builder = JsBuilder::make()
  let schema = builder.emit_node(self.node, true)
  { schema, definitions: builder.defs, }
}

///|
/// JSON Schema dialect rendered by `JsonSchemaDocument::to_json`.
#derive(Eq)
pub(all) enum JsonSchemaDialect {
  /// Draft 2020-12 (`$defs`, `prefixItems`): the document's native dialect.
  Draft2020_12
  /// Draft-07 (`definitions`, `items` + `additionalItems`).
  Draft07
  /// Draft-04 (`definitions`, boolean exclusive bounds, `enum` for `const`).
  Draft04
}

///|
/// Render this document as one self-contained JSON Schema object in `dialect`
/// (default Draft 2020-12), with the dialect's `"$schema"` URI and, when
/// non-empty, its definitions pool (`"$defs"` for 2020-12, `"definitions"`
/// for Draft-07 and Draft-04, where the converted `$ref`s point).
/// Draft-07 and Draft-04 apply Effect's `JsonSchema.toDocumentDraft07` /
/// `toDocumentDraft04` conversions.
pub fn JsonSchemaDocument::to_json(
  self : JsonSchemaDocument,
  dialect~ : JsonSchemaDialect = Draft2020_12,
) -> Json {
  match dialect {
    Draft2020_12 => self.render_draft2020_12()
    Draft07 => self.render_draft07()
    Draft04 => self.render_draft04()
  }
}

///|
fn JsonSchemaDocument::render_draft2020_12(self : JsonSchemaDocument) -> Json {
  let root : Map[String, Json] = Map([])
  root["$schema"] = Json::string(draft_2020_12_uri)
  match self.schema {
    Object(m) =>
      for k, v in m {
        root[k] = v
      }
    _ => return self.schema
  }
  if self.definitions.length() > 0 {
    root["$defs"] = Json::object(self.definitions)
  }
  Json::object(root)
}

///|
fn rewrite_to_draft07(j : Json) -> Json {
  match j {
    Array(xs) => Json::array(xs.map(rewrite_to_draft07))
    Object(m) => {
      let out : Map[String, Json] = Map([])
      let has_prefix_items = m.contains("prefixItems")
      for k, v in m {
        if k == "$ref" {
          match v {
            String(s) if s.has_prefix("#/$defs/") => {
              let suffix = s.to_array()[8:] |> String::from_array
              out["$ref"] = Json::string("#/definitions/\{suffix}")
            }
            _ => out[k] = v
          }
        } else if k == "prefixItems" {
          out["items"] = rewrite_to_draft07(v)
        } else if k == "items" && has_prefix_items {
          out["additionalItems"] = rewrite_to_draft07(v)
        } else {
          out[k] = rewrite_to_draft07(v)
        }
      }
      Json::object(out)
    }
    _ => j
  }
}

///|
/// Draft-07 rendering: rewrites `$defs` to `definitions` and `prefixItems` to
/// `items` + `additionalItems`.
fn JsonSchemaDocument::render_draft07(self : JsonSchemaDocument) -> Json {
  let root : Map[String, Json] = Map([])
  root["$schema"] = Json::string(draft_07_uri)
  match rewrite_to_draft07(self.schema) {
    Object(m) =>
      for k, v in m {
        root[k] = v
      }
    other => return other
  }
  if self.definitions.length() > 0 {
    let defs : Map[String, Json] = Map([])
    for k, v in self.definitions {
      defs[k] = rewrite_to_draft07(v)
    }
    root["definitions"] = Json::object(defs)
  }
  Json::object(root)
}

///|
/// Export this schema directly as a Draft 2020-12 JSON Schema `Json` object.
pub fn[A] Schema::to_json_schema(self : Schema[A]) -> Json {
  self.to_json_schema_document().to_json()
}
