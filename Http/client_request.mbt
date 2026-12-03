/// - **Overlay**: builder-values — Immutable HTTP client request builder (Effect HttpClientRequest).

///|
/// An immutable HTTP client request (Effect HttpClientRequest). Builders
/// return a new request.
pub struct HttpClientRequest {
  http_method : HttpMethod
  url : String
  url_params : UrlParams
  hash : String?
  headers : Headers
  body : HttpBody
  /// The declared path of an endpoint request and that path with its params
  /// filled in (Effect's internal `ClientPath`), see `url_template`.
  priv template : (String, String)?
}

///|
/// A GET request with an empty URL, to be completed with the builders.
pub fn HttpClientRequest::empty() -> HttpClientRequest {
  {
    http_method: Get,
    url: "",
    url_params: UrlParams::empty(),
    hash: None,
    headers: Headers::empty(),
    body: Empty,
    template: None,
  }
}

///|
/// Mark this request as the request of an endpoint declared as `template`
/// (e.g. `/users/:id`), whose filled-in path is `path` (e.g. `/users/1`).
/// `HttpApiClient` sets it; `HttpClient::with_tracer_propagation` names the
/// span after it and records it as `url.template`.
pub fn HttpClientRequest::with_url_template(
  self : HttpClientRequest,
  template : String,
  path~ : String,
) -> HttpClientRequest {
  { ..self, template: Some((template, path)), }
}

///|
/// Drop the endpoint template (a redirect hop is a new request).
pub fn HttpClientRequest::without_url_template(
  self : HttpClientRequest,
) -> HttpClientRequest {
  { ..self, template: None, }
}

///|
/// The declared endpoint path of this request, while its URL (without query
/// and fragment) still ends with the path the endpoint built: a base URL
/// prefix keeps it, a path rewrite drops it (Effect's internal `urlTemplate`).
pub fn HttpClientRequest::url_template(self : HttpClientRequest) -> String? {
  guard self.template is Some((template, path)) else { return None }
  let mut head = self.url[:]
  if head.find("#") is Some(i) {
    head = head.exact_view(end=i)
  }
  if head.find("?") is Some(i) {
    head = head.exact_view(end=i)
  }
  if head.has_suffix(path) {
    Some(template)
  } else {
    None
  }
}

///|
/// Build a request. accept sets the Accept header, accept_json sets it to
/// application/json, body also sets Content-Type / Content-Length.
#alias(make_with)
pub fn HttpClientRequest::make(
  http_method : HttpMethod,
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  hash? : String,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
) -> HttpClientRequest {
  let mut out : HttpClientRequest = {
    ..HttpClientRequest::empty(),
    http_method,
    url,
    hash,
  }
  if headers is Some(h) {
    out = { ..out, headers: h, }
  }
  if url_params is Some(p) {
    out = { ..out, url_params: p, }
  }
  if body is Some(b) {
    out = out.set_body(b)
  }
  if accept is Some(a) {
    out = out.accept(a)
  }
  if accept_json {
    out = out.accept_json()
  }
  out
}

///|
/// GET request.
pub fn HttpClientRequest::get(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  accept? : String,
  accept_json~ : Bool = false,
) -> HttpClientRequest {
  HttpClientRequest::make(
    Get,
    url,
    headers?,
    url_params?,
    accept?,
    accept_json~,
  )
}

///|
/// HEAD request.
pub fn HttpClientRequest::head(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
) -> HttpClientRequest {
  HttpClientRequest::make(Head, url, headers?, url_params?)
}

///|
/// OPTIONS request.
pub fn HttpClientRequest::options(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
) -> HttpClientRequest {
  HttpClientRequest::make(Options, url, headers?, url_params?)
}

///|
/// TRACE request.
pub fn HttpClientRequest::trace(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
) -> HttpClientRequest {
  HttpClientRequest::make(Trace, url, headers?, url_params?)
}

///|
/// POST request.
pub fn HttpClientRequest::post(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
) -> HttpClientRequest {
  HttpClientRequest::make(
    Post,
    url,
    headers?,
    url_params?,
    body?,
    accept?,
    accept_json~,
  )
}

///|
/// PUT request.
pub fn HttpClientRequest::put(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
) -> HttpClientRequest {
  HttpClientRequest::make(
    Put,
    url,
    headers?,
    url_params?,
    body?,
    accept?,
    accept_json~,
  )
}

///|
/// PATCH request.
pub fn HttpClientRequest::patch(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
) -> HttpClientRequest {
  HttpClientRequest::make(
    Patch,
    url,
    headers?,
    url_params?,
    body?,
    accept?,
    accept_json~,
  )
}

///|
/// DELETE request.
#alias(delete)
pub fn HttpClientRequest::del(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
) -> HttpClientRequest {
  HttpClientRequest::make(
    Delete,
    url,
    headers?,
    url_params?,
    body?,
    accept?,
    accept_json~,
  )
}

///|
/// QUERY request (safe request with a body).
pub fn HttpClientRequest::query(
  url : String,
  headers? : Headers,
  url_params? : UrlParams,
  body? : HttpBody,
  accept? : String,
  accept_json~ : Bool = false,
) -> HttpClientRequest {
  HttpClientRequest::make(
    Query,
    url,
    headers?,
    url_params?,
    body?,
    accept?,
    accept_json~,
  )
}

///|
/// Replace any subset of the request fields. Unlike set_body, body is stored
/// as is, without touching the content headers.
pub fn HttpClientRequest::modify(
  self : HttpClientRequest,
  http_method? : HttpMethod,
  url? : String,
  url_params? : UrlParams,
  hash? : String?,
  headers? : Headers,
  body? : HttpBody,
) -> HttpClientRequest {
  {
    http_method: http_method.unwrap_or(self.http_method),
    url: url.unwrap_or(self.url),
    url_params: url_params.unwrap_or(self.url_params),
    hash: hash.unwrap_or(self.hash),
    headers: headers.unwrap_or(self.headers),
    body: body.unwrap_or(self.body),
    template: self.template,
  }
}

///|
/// Replace the method.
pub fn HttpClientRequest::set_method(
  self : HttpClientRequest,
  http_method : HttpMethod,
) -> HttpClientRequest {
  { ..self, http_method, }
}

///|
/// Set one header, replacing an existing value.
pub fn HttpClientRequest::set_header(
  self : HttpClientRequest,
  key : String,
  value : String,
) -> HttpClientRequest {
  { ..self, headers: self.headers.set(key, value), }
}

///|
/// Append to a header, joining with ", " when it already exists.
pub fn HttpClientRequest::append_header(
  self : HttpClientRequest,
  key : String,
  value : String,
) -> HttpClientRequest {
  { ..self, headers: self.headers.append(key, value), }
}

///|
/// Set several headers, replacing existing values.
pub fn HttpClientRequest::set_headers(
  self : HttpClientRequest,
  input : ArrayView[(String, String)],
) -> HttpClientRequest {
  { ..self, headers: self.headers.set_all(input), }
}

///|
/// Rewrite the headers with f.
pub fn HttpClientRequest::update_headers(
  self : HttpClientRequest,
  f : (Headers) -> Headers,
) -> HttpClientRequest {
  { ..self, headers: f(self.headers), }
}

///|
/// Remove one header.
pub fn HttpClientRequest::remove_header(
  self : HttpClientRequest,
  key : String,
) -> HttpClientRequest {
  { ..self, headers: self.headers.remove(key), }
}

///|
/// Set Authorization: Basic base64(username:password).
pub fn HttpClientRequest::basic_auth(
  self : HttpClientRequest,
  username : String,
  password : String,
) -> HttpClientRequest {
  let token = @base64.encode(@utf8.encode("\{username}:\{password}"))
  self.set_header("authorization", "Basic \{token}")
}

///|
/// Set Authorization: Bearer token.
pub fn HttpClientRequest::bearer_token(
  self : HttpClientRequest,
  token : String,
) -> HttpClientRequest {
  self.set_header("authorization", "Bearer \{token}")
}

///|
/// Set the Accept header.
pub fn HttpClientRequest::accept(
  self : HttpClientRequest,
  media_type : String,
) -> HttpClientRequest {
  self.set_header("accept", media_type)
}

///|
/// Set Accept: application/json.
pub fn HttpClientRequest::accept_json(
  self : HttpClientRequest,
) -> HttpClientRequest {
  self.accept("application/json")
}

///|
/// Replace the URL (query parameters and fragment are kept).
pub fn HttpClientRequest::set_url(
  self : HttpClientRequest,
  url : String,
) -> HttpClientRequest {
  { ..self, url, }
}

///|
/// Put prefix in front of the URL, collapsing a doubled "/" at the joint.
pub fn HttpClientRequest::prepend_url(
  self : HttpClientRequest,
  prefix : String,
) -> HttpClientRequest {
  let url = if prefix.has_suffix("/") && self.url.has_prefix("/") {
    prefix + sub(self.url, 1, self.url.length())
  } else {
    prefix + self.url
  }
  { ..self, url, }
}

///|
/// Put suffix behind the URL, collapsing a doubled "/" at the joint.
pub fn HttpClientRequest::append_url(
  self : HttpClientRequest,
  suffix : String,
) -> HttpClientRequest {
  let url = if self.url.has_suffix("/") && suffix.has_prefix("/") {
    self.url + sub(suffix, 1, suffix.length())
  } else {
    self.url + suffix
  }
  { ..self, url, }
}

///|
/// Rewrite the URL with f.
pub fn HttpClientRequest::update_url(
  self : HttpClientRequest,
  f : (String) -> String,
) -> HttpClientRequest {
  { ..self, url: f(self.url), }
}

///|
/// Set one query parameter, replacing existing values of the key.
pub fn HttpClientRequest::set_url_param(
  self : HttpClientRequest,
  key : String,
  value : String,
) -> HttpClientRequest {
  { ..self, url_params: self.url_params.set(key, value), }
}

///|
/// Set several query parameters, replacing existing values of their keys.
pub fn HttpClientRequest::set_url_params(
  self : HttpClientRequest,
  input : ArrayView[(String, String)],
) -> HttpClientRequest {
  { ..self, url_params: self.url_params.set_all(input), }
}

///|
/// Append one query parameter.
pub fn HttpClientRequest::append_url_param(
  self : HttpClientRequest,
  key : String,
  value : String,
) -> HttpClientRequest {
  { ..self, url_params: self.url_params.append(key, value), }
}

///|
/// Append several query parameters.
pub fn HttpClientRequest::append_url_params(
  self : HttpClientRequest,
  input : ArrayView[(String, String)],
) -> HttpClientRequest {
  { ..self, url_params: self.url_params.append_all(input), }
}

///|
/// Set the URL fragment (without "#").
pub fn HttpClientRequest::set_hash(
  self : HttpClientRequest,
  hash : String,
) -> HttpClientRequest {
  { ..self, hash: Some(hash), }
}

///|
/// Remove the URL fragment.
pub fn HttpClientRequest::remove_hash(
  self : HttpClientRequest,
) -> HttpClientRequest {
  { ..self, hash: None, }
}

///|
/// Replace the body and keep Content-Type / Content-Length in sync with it
/// (both are removed when the body does not define them).
pub fn HttpClientRequest::set_body(
  self : HttpClientRequest,
  body : HttpBody,
) -> HttpClientRequest {
  let mut headers = self.headers
  headers = match body.content_type() {
    Some(ct) => headers.set("content-type", ct)
    None => headers.remove("content-type")
  }
  headers = match body.content_length() {
    Some(len) => headers.set("content-length", len.to_string())
    None => headers.remove("content-length")
  }
  { ..self, headers, body, }
}

///|
/// Binary body.
#alias(body_bytes)
pub fn HttpClientRequest::body_uint8_array(
  self : HttpClientRequest,
  body : Bytes,
  content_type~ : String = "application/octet-stream",
) -> HttpClientRequest {
  self.set_body(HttpBody::uint8_array(body, content_type~))
}

///|
/// UTF-8 text body.
pub fn HttpClientRequest::body_text(
  self : HttpClientRequest,
  body : String,
  content_type~ : String = "text/plain",
) -> HttpClientRequest {
  self.set_body(HttpBody::text(body, content_type~))
}

///|
/// JSON body.
#alias(body_json_unsafe)
pub fn HttpClientRequest::body_json(
  self : HttpClientRequest,
  body : Json,
) -> HttpClientRequest {
  self.set_body(HttpBody::json(body))
}

///|
/// Encode `body` with `schema` as JSON and attach it to this request, updating
/// `Content-Type` and `Content-Length` (Effect `HttpClientRequest.schemaBodyJson`).
/// Raises `HttpBodyError` when schema encoding fails.
pub fn[A] HttpClientRequest::schema_body_json(
  self : HttpClientRequest,
  schema : @Schema.Schema[A],
  body : A,
  content_type~ : String = "application/json",
  errors~ : @Schema.Errors = All,
) -> HttpClientRequest raise HttpBodyError {
  self.set_body(HttpBody::json_schema(schema, body, content_type~, errors~))
}

///|
/// application/x-www-form-urlencoded body.
pub fn HttpClientRequest::body_url_params(
  self : HttpClientRequest,
  params : UrlParams,
) -> HttpClientRequest {
  self.set_body(HttpBody::url_params(params))
}

///|
/// Streamed body.
pub fn HttpClientRequest::body_stream(
  self : HttpClientRequest,
  body : @Stream.Stream[Bytes, HttpBodyError],
  content_type~ : String = "application/octet-stream",
  content_length? : Int64,
) -> HttpClientRequest {
  self.set_body(HttpBody::stream(body, content_type~, content_length?))
}

///|
/// `multipart/form-data` body from `FormData` (Effect HttpClientRequest.bodyFormData).
pub fn HttpClientRequest::body_form_data(
  self : HttpClientRequest,
  form : FormData,
  boundary? : String,
) -> HttpClientRequest {
  self.set_body(HttpBody::form_data(form, boundary?))
}

///|
/// `multipart/form-data` body from key/value string pairs
/// (Effect HttpClientRequest.bodyFormDataRecord).
pub fn HttpClientRequest::body_form_data_record(
  self : HttpClientRequest,
  entries : ArrayView[(String, String)],
  boundary? : String,
) -> HttpClientRequest {
  self.set_body(HttpBody::form_data_record(entries, boundary?))
}

///|
/// Stream a file from `@Platform.FileSystem` as the request body
/// (Effect HttpClientRequest.bodyFile).
pub async fn HttpClientRequest::body_file(
  self : HttpClientRequest,
  fs : @Platform.FileSystem,
  path : String,
  content_type? : String,
  chunk_size? : Int32,
) -> @Concurrent.Outcome[HttpClientRequest, @Platform.PlatformError] noraise {
  HttpBody::file(fs, path, content_type?, chunk_size?).map(body => {
    self.set_body(body)
  })
}

///|
/// Compress the request body using gzip or deflate and set `Content-Encoding`
/// and updated `Content-Length` headers (Effect HttpClientRequest.compressBody).
/// Empty bodies are returned unchanged.
pub async fn HttpClientRequest::compress_body(
  self : HttpClientRequest,
  algorithm~ : CompressionAlgorithm = Gzip,
) -> @Concurrent.Outcome[HttpClientRequest, HttpBodyError] noraise {
  if self.body.is_empty() {
    return Success(self)
  }
  let ct = self.body.content_type().unwrap_or("application/octet-stream")
  self.body
  .to_bytes()
  .map(raw => {
    let compressed = compress_bytes(raw, algorithm)
    self
    .set_body(HttpBody::uint8_array(compressed, content_type=ct))
    .set_header("content-encoding", algorithm.as_str())
  })
}

///|
/// Mark this request as an HTTP protocol upgrade (e.g. WebSocket), setting
/// `Connection: Upgrade` and `Upgrade: <protocol>` (Effect HttpClientRequest.upgrade).
pub fn HttpClientRequest::upgrade(
  self : HttpClientRequest,
  protocol~ : String = "websocket",
) -> HttpClientRequest {
  self.set_headers([("connection", "Upgrade"), ("upgrade", protocol)])
}

///|
/// Full URL of the request: url plus query parameters and fragment. Relative
/// URLs are resolved against base when given.
pub fn HttpClientRequest::to_url(
  self : HttpClientRequest,
  base? : Url,
) -> Url raise UrlError {
  Url::make(self.url, params=self.url_params, hash?=self.hash, base?)
}

///|
/// The URL as a string without parsing it: url, "?" query, "#" fragment.
pub fn HttpClientRequest::url_string(self : HttpClientRequest) -> String {
  let sb = StringBuilder()
  sb.write_string(self.url)
  if !self.url_params.is_empty() {
    sb.write_string(if self.url.contains("?") { "&" } else { "?" })
    sb.write_string(UrlParams::to_string(self.url_params))
  }
  if self.hash is Some(h) {
    sb.write_string("#\{h}")
  }
  sb.to_string()
}

///|
pub impl Show for HttpClientRequest with fn output(self, logger) {
  logger.write_string(
    "\{self.http_method} \{UrlParams::redact_url(self.url_string())}",
  )
}
