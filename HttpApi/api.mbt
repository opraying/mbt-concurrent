/// - **Overlay**: builder-values — Top-level declarative HttpApi specification combining groups, shared errors, middlewares, and OpenAPI metadata.

///|
/// OpenAPI 3.1 `info.license` descriptor.
#derive(Eq, @debug.Debug)
pub(all) struct OpenApiLicense {
  name : String
  url : String?
}

///|
/// OpenAPI 3.1 `servers` entry.
#derive(Eq, @debug.Debug)
pub(all) struct OpenApiServer {
  url : String
  description : String?
}

///|
/// OpenAPI and documentation metadata attached to an `HttpApi`.
#derive(Eq)
pub(all) struct ApiAnnotations {
  title : String?
  version : String?
  summary : String?
  description : String?
  license : OpenApiLicense?
  servers : Array[OpenApiServer]
  additional_schemas : Map[String, @json.Json]
}

///|
/// Construct empty `ApiAnnotations`.
pub fn ApiAnnotations::empty() -> ApiAnnotations {
  {
    title: None,
    version: None,
    summary: None,
    description: None,
    license: None,
    servers: [],
    additional_schemas: Map([]),
  }
}

///|
/// Schema parsing options applied to request/response validation slots
/// (Effect `HttpApi.SlotParseOptions`).
#derive(Eq, @debug.Debug)
pub(all) struct SlotParseOptions {
  errors : @Schema.Errors
  on_excess_property : @Schema.OnExcessProperty
}

///|
/// Default `SlotParseOptions` (`All` errors, `Ignore` excess properties).
pub fn SlotParseOptions::default() -> SlotParseOptions {
  {
    errors: @Schema.Errors::All,
    on_excess_property: @Schema.OnExcessProperty::Ignore,
  }
}

///|
/// Sensitive header and query parameter names collected for redaction
/// (Effect `HttpApi.EndpointRedactedNames`).
#derive(Eq, @debug.Debug)
pub(all) struct EndpointRedactedNames {
  headers : Array[String]
  params : Array[String]
}

///|
/// Top-level declarative HTTP API specification composed of `HttpApiGroup`s,
/// shared errors, middlewares, security schemes, and OpenAPI metadata
/// (Effect `HttpApi`).
pub struct HttpApi {
  priv identifier : String
  priv groups : Array[HttpApiGroup]
  priv middlewares : Array[HttpApiMiddleware]
  priv security_schemes : Array[HttpApiSecurity]
  priv direct_security_schemes : Array[HttpApiSecurity]
  priv error_specs : Array[ErasedResponseSpec]
  priv error_codecs : Array[ErasedErrorCodec]
  priv annotations : ApiAnnotations
  priv parse_options : SlotParseOptions
}

///|
/// Create a new empty `HttpApi` with the given identifier.
pub fn HttpApi::make(identifier : String) -> HttpApi {
  {
    identifier,
    groups: [],
    middlewares: [],
    security_schemes: [],
    direct_security_schemes: [],
    error_specs: [],
    error_codecs: [],
    annotations: ApiAnnotations::empty(),
    parse_options: SlotParseOptions::default(),
  }
}

///|
/// Add an `HttpApiGroup` to this API.
pub fn HttpApi::add(self : HttpApi, group : HttpApiGroup) -> HttpApi {
  let groups = self.groups.copy()
  groups.push(group)
  { ..self, groups, }
}

///|
/// Merge all groups, middlewares, security schemes, and error specs from
/// `other` into this API.
pub fn HttpApi::add_http_api(self : HttpApi, other : HttpApi) -> HttpApi {
  let groups = self.groups.copy()
  for g in other.groups {
    groups.push(g)
  }
  let mws = self.middlewares.copy()
  for m in other.middlewares {
    mws.push(m)
  }
  let schemes = self.security_schemes.copy()
  for s in other.security_schemes {
    schemes.push(s)
  }
  let direct = self.direct_security_schemes.copy()
  for s in other.direct_security_schemes {
    direct.push(s)
  }
  let errs = self.error_specs.copy()
  for e in other.error_specs {
    errs.push(e)
  }
  let codecs = self.error_codecs.copy()
  for c in other.error_codecs {
    codecs.push(c)
  }
  {
    ..self,
    groups,
    middlewares: mws,
    security_schemes: schemes,
    direct_security_schemes: direct,
    error_specs: errs,
    error_codecs: codecs,
  }
}

///|
/// Prepend `path_prefix` to every endpoint in every group of this API.
pub fn HttpApi::prefix(self : HttpApi, path_prefix : String) -> HttpApi {
  let groups : Array[HttpApiGroup] = []
  for g in self.groups {
    groups.push(g.prefix(path_prefix))
  }
  { ..self, groups, }
}

///|
/// Document and register a shared error schema across all endpoints in this API.
pub fn[E] HttpApi::add_error(
  self : HttpApi,
  schema : @Schema.Schema[E],
  status~ : Int32 = 500,
  description? : String,
) -> HttpApi {
  self.add_error_schema(HttpApiSchema::as_json(schema, status~), description?)
}

///|
/// Document and register a shared `HttpApiSchema` error across all endpoints in this API.
pub fn[E] HttpApi::add_error_schema(
  self : HttpApi,
  api_schema : HttpApiSchema[E],
  description? : String,
) -> HttpApi {
  let code = api_schema.get_status_error()
  let errs = self.error_specs.copy()
  errs.push(
    ErasedResponseSpec::from_api_schema(api_schema, status=code, description?),
  )
  let codecs = self.error_codecs.copy()
  codecs.push(ErasedErrorCodec::from_api_schema(api_schema, status=code))
  { ..self, error_specs: errs, error_codecs: codecs, }
}

///|
/// Document a shared standard HTTP error status across this API.
pub fn HttpApi::add_error_status(
  self : HttpApi,
  status : Int32,
  description? : String,
) -> HttpApi {
  let errs = self.error_specs.copy()
  let schema = HttpApiError::status_schema(status, name?=description)
  let api_schema = HttpApiSchema::as_json(schema, status~)
  errs.push(
    ErasedResponseSpec::from_api_schema(
      api_schema,
      status~,
      description=description.unwrap_or(@Http.HttpStatus::reason_phrase(status)),
    ),
  )
  let codecs = self.error_codecs.copy()
  codecs.push(ErasedErrorCodec::from_api_schema(api_schema, status~))
  { ..self, error_specs: errs, error_codecs: codecs, }
}

///|
/// Attach an API-wide `HttpApiMiddleware`.
pub fn HttpApi::middleware(self : HttpApi, mw : HttpApiMiddleware) -> HttpApi {
  let mws = self.middlewares.copy()
  mws.push(mw)
  let schemes = self.security_schemes.copy()
  for s in mw.schemes() {
    schemes.push(s)
  }
  let errs = self.error_specs.copy()
  for e in mw.error_specs() {
    errs.push(e)
  }
  { ..self, middlewares: mws, security_schemes: schemes, error_specs: errs, }
}

///|
/// Attach an API-wide `HttpApiSecurity` scheme.
pub fn HttpApi::security(self : HttpApi, scheme : HttpApiSecurity) -> HttpApi {
  let schemes = self.security_schemes.copy()
  schemes.push(scheme)
  let direct = self.direct_security_schemes.copy()
  direct.push(scheme)
  let errs = self.error_specs.copy()
  errs.push(
    ErasedResponseSpec::from_api_schema(
      HttpApiSchema::as_json(HttpApiError::unauthorized_schema(), status=401),
      status=401,
      description="Unauthorized",
    ),
  )
  {
    ..self,
    security_schemes: schemes,
    direct_security_schemes: direct,
    error_specs: errs,
  }
}

///|
/// Attach OpenAPI document annotations to this API.
pub fn HttpApi::annotate(
  self : HttpApi,
  title? : String,
  version? : String,
  summary? : String,
  description? : String,
  license? : OpenApiLicense,
  servers? : ArrayView[OpenApiServer],
) -> HttpApi {
  let next_servers = match servers {
    Some(view) => {
      let arr : Array[OpenApiServer] = []
      for s in view {
        arr.push(s)
      }
      arr
    }
    None => self.annotations.servers.copy()
  }
  {
    ..self,
    annotations: {
      title: match title {
        Some(_) => title
        None => self.annotations.title
      },
      version: match version {
        Some(_) => version
        None => self.annotations.version
      },
      summary: match summary {
        Some(_) => summary
        None => self.annotations.summary
      },
      description: match description {
        Some(_) => description
        None => self.annotations.description
      },
      license: match license {
        Some(_) => license
        None => self.annotations.license
      },
      servers: next_servers,
      additional_schemas: self.annotations.additional_schemas.copy(),
    },
  }
}

///|
/// Attach a pre-built `ApiAnnotations` record (such as from `OpenApi::annotations`).
pub fn HttpApi::annotate_all(
  self : HttpApi,
  annotations : ApiAnnotations,
) -> HttpApi {
  let servers = if annotations.servers.is_empty() {
    self.annotations.servers.copy()
  } else {
    annotations.servers.copy()
  }
  let extra = self.annotations.additional_schemas.copy()
  for k, v in annotations.additional_schemas {
    extra[k] = v
  }
  {
    ..self,
    annotations: {
      title: match annotations.title {
        Some(_) => annotations.title
        None => self.annotations.title
      },
      version: match annotations.version {
        Some(_) => annotations.version
        None => self.annotations.version
      },
      summary: match annotations.summary {
        Some(_) => annotations.summary
        None => self.annotations.summary
      },
      description: match annotations.description {
        Some(_) => annotations.description
        None => self.annotations.description
      },
      license: match annotations.license {
        Some(_) => annotations.license
        None => self.annotations.license
      },
      servers,
      additional_schemas: extra,
    },
  }
}

///|
/// Register an extra named component schema on this API for OpenAPI export.
pub fn[A] HttpApi::add_schema(
  self : HttpApi,
  name : String,
  schema : @Schema.Schema[A],
) -> HttpApi {
  let extra = self.annotations.additional_schemas.copy()
  extra[name] = schema.to_json_schema(on_excess_property=Reject)
  { ..self, annotations: { ..self.annotations, additional_schemas: extra, }, }
}

///|
/// Configure schema decode options for request validation slots.
pub fn HttpApi::with_parse_options(
  self : HttpApi,
  options : SlotParseOptions,
) -> HttpApi {
  { ..self, parse_options: options, }
}

///|
/// Inspect the configured slot parse options (Effect `HttpApi.getSlotParseOptions`).
pub fn HttpApi::get_slot_parse_options(self : HttpApi) -> SlotParseOptions {
  self.parse_options
}

///|
/// Walk every group and endpoint in this API in declaration order, providing
/// the effective middleware stack (API -> Group -> Endpoint) to `on_endpoint`
/// (Effect `HttpApi.reflect`).
pub fn HttpApi::reflect(
  self : HttpApi,
  on_group? : (HttpApiGroup) -> Unit,
  on_endpoint? : (HttpApiGroup, EndpointSpec, Array[HttpApiMiddleware]) -> Unit,
) -> Unit {
  for group in self.groups {
    if on_group is Some(fg) {
      fg(group)
    }
    for ep in group.endpoints() {
      if on_endpoint is Some(fe) {
        let mws : Array[HttpApiMiddleware] = []
        for m in self.middlewares {
          mws.push(m)
        }
        for m in group.middlewares() {
          mws.push(m)
        }
        for m in ep.middlewares {
          mws.push(m)
        }
        fe(group, ep, mws)
      }
    }
  }
}

///|
/// Collect sensitive header and query parameter names to redact for a specific
/// endpoint (Effect `HttpApi.getEndpointRedactedNames`).
pub fn HttpApi::get_endpoint_redacted_names(
  self : HttpApi,
  group_id : String,
  endpoint_name : String,
) -> EndpointRedactedNames {
  let headers : Array[String] = []
  let params : Array[String] = []
  let seen_h : Map[String, Bool] = Map([])
  let seen_p : Map[String, Bool] = Map([])
  let record_scheme = fn(s : HttpApiSecurity) {
    for h in s.redacted_header_names() {
      if !seen_h.contains(h) {
        seen_h[h] = true
        headers.push(h)
      }
    }
    for p in s.redacted_query_names() {
      if !seen_p.contains(p) {
        seen_p[p] = true
        params.push(p)
      }
    }
  }
  for s in self.security_schemes {
    record_scheme(s)
  }
  if self.find_group(group_id) is Some(g) {
    for s in g.security_schemes() {
      record_scheme(s)
    }
    if g.find_endpoint(endpoint_name) is Some(ep) {
      for s in ep.security_schemes {
        record_scheme(s)
      }
    }
  }
  { headers, params, }
}

///|
/// Collect sensitive query parameter names to redact for an endpoint
/// (Effect `HttpApi.getEndpointRedactedParams`).
pub fn HttpApi::get_endpoint_redacted_params(
  self : HttpApi,
  group_id : String,
  endpoint_name : String,
) -> Array[String] {
  self.get_endpoint_redacted_names(group_id, endpoint_name).params
}

///|
/// Identifier of this API.
pub fn HttpApi::identifier(self : HttpApi) -> String {
  self.identifier
}

///|
/// All groups registered in this API.
pub fn HttpApi::groups(self : HttpApi) -> Array[HttpApiGroup] {
  self.groups.copy()
}

///|
/// API-level middlewares.
pub fn HttpApi::middlewares(self : HttpApi) -> Array[HttpApiMiddleware] {
  self.middlewares.copy()
}

///|
/// API-level security schemes.
pub fn HttpApi::security_schemes(self : HttpApi) -> Array[HttpApiSecurity] {
  self.security_schemes.copy()
}

///|
/// API-level shared error response specs.
pub fn HttpApi::error_specs(self : HttpApi) -> Array[ErasedResponseSpec] {
  self.error_specs.copy()
}

///|
/// API-level runtime error codecs.
pub fn HttpApi::error_codecs(self : HttpApi) -> Array[ErasedErrorCodec] {
  self.error_codecs.copy()
}

///|
fn HttpApi::direct_security_schemes(self : HttpApi) -> Array[HttpApiSecurity] {
  self.direct_security_schemes.copy()
}

///|
/// API-level OpenAPI annotations.
pub fn HttpApi::annotations(self : HttpApi) -> ApiAnnotations {
  self.annotations
}

///|
/// Look up a group by identifier.
pub fn HttpApi::find_group(
  self : HttpApi,
  identifier : String,
) -> HttpApiGroup? {
  for g in self.groups {
    if g.identifier() == identifier {
      return Some(g)
    }
  }
  None
}

///|
/// Resolve an endpoint spec (including any group/API prefixes and middlewares)
/// by endpoint name and optional group identifier.
fn HttpApi::resolve_endpoint_meta(
  self : HttpApi,
  endpoint_name : String,
  group_id : String?,
) -> (HttpApiGroup, EndpointSpec)? {
  match group_id {
    Some(gid) =>
      match self.find_group(gid) {
        Some(g) =>
          match g.find_endpoint(endpoint_name) {
            Some(ep) => Some((g, ep))
            None => None
          }
        None => None
      }
    None => {
      for g in self.groups {
        if g.find_endpoint(endpoint_name) is Some(ep) {
          return Some((g, ep))
        }
      }
      None
    }
  }
}

///|
let http_api_service_tag : @Layer.ServiceTag[HttpApi] = @Layer.ServiceTag::new(
  "opraying/concurrent/HttpApi/HttpApi",
)

///|
/// Service tag under which an `HttpApi` can be provided in `@Layer.Context`.
pub fn HttpApi::tag() -> @Layer.ServiceTag[HttpApi] {
  http_api_service_tag
}
