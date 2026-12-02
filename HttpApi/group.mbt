/// - **Overlay**: builder-values — Declarative endpoint groups sharing prefixes, errors, middleware, security, and OpenAPI tag annotations.

///|
/// OpenAPI tag and documentation annotations attached to an `HttpApiGroup`.
#derive(Eq, @debug.Debug)
pub(all) struct GroupAnnotations {
  title : String?
  description : String?
  external_docs_url : String?
  external_docs_description : String?
  exclude : Bool
}

///|
/// Construct default empty `GroupAnnotations`.
pub fn GroupAnnotations::empty() -> GroupAnnotations {
  {
    title: None,
    description: None,
    external_docs_url: None,
    external_docs_description: None,
    exclude: false,
  }
}

///|
/// Logical collection of `HttpApiEndpoint` declarations sharing a common
/// prefix, errors, middlewares, security schemes, and OpenAPI tag
/// (Effect `HttpApiGroup`).
pub struct HttpApiGroup {
  priv identifier : String
  priv top_level : Bool
  priv endpoints : Array[EndpointSpec]
  priv middlewares : Array[HttpApiMiddleware]
  priv security_schemes : Array[HttpApiSecurity]
  priv direct_security_schemes : Array[HttpApiSecurity]
  priv error_specs : Array[ErasedResponseSpec]
  priv error_codecs : Array[ErasedErrorCodec]
  priv parse_options : SlotParseOptions?
  priv annotations : GroupAnnotations
}

///|
/// Create a new empty `HttpApiGroup` with the given identifier.
pub fn HttpApiGroup::make(
  identifier : String,
  top_level~ : Bool = false,
) -> HttpApiGroup {
  {
    identifier,
    top_level,
    endpoints: [],
    middlewares: [],
    security_schemes: [],
    direct_security_schemes: [],
    error_specs: [],
    error_codecs: [],
    parse_options: None,
    annotations: GroupAnnotations::empty(),
  }
}

///|
/// Add a typed `HttpApiEndpoint` to this group.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiGroup::add(
  self : HttpApiGroup,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> HttpApiGroup {
  self.add_spec(endpoint.to_spec())
}

///|
/// Add a pre-erased `EndpointSpec` to this group.
pub fn HttpApiGroup::add_spec(
  self : HttpApiGroup,
  spec : EndpointSpec,
) -> HttpApiGroup {
  let eps = self.endpoints.copy()
  eps.push(spec)
  { ..self, endpoints: eps, }
}

///|
/// Prepend `path_prefix` to every endpoint registered in this group.
pub fn HttpApiGroup::prefix(
  self : HttpApiGroup,
  path_prefix : String,
) -> HttpApiGroup {
  let eps : Array[EndpointSpec] = []
  for ep in self.endpoints {
    eps.push(ep.prefix(path_prefix))
  }
  { ..self, endpoints: eps, }
}

///|
/// Document and register a shared error schema across all endpoints in this group.
pub fn[E] HttpApiGroup::add_error(
  self : HttpApiGroup,
  schema : @Schema.Schema[E],
  status~ : Int32 = 500,
  description? : String,
) -> HttpApiGroup {
  self.add_error_schema(HttpApiSchema::as_json(schema, status~), description?)
}

///|
/// Document and register a shared `HttpApiSchema` error across all endpoints in this group.
pub fn[E] HttpApiGroup::add_error_schema(
  self : HttpApiGroup,
  api_schema : HttpApiSchema[E],
  description? : String,
) -> HttpApiGroup {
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
/// Document a shared standard HTTP error status on this group.
pub fn HttpApiGroup::add_error_status(
  self : HttpApiGroup,
  status : Int32,
  description? : String,
) -> HttpApiGroup {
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
/// Override `SlotParseOptions` for all endpoints in this group.
pub fn HttpApiGroup::with_parse_options(
  self : HttpApiGroup,
  options : SlotParseOptions,
) -> HttpApiGroup {
  { ..self, parse_options: Some(options), }
}

///|
/// Inspect group-level `SlotParseOptions` override, if configured.
pub fn HttpApiGroup::get_parse_options(
  self : HttpApiGroup,
) -> SlotParseOptions? {
  self.parse_options
}

///|
/// Attach an `HttpApiMiddleware` to every endpoint in this group.
pub fn HttpApiGroup::middleware(
  self : HttpApiGroup,
  mw : HttpApiMiddleware,
) -> HttpApiGroup {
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
/// Attach an `HttpApiSecurity` scheme to every endpoint in this group.
pub fn HttpApiGroup::security(
  self : HttpApiGroup,
  scheme : HttpApiSecurity,
) -> HttpApiGroup {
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
/// Attach OpenAPI tag annotations to this group.
pub fn HttpApiGroup::annotate(
  self : HttpApiGroup,
  title? : String,
  description? : String,
  external_docs_url? : String,
  external_docs_description? : String,
  exclude? : Bool,
) -> HttpApiGroup {
  {
    ..self,
    annotations: {
      title: match title {
        Some(_) => title
        None => self.annotations.title
      },
      description: match description {
        Some(_) => description
        None => self.annotations.description
      },
      external_docs_url: match external_docs_url {
        Some(_) => external_docs_url
        None => self.annotations.external_docs_url
      },
      external_docs_description: match external_docs_description {
        Some(_) => external_docs_description
        None => self.annotations.external_docs_description
      },
      exclude: exclude.unwrap_or(self.annotations.exclude),
    },
  }
}

///|
/// Identifier of this group.
pub fn HttpApiGroup::identifier(self : HttpApiGroup) -> String {
  self.identifier
}

///|
/// Whether endpoints in this group are mounted at top level (omitting group
/// prefix from generated OpenAPI `operationId`).
pub fn HttpApiGroup::is_top_level(self : HttpApiGroup) -> Bool {
  self.top_level
}

///|
/// All endpoint specifications registered in this group.
pub fn HttpApiGroup::endpoints(self : HttpApiGroup) -> Array[EndpointSpec] {
  self.endpoints.copy()
}

///|
/// Middlewares attached to this group.
pub fn HttpApiGroup::middlewares(
  self : HttpApiGroup,
) -> Array[HttpApiMiddleware] {
  self.middlewares.copy()
}

///|
/// Security schemes attached to this group.
pub fn HttpApiGroup::security_schemes(
  self : HttpApiGroup,
) -> Array[HttpApiSecurity] {
  self.security_schemes.copy()
}

///|
/// Shared error response specs attached to this group.
pub fn HttpApiGroup::error_specs(
  self : HttpApiGroup,
) -> Array[ErasedResponseSpec] {
  self.error_specs.copy()
}

///|
/// Shared runtime error codecs attached to this group.
pub fn HttpApiGroup::error_codecs(
  self : HttpApiGroup,
) -> Array[ErasedErrorCodec] {
  self.error_codecs.copy()
}

///|
fn HttpApiGroup::direct_security_schemes(
  self : HttpApiGroup,
) -> Array[HttpApiSecurity] {
  self.direct_security_schemes.copy()
}

///|
/// OpenAPI tag annotations attached to this group.
pub fn HttpApiGroup::annotations(self : HttpApiGroup) -> GroupAnnotations {
  self.annotations
}

///|
/// Look up an endpoint specification in this group by name.
pub fn HttpApiGroup::find_endpoint(
  self : HttpApiGroup,
  name : String,
) -> EndpointSpec? {
  for ep in self.endpoints {
    if ep.name == name {
      return Some(ep)
    }
  }
  None
}
