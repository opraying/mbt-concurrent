/// - **Overlay**: sum-view — Multi-dialect JSON Schema (Draft-04, Draft-07, Draft 2020-12, OpenAPI 3.0/3.1) and `$ref` utilities.

///|
/// The JSON Schema Draft-04 meta-schema URI.
pub let draft_04_uri : String = "http://json-schema.org/draft-04/schema#"

///|
/// The OpenAPI 3.1 base JSON Schema dialect URI.
pub let open_api_3_1_uri : String = "https://spec.openapis.org/oas/3.1/dialect/base"

///|
/// A collection of JSON Schema root schemas sharing one `definitions` pool
/// (Effect `JsonSchema.MultiDocument<Dialect>`).
#derive(Eq)
pub(all) struct JsonSchemaMultiDocument {
  dialect : String
  schemas : Array[Json]
  definitions : Map[String, Json]
}

///|
/// Build a `JsonSchemaMultiDocument` from root `schemas`, shared `definitions`, and `dialect`
/// (defaults to `"draft-2020-12"`).
pub fn JsonSchemaMultiDocument::make(
  schemas : ArrayView[Json],
  definitions~ : Map[String, Json] = Map([]),
  dialect~ : String = "draft-2020-12",
) -> JsonSchemaMultiDocument {
  { dialect, schemas: schemas.to_owned(), definitions: definitions.copy(), }
}

///|
/// Render this `JsonSchemaMultiDocument` as a JSON object with `dialect`, `schemas`,
/// and `definitions`.
pub fn JsonSchemaMultiDocument::to_json(self : JsonSchemaMultiDocument) -> Json {
  let out : Map[String, Json] = Map([])
  out["dialect"] = Json::string(self.dialect)
  out["schemas"] = Json::array(self.schemas)
  out["definitions"] = Json::object(self.definitions)
  Json::object(out)
}

// ---------------------------------------------------------------- URI fragment & key helpers

///|
fn is_valid_openapi_key_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '.' ||
  c == '-' ||
  c == '_'
}

///|
fn is_valid_openapi_key(s : String) -> Bool {
  if s.length() == 0 {
    return false
  }
  for c in s {
    if !is_valid_openapi_key_char(c) {
      return false
    }
  }
  true
}

///|
/// Sanitize a schema definition key so it matches OpenAPI's component schema key pattern
/// `^[a-zA-Z0-9.\-_]+$` (Effect `JsonSchema.sanitizeOpenApiComponentsSchemasKey`).
pub fn sanitize_open_api_components_schemas_key(s : String) -> String {
  if s.length() == 0 {
    return "_"
  }
  let sb = StringBuilder()
  for c in s {
    if is_valid_openapi_key_char(c) {
      sb.write_char(c)
    } else {
      sb.write_char('_')
    }
  }
  sb.to_string()
}

///|
fn is_meta_schema_uri(value : Json, uri : String) -> Bool {
  match value {
    String(s) => {
      let alt = if uri.has_suffix("#") {
        let chars = uri.to_array()
        chars[:chars.length() - 1] |> String::from_array
      } else {
        "\{uri}#"
      }
      s == uri || s == alt
    }
    _ => false
  }
}

///|
fn unescape_json_pointer_token(token : String) -> String {
  let decoded = @percent.decode(token) catch { _ => token }
  let chars = decoded.to_array()
  let sb = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '~' && i + 1 < chars.length() {
      if chars[i + 1] == '1' {
        sb.write_char('/')
        i += 2
        continue
      } else if chars[i + 1] == '0' {
        sb.write_char('~')
        i += 2
        continue
      }
    }
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
fn escape_json_pointer_token(token : String) -> String {
  let sb = StringBuilder()
  for c in token {
    if c == '~' {
      sb.write_string("~0")
    } else if c == '/' {
      sb.write_string("~1")
    } else {
      sb.write_char(c)
    }
  }
  let escaped = sb.to_string()
  let out = StringBuilder()
  for c in escaped {
    let keep = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '-' ||
      c == '.' ||
      c == '_' ||
      c == '~' ||
      c == '$'
    if keep {
      out.write_char(c)
    } else {
      out.write_string(@percent.encode(c.to_string()))
    }
  }
  out.to_string()
}

///|
fn parse_uri_fragment(ref_str : String) -> Array[String]? {
  if !ref_str.has_prefix("#") {
    return None
  }
  if ref_str == "#" {
    return Some([])
  }
  if !ref_str.has_prefix("#/") {
    return None
  }
  let rest = ref_str.to_array()[2:] |> String::from_array
  let parts : Array[String] = []
  for seg in rest.split("/") {
    parts.push(unescape_json_pointer_token(seg.to_owned()))
  }
  Some(parts)
}

///|
fn format_uri_fragment(path : ArrayView[String]) -> String {
  if path.length() == 0 {
    return "#"
  }
  let sb = StringBuilder()
  sb.write_char('#')
  for seg in path {
    sb.write_char('/')
    sb.write_string(escape_json_pointer_token(seg))
  }
  sb.to_string()
}

///|
/// Extract the `$defs` definition key from a local JSON Pointer `$ref` such as
/// `"#/$defs/User"` (Effect `JsonSchema.getReferenceKey`). Returns `None` for
/// external references or pointers outside `#/$defs/<key>`.
pub fn get_reference_key(ref_str : String) -> String? {
  match parse_uri_fragment(ref_str) {
    Some(path) if path.length() == 2 && path[0] == "$defs" => Some(path[1])
    _ => None
  }
}

// ---------------------------------------------------------------- Subschema traversal & rewrite_refs

///|
priv enum SubschemaKind {
  SubMap
  SubArray
  SubSchema
  SubNone
}

///|
fn subschema_kind(key : String) -> SubschemaKind {
  match key {
    "properties"
    | "patternProperties"
    | "$defs"
    | "definitions"
    | "dependentSchemas" => SubMap
    "prefixItems" | "allOf" | "anyOf" | "oneOf" => SubArray
    "items"
    | "additionalItems"
    | "additionalProperties"
    | "propertyNames"
    | "not"
    | "if"
    | "then"
    | "else"
    | "contains"
    | "contentSchema"
    | "unevaluatedItems"
    | "unevaluatedProperties" => SubSchema
    _ => SubNone
  }
}

///|
fn creates_resource(obj : Map[String, Json]) -> Bool {
  match obj.get("$id") {
    Some(String(s)) => s.length() > 0 && !s.has_prefix("#")
    _ => false
  }
}

///|
fn transform_schema_walk(
  node : Json,
  inherited_resource : Bool,
  is_root : Bool,
  on_schema : (Map[String, Json], Bool) -> Unit,
) -> Json {
  match node {
    Object(m) => {
      let in_embedded = inherited_resource || (!is_root && creates_resource(m))
      let out : Map[String, Json] = Map([])
      for k, v in m {
        let next = match subschema_kind(k) {
          SubMap =>
            match v {
              Object(entries) => {
                let mapped : Map[String, Json] = Map([])
                for ek, ev in entries {
                  mapped[ek] = transform_schema_walk(
                    ev, in_embedded, false, on_schema,
                  )
                }
                Json::object(mapped)
              }
              _ => v
            }
          SubArray =>
            match v {
              Array(xs) =>
                Json::array(
                  xs.map(x => {
                    transform_schema_walk(x, in_embedded, false, on_schema)
                  }),
                )
              _ => v
            }
          SubSchema =>
            match v {
              Array(xs) if k == "items" =>
                Json::array(
                  xs.map(x => {
                    transform_schema_walk(x, in_embedded, false, on_schema)
                  }),
                )
              _ => transform_schema_walk(v, in_embedded, false, on_schema)
            }
          SubNone => v
        }
        out[k] = next
      }
      on_schema(out, in_embedded)
      Json::object(out)
    }
    _ => node
  }
}

///|
fn rewrite_schema_ref_in_place(
  obj : Map[String, Json],
  rewrite : (String) -> String,
) -> Unit {
  match obj.get("$ref") {
    Some(String(s)) => obj["$ref"] = Json::string(rewrite(s))
    _ => ()
  }
  match obj.get("$dynamicRef") {
    Some(String(s)) => obj["$dynamicRef"] = Json::string(rewrite(s))
    _ => ()
  }
}

///|
/// Traverse all JSON Schema subschema positions in `schema` and rewrite every string
/// `$ref` and `$dynamicRef` using `rewrite` (Effect `JsonSchema.rewriteRefs`).
pub fn rewrite_refs(schema : Json, rewrite : (String) -> String) -> Json {
  transform_schema_walk(schema, false, true, (obj, _) => {
    rewrite_schema_ref_in_place(obj, rewrite)
  })
}

// ---------------------------------------------------------------- Decoding dialects -> Draft 2020-12

///|
/// Parse a raw Draft 2020-12 JSON Schema object into a `JsonSchemaDocument`, extracting
/// top-level `$defs` into `definitions` (Effect `JsonSchema.fromSchemaDraft2020_12`).
pub fn JsonSchemaDocument::from_schema_draft2020_12(
  js : Json,
) -> JsonSchemaDocument {
  match js {
    Object(m) => {
      let schema_map : Map[String, Json] = Map([])
      let definitions : Map[String, Json] = Map([])
      for k, v in m {
        if k == "$defs" {
          match v {
            Object(defs) =>
              for dk, dv in defs {
                definitions[dk] = dv
              }
            _ => ()
          }
        } else {
          schema_map[k] = v
        }
      }
      { schema: Json::object(schema_map), definitions, }
    }
    other => { schema: other, definitions: Map([]), }
  }
}

///|
fn convert_draft07_node(node : Json) -> Json {
  match node {
    Object(m) => {
      // Draft-07: siblings of `$ref` are ignored except `definitions`.
      if m.get("$ref") is Some(String(ref_str)) {
        let out : Map[String, Json] = Map([])
        let rewritten = match parse_uri_fragment(ref_str) {
          Some(path) if path.length() >= 2 && path[0] == "definitions" => {
            let next : Array[String] = ["$defs"]
            for i in 1..<path.length() {
              next.push(path[i])
            }
            format_uri_fragment(next)
          }
          _ => ref_str
        }
        out["$ref"] = Json::string(rewritten)
        if m.get("definitions") is Some(Object(defs)) {
          let mapped : Map[String, Json] = Map([])
          for dk, dv in defs {
            mapped[dk] = convert_draft07_node(dv)
          }
          out["$defs"] = Json::object(mapped)
        }
        return Json::object(out)
      }
      let out : Map[String, Json] = Map([])
      let mut items_opt : Json? = None
      let mut add_items_opt : Json? = None
      for k, v in m {
        match k {
          "$schema" =>
            out["$schema"] = if is_meta_schema_uri(v, draft_07_uri) {
              Json::string(draft_2020_12_uri)
            } else {
              v
            }
          "$id" =>
            match v {
              String(s) =>
                match s.find("#") {
                  None => out["$id"] = v
                  Some(idx) => {
                    let base = s[:idx].to_owned()
                    let anchor = s[idx + 1:].to_owned()
                    if base.length() > 0 {
                      out["$id"] = Json::string(base)
                    }
                    if anchor.length() > 0 {
                      out["$anchor"] = Json::string(anchor)
                    }
                  }
                }
              _ => out["$id"] = v
            }
          "definitions" =>
            match v {
              Object(defs) => {
                let mapped : Map[String, Json] = Map([])
                for dk, dv in defs {
                  mapped[dk] = convert_draft07_node(dv)
                }
                out["$defs"] = Json::object(mapped)
              }
              _ => out["$defs"] = v
            }
          "dependencies" =>
            match v {
              Object(deps) => {
                let dep_req : Map[String, Json] = Map([])
                let dep_schemas : Map[String, Json] = Map([])
                for dk, dv in deps {
                  match dv {
                    Array(_) => dep_req[dk] = dv
                    _ => dep_schemas[dk] = convert_draft07_node(dv)
                  }
                }
                if dep_req.length() > 0 {
                  out["dependentRequired"] = Json::object(dep_req)
                }
                if dep_schemas.length() > 0 {
                  out["dependentSchemas"] = Json::object(dep_schemas)
                }
              }
              _ => out["dependencies"] = v
            }
          "items" => items_opt = Some(v)
          "additionalItems" => add_items_opt = Some(v)
          _ =>
            out[k] = match subschema_kind(k) {
              SubMap =>
                match v {
                  Object(entries) => {
                    let mapped : Map[String, Json] = Map([])
                    for ek, ev in entries {
                      mapped[ek] = convert_draft07_node(ev)
                    }
                    Json::object(mapped)
                  }
                  _ => v
                }
              SubArray =>
                match v {
                  Array(xs) => Json::array(xs.map(convert_draft07_node))
                  _ => v
                }
              SubSchema => convert_draft07_node(v)
              SubNone => v
            }
        }
      }
      match items_opt {
        Some(Array(xs)) => {
          out["prefixItems"] = Json::array(xs.map(convert_draft07_node))
          if add_items_opt is Some(add_schema) {
            out["items"] = convert_draft07_node(add_schema)
          }
        }
        Some(single) => out["items"] = convert_draft07_node(single)
        None => ()
      }
      Json::object(out)
    }
    other => other
  }
}

///|
/// Parse a raw Draft-07 JSON Schema into a Draft 2020-12 `JsonSchemaDocument`
/// (Effect `JsonSchema.fromSchemaDraft07`). Converts tuple `items`/`additionalItems`,
/// splits `dependencies`, rewrites `#/definitions/...` references, and extracts `definitions`.
pub fn JsonSchemaDocument::from_schema_draft07(js : Json) -> JsonSchemaDocument {
  JsonSchemaDocument::from_schema_draft2020_12(convert_draft07_node(js))
}

///|
fn rewrite_openapi_components_ref(ref_str : String) -> String {
  match parse_uri_fragment(ref_str) {
    Some(path) if path.length() >= 3 &&
      path[0] == "components" &&
      path[1] == "schemas" => {
      let next : Array[String] = ["$defs"]
      for i in 2..<path.length() {
        next.push(path[i])
      }
      format_uri_fragment(next)
    }
    _ => ref_str
  }
}

///|
/// Parse a raw OpenAPI 3.1 JSON Schema into a Draft 2020-12 `JsonSchemaDocument`
/// (Effect `JsonSchema.fromSchemaOpenApi3_1`). Rewrites `#/components/schemas/...`
/// references to `#/$defs/...`, normalizes the OpenAPI 3.1 base dialect URI, and
/// promotes singular `example` into `examples`.
pub fn JsonSchemaDocument::from_schema_open_api3_1(
  js : Json,
) -> JsonSchemaDocument {
  let is_root_resource = match js {
    Object(m) => creates_resource(m)
    _ => false
  }
  let converted = transform_schema_walk(js, false, true, (obj, in_embedded) => {
    if !is_root_resource && !in_embedded {
      rewrite_schema_ref_in_place(obj, rewrite_openapi_components_ref)
    }
    if obj.get("$schema") is Some(s) && is_meta_schema_uri(s, open_api_3_1_uri) {
      obj["$schema"] = Json::string(draft_2020_12_uri)
    }
    if obj.get("example") is Some(ex) {
      match obj.get("examples") {
        None => {
          obj["examples"] = Json::array([ex])
          obj.remove("example")
        }
        Some(Array(existing)) => {
          let next : Array[Json] = [ex]
          for item in existing {
            next.push(item)
          }
          obj["examples"] = Json::array(next)
          obj.remove("example")
        }
        _ => ()
      }
    }
  })
  JsonSchemaDocument::from_schema_draft2020_12(converted)
}

///|
fn convert_openapi30_node(node : Json) -> Json {
  match node {
    Object(m) => {
      if m.get("$ref") is Some(String(ref_str)) {
        let out : Map[String, Json] = Map([])
        out["$ref"] = Json::string(rewrite_openapi_components_ref(ref_str))
        return Json::object(out)
      }
      let out : Map[String, Json] = Map([])
      let is_nullable = m.get("nullable") is Some(True)
      let nullable_single_all_of = is_nullable &&
        !(m.get("type") is Some(String(_))) &&
        !m.contains("anyOf") &&
        (match m.get("allOf") {
          Some(Array(xs)) => xs.length() == 1
          _ => false
        })
      for k, v in m {
        match k {
          "nullable" => ()
          "exclusiveMinimum" | "exclusiveMaximum" => ()
          "example" => ()
          "allOf" if nullable_single_all_of =>
            match v {
              Array(xs) => {
                let null_schema : Map[String, Json] = Map([])
                null_schema["type"] = Json::string("null")
                out["anyOf"] = Json::array([
                  convert_openapi30_node(xs[0]),
                  Json::object(null_schema),
                ])
              }
              _ => ()
            }
          _ =>
            out[k] = match subschema_kind(k) {
              SubMap =>
                match v {
                  Object(entries) => {
                    let mapped : Map[String, Json] = Map([])
                    for ek, ev in entries {
                      mapped[ek] = convert_openapi30_node(ev)
                    }
                    Json::object(mapped)
                  }
                  _ => v
                }
              SubArray =>
                match v {
                  Array(xs) => Json::array(xs.map(convert_openapi30_node))
                  _ => v
                }
              SubSchema => convert_openapi30_node(v)
              SubNone => v
            }
        }
      }
      // Exclusive bounds (OAS 3.0 boolean -> Draft 2020-12 numeric).
      match m.get("exclusiveMinimum") {
        Some(True) =>
          if m.get("minimum") is Some(Number(_, ..) as min_v) {
            out["exclusiveMinimum"] = min_v
            out.remove("minimum")
          }
        Some(False) | None => ()
        Some(other) => out["exclusiveMinimum"] = other
      }
      match m.get("exclusiveMaximum") {
        Some(True) =>
          if m.get("maximum") is Some(Number(_, ..) as max_v) {
            out["exclusiveMaximum"] = max_v
            out.remove("maximum")
          }
        Some(False) | None => ()
        Some(other) => out["exclusiveMaximum"] = other
      }
      // Singular `example` -> `examples`.
      if m.get("example") is Some(ex) {
        match out.get("examples") {
          None => out["examples"] = Json::array([ex])
          Some(Array(existing)) => {
            let next : Array[Json] = [ex]
            for item in existing {
              next.push(item)
            }
            out["examples"] = Json::array(next)
          }
          _ => ()
        }
      }
      // `nullable: true` conversion into Draft 2020-12.
      if is_nullable && !nullable_single_all_of {
        let null_schema : Map[String, Json] = Map([])
        null_schema["type"] = Json::string("null")
        let null_json = Json::object(null_schema)
        if m.get("type") is Some(String(t)) {
          out["type"] = Json::array([Json::string(t), Json::string("null")])
          if out.get("enum") is Some(Array(vals)) &&
            !vals.contains(Json::null()) {
            let next = vals.copy()
            next.push(Json::null())
            out["enum"] = Json::array(next)
          }
        } else if out.get("enum") is Some(Array(vals)) {
          if !vals.contains(Json::null()) {
            let next = vals.copy()
            next.push(Json::null())
            out["enum"] = Json::array(next)
          }
        } else if out.get("anyOf") is Some(Array(xs)) {
          if !xs.contains(null_json) {
            let next = xs.copy()
            next.push(null_json)
            out["anyOf"] = Json::array(next)
          }
        } else if out.get("oneOf") is Some(Array(xs)) {
          if !xs.contains(null_json) {
            let next = xs.copy()
            next.push(null_json)
            out["oneOf"] = Json::array(next)
          }
        } else if out.get("allOf") is Some(all_of_val) {
          let inner : Map[String, Json] = Map([])
          inner["allOf"] = all_of_val
          out.remove("allOf")
          out["anyOf"] = Json::array([Json::object(inner), null_json])
        }
      }
      Json::object(out)
    }
    other => other
  }
}

///|
/// Parse a raw OpenAPI 3.0 JSON Schema into a Draft 2020-12 `JsonSchemaDocument`
/// (Effect `JsonSchema.fromSchemaOpenApi3_0`). Converts `nullable`, boolean
/// `exclusiveMinimum`/`exclusiveMaximum`, singular `example`, and `#/components/schemas/...` refs.
pub fn JsonSchemaDocument::from_schema_open_api3_0(
  js : Json,
) -> JsonSchemaDocument {
  JsonSchemaDocument::from_schema_draft2020_12(convert_openapi30_node(js))
}

// ---------------------------------------------------------------- Encoding Draft 2020-12 -> Draft-07 / Draft-04

///|
fn rewrite_defs_ref_to_path(
  ref_str : String,
  target_path : Array[String],
) -> String {
  match parse_uri_fragment(ref_str) {
    Some(path) if path.length() >= 2 && path[0] == "$defs" => {
      let next = target_path.copy()
      for i in 1..<path.length() {
        next.push(path[i])
      }
      format_uri_fragment(next)
    }
    _ => ref_str
  }
}

///|

///|
fn draft_dep_as_schema(dep : Json) -> Json {
  match dep {
    Array(req) => {
      let obj : Map[String, Json] = Map([])
      obj["required"] = Json::array(req)
      Json::object(obj)
    }
    other => other
  }
}

///|
fn merge_draft_dependency(
  deps : Map[String, Json],
  dk : String,
  incoming : Json,
) -> Unit {
  match deps.get(dk) {
    None => deps[dk] = incoming
    Some(existing) => {
      let combined : Map[String, Json] = Map([])
      combined["allOf"] = Json::array([
        draft_dep_as_schema(existing),
        draft_dep_as_schema(incoming),
      ])
      deps[dk] = Json::object(combined)
    }
  }
}

///|
fn convert_to_draft07_node(
  node : Json,
  defs_path : Array[String],
  is_root : Bool,
) -> Json {
  match node {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      let has_prefix_items = m.contains("prefixItems")
      let deps : Map[String, Json] = Map([])
      for k, v in m {
        match k {
          "$schema" =>
            if is_root {
              out["$schema"] = if is_meta_schema_uri(v, draft_2020_12_uri) {
                Json::string(draft_07_uri)
              } else {
                v
              }
            }
          "$ref" =>
            match v {
              String(s) =>
                out["$ref"] = Json::string(
                  rewrite_defs_ref_to_path(s, defs_path),
                )
              _ => out["$ref"] = v
            }
          "$defs" =>
            match v {
              Object(entries) => {
                let mapped : Map[String, Json] = Map([])
                for dk, dv in entries {
                  mapped[dk] = convert_to_draft07_node(dv, defs_path, false)
                }
                out["definitions"] = Json::object(mapped)
              }
              _ => out["definitions"] = v
            }
          "$anchor" =>
            if !m.contains("$id") {
              if v is String(anchor) {
                out["$id"] = Json::string("#\{anchor}")
              }
            }
          "prefixItems" =>
            match v {
              Array(xs) =>
                out["items"] = Json::array(
                  xs.map(x => convert_to_draft07_node(x, defs_path, false)),
                )
              _ => out["items"] = v
            }
          "items" if has_prefix_items =>
            out["additionalItems"] = convert_to_draft07_node(
              v, defs_path, false,
            )
          "dependentRequired" =>
            if v is Object(entries) {
              for dk, dv in entries {
                merge_draft_dependency(deps, dk, dv)
              }
            }
          "dependentSchemas" =>
            if v is Object(entries) {
              for dk, dv in entries {
                merge_draft_dependency(
                  deps,
                  dk,
                  convert_to_draft07_node(dv, defs_path, false),
                )
              }
            }
          _ =>
            out[k] = match subschema_kind(k) {
              SubMap =>
                match v {
                  Object(entries) => {
                    let mapped : Map[String, Json] = Map([])
                    for ek, ev in entries {
                      mapped[ek] = convert_to_draft07_node(ev, defs_path, false)
                    }
                    Json::object(mapped)
                  }
                  _ => v
                }
              SubArray =>
                match v {
                  Array(xs) =>
                    Json::array(
                      xs.map(x => convert_to_draft07_node(x, defs_path, false)),
                    )
                  _ => v
                }
              SubSchema => convert_to_draft07_node(v, defs_path, false)
              SubNone => v
            }
        }
      }
      if deps.length() > 0 {
        out["dependencies"] = Json::object(deps)
      }
      Json::object(out)
    }
    other => other
  }
}

///|
/// Convert this Draft 2020-12 `JsonSchemaDocument` to a Draft-07 `JsonSchemaDocument`,
/// rewriting `#/$defs/...` references to `definitions_path` (default `["definitions"]`;
/// e.g. `["components", "schemas"]` for OpenAPI component pools;
/// Effect `JsonSchema.toDocumentDraft07` / `toDocumentDraft07WithDefinitionsPath`).
#alias(to_document_draft07_with_definitions_path)
pub fn JsonSchemaDocument::to_document_draft07(
  self : JsonSchemaDocument,
  definitions_path~ : ArrayView[String] = ["definitions"],
) -> JsonSchemaDocument {
  let path = definitions_path.to_owned()
  let schema = convert_to_draft07_node(self.schema, path, true)
  let definitions : Map[String, Json] = Map([])
  for k, v in self.definitions {
    definitions[k] = convert_to_draft07_node(v, path, false)
  }
  { schema, definitions, }
}

///|
fn append_all_of(out : Map[String, Json], schema : Json) -> Unit {
  match out.get("allOf") {
    Some(Array(existing)) => {
      let next = existing.copy()
      next.push(schema)
      out["allOf"] = Json::array(next)
    }
    _ => out["allOf"] = Json::array([schema])
  }
}

///|
fn convert_draft04_exclusive_bound(
  source : Map[String, Json],
  out : Map[String, Json],
  bound_key : String,
  exclusive_key : String,
  is_min : Bool,
) -> Unit {
  let bound = source.get(bound_key)
  let exclusive = source.get(exclusive_key)
  match exclusive {
    Some(Number(ex_n, ..) as ex_j) => {
      let bound_stricter = match bound {
        Some(Number(b_n, ..)) => if is_min { b_n > ex_n } else { b_n < ex_n }
        _ => false
      }
      if bound_stricter {
        if bound is Some(b_j) {
          out[bound_key] = b_j
        }
      } else {
        out[bound_key] = ex_j
        out[exclusive_key] = Json::boolean(true)
      }
    }
    _ => if bound is Some(b_j) { out[bound_key] = b_j }
  }
}

///|
fn convert_to_draft04_node(node : Json, is_root : Bool) -> Json {
  match node {
    True => Json::empty_object()
    False => {
      let obj : Map[String, Json] = Map([])
      obj["not"] = Json::empty_object()
      Json::object(obj)
    }
    Object(m) => {
      let out : Map[String, Json] = Map([])
      let has_prefix_items = m.contains("prefixItems")
      let defs_path = ["definitions"]
      let deps : Map[String, Json] = Map([])
      let mut const_val : Json? = None
      for k, v in m {
        match k {
          "$schema" =>
            if is_root {
              out["$schema"] = if is_meta_schema_uri(v, draft_2020_12_uri) {
                Json::string(draft_04_uri)
              } else {
                v
              }
            }
          "$id" => out["id"] = v
          "$anchor" =>
            if !m.contains("$id") {
              if v is String(anchor) {
                out["id"] = Json::string("#\{anchor}")
              }
            }
          "$ref" =>
            match v {
              String(s) =>
                out["$ref"] = Json::string(
                  rewrite_defs_ref_to_path(s, defs_path),
                )
              _ => out["$ref"] = v
            }
          "$defs" =>
            match v {
              Object(entries) => {
                let mapped : Map[String, Json] = Map([])
                for dk, dv in entries {
                  mapped[dk] = convert_to_draft04_node(dv, false)
                }
                out["definitions"] = Json::object(mapped)
              }
              _ => out["definitions"] = v
            }
          "prefixItems" =>
            match v {
              Array(xs) =>
                out["items"] = Json::array(
                  xs.map(x => convert_to_draft04_node(x, false)),
                )
              _ => out["items"] = v
            }
          "items" if has_prefix_items =>
            out["additionalItems"] = convert_to_draft04_node(v, false)
          "dependentRequired" =>
            if v is Object(entries) {
              for dk, dv in entries {
                merge_draft_dependency(deps, dk, dv)
              }
            }
          "dependentSchemas" =>
            if v is Object(entries) {
              for dk, dv in entries {
                merge_draft_dependency(
                  deps,
                  dk,
                  convert_to_draft04_node(dv, false),
                )
              }
            }
          "const" => const_val = Some(v)
          "required" =>
            match v {
              Array(xs) if xs.length() == 0 => ()
              _ => out["required"] = v
            }
          "minimum"
          | "maximum"
          | "exclusiveMinimum"
          | "exclusiveMaximum"
          | "if"
          | "then"
          | "else"
          | "contains" => ()
          _ =>
            out[k] = match subschema_kind(k) {
              SubMap =>
                match v {
                  Object(entries) => {
                    let mapped : Map[String, Json] = Map([])
                    for ek, ev in entries {
                      mapped[ek] = convert_to_draft04_node(ev, false)
                    }
                    Json::object(mapped)
                  }
                  _ => v
                }
              SubArray =>
                match v {
                  Array(xs) =>
                    Json::array(xs.map(x => convert_to_draft04_node(x, false)))
                  _ => v
                }
              SubSchema => convert_to_draft04_node(v, false)
              SubNone => v
            }
        }
      }
      convert_draft04_exclusive_bound(
        m, out, "minimum", "exclusiveMinimum", true,
      )
      convert_draft04_exclusive_bound(
        m, out, "maximum", "exclusiveMaximum", false,
      )
      if deps.length() > 0 {
        out["dependencies"] = Json::object(deps)
      }
      // Lower `const` to `enum: [v]` (or `allOf: [{ enum: [v] }]` if `enum` exists).
      if const_val is Some(cv) {
        if out.contains("enum") {
          let cs : Map[String, Json] = Map([])
          cs["enum"] = Json::array([cv])
          append_all_of(out, Json::object(cs))
        } else {
          out["enum"] = Json::array([cv])
        }
      }
      // Lower `if` / `then` / `else` via boolean applicators.
      match (m.get("if"), m.get("then"), m.get("else")) {
        (Some(if_s), Some(then_s), Some(else_s)) => {
          let c_if = convert_to_draft04_node(if_s, false)
          let c_then = convert_to_draft04_node(then_s, false)
          let c_else = convert_to_draft04_node(else_s, false)
          let not_if : Map[String, Json] = Map([])
          not_if["not"] = c_if
          let b1 : Map[String, Json] = Map([])
          b1["allOf"] = Json::array([c_if, c_then])
          let b2 : Map[String, Json] = Map([])
          b2["allOf"] = Json::array([Json::object(not_if), c_else])
          let cond : Map[String, Json] = Map([])
          cond["anyOf"] = Json::array([Json::object(b1), Json::object(b2)])
          append_all_of(out, Json::object(cond))
        }
        (Some(if_s), Some(then_s), None) => {
          let not_if : Map[String, Json] = Map([])
          not_if["not"] = convert_to_draft04_node(if_s, false)
          let cond : Map[String, Json] = Map([])
          cond["anyOf"] = Json::array([
            Json::object(not_if),
            convert_to_draft04_node(then_s, false),
          ])
          append_all_of(out, Json::object(cond))
        }
        (Some(if_s), None, Some(else_s)) => {
          let cond : Map[String, Json] = Map([])
          cond["anyOf"] = Json::array([
            convert_to_draft04_node(if_s, false),
            convert_to_draft04_node(else_s, false),
          ])
          append_all_of(out, Json::object(cond))
        }
        _ => ()
      }
      // Lower `contains` to `{ anyOf: [{ not: { type: "array" } }, { not: { items: { not: contains } } }] }`.
      if m.get("contains") is Some(contains_s) {
        let arr_t : Map[String, Json] = Map([])
        arr_t["type"] = Json::string("array")
        let not_arr : Map[String, Json] = Map([])
        not_arr["not"] = Json::object(arr_t)
        let not_c : Map[String, Json] = Map([])
        not_c["not"] = convert_to_draft04_node(contains_s, false)
        let items_not_c : Map[String, Json] = Map([])
        items_not_c["items"] = Json::object(not_c)
        let not_items : Map[String, Json] = Map([])
        not_items["not"] = Json::object(items_not_c)
        let lowered : Map[String, Json] = Map([])
        lowered["anyOf"] = Json::array([
          Json::object(not_arr),
          Json::object(not_items),
        ])
        append_all_of(out, Json::object(lowered))
      }
      Json::object(out)
    }
    other => other
  }
}

///|
/// Convert this Draft 2020-12 `JsonSchemaDocument` to a Draft-04 `JsonSchemaDocument`
/// (Effect `JsonSchema.toDocumentDraft04`). Rewrites `#/$defs/...` to `#/definitions/...`,
/// converts `const` to `enum`, numeric exclusive bounds to boolean flags, `$id` to `id`,
/// boolean schemas to `{}`/`{"not":{}}`, and lowers `if`/`then`/`else` and `contains`.
///
/// The converted `$ref`s point at `#/definitions/...`; use
/// `to_json(dialect=Draft04)` on the original document for a self-contained
/// Draft-04 object.
pub fn JsonSchemaDocument::to_document_draft04(
  self : JsonSchemaDocument,
) -> JsonSchemaDocument {
  let schema = convert_to_draft04_node(self.schema, true)
  let definitions : Map[String, Json] = Map([])
  for k, v in self.definitions {
    definitions[k] = convert_to_draft04_node(v, false)
  }
  { schema, definitions, }
}

///|
/// Draft-04 rendering: the document is converted with `to_document_draft04`, the
/// Draft-04 `"$schema"` URI is set, and the definitions are placed under
/// `"definitions"`, where the converted `$ref`s point.
fn JsonSchemaDocument::render_draft04(self : JsonSchemaDocument) -> Json {
  let converted = self.to_document_draft04()
  let root : Map[String, Json] = Map([])
  root["$schema"] = Json::string(draft_04_uri)
  match converted.schema {
    Object(m) =>
      for k, v in m {
        root[k] = v
      }
    other => return other
  }
  if converted.definitions.length() > 0 {
    root["definitions"] = Json::object(converted.definitions)
  }
  Json::object(root)
}

// ---------------------------------------------------------------- OpenAPI 3.1 MultiDocument conversion

///|
/// Rewrite a `JsonSchemaMultiDocument`'s shared `definitions` keys to valid OpenAPI
/// component keys (`^[a-zA-Z0-9.\-_]+$`, with deterministic `_1`, `_2`, ... collision
/// suffixes) and update all local `#/$defs/...` references to `#/components/schemas/...`
/// (Effect `JsonSchema.toMultiDocumentComponents`).
pub fn JsonSchemaMultiDocument::to_multi_document_components(
  self : JsonSchemaMultiDocument,
  dialect~ : String = "openapi-3.1",
) -> JsonSchemaMultiDocument {
  let def_keys : Array[String] = []
  for k, _ in self.definitions {
    def_keys.push(k)
  }
  let key_map : Map[String, String] = Map([])
  let used_keys : Map[String, Unit] = Map([])
  let invalid_keys : Array[String] = []
  for k in def_keys {
    if is_valid_openapi_key(k) {
      used_keys[k] = ()
    } else {
      invalid_keys.push(k)
    }
  }
  invalid_keys.sort()
  let sanitized_pairs = invalid_keys.map(k => {
    (k, sanitize_open_api_components_schemas_key(k))
  })
  // First pass: assign unsuffixed sanitized keys when free.
  for pair in sanitized_pairs {
    let (orig, base) = pair
    if !used_keys.contains(base) {
      used_keys[base] = ()
      key_map[orig] = base
    }
  }
  // Second pass: allocate deterministic `_1`, `_2`, ... suffixes for colliding keys.
  for pair in sanitized_pairs {
    let (orig, base) = pair
    if !key_map.contains(orig) {
      let mut suffix = 1
      let mut candidate = "\{base}_\{suffix}"
      while used_keys.contains(candidate) {
        suffix += 1
        candidate = "\{base}_\{suffix}"
      }
      used_keys[candidate] = ()
      key_map[orig] = candidate
    }
  }
  fn rewrite_one(schema : Json) -> Json {
    let is_root_resource = match schema {
      Object(m) => creates_resource(m)
      _ => false
    }
    transform_schema_walk(schema, false, true, (obj, in_embedded) => {
      if is_root_resource || in_embedded {
        return
      }
      rewrite_schema_ref_in_place(obj, ref_str => {
        match parse_uri_fragment(ref_str) {
          Some(path) if path.length() >= 2 && path[0] == "$defs" => {
            let key = path[1]
            let mapped_key = match key_map.get(key) {
              Some(mk) => mk
              None => key
            }
            let next : Array[String] = ["components", "schemas", mapped_key]
            for i in 2..<path.length() {
              next.push(path[i])
            }
            format_uri_fragment(next)
          }
          _ => ref_str
        }
      })
    })
  }

  let schemas = self.schemas.map(rewrite_one)
  let definitions : Map[String, Json] = Map([])
  for k in def_keys {
    let mapped_k = match key_map.get(k) {
      Some(mk) => mk
      None => k
    }
    if self.definitions.get(k) is Some(v) {
      definitions[mapped_k] = rewrite_one(v)
    }
  }
  { dialect, schemas, definitions, }
}

///|
/// Convert a Draft 2020-12 `JsonSchemaMultiDocument` into an OpenAPI 3.1
/// `JsonSchemaMultiDocument` with sanitized `#/components/schemas/...` references
/// (Effect `JsonSchema.toMultiDocumentOpenApi3_1`).
pub fn JsonSchemaMultiDocument::to_multi_document_open_api3_1(
  self : JsonSchemaMultiDocument,
) -> JsonSchemaMultiDocument {
  self.to_multi_document_components(dialect="openapi-3.1")
}

// ---------------------------------------------------------------- Compiling JsonSchemaDocument -> Schema[Json]

///|

///|
priv struct JsEvalGuard {
  mut depth : Int32
  active_refs : Map[String, Int32]
  mut arb_depth : Int32
}

///|
fn JsEvalGuard::make() -> JsEvalGuard {
  { depth: 0, active_refs: Map([]), arb_depth: 0, }
}

///|
fn[A] JsEvalGuard::with_child(
  self : JsEvalGuard,
  f : () -> A raise SchemaError,
) -> A raise SchemaError {
  self.depth += 1
  defer {
    self.depth -= 1
  }
  f()
}

///|
fn[A] JsEvalGuard::enter_ref(
  self : JsEvalGuard,
  ref_id : String,
  actual : Json?,
  f : () -> A raise SchemaError,
) -> A raise SchemaError {
  if self.active_refs.get(ref_id) is Some(entered_depth) &&
    entered_depth == self.depth {
    raise SchemaError(
      InvalidValue(actual~, message="Cyclic $ref detected: \{ref_id}"),
    )
  }
  let prev = self.active_refs.get(ref_id)
  self.active_refs[ref_id] = self.depth
  defer (match prev {
    Some(d) => self.active_refs[ref_id] = d
    None => self.active_refs.remove(ref_id)
  })
  f()
}

///|
fn[A] JsEvalGuard::enter_ref_arb(
  self : JsEvalGuard,
  ref_id : String,
  f : () -> A raise SchemaError,
) -> A raise SchemaError {
  if self.active_refs.get(ref_id) is Some(entered_depth) &&
    entered_depth == self.depth {
    raise SchemaError(
      Forbidden(message="Arbitrary: cyclic $ref detected: \{ref_id}"),
    )
  }
  if self.arb_depth >= 16 {
    raise SchemaError(
      Forbidden(
        message="Arbitrary: max $ref recursion depth exceeded: \{ref_id}",
      ),
    )
  }
  let prev = self.active_refs.get(ref_id)
  self.active_refs[ref_id] = self.depth
  self.arb_depth += 1
  defer {
    self.arb_depth -= 1
    match prev {
      Some(d) => self.active_refs[ref_id] = d
      None => self.active_refs.remove(ref_id)
    }
  }
  f()
}

///|
fn make_guarded_ref_schema(
  guard_ : JsEvalGuard,
  ref_id : String,
  slot : Ref[Schema[Json]?],
  identifier? : String,
) -> Schema[Json] {
  let cell : SuspendCell = {
    thunk: () => slot.val.unwrap().node,
    cached: None,
  }
  {
    node: {
      ..Node::make(ASuspend(cell)),
      ann: { ..Annotations::empty(), identifier, },
    },
    dec0: (j, ctx) => {
      guard_.enter_ref(ref_id, Some(j), () => slot.val.unwrap().dec(j, ctx))
    },
    enc0: (j, ctx) => {
      guard_.enter_ref(ref_id, Some(j), () => slot.val.unwrap().enc(j, ctx))
    },
    val0: (j, ctx) => {
      guard_.enter_ref(ref_id, Some(j), () => slot.val.unwrap().val(j, ctx))
    },
    arb0: g => {
      guard_.enter_ref_arb(ref_id, () => slot.val.unwrap().arb(g.smaller()))
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
priv struct JsCompiler {
  defs : Map[String, Json]
  compiled : Map[String, Schema[Json]]
  guard_ : JsEvalGuard
  mut root_schema : Schema[Json]?
}

///|
fn JsCompiler::register_local_defs(
  self : JsCompiler,
  m : Map[String, Json],
) -> Unit {
  if m.get("$defs") is Some(Object(ds)) {
    for k, v in ds {
      if !self.defs.contains(k) {
        self.defs[k] = v
      }
    }
  }
  if m.get("definitions") is Some(Object(ds)) {
    for k, v in ds {
      if !self.defs.contains(k) {
        self.defs[k] = v
      }
    }
  }
}

///|
fn JsCompiler::compile_def(self : JsCompiler, key : String) -> Schema[Json] {
  if self.compiled.get(key) is Some(existing) {
    return existing
  }
  match self.defs.get(key) {
    None => Schema::never()
    Some(def_json) => {
      let slot : Ref[Schema[Json]?] = { val: None, }
      let susp = make_guarded_ref_schema(
        self.guard_,
        defs_ref(key),
        slot,
        identifier=key,
      )
      self.compiled[key] = susp
      let target = self.compile_node(def_json)
      slot.val = Some(target)
      susp
    }
  }
}

///|
fn JsCompiler::resolve_ref(self : JsCompiler, ref_str : String) -> Schema[Json] {
  match parse_uri_fragment(ref_str) {
    Some(path) =>
      if path.length() == 0 {
        self.root_schema.unwrap_or(Schema::json())
      } else if path.length() == 2 &&
        (path[0] == "$defs" || path[0] == "definitions") {
        self.compile_def(path[1])
      } else {
        Schema::json()
      }
    None => Schema::json()
  }
}

///|
fn json_number_to_int32(j : Json?) -> Int32? {
  match j {
    Some(Number(d, ..)) if is_finite_double(d) && d == d.floor() =>
      Some(d.to_int())
    _ => None
  }
}

///|
fn json_number_opt(j : Json?) -> Double? {
  match j {
    Some(Number(d, ..)) if is_finite_double(d) => Some(d)
    _ => None
  }
}

///|
fn apply_js_annotations(
  s : Schema[Json],
  m : Map[String, Json],
) -> Schema[Json] {
  let title : String? = match m.get("title") {
    Some(String(t)) => Some(t)
    _ => None
  }
  let description : String? = match m.get("description") {
    Some(String(d)) => Some(d)
    _ => None
  }
  let examples : Array[Json]? = match m.get("examples") {
    Some(Array(xs)) => Some(xs)
    _ => None
  }
  let default = m.get("default")
  if title is None && description is None && examples is None && default is None {
    return s
  }
  match examples {
    Some(xs) =>
      s.annotate_encoded(title?, description?, examples=xs[:], default?)
    None => s.annotate_encoded(title?, description?, default?)
  }
}

///|
fn js_double_is_multiple_of(x : Double, d : Double) -> Bool {
  if d <= 0.0 || !is_finite_double(x) || !is_finite_double(d) {
    return false
  }
  let q = x / d
  let nearest = q.round()
  let diff = (q - nearest).abs()
  diff <= 1.0e-9 * @cmp.maximum(1.0, q.abs())
}

///|
fn js_string_format_check(fmt : String) -> Check[String]? {
  match fmt {
    "email" => Some(is_email())
    "uuid" => Some(is_uuid())
    "guid" => Some(is_guid())
    "ulid" => Some(is_ulid())
    "base64" => Some(is_base64())
    "base64url" => Some(is_base64_url())
    "date" => Some(is_date())
    "date-time" => Some(is_date_time())
    "partial-time" | "time" => Some(is_time())
    "hex" => Some(is_hex())
    _ => None
  }
}

///|
fn js_lift_string_check(c : Check[String]) -> Check[Json] {
  {
    run: (j, actual) => {
      match j {
        String(s) => (c.run)(s, actual)
        _ => []
      }
    },
    expected: c.expected,
    metas: c.metas,
    aborts: c.aborts,
  }
}

///|
fn js_lift_double_check(c : Check[Double]) -> Check[Json] {
  {
    run: (j, actual) => {
      match j {
        Number(d, ..) => (c.run)(d, actual)
        _ => []
      }
    },
    expected: c.expected,
    metas: c.metas,
    aborts: c.aborts,
  }
}

///|
fn js_collect_string_checks(m : Map[String, Json]) -> Array[Check[Json]] {
  let out : Array[Check[Json]] = []
  if json_number_to_int32(m.get("minLength")) is Some(min) {
    out.push(
      js_lift_string_check(
        meta_check(
          s => code_points(s) >= min,
          "a string with at least \{min} code points",
          [MinCodePoints(min)],
        ),
      ),
    )
  }
  if json_number_to_int32(m.get("maxLength")) is Some(max) {
    out.push(
      js_lift_string_check(
        meta_check(
          s => code_points(s) <= max,
          "a string with at most \{max} code points",
          [MaxCodePoints(max)],
        ),
      ),
    )
  }
  if m.get("format") is Some(String(fmt)) {
    match js_string_format_check(fmt) {
      Some(c) => out.push(js_lift_string_check(c))
      None => out.push(meta_check(_ => true, "format \{fmt}", [Format(fmt)]))
    }
  }
  if m.get("pattern") is Some(String(pat)) {
    out.push(meta_check(_ => true, "pattern \{pat}", [Pattern(pat)]))
  }
  out
}

///|
fn js_collect_number_checks(
  m : Map[String, Json],
  integral : Bool,
) -> Array[Check[Json]] {
  let out : Array[Check[Json]] = []
  if integral {
    out.push(js_lift_double_check(is_int()))
  }
  if json_number_opt(m.get("minimum")) is Some(min) {
    let excl = m.get("exclusiveMinimum") is Some(True)
    if excl {
      out.push(
        js_lift_double_check(
          meta_check(d => d > min, "a number greater than \{min}", [
            Minimum(min, true),
          ]),
        ),
      )
    } else {
      out.push(
        js_lift_double_check(
          meta_check(
            d => d >= min,
            "a number greater than or equal to \{min}",
            [Minimum(min, false)],
          ),
        ),
      )
    }
  }
  if json_number_opt(m.get("exclusiveMinimum")) is Some(min) {
    out.push(
      js_lift_double_check(
        meta_check(d => d > min, "a number greater than \{min}", [
          Minimum(min, true),
        ]),
      ),
    )
  }
  if json_number_opt(m.get("maximum")) is Some(max) {
    let excl = m.get("exclusiveMaximum") is Some(True)
    if excl {
      out.push(
        js_lift_double_check(
          meta_check(d => d < max, "a number less than \{max}", [
            Maximum(max, true),
          ]),
        ),
      )
    } else {
      out.push(
        js_lift_double_check(
          meta_check(d => d <= max, "a number less than or equal to \{max}", [
            Maximum(max, false),
          ]),
        ),
      )
    }
  }
  if json_number_opt(m.get("exclusiveMaximum")) is Some(max) {
    out.push(
      js_lift_double_check(
        meta_check(d => d < max, "a number less than \{max}", [
          Maximum(max, true),
        ]),
      ),
    )
  }
  if json_number_opt(m.get("multipleOf")) is Some(mult) && mult > 0.0 {
    out.push(
      js_lift_double_check(
        meta_check(
          d => js_double_is_multiple_of(d, mult),
          "a number that is a multiple of \{mult}",
          [MultipleOf(mult)],
        ),
      ),
    )
  }
  out
}

///|
fn js_apply_checks(
  schema : Schema[Json],
  checks : Array[Check[Json]],
) -> Schema[Json] {
  let mut s = schema
  for c in checks {
    s = s.check(c)
  }
  s
}

///|
fn js_conjoin(primary : Schema[Json], extra : Schema[Json]) -> Schema[Json] {
  let extra_check : Check[Json] = {
    run: (j, _actual) => {
      let ctx = Ctx::make(All, Ignore, false)
      try extra.dec(j, ctx) catch {
        SchemaError(issue) => [issue]
      } noraise {
        _ => []
      }
    },
    expected: extra.node.describe(),
    metas: extra.node.checks,
    aborts: false,
  }
  primary.check(extra_check)
}

///|
fn js_has_string_keywords(m : Map[String, Json]) -> Bool {
  m.contains("minLength") ||
  m.contains("maxLength") ||
  m.contains("format") ||
  m.contains("pattern")
}

///|
fn js_has_number_keywords(m : Map[String, Json]) -> Bool {
  m.contains("minimum") ||
  m.contains("exclusiveMinimum") ||
  m.contains("maximum") ||
  m.contains("exclusiveMaximum") ||
  m.contains("multipleOf")
}

///|
fn js_has_array_keywords(m : Map[String, Json]) -> Bool {
  m.contains("prefixItems") ||
  m.contains("items") ||
  m.contains("additionalItems") ||
  m.contains("minItems") ||
  m.contains("maxItems") ||
  m.contains("uniqueItems")
}

///|
fn js_has_object_keywords(m : Map[String, Json]) -> Bool {
  m.contains("properties") ||
  m.contains("required") ||
  m.contains("additionalProperties") ||
  m.contains("propertyNames") ||
  m.contains("minProperties") ||
  m.contains("maxProperties")
}

///|
fn js_has_validation_keywords_besides_ref(m : Map[String, Json]) -> Bool {
  m.contains("type") ||
  m.contains("const") ||
  m.contains("enum") ||
  m.contains("anyOf") ||
  m.contains("oneOf") ||
  m.contains("allOf") ||
  m.contains("not") ||
  js_has_string_keywords(m) ||
  js_has_number_keywords(m) ||
  js_has_array_keywords(m) ||
  js_has_object_keywords(m)
}

///|
fn js_compile_string(m : Map[String, Json]) -> Schema[Json] {
  let base : Schema[Json] = leaf(
    AString,
    (j, _) => {
      match j {
        String(_) => j
        _ => type_error("string", j)
      }
    },
    (j, _) => {
      match j {
        String(_) => j
        _ => type_error("string", j)
      }
    },
    g => Json::string(gen_string(g)),
  )
  let base_val : Schema[Json] = {
    ..base,
    val0: (j, _) => {
      match j {
        String(_) => ()
        _ => type_error("string", j)
      }
    },
  }
  js_apply_checks(base_val, js_collect_string_checks(m))
}

///|
fn js_compile_number(m : Map[String, Json], integral : Bool) -> Schema[Json] {
  let expected_label = if integral { "integer" } else { "number" }
  let ast = if integral { AInteger } else { ANumber }
  let dec_num = (j : Json, _ctx : Ctx) => {
    match j {
      Number(d, ..) if is_finite_double(d) =>
        if integral && d != d.floor() {
          raise SchemaError(InvalidType(expected="integer", actual=Some(j)))
        } else {
          j
        }
      _ => type_error(expected_label, j)
    }
  }
  let base : Schema[Json] = {
    node: Node::make(ast),
    dec0: dec_num,
    enc0: dec_num,
    val0: (j, ctx) => ignore(dec_num(j, ctx)),
    arb0: g => {
      if integral {
        let g2 = { ..g, hints: [..g.hints, Integral], }
        Json::number(gen_double(g2))
      } else {
        Json::number(gen_double(g))
      }
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
  // `integral` is already checked in dec0/enc0/val0; pass `false` so we don't duplicate an error.
  js_apply_checks(base, js_collect_number_checks(m, false))
}

///|
fn js_compile_bool() -> Schema[Json] {
  let check_b = (j : Json, _ctx : Ctx) => {
    match j {
      True | False => j
      _ => type_error("boolean", j)
    }
  }
  {
    node: Node::make(ABoolean),
    dec0: check_b,
    enc0: check_b,
    val0: (j, ctx) => ignore(check_b(j, ctx)),
    arb0: g => Json::boolean(g.rng.next_int(2) == 1),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
fn js_compile_null() -> Schema[Json] {
  let check_n = (j : Json, _ctx : Ctx) => {
    match j {
      Null => j
      _ => type_error("null", j)
    }
  }
  {
    node: Node::make(ANull),
    dec0: check_n,
    enc0: check_n,
    val0: (j, ctx) => ignore(check_n(j, ctx)),
    arb0: _ => Json::null(),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
fn js_compile_literal(values : Array[Json]) -> Schema[Json] {
  if values.length() == 0 {
    return Schema::never()
  }
  let node = Node::make(ALiteral(values))
  let expected = node.describe()
  let check_lit = (j : Json, _ctx : Ctx) => {
    if values.contains(j) {
      j
    } else {
      type_error(expected, j)
    }
  }
  {
    node,
    dec0: check_lit,
    enc0: check_lit,
    val0: (j, ctx) => ignore(check_lit(j, ctx)),
    arb0: g => values[g.rng.next_int(values.length())],
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
fn js_check_array_constraints(
  xs : Array[Json],
  raw : Json,
  min_items : Int32?,
  max_items : Int32?,
  unique_items : Bool,
  acc : Acc,
) -> Unit raise SchemaError {
  if min_items is Some(min) && xs.length() < min {
    acc.add(
      Filter(
        actual=Some(raw),
        expected="an array of at least \{min} item(s)",
        issue=InvalidValue(actual=Some(raw), message=""),
      ),
    )
  }
  if max_items is Some(max) && xs.length() > max {
    acc.add(
      Filter(
        actual=Some(raw),
        expected="an array of at most \{max} item(s)",
        issue=InvalidValue(actual=Some(raw), message=""),
      ),
    )
  }
  if unique_items {
    for i in 0..<xs.length() {
      for j in (i + 1)..<xs.length() {
        if xs[i] == xs[j] {
          acc.add(
            Filter(
              actual=Some(raw),
              expected="an array with unique items",
              issue=InvalidValue(actual=Some(raw), message=""),
            ),
          )
          return
        }
      }
    }
  }
}

///|
fn JsCompiler::compile_array(
  self : JsCompiler,
  m : Map[String, Json],
) -> Schema[Json] {
  let min_items = json_number_to_int32(m.get("minItems"))
  let max_items = json_number_to_int32(m.get("maxItems"))
  let unique_items = m.get("uniqueItems") is Some(True)

  // Detect tuple: Draft 2020-12 `prefixItems` OR Draft-07 `items: [...]`.
  let prefix_raw : Array[Json]? = match m.get("prefixItems") {
    Some(Array(ps)) => Some(ps)
    _ =>
      match m.get("items") {
        Some(Array(ps)) => Some(ps)
        _ => None
      }
  }
  let rest_raw : Json? = match m.get("prefixItems") {
    Some(Array(_)) => m.get("items")
    _ =>
      match m.get("items") {
        Some(Array(_)) => m.get("additionalItems")
        _ => None
      }
  }

  match prefix_raw {
    Some(prefix_jsons) => {
      let prefix_schemas = prefix_jsons.map(p => self.compile_node(p))
      let rest_forbid = rest_raw is Some(False)
      let rest_schema : Schema[Json]? = match rest_raw {
        None | Some(True) | Some(False) => None
        Some(other) => Some(self.compile_node(other))
      }
      let plen = prefix_schemas.length()
      let is_exact_tuple = rest_forbid &&
        min_items == Some(plen) &&
        max_items == Some(plen)
      let ast = ATuple(prefix_schemas.map(s => s.node))
      let check_metas : Array[CheckMeta] = []
      if !is_exact_tuple {
        if min_items is Some(n) {
          check_metas.push(MinLength(n))
        }
        if max_items is Some(n) {
          check_metas.push(MaxLength(n))
        }
      }
      if unique_items {
        check_metas.push(Unique)
      }
      let node : Node = { ..Node::make(ast), checks: check_metas, }
      let validate_tuple = (j : Json, ctx : Ctx) => {
        match j {
          Array(xs) => {
            let acc = Acc::make(ctx, "array", Some(j))
            js_check_array_constraints(
              xs, j, min_items, max_items, unique_items, acc,
            )
            let out : Array[Json] = []
            for i, item in xs {
              if i < plen {
                match
                  acc.attempt(Index(i), () => {
                    self.guard_.with_child(() => {
                      prefix_schemas[i].dec(item, ctx)
                    })
                  }) {
                  Some(v) => out.push(v)
                  None => ()
                }
              } else if rest_forbid {
                acc.add(UnexpectedKey(actual=item).at([Index(i)]))
              } else {
                match rest_schema {
                  Some(rs) =>
                    match
                      acc.attempt(Index(i), () => {
                        self.guard_.with_child(() => rs.dec(item, ctx))
                      }) {
                      Some(v) => out.push(v)
                      None => ()
                    }
                  None => out.push(item)
                }
              }
            }
            acc.finish()
            Json::array(out)
          }
          _ => type_error("array", j)
        }
      }
      {
        node,
        dec0: validate_tuple,
        enc0: validate_tuple,
        val0: (j, ctx) => ignore(validate_tuple(j, ctx)),
        arb0: g => {
          let out : Array[Json] = []
          let target_len = match min_items {
            Some(min) => @cmp.maximum(min, plen)
            None => plen
          }
          let limit = match max_items {
            Some(max) => @cmp.minimum(target_len, max)
            None => target_len
          }
          for i in 0..<limit {
            if i < plen {
              out.push(
                self.guard_.with_child(() => prefix_schemas[i].arb(g.smaller())),
              )
            } else if rest_schema is Some(rs) {
              out.push(self.guard_.with_child(() => rs.arb(g.smaller())))
            } else if !rest_forbid {
              out.push(gen_json(g.smaller()))
            }
          }
          Json::array(out)
        },
        checks: [],
        eq_override: None,
        fmt_override: None,
      }
    }
    None => {
      let elem_schema = match m.get("items") {
        None | Some(True) => Schema::json()
        Some(False) => Schema::never()
        Some(item_j) => self.compile_node(item_j)
      }
      let check_metas : Array[CheckMeta] = []
      if min_items is Some(n) {
        check_metas.push(MinLength(n))
      }
      if max_items is Some(n) {
        check_metas.push(MaxLength(n))
      }
      if unique_items {
        check_metas.push(Unique)
      }
      let node : Node = {
        ..Node::make(AArray(elem_schema.node)),
        checks: check_metas,
      }
      let validate_arr = (j : Json, ctx : Ctx) => {
        match j {
          Array(xs) => {
            let acc = Acc::make(ctx, "array", Some(j))
            js_check_array_constraints(
              xs, j, min_items, max_items, unique_items, acc,
            )
            let out : Array[Json] = []
            for i, item in xs {
              match
                acc.attempt(Index(i), () => {
                  self.guard_.with_child(() => elem_schema.dec(item, ctx))
                }) {
                Some(v) => out.push(v)
                None => ()
              }
            }
            acc.finish()
            Json::array(out)
          }
          _ => type_error("array", j)
        }
      }
      {
        node,
        dec0: validate_arr,
        enc0: validate_arr,
        val0: (j, ctx) => ignore(validate_arr(j, ctx)),
        arb0: g => {
          let lo = min_items.unwrap_or(0)
          let hi = match max_items {
            Some(max) => @cmp.maximum(lo, max)
            None => lo + @cmp.minimum(g.size, 4)
          }
          let n = if elem_schema.node.ast is ALiteral(vs) && vs.length() == 0 {
            0
          } else {
            rand_between(g.rng, lo, hi)
          }
          let out : Array[Json] = []
          for _ in 0..<n {
            out.push(self.guard_.with_child(() => elem_schema.arb(g.smaller())))
          }
          Json::array(out)
        },
        checks: [],
        eq_override: None,
        fmt_override: None,
      }
    }
  }
}

///|
fn JsCompiler::compile_object(
  self : JsCompiler,
  m : Map[String, Json],
) -> Schema[Json] {
  let req_set : Map[String, Bool] = Map([])
  let req_order : Array[String] = []
  if m.get("required") is Some(Array(rs)) {
    for r in rs {
      if r is String(k) {
        if !req_set.contains(k) {
          req_set[k] = true
          req_order.push(k)
        }
      }
    }
  }
  let props : Map[String, Schema[Json]] = Map([])
  let prop_nodes : Array[PropNode] = []
  let has_properties = m.contains("properties")
  if m.get("properties") is Some(Object(pm)) {
    for k, v in pm {
      let ps = self.compile_node(v)
      props[k] = ps
      prop_nodes.push({
        key: k,
        node: ps.node,
        required: req_set.contains(k),
        default: ps.node.ann.default,
      })
    }
  }
  let add_raw = m.get("additionalProperties")
  let add_forbid = add_raw is Some(False)
  let add_schema : Schema[Json]? = match add_raw {
    None | Some(True) | Some(False) => None
    Some(other) => Some(self.compile_node(other))
  }
  let prop_names_schema : Schema[Json]? = match m.get("propertyNames") {
    Some(pn) => Some(self.compile_node(pn))
    None => None
  }
  let min_props = json_number_to_int32(m.get("minProperties"))
  let max_props = json_number_to_int32(m.get("maxProperties"))
  let check_metas : Array[CheckMeta] = []
  if min_props is Some(n) {
    check_metas.push(MinLength(n))
  }
  if max_props is Some(n) {
    check_metas.push(MaxLength(n))
  }
  let ast : Ast = if has_properties {
    AObject(prop_nodes)
  } else {
    match add_schema {
      Some(rs) => ARecord(rs.node, prop_names_schema.map(p => p.node))
      None =>
        if add_forbid {
          AObject([])
        } else {
          ARecord(Node::make(AUnknown), prop_names_schema.map(p => p.node))
        }
    }
  }
  let node : Node = { ..Node::make(ast), checks: check_metas, }
  let validate_obj = (j : Json, ctx : Ctx) => {
    match j {
      Object(obj) => {
        let acc = Acc::make(ctx, "object", Some(j))
        if min_props is Some(min) && obj.length() < min {
          acc.add(
            Filter(
              actual=Some(j),
              expected="an object with at least \{min} properties",
              issue=InvalidValue(actual=Some(j), message=""),
            ),
          )
        }
        if max_props is Some(max) && obj.length() > max {
          acc.add(
            Filter(
              actual=Some(j),
              expected="an object with at most \{max} properties",
              issue=InvalidValue(actual=Some(j), message=""),
            ),
          )
        }
        for rk in req_order {
          if !obj.contains(rk) {
            acc.add(MissingKey.at([Key(rk)]))
          }
        }
        let out : Map[String, Json] = Map([])
        for k, v in obj {
          if prop_names_schema is Some(pns) {
            ignore(
              acc.attempt(Key(k), () => {
                self.guard_.with_child(() => pns.dec(Json::string(k), ctx))
              }),
            )
          }
          match props.get(k) {
            Some(ps) =>
              match
                acc.attempt(Key(k), () => {
                  self.guard_.with_child(() => ps.dec(v, ctx))
                }) {
                Some(dec_v) => out[k] = dec_v
                None => ()
              }
            None =>
              if add_forbid {
                acc.add(UnexpectedKey(actual=v).at([Key(k)]))
              } else {
                match add_schema {
                  Some(rs) =>
                    match
                      acc.attempt(Key(k), () => {
                        self.guard_.with_child(() => rs.dec(v, ctx))
                      }) {
                      Some(dec_v) => out[k] = dec_v
                      None => ()
                    }
                  None =>
                    if ctx.reject_excess && has_properties {
                      acc.add(UnexpectedKey(actual=v).at([Key(k)]))
                    } else {
                      out[k] = v
                    }
                }
              }
          }
        }
        acc.finish()
        Json::object(out)
      }
      _ => type_error("object", j)
    }
  }
  {
    node,
    dec0: validate_obj,
    enc0: validate_obj,
    val0: (j, ctx) => ignore(validate_obj(j, ctx)),
    arb0: g => {
      let out : Map[String, Json] = Map([])
      for p in prop_nodes {
        if p.required {
          if props.get(p.key) is Some(ps) {
            out[p.key] = self.guard_.with_child(() => ps.arb(g.smaller()))
          }
        }
      }
      for rk in req_order {
        if !out.contains(rk) {
          match add_schema {
            Some(rs) =>
              out[rk] = self.guard_.with_child(() => rs.arb(g.smaller()))
            None => out[rk] = gen_json(g.smaller())
          }
        }
      }
      Json::object(out)
    },
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
fn JsCompiler::apply_combinators(
  self : JsCompiler,
  base : Schema[Json],
  m : Map[String, Json],
) -> Schema[Json] {
  let mut s = base
  if m.get("anyOf") is Some(Array(members)) {
    let compiled = members.map(sub => self.compile_node(sub))
    s = js_conjoin(s, Schema::union(compiled[:], mode=AnyOf))
  }
  if m.get("oneOf") is Some(Array(members)) {
    let compiled = members.map(sub => self.compile_node(sub))
    s = js_conjoin(s, Schema::union(compiled[:], mode=OneOf))
  }
  if m.get("allOf") is Some(Array(members)) {
    for sub in members {
      s = js_conjoin(s, self.compile_node(sub))
    }
  }
  if m.get("not") is Some(neg_json) {
    let neg_schema = self.compile_node(neg_json)
    let neg_check : Check[Json] = {
      run: (j, actual) => {
        let ctx = Ctx::make(First, Ignore, false)
        try neg_schema.dec(j, ctx) catch {
          _ => []
        } noraise {
          _ =>
            [
              InvalidValue(
                actual=actual(),
                message="Expected value not to match negated schema",
              ),
            ]
        }
      },
      expected: "not(\{neg_schema.node.describe()})",
      metas: [],
      aborts: false,
    }
    s = s.check(neg_check)
  }
  s
}

///|
fn JsCompiler::apply_conditional_type_keywords(
  self : JsCompiler,
  base : Schema[Json],
  m : Map[String, Json],
) -> Schema[Json] {
  let mut s = base
  if js_has_string_keywords(m) {
    s = js_apply_checks(s, js_collect_string_checks(m))
  }
  if js_has_number_keywords(m) {
    s = js_apply_checks(s, js_collect_number_checks(m, false))
  }
  if js_has_array_keywords(m) {
    let arr_s = self.compile_array(m)
    let cond_arr : Check[Json] = {
      run: (j, _actual) => {
        match j {
          Array(_) => {
            let ctx = Ctx::make(All, Ignore, false)
            try arr_s.dec(j, ctx) catch {
              SchemaError(issue) => [issue]
            } noraise {
              _ => []
            }
          }
          _ => []
        }
      },
      expected: "array",
      metas: [],
      aborts: false,
    }
    s = s.check(cond_arr)
  }
  if js_has_object_keywords(m) {
    let obj_s = self.compile_object(m)
    let cond_obj : Check[Json] = {
      run: (j, _actual) => {
        match j {
          Object(_) => {
            let ctx = Ctx::make(All, Ignore, false)
            try obj_s.dec(j, ctx) catch {
              SchemaError(issue) => [issue]
            } noraise {
              _ => []
            }
          }
          _ => []
        }
      },
      expected: "object",
      metas: [],
      aborts: false,
    }
    s = s.check(cond_obj)
  }
  s
}

///|
fn JsCompiler::compile_by_type(
  self : JsCompiler,
  t : String,
  m : Map[String, Json],
) -> Schema[Json] {
  match t {
    "string" => js_compile_string(m)
    "number" => js_compile_number(m, false)
    "integer" => js_compile_number(m, true)
    "boolean" => js_compile_bool()
    "null" => js_compile_null()
    "array" => self.compile_array(m)
    "object" => self.compile_object(m)
    _ => Schema::json()
  }
}

///|
fn JsCompiler::compile_object_node(
  self : JsCompiler,
  m : Map[String, Json],
) -> Schema[Json] {
  self.register_local_defs(m)

  // `not: {}` or `not: true` -> `never`.
  match m.get("not") {
    Some(True) => return apply_js_annotations(Schema::never(), m)
    Some(Object(nm)) if nm.length() == 0 =>
      return apply_js_annotations(Schema::never(), m)
    _ => ()
  }

  // `$ref` (with optional Draft 2020-12 sibling keywords/annotations).
  if m.get("$ref") is Some(String(ref_str)) {
    let target = self.resolve_ref(ref_str)
    let with_siblings = if js_has_validation_keywords_besides_ref(m) {
      let rest : Map[String, Json] = Map([])
      for k, v in m {
        if k != "$ref" && k != "$defs" && k != "definitions" {
          rest[k] = v
        }
      }
      js_conjoin(target, self.compile_object_node(rest))
    } else {
      target
    }
    return apply_js_annotations(with_siblings, m)
  }

  // `const`
  if m.get("const") is Some(const_val) {
    let mut s = js_compile_literal([const_val])
    if m.get("enum") is Some(Array(vals)) {
      s = js_conjoin(s, js_compile_literal(vals))
    }
    if m.get("type") is Some(String(t)) {
      s = js_conjoin(s, self.compile_by_type(t, m))
    } else {
      s = self.apply_conditional_type_keywords(s, m)
    }
    s = self.apply_combinators(s, m)
    return apply_js_annotations(s, m)
  }

  // `enum`
  if m.get("enum") is Some(Array(vals)) {
    let mut s = js_compile_literal(vals)
    if m.get("type") is Some(String(t)) {
      s = js_conjoin(s, self.compile_by_type(t, m))
    } else {
      s = self.apply_conditional_type_keywords(s, m)
    }
    s = self.apply_combinators(s, m)
    return apply_js_annotations(s, m)
  }

  // Explicit `type` (single string or array of type names).
  match m.get("type") {
    Some(String(t)) => {
      let base = self.compile_by_type(t, m)
      let combined = self.apply_combinators(base, m)
      return apply_js_annotations(combined, m)
    }
    Some(Array(ts)) => {
      let members : Array[Schema[Json]] = []
      for t in ts {
        if t is String(name) {
          members.push(self.compile_by_type(name, m))
        }
      }
      let base = Schema::union(members[:], mode=AnyOf)
      let combined = self.apply_combinators(base, m)
      return apply_js_annotations(combined, m)
    }
    _ => ()
  }

  // Pure `anyOf` or `oneOf` without type-specific siblings.
  let has_type_specific = js_has_string_keywords(m) ||
    js_has_number_keywords(m) ||
    js_has_array_keywords(m) ||
    js_has_object_keywords(m)
  if !has_type_specific && !m.contains("allOf") && !m.contains("not") {
    if m.get("anyOf") is Some(Array(members)) && !m.contains("oneOf") {
      let compiled = members.map(sub => self.compile_node(sub))
      return apply_js_annotations(Schema::union(compiled[:], mode=AnyOf), m)
    }
    if m.get("oneOf") is Some(Array(members)) && !m.contains("anyOf") {
      let compiled = members.map(sub => self.compile_node(sub))
      return apply_js_annotations(Schema::union(compiled[:], mode=OneOf), m)
    }
  }

  // General unconstrained object with conditional type-specific keywords and combinators.
  let mut s = Schema::json()
  s = self.apply_conditional_type_keywords(s, m)
  s = self.apply_combinators(s, m)
  apply_js_annotations(s, m)
}

///|
fn JsCompiler::compile_node(self : JsCompiler, raw : Json) -> Schema[Json] {
  match raw {
    True => Schema::json()
    False => Schema::never()
    Object(m) => self.compile_object_node(m)
    _ => Schema::json()
  }
}

///|
/// Compile a JSON Schema Draft 2020-12 or Draft-07 `JsonSchemaDocument` into a runtime
/// `Schema[Json]` (Effect `Schema.fromJsonSchemaDocument`), supporting primitives, objects,
/// arrays, tuples (`prefixItems` and Draft-07 `items`/`additionalItems`), `const`/`enum`,
/// `anyOf`/`oneOf`/`allOf`/`not`, numeric and string bounds, and `$defs`/`definitions`/`$ref`
/// including recursive `$ref` cycles via `Schema::suspend`.
pub fn Schema::from_json_schema_document(
  doc : JsonSchemaDocument,
) -> Schema[Json] {
  let defs : Map[String, Json] = Map([])
  for k, v in doc.definitions {
    defs[k] = v
  }
  let guard_ = JsEvalGuard::make()
  let compiler : JsCompiler = {
    defs,
    compiled: Map([]),
    guard_,
    root_schema: None,
  }
  let root_slot : Ref[Schema[Json]?] = { val: None, }
  let root_susp = make_guarded_ref_schema(guard_, "#", root_slot)
  compiler.root_schema = Some(root_susp)
  let compiled_root = compiler.compile_node(doc.schema)
  root_slot.val = Some(compiled_root)
  compiled_root
}
