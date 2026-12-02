/// - **Overlay**: transport-adapter — keep-alive `HttpClient` over one reused core `@http.ClientConnection` (HttpClient::live opens a connection per request).

///|
fn to_core_method(m : @Http.HttpMethod) -> @http.RequestMethod {
  match m {
    Get => Get
    Post => Post
    Put => Put
    Delete => Delete
    Patch => Patch
    Head => Head
    Options => Options
    Trace => Trace
    other => Extension(other.to_string())
  }
}

///|
/// Split `url` into its origin (`scheme://authority`) and the request target
/// (path and query, `/` when empty). `None` for a URL without a scheme.
pub fn split_origin(url : String) -> (String, String)? {
  guard url.find("://") is Some(i) else { return None }
  let rest = url[i + 3:]
  match rest.find("/") {
    Some(j) => {
      let origin = url[:i + 3 + j].to_owned()
      let target = rest[j:].to_owned()
      Some((origin, target))
    }
    None => Some((url, "/"))
  }
}

///|
/// An `HttpClient` that sends every request over one persistent HTTP/1.1
/// connection to `origin` (reconnecting after `Connection: close` or a
/// transport error), as a keep-alive benchmark client does.
///
/// Not safe for concurrent requests: give each worker its own client.
/// Buffered bodies only (`Empty` and `BytesBody`); query parameters must be
/// part of the URL. `HttpClient::live` has no connection pool, so this is
/// the way to measure keep-alive throughput with the SDK client.
pub fn keep_alive_client(origin : String) -> @Http.HttpClient {
  let conn : Ref[@http.ClientConnection?] = { val: None, }
  let drop_conn = () => {
    if conn.val is Some(c) {
      c.close()
    }
    conn.val = None
  }
  @Http.HttpClient::make(async fn(req, _scope) {
    let fail = (description : String) => {
      drop_conn()
      @Concurrent.Outcome::Failure(
        @Http.HttpClientError::TransportError(
          method_=req.http_method,
          url=req.url,
          description~,
        ),
      )
    }
    let target = match split_origin(req.url) {
      Some((o, t)) if o == origin => t
      _ => return fail("keep_alive_client: \{req.url} is not on \{origin}")
    }
    let headers : Map[@http.CaseInsensitiveString, String] = Map([])
    for kv in req.headers.iter() {
      headers[@http.CaseInsensitiveString(kv.0)] = kv.1
    }
    let body = match req.body {
      Empty => b""
      BytesBody(bytes, content_type~) => {
        headers[@http.CaseInsensitiveString("content-type")] = content_type
        bytes
      }
      StreamBody(_, ..) =>
        return fail("keep_alive_client: streamed bodies are not supported")
    }
    if body.length() > 0 || req.http_method is (Post | Put | Patch) {
      headers[@http.CaseInsensitiveString("content-length")] = body
        .length()
        .to_string()
    }
    try {
      let c = match conn.val {
        Some(c) => c
        None => {
          let c = @http.ClientConnection::ClientConnection(origin)
          conn.val = Some(c)
          c
        }
      }
      c.request(to_core_method(req.http_method), target, extra_headers=headers)
      if body.length() > 0 {
        c.write(body[:])
      }
      let head = c.end_request()
      let data = c.read_all()
      let out_headers = @Http.Headers::from_input(
        head.headers.iter().map(kv => (kv.0.to_string(), kv.1)).collect()[:],
      )
      let close = match
        head.headers.get(@http.CaseInsensitiveString("connection")) {
        Some(v) => v.to_lower() == "close"
        None => false
      }
      if close {
        drop_conn()
      }
      let content_type = out_headers
        .get("content-type")
        .unwrap_or("application/octet-stream")
      @Concurrent.Outcome::Success(
        @Http.HttpClientResponse::make(
          req,
          head.code,
          headers=out_headers,
          body=BytesBody(data, content_type~),
        ),
      )
    } catch {
      err => fail(err.to_string())
    }
  })
}
