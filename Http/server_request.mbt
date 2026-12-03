/// - **Overlay**: raii-async — Incoming HTTP server request, HttpApp type, and guarded app runner (Effect HttpServerRequest).

///|
/// An incoming HTTP request (Effect HttpServerRequest).
///
/// - url is the path and query the handler should look at; a mounted app
///   sees it without the mount prefix. original_url is what the client sent.
/// - params holds the path parameters extracted by HttpRouter.
pub struct HttpServerRequest {
  http_method : HttpMethod
  url : String
  original_url : String
  headers : Headers
  remote_address : String?
  params : Map[String, String]
  priv body : BodyCell
  /// Set by the live server: upgrades the connection the request came on.
  priv upgrader : HttpUpgrader?
  /// W3C baggage installed by `HttpMiddleware::baggage` (Effect
  /// `HttpTraceContext.CurrentBaggage`).
  priv baggage_val : Map[String, BaggageEntry]
  /// Pre-response handlers of this request, shared by its copies (Effect
  /// `RequestState.preResponseHandler`).
  priv pre_response : Array[PreResponseHandler]
}

///|
/// Result of an HTTP handler.
pub type HttpServerOutcome = @Concurrent.Outcome[
  HttpServerResponse,
  HttpServerError,
]

///|
/// An HTTP application: an async function from request to response outcome
/// (Effect HttpApp / HttpEffect).
pub type HttpApp = async (HttpServerRequest) -> HttpServerOutcome

///|
/// Build a request, e.g. to call a handler directly in a test.
pub fn HttpServerRequest::make(
  http_method : HttpMethod,
  url : String,
  headers~ : Headers = Headers::empty(),
  body~ : HttpBody = Empty,
  remote_address? : String,
) -> HttpServerRequest {
  let headers = match (body.content_type(), headers.has("content-type")) {
    (Some(ct), false) => headers.set("content-type", ct)
    _ => headers
  }
  {
    http_method,
    url,
    original_url: url,
    headers,
    remote_address,
    params: Map([]),
    body: BodyCell::from_body(body),
    upgrader: None,
    baggage_val: Map([]),
    pre_response: [],
  }
}

///|
/// The server-side view of a client request: path and query become url, the
/// authority becomes the Host header.
pub fn HttpServerRequest::from_client_request(
  request : HttpClientRequest,
  remote_address? : String,
) -> HttpServerRequest raise UrlError {
  let relative = Url::from_string("http://localhost/")
  let url = request.to_url(base=relative)
  let headers = if request.headers.has("host") ||
    !(request.url.has_prefix("http://") || request.url.has_prefix("https://")) {
    request.headers
  } else {
    request.headers.set("host", url.host())
  }
  let target = url.pathname + url.search
  {
    http_method: request.http_method,
    url: target,
    original_url: target,
    headers,
    remote_address,
    params: Map([]),
    body: BodyCell::from_body(request.body),
    upgrader: None,
    baggage_val: Map([]),
    pre_response: [],
  }
}

///|
/// Register `handler` to transform the response sent for this request,
/// whichever response that is: the app's, one rendered from its failure, or
/// one a middleware returned without running the app (Effect
/// `HttpEffect.appendPreResponseHandler`). Handlers run in registration
/// order, once, when the live server, `HttpEffect::to_handled` or
/// `HttpRouter::to_client` sends the response. Copies of the request share
/// the handlers.
pub fn HttpServerRequest::append_pre_response_handler(
  self : HttpServerRequest,
  handler : PreResponseHandler,
) -> Unit {
  self.pre_response.push(handler)
}

///|
/// Run and remove the handlers registered with `append_pre_response_handler`
/// on `response`. The first failing handler stops the chain and its outcome is
/// returned; the handlers are removed before they run, so a recovery cannot
/// run them twice. Server adapters call this right before sending.
pub async fn HttpServerRequest::run_pre_response_handlers(
  self : HttpServerRequest,
  response : HttpServerResponse,
) -> HttpServerOutcome noraise {
  if self.pre_response.is_empty() {
    return Success(response)
  }
  let handlers = self.pre_response.copy()
  self.pre_response.clear()
  let mut current = response
  for handler in handlers {
    match
      guarded("HttpServerRequest::pre_response_handler", () => {
        handler(self, current)
      }) {
      Success(next) => current = next
      other => return other
    }
  }
  Success(current)
}

///|
/// Turn this request into a client request (for proxying), optionally against
/// another origin such as "http://upstream:8080". Hop-by-hop headers and Host
/// are dropped.
pub fn HttpServerRequest::to_client_request(
  self : HttpServerRequest,
  origin~ : String = "",
) -> HttpClientRequest {
  let content_type = self.headers
    .get("content-type")
    .unwrap_or("application/octet-stream")
  let headers = self.headers.remove_many([
    "host", "connection", "content-length", "transfer-encoding", "content-type",
  ])
  HttpClientRequest::make(self.http_method, origin + self.url, headers~).set_body(
    self.body.to_body(content_type),
  )
}

///|
/// Copy of the request with some fields replaced (the body is shared).
pub fn HttpServerRequest::modify(
  self : HttpServerRequest,
  url? : String,
  headers? : Headers,
  remote_address? : String,
  params? : Map[String, String],
) -> HttpServerRequest {
  {
    ..self,
    url: url.unwrap_or(self.url),
    headers: headers.unwrap_or(self.headers),
    remote_address: match remote_address {
      Some(a) => Some(a)
      None => self.remote_address
    },
    params: params.unwrap_or(self.params),
  }
}

///|
/// The W3C baggage of this request (Effect `HttpTraceContext.CurrentBaggage`):
/// empty unless `HttpMiddleware::baggage` (or `with_baggage`) installed it.
/// Baggage is untrusted caller input; validate it before using it for
/// authorization.
pub fn HttpServerRequest::baggage(
  self : HttpServerRequest,
) -> Map[String, BaggageEntry] {
  self.baggage_val
}

///|
/// Copy of the request carrying `baggage` as its current baggage (the body is
/// shared).
pub fn HttpServerRequest::with_baggage(
  self : HttpServerRequest,
  baggage : Map[String, BaggageEntry],
) -> HttpServerRequest {
  { ..self, baggage_val: baggage, }
}

///|
/// Path of url, without query and fragment.
pub fn HttpServerRequest::path(self : HttpServerRequest) -> String {
  split_path(self.url).0
}

///|
/// Query parameters of url.
#alias(search_params)
pub fn HttpServerRequest::url_params(self : HttpServerRequest) -> UrlParams {
  UrlParams::from_string(split_path(self.url).1)
}

///|
/// Query parameters of a URL (Effect searchParamsFromURL).
pub fn HttpServerRequest::search_params_from_url(url : Url) -> UrlParams {
  url.url_params()
}

///|
/// Path parameter extracted by the router ("*" for a wildcard).
pub fn HttpServerRequest::param(
  self : HttpServerRequest,
  name : String,
) -> String? {
  self.params.get(name)
}

///|
/// Cookies of the Cookie request header, name to decoded value.
pub fn HttpServerRequest::cookies(
  self : HttpServerRequest,
) -> Map[String, String] {
  match self.headers.get("cookie") {
    Some(header) => Cookies::parse_header(header)
    None => Map([])
  }
}

///|
/// Absolute URL of the request, built from the Host header (scheme http).
/// None when there is no Host header or it is malformed.
pub fn HttpServerRequest::to_url(self : HttpServerRequest) -> Url? {
  guard self.headers.get("host") is Some(host) else { return None }
  try Url::from_string("http://\{host}\{self.original_url}") catch {
    _ => None
  } noraise {
    url => Some(url)
  }
}

///|
fn HttpServerRequest::parse_error(
  self : HttpServerRequest,
  err : HttpBodyError,
) -> HttpServerError {
  RequestParseError(
    method_=self.http_method,
    url=self.url,
    description=@debug.to_string(err),
    body_too_large=err is TooLarge(_),
  )
}

///|
/// The whole body as bytes (cached, so it can be read again).
#alias(array_buffer)
pub async fn HttpServerRequest::bytes(
  self : HttpServerRequest,
) -> @Concurrent.Outcome[Bytes, HttpServerError] noraise {
  self.body.bytes().map_error(e => self.parse_error(e))
}

///|
/// The whole body decoded as UTF-8 text.
pub async fn HttpServerRequest::text(
  self : HttpServerRequest,
) -> @Concurrent.Outcome[String, HttpServerError] noraise {
  match self.bytes() {
    Success(bytes) =>
      try decode_text(bytes) catch {
        err => Failure(self.parse_error(err))
      } noraise {
        text => Success(text)
      }
    other => other.map(_b => "")
  }
}

///|
/// The whole body parsed as JSON.
pub async fn HttpServerRequest::json(
  self : HttpServerRequest,
) -> @Concurrent.Outcome[Json, HttpServerError] noraise {
  match self.bytes() {
    Success(bytes) =>
      try decode_json(bytes) catch {
        err => Failure(self.parse_error(err))
      } noraise {
        json => Success(json)
      }
    other => other.map(_b => Json::null())
  }
}

///|
/// The whole body parsed as application/x-www-form-urlencoded parameters.
pub async fn HttpServerRequest::url_params_body(
  self : HttpServerRequest,
) -> @Concurrent.Outcome[UrlParams, HttpServerError] noraise {
  self.text().map(UrlParams::from_string)
}

///|
/// The body as a byte stream. A body that was not buffered yet can only be
/// streamed once.
pub fn HttpServerRequest::stream(
  self : HttpServerRequest,
) -> @Stream.Stream[Bytes, HttpServerError] {
  self.body.to_stream().map_error(e => self.parse_error(e))
}

///|
/// Parse the JSON request body and decode it with `schema`
/// (Effect HttpServerRequest.schemaBodyJson).
pub async fn[A] HttpServerRequest::schema_body_json(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  match self.json() {
    Success(json) =>
      match schema.decode_result(json, errors~, on_excess_property~) {
        Ok(val) => Success(val)
        Err(issue) =>
          Failure(
            RequestParseError(
              method_=self.http_method,
              url=self.url,
              description=issue.format(),
              body_too_large=false,
            ),
          )
      }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Parse the `application/x-www-form-urlencoded` request body and decode it
/// with `schema` (Effect HttpServerRequest.schemaBodyUrlParams).
pub async fn[A] HttpServerRequest::schema_body_url_params(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  match self.url_params_body() {
    Success(params) =>
      match
        schema.decode_result(
          url_params_to_json(params),
          errors~,
          on_excess_property~,
        ) {
        Ok(val) => Success(val)
        Err(issue) =>
          Failure(
            RequestParseError(
              method_=self.http_method,
              url=self.url,
              description=issue.format(),
              body_too_large=false,
            ),
          )
      }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Decode the request headers with `schema`
/// (Effect HttpServerRequest.schemaHeaders).
pub fn[A] HttpServerRequest::schema_headers(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpServerError {
  match
    schema.decode_result(
      headers_to_json(self.headers),
      errors~,
      on_excess_property~,
    ) {
    Ok(val) => val
    Err(issue) =>
      raise RequestParseError(
        method_=self.http_method,
        url=self.url,
        description=issue.format(),
        body_too_large=false,
      )
  }
}

///|
/// Decode the request cookies with `schema`
/// (Effect HttpServerRequest.schemaCookies).
pub fn[A] HttpServerRequest::schema_cookies(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpServerError {
  match
    schema.decode_result(
      string_map_to_json(self.cookies()),
      errors~,
      on_excess_property~,
    ) {
    Ok(val) => val
    Err(issue) =>
      raise RequestParseError(
        method_=self.http_method,
        url=self.url,
        description=issue.format(),
        body_too_large=false,
      )
  }
}

///|
/// Decode the URL query parameters with `schema`
/// (Effect HttpServerRequest.schemaSearchParams).
pub fn[A] HttpServerRequest::schema_search_params(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpServerError {
  match
    schema.decode_result(
      url_params_to_json(self.url_params()),
      errors~,
      on_excess_property~,
    ) {
    Ok(val) => val
    Err(issue) =>
      raise RequestParseError(
        method_=self.http_method,
        url=self.url,
        description=issue.format(),
        body_too_large=false,
      )
  }
}

///|
/// Stream parsed `multipart/form-data` parts from this request's body
/// (Effect HttpServerRequest.multipartStream).
pub fn HttpServerRequest::multipart(
  self : HttpServerRequest,
  limits? : MultipartLimits,
) -> @Stream.Stream[Part, MultipartError] {
  Multipart::stream(self.headers, self.body.to_stream(), limits?)
}

///|
/// Parse and persist this request's `multipart/form-data` body onto `fs` inside
/// `scope` (Effect HttpServerRequest.multipart).
pub async fn HttpServerRequest::multipart_persisted(
  self : HttpServerRequest,
  fs : @Platform.FileSystem,
  scope : @Async.AsyncScope,
  limits? : MultipartLimits,
  path_service? : @Platform.Path,
  directory? : String,
) -> @Concurrent.Outcome[Persisted, MultipartError] noraise {
  Multipart::to_persisted(
    self.multipart(limits?),
    fs,
    scope,
    path_service?,
    directory?,
  )
}

///|
fn HttpServerRequest::is_multipart(self : HttpServerRequest) -> Bool {
  match self.headers.get("content-type") {
    Some(ct) => ct.to_lower().contains("multipart/")
    None => false
  }
}

///|
fn HttpServerRequest::multipart_error_to_server_error(
  self : HttpServerRequest,
  err : MultipartError,
) -> HttpServerError {
  let MultipartError(reason~, ..) = err
  let too_large = match reason {
    FileTooLarge | FieldTooLarge | BodyTooLarge | TooManyParts => true
    InternalError | Parse => false
  }
  RequestParseError(
    method_=self.http_method,
    url=self.url,
    description=Show::to_string(err),
    body_too_large=too_large,
  )
}

///|
/// Persist this request's `multipart/form-data` body onto `fs` inside `scope`
/// and decode the resulting persisted record with `schema`
/// (Effect `HttpServerRequest.schemaBodyMultipart`).
pub async fn[A] HttpServerRequest::schema_body_multipart(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  fs : @Platform.FileSystem,
  scope : @Async.AsyncScope,
  limits? : MultipartLimits,
  path_service? : @Platform.Path,
  directory? : String,
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  match
    self.multipart_persisted(fs, scope, limits?, path_service?, directory?) {
    Success(persisted) =>
      match
        Multipart::schema_persisted(
          schema,
          persisted,
          errors~,
          on_excess_property~,
        ) {
        Ok(val) => Success(val)
        Err(issue) =>
          Failure(
            RequestParseError(
              method_=self.http_method,
              url=self.url,
              description=issue.format(),
              body_too_large=false,
            ),
          )
      }
    Failure(err) => Failure(self.multipart_error_to_server_error(err))
    FailureWithCleanup(err, c) =>
      FailureWithCleanup(self.multipart_error_to_server_error(err), c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Decode a form request body with `schema`, handling both `multipart/form-data`
/// (persisting onto `fs` inside `scope`, defaulting to an in-memory filesystem
/// and a scoped temporary lifetime when omitted) and
/// `application/x-www-form-urlencoded` (Effect `HttpServerRequest.schemaBodyForm`).
pub async fn[A] HttpServerRequest::schema_body_form(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  fs? : @Platform.FileSystem,
  scope? : @Async.AsyncScope,
  limits? : MultipartLimits,
  path_service? : @Platform.Path,
  directory? : String,
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  if !self.is_multipart() {
    return self.schema_body_url_params(schema, errors~, on_excess_property~)
  }
  let target_fs = fs.unwrap_or(@Platform.FileSystem::memory())
  match scope {
    Some(s) =>
      self.schema_body_multipart(
        schema,
        target_fs,
        s,
        limits?,
        path_service?,
        directory?,
        errors~,
        on_excess_property~,
      )
    None => {
      let (out, _cleanup) = @Async.with_async_scope(Sequential, 5000, s => {
        self.schema_body_multipart(
          schema,
          target_fs,
          s,
          limits?,
          path_service?,
          directory?,
          errors~,
          on_excess_property~,
        )
      })
      out
    }
  }
}

///|
/// Decode a JSON-encoded value stored in a single form `field` with `schema`,
/// supporting both `multipart/form-data` and `application/x-www-form-urlencoded`
/// bodies (Effect `HttpServerRequest.schemaBodyFormJson`).
pub async fn[A] HttpServerRequest::schema_body_form_json(
  self : HttpServerRequest,
  schema : @Schema.Schema[A],
  field : String,
  fs? : @Platform.FileSystem,
  scope? : @Async.AsyncScope,
  limits? : MultipartLimits,
  path_service? : @Platform.Path,
  directory? : String,
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  if self.is_multipart() {
    let target_fs = fs.unwrap_or(@Platform.FileSystem::memory())
    let decode_persisted = async fn(
      s : @Async.AsyncScope,
    ) -> @Concurrent.Outcome[A, HttpServerError] noraise {
      match
        self.multipart_persisted(
          target_fs,
          s,
          limits?,
          path_service?,
          directory?,
        ) {
        Success(persisted) =>
          match
            Multipart::schema_json(
              schema,
              persisted,
              field,
              errors~,
              on_excess_property~,
            ) {
            Ok(val) => Success(val)
            Err(issue) =>
              Failure(
                RequestParseError(
                  method_=self.http_method,
                  url=self.url,
                  description=issue.format(),
                  body_too_large=false,
                ),
              )
          }
        Failure(err) => Failure(self.multipart_error_to_server_error(err))
        FailureWithCleanup(err, c) =>
          FailureWithCleanup(self.multipart_error_to_server_error(err), c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    }
    return match scope {
      Some(s) => decode_persisted(s)
      None => {
        let (out, _cleanup) = @Async.with_async_scope(Sequential, 5000, s => {
          decode_persisted(s)
        })
        out
      }
    }
  }
  match self.url_params_body() {
    Success(params) =>
      match params.get_first(field) {
        None =>
          Failure(
            RequestParseError(
              method_=self.http_method,
              url=self.url,
              description="missing form field '\{field}'",
              body_too_large=false,
            ),
          )
        Some(raw) =>
          match
            schema.decode_json_string_result(raw, errors~, on_excess_property~) {
            Ok(val) => Success(val)
            Err(issue) =>
              Failure(
                RequestParseError(
                  method_=self.http_method,
                  url=self.url,
                  description=issue
                    .at([@Schema.PathSegment::Key(field)])
                    .format(),
                  body_too_large=false,
                ),
              )
          }
      }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
pub impl Show for HttpServerRequest with fn output(self, logger) {
  logger.write_string("\{self.http_method} \{UrlParams::redact_url(self.url)}")
}

///|
/// Run an application on a request with the guarantees every server gives:
/// an error raised by the handler becomes a defect and cancellation becomes
/// an Interrupted outcome.
pub async fn run_app(
  app : HttpApp,
  request : HttpServerRequest,
) -> HttpServerOutcome noraise {
  guarded("HttpApp", () => app(request))
}
