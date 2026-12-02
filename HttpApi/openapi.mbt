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
      components_schemas[id] = rewritten
      @json.Json::object(
        Map([("$ref", @json.Json::string("#/components/schemas/\{id}"))]),
      )
    }
    _ => rewritten
  }
}

///|
fn extract_parameters_from_doc(
  doc : @Schema.JsonSchemaDocument,
  location : String,
  components_schemas : Map[String, @json.Json],
  out : Array[@json.Json],
) -> Map[String, Bool] {
  for def_name, def_schema in doc.definitions {
    components_schemas[def_name] = rewrite_openapi_refs(def_schema)
  }
  let emitted : Map[String, Bool] = Map([])
  match doc.schema {
    Object(obj) =>
      if obj.get("properties") is Some(Object(props)) {
        let req_set : Map[String, Bool] = Map([])
        if obj.get("required") is Some(Array(reqs)) {
          for r in reqs {
            if r is String(name) {
              req_set[name] = true
            }
          }
        }
        for name, prop_schema in props {
          let param_obj : Map[String, @json.Json] = Map([])
          param_obj["name"] = @json.Json::string(name)
          param_obj["in"] = @json.Json::string(location)
          let is_req = location == "path" || req_set.contains(name)
          param_obj["required"] = @json.Json::boolean(is_req)
          param_obj["schema"] = rewrite_openapi_refs(prop_schema)
          out.push(@json.Json::object(param_obj))
          emitted[name] = true
        }
      }
    _ => ()
  }
  emitted
}

///|
fn add_response_spec_to_map(
  spec : ErasedResponseSpec,
  responses : Map[String, @json.Json],
  components_schemas : Map[String, @json.Json],
) -> Unit {
  let key = spec.status.to_string()
  let resp_obj : Map[String, @json.Json] = Map([])
  let desc = spec.description.unwrap_or(
    @Http.HttpStatus::reason_phrase(spec.status),
  )
  resp_obj["description"] = @json.Json::string(desc)
  if !spec.is_no_content {
    if spec.encoding.content_type() is Some(ct) {
      let schema_json = register_schema_doc(
        spec.json_schema,
        spec.identifier,
        components_schemas,
      )
      let media_obj : Map[String, @json.Json] = Map([])
      media_obj["schema"] = schema_json
      let content_obj : Map[String, @json.Json] = Map([])
      content_obj[ct] = @json.Json::object(media_obj)
      resp_obj["content"] = @json.Json::object(content_obj)
    }
  }
  if spec.headers_json_schema is Some(hdoc) {
    let headers_out : Map[String, @json.Json] = Map([])
    match hdoc.schema {
      Object(hobj) =>
        if hobj.get("properties") is Some(Object(props)) {
          for hname, hschema in props {
            headers_out[hname] = @json.Json::object(
              Map([("schema", rewrite_openapi_refs(hschema))]),
            )
          }
        }
      _ => ()
    }
    if !headers_out.is_empty() {
      resp_obj["headers"] = @json.Json::object(headers_out)
    }
  }
  responses[key] = @json.Json::object(resp_obj)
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
/// Generate a complete OpenAPI 3.1.0 specification from an `HttpApi`
/// (Effect `OpenApi.fromApi`).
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
      None => ann.title.unwrap_or(api.identifier())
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
      Some(existing) if existing == scheme_json => return base
      Some(_) => ()
    }
    if owner_name is Some(mw_name) && !mw_name.is_empty() && mw_name != base {
      let prefixed = "\{mw_name}_\{base}"
      match security_schemes.get(prefixed) {
        None => {
          security_schemes[prefixed] = scheme_json
          return prefixed
        }
        Some(existing) if existing == scheme_json => return prefixed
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
        Some(existing) if existing == scheme_json => return candidate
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

      // Parameters (path, query, header)
      let parameters : Array[@json.Json] = []
      let emitted_path_params = match ep.path_schema {
        Some(doc) =>
          extract_parameters_from_doc(
            doc, "path", components_schemas, parameters,
          )
        None => Map([])
      }
      let path_param_names = extract_path_param_names(ep.path)
      for pname in path_param_names {
        if !emitted_path_params.contains(pname) {
          let fallback_schema = match ep.path_schema {
            Some(doc) if path_param_names.length() == 1 =>
              rewrite_openapi_refs(doc.schema)
            _ =>
              @json.Json::object(Map([("type", @json.Json::string("string"))]))
          }
          parameters.push(
            @json.Json::object(
              Map([
                ("name", @json.Json::string(pname)),
                ("in", @json.Json::string("path")),
                ("required", @json.Json::boolean(true)),
                ("schema", fallback_schema),
              ]),
            ),
          )
        }
      }
      if ep.url_params_schema is Some(doc) {
        ignore(
          extract_parameters_from_doc(
            doc, "query", components_schemas, parameters,
          ),
        )
      }
      if ep.headers_schema is Some(doc) {
        ignore(
          extract_parameters_from_doc(
            doc, "header", components_schemas, parameters,
          ),
        )
      }
      op_obj["parameters"] = @json.Json::array(parameters)

      // Request body
      if ep.has_payload && !ep.payload_specs.is_empty() {
        let content_obj : Map[String, @json.Json] = Map([])
        for pspec in ep.payload_specs {
          if pspec.encoding.content_type() is Some(ct) {
            let schema_json = register_schema_doc(
              pspec.json_schema,
              pspec.identifier,
              components_schemas,
            )
            content_obj[ct] = @json.Json::object(Map([("schema", schema_json)]))
          }
        }
        let rb_obj : Map[String, @json.Json] = Map([
          ("required", @json.Json::boolean(true)),
          ("content", @json.Json::object(content_obj)),
        ])
        if ep.payload_specs[0].description is Some(d) {
          rb_obj["description"] = @json.Json::string(d)
        }
        op_obj["requestBody"] = @json.Json::object(rb_obj)
      }

      // Responses (success + api/group/middleware/endpoint errors)
      let responses : Map[String, @json.Json] = Map([])
      for sspec in ep.success_specs {
        add_response_spec_to_map(sspec, responses, components_schemas)
      }
      for espec in api.error_specs() {
        add_response_spec_to_map(espec, responses, components_schemas)
      }
      for espec in group.error_specs() {
        add_response_spec_to_map(espec, responses, components_schemas)
      }
      for mw in effective_mws {
        for espec in mw.error_specs() {
          add_response_spec_to_map(espec, responses, components_schemas)
        }
      }
      for espec in ep.error_specs {
        add_response_spec_to_map(espec, responses, components_schemas)
      }
      if (ep.has_path || ep.has_url_params || ep.has_headers || ep.has_payload) &&
        !responses.contains("400") {
        let decode_spec = ErasedResponseSpec::from_api_schema(
          HttpApiSchema::as_json(HttpApiDecodeError::schema(), status=400),
          status=400,
          description="Bad Request",
        )
        add_response_spec_to_map(decode_spec, responses, components_schemas)
      }
      op_obj["responses"] = @json.Json::object(responses)

      // Security requirements (AND across stacked middlewares, OR within one
      // middleware; optional middleware adds `{}` alternative; omit empty `[]`).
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
      if !req_maps.is_empty() {
        let op_security : Array[@json.Json] = []
        for req_obj in req_maps {
          op_security.push(@json.Json::object(req_obj))
        }
        op_obj["security"] = @json.Json::array(op_security)
      }

      let tpl = path_to_openapi_template(ep.path)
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
