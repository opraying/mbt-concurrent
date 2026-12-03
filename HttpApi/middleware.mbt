/// - **Overlay**: higher-order — Declarative endpoint, group, and API middleware hooks including typed security and Problem Details layers.

///|
/// Type-erased request payload descriptor retained for OpenAPI and reflection.
pub(all) struct ErasedPayloadSpec {
  encoding : BodyEncoding
  json_schema : @Schema.JsonSchemaDocument
  identifier : String?
  description : String?
}

///|
/// Type-erased response (success or error) descriptor retained for OpenAPI and reflection.
pub(all) struct ErasedResponseSpec {
  status : Int32
  encoding : BodyEncoding
  json_schema : @Schema.JsonSchemaDocument
  identifier : String?
  description : String?
  is_no_content : Bool
  headers_json_schema : @Schema.JsonSchemaDocument?
}

///|
/// Build an `ErasedPayloadSpec` from an `HttpApiSchema[A]`.
pub fn[A] ErasedPayloadSpec::from_api_schema(
  api_schema : HttpApiSchema[A],
) -> ErasedPayloadSpec {
  let ann = api_schema.schema().annotations()
  {
    encoding: api_schema.get_payload_encoding(),
    json_schema: api_schema.to_json_schema_document(on_excess_property=Reject),
    identifier: ann.identifier,
    description: match api_schema.description() {
      Some(d) => Some(d)
      None => ann.description
    },
  }
}

///|
/// Build an `ErasedResponseSpec` from an `HttpApiSchema[A]` with an explicit status code.
pub fn[A] ErasedResponseSpec::from_api_schema(
  api_schema : HttpApiSchema[A],
  status~ : Int32,
  description? : String,
) -> ErasedResponseSpec {
  let ann = api_schema.schema().annotations()
  let desc = match description {
    Some(d) => Some(d)
    None =>
      match api_schema.description() {
        Some(d) => Some(d)
        None => ann.description
      }
  }
  let headers_doc = api_schema.headers_json_schema_doc()
  {
    status,
    encoding: api_schema.get_response_encoding(),
    json_schema: api_schema.to_json_schema_document(on_excess_property=Reject),
    identifier: ann.identifier,
    description: desc,
    is_no_content: api_schema.is_no_content(),
    headers_json_schema: headers_doc,
  }
}

///|
/// Type-erased runtime error codec retained on endpoints, groups, and APIs for
/// status-dispatched error encoding and decoding fallbacks.
pub struct ErasedErrorCodec {
  status : Int32
  encoding : BodyEncoding
  priv encode_json_raw : (@json.Json) -> Result[@Http.HttpBody, @Schema.Issue]
  priv decode_bytes_raw : (Bytes, @Http.Headers, SlotParseOptions) -> Result[
    @json.Json,
    HttpApiDecodeError,
  ]
}

///|
/// Build an `ErasedErrorCodec` from an `HttpApiSchema[E]` for runtime dispatch
/// on `status`.
pub fn[E] ErasedErrorCodec::from_api_schema(
  api_schema : HttpApiSchema[E],
  status~ : Int32,
) -> ErasedErrorCodec {
  let inner_schema = api_schema.schema()
  {
    status,
    encoding: api_schema.get_response_encoding(),
    encode_json_raw: j => {
      match inner_schema.decode_result(j) {
        Ok(val) => api_schema.encode_body(val)
        Err(issue) => Err(issue)
      }
    },
    decode_bytes_raw: (bytes, headers, options) => {
      match api_schema.decode_response_parts(bytes, headers, options~) {
        Ok(val) =>
          match inner_schema.encode_result(val) {
            Ok(j) => Ok(j)
            Err(issue) => Err(HttpApiDecodeError::from_issue(Body, issue))
          }
        Err(derr) => Err(derr)
      }
    },
  }
}

///|
/// Encode a JSON error payload using this erased codec.
pub fn ErasedErrorCodec::encode_json(
  self : ErasedErrorCodec,
  value : @json.Json,
) -> Result[@Http.HttpBody, @Schema.Issue] {
  (self.encode_json_raw)(value)
}

///|
/// Decode and validate raw response bytes + headers using this erased codec.
pub fn ErasedErrorCodec::decode_response(
  self : ErasedErrorCodec,
  bytes : Bytes,
  headers : @Http.Headers,
  options~ : SlotParseOptions = SlotParseOptions::default(),
) -> Result[@json.Json, HttpApiDecodeError] {
  (self.decode_bytes_raw)(bytes, headers, options)
}

///|
/// Server handler function taking an incoming request and per-request `@Layer.Context`.
pub type ApiHandler = async (@Http.HttpServerRequest, @Layer.Context) -> @Concurrent.Outcome[
  @Http.HttpServerResponse,
  @Http.HttpServerError,
]

///|
/// Composable middleware attached to an `HttpApiEndpoint`, `HttpApiGroup`, or
/// `HttpApi` (Effect `HttpApiMiddleware`).
///
/// Middleware hooks run around server handlers (with access to `@Layer.Context`),
/// can optionally attach `HttpApiSecurity` schemes for authentication + OpenAPI
/// documentation, and can optionally transform outgoing `HttpApiClient` requests.
pub struct HttpApiMiddleware {
  priv name : String
  priv security_schemes : Array[HttpApiSecurity]
  priv is_optional : Bool
  priv error_specs : Array[ErasedResponseSpec]
  priv server_hook : (ApiHandler) -> ApiHandler
  priv client_hook : ((@Http.HttpClientRequest) -> @Http.HttpClientRequest)?
}

///|
/// Construct a custom `HttpApiMiddleware` wrapping an `ApiHandler`.
pub fn HttpApiMiddleware::make(
  name : String,
  apply : (ApiHandler) -> ApiHandler,
  client? : (@Http.HttpClientRequest) -> @Http.HttpClientRequest,
) -> HttpApiMiddleware {
  {
    name,
    security_schemes: [],
    is_optional: false,
    error_specs: [],
    server_hook: apply,
    client_hook: client,
  }
}

///|
/// Lift a plain `@Http.HttpMiddleware` (such as CORS, logger, or tracer) into
/// an `HttpApiMiddleware`.
pub fn HttpApiMiddleware::from_http(
  name : String,
  middleware : @Http.HttpMiddleware,
) -> HttpApiMiddleware {
  HttpApiMiddleware::make(name, fn(next) {
    async fn(req, ctx) {
      let wrapped = middleware.apply(async fn(r) { next(r, ctx) })
      @Http.run_app(wrapped, req)
    }
  })
}

///|
/// Create a pre-request middleware hook that inspects/modifies `(request, context)`
/// or short-circuits with an `@Http.HttpServerResponse`.
pub fn HttpApiMiddleware::before(
  name : String,
  on_request : async (@Http.HttpServerRequest, @Layer.Context) -> @Concurrent.Outcome[
    (@Http.HttpServerRequest, @Layer.Context),
    @Http.HttpServerResponse,
  ],
) -> HttpApiMiddleware {
  HttpApiMiddleware::make(name, fn(next) {
    async fn(req, ctx) {
      match
        guarded_async("HttpApiMiddleware::before(\{name})", () => {
          on_request(req, ctx)
        }) {
        Success((next_req, next_ctx)) => next(next_req, next_ctx)
        Failure(resp) | FailureWithCleanup(resp, _) => Success(resp)
        Defect(d) =>
          Failure(
            @Http.HttpServerError::InternalError(
              method_=req.http_method,
              url=req.url,
              description=d.message,
            ),
          )
        Interrupted(reason) => Interrupted(reason)
        InterruptedWithCleanup(reason, cleanup) =>
          InterruptedWithCleanup(reason, cleanup)
      }
    }
  })
}

///|
/// Create a post-response middleware hook that transforms the `@Http.HttpServerResponse`.
pub fn HttpApiMiddleware::after(
  name : String,
  on_response : async (@Http.HttpServerRequest, @Http.HttpServerResponse) -> @Http.HttpServerResponse,
) -> HttpApiMiddleware {
  HttpApiMiddleware::make(name, fn(next) {
    async fn(req, ctx) {
      match next(req, ctx) {
        Success(resp) =>
          guarded_async("HttpApiMiddleware::after(\{name})", () => {
            Success(on_response(req, resp))
          })
        other => other
      }
    }
  })
}

///|
/// Create a declarative security middleware backed by one or more
/// `HttpApiSecurity` schemes.
///
/// The first scheme whose `decode_security` extracts a credential is passed to
/// `verify`. Returning `Success(extra_ctx)` merges `extra_ctx` into the request
/// `@Layer.Context` for downstream handlers; returning `Failure(api_err)` responds
/// immediately with `api_err.to_response()`. When no scheme matches and `optional`
/// is `false`, a 401 `Unauthorized` JSON response is returned.
pub fn HttpApiMiddleware::security(
  name : String,
  schemes : ArrayView[HttpApiSecurity],
  verify : async (SecurityCredential, @Http.HttpServerRequest) -> @Concurrent.Outcome[
    @Layer.Context,
    HttpApiError,
  ],
  optional~ : Bool = false,
) -> HttpApiMiddleware {
  let scheme_arr : Array[HttpApiSecurity] = []
  for s in schemes {
    scheme_arr.push(s)
  }
  let unauth_spec = ErasedResponseSpec::from_api_schema(
    HttpApiSchema::as_json(HttpApiError::unauthorized_schema(), status=401),
    status=401,
    description="Unauthorized",
  )
  {
    name,
    security_schemes: scheme_arr,
    is_optional: optional,
    error_specs: [unauth_spec],
    server_hook: fn(next) {
      async fn(req, ctx) {
        let mut extracted : SecurityCredential? = None
        for scheme in scheme_arr {
          if scheme.decode_security(req) is Some(cred) {
            extracted = Some(cred)
            break
          }
        }
        match extracted {
          Some(cred) =>
            match
              guarded_async("HttpApiMiddleware::security(\{name})", () => {
                verify(cred, req)
              }) {
              Success(extra_ctx) => next(req, ctx.merge(extra_ctx))
              Failure(err) | FailureWithCleanup(err, _) =>
                Success(err.to_response())
              Defect(d) =>
                Failure(
                  @Http.HttpServerError::InternalError(
                    method_=req.http_method,
                    url=req.url,
                    description=d.message,
                  ),
                )
              Interrupted(reason) => Interrupted(reason)
              InterruptedWithCleanup(reason, cleanup) =>
                InterruptedWithCleanup(reason, cleanup)
            }
          None =>
            if optional {
              next(req, ctx)
            } else {
              Success(
                HttpApiError::unauthorized(
                  message="missing or invalid credentials for \{name}",
                ).to_response(),
              )
            }
        }
      }
    },
    client_hook: None,
  }
}

///|
/// Ergonomic typed security middleware that authenticates a credential into a
/// value `A` and stores it in the request `@Layer.Context` under `tag`.
pub fn[A] HttpApiMiddleware::security_tag(
  name : String,
  scheme : HttpApiSecurity,
  tag : @Layer.ServiceTag[A],
  verify : async (SecurityCredential, @Http.HttpServerRequest) -> @Concurrent.Outcome[
    A,
    HttpApiError,
  ],
  optional~ : Bool = false,
) -> HttpApiMiddleware {
  HttpApiMiddleware::security(
    name,
    [scheme],
    async fn(cred, req) {
      match verify(cred, req) {
        Success(principal) => Success(@Layer.Context::make(tag, principal))
        Failure(err) => Failure(err)
        FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
    },
    optional~,
  )
}

///|
/// Attach an outgoing client request transformer to this middleware.
pub fn HttpApiMiddleware::with_client(
  self : HttpApiMiddleware,
  on_request : (@Http.HttpClientRequest) -> @Http.HttpClientRequest,
) -> HttpApiMiddleware {
  { ..self, client_hook: Some(on_request), }
}

///|
/// Document an error response schema produced by this middleware in OpenAPI.
pub fn[E] HttpApiMiddleware::with_error(
  self : HttpApiMiddleware,
  status : Int32,
  schema : @Schema.Schema[E],
  description? : String,
) -> HttpApiMiddleware {
  let specs = self.error_specs.copy()
  specs.push(
    ErasedResponseSpec::from_api_schema(
      HttpApiSchema::as_json(schema, status~),
      status~,
      description?,
    ),
  )
  { ..self, error_specs: specs, }
}

///|
/// Whether this middleware declares security schemes (Effect `HttpApiMiddleware.isSecurity`).
pub fn HttpApiMiddleware::is_security(self : HttpApiMiddleware) -> Bool {
  !self.security_schemes.is_empty()
}

///|
/// Whether authentication is optional for this security middleware.
pub fn HttpApiMiddleware::is_optional(self : HttpApiMiddleware) -> Bool {
  self.is_optional
}

///|
/// Name of this middleware.
pub fn HttpApiMiddleware::name(self : HttpApiMiddleware) -> String {
  self.name
}

///|
/// Security schemes declared by this middleware.
pub fn HttpApiMiddleware::schemes(
  self : HttpApiMiddleware,
) -> Array[HttpApiSecurity] {
  self.security_schemes.copy()
}

///|
/// Error response specs declared by this middleware.
pub fn HttpApiMiddleware::error_specs(
  self : HttpApiMiddleware,
) -> Array[ErasedResponseSpec] {
  self.error_specs.copy()
}

///|
/// Apply this middleware's server hook around `handler`.
pub fn HttpApiMiddleware::apply(
  self : HttpApiMiddleware,
  handler : ApiHandler,
) -> ApiHandler {
  (self.server_hook)(handler)
}

///|
/// Apply this middleware's optional client request hook.
pub fn HttpApiMiddleware::apply_client(
  self : HttpApiMiddleware,
  request : @Http.HttpClientRequest,
) -> @Http.HttpClientRequest {
  match self.client_hook {
    Some(f) => f(request)
    None => request
  }
}

///|
/// Compose two middlewares (`self` runs outside `other`).
pub fn HttpApiMiddleware::compose(
  self : HttpApiMiddleware,
  other : HttpApiMiddleware,
) -> HttpApiMiddleware {
  let schemes = self.security_schemes.copy()
  for s in other.security_schemes {
    schemes.push(s)
  }
  let specs = self.error_specs.copy()
  for e in other.error_specs {
    specs.push(e)
  }
  let self_hook = self.server_hook
  let other_hook = other.server_hook
  let self_client = self.client_hook
  let other_client = other.client_hook
  let combined_client : ((@Http.HttpClientRequest) -> @Http.HttpClientRequest)? = match
    (self_client, other_client) {
    (Some(f), Some(g)) => Some(req => g(f(req)))
    (Some(f), None) => Some(f)
    (None, Some(g)) => Some(g)
    (None, None) => None
  }
  {
    name: "\{self.name}+\{other.name}",
    security_schemes: schemes,
    is_optional: self.is_optional && other.is_optional,
    error_specs: specs,
    server_hook: handler => self_hook(other_hook(handler)),
    client_hook: combined_client,
  }
}

///|
/// Service wrapper for customizing how `HttpApiDecodeError` is rendered into
/// an `@Http.HttpServerResponse`.
pub struct SchemaErrorTransform {
  priv render : (HttpApiDecodeError) -> @Http.HttpServerResponse
}

///|
/// Render an `HttpApiDecodeError` using this transform.
pub fn SchemaErrorTransform::apply(
  self : SchemaErrorTransform,
  error : HttpApiDecodeError,
) -> @Http.HttpServerResponse {
  (self.render)(error)
}

///|
let schema_error_transform_service_tag : @Layer.ServiceTag[SchemaErrorTransform] = @Layer.ServiceTag::new(
  "opraying/concurrent/HttpApi/SchemaErrorTransform",
)

///|
/// Service tag for `SchemaErrorTransform`.
pub fn HttpApiMiddleware::schema_error_transform_tag() -> @Layer.ServiceTag[
  SchemaErrorTransform,
] {
  schema_error_transform_service_tag
}

///|
/// Layer providing a custom `HttpApiDecodeError` response renderer
/// (Effect `HttpApiMiddleware.layerSchemaErrorTransform`).
pub fn[E] HttpApiMiddleware::layer_schema_error_transform(
  transform : (HttpApiDecodeError) -> @Http.HttpServerResponse,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(schema_error_transform_service_tag, {
    render: transform,
  })
}

///|
/// Layer rendering schema decode/encode failures as RFC 9457
/// `application/problem+json` responses (Effect `HttpApiMiddleware.layerProblemDetails`).
pub fn[E] HttpApiMiddleware::layer_problem_details() -> @Layer.Layer[E] {
  HttpApiMiddleware::layer_schema_error_transform(err => {
    ProblemDetails::from_decode_error(err).to_response()
  })
}

///|
/// Service wrapper for a client-side request transformer provided via `@Layer.Layer`.
pub struct ClientMiddlewareHook {
  priv transform : (@Http.HttpClientRequest) -> @Http.HttpClientRequest
}

///|
/// Apply this client middleware hook to an outgoing request.
pub fn ClientMiddlewareHook::apply(
  self : ClientMiddlewareHook,
  request : @Http.HttpClientRequest,
) -> @Http.HttpClientRequest {
  (self.transform)(request)
}

///|
let client_middleware_service_tag : @Layer.ServiceTag[ClientMiddlewareHook] = @Layer.ServiceTag::new(
  "opraying/concurrent/HttpApi/ClientMiddlewareHook",
)

///|
/// Service tag for `ClientMiddlewareHook`.
pub fn HttpApiMiddleware::client_middleware_tag() -> @Layer.ServiceTag[
  ClientMiddlewareHook,
] {
  client_middleware_service_tag
}

///|
/// Layer providing a client request middleware hook
/// (Effect `HttpApiMiddleware.layerClient`).
pub fn[E] HttpApiMiddleware::layer_client(
  transform : (@Http.HttpClientRequest) -> @Http.HttpClientRequest,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(client_middleware_service_tag, { transform, })
}

///|
/// Layer providing a client middleware hook that reads `credential()` for each
/// request and encodes it with `security` (Effect
/// `HttpApiMiddleware.layerClientSecurity`), so the client does not repeat
/// the scheme's encoding or the API key's name and location.
///
/// Effect selects the scheme by key from the middleware's declared security
/// map; here the declared `HttpApiSecurity` value is passed directly. See
/// `HttpApiSecurity::encode_security` for cookie handling. To send no
/// credential, or to customise the request further, use `layer_client` with
/// `HttpApiClient::security_encode`.
pub fn[E] HttpApiMiddleware::layer_client_security(
  security : HttpApiSecurity,
  credential : () -> SecurityCredential,
) -> @Layer.Layer[E] {
  HttpApiMiddleware::layer_client(request => {
    security.encode_security(request, credential())
  })
}
