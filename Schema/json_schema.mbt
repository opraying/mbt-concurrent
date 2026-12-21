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
  def_bases : Map[String, Json]
  def_names : Map[String, Array[String]]
  active : Array[(SuspendCell, String)]
  mut next_id : Int32
  /// `additionalProperties` of struct objects: `true` unless excess
  /// properties are rejected.
  open_objects : Bool
}

///|
fn JsBuilder::make(on_excess_property : OnExcessProperty) -> JsBuilder {
  {
    defs: Map([]),
    def_bases: Map([]),
    def_names: Map([]),
    active: [],
    next_id: 1,
    open_objects: on_excess_property == Ignore,
  }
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
/// `minLength` for a string length check of `n` UTF-16 code units: JSON Schema
/// counts code points and one code point takes at most two UTF-16 units, so the
/// exported bound is `ceil(n / 2)` (Effect `isMinLength`). Exporting `n` would
/// reject strings such as `"😀"` (one code point, two units) that the check
/// accepts for `n = 2`. `maxLength` needs no adjustment: at most `n` units
/// implies at most `n` code points.
fn string_min_length(n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    (n + 1) / 2
  }
}

///|
fn is_lower_bound_keyword(key : String) -> Bool {
  key
  is ("minimum"
  | "exclusiveMinimum"
  | "minLength"
  | "minItems"
  | "minProperties")
}

///|
fn is_upper_bound_keyword(key : String) -> Bool {
  key
  is ("maximum"
  | "exclusiveMaximum"
  | "maxLength"
  | "maxItems"
  | "maxProperties")
}

///|
/// Add one check keyword to `obj` the way Effect inlines a check
/// (`mergeInlineCheck`): a new keyword is set; a repeated bound keeps the
/// tighter value; any other repeated keyword (`pattern`, `multipleOf`,
/// `format`, ...) is added to `allOf` as `{key: value}`. Then an inclusive
/// bound implied by the exclusive one on the same side (or the reverse) is
/// dropped.
fn add_json_schema_keyword(
  obj : Map[String, Json],
  key : String,
  value : Json,
) -> Unit {
  match (obj.get(key), value) {
    (None, _) => obj[key] = value
    (Some(Number(a, ..)), Number(b, ..)) if is_lower_bound_keyword(key) =>
      obj[key] = Json::number(if a >= b { a } else { b })
    (Some(Number(a, ..)), Number(b, ..)) if is_upper_bound_keyword(key) =>
      obj[key] = Json::number(if a <= b { a } else { b })
    _ => {
      let entry : Map[String, Json] = Map([])
      entry[key] = value
      match obj.get("allOf") {
        Some(Array(items)) => items.push(Json::object(entry))
        _ => obj["allOf"] = Json::array([Json::object(entry)])
      }
      return
    }
  }
  match (obj.get("minimum"), obj.get("exclusiveMinimum")) {
    (Some(Number(inclusive, ..)), Some(Number(exclusive, ..))) =>
      obj.remove(
        if exclusive >= inclusive {
          "minimum"
        } else {
          "exclusiveMinimum"
        },
      )
    _ => ()
  }
  match (obj.get("maximum"), obj.get("exclusiveMaximum")) {
    (Some(Number(inclusive, ..)), Some(Number(exclusive, ..))) =>
      obj.remove(
        if exclusive <= inclusive {
          "maximum"
        } else {
          "exclusiveMaximum"
        },
      )
    _ => ()
  }
}

///|
fn apply_checks(
  obj : Map[String, Json],
  ast : Ast,
  checks : Array[CheckMeta],
) -> Unit {
  fn count(n : Int32) -> Json {
    Json::number(n.to_double())
  }

  for c in checks {
    match c {
      MinLength(n) =>
        match ast {
          AString =>
            add_json_schema_keyword(
              obj,
              "minLength",
              count(string_min_length(n)),
            )
          AArray(_) | ATuple(_) =>
            add_json_schema_keyword(obj, "minItems", count(n))
          ARecord(_, _) | AObject(_) =>
            add_json_schema_keyword(obj, "minProperties", count(n))
          // No JSON type (Effect `type === undefined`): the check may apply to
          // a string or an array.
          AUnion(_, _) | AUnknown => {
            add_json_schema_keyword(
              obj,
              "minLength",
              count(string_min_length(n)),
            )
            add_json_schema_keyword(obj, "minItems", count(n))
          }
          _ => ()
        }
      MaxLength(n) =>
        match ast {
          AString => add_json_schema_keyword(obj, "maxLength", count(n))
          AArray(_) | ATuple(_) =>
            add_json_schema_keyword(obj, "maxItems", count(n))
          ARecord(_, _) | AObject(_) =>
            add_json_schema_keyword(obj, "maxProperties", count(n))
          AUnion(_, _) | AUnknown => {
            add_json_schema_keyword(obj, "maxLength", count(n))
            add_json_schema_keyword(obj, "maxItems", count(n))
          }
          _ => ()
        }
      MinCodePoints(n) =>
        if ast is (AString | AUnion(_, _) | AUnknown) {
          add_json_schema_keyword(obj, "minLength", count(n))
        }
      MaxCodePoints(n) =>
        if ast is (AString | AUnion(_, _) | AUnknown) {
          add_json_schema_keyword(obj, "maxLength", count(n))
        }
      Finite => ()
      Format(f) => {
        // "uuid:<version>" is an arbitrary-generation hint; JSON Schema only
        // knows the "uuid" format (Effect isUUID(version) exports "uuid").
        let f = if f.has_prefix("uuid:") { "uuid" } else { f }
        add_json_schema_keyword(obj, "format", Json::string(f))
      }
      Unique =>
        if ast is (AArray(_) | ATuple(_)) {
          add_json_schema_keyword(obj, "uniqueItems", Json::boolean(true))
        }
      Minimum(d, exclusive) =>
        add_json_schema_keyword(
          obj,
          if exclusive {
            "exclusiveMinimum"
          } else {
            "minimum"
          },
          Json::number(d),
        )
      Maximum(d, exclusive) =>
        add_json_schema_keyword(
          obj,
          if exclusive {
            "exclusiveMaximum"
          } else {
            "maximum"
          },
          Json::number(d),
        )
      MultipleOf(d) =>
        add_json_schema_keyword(obj, "multipleOf", Json::number(d))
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
      NonEmptyRest => ()
      Group(members) => {
        // Effect's FilterGroup: `{allOf: [member fragments]}`, where a
        // member's `type: integer` is lifted onto a number schema.
        let fragments : Array[Json] = []
        for part in members {
          let fragment : Map[String, Json] = Map([])
          apply_checks(fragment, ast, part)
          if fragment.get("type") is Some(String("integer")) {
            fragment.remove("type")
            obj["type"] = Json::string("integer")
          }
          if !fragment.is_empty() {
            fragments.push(Json::object(fragment))
          }
        }
        if !fragments.is_empty() {
          match obj.get("allOf") {
            Some(Array(items)) => items.append(fragments)
            _ => obj["allOf"] = Json::array(fragments)
          }
        }
      }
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
/// `Schema::number()`'s node: a number or one of the JSON codec's strings
/// `"Infinity"`, `"-Infinity"`, `"NaN"` (Effect's `Number` JSON encoding).
fn is_number_encoding(node : Node) -> Bool {
  guard node.ast is AUnion([num, special], false) else { return false }
  num.ast is ANumber &&
  num.checks.is_empty() &&
  special.ast is ALiteral(values) &&
  values.length() == 3 &&
  values.contains(Json::string("Infinity")) &&
  values.contains(Json::string("-Infinity")) &&
  values.contains(Json::string("NaN"))
}

///|
/// The node to export for `node`, following Effect's JSON codec for `Number`:
/// with a finite or integer check (`is_finite`, `is_int`, `is_int32`, ...) no
/// non-finite value can decode, so the JSON form is a plain number carrying the
/// checks; otherwise the
/// JSON form is the number-or-non-finite-string encoding and the checks are
/// dropped (they constrain the decoded `Double`, not the JSON value), as
/// `Schema.toJsonSchemaDocument` does. Annotations are kept either way.
fn json_schema_view(node : Node) -> Node {
  if node.checks.is_empty() || !is_number_encoding(node) {
    return node
  }
  if flatten_metas(node.checks).iter().any(c => c is (Integral | Finite)) {
    { ..node, ast: ANumber, }
  } else {
    { ..node, checks: [], }
  }
}

///|
/// Effect's `compactEnums`: a union whose members are all `{"type": t, "enum": [...]}`
/// with the same `t` and no repeated value becomes one such schema.
fn compact_json_schema_enums(members : Array[Json]) -> Json? {
  let mut shared : Json? = None
  let values : Array[Json] = []
  for m in members {
    guard m is Object(o) &&
      o.length() == 2 &&
      o.get("type") is Some(t) &&
      o.get("enum") is Some(Array(vs)) &&
      vs.length() > 0 else {
      return None
    }
    match shared {
      None => shared = Some(t)
      Some(s) => if s != t { return None }
    }
    for v in vs {
      if values.contains(v) {
        return None
      }
      values.push(v)
    }
  }
  match shared {
    Some(t) => Some({ "type": t, "enum": Json::array(values) })
    None => None
  }
}

///|
fn JsBuilder::emit_node(self : JsBuilder, node : Node, is_root : Bool) -> Json {
  let node = json_schema_view(node)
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
      let base = self.emit_node_base(node)
      self.def_bases[id] = base
      self.defs[id] = apply_node_extras(base, node)
      self.def_names[id] = [id]
      return ref_json(id)
    }
    let base = self.emit_node_base(node)
    let full = apply_node_extras(base, node)
    let candidates = self.def_names.get(id).unwrap_or([id])
    for cand in candidates {
      if self.defs.get(cand) == Some(full) {
        return ref_json(cand)
      }
      if self.def_bases.get(cand) == Some(base) &&
        def_compatible_with_site(self.defs.get(cand), base, full) {
        return ref_json_with_site_diff(cand, node, self.defs.get(cand))
      }
    }
    let name = self.alloc_name(Some(id))
    self.def_bases[name] = base
    self.defs[name] = full
    match self.def_names.get(id) {
      Some(names) => names.push(name)
      None => self.def_names[id] = [id, name]
    }
    return ref_json(name)
  }
  self.emit_node_body(node)
}

///|
fn is_site_annotation_key(key : String) -> Bool {
  key is ("title" | "description" | "default" | "examples")
}

///|
fn def_compatible_with_site(def_json : Json?, base : Json, full : Json) -> Bool {
  match (def_json, base, full) {
    (Some(Object(def_map)), Object(base_map), Object(full_map)) => {
      for k, v in def_map {
        if !is_site_annotation_key(k) &&
          base_map.get(k) != Some(v) &&
          full_map.get(k) != Some(v) {
          return false
        }
      }
      true
    }
    (Some(d), _, f) => d == f
    _ => false
  }
}

///|
fn apply_node_extras(base : Json, node : Node) -> Json {
  match base {
    Object(m) => {
      let obj : Map[String, Json] = Map([])
      for k, v in m {
        obj[k] = v
      }
      apply_checks(obj, node.ast, node.checks)
      apply_annotations(obj, node.ann)
      Json::object(obj)
    }
    other => other
  }
}

///|
fn JsBuilder::emit_node_body(self : JsBuilder, node : Node) -> Json {
  let node = json_schema_view(node)
  apply_node_extras(self.emit_node_base(node), node)
}

///|
fn JsBuilder::emit_node_base(self : JsBuilder, node : Node) -> Json {
  let node = json_schema_view(node)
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
      let items = self.emit_node(elem, false)
      if node.checks.iter().any(c => c is NonEmptyRest) {
        obj["prefixItems"] = Json::array([items])
      }
      obj["items"] = items
    }
    ATuple(elems) => {
      // Effect's form: `maxItems` bounds the tuple to its elements, so no
      // `items: false`; an empty tuple is `items: false`.
      obj["type"] = Json::string("array")
      if elems.is_empty() {
        obj["items"] = Json::boolean(false)
      } else {
        obj["prefixItems"] = Json::array(
          elems.map(e => self.emit_node(e, false)),
        )
        let n = elems.length().to_double()
        obj["maxItems"] = Json::number(n)
        obj["minItems"] = Json::number(n)
      }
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
      // What the decoder does with undeclared keys: kept open by default
      // (`OnExcessProperty::Ignore`), closed for `Reject`.
      obj["additionalProperties"] = Json::boolean(self.open_objects)
    }
    AUnion(members, one_of) => {
      let emitted = members.map(m => self.emit_node(m, false))
      if one_of {
        obj["oneOf"] = Json::array(emitted)
      } else {
        match
          (if emitted.length() > 1 {
            compact_json_schema_enums(emitted)
          } else {
            None
          }) {
          Some(Object(compacted)) =>
            for k, v in compacted {
              obj[k] = v
            }
          _ => {
            // A member that is only an `anyOf` adds no constraint of its own,
            // so its alternatives are spliced in (Effect's layout).
            let flat : Array[Json] = []
            for m in emitted {
              match m {
                Object(o) if o.length() == 1 &&
                  o.get("anyOf") is Some(Array(alts)) => flat.append(alts)
                _ => flat.push(m)
              }
            }
            obj["anyOf"] = Json::array(flat)
          }
        }
      }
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
  if node.content_json is Some(inner) {
    obj["contentMediaType"] = Json::string("application/json")
    // Effect writes the number encoding's strings in this schema's
    // `Number` order (NaN first) inside `contentSchema`.
    obj["contentSchema"] = content_schema_number_order(
      self.emit_node(inner, false),
    )
  }
  Json::object(obj)
}

///|
/// `schema` with every non-finite number `enum` written `["NaN", "Infinity",
/// "-Infinity"]`, as Effect's `fromJsonString` exports its `contentSchema`.
fn content_schema_number_order(schema : Json) -> Json {
  match schema {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        out[k] = if k == "enum" &&
          v == Json::array(["Infinity", "-Infinity", "NaN"]) {
          Json::array(["NaN", "Infinity", "-Infinity"])
        } else {
          content_schema_number_order(v)
        }
      }
      Json::object(out)
    }
    Array(items) => Json::array(items.map(content_schema_number_order))
    other => other
  }
}

///|
/// Export this schema as a Draft 2020-12 `JsonSchemaDocument` (Effect
/// `Schema.toJsonSchemaDocument`). The document describes the JSON this
/// schema decodes, as Effect's describes the encoded side of
/// `Schema.toCodecJson`; it is a preliminary check, the decoder stays the
/// authority. Following Effect:
/// - Struct objects get `additionalProperties` from `on_excess_property`, the
///   option the decoder takes: `Ignore` (the default of both) emits `true`,
///   since undeclared keys are accepted and dropped; `Reject` emits `false`.
/// - `Schema::number()` is `{"anyOf": [{"type": "number"}, {"type": "string",
///   "enum": ["Infinity", "-Infinity", "NaN"]}]}`. Its checks (`is_between`,
///   `is_greater_than`, `is_multiple_of`, ...) constrain the decoded
///   `Double` and are not exported, unless a finite or integer check
///   (`is_finite`, `is_int`, `is_int32`) rules out the non-finite values:
///   then it is `{"type": "number"}` (`"integer"` with an integer check)
///   with the checks, like `Schema::finite()`.
/// - String `minLength` is `ceil(n / 2)` for a length check of `n` UTF-16
///   code units (`is_min_length`; JSON Schema counts code points, and a code
///   point takes one or two units); `maxLength` is `n`. Code-point checks
///   (`is_min_code_points`, ...) export their bound as is.
/// - A repeated bound keeps the tighter value, an inclusive bound implied by
///   the exclusive one is dropped, other repeated keywords go to `allOf`.
/// - Tuples are `prefixItems` with `minItems`/`maxItems`; an `anyOf` union
///   splices members that are themselves only an `anyOf` and merges members
///   that are enums of one JSON type.
pub fn[A] Schema::to_json_schema_document(
  self : Schema[A],
  on_excess_property~ : OnExcessProperty = Ignore,
) -> JsonSchemaDocument {
  let builder = JsBuilder::make(on_excess_property)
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
/// Export this schema directly as a Draft 2020-12 JSON Schema `Json` object
/// (see `Schema::to_json_schema_document` for `on_excess_property` and the
/// export rules).
pub fn[A] Schema::to_json_schema(
  self : Schema[A],
  on_excess_property~ : OnExcessProperty = Ignore,
) -> Json {
  self.to_json_schema_document(on_excess_property~).to_json()
}
