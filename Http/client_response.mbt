/// - **Overlay**: raii-async — HTTP client response with cached body decoders and status filters (Effect HttpClientResponse).

///|
/// An HTTP client response (Effect HttpClientResponse). The body can be read
/// several times through text / json / bytes (it is cached), or once as a
/// stream.
pub struct HttpClientResponse {
  request : HttpClientRequest
  status : Int32
  headers : Headers
  cookies : Cookies
  priv body : BodyCell
  priv upgraded : Ref[ClientUpgrade]
}

///|
/// The connection a `101 Switching Protocols` response hands over.
priv enum ClientUpgrade {
  /// The transport handed over no connection.
  NoConnection
  /// The switched connection, not taken yet.
  Pending(@Net.Socket)
  /// `upgrade` already took the connection.
  Taken
}

///|
/// Build a response, e.g. in a test client handler.
pub fn HttpClientResponse::make(
  request : HttpClientRequest,
  status : Int32,
  headers~ : Headers = Headers::empty(),
  body~ : HttpBody = Empty,
  cookies~ : Cookies = Cookies::empty(),
) -> HttpClientResponse {
  let headers = match (body.content_type(), headers.has("content-type")) {
    (Some(ct), false) => headers.set("content-type", ct)
    _ => headers
  }
  {
    request,
    status,
    headers,
    cookies,
    body: BodyCell::from_body(body),
    upgraded: { val: NoConnection, },
  }
}

///|
/// This response carrying the connection its `101` switched (live client).
fn HttpClientResponse::with_upgraded(
  self : HttpClientResponse,
  socket : @Net.Socket,
) -> HttpClientResponse {
  { ..self, upgraded: { val: Pending(socket), }, }
}

///|
/// Take over the connection of a `101 Switching Protocols` response as a raw
/// byte `@Net.Socket` (Effect `HttpClientResponse.upgrade`). Ask for an
/// upgrade with `HttpClientRequest::upgrade`; bytes the server sent after the
/// response head come first on the socket.
///
/// The caller owns the socket and must close it; when the request was
/// executed with a scope, closing the scope closes it too. An upgraded
/// connection never returns to an `HttpClientPool` (nor is it closed with
/// the pool). The connection can be taken once; later calls fail with
/// `TransportError`.
///
/// Fails with `StatusCodeError` for any status other than 101, so a refusal
/// can be read from the response body as usual, and with `TransportError`
/// when the transport handed over no connection (a response built with
/// `make`, or an in-process client). On js `HttpClient::live` refuses
/// upgrade requests up front, since `fetch` cannot hand over a connection.
pub fn HttpClientResponse::upgrade(
  self : HttpClientResponse,
) -> @Concurrent.Outcome[@Net.Socket, HttpClientError] {
  if self.status != 101 {
    return Failure(
      StatusCodeError(
        method_=self.request.http_method,
        url=self.request.url_string(),
        status=self.status,
        headers=self.headers,
        description="expected 101 Switching Protocols",
      ),
    )
  }
  match self.upgraded.val {
    Pending(socket) => {
      self.upgraded.val = Taken
      Success(socket)
    }
    Taken =>
      Failure(
        TransportError(
          method_=self.request.http_method,
          url=self.request.url_string(),
          description="the upgraded connection was already taken",
        ),
      )
    NoConnection =>
      Failure(
        TransportError(
          method_=self.request.http_method,
          url=self.request.url_string(),
          description="the transport did not hand over the connection of the upgrade",
        ),
      )
  }
}

///|
fn HttpClientResponse::decode_error(
  self : HttpClientResponse,
  err : HttpBodyError,
) -> HttpClientError {
  DecodeError(
    method_=self.request.http_method,
    url=self.request.url_string(),
    status=self.status,
    description=@debug.to_string(err),
  )
}

///|
/// The whole body as bytes.
#alias(array_buffer)
pub async fn HttpClientResponse::bytes(
  self : HttpClientResponse,
) -> @Concurrent.Outcome[Bytes, HttpClientError] noraise {
  self.body.bytes().map_error(e => self.decode_error(e))
}

///|
/// The whole body decoded as UTF-8 text.
pub async fn HttpClientResponse::text(
  self : HttpClientResponse,
) -> @Concurrent.Outcome[String, HttpClientError] noraise {
  match self.bytes() {
    Success(bytes) =>
      try decode_text(bytes) catch {
        err => Failure(self.decode_error(err))
      } noraise {
        text => Success(text)
      }
    other => other.map(_b => "")
  }
}

///|
/// The whole body parsed as JSON. An empty body fails with EmptyBodyError.
pub async fn HttpClientResponse::json(
  self : HttpClientResponse,
) -> @Concurrent.Outcome[Json, HttpClientError] noraise {
  match self.bytes() {
    Success(bytes) =>
      if bytes.length() == 0 {
        Failure(
          EmptyBodyError(
            method_=self.request.http_method,
            url=self.request.url_string(),
            status=self.status,
          ),
        )
      } else {
        try decode_json(bytes) catch {
          err => Failure(self.decode_error(err))
        } noraise {
          json => Success(json)
        }
      }
    other => other.map(_b => Json::null())
  }
}

///|
/// The whole body parsed as application/x-www-form-urlencoded parameters.
pub async fn HttpClientResponse::url_params_body(
  self : HttpClientResponse,
) -> @Concurrent.Outcome[UrlParams, HttpClientError] noraise {
  self.text().map(UrlParams::from_string)
}

///|
/// The body as a byte stream. A body that was not buffered yet can only be
/// streamed once.
pub fn HttpClientResponse::stream(
  self : HttpClientResponse,
) -> @Stream.Stream[Bytes, HttpClientError] {
  self.body.to_stream().map_error(e => self.decode_error(e))
}

///|
/// Keep the response when f accepts its status, otherwise raise StatusCodeError.
pub fn HttpClientResponse::filter_status(
  self : HttpClientResponse,
  f : (Int32) -> Bool,
) -> HttpClientResponse raise HttpClientError {
  if f(self.status) {
    self
  } else {
    raise StatusCodeError(
      method_=self.request.http_method,
      url=self.request.url_string(),
      status=self.status,
      headers=self.headers,
      description="invalid status code",
    )
  }
}

///|
/// Keep the response when its status is 2xx, otherwise raise StatusCodeError.
pub fn HttpClientResponse::filter_status_ok(
  self : HttpClientResponse,
) -> HttpClientResponse raise HttpClientError {
  if self.status >= 200 && self.status < 300 {
    self
  } else {
    raise StatusCodeError(
      method_=self.request.http_method,
      url=self.request.url_string(),
      status=self.status,
      headers=self.headers,
      description="non 2xx status code",
    )
  }
}

///|
/// Entries of the Link response header.
pub fn HttpClientResponse::links(self : HttpClientResponse) -> Array[Link] {
  match self.headers.get("link") {
    Some(value) => Headers::parse_link(value)
    None => []
  }
}

///|
/// First Link entry that has the relation type rel (compared lower-cased).
pub fn HttpClientResponse::link(
  self : HttpClientResponse,
  rel : String,
) -> Link? {
  let rel = rel.to_lower()
  for link in self.links() {
    if link.rel.contains(rel) {
      return Some(link)
    }
  }
  None
}

///|
pub impl Show for HttpClientResponse with fn output(self, logger) {
  logger.write_string("HttpClientResponse(\{self.status}, \{self.headers})")
}

///|
/// Pattern-match on response status: exact status entries in `cases` win first,
/// then status-class handlers (`on_2xx`, `on_3xx`, `on_4xx`, `on_5xx`), then
/// `or_else` (Effect HttpClientResponse.matchStatus).
pub fn[A] HttpClientResponse::match_status(
  self : HttpClientResponse,
  cases? : ArrayView[(Int32, (HttpClientResponse) -> A)],
  on_2xx? : (HttpClientResponse) -> A,
  on_3xx? : (HttpClientResponse) -> A,
  on_4xx? : (HttpClientResponse) -> A,
  on_5xx? : (HttpClientResponse) -> A,
  or_else~ : (HttpClientResponse) -> A,
) -> A {
  if cases is Some(entries) {
    for entry in entries {
      if entry.0 == self.status {
        return (entry.1)(self)
      }
    }
  }
  if self.status >= 200 && self.status < 300 && on_2xx is Some(f) {
    return f(self)
  }
  if self.status >= 300 && self.status < 400 && on_3xx is Some(f) {
    return f(self)
  }
  if self.status >= 400 && self.status < 500 && on_4xx is Some(f) {
    return f(self)
  }
  if self.status >= 500 && self.status < 600 && on_5xx is Some(f) {
    return f(self)
  }
  or_else(self)
}

///|
/// Parse the JSON response body and decode it with `schema`
/// (Effect HttpClientResponse.schemaBodyJson).
pub async fn[A] HttpClientResponse::schema_body_json(
  self : HttpClientResponse,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpClientError] noraise {
  match self.json() {
    Success(json) =>
      match schema.decode_result(json, errors~, on_excess_property~) {
        Ok(val) => Success(val)
        Err(issue) =>
          Failure(
            DecodeError(
              method_=self.request.http_method,
              url=self.request.url_string(),
              status=self.status,
              description=issue.format(),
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
/// Parse the URL-encoded response body and decode it with `schema`
/// (Effect HttpClientResponse.schemaBodyUrlParams).
pub async fn[A] HttpClientResponse::schema_body_url_params(
  self : HttpClientResponse,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpClientError] noraise {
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
            DecodeError(
              method_=self.request.http_method,
              url=self.request.url_string(),
              status=self.status,
              description=issue.format(),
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
/// Decode the response headers with `schema`
/// (Effect HttpClientResponse.schemaHeaders).
pub fn[A] HttpClientResponse::schema_headers(
  self : HttpClientResponse,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpClientError {
  match
    schema.decode_result(
      headers_to_json(self.headers),
      errors~,
      on_excess_property~,
    ) {
    Ok(val) => val
    Err(issue) =>
      raise DecodeError(
        method_=self.request.http_method,
        url=self.request.url_string(),
        status=self.status,
        description=issue.format(),
      )
  }
}

///|
/// Decode the response `{ status, headers, body }` envelope with `schema`
/// (Effect `HttpClientResponse.schemaJson`).
pub async fn[A] HttpClientResponse::schema_json(
  self : HttpClientResponse,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, HttpClientError] noraise {
  match self.json() {
    Success(body) => {
      let envelope : Map[String, Json] = Map([])
      envelope["status"] = Json::number(self.status.to_double())
      envelope["headers"] = headers_to_json(self.headers)
      envelope["body"] = body
      match
        schema.decode_result(
          Json::object(envelope),
          errors~,
          on_excess_property~,
        ) {
        Ok(val) => Success(val)
        Err(issue) =>
          Failure(
            DecodeError(
              method_=self.request.http_method,
              url=self.request.url_string(),
              status=self.status,
              description=issue.format(),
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
/// Decode the response `{ status, headers }` envelope with `schema` without
/// reading the response body (Effect `HttpClientResponse.schemaNoBody`).
pub fn[A] HttpClientResponse::schema_no_body(
  self : HttpClientResponse,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> A raise HttpClientError {
  let envelope : Map[String, Json] = Map([])
  envelope["status"] = Json::number(self.status.to_double())
  envelope["headers"] = headers_to_json(self.headers)
  match
    schema.decode_result(Json::object(envelope), errors~, on_excess_property~) {
    Ok(val) => val
    Err(issue) =>
      raise DecodeError(
        method_=self.request.http_method,
        url=self.request.url_string(),
        status=self.status,
        description=issue.format(),
      )
  }
}
