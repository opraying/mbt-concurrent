/// - **Overlay**: builder-values — Immutable HTTP server response builders and cookie/header combinators (Effect HttpServerResponse).

///|
/// An immutable HTTP server response (Effect HttpServerResponse). Combinators
/// return a new response.
pub struct HttpServerResponse {
  status : Int32
  status_text : String?
  headers : Headers
  cookies : Cookies
  body : HttpBody
}

///|
fn HttpServerResponse::build(
  status : Int32,
  headers : Headers?,
  body : HttpBody,
) -> HttpServerResponse {
  let mut headers = headers.unwrap_or(Headers::empty())
  if !(body is Empty) {
    match body.content_type() {
      Some(ct) => headers = headers.set("content-type", ct)
      None => ()
    }
    match body.content_length() {
      Some(len) => headers = headers.set("content-length", len.to_string())
      None => ()
    }
  }
  { status, status_text: None, headers, cookies: Cookies::empty(), body, }
}

///|
/// A response without body (default status 204).
pub fn HttpServerResponse::empty(
  status~ : Int32 = 204,
  headers? : Headers,
) -> HttpServerResponse {
  HttpServerResponse::build(status, headers, Empty)
}

///|
/// A redirect to location (default status 302).
pub fn HttpServerResponse::redirect(
  location : String,
  status~ : Int32 = 302,
  headers? : Headers,
) -> HttpServerResponse {
  let headers = headers.unwrap_or(Headers::empty()).set("location", location)
  HttpServerResponse::build(status, Some(headers), Empty)
}

///|
/// A binary response (default content type application/octet-stream).
#alias(bytes)
pub fn HttpServerResponse::uint8_array(
  body : Bytes,
  status~ : Int32 = 200,
  headers? : Headers,
  content_type~ : String = "application/octet-stream",
) -> HttpServerResponse {
  HttpServerResponse::build(
    status,
    headers,
    HttpBody::uint8_array(body, content_type~),
  )
}

///|
/// A text response (default content type text/plain).
pub fn HttpServerResponse::text(
  body : String,
  status~ : Int32 = 200,
  headers? : Headers,
  content_type~ : String = "text/plain",
) -> HttpServerResponse {
  HttpServerResponse::build(
    status,
    headers,
    HttpBody::text(body, content_type~),
  )
}

///|
/// An HTML response (content type text/html).
pub fn HttpServerResponse::html(
  body : String,
  status~ : Int32 = 200,
  headers? : Headers,
) -> HttpServerResponse {
  HttpServerResponse::build(
    status,
    headers,
    HttpBody::text(body, content_type="text/html"),
  )
}

///|
/// A streamed HTML response encoded from UTF-8 text chunks (`text/html`)
/// (Effect HttpServerResponse.htmlStream).
pub fn HttpServerResponse::html_stream(
  body : @Stream.Stream[String, HttpBodyError],
  status~ : Int32 = 200,
  headers? : Headers,
) -> HttpServerResponse {
  HttpServerResponse::stream(
    body.encode_utf8(),
    status~,
    headers?,
    content_type="text/html",
  )
}

///|
/// A `multipart/form-data` server response (Effect HttpServerResponse.formData).
pub fn HttpServerResponse::form_data(
  form : FormData,
  status~ : Int32 = 200,
  headers? : Headers,
  boundary? : String,
) -> HttpServerResponse {
  HttpServerResponse::build(
    status,
    headers,
    HttpBody::form_data(form, boundary?),
  )
}

///|
/// Stream a file from `@Platform.FileSystem` as an `HttpServerResponse` with
/// `ETag`, `Last-Modified`, inferred `Content-Type`, and `Content-Length`
/// (Effect HttpServerResponse.file).
pub async fn HttpServerResponse::file(
  fs : @Platform.FileSystem,
  path : String,
  status~ : Int32 = 200,
  headers? : Headers,
  content_type? : String,
  offset? : Int64,
  bytes_to_read? : Int64,
  chunk_size? : Int32,
  etag_generator? : EtagGenerator,
) -> @Concurrent.Outcome[HttpServerResponse, @Platform.PlatformError] noraise {
  HttpPlatform::make(fs, etag_generator?).file_response(
    path,
    status~,
    headers?,
    content_type?,
    offset?,
    bytes_to_read?,
    chunk_size?,
  )
}

///|
/// A JSON response (content type application/json).
#alias(json_unsafe)
pub fn HttpServerResponse::json(
  body : Json,
  status~ : Int32 = 200,
  headers? : Headers,
) -> HttpServerResponse {
  HttpServerResponse::build(status, headers, HttpBody::json(body))
}

///|
/// Encode `body` with `schema` as JSON and construct an `HttpServerResponse`
/// (Effect `HttpServerResponse.schemaJson`). Raises `HttpBodyError` when schema
/// encoding fails.
pub fn[A] HttpServerResponse::schema_json(
  schema : @Schema.Schema[A],
  body : A,
  status~ : Int32 = 200,
  headers? : Headers,
  content_type~ : String = "application/json",
  errors~ : @Schema.Errors = All,
) -> HttpServerResponse raise HttpBodyError {
  HttpServerResponse::build(
    status,
    headers,
    HttpBody::json_schema(schema, body, content_type~, errors~),
  )
}

///|
/// Construct an `HttpServerResponse` wrapping a raw pre-encoded byte body with
/// optional status, status text, headers, cookies, content type, and content
/// length metadata (Effect `HttpServerResponse.raw`).
pub fn HttpServerResponse::raw(
  body : Bytes,
  status~ : Int32 = 200,
  status_text? : String,
  headers? : Headers,
  cookies? : Cookies,
  content_type~ : String = "application/octet-stream",
  content_length? : Int64,
) -> HttpServerResponse {
  {
    status,
    status_text,
    headers: headers.unwrap_or(Headers::empty()),
    cookies: cookies.unwrap_or(Cookies::empty()),
    body: HttpBody::raw(body, content_type~, content_length?),
  }
}

///|
/// An application/x-www-form-urlencoded response.
pub fn HttpServerResponse::url_params(
  params : UrlParams,
  status~ : Int32 = 200,
  headers? : Headers,
) -> HttpServerResponse {
  HttpServerResponse::build(status, headers, HttpBody::url_params(params))
}

///|
/// A streamed response (default content type application/octet-stream).
/// Without content_length the transport uses chunked transfer encoding.
pub fn HttpServerResponse::stream(
  body : @Stream.Stream[Bytes, HttpBodyError],
  status~ : Int32 = 200,
  headers? : Headers,
  content_type~ : String = "application/octet-stream",
  content_length? : Int64,
) -> HttpServerResponse {
  HttpServerResponse::build(
    status,
    headers,
    HttpBody::stream(body, content_type~, content_length?),
  )
}

///|
/// Set one header, replacing an existing value.
pub fn HttpServerResponse::set_header(
  self : HttpServerResponse,
  key : String,
  value : String,
) -> HttpServerResponse {
  { ..self, headers: self.headers.set(key, value), }
}

///|
/// Append to a header, joining with ", " when it already exists.
pub fn HttpServerResponse::append_header(
  self : HttpServerResponse,
  key : String,
  value : String,
) -> HttpServerResponse {
  { ..self, headers: self.headers.append(key, value), }
}

///|
/// Remove one header.
pub fn HttpServerResponse::remove_header(
  self : HttpServerResponse,
  key : String,
) -> HttpServerResponse {
  { ..self, headers: self.headers.remove(key), }
}

///|
/// Set several headers, replacing existing values.
pub fn HttpServerResponse::set_headers(
  self : HttpServerResponse,
  input : ArrayView[(String, String)],
) -> HttpServerResponse {
  { ..self, headers: self.headers.set_all(input), }
}

///|
/// Add (or replace) a cookie; raises like Cookie::make.
pub fn HttpServerResponse::set_cookie(
  self : HttpServerResponse,
  name : String,
  value : String,
  options? : CookieOptions,
) -> HttpServerResponse raise CookiesError {
  { ..self, cookies: self.cookies.set(name, value, options?), }
}

///|
/// Add several cookies sharing the same options.
pub fn HttpServerResponse::set_cookies(
  self : HttpServerResponse,
  pairs : ArrayView[(String, String)],
  options? : CookieOptions,
) -> HttpServerResponse raise CookiesError {
  { ..self, cookies: self.cookies.set_all(pairs, options?), }
}

///|
/// Drop a cookie from this response (nothing is sent for it).
pub fn HttpServerResponse::remove_cookie(
  self : HttpServerResponse,
  name : String,
) -> HttpServerResponse {
  { ..self, cookies: self.cookies.remove(name), }
}

///|
/// Tell the client to delete a cookie (see Cookies::expire_cookie).
pub fn HttpServerResponse::expire_cookie(
  self : HttpServerResponse,
  name : String,
  options? : CookieOptions,
) -> HttpServerResponse raise CookiesError {
  { ..self, cookies: self.cookies.expire_cookie(name, options?), }
}

///|
/// Replace all cookies of the response.
pub fn HttpServerResponse::replace_cookies(
  self : HttpServerResponse,
  cookies : Cookies,
) -> HttpServerResponse {
  { ..self, cookies, }
}

///|
/// Rewrite the cookies of the response with f.
pub fn HttpServerResponse::update_cookies(
  self : HttpServerResponse,
  f : (Cookies) -> Cookies,
) -> HttpServerResponse {
  { ..self, cookies: f(self.cookies), }
}

///|
/// Merge cookies into the response (cookies wins on equal names).
pub fn HttpServerResponse::merge_cookies(
  self : HttpServerResponse,
  cookies : Cookies,
) -> HttpServerResponse {
  { ..self, cookies: self.cookies.merge(cookies), }
}

///|
/// Replace the body and drop a stale Content-Type / Content-Length header
/// (the transport derives both from the new body).
pub fn HttpServerResponse::set_body(
  self : HttpServerResponse,
  body : HttpBody,
) -> HttpServerResponse {
  let mut headers = self.headers.remove("content-type").remove("content-length")
  if !(body is Empty) {
    match body.content_type() {
      Some(ct) => headers = headers.set("content-type", ct)
      None => ()
    }
    match body.content_length() {
      Some(len) => headers = headers.set("content-length", len.to_string())
      None => ()
    }
  }
  { ..self, headers, body, }
}

///|
/// Replace the body and keep every header as it is.
pub fn HttpServerResponse::set_body_keep_headers(
  self : HttpServerResponse,
  body : HttpBody,
) -> HttpServerResponse {
  { ..self, body, }
}

///|
/// Replace the status and, optionally, the reason phrase.
pub fn HttpServerResponse::set_status(
  self : HttpServerResponse,
  status : Int32,
  status_text? : String,
) -> HttpServerResponse {
  { ..self, status, status_text, }
}

///|
/// Whether a response to a request of http_method with this status must not
/// carry a body on the wire (HEAD requests, 1xx, 204 and 304).
pub fn HttpServerResponse::omits_body(
  self : HttpServerResponse,
  http_method : HttpMethod,
) -> Bool {
  http_method is Head || HttpStatus::omits_body(self.status)
}

///|
/// Headers as sent on the wire: the response headers plus the Content-Type of
/// the body unless one was set explicitly. Cookies are not included.
pub fn HttpServerResponse::wire_headers(self : HttpServerResponse) -> Headers {
  match (self.body.content_type(), self.headers.has("content-type")) {
    (Some(ct), false) => self.headers.set("content-type", ct)
    _ => self.headers
  }
}

///|
/// View this response as the client response to request, as a test client
/// would receive it.
pub fn HttpServerResponse::to_client_response(
  self : HttpServerResponse,
  request : HttpClientRequest,
) -> HttpClientResponse {
  let body = if self.omits_body(request.http_method) {
    Empty
  } else {
    self.body
  }
  HttpClientResponse::make(
    request,
    self.status,
    headers=self.wire_headers(),
    body~,
    cookies=self.cookies,
  )
}

///|
/// Turn a client response into a server response (for proxying). The body is
/// forwarded as a stream when it was not buffered yet.
pub fn HttpServerResponse::from_client_response(
  response : HttpClientResponse,
) -> HttpServerResponse {
  let content_type = response.headers
    .get("content-type")
    .unwrap_or("application/octet-stream")
  {
    status: response.status,
    status_text: None,
    headers: response.headers
    .remove("content-length")
    .remove("transfer-encoding")
    .remove("content-type"),
    cookies: response.cookies,
    body: response.body.to_body(content_type),
  }
}

///|
pub impl Show for HttpServerResponse with fn output(self, logger) {
  logger.write_string(
    "HttpServerResponse(\{self.status}, \{self.headers}, \{self.body})",
  )
}
