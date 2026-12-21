/// - **Overlay**: sum-view — OpenRPC 1.3.2 JSON specification generator from RpcGroup and @Schema JSON Schema documents.

///|
/// Contact information for an OpenRPC API document.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcContact {
  name : String?
  url : String?
  email : String?
}

///|
/// License information for an OpenRPC API document.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcLicense {
  name : String
  url : String?
}

///|
/// API identity and publication metadata for an OpenRPC 1.3.2 document.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcInfo {
  title : String
  version : String
  description : String?
  terms_of_service : String?
  contact : OpenRpcContact?
  license : OpenRpcLicense?
}

///|
/// Construct an `OpenRpcInfo` metadata record.
pub fn OpenRpcInfo::make(
  title~ : String,
  version~ : String,
  description? : String,
  terms_of_service? : String,
  contact? : OpenRpcContact,
  license? : OpenRpcLicense,
) -> OpenRpcInfo {
  { title, version, description, terms_of_service, contact, license, }
}

///|
/// Named JSON-RPC server endpoint descriptor.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcServer {
  name : String
  url : String
  summary : String?
  description : String?
}

///|
/// Construct an `OpenRpcServer` descriptor.
pub fn OpenRpcServer::make(
  name~ : String,
  url~ : String,
  summary? : String,
  description? : String,
) -> OpenRpcServer {
  { name, url, summary, description, }
}

///|
/// External documentation link attached to an OpenRPC method or tag.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcExternalDocs {
  url : String
  description : String?
}

///|
/// Named grouping tag for an OpenRPC method.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcTag {
  name : String
  summary : String?
  description : String?
  external_docs : OpenRpcExternalDocs?
}

///|
/// Named JSON example value for an OpenRPC method parameter or result.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcExample {
  name : String
  value : Json
  summary : String?
  description : String?
}

///|
/// Paired parameter and result examples for an OpenRPC method.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcExamplePairing {
  name : String
  params : Array[OpenRpcExample]
  result : OpenRpcExample
  summary : String?
  description : String?
}

///|
/// JSON-RPC error descriptor in an OpenRPC method specification.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcError {
  code : Int32
  message : String
  data : Json?
}

///|
/// Named parameter or result descriptor with its JSON Schema.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcContentDescriptor {
  name : String
  schema : Json
  required : Bool?
  summary : String?
  description : String?
  deprecated : Bool?
}

///|
/// Effect-specific `x-effect-stream` extension documenting a streamed RPC method.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcEffectStream {
  encoding : String
  item_schema : Json
  chunk_schema : Json
  error_schema : Json
  cause_schema : Json
  ack_method : String
  interrupt_method : String
}

///|
/// OpenRPC 1.3.2 method descriptor generated from an `RpcDef`.
#derive(Eq, @debug.Debug)
pub(all) struct OpenRpcMethod {
  name : String
  param_structure : String
  params : Array[OpenRpcContentDescriptor]
  result : OpenRpcContentDescriptor
  summary : String?
  description : String?
  tags : Array[OpenRpcTag]?
  examples : Array[OpenRpcExamplePairing]?
  deprecated : Bool?
  external_docs : OpenRpcExternalDocs?
  errors : Array[OpenRpcError]?
  x_effect_params_schema : Json?
  x_effect_stream : OpenRpcEffectStream?
}

///|
/// Complete OpenRPC 1.3.2 document generated from an `RpcGroup`
/// (Effect `OpenRpc.OpenRPCSpec`).
#derive(Eq)
pub(all) struct OpenRpcSpec {
  openrpc : String
  info : OpenRpcInfo
  servers : Array[OpenRpcServer]?
  methods : Array[OpenRpcMethod]
  components_schemas : Map[String, Json]
}

///|
/// Namespace for OpenRPC 1.3.2 annotations and spec generation (Effect `OpenRpc`).
pub(all) struct OpenRpc {}

///|
let openrpc_summary_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/OpenRpc/Summary",
)

///|
let openrpc_description_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/OpenRpc/Description",
)

///|
let openrpc_tags_tag : @Layer.ServiceTag[Array[OpenRpcTag]] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/OpenRpc/Tags",
)

///|
let openrpc_examples_tag : @Layer.ServiceTag[Array[OpenRpcExamplePairing]] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/OpenRpc/Examples",
)

///|
let openrpc_deprecated_tag : @Layer.ServiceTag[Bool] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/OpenRpc/Deprecated",
)

///|
let openrpc_external_docs_tag : @Layer.ServiceTag[OpenRpcExternalDocs] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/OpenRpc/ExternalDocs",
)

///|
let openrpc_errors_tag : @Layer.ServiceTag[Array[OpenRpcError]] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/OpenRpc/Errors",
)

///|
/// Annotation tag for setting an OpenRPC method summary or group default.
pub fn OpenRpc::summary_tag() -> @Layer.ServiceTag[String] {
  openrpc_summary_tag
}

///|
/// Annotation tag for setting an OpenRPC method description or group default.
pub fn OpenRpc::description_tag() -> @Layer.ServiceTag[String] {
  openrpc_description_tag
}

///|
/// Annotation tag for setting OpenRPC method tags or group defaults.
pub fn OpenRpc::tags_tag() -> @Layer.ServiceTag[Array[OpenRpcTag]] {
  openrpc_tags_tag
}

///|
/// Annotation tag for setting OpenRPC method examples.
pub fn OpenRpc::examples_tag() -> @Layer.ServiceTag[
  Array[OpenRpcExamplePairing],
] {
  openrpc_examples_tag
}

///|
/// Annotation tag for marking an OpenRPC method deprecated.
pub fn OpenRpc::deprecated_tag() -> @Layer.ServiceTag[Bool] {
  openrpc_deprecated_tag
}

///|
/// Annotation tag for setting OpenRPC external documentation.
pub fn OpenRpc::external_docs_tag() -> @Layer.ServiceTag[OpenRpcExternalDocs] {
  openrpc_external_docs_tag
}

///|
/// Annotation tag for specifying OpenRPC error metadata.
pub fn OpenRpc::errors_tag() -> @Layer.ServiceTag[Array[OpenRpcError]] {
  openrpc_errors_tag
}

///|
/// Build a `@Layer.Context` carrying OpenRPC method/group annotations
/// (Effect `OpenRpc.annotations`).
pub fn OpenRpc::annotations(
  summary? : String,
  description? : String,
  tags? : ArrayView[OpenRpcTag],
  examples? : ArrayView[OpenRpcExamplePairing],
  deprecated? : Bool,
  external_docs? : OpenRpcExternalDocs,
  errors? : ArrayView[OpenRpcError],
) -> @Layer.Context {
  let mut ctx = @Layer.Context::empty()
  if summary is Some(v) {
    ctx = ctx.add(openrpc_summary_tag, v)
  }
  if description is Some(v) {
    ctx = ctx.add(openrpc_description_tag, v)
  }
  if tags is Some(v) {
    ctx = ctx.add(openrpc_tags_tag, v.to_owned())
  }
  if examples is Some(v) {
    ctx = ctx.add(openrpc_examples_tag, v.to_owned())
  }
  if deprecated is Some(v) {
    ctx = ctx.add(openrpc_deprecated_tag, v)
  }
  if external_docs is Some(v) {
    ctx = ctx.add(openrpc_external_docs_tag, v)
  }
  if errors is Some(v) {
    ctx = ctx.add(openrpc_errors_tag, v.to_owned())
  }
  ctx
}

///|
/// Rewrite `#/$defs/<Name>` references produced by `@Schema::to_json_schema_document`
/// into OpenRPC `#/components/schemas/<Name>` pointers.
fn rewrite_defs_refs(json : Json) -> Json {
  match json {
    Object(obj) => {
      let out : Map[String, Json] = Map([])
      for k, v in obj {
        if k == "$ref" {
          match v {
            String(s) if s.has_prefix("#/$defs/") => {
              let name = slice_str(s, 8, s.length())
              out["$ref"] = Json::string("#/components/schemas/\{name}")
            }
            _ => out[k] = v
          }
        } else if k == "$schema" || k == "$defs" {
          ()
        } else {
          out[k] = rewrite_defs_refs(v)
        }
      }
      Json::object(out)
    }
    Array(items) => {
      let out : Array[Json] = []
      for item in items {
        out.push(rewrite_defs_refs(item))
      }
      Json::array(out)
    }
    other => other
  }
}

///|
fn strip_schema_meta(json : Json) -> Json {
  match json {
    Object(obj) => {
      let out : Map[String, Json] = Map([])
      for k, v in obj {
        if k == "$schema" || k == "$defs" || k == "definitions" {
          ()
        } else {
          out[k] = strip_schema_meta(v)
        }
      }
      Json::object(out)
    }
    Array(items) => {
      let out : Array[Json] = []
      for item in items {
        out.push(strip_schema_meta(item))
      }
      Json::array(out)
    }
    other => other
  }
}

///|
fn merge_schema_doc(
  doc : @Schema.JsonSchemaDocument,
  components : Map[String, Json],
) -> Json {
  let d07 = doc.to_document_draft07(definitions_path=["components", "schemas"])
  for name, def_schema in d07.definitions {
    if !components.contains(name) {
      components[name] = strip_schema_meta(rewrite_defs_refs(def_schema))
    }
  }
  strip_schema_meta(rewrite_defs_refs(d07.schema))
}

///|
fn resolve_component_ref(schema : Json, components : Map[String, Json]) -> Json {
  match schema {
    { "$ref": String(r), .. } if r.has_prefix("#/components/schemas/") => {
      let name = slice_str(r, 21, r.length())
      match components.get(name) {
        Some(target) => target
        None => schema
      }
    }
    _ => schema
  }
}

///|
fn is_not_null_schema(schema : Json) -> Bool {
  match schema {
    Object(obj) if obj.length() == 1 =>
      match obj.get("not") {
        Some(Object(inner)) if inner.length() == 1 =>
          inner.get("type") is Some(String("null"))
        _ => false
      }
    _ => false
  }
}

///|
fn is_empty_struct_schema(schema : Json) -> Bool {
  match schema {
    Object(obj) =>
      match (obj.get("type"), obj.get("properties")) {
        (Some(String("object")), Some(Object(props))) if props.length() == 0 =>
          match obj.get("additionalProperties") {
            Some(Object(_)) => false
            _ => true
          }
        _ => false
      }
    _ => false
  }
}

///|
fn not_null_schema() -> Json {
  Json::object(
    Map([("not", Json::object(Map([("type", Json::string("null"))])))]),
  )
}

///|
fn is_never_schema(schema : Json) -> Bool {
  match schema {
    Object(obj) if obj.length() == 1 =>
      match obj.get("not") {
        Some(Object(inner)) => inner.length() == 0
        _ => false
      }
    False => true
    _ => false
  }
}

///|
fn extract_descriptor(
  name : String,
  schema : Json,
  required : Bool?,
) -> OpenRpcContentDescriptor {
  let mut summary : String? = None
  let mut description : String? = None
  let mut deprecated : Bool? = None
  if schema is Object(obj) {
    if obj.get("title") is Some(String(s)) {
      summary = Some(s)
    }
    if obj.get("description") is Some(String(s)) {
      description = Some(s)
    }
    if obj.get("deprecated") is Some(True) {
      deprecated = Some(true)
    } else if obj.get("deprecated") is Some(False) {
      deprecated = Some(false)
    }
  }
  { name, schema, required, summary, description, deprecated, }
}

///|
priv enum PayloadKind {
  Obj
  Arr
  Bad
}

///|
fn classify_branch(
  branch : Json,
  components : Map[String, Json],
) -> PayloadKind {
  let resolved = resolve_component_ref(branch, components)
  if is_not_null_schema(resolved) {
    return Obj
  }
  match resolved {
    Object(obj) =>
      match obj.get("type") {
        Some(String("object")) => Obj
        Some(String("array")) => Arr
        _ =>
          match obj.get("anyOf") {
            Some(Array(subs)) => {
              let mut has_obj = false
              let mut has_arr = false
              for s in subs {
                match classify_branch(s, components) {
                  Obj => has_obj = true
                  Arr => has_arr = true
                  Bad => return Bad
                }
              }
              if has_obj && !has_arr {
                Obj
              } else if has_arr && !has_obj {
                Arr
              } else {
                Bad
              }
            }
            _ => Bad
          }
      }
    _ => Bad
  }
}

///|
fn extract_params_from_schema(
  payload_schema : Json,
  components : Map[String, Json],
) -> (String, Array[OpenRpcContentDescriptor], Json?) raise {
  let resolved = resolve_component_ref(payload_schema, components)
  if is_not_null_schema(resolved) {
    return ("by-name", [], Some(payload_schema))
  }
  if is_empty_struct_schema(resolved) {
    return ("by-name", [], Some(not_null_schema()))
  }
  match resolved {
    Object(obj) =>
      match obj.get("type") {
        Some(String("object")) => {
          let req_set : Map[String, Bool] = Map([])
          if obj.get("required") is Some(Array(reqs)) {
            for r in reqs {
              if r is String(k) {
                req_set[k] = true
              }
            }
          }
          let req_params : Array[OpenRpcContentDescriptor] = []
          let opt_params : Array[OpenRpcContentDescriptor] = []
          if obj.get("properties") is Some(Object(props)) {
            for k, prop_schema in props {
              if req_set.contains(k) {
                req_params.push(extract_descriptor(k, prop_schema, Some(true)))
              } else {
                opt_params.push(extract_descriptor(k, prop_schema, Some(false)))
              }
            }
          }
          let params : Array[OpenRpcContentDescriptor] = []
          for p in req_params {
            params.push(p)
          }
          for p in opt_params {
            params.push(p)
          }
          ("by-name", params, Some(payload_schema))
        }
        Some(String("array")) => {
          let params : Array[OpenRpcContentDescriptor] = []
          let tuple_items : Array[Json]? = match obj.get("items") {
            Some(Array(elems)) => Some(elems)
            _ =>
              match obj.get("prefixItems") {
                Some(Array(elems)) => Some(elems)
                _ => None
              }
          }
          if tuple_items is Some(elems) {
            let min_items = match obj.get("minItems") {
              Some(Number(n, ..)) => n.to_int()
              _ => elems.length()
            }
            for i = 0; i < elems.length(); i = i + 1 {
              params.push(
                extract_descriptor(i.to_string(), elems[i], Some(i < min_items)),
              )
            }
          }
          ("by-position", params, Some(payload_schema))
        }
        Some(String("null")) => ("by-name", [], None)
        None =>
          match obj.get("anyOf") {
            Some(Array(branches)) if branches.length() > 0 => {
              let mut has_obj = false
              let mut has_arr = false
              for b in branches {
                match classify_branch(b, components) {
                  Obj => has_obj = true
                  Arr => has_arr = true
                  Bad =>
                    fail("payload must be an object or array of parameters")
                }
              }
              let structure = if has_obj && has_arr {
                "either"
              } else if has_obj {
                "by-name"
              } else {
                "by-position"
              }
              (structure, [], Some(payload_schema))
            }
            _ => fail("payload must be an object or array of parameters")
          }
        _ => fail("payload must be an object or array of parameters")
      }
    _ => fail("payload must be an object or array of parameters")
  }
}

///|
fn parse_code_string(s : String) -> Int32? {
  if s.length() == 0 {
    return None
  }
  let mut neg = false
  let mut start = 0
  if s.code_unit_at(0) == '-' {
    neg = true
    start = 1
  }
  if start >= s.length() {
    return None
  }
  let mut acc : Int64 = 0L
  for i = start; i < s.length(); i = i + 1 {
    let c = s.code_unit_at(i).to_int()
    if c < '0'.to_int() || c > '9'.to_int() {
      return None
    }
    acc = acc * 10L + (c - '0'.to_int()).to_int64()
  }
  let signed = if neg { -acc } else { acc }
  Some(signed.to_int())
}

///|
fn extract_literal_codes(
  schema : Json,
  components : Map[String, Json],
) -> Array[Int32] {
  let resolved = resolve_component_ref(schema, components)
  let out : Array[Int32] = []
  match resolved {
    Object(obj) =>
      if obj.get("const") is Some(v) {
        match v {
          Number(n, ..) => out.push(n.to_int())
          String(s) => if parse_code_string(s) is Some(c) { out.push(c) }
          _ => ()
        }
      } else if obj.get("enum") is Some(Array(vs)) {
        for v in vs {
          match v {
            Number(n, ..) => out.push(n.to_int())
            String(s) => if parse_code_string(s) is Some(c) { out.push(c) }
            _ => ()
          }
        }
      } else if obj.get("anyOf") is Some(Array(bs)) {
        for b in bs {
          for c in extract_literal_codes(b, components) {
            out.push(c)
          }
        }
      } else if obj.get("oneOf") is Some(Array(bs)) {
        for b in bs {
          for c in extract_literal_codes(b, components) {
            out.push(c)
          }
        }
      }
    _ => ()
  }
  out
}

///|
fn extract_literal_message(
  schema : Json,
  components : Map[String, Json],
) -> String? {
  let resolved = resolve_component_ref(schema, components)
  match resolved {
    Object(obj) =>
      match obj.get("const") {
        Some(String(s)) => Some(s)
        _ =>
          match obj.get("enum") {
            Some(Array([String(s)])) => Some(s)
            _ => None
          }
      }
    _ => None
  }
}

///|
fn derive_errors_from_schema(
  schema : Json,
  components : Map[String, Json],
  out : Array[OpenRpcError],
) -> Unit {
  let resolved = resolve_component_ref(schema, components)
  match resolved {
    Object(obj) => {
      if obj.get("anyOf") is Some(Array(branches)) {
        for b in branches {
          derive_errors_from_schema(b, components, out)
        }
        return
      }
      if obj.get("oneOf") is Some(Array(branches)) {
        for b in branches {
          derive_errors_from_schema(b, components, out)
        }
        return
      }
      if obj.get("type") is Some(String("object")) &&
        obj.get("properties") is Some(Object(props)) {
        guard props.get("message") is Some(msg_s) else { return }
        guard extract_literal_message(msg_s, components) is Some(message) else {
          return
        }
        let req_set : Map[String, Bool] = Map([])
        if obj.get("required") is Some(Array(reqs)) {
          for r in reqs {
            if r is String(k) {
              req_set[k] = true
            }
          }
        }
        match props.get("code") {
          None => out.push({ code: 0, message, data: None, })
          Some(code_s) => {
            let codes = extract_literal_codes(code_s, components)
            let code_optional = !req_set.contains("code")
            if code_optional {
              codes.push(0)
            }
            for c in codes {
              out.push({ code: c, message, data: None, })
            }
          }
        }
      }
    }
    _ => ()
  }
}

///|
fn make_stream_error_schema(error_schema : Json) -> Json {
  let never_s = Json::object(Map([("not", Json::object(Map([])))]))
  if is_never_schema(error_schema) {
    Json::object(Map([("anyOf", Json::array([never_s]))]))
  } else {
    Json::object(Map([("anyOf", Json::array([never_s, error_schema]))]))
  }
}

///|
fn make_cause_schema(stream_error_schema : Json) -> Json {
  let tag_enum = (t : String) => {
    Json::object(
      Map([
        ("type", Json::string("string")),
        ("enum", Json::array([Json::string(t)])),
      ]),
    )
  }
  let fail_props : Map[String, Json] = Map([])
  fail_props["_tag"] = tag_enum("Fail")
  fail_props["error"] = stream_error_schema
  let fail_branch : Map[String, Json] = Map([])
  fail_branch["type"] = Json::string("object")
  fail_branch["properties"] = Json::object(fail_props)
  fail_branch["required"] = Json::array([
    Json::string("_tag"),
    Json::string("error"),
  ])
  fail_branch["additionalProperties"] = Json::boolean(false)

  let die_props : Map[String, Json] = Map([])
  die_props["_tag"] = tag_enum("Die")
  die_props["defect"] = Json::object(Map([]))
  let die_branch : Map[String, Json] = Map([])
  die_branch["type"] = Json::string("object")
  die_branch["properties"] = Json::object(die_props)
  die_branch["required"] = Json::array([
    Json::string("_tag"),
    Json::string("defect"),
  ])
  die_branch["additionalProperties"] = Json::boolean(false)

  let int_props : Map[String, Json] = Map([])
  int_props["_tag"] = tag_enum("Interrupt")
  int_props["fiberId"] = Json::object(
    Map([
      (
        "anyOf",
        Json::array([
          Json::object(Map([("type", Json::string("number"))])),
          Json::object(Map([("type", Json::string("null"))])),
        ]),
      ),
    ]),
  )
  let int_branch : Map[String, Json] = Map([])
  int_branch["type"] = Json::string("object")
  int_branch["properties"] = Json::object(int_props)
  int_branch["required"] = Json::array([
    Json::string("_tag"),
    Json::string("fiberId"),
  ])
  int_branch["additionalProperties"] = Json::boolean(false)

  let item_union : Map[String, Json] = Map([])
  item_union["anyOf"] = Json::array([
    Json::object(fail_branch),
    Json::object(die_branch),
    Json::object(int_branch),
  ])
  let arr_schema : Map[String, Json] = Map([])
  arr_schema["type"] = Json::string("array")
  arr_schema["items"] = Json::object(item_union)
  Json::object(arr_schema)
}

///|
/// Generate an OpenRPC 1.3.2 specification document from group, exporting
/// @Schema definitions into components.schemas (Effect OpenRpc.fromRpcGroup).
#alias(from_rpc_group)
pub fn OpenRpc::from_group(
  group : RpcGroup,
  info~ : OpenRpcInfo,
  servers? : ArrayView[OpenRpcServer],
) -> OpenRpcSpec raise {
  let components : Map[String, Json] = Map([])
  let methods : Array[OpenRpcMethod] = []
  let group_summary = group.annotations.get(openrpc_summary_tag)
  let group_description = group.annotations.get(openrpc_description_tag)
  let group_tags = group.annotations.get(openrpc_tags_tag)
  let group_examples = group.annotations.get(openrpc_examples_tag)
  let group_deprecated = group.annotations.get(openrpc_deprecated_tag)
  let group_external_docs = group.annotations.get(openrpc_external_docs_tag)
  let group_errors = group.annotations.get(openrpc_errors_tag)
  for def in group.defs() {
    let payload_schema = merge_schema_doc(
      (def.payload_json_schema)(),
      components,
    )
    let success_schema = merge_schema_doc(
      (def.success_json_schema)(),
      components,
    )
    let error_schema = merge_schema_doc((def.error_json_schema)(), components)
    let (param_structure, params, x_effect_params_schema) = extract_params_from_schema(
      payload_schema, components,
    )
    let (result_desc, x_effect_stream) : (
      OpenRpcContentDescriptor,
      OpenRpcEffectStream?,
    ) = if def.is_stream {
      let null_schema = Json::object(Map([("type", Json::string("null"))]))
      let chunk_schema = Json::object(
        Map([
          ("type", Json::string("array")),
          ("minItems", Json::number(1.0)),
          ("items", Json::array([success_schema])),
          ("additionalItems", success_schema),
        ]),
      )
      let stream_err_schema = make_stream_error_schema(error_schema)
      let stream_ext : OpenRpcEffectStream = {
        encoding: "effect-jsonrpc",
        item_schema: success_schema,
        chunk_schema,
        error_schema: stream_err_schema,
        cause_schema: make_cause_schema(stream_err_schema),
        ack_method: "@effect/rpc/Ack",
        interrupt_method: "@effect/rpc/Interrupt",
      }
      (extract_descriptor("result", null_schema, None), Some(stream_ext))
    } else {
      (extract_descriptor("result", success_schema, None), None)
    }
    let summary = match def.annotations.get(openrpc_summary_tag) {
      Some(v) => Some(v)
      None => group_summary
    }
    let description = match def.annotations.get(openrpc_description_tag) {
      Some(v) => Some(v)
      None => group_description
    }
    let tags = match def.annotations.get(openrpc_tags_tag) {
      Some(v) => Some(v)
      None => group_tags
    }
    let examples = match def.annotations.get(openrpc_examples_tag) {
      Some(v) => Some(v)
      None => group_examples
    }
    let deprecated = match def.annotations.get(openrpc_deprecated_tag) {
      Some(v) => Some(v)
      None => group_deprecated
    }
    let external_docs = match def.annotations.get(openrpc_external_docs_tag) {
      Some(v) => Some(v)
      None => group_external_docs
    }
    let errors : Array[OpenRpcError]? = match
      def.annotations.get(openrpc_errors_tag) {
      Some(v) => Some(v)
      None =>
        match group_errors {
          Some(v) => Some(v)
          None => {
            let derived : Array[OpenRpcError] = []
            derive_errors_from_schema(error_schema, components, derived)
            if derived.length() > 0 {
              Some(derived)
            } else {
              None
            }
          }
        }
    }
    methods.push({
      name: def.tag,
      param_structure,
      params,
      result: result_desc,
      summary,
      description,
      tags,
      examples,
      deprecated,
      external_docs,
      errors,
      x_effect_params_schema,
      x_effect_stream,
    })
  }
  let servers_arr : Array[OpenRpcServer]? = match servers {
    Some(view) => Some(view.to_owned())
    None => None
  }
  {
    openrpc: "1.3.2",
    info,
    servers: servers_arr,
    methods,
    components_schemas: components,
  }
}

///|
fn external_docs_to_json(docs : OpenRpcExternalDocs) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["url"] = Json::string(docs.url)
  if docs.description is Some(d) {
    obj["description"] = Json::string(d)
  }
  Json::object(obj)
}

///|
fn tag_to_json(tag : OpenRpcTag) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["name"] = Json::string(tag.name)
  if tag.summary is Some(s) {
    obj["summary"] = Json::string(s)
  }
  if tag.description is Some(d) {
    obj["description"] = Json::string(d)
  }
  if tag.external_docs is Some(ed) {
    obj["externalDocs"] = external_docs_to_json(ed)
  }
  Json::object(obj)
}

///|
fn example_to_json(ex : OpenRpcExample) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["name"] = Json::string(ex.name)
  obj["value"] = ex.value
  if ex.summary is Some(s) {
    obj["summary"] = Json::string(s)
  }
  if ex.description is Some(d) {
    obj["description"] = Json::string(d)
  }
  Json::object(obj)
}

///|
fn example_pairing_to_json(ep : OpenRpcExamplePairing) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["name"] = Json::string(ep.name)
  let ps : Array[Json] = []
  for p in ep.params {
    ps.push(example_to_json(p))
  }
  obj["params"] = Json::array(ps)
  obj["result"] = example_to_json(ep.result)
  if ep.summary is Some(s) {
    obj["summary"] = Json::string(s)
  }
  if ep.description is Some(d) {
    obj["description"] = Json::string(d)
  }
  Json::object(obj)
}

///|
fn error_to_json(err : OpenRpcError) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["code"] = Json::number(err.code.to_double())
  obj["message"] = Json::string(err.message)
  if err.data is Some(d) {
    obj["data"] = d
  }
  Json::object(obj)
}

///|
fn content_descriptor_to_json(desc : OpenRpcContentDescriptor) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["name"] = Json::string(desc.name)
  obj["schema"] = desc.schema
  if desc.required is Some(r) {
    obj["required"] = Json::boolean(r)
  }
  if desc.summary is Some(s) {
    obj["summary"] = Json::string(s)
  }
  if desc.description is Some(d) {
    obj["description"] = Json::string(d)
  }
  if desc.deprecated is Some(dep) {
    obj["deprecated"] = Json::boolean(dep)
  }
  Json::object(obj)
}

///|
/// Serialize this `OpenRpcSpec` to an OpenRPC 1.3.2 JSON document.
pub fn OpenRpcSpec::to_json(self : OpenRpcSpec) -> Json {
  let root : Map[String, Json] = Map([])
  root["openrpc"] = Json::string(self.openrpc)
  let info_obj : Map[String, Json] = Map([])
  info_obj["title"] = Json::string(self.info.title)
  info_obj["version"] = Json::string(self.info.version)
  if self.info.description is Some(d) {
    info_obj["description"] = Json::string(d)
  }
  if self.info.terms_of_service is Some(tos) {
    info_obj["termsOfService"] = Json::string(tos)
  }
  if self.info.contact is Some(c) {
    let c_obj : Map[String, Json] = Map([])
    if c.name is Some(n) {
      c_obj["name"] = Json::string(n)
    }
    if c.url is Some(u) {
      c_obj["url"] = Json::string(u)
    }
    if c.email is Some(e) {
      c_obj["email"] = Json::string(e)
    }
    info_obj["contact"] = Json::object(c_obj)
  }
  if self.info.license is Some(l) {
    let l_obj : Map[String, Json] = Map([])
    l_obj["name"] = Json::string(l.name)
    if l.url is Some(u) {
      l_obj["url"] = Json::string(u)
    }
    info_obj["license"] = Json::object(l_obj)
  }
  root["info"] = Json::object(info_obj)
  if self.servers is Some(srvs) {
    let srv_arr : Array[Json] = []
    for s in srvs {
      let s_obj : Map[String, Json] = Map([])
      s_obj["name"] = Json::string(s.name)
      s_obj["url"] = Json::string(s.url)
      if s.summary is Some(sum) {
        s_obj["summary"] = Json::string(sum)
      }
      if s.description is Some(desc) {
        s_obj["description"] = Json::string(desc)
      }
      srv_arr.push(Json::object(s_obj))
    }
    root["servers"] = Json::array(srv_arr)
  }
  let methods_arr : Array[Json] = []
  for m in self.methods {
    let m_obj : Map[String, Json] = Map([])
    m_obj["name"] = Json::string(m.name)
    m_obj["paramStructure"] = Json::string(m.param_structure)
    let p_arr : Array[Json] = []
    for p in m.params {
      p_arr.push(content_descriptor_to_json(p))
    }
    m_obj["params"] = Json::array(p_arr)
    m_obj["result"] = content_descriptor_to_json(m.result)
    if m.summary is Some(s) {
      m_obj["summary"] = Json::string(s)
    }
    if m.description is Some(d) {
      m_obj["description"] = Json::string(d)
    }
    if m.tags is Some(ts) {
      let t_arr : Array[Json] = []
      for t in ts {
        t_arr.push(tag_to_json(t))
      }
      m_obj["tags"] = Json::array(t_arr)
    }
    if m.examples is Some(exs) {
      let ex_arr : Array[Json] = []
      for e in exs {
        ex_arr.push(example_pairing_to_json(e))
      }
      m_obj["examples"] = Json::array(ex_arr)
    }
    if m.deprecated is Some(dep) {
      m_obj["deprecated"] = Json::boolean(dep)
    }
    if m.external_docs is Some(ed) {
      m_obj["externalDocs"] = external_docs_to_json(ed)
    }
    if m.errors is Some(errs) {
      let err_arr : Array[Json] = []
      for e in errs {
        err_arr.push(error_to_json(e))
      }
      m_obj["errors"] = Json::array(err_arr)
    }
    if m.x_effect_params_schema is Some(ps) {
      m_obj["x-effect-params-schema"] = ps
    }
    if m.x_effect_stream is Some(st) {
      let st_obj : Map[String, Json] = Map([])
      st_obj["encoding"] = Json::string(st.encoding)
      st_obj["itemSchema"] = st.item_schema
      st_obj["chunkSchema"] = st.chunk_schema
      st_obj["errorSchema"] = st.error_schema
      st_obj["causeSchema"] = st.cause_schema
      st_obj["ackMethod"] = Json::string(st.ack_method)
      st_obj["interruptMethod"] = Json::string(st.interrupt_method)
      m_obj["x-effect-stream"] = Json::object(st_obj)
    }
    methods_arr.push(Json::object(m_obj))
  }
  root["methods"] = Json::array(methods_arr)
  let schemas_obj : Map[String, Json] = Map([])
  for k, v in self.components_schemas {
    schemas_obj[k] = v
  }
  let components_obj : Map[String, Json] = Map([])
  components_obj["schemas"] = Json::object(schemas_obj)
  root["components"] = Json::object(components_obj)
  Json::object(root)
}
