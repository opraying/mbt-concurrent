/// - **Overlay**: raii-async — Live HTTP client transport over moonbitlang/core/async/http (native, wasm, js).

///|
fn to_core_method(m : HttpMethod) -> @http.RequestMethod {
  match m {
    Get => Get
    Post => Post
    Put => Put
    Delete => Delete
    Patch => Patch
    Head => Head
    Options => Options
    Trace => Trace
    Query => Extension("QUERY")
  }
}

///|
fn to_core_headers(
  headers : Headers,
  omit_content_length~ : Bool,
) -> Map[@http.CaseInsensitiveString, String] {
  let out : Map[@http.CaseInsensitiveString, String] = Map([])
  for entry in headers.to_array() {
    let k = entry.0
    if k == "host" ||
      k == "transfer-encoding" ||
      k == "connection" ||
      (omit_content_length && k == "content-length") {
      continue
    }
    out[@http.CaseInsensitiveString(k)] = entry.1
  }
  out
}

///|
fn from_core_headers(
  headers : Map[@http.CaseInsensitiveString, String],
) -> Headers {
  let pairs : Array[(String, String)] = []
  for k, v in headers {
    pairs.push((k.0, v))
  }
  Headers::from_input(pairs[:])
}

///|
fn from_core_cookie(c : @http.Cookie) -> Cookie? {
  let expires : Int64? = match c.expires_raw {
    Some(raw) => cookie_date_to_millis(raw)
    None => None
  }
  let max_age : @Concurrent.Duration? = match c.max_age {
    Some(secs) => Some(@Concurrent.Duration::seconds(secs))
    None => None
  }
  let mut same_site : SameSite? = None
  let mut priority : CookiePriority? = None
  let mut partitioned = false
  for ext in c.extensions {
    let trimmed = trim_str(ext)
    let lower = trimmed.to_lower()
    if lower == "partitioned" {
      partitioned = true
    } else if lower.split_once("=") is Some((ak, av)) {
      let ak = trim_str(ak.to_owned())
      let av = trim_str(av.to_owned())
      if ak == "samesite" {
        match av {
          "lax" => same_site = Some(Lax)
          "strict" => same_site = Some(Strict)
          "none" => same_site = Some(NoRestriction)
          _ => ()
        }
      } else if ak == "priority" {
        match av {
          "low" => priority = Some(Low)
          "medium" => priority = Some(Medium)
          "high" => priority = Some(High)
          _ => ()
        }
      }
    }
  }
  let options = CookieOptions::new(
    domain?=c.domain,
    expires?,
    max_age?,
    path?=c.path,
    priority?,
    http_only=c.http_only,
    secure=c.secure,
    partitioned~,
    same_site?,
  )
  try Cookie::make(c.name, percent_decode_or_self(c.value), options~) catch {
    _ => None
  } noraise {
    cookie => Some(cookie)
  }
}

///|
fn from_core_cookies(
  core_cookies : Array[@http.Cookie],
  headers : Headers,
) -> Cookies {
  let mut out = Cookies::empty()
  for c in core_cookies {
    if from_core_cookie(c) is Some(parsed) {
      out = out.set_cookie(parsed)
    }
  }
  if out.is_empty() {
    if headers.get("set-cookie") is Some(raw) {
      out = Cookies::from_set_cookie([raw][:])
    }
  }
  out
}

///|
fn live_transport_error(
  request : HttpClientRequest,
  url : String,
  err : Error,
) -> HttpClientError {
  TransportError(
    method_=request.http_method,
    url~,
    description=@debug.to_string(err),
  )
}

///|
async fn write_live_request_body(
  conn : @http.ClientConnection,
  request : HttpClientRequest,
  full_url : String,
) -> @Concurrent.Outcome[Unit, HttpClientError] noraise {
  match request.body {
    Empty => Success(())
    BytesBody(bytes, ..) => {
      if bytes.length() == 0 {
        return Success(())
      }
      let res = @async.handle_cancellation(() => conn.write(bytes[:])) catch {
        @io.WriterError::_ as err =>
          return Failure(live_transport_error(request, full_url, err))
        err => return Failure(live_transport_error(request, full_url, err))
      }
      match res {
        Some(_) => Success(())
        None => Interrupted(UserRequested("HttpClient::live write cancelled"))
      }
    }
    StreamBody(stream, ..) => {
      let write_err : Ref[HttpClientError?] = { val: None, }
      let out = stream.run_for_each(async fn(chunk) {
        if chunk.length() == 0 {
          return Success(())
        }
        let res = @async.handle_cancellation(() => conn.write(chunk[:])) catch {
          @io.WriterError::_ as err => {
            write_err.val = Some(live_transport_error(request, full_url, err))
            return Failure(StreamError(@debug.to_string(err)))
          }
          err => {
            write_err.val = Some(live_transport_error(request, full_url, err))
            return Failure(StreamError(@debug.to_string(err)))
          }
        }
        match res {
          Some(_) => Success(())
          None =>
            Interrupted(UserRequested("HttpClient::live stream cancelled"))
        }
      })
      match out {
        Success(_) => Success(())
        Failure(err) =>
          match write_err.val {
            Some(te) => Failure(te)
            None =>
              Failure(
                EncodeError(
                  method_=request.http_method,
                  url=full_url,
                  description=@debug.to_string(err),
                ),
              )
          }
        FailureWithCleanup(err, cleanup) =>
          match write_err.val {
            Some(te) => FailureWithCleanup(te, cleanup)
            None =>
              FailureWithCleanup(
                EncodeError(
                  method_=request.http_method,
                  url=full_url,
                  description=@debug.to_string(err),
                ),
                cleanup,
              )
          }
        Interrupted(reason) => Interrupted(reason)
        InterruptedWithCleanup(reason, cleanup) =>
          InterruptedWithCleanup(reason, cleanup)
        Defect(defect) => Defect(defect)
      }
    }
  }
}

///|
fn scoped_response_stream(
  conn : @http.ClientConnection,
  max_response_size : Int64?,
) -> @Stream.Stream[Bytes, HttpBodyError] {
  @Stream.Stream::from_pull((_stream_scope, _tg) => {
    let closed : Ref[Bool] = { val: false, }
    let received : Ref[Int64] = { val: 0L, }
    @Stream.Pull::new(async fn() {
      if closed.val {
        return End
      }
      let res = @async.handle_cancellation(() => conn.read()) catch {
        @io.ReaderError::_ as err => {
          closed.val = true
          conn.close()
          return Halt(
            @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
          )
        }
        err => {
          closed.val = true
          conn.close()
          return Halt(
            @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
          )
        }
      }
      match res {
        None => {
          closed.val = true
          conn.close()
          Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("HttpClientResponse stream cancelled"),
            ),
          )
        }
        Some(Some(chunk)) => {
          received.val = received.val + chunk.length().to_int64()
          if max_response_size is Some(limit) && received.val > limit {
            closed.val = true
            conn.close()
            return Halt(
              @Concurrent.Cause::fail(
                StreamError(
                  "response body exceeds max_response_size (\{limit})",
                ),
              ),
            )
          }
          Emit([chunk])
        }
        Some(None) => {
          closed.val = true
          conn.close()
          End
        }
      }
    })
  })
}

///|
/// Raised when a buffered response body grows past `max_response_size`.
priv suberror LiveResponseTooLarge {
  LiveResponseTooLarge(Int64)
}

///|
/// Read a whole response body, failing as soon as it exceeds `limit`.
async fn read_live_response_body(
  conn : @http.ClientConnection,
  limit : Int64?,
) -> Bytes {
  guard limit is Some(max) else { return conn.read_all() }
  let chunks : Array[Bytes] = []
  let mut total = 0L
  while conn.read() is Some(chunk) {
    total = total + chunk.length().to_int64()
    if total > max {
      raise LiveResponseTooLarge(max)
    }
    chunks.push(chunk)
  }
  let buf = FixedArray::make(total.to_int(), b'\x00')
  let mut off = 0
  for chunk in chunks {
    buf.blit_from_bytes(off, chunk, 0, chunk.length())
    off = off + chunk.length()
  }
  Bytes::from_array(buf[:])
}

///|
async fn execute_live_connection(
  conn : @http.ClientConnection,
  request : HttpClientRequest,
  full_url : String,
  scope : @Async.AsyncScope?,
  max_response_size : Int64?,
) -> @Concurrent.Outcome[HttpClientResponse, HttpClientError] noraise {
  match write_live_request_body(conn, request, full_url) {
    Success(_) => ()
    other => {
      conn.close()
      return other.flat_map(_u => Interrupted(UserRequested("unreachable")))
    }
  }
  let header_opt = @async.handle_cancellation(() => conn.end_request()) catch {
    err => {
      conn.close()
      return Failure(live_transport_error(request, full_url, err))
    }
  }
  guard header_opt is Some(resp_hdr) else {
    conn.close()
    return Interrupted(UserRequested("HttpClient::live response cancelled"))
  }
  let resp_headers = from_core_headers(resp_hdr.headers)
  let resp_cookies = from_core_cookies(resp_hdr.cookies, resp_headers)
  let content_type = resp_headers
    .get("content-type")
    .unwrap_or("application/octet-stream")
  let omits_body = request.http_method is Head ||
    HttpStatus::omits_body(resp_hdr.code)
  let too_large = (limit : Int64) => {
    HttpClientError::DecodeError(
      method_=request.http_method,
      url=full_url,
      status=resp_hdr.code,
      description="response body exceeds max_response_size (\{limit} bytes)",
    )
  }
  // A declared body over the limit is refused before any of it is read.
  if !omits_body &&
    max_response_size is Some(limit) &&
    resp_headers.get("content-length") is Some(raw) &&
    parse_digits(trim_str(raw)) is Some(declared) &&
    declared > limit {
    conn.close()
    return Failure(too_large(limit))
  }
  match scope {
    None => {
      defer conn.close()
      if omits_body {
        return Success(
          HttpClientResponse::make(
            request,
            resp_hdr.code,
            headers=resp_headers,
            body=Empty,
            cookies=resp_cookies,
          ),
        )
      }
      let body_opt = @async.handle_cancellation(() => {
        read_live_response_body(conn, max_response_size)
      }) catch {
        LiveResponseTooLarge(limit) => return Failure(too_large(limit))
        @io.ReaderError::_ as err =>
          return Failure(live_transport_error(request, full_url, err))
        err => return Failure(live_transport_error(request, full_url, err))
      }
      guard body_opt is Some(bytes) else {
        return Interrupted(UserRequested("HttpClient::live read cancelled"))
      }
      let body = if bytes.length() == 0 {
        Empty
      } else {
        BytesBody(bytes, content_type~)
      }
      Success(
        HttpClientResponse::make(
          request,
          resp_hdr.code,
          headers=resp_headers,
          body~,
          cookies=resp_cookies,
        ),
      )
    }
    Some(s) => {
      if omits_body {
        conn.close()
        return Success(
          HttpClientResponse::make(
            request,
            resp_hdr.code,
            headers=resp_headers,
            body=Empty,
            cookies=resp_cookies,
          ),
        )
      }
      let _ = s.add_finalizer_or_run("HttpClient::live connection", _status => {
        conn.close()
        Ok(())
      })
      let content_length : Int64? = match resp_headers.get("content-length") {
        Some(raw) => parse_digits(trim_str(raw))
        None => None
      }
      let stream = scoped_response_stream(conn, max_response_size)
      Success(
        HttpClientResponse::make(
          request,
          resp_hdr.code,
          headers=resp_headers,
          body=StreamBody(stream, content_type~, content_length~),
          cookies=resp_cookies,
        ),
      )
    }
  }
}

///|
/// Request headers as sent: `Content-Length` always reflects the body that is
/// actually written (a stale header left by `modify(body=...)` would
/// otherwise make the transport fail with an incorrect body length).
fn live_body_headers(request : HttpClientRequest, headers : Headers) -> Headers {
  match request.body {
    BytesBody(bytes, ..) =>
      headers.set("content-length", bytes.length().to_string())
    StreamBody(_, content_length=Some(n), ..) =>
      headers.set("content-length", n.to_string())
    _ => headers
  }
}

///|
/// Credentials embedded in the URL (`http://user:pass@host/`) become an
/// `Authorization: Basic` header unless one is already set.
fn live_userinfo_headers(url : Url, headers : Headers) -> Headers {
  if (url.username == "" && url.password == "") || headers.has("authorization") {
    return headers
  }
  let user = percent_decode_or_self(url.username)
  let pass = percent_decode_or_self(url.password)
  let token = @base64.encode(@utf8.encode("\{user}:\{pass}"))
  headers.set("authorization", "Basic \{token}")
}

///|
/// Transport options of a live client that only native and wasm support.
priv struct LiveClientTransport {
  proxy_url : String?
  proxy_username : String?
  proxy_password : String?
  verify_tls : Bool
  custom_ca_pem_path : String?
}

///|
/// Live HTTP client backed by moonbitlang/core/async/http (native, wasm, and
/// js). Without a scope the response body is fully buffered and the
/// connection is closed before execute returns; with a scope the body is
/// streamed and the connection is released when the scope closes. Every
/// request opens its own connection (there is no connection pool).
///
/// - `headers`: sent with every request.
/// - `proxy_url` (+ `proxy_username` / `proxy_password`): HTTP proxy.
/// - `verify_tls` (default true) / `custom_ca_pem_path`: TLS certificate
///   verification for https URLs. Proxy and TLS options are native/wasm only:
///   on js a client using them fails every request with `TransportError`.
/// - `connect_timeout`: bounds DNS, TCP connect, TLS handshake and sending the
///   request head; expiry fails with `TransportError`. Use
///   `HttpClient::timeout` to bound a whole exchange.
/// - `max_response_size`: a response whose declared `Content-Length` exceeds
///   it fails with `DecodeError` before its body is read; a buffered body that
///   grows past it fails the same way, and a streamed body fails its stream.
///
/// The URL fragment is never sent, and `user:password@` credentials in the
/// URL are sent as `Authorization: Basic` (unless the request already has an
/// `Authorization` header). Connection failures, malformed responses and body
/// read errors map to `TransportError`; an unparsable URL or a scheme other
/// than http/https maps to `InvalidUrlError`.
pub fn HttpClient::live(
  headers? : Headers,
  proxy_url? : String,
  proxy_username? : String,
  proxy_password? : String,
  verify_tls~ : Bool = true,
  custom_ca_pem_path? : String,
  connect_timeout? : @Concurrent.Duration,
  max_response_size? : Int64,
) -> HttpClient {
  let conn_headers = match headers {
    Some(h) => to_core_headers(h, omit_content_length=true)
    None => Map([])
  }
  let transport : LiveClientTransport = {
    proxy_url,
    proxy_username,
    proxy_password,
    verify_tls,
    custom_ca_pem_path,
  }
  let connect_ms = duration_to_connect_ms(connect_timeout)
  HttpClient::make(async fn(request, scope) {
    let url = request.to_url() catch {
      err =>
        return Failure(
          InvalidUrlError(
            method_=request.http_method,
            url=request.url_string(),
            description=@debug.to_string(err),
          ),
        )
    }
    if url.protocol != "http:" && url.protocol != "https:" {
      return Failure(
        InvalidUrlError(
          method_=request.http_method,
          url=Url::to_string(url),
          description="unsupported protocol: \{url.protocol}",
        ),
      )
    }
    let full_url = Url::to_string(url)
    if live_transport_unsupported(transport) is Some(msg) {
      return Failure(
        TransportError(
          method_=request.http_method,
          url=full_url,
          description=msg,
        ),
      )
    }
    let req_path = (if url.pathname == "" { "/" } else { url.pathname }) +
      url.search
    let omit_cl = match request.body {
      Empty => true
      BytesBody(_, ..) => false
      StreamBody(_, content_length~, ..) => content_length is None
    }
    let extra_headers = to_core_headers(
      live_body_headers(request, live_userinfo_headers(url, request.headers)),
      omit_content_length=omit_cl,
    )
    // Connect and send the request head, bounded by the connect timeout.
    let opened = @async.handle_cancellation(() => {
      let open = async fn() {
        let conn = live_open_connection(url.origin(), conn_headers, transport)
        errdefer conn.close()
        conn.request(
          to_core_method(request.http_method),
          req_path,
          extra_headers~,
        )
        conn
      }
      match connect_ms {
        None => Some(open())
        Some(ms) => @async.with_timeout_opt(ms, open)
      }
    }) catch {
      err => return Failure(live_transport_error(request, full_url, err))
    }
    match opened {
      None => Interrupted(UserRequested("HttpClient::live connect cancelled"))
      Some(None) =>
        Failure(
          TransportError(
            method_=request.http_method,
            url=full_url,
            description="connect timed out after \{connect_ms.unwrap_or(0)} ms",
          ),
        )
      Some(Some(conn)) =>
        execute_live_connection(
          conn, request, full_url, scope, max_response_size,
        )
    }
  })
}

///|
fn duration_to_connect_ms(d : @Concurrent.Duration?) -> Int32? {
  guard d is Some(duration) else { return None }
  match duration.to_millis() {
    Some(ms) if ms <= 0L => Some(1)
    Some(ms) if ms > 2147483647L => None
    Some(ms) => Some(ms.to_int())
    None => None
  }
}

///|
/// Layer providing the live HTTP client under HttpClient::tag().
pub fn[E] HttpClient::layer_live(headers? : Headers) -> @Layer.Layer[E] {
  HttpClient::layer(HttpClient::live(headers?))
}
