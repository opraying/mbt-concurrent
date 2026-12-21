/// - **Overlay**: builder-values — Strongly-typed declarative HTTP API endpoints with @Schema codecs and metadata erasure.

///|
/// OpenAPI and documentation annotations attached to an `HttpApiEndpoint`.
#derive(Eq, @debug.Debug)
pub(all) struct EndpointAnnotations {
  title : String?
  summary : String?
  description : String?
  deprecated : Bool
  operation_id : String?
  exclude : Bool
}

///|
/// Construct default empty `EndpointAnnotations`.
pub fn EndpointAnnotations::empty() -> EndpointAnnotations {
  {
    title: None,
    summary: None,
    description: None,
    deprecated: false,
    operation_id: None,
    exclude: false,
  }
}

///|
/// Type-erased metadata snapshot of an `HttpApiEndpoint` stored in
/// `HttpApiGroup` and `HttpApi` for reflection, prefix resolution, and OpenAPI generation.
pub struct EndpointSpec {
  name : String
  http_method : @Http.HttpMethod
  path : String
  has_path : Bool
  has_url_params : Bool
  has_headers : Bool
  has_payload : Bool
  path_schema : @Schema.JsonSchemaDocument?
  url_params_schema : @Schema.JsonSchemaDocument?
  headers_schema : @Schema.JsonSchemaDocument?
  payload_specs : Array[ErasedPayloadSpec]
  success_specs : Array[ErasedResponseSpec]
  error_specs : Array[ErasedResponseSpec]
  middlewares : Array[HttpApiMiddleware]
  security_schemes : Array[HttpApiSecurity]
  priv direct_security_schemes : Array[HttpApiSecurity]
  priv parse_options : SlotParseOptions?
  annotations : EndpointAnnotations
}

///|
/// Return a copy of this `EndpointSpec` with `path_prefix` prepended to `path`.
pub fn EndpointSpec::prefix(
  self : EndpointSpec,
  path_prefix : String,
) -> EndpointSpec {
  { ..self, path: join_api_paths(path_prefix, self.path), }
}

///|
/// Strongly-typed declarative HTTP endpoint contract (Effect `HttpApiEndpoint`).
///
/// Type parameters capture the decoded/encoded MoonBit types for:
/// - `Path`: path parameters (e.g. `:id`)
/// - `Query`: URL query parameters
/// - `Headers`: request headers
/// - `Payload`: request body
/// - `Success`: successful response body
/// - `Err`: typed domain error response
pub struct HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
  priv name : String
  priv http_method : @Http.HttpMethod
  priv path : String
  priv has_path : Bool
  priv has_url_params : Bool
  priv has_headers : Bool
  priv has_payload : Bool
  priv path_schema : @Schema.Schema[Path]
  priv url_params_schema : @Schema.Schema[Query]
  priv headers_schema : @Schema.Schema[Headers]
  priv payload_schema : HttpApiSchema[Payload]
  priv success_schema : HttpApiSchema[Success]
  priv error_schema : HttpApiSchema[Err]
  priv error_status_of : (Err) -> Int32
  priv typed_error_codecs : Array[(Int32, HttpApiSchema[Err])]
  priv status_error_codecs : Array[ErasedErrorCodec]
  priv has_custom_error : Bool
  priv erased_error_adapter : ((Int32, @json.Json) -> Err?)?
  priv extract_erased_error_json : ((Err) -> @json.Json?)?
  priv payload_specs : Array[ErasedPayloadSpec]
  priv success_specs : Array[ErasedResponseSpec]
  priv error_specs : Array[ErasedResponseSpec]
  priv middlewares : Array[HttpApiMiddleware]
  priv security_schemes : Array[HttpApiSecurity]
  priv direct_security_schemes : Array[HttpApiSecurity]
  priv parse_options : SlotParseOptions?
  priv annotations : EndpointAnnotations
}

///|
/// Declare a new endpoint with the given identifier, HTTP method, and route path.
pub fn HttpApiEndpoint::make(
  name : String,
  http_method : @Http.HttpMethod,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  let empty_unit = unit_api_schema()
  let empty_body = HttpApiSchema::as_empty(status=204)
  let err_schema = HttpApiSchema::as_json(HttpApiError::schema(), status=500)
  {
    name,
    http_method,
    // Kept as written, like Effect (routing normalizes it).
    path,
    has_path: false,
    has_url_params: false,
    has_headers: false,
    has_payload: false,
    path_schema: empty_unit,
    url_params_schema: empty_unit,
    headers_schema: empty_unit,
    payload_schema: empty_body,
    success_schema: empty_body,
    error_schema: err_schema,
    error_status_of: err => err.status(),
    typed_error_codecs: [],
    status_error_codecs: [],
    has_custom_error: false,
    erased_error_adapter: Some(fn(status, j) {
      match HttpApiError::from_json(j) {
        Some(e) => Some(e)
        None =>
          Some(
            HttpApiError::Custom(
              status~,
              tag=@Http.HttpStatus::reason_phrase(status),
              message=j.stringify(),
              body=Some(j),
            ),
          )
      }
    }),
    extract_erased_error_json: Some(fn(err) {
      match err {
        HttpApiError::Custom(body=Some(j), ..) => Some(j)
        _ => None
      }
    }),
    payload_specs: [],
    success_specs: [ErasedResponseSpec::from_api_schema(empty_body, status=204)],
    error_specs: [],
    middlewares: [],
    security_schemes: [],
    direct_security_schemes: [],
    parse_options: None,
    annotations: EndpointAnnotations::empty(),
  }
}

///|
/// Declare a `GET` endpoint.
pub fn HttpApiEndpoint::get(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Get, path)
}

///|
/// Declare a `POST` endpoint.
pub fn HttpApiEndpoint::post(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Post, path)
}

///|
/// Declare a `PUT` endpoint.
pub fn HttpApiEndpoint::put(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Put, path)
}

///|
/// Declare a `PATCH` endpoint.
pub fn HttpApiEndpoint::patch(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Patch, path)
}

///|
/// Declare a `DELETE` endpoint.
#alias(delete)
pub fn HttpApiEndpoint::del(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Delete, path)
}

///|
/// Declare a `HEAD` endpoint.
pub fn HttpApiEndpoint::head(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Head, path)
}

///|
/// Declare an `OPTIONS` endpoint.
pub fn HttpApiEndpoint::options(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Options, path)
}

///|
/// Declare a `QUERY` endpoint.
pub fn HttpApiEndpoint::query(
  name : String,
  path : String,
) -> HttpApiEndpoint[Unit, Unit, Unit, Unit, Unit, HttpApiError] {
  HttpApiEndpoint::make(name, @Http.HttpMethod::Query, path)
}

///|
/// Set the typed path-parameters schema for this endpoint. Aborts when
/// `schema` is a closed struct that lacks a `:param` of the path, which
/// would otherwise never be decoded (Effect asserts this when the endpoint is
/// declared); `prefix` checks again.
pub fn[Path, Query, Headers, Payload, Success, Err, NewPath] HttpApiEndpoint::set_path(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  schema : @Schema.Schema[NewPath],
) -> HttpApiEndpoint[NewPath, Query, Headers, Payload, Success, Err] {
  assert_path_params(
    self.name,
    self.http_method,
    self.path,
    schema.to_json_schema_document(on_excess_property=Reject),
  )
  {
    name: self.name,
    http_method: self.http_method,
    path: self.path,
    has_path: true,
    has_url_params: self.has_url_params,
    has_headers: self.has_headers,
    has_payload: self.has_payload,
    path_schema: schema,
    url_params_schema: self.url_params_schema,
    headers_schema: self.headers_schema,
    payload_schema: self.payload_schema,
    success_schema: self.success_schema,
    error_schema: self.error_schema,
    error_status_of: self.error_status_of,
    typed_error_codecs: self.typed_error_codecs.copy(),
    status_error_codecs: self.status_error_codecs.copy(),
    has_custom_error: self.has_custom_error,
    erased_error_adapter: self.erased_error_adapter,
    extract_erased_error_json: self.extract_erased_error_json,
    payload_specs: self.payload_specs.copy(),
    success_specs: self.success_specs.copy(),
    error_specs: self.error_specs.copy(),
    middlewares: self.middlewares.copy(),
    security_schemes: self.security_schemes.copy(),
    direct_security_schemes: self.direct_security_schemes.copy(),
    parse_options: self.parse_options,
    annotations: self.annotations,
  }
}

///|
/// Set the typed URL query-parameters schema for this endpoint.
#alias(set_query)
pub fn[Path, Query, Headers, Payload, Success, Err, NewQuery] HttpApiEndpoint::set_url_params(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  schema : @Schema.Schema[NewQuery],
) -> HttpApiEndpoint[Path, NewQuery, Headers, Payload, Success, Err] {
  {
    name: self.name,
    http_method: self.http_method,
    path: self.path,
    has_path: self.has_path,
    has_url_params: true,
    has_headers: self.has_headers,
    has_payload: self.has_payload,
    path_schema: self.path_schema,
    url_params_schema: schema,
    headers_schema: self.headers_schema,
    payload_schema: self.payload_schema,
    success_schema: self.success_schema,
    error_schema: self.error_schema,
    error_status_of: self.error_status_of,
    typed_error_codecs: self.typed_error_codecs.copy(),
    status_error_codecs: self.status_error_codecs.copy(),
    has_custom_error: self.has_custom_error,
    erased_error_adapter: self.erased_error_adapter,
    extract_erased_error_json: self.extract_erased_error_json,
    payload_specs: self.payload_specs.copy(),
    success_specs: self.success_specs.copy(),
    error_specs: self.error_specs.copy(),
    middlewares: self.middlewares.copy(),
    security_schemes: self.security_schemes.copy(),
    direct_security_schemes: self.direct_security_schemes.copy(),
    parse_options: self.parse_options,
    annotations: self.annotations,
  }
}

///|
/// Set the typed request-headers schema for this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err, NewHeaders] HttpApiEndpoint::set_headers(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  schema : @Schema.Schema[NewHeaders],
) -> HttpApiEndpoint[Path, Query, NewHeaders, Payload, Success, Err] {
  {
    name: self.name,
    http_method: self.http_method,
    path: self.path,
    has_path: self.has_path,
    has_url_params: self.has_url_params,
    has_headers: true,
    has_payload: self.has_payload,
    path_schema: self.path_schema,
    url_params_schema: self.url_params_schema,
    headers_schema: schema,
    payload_schema: self.payload_schema,
    success_schema: self.success_schema,
    error_schema: self.error_schema,
    error_status_of: self.error_status_of,
    typed_error_codecs: self.typed_error_codecs.copy(),
    status_error_codecs: self.status_error_codecs.copy(),
    has_custom_error: self.has_custom_error,
    erased_error_adapter: self.erased_error_adapter,
    extract_erased_error_json: self.extract_erased_error_json,
    payload_specs: self.payload_specs.copy(),
    success_specs: self.success_specs.copy(),
    error_specs: self.error_specs.copy(),
    middlewares: self.middlewares.copy(),
    security_schemes: self.security_schemes.copy(),
    direct_security_schemes: self.direct_security_schemes.copy(),
    parse_options: self.parse_options,
    annotations: self.annotations,
  }
}

///|
/// Set the JSON request payload schema for this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err, NewPayload] HttpApiEndpoint::set_payload(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  schema : @Schema.Schema[NewPayload],
  content_type~ : String = "application/json",
) -> HttpApiEndpoint[Path, Query, Headers, NewPayload, Success, Err] {
  self.set_payload_schema(HttpApiSchema::as_json(schema, content_type~))
}

///|
/// Set the request payload using an `HttpApiSchema` (JSON, Text, Bytes, Multipart, or FormUrlEncoded).
pub fn[Path, Query, Headers, Payload, Success, Err, NewPayload] HttpApiEndpoint::set_payload_schema(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  api_schema : HttpApiSchema[NewPayload],
) -> HttpApiEndpoint[Path, Query, Headers, NewPayload, Success, Err] {
  {
    name: self.name,
    http_method: self.http_method,
    path: self.path,
    has_path: self.has_path,
    has_url_params: self.has_url_params,
    has_headers: self.has_headers,
    has_payload: true,
    path_schema: self.path_schema,
    url_params_schema: self.url_params_schema,
    headers_schema: self.headers_schema,
    payload_schema: api_schema,
    success_schema: self.success_schema,
    error_schema: self.error_schema,
    error_status_of: self.error_status_of,
    typed_error_codecs: self.typed_error_codecs.copy(),
    status_error_codecs: self.status_error_codecs.copy(),
    has_custom_error: self.has_custom_error,
    erased_error_adapter: self.erased_error_adapter,
    extract_erased_error_json: self.extract_erased_error_json,
    payload_specs: [ErasedPayloadSpec::from_api_schema(api_schema)],
    success_specs: self.success_specs.copy(),
    error_specs: self.error_specs.copy(),
    middlewares: self.middlewares.copy(),
    security_schemes: self.security_schemes.copy(),
    direct_security_schemes: self.direct_security_schemes.copy(),
    parse_options: self.parse_options,
    annotations: self.annotations,
  }
}

///|
/// Set the JSON success response schema and HTTP status code (defaults to 200).
pub fn[Path, Query, Headers, Payload, Success, Err, NewSuccess] HttpApiEndpoint::add_success(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  schema : @Schema.Schema[NewSuccess],
  status~ : Int32 = 200,
  content_type~ : String = "application/json",
  description? : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, NewSuccess, Err] {
  self.add_success_schema(
    HttpApiSchema::as_json(schema, content_type~, status~),
    description?,
  )
}

///|
/// Set the success response using an `HttpApiSchema` (JSON, Text, Bytes, Empty, Stream, etc.).
pub fn[Path, Query, Headers, Payload, Success, Err, NewSuccess] HttpApiEndpoint::add_success_schema(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  api_schema : HttpApiSchema[NewSuccess],
  description? : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, NewSuccess, Err] {
  let code = api_schema.get_status_success()
  let spec = ErasedResponseSpec::from_api_schema(
    api_schema,
    status=code,
    description?,
  )
  {
    name: self.name,
    http_method: self.http_method,
    path: self.path,
    has_path: self.has_path,
    has_url_params: self.has_url_params,
    has_headers: self.has_headers,
    has_payload: self.has_payload,
    path_schema: self.path_schema,
    url_params_schema: self.url_params_schema,
    headers_schema: self.headers_schema,
    payload_schema: self.payload_schema,
    success_schema: api_schema,
    error_schema: self.error_schema,
    error_status_of: self.error_status_of,
    typed_error_codecs: self.typed_error_codecs.copy(),
    status_error_codecs: self.status_error_codecs.copy(),
    has_custom_error: self.has_custom_error,
    erased_error_adapter: self.erased_error_adapter,
    extract_erased_error_json: self.extract_erased_error_json,
    payload_specs: self.payload_specs.copy(),
    success_specs: [spec],
    error_specs: self.error_specs.copy(),
    middlewares: self.middlewares.copy(),
    security_schemes: self.security_schemes.copy(),
    direct_security_schemes: self.direct_security_schemes.copy(),
    parse_options: self.parse_options,
    annotations: self.annotations,
  }
}

///|
/// Set a typed error response schema and HTTP status code (defaults to 500).
/// Provide `status_of` when `NewErr` maps multiple variants to distinct HTTP
/// status codes (e.g. 404 vs 409). Prior status error codecs are preserved in
/// `status_error_codecs` for runtime status dispatch.
pub fn[Path, Query, Headers, Payload, Success, Err, NewErr] HttpApiEndpoint::add_error(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  schema : @Schema.Schema[NewErr],
  status~ : Int32 = 500,
  status_of? : (NewErr) -> Int32,
  description? : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, NewErr] {
  self.add_error_schema(
    HttpApiSchema::as_json(schema, status~),
    status_of?,
    description?,
  )
}

///|
/// Set a typed error response using an `HttpApiSchema`, preserving any prior
/// per-status error codecs for runtime fallback dispatch.
pub fn[Path, Query, Headers, Payload, Success, Err, NewErr] HttpApiEndpoint::add_error_schema(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  api_schema : HttpApiSchema[NewErr],
  status_of? : (NewErr) -> Int32,
  description? : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, NewErr] {
  let code = api_schema.get_status_error()
  let resolver = match status_of {
    Some(f) => f
    None => _e => code
  }
  let errs = self.error_specs.copy()
  errs.push(
    ErasedResponseSpec::from_api_schema(api_schema, status=code, description?),
  )
  let status_codecs = self.status_error_codecs.copy()
  status_codecs.push(ErasedErrorCodec::from_api_schema(api_schema, status=code))
  {
    name: self.name,
    http_method: self.http_method,
    path: self.path,
    has_path: self.has_path,
    has_url_params: self.has_url_params,
    has_headers: self.has_headers,
    has_payload: self.has_payload,
    path_schema: self.path_schema,
    url_params_schema: self.url_params_schema,
    headers_schema: self.headers_schema,
    payload_schema: self.payload_schema,
    success_schema: self.success_schema,
    error_schema: api_schema,
    error_status_of: resolver,
    typed_error_codecs: [(code, api_schema)],
    status_error_codecs: status_codecs,
    has_custom_error: true,
    erased_error_adapter: None,
    extract_erased_error_json: None,
    payload_specs: self.payload_specs.copy(),
    success_specs: self.success_specs.copy(),
    error_specs: errs,
    middlewares: self.middlewares.copy(),
    security_schemes: self.security_schemes.copy(),
    direct_security_schemes: self.direct_security_schemes.copy(),
    parse_options: self.parse_options,
    annotations: self.annotations,
  }
}

///|
/// Register an additional per-status error schema sharing the endpoint's
/// existing `Err` type so server encoding and client decoding dispatch by HTTP
/// status code without overwriting previously registered status schemas.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::add_error_for_status(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  schema : @Schema.Schema[Err],
  status~ : Int32 = 500,
  status_of? : (Err) -> Int32,
  description? : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
  self.add_error_schema_for_status(
    HttpApiSchema::as_json(schema, status~),
    status_of?,
    description?,
  )
}

///|
/// Register an additional per-status `HttpApiSchema[Err]` (e.g. text, problem,
/// JSON, or `with_typed_headers`) without overwriting existing status codecs.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::add_error_schema_for_status(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  api_schema : HttpApiSchema[Err],
  status_of? : (Err) -> Int32,
  description? : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
  let code = api_schema.get_status_error()
  let resolver = match status_of {
    Some(f) => f
    None => self.error_status_of
  }
  let typed_codecs = self.typed_error_codecs.copy()
  typed_codecs.push((code, api_schema))
  let status_codecs = self.status_error_codecs.copy()
  status_codecs.push(ErasedErrorCodec::from_api_schema(api_schema, status=code))
  let errs = self.error_specs.copy()
  errs.push(
    ErasedResponseSpec::from_api_schema(api_schema, status=code, description?),
  )
  {
    ..self,
    error_status_of: resolver,
    typed_error_codecs: typed_codecs,
    status_error_codecs: status_codecs,
    has_custom_error: true,
    error_specs: errs,
  }
}

///|
/// Document an additional HTTP error status code on this endpoint without
/// changing its `Err` type parameter (useful when `Err` is `HttpApiError` or a
/// multi-variant error enum).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::add_error_status(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  status : Int32,
  description? : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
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
  let status_codecs = self.status_error_codecs.copy()
  status_codecs.push(ErasedErrorCodec::from_api_schema(api_schema, status~))
  { ..self, error_specs: errs, status_error_codecs: status_codecs, }
}

///|
/// Override `SlotParseOptions` (`errors`, `on_excess_property`) specifically
/// for this endpoint (taking precedence over group and API parse options).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::with_parse_options(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  options : SlotParseOptions,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
  { ..self, parse_options: Some(options), }
}

///|
/// Inspect endpoint-specific `SlotParseOptions` override, if configured.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::get_parse_options(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> SlotParseOptions? {
  self.parse_options
}

///|
/// Attach OpenAPI metadata annotations to this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::annotate(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  title? : String,
  summary? : String,
  description? : String,
  deprecated? : Bool,
  operation_id? : String,
  exclude? : Bool,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
  {
    ..self,
    annotations: {
      title: match title {
        Some(_) => title
        None => self.annotations.title
      },
      summary: match summary {
        Some(_) => summary
        None => self.annotations.summary
      },
      description: match description {
        Some(_) => description
        None => self.annotations.description
      },
      deprecated: deprecated.unwrap_or(self.annotations.deprecated),
      operation_id: match operation_id {
        Some(_) => operation_id
        None => self.annotations.operation_id
      },
      exclude: exclude.unwrap_or(self.annotations.exclude),
    },
  }
}

///|
/// Prepend a URL path prefix to this endpoint. Aborts when the prefix adds a
/// `:param` the endpoint's closed path schema lacks (see `set_path`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::prefix(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path_prefix : String,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
  let path = join_api_paths(path_prefix, self.path)
  if self.has_path {
    assert_path_params(
      self.name,
      self.http_method,
      path,
      self.path_schema.to_json_schema_document(on_excess_property=Reject),
    )
  }
  { ..self, path, }
}

///|
/// Attach an `HttpApiMiddleware` to this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::middleware(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  mw : HttpApiMiddleware,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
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
/// Attach an `HttpApiSecurity` scheme to this endpoint (for OpenAPI
/// documentation, and optionally enforcing verification via `verify`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::security(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  scheme : HttpApiSecurity,
  verify? : async (SecurityCredential, @Http.HttpServerRequest) -> @Concurrent.Outcome[
    @Layer.Context,
    HttpApiError,
  ],
  optional~ : Bool = false,
) -> HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err] {
  match verify {
    Some(v) =>
      self.middleware(
        HttpApiMiddleware::security(scheme.name(), [scheme], v, optional~),
      )
    None => {
      let schemes = self.security_schemes.copy()
      schemes.push(scheme)
      let direct = self.direct_security_schemes.copy()
      direct.push(scheme)
      let errs = self.error_specs.copy()
      errs.push(
        ErasedResponseSpec::from_api_schema(
          HttpApiSchema::as_json(
            HttpApiError::unauthorized_schema(),
            status=401,
          ),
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
  }
}

///|
/// Endpoint identifier name.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::name(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> String {
  self.name
}

///|
/// HTTP method of this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::http_method(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> @Http.HttpMethod {
  self.http_method
}

///|
/// Route path pattern of this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::path(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> String {
  self.path
}

///|
/// OpenAPI annotations on this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::annotations(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> EndpointAnnotations {
  self.annotations
}

///|
/// Middlewares attached directly to this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::middlewares(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> Array[HttpApiMiddleware] {
  self.middlewares.copy()
}

///|
/// Security schemes attached to this endpoint.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::security_schemes(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> Array[HttpApiSecurity] {
  self.security_schemes.copy()
}

///|
/// Payload schema descriptors declared on this endpoint (Effect `getPayloadSchemas`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::get_payload_schemas(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> Array[ErasedPayloadSpec] {
  self.payload_specs.copy()
}

///|
/// Success response schema descriptors declared on this endpoint (Effect `getSuccessSchemas`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::get_success_schemas(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> Array[ErasedResponseSpec] {
  self.success_specs.copy()
}

///|
/// Configured SSE keep-alive interval on this endpoint's success schema, if any.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::success_sse_keep_alive(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> @Concurrent.Duration? {
  self.success_schema.sse_keep_alive()
}

///|
/// Error response schema descriptors declared on this endpoint (Effect `getErrorSchemas`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::get_error_schemas(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> Array[ErasedResponseSpec] {
  self.error_specs.copy()
}

///|
/// Erase type parameters into an `EndpointSpec` suitable for storage in
/// `HttpApiGroup` and OpenAPI generation.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::to_spec(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> EndpointSpec {
  {
    name: self.name,
    http_method: self.http_method,
    path: self.path,
    has_path: self.has_path,
    has_url_params: self.has_url_params,
    has_headers: self.has_headers,
    has_payload: self.has_payload,
    path_schema: if self.has_path {
      Some(self.path_schema.to_json_schema_document(on_excess_property=Reject))
    } else {
      None
    },
    url_params_schema: if self.has_url_params {
      Some(
        self.url_params_schema.to_json_schema_document(
          on_excess_property=Reject,
        ),
      )
    } else {
      None
    },
    headers_schema: if self.has_headers {
      Some(
        self.headers_schema.to_json_schema_document(on_excess_property=Reject),
      )
    } else {
      None
    },
    payload_specs: self.payload_specs.copy(),
    success_specs: self.success_specs.copy(),
    error_specs: self.error_specs.copy(),
    middlewares: self.middlewares.copy(),
    security_schemes: self.security_schemes.copy(),
    direct_security_schemes: self.direct_security_schemes.copy(),
    parse_options: self.parse_options,
    annotations: self.annotations,
  }
}

///|
fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::decode_path_params(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  params : Map[String, String],
  options : SlotParseOptions,
) -> Result[Path, HttpApiDecodeError] {
  let obj_json = string_map_to_json(params)
  match
    self.path_schema.decode_result(
      obj_json,
      errors=options.errors,
      on_excess_property=options.on_excess_property,
    ) {
    Ok(v) => Ok(v)
    Err(obj_issue) => {
      if params.length() == 1 {
        let mut only_val : String? = None
        for _, v in params {
          only_val = Some(v)
        }
        if only_val is Some(raw) {
          if self.path_schema.decode_result(
              @json.Json::string(raw),
              errors=options.errors,
            )
            is Ok(v) {
            return Ok(v)
          }
        }
      }
      Err(HttpApiDecodeError::from_issue(Path, obj_issue))
    }
  }
}

///|
fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::decode_query_params(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  params : @Http.UrlParams,
  options : SlotParseOptions,
) -> Result[Query, HttpApiDecodeError] {
  match
    self.url_params_schema.decode_result(
      url_params_to_json(params),
      errors=options.errors,
      on_excess_property=options.on_excess_property,
    ) {
    Ok(v) => Ok(v)
    Err(issue) => Err(HttpApiDecodeError::from_issue(Query, issue))
  }
}

///|
fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::decode_request_headers(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  headers : @Http.Headers,
  options : SlotParseOptions,
) -> Result[Headers, HttpApiDecodeError] {
  match
    self.headers_schema.decode_result(
      headers_to_json(headers),
      errors=options.errors,
      on_excess_property=options.on_excess_property,
    ) {
    Ok(v) => Ok(v)
    Err(issue) => Err(HttpApiDecodeError::from_issue(Headers, issue))
  }
}

///|
fn[A] encode_schema_to_response(
  api_schema : HttpApiSchema[A],
  status : Int32,
  value : A,
) -> Result[@Http.HttpServerResponse, HttpApiDecodeError] {
  let body = match api_schema.encode_body(value) {
    Ok(b) => b
    Err(issue) => return Err(HttpApiDecodeError::from_issue(Body, issue))
  }
  let extra_headers = match api_schema.encode_response_headers(value) {
    Ok(h) => h
    Err(issue) =>
      return Err(HttpApiDecodeError::from_issue(ResponseHeaders, issue))
  }
  let mut resp = @Http.HttpServerResponse::empty(status~).set_body(body)
  let pairs = extra_headers.to_array()
  if !pairs.is_empty() {
    resp = resp.set_headers(pairs[:])
  }
  Ok(resp)
}

///|
fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::encode_error_response(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  err : Err,
  fallback_codecs~ : ArrayView[ErasedErrorCodec] = [],
) -> Result[@Http.HttpServerResponse, HttpApiDecodeError] {
  let code = (self.error_status_of)(err)
  // 1. Dispatch to matching typed per-status codec (most recently registered wins)
  let mut i = self.typed_error_codecs.length() - 1
  while i >= 0 {
    let (st, codec) = self.typed_error_codecs[i]
    if st == code {
      match encode_schema_to_response(codec, code, err) {
        Ok(resp) => return Ok(resp)
        Err(derr) => if derr.location is ResponseHeaders { return Err(derr) }
      }
    }
    i -= 1
  }
  // 2. When using default error slot (e.g. HttpApiError), try matching endpoint/group/API status codecs
  if !self.has_custom_error {
    let payload_json_opt : @json.Json? = match self.extract_erased_error_json {
      Some(extract) =>
        match extract(err) {
          Some(j) => Some(j)
          None =>
            match self.error_schema.schema().encode_result(err) {
              Ok(j) => Some(j)
              Err(_) => None
            }
        }
      None =>
        match self.error_schema.schema().encode_result(err) {
          Ok(j) => Some(j)
          Err(_) => None
        }
    }
    if payload_json_opt is Some(payload_json) {
      let mut j = self.status_error_codecs.length() - 1
      while j >= 0 {
        let codec = self.status_error_codecs[j]
        if codec.status == code {
          if codec.encode_json(payload_json) is Ok(body) {
            return Ok(
              @Http.HttpServerResponse::empty(status=code).set_body(body),
            )
          }
        }
        j -= 1
      }
      let mut k = fallback_codecs.length() - 1
      while k >= 0 {
        let codec = fallback_codecs[k]
        if codec.status == code {
          if codec.encode_json(payload_json) is Ok(body) {
            return Ok(
              @Http.HttpServerResponse::empty(status=code).set_body(body),
            )
          }
        }
        k -= 1
      }
    }
  }
  // 3. Fall back to endpoint's primary error_schema
  encode_schema_to_response(self.error_schema, code, err)
}

///|
fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::encode_success_response(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  value : Success,
) -> Result[@Http.HttpServerResponse, HttpApiDecodeError] {
  let code = self.success_schema.get_status_success()
  encode_schema_to_response(self.success_schema, code, value)
}

///|
/// Decode an incoming `@Http.HttpServerRequest` body as a typed `@Stream.Stream`
/// according to this endpoint's payload encoding (`StreamNdjson`, `StreamUint8Array`,
/// `StreamSse`, or buffered fallback).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::decode_payload_stream(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  request : @Http.HttpServerRequest,
  options~ : SlotParseOptions = SlotParseOptions::default(),
) -> @Stream.Stream[Payload, HttpApiDecodeError] {
  self.decode_payload_stream_tracked(request, options, { val: false, })
}

///|
/// Map a body read failure to a payload decode error, recording in `too_large`
/// whether it came from the server's `max_body_size`.
fn body_decode_error(
  err : @Http.HttpServerError,
  too_large : Ref[Bool],
) -> HttpApiDecodeError {
  if err is RequestParseError(body_too_large=true, ..) {
    too_large.val = true
  }
  HttpApiDecodeError::new(Payload, err.message())
}

///|
/// `decode_payload_stream`, setting `too_large` once the body fails because it
/// grew past the server's `max_body_size` (so the route can answer 413).
fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::decode_payload_stream_tracked(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  request : @Http.HttpServerRequest,
  options : SlotParseOptions,
  too_large : Ref[Bool],
) -> @Stream.Stream[Payload, HttpApiDecodeError] {
  let pschema = self.payload_schema
  let ct = request.headers.get("content-type")
  match pschema.get_payload_encoding() {
    StreamNdjson(_) => {
      let item_schema = pschema.schema()
      let json_stream = request
        .stream()
        .map_error(e => body_decode_error(e, too_large))
        .decode_utf8(on_invalid=msg => HttpApiDecodeError::new(Payload, msg))
        .ndjson_decode(on_invalid=msg => HttpApiDecodeError::new(Payload, msg))
      @Stream.Stream::from_pull((scope, group) => {
        let up = json_stream.to_pull(scope, group)
        @Stream.Pull::new(() => {
          match up.next() {
            Emit(items) => {
              let out : Array[Payload] = []
              for j in items {
                match
                  item_schema.decode_result(
                    j,
                    errors=options.errors,
                    on_excess_property=options.on_excess_property,
                  ) {
                  Ok(val) => out.push(val)
                  Err(issue) =>
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(
                        HttpApiDecodeError::from_issue(Payload, issue),
                      ),
                    )
                }
              }
              @Stream.PullStep::Emit(out)
            }
            End => @Stream.PullStep::End
            Halt(cause) => @Stream.PullStep::Halt(cause)
          }
        })
      })
    }
    StreamUint8Array(_) =>
      @Stream.Stream::from_pull((scope, group) => {
        let up = request
          .stream()
          .map_error(e => body_decode_error(e, too_large))
          .to_pull(scope, group)
        @Stream.Pull::new(() => {
          match up.next() {
            Emit(chunks) => {
              let out : Array[Payload] = []
              for chunk in chunks {
                match
                  pschema.decode_body_with_options(
                    chunk,
                    content_type?=ct,
                    options~,
                  ) {
                  Ok(val) => out.push(val)
                  Err(issue) =>
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(
                        HttpApiDecodeError::from_issue(Payload, issue),
                      ),
                    )
                }
              }
              @Stream.PullStep::Emit(out)
            }
            End => @Stream.PullStep::End
            Halt(cause) => @Stream.PullStep::Halt(cause)
          }
        })
      })
    _ =>
      @Stream.Stream::from_pull((_scope, _group) => {
        let emitted : Ref[Bool] = { val: false, }
        @Stream.Pull::new(() => {
          if emitted.val {
            return @Stream.PullStep::End
          }
          emitted.val = true
          match request.bytes() {
            Success(raw) =>
              match
                pschema.decode_body_with_options(
                  raw,
                  content_type?=ct,
                  options~,
                ) {
                Ok(val) => @Stream.PullStep::Emit([val])
                Err(issue) =>
                  @Stream.PullStep::Halt(
                    @Concurrent.Cause::fail(
                      HttpApiDecodeError::from_issue(Payload, issue),
                    ),
                  )
              }
            Failure(err) | FailureWithCleanup(err, _) =>
              @Stream.PullStep::Halt(
                @Concurrent.Cause::fail(body_decode_error(err, too_large)),
              )
            Defect(d) => @Stream.PullStep::Halt(@Concurrent.Cause::die(d))
            Interrupted(r) | InterruptedWithCleanup(r, _) =>
              @Stream.PullStep::Halt(@Concurrent.Cause::interrupt(r))
          }
        })
      })
  }
}
