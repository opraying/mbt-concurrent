/// - **Overlay**: sum-view — OpenAPI 3.1.0 JSON specification generator from declarative HttpApi definitions and @Schema JSON Schema documents.

///|
/// Generated OpenAPI 3.1.0 specification document (Effect `OpenApi.OpenAPISpec`).
#derive(Eq)
pub(all) struct OpenApiSpec {
  openapi : String
  json : @json.Json
}

///|
/// Return the full OpenAPI 3.1.0 document as `@json.Json`.
pub fn OpenApiSpec::to_json(self : OpenApiSpec) -> @json.Json {
  self.json
}

///|
/// Serialize the OpenAPI 3.1.0 document to a JSON string.
pub fn OpenApiSpec::to_json_string(
  self : OpenApiSpec,
  indent? : Int32,
) -> String {
  match indent {
    Some(n) => self.json.stringify(indent=n)
    None => self.json.stringify()
  }
}

///|
/// Namespace for OpenAPI 3.1.0 generation and annotation builders (Effect `OpenApi`).
pub(all) struct OpenApi {}

///|
/// Construct an `ApiAnnotations` bundle for OpenAPI metadata (Effect `OpenApi.annotations`).
pub fn OpenApi::annotations(
  title? : String,
  version? : String,
  summary? : String,
  description? : String,
  license? : OpenApiLicense,
  servers~ : ArrayView[OpenApiServer] = [],
) -> ApiAnnotations {
  let srv : Array[OpenApiServer] = []
  for s in servers {
    srv.push(s)
  }
  {
    title,
    version,
    summary,
    description,
    license,
    servers: srv,
    additional_schemas: Map([]),
  }
}

///|
fn rewrite_openapi_refs(value : @json.Json) -> @json.Json {
  match value {
    Object(obj) => {
      let out : Map[String, @json.Json] = Map([])
      for k, v in obj {
        if k == "$ref" {
          match v {
            String(ref_str) if ref_str.has_prefix("#/$defs/") => {
              let name = slice_str(ref_str, 8, ref_str.length())
              out[k] = @json.Json::string("#/components/schemas/\{name}")
            }
            _ => out[k] = v
          }
        } else {
          out[k] = rewrite_openapi_refs(v)
        }
      }
      @json.Json::object(out)
    }
    Array(items) => {
      let out : Array[@json.Json] = []
      for item in items {
        out.push(rewrite_openapi_refs(item))
      }
      @json.Json::array(out)
    }
    other => other
  }
}

///|
fn register_schema_doc(
  doc : @Schema.JsonSchemaDocument,
  identifier : String?,
  components_schemas : Map[String, @json.Json],
) -> @json.Json {
  for def_name, def_schema in doc.definitions {
    components_schemas[def_name] = rewrite_openapi_refs(def_schema)
  }
  let rewritten = rewrite_openapi_refs(doc.schema)
  match identifier {
    Some(id) if !id.is_empty() => {
      // Effect's built-in error components carry no description (it only
      // labels the response).
      let rewritten = if id.has_prefix("effect_HttpApiError_") &&
        rewritten is Object(o) &&
        o.contains("description") {
        let copy : Map[String, @json.Json] = Map([])
        for k, v in o {
          if k != "description" {
            copy[k] = v
          }
        }
        @json.Json::object(copy)
      } else {
        rewritten
      }
      components_schemas[id] = rewritten
      @json.Json::object(
        Map([("$ref", @json.Json::string("#/components/schemas/\{id}"))]),
      )
    }
    _ => rewritten
  }
}

///|
/// Effect's pattern for a number written as a string (`toCodecStringTree`).
let string_tree_number_pattern : String = "^[+-]?(?:\\d+(?:\\.\\d+)?|\\.\\d+)(?:[Ee][+-]?\\d+)?$"

///|
/// The JSON Schema of a parameter's string form, as Effect documents
/// parameters through `Schema.toCodecStringTree`: numbers and integers become
/// strings matching a number pattern (their checks are dropped), booleans,
/// `null` and non-string literals become string enums, and arrays, unions
/// and objects are converted member by member.
fn string_tree_json_schema(schema : @json.Json) -> @json.Json {
  guard schema is Object(obj) else { return schema }
  let out : Map[String, @json.Json] = Map([])
  for k, v in obj {
    out[k] = v
  }
  if obj.get("enum") is Some(Array(values)) &&
    values.iter().any(v => !(v is String(_))) {
    let strings = values.map(v => {
      match v {
        String(_) => v
        Null => @json.Json::string("null")
        True => @json.Json::string("true")
        False => @json.Json::string("false")
        other => @json.Json::string(other.stringify())
      }
    })
    return @json.Json::object(
      Map([
        ("type", @json.Json::string("string")),
        ("enum", @json.Json::array(strings)),
      ]),
    )
  }
  match obj.get("type") {
    Some(String("integer" | "number")) =>
      return @json.Json::object(
        Map([
          ("type", @json.Json::string("string")),
          ("pattern", @json.Json::string(string_tree_number_pattern)),
        ]),
      )
    Some(String("boolean")) =>
      return @json.Json::object(
        Map([
          ("type", @json.Json::string("string")),
          (
            "enum",
            @json.Json::array([
              @json.Json::string("true"),
              @json.Json::string("false"),
            ]),
          ),
        ]),
      )
    Some(String("null")) =>
      return @json.Json::object(
        Map([
          ("type", @json.Json::string("string")),
          ("enum", @json.Json::array([@json.Json::string("null")])),
        ]),
      )
    _ => ()
  }
  for key in ["anyOf", "oneOf", "allOf", "prefixItems"] {
    if obj.get(key) is Some(Array(members)) {
      out[key] = @json.Json::array(members.map(string_tree_json_schema))
    }
  }
  for key in ["items", "additionalProperties"] {
    if obj.get(key) is Some(Object(_) as item) {
      out[key] = string_tree_json_schema(item)
    }
  }
  if obj.get("properties") is Some(Object(props)) {
    let next : Map[String, @json.Json] = Map([])
    for k, v in props {
      next[k] = string_tree_json_schema(v)
    }
    out["properties"] = @json.Json::object(next)
  }
  @json.Json::object(out)
}

///|
/// `schema` without its `{"type": "null"}` alternative (an `anyOf` of one
/// remaining member collapses to that member).
fn drop_null_member(schema : @json.Json) -> @json.Json {
  guard schema is Object(obj) && obj.get("anyOf") is Some(Array(members)) else {
    return schema
  }
  let kept = members.filter(m => {
    !(m is Object(o) && o.length() == 1 && o.get("type") is Some(String("null")))
  })
  if kept.length() == members.length() {
    schema
  } else if kept.length() == 1 && obj.length() == 1 {
    kept[0]
  } else {
    let out : Map[String, @json.Json] = Map([])
    for k, v in obj {
      out[k] = v
    }
    out["anyOf"] = @json.Json::array(kept)
    @json.Json::object(out)
  }
}

///|
/// Push one OpenAPI parameter per property of the object schema `doc` (Effect
/// `processParameters`): path parameters are always required, others when the
/// property is required.
fn extract_parameters_from_doc(
  doc : @Schema.JsonSchemaDocument,
  location : String,
  components_schemas : Map[String, @json.Json],
  out : Array[@json.Json],
  path_param_names~ : Array[String] = [],
) -> Unit {
  register_container_definitions(doc, components_schemas)
  let schema = openapi_resolve_root(doc)
  match schema {
    Object(obj) if obj.get("properties") is Some(Object(props)) => {
      let required = openapi_required_names(schema)
      for name, prop_schema in props {
        let is_required = location == "path" || required.contains(name)
        // An optional parameter is absent rather than null in Effect's string
        // codec, so its `null` alternative is not documented.
        let prop_schema = if is_required {
          prop_schema
        } else {
          drop_null_member(prop_schema)
        }
        out.push(
          @json.Json::object(
            Map([
              ("name", @json.Json::string(name)),
              ("in", @json.Json::string(location)),
              (
                "schema",
                string_tree_json_schema(rewrite_openapi_refs(prop_schema)),
              ),
              ("required", @json.Json::boolean(is_required)),
            ]),
          ),
        )
      }
    }
    _ =>
      if location == "path" && path_param_names.length() == 1 {
        out.push(
          @json.Json::object(
            Map([
              ("name", @json.Json::string(path_param_names[0])),
              ("in", @json.Json::string("path")),
              ("schema", string_tree_json_schema(rewrite_openapi_refs(schema))),
              ("required", @json.Json::boolean(true)),
            ]),
          ),
        )
      }
  }
}

///|
/// Accumulated OpenAPI response object for one status code (Effect's
/// ResponseBodies entry): descriptions, content schemas by media type, and
/// response headers.
priv struct OpenApiResponseAcc {
  descriptions : Array[String]
  content : Array[(String, Array[@json.Json])]
  headers : Map[String, @json.Json]
}

///|
fn OpenApiResponseAcc::add_description(
  self : OpenApiResponseAcc,
  description : String,
) -> Unit {
  if !self.descriptions.contains(description) {
    self.descriptions.push(description)
  }
}

///|
fn OpenApiResponseAcc::add_content(
  self : OpenApiResponseAcc,
  content_type : String,
  schema : @json.Json,
) -> Unit {
  for entry in self.content {
    let (ct, schemas) = entry
    if ct == content_type {
      if !schemas.contains(schema) {
        schemas.push(schema)
      }
      return
    }
  }
  self.content.push((content_type, [schema]))
}

///|
/// A media-type map with one schema per content type, or an `anyOf` union when
/// several schemas share a content type (Effect unions them).
fn openapi_content_json(
  content : Array[(String, Array[@json.Json])],
) -> @json.Json {
  let out : Map[String, @json.Json] = Map([])
  for entry in content {
    let (ct, schemas) = entry
    let schema = if schemas.length() == 1 {
      schemas[0]
    } else {
      @json.Json::object(Map([("anyOf", @json.Json::array(schemas))]))
    }
    out[ct] = @json.Json::object(Map([("schema", schema)]))
  }
  @json.Json::object(out)
}

///|
/// The schema of a document, following a root `$ref` into its definitions.
fn openapi_resolve_root(doc : @Schema.JsonSchemaDocument) -> @json.Json {
  match doc.schema {
    Object(obj) if obj.get("$ref") is Some(String(target)) =>
      match target.rev_find("/") {
        Some(i) =>
          doc.definitions.get(target[i + 1:].to_owned()).unwrap_or(doc.schema)
        None => doc.schema
      }
    other => other
  }
}

///|
fn openapi_required_names(schema : @json.Json) -> Array[String] {
  match schema {
    Object(obj) =>
      match obj.get("required") {
        Some(Array(reqs)) =>
          reqs.filter_map(r => if r is String(name) { Some(name) } else { None })
        _ => []
      }
    _ => []
  }
}

///|
/// Register the definitions a parameter or header container references; the
/// container itself, when it is a named root definition, is not a component
/// (Effect only keeps definitions reachable from the projected properties).
fn register_container_definitions(
  doc : @Schema.JsonSchemaDocument,
  components_schemas : Map[String, @json.Json],
) -> Unit {
  let root_name = match doc.schema {
    Object(obj) if obj.get("$ref") is Some(String(target)) =>
      target.rev_find("/").map(i => target[i + 1:].to_owned())
    _ => None
  }
  for def_name, def_schema in doc.definitions {
    if root_name != Some(def_name) {
      components_schemas[def_name] = rewrite_openapi_refs(def_schema)
    }
  }
}

///|
fn add_response_spec(
  spec : ErasedResponseSpec,
  responses : Map[Int32, OpenApiResponseAcc],
  order : Array[Int32],
  components_schemas : Map[String, @json.Json],
) -> Unit {
  let acc = match responses.get(spec.status) {
    Some(acc) => acc
    None => {
      let acc : OpenApiResponseAcc = {
        descriptions: [],
        content: [],
        headers: Map([]),
      }
      responses[spec.status] = acc
      order.push(spec.status)
      acc
    }
  }
  // Effect resolves a response description from the schema's description,
  // then its identifier; no-content responses fall back to "<No Content>".
  let description = match spec.description {
    Some(d) => Some(d)
    None => spec.identifier
  }
  if spec.is_no_content {
    acc.add_description(description.unwrap_or("<No Content>"))
  } else {
    if description is Some(d) {
      acc.add_description(d)
    }
    if spec.encoding.content_type() is Some(ct) {
      acc.add_content(
        ct,
        register_schema_doc(
          spec.json_schema,
          spec.identifier,
          components_schemas,
        ),
      )
    }
  }
  if spec.headers_json_schema is Some(hdoc) {
    register_container_definitions(hdoc, components_schemas)
    let hschema = openapi_resolve_root(hdoc)
    let required = openapi_required_names(hschema)
    if hschema is Object(hobj) && hobj.get("properties") is Some(Object(props)) {
      for hname, prop in props {
        let name = to_lower_ascii(hname)
        if name != "content-type" {
          acc.headers[name] = @json.Json::object(
            Map([
              ("schema", rewrite_openapi_refs(prop)),
              ("required", @json.Json::boolean(required.contains(hname))),
            ]),
          )
        }
      }
    }
  }
}

///|
fn openapi_responses_json(
  responses : Map[Int32, OpenApiResponseAcc],
  order : Array[Int32],
  default_success : (Int32) -> String,
) -> @json.Json {
  let out : Map[String, @json.Json] = Map([])
  for status in order {
    guard responses.get(status) is Some(acc) else { continue }
    let obj : Map[String, @json.Json] = Map([])
    obj["description"] = @json.Json::string(
      if acc.descriptions.is_empty() {
        default_success(status)
      } else {
        acc.descriptions.join(" | ")
      },
    )
    if !acc.content.is_empty() {
      obj["content"] = openapi_content_json(acc.content)
    }
    if !acc.headers.is_empty() {
      obj["headers"] = @json.Json::object(acc.headers)
    }
    out[status.to_string()] = @json.Json::object(obj)
  }
  @json.Json::object(out)
}

///|
fn openapi_method_key(m : @Http.HttpMethod) -> String {
  match m {
    Get => "get"
    Post => "post"
    Put => "put"
    Delete => "delete"
    Patch => "patch"
    Head => "head"
    Options => "options"
    Trace => "trace"
    Query => "QUERY"
  }
}

///|
/// Comparable form of a security scheme: HTTP schemes are case-insensitive and
/// header API keys are compared by lower-cased header name (Effect
/// `securitySchemeForComparison`).
fn security_scheme_for_comparison(scheme : @json.Json) -> @json.Json {
  guard scheme is Object(obj) else { return scheme }
  let out = obj.copy()
  match (obj.get("type"), obj.get("scheme"), obj.get("in"), obj.get("name")) {
    (Some(String("http")), Some(String(s)), _, _) =>
      out["scheme"] = @json.Json::string(to_lower_ascii(s))
    (Some(String("apiKey")), _, Some(String("header")), Some(String(n))) =>
      out["name"] = @json.Json::string(to_lower_ascii(n))
    _ => ()
  }
  @json.Json::object(out)
}

///|
/// Generate a complete OpenAPI 3.1.0 specification from an `HttpApi`
/// (Effect `OpenApi.fromApi`). The title defaults to "Api" and the version to
/// "0.0.1" unless the API is annotated; the `title`, `version` and
/// `description` arguments override the annotations.
pub fn OpenApi::from_api(
  api : HttpApi,
  title? : String,
  version? : String,
  description? : String,
) -> OpenApiSpec {
  let ann = api.annotations()
  let info_obj : Map[String, @json.Json] = Map([])
  info_obj["title"] = @json.Json::string(
    match title {
      Some(t) => t
      None => ann.title.unwrap_or("Api")
    },
  )
  info_obj["version"] = @json.Json::string(
    match version {
      Some(v) => v
      None => ann.version.unwrap_or("0.0.1")
    },
  )
  if ann.summary is Some(s) {
    info_obj["summary"] = @json.Json::string(s)
  }
  let effective_desc = match description {
    Some(d) => Some(d)
    None => ann.description
  }
  if effective_desc is Some(d) {
    info_obj["description"] = @json.Json::string(d)
  }
  if ann.license is Some(lic) {
    let lic_obj : Map[String, @json.Json] = Map([])
    lic_obj["name"] = @json.Json::string(lic.name)
    if lic.url is Some(u) {
      lic_obj["url"] = @json.Json::string(u)
    }
    info_obj["license"] = @json.Json::object(lic_obj)
  }

  let components_schemas : Map[String, @json.Json] = Map([])
  for name, schema_json in ann.additional_schemas {
    components_schemas[name] = rewrite_openapi_refs(schema_json)
  }
  let security_schemes : Map[String, @json.Json] = Map([])
  let same_scheme = fn(a : @json.Json, b : @json.Json) {
    security_scheme_for_comparison(a) == security_scheme_for_comparison(b)
  }
  let register_security_scheme = fn(
    s : HttpApiSecurity,
    owner_name : String?,
  ) -> String {
    let scheme_json = s.to_openapi_scheme()
    let base = s.name()
    match security_schemes.get(base) {
      None => {
        security_schemes[base] = scheme_json
        return base
      }
      Some(existing) if same_scheme(existing, scheme_json) => return base
      Some(_) => ()
    }
    if owner_name is Some(mw_name) && !mw_name.is_empty() && mw_name != base {
      let prefixed = "\{mw_name}_\{base}"
      match security_schemes.get(prefixed) {
        None => {
          security_schemes[prefixed] = scheme_json
          return prefixed
        }
        Some(existing) if same_scheme(existing, scheme_json) => return prefixed
        Some(_) => ()
      }
    }
    let mut suffix = 2
    for ;; {
      let candidate = "\{base}_\{suffix}"
      match security_schemes.get(candidate) {
        None => {
          security_schemes[candidate] = scheme_json
          return candidate
        }
        Some(existing) if same_scheme(existing, scheme_json) => return candidate
        Some(_) => suffix += 1
      }
    }
  }

  let tags : Array[@json.Json] = []
  let paths : Map[String, Map[String, @json.Json]] = Map([])

  api.reflect(
    on_group=fn(group) {
      let g_ann = group.annotations()
      if g_ann.exclude {
        return
      }
      let tag_obj : Map[String, @json.Json] = Map([])
      tag_obj["name"] = @json.Json::string(
        g_ann.title.unwrap_or(group.identifier()),
      )
      if g_ann.description is Some(d) {
        tag_obj["description"] = @json.Json::string(d)
      }
      if g_ann.external_docs_url is Some(url) {
        let ed : Map[String, @json.Json] = Map([
          ("url", @json.Json::string(url)),
        ])
        if g_ann.external_docs_description is Some(ed_desc) {
          ed["description"] = @json.Json::string(ed_desc)
        }
        tag_obj["externalDocs"] = @json.Json::object(ed)
      }
      tags.push(@json.Json::object(tag_obj))
    },
    on_endpoint=fn(group, ep, effective_mws) {
      if group.annotations().exclude || ep.annotations.exclude {
        return
      }
      let op_obj : Map[String, @json.Json] = Map([])
      let tag_name = group.annotations().title.unwrap_or(group.identifier())
      op_obj["tags"] = @json.Json::array([@json.Json::string(tag_name)])
      let op_id = match ep.annotations.operation_id {
        Some(id) => id
        None =>
          if group.is_top_level() {
            ep.name
          } else {
            "\{group.identifier()}.\{ep.name}"
          }
      }
      op_obj["operationId"] = @json.Json::string(op_id)
      if ep.annotations.summary is Some(s) {
        op_obj["summary"] = @json.Json::string(s)
      }
      if ep.annotations.description is Some(d) {
        op_obj["description"] = @json.Json::string(d)
      }
      if ep.annotations.deprecated {
        op_obj["deprecated"] = @json.Json::boolean(true)
      }

      // Parameters: path, payload of a body-less method (sent as query
      // parameters), headers, then query.
      let has_body = ep.http_method.has_body()
      let parameters : Array[@json.Json] = []
      if ep.path_schema is Some(doc) {
        extract_parameters_from_doc(
          doc,
          "path",
          components_schemas,
          parameters,
          path_param_names=extract_path_param_names(ep.path),
        )
      }
      if !has_body && ep.has_payload && ep.payload_specs.length() == 1 {
        extract_parameters_from_doc(
          ep.payload_specs[0].json_schema,
          "query",
          components_schemas,
          parameters,
        )
      }
      if ep.headers_schema is Some(doc) {
        extract_parameters_from_doc(
          doc, "header", components_schemas, parameters,
        )
      }
      if ep.url_params_schema is Some(doc) {
        extract_parameters_from_doc(
          doc, "query", components_schemas, parameters,
        )
      }
      op_obj["parameters"] = @json.Json::array(parameters)

      // Request body (only for methods that carry one)
      if has_body && ep.has_payload {
        let content : Array[(String, Array[@json.Json])] = []
        let acc : OpenApiResponseAcc = {
          descriptions: [],
          content,
          headers: Map([]),
        }
        for pspec in ep.payload_specs {
          if pspec.encoding.content_type() is Some(ct) {
            acc.add_content(
              ct,
              register_schema_doc(
                pspec.json_schema,
                pspec.identifier,
                components_schemas,
              ),
            )
          }
        }
        if !content.is_empty() {
          op_obj["requestBody"] = @json.Json::object(
            Map([
              ("content", openapi_content_json(content)),
              ("required", @json.Json::boolean(true)),
            ]),
          )
        }
      }

      // Responses: successes, then API/group/endpoint (incl. middleware) errors,
      // grouped by status.
      let successes : Map[Int32, OpenApiResponseAcc] = Map([])
      let success_order : Array[Int32] = []
      for sspec in ep.success_specs {
        add_response_spec(sspec, successes, success_order, components_schemas)
      }
      let errors : Map[Int32, OpenApiResponseAcc] = Map([])
      let error_order : Array[Int32] = []
      for espec in api.error_specs() {
        add_response_spec(espec, errors, error_order, components_schemas)
      }
      for espec in group.error_specs() {
        add_response_spec(espec, errors, error_order, components_schemas)
      }
      for espec in ep.error_specs {
        add_response_spec(espec, errors, error_order, components_schemas)
      }
      let responses : Map[String, @json.Json] = Map([])
      if openapi_responses_json(successes, success_order, _ => "Success")
        is Object(s) {
        for k, v in s {
          responses[k] = v
        }
      }
      if openapi_responses_json(errors, error_order, _ => "Error") is Object(e) {
        for k, v in e {
          responses[k] = v
        }
      }
      op_obj["responses"] = @json.Json::object(responses)

      // Security requirements (AND across stacked middlewares, OR within one
      // middleware; optional middleware adds an `{}` alternative).
      let mut req_maps : Array[Map[String, @json.Json]] = []
      let apply_alternatives = fn(alts : Array[String?]) {
        if alts.is_empty() {
          return
        }
        let seed : Array[Map[String, @json.Json]] = if req_maps.is_empty() {
          [Map([])]
        } else {
          req_maps
        }
        let next : Array[Map[String, @json.Json]] = []
        let seen_keys : Map[String, Bool] = Map([])
        for req_obj in seed {
          for alt in alts {
            let merged : Map[String, @json.Json] = Map([])
            for k, v in req_obj {
              merged[k] = v
            }
            if alt is Some(sname) {
              merged[sname] = @json.Json::array([])
            }
            let sig = @json.Json::object(merged).stringify()
            if !seen_keys.contains(sig) {
              seen_keys[sig] = true
              next.push(merged)
            }
          }
        }
        req_maps = next
      }
      for s in api.direct_security_schemes() {
        let sname = register_security_scheme(s, None)
        apply_alternatives([Some(sname)])
      }
      for s in group.direct_security_schemes() {
        let sname = register_security_scheme(s, None)
        apply_alternatives([Some(sname)])
      }
      for mw in effective_mws {
        if mw.is_security() {
          let alts : Array[String?] = []
          let seen_mw : Map[String, Bool] = Map([])
          for s in mw.schemes() {
            let sname = register_security_scheme(s, Some(mw.name()))
            if !seen_mw.contains(sname) {
              seen_mw[sname] = true
              alts.push(Some(sname))
            }
          }
          if mw.is_optional() {
            alts.push(None)
          }
          apply_alternatives(alts)
        }
      }
      for s in ep.direct_security_schemes {
        let sname = register_security_scheme(s, None)
        apply_alternatives([Some(sname)])
      }
      // Effect emits `security` before `responses`.
      let security_json = @json.Json::array(req_maps.map(@json.Json::object))
      let responses_json = op_obj.get("responses")
      op_obj.remove("responses")
      op_obj["security"] = security_json
      if responses_json is Some(rj) {
        op_obj["responses"] = rj
      }

      let tpl = path_to_openapi_template(ep.path, ep.path_schema)
      let path_item = match paths.get(tpl) {
        Some(existing) => existing
        None => {
          let fresh : Map[String, @json.Json] = Map([])
          paths[tpl] = fresh
          fresh
        }
      }
      path_item[openapi_method_key(ep.http_method)] = @json.Json::object(op_obj)
    },
  )

  let paths_json : Map[String, @json.Json] = Map([])
  for p, item in paths {
    paths_json[p] = @json.Json::object(item)
  }

  let components_obj : Map[String, @json.Json] = Map([
    ("schemas", @json.Json::object(components_schemas)),
    ("securitySchemes", @json.Json::object(security_schemes)),
  ])

  let root : Map[String, @json.Json] = Map([
    ("openapi", @json.Json::string("3.1.0")),
    ("info", @json.Json::object(info_obj)),
    ("paths", @json.Json::object(paths_json)),
    ("components", @json.Json::object(components_obj)),
    ("security", @json.Json::array([])),
    ("tags", @json.Json::array(tags)),
  ])

  if !ann.servers.is_empty() {
    let srvs : Array[@json.Json] = []
    for s in ann.servers {
      let s_obj : Map[String, @json.Json] = Map([
        ("url", @json.Json::string(s.url)),
      ])
      if s.description is Some(d) {
        s_obj["description"] = @json.Json::string(d)
      }
      srvs.push(@json.Json::object(s_obj))
    }
    root["servers"] = @json.Json::array(srvs)
  }

  { openapi: "3.1.0", json: @json.Json::object(root), }
}

///|
/// Convenience helper returning the generated OpenAPI 3.1.0 document directly
/// as `@json.Json`.
pub fn OpenApi::from_api_json(
  api : HttpApi,
  title? : String,
  version? : String,
  description? : String,
) -> @json.Json {
  OpenApi::from_api(api, title?, version?, description?).to_json()
}
