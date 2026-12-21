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
/// Runs `f(clean)` at most once: `clean` is true when the exchange ended
/// with the response fully read (the connection may then be reused).
/// `detach` instead hands the connection over to the caller (after a
/// `101 Switching Protocols`) and returns how to close it.
priv struct LiveDone {
  f : (Bool) -> Unit
  detach_f : () -> () -> Unit
  mut fired : Bool
}

///|
fn LiveDone::new(f : (Bool) -> Unit, detach~ : () -> () -> Unit) -> LiveDone {
  { f, detach_f: detach, fired: false, }
}

///|
/// Hand the connection over to the caller: it is no longer released,
/// closed or pooled by the exchange. `None` when the exchange already ended.
fn LiveDone::detach(self : LiveDone) -> (() -> Unit)? {
  if self.fired {
    return None
  }
  self.fired = true
  Some((self.detach_f)())
}

///|
fn LiveDone::fire(self : LiveDone, clean : Bool) -> Unit {
  if !self.fired {
    self.fired = true
    (self.f)(clean)
  }
}

///|
fn scoped_response_stream(
  conn : @http.ClientConnection,
  max_response_size : Int64?,
  done : LiveDone,
  gate : @Async.CloseGate,
) -> @Stream.Stream[Bytes, HttpBodyError] {
  @Stream.Stream::from_pull((_stream_scope, _tg) => {
    let closed : Ref[Bool] = { val: false, }
    let received : Ref[Int64] = { val: 0L, }
    @Stream.Pull::new(async fn() {
      if closed.val {
        return End
      }
      if gate.is_closed() {
        closed.val = true
        return Halt(
          @Concurrent.Cause::fail(
            StreamError("response body discarded: its scope was closed"),
          ),
        )
      }
      let res = @async.handle_cancellation(() => gate.race(() => conn.read())) catch {
        @io.ReaderError::_ as err => {
          closed.val = true
          done.fire(false)
          return Halt(
            @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
          )
        }
        err => {
          closed.val = true
          done.fire(false)
          return Halt(
            @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
          )
        }
      }
      match res {
        None => {
          closed.val = true
          done.fire(false)
          Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("HttpClientResponse stream cancelled"),
            ),
          )
        }
        // the request scope closed while this read was pending
        Some(None) => {
          closed.val = true
          Halt(
            @Concurrent.Cause::fail(
              StreamError("response body discarded: its scope was closed"),
            ),
          )
        }
        Some(Some(Some(chunk))) => {
          received.val = received.val + chunk.length().to_int64()
          if max_response_size is Some(limit) && received.val > limit {
            closed.val = true
            done.fire(false)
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
        Some(Some(None)) => {
          closed.val = true
          done.fire(true)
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
/// Send the request body, read the response head and hand back the
/// response (buffered without a scope, streamed with one). `on_head`
/// receives the response head before the body is read; `done` fires once,
/// clean only when the whole response was read. `stale` is set when the
/// exchange failed before any response arrived on a connection that broke
/// (EOF, reset or a failed write), which a pooled caller may retry.
async fn execute_live_connection(
  conn : @http.ClientConnection,
  request : HttpClientRequest,
  full_url : String,
  scope : @Async.AsyncScope?,
  max_response_size : Int64?,
  done : LiveDone,
  on_head~ : (@http.ResponseHeader) -> Unit = _ => (),
  stale~ : Ref[Bool] = { val: false, },
) -> @Concurrent.Outcome[HttpClientResponse, HttpClientError] noraise {
  match write_live_request_body(conn, request, full_url) {
    Success(_) => ()
    other => {
      if other is Failure(TransportError(..)) {
        stale.val = true
      }
      done.fire(false)
      return other.flat_map(_u => Interrupted(UserRequested("unreachable")))
    }
  }
  let header_opt = @async.handle_cancellation(() => conn.end_request()) catch {
    err => {
      if live_stale_error(err) {
        stale.val = true
      }
      done.fire(false)
      return Failure(live_transport_error(request, full_url, err))
    }
  }
  guard header_opt is Some(resp_hdr) else {
    done.fire(false)
    return Interrupted(UserRequested("HttpClient::live response cancelled"))
  }
  on_head(resp_hdr)
  let resp_headers = from_core_headers(resp_hdr.headers)
  let resp_cookies = from_core_cookies(resp_hdr.cookies, resp_headers)
  if resp_hdr.code == 101 {
    return live_switched_response(
      conn, request, full_url, scope, done, resp_headers, resp_cookies,
    )
  }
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
    done.fire(false)
    return Failure(too_large(limit))
  }
  if omits_body {
    done.fire(true)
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
  match scope {
    None => {
      // Cancellation or an error below leaves the response partly read.
      defer done.fire(false)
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
      done.fire(true)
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
      // A body not read to the end when the scope closes is discarded. The
      // gate also wakes a read pending in another task: closing the
      // connection alone does not (docs/UPSTREAM_ISSUES.md#u1).
      let gate = @Async.CloseGate::new(release=() => done.fire(false))
      let _ = s.add_finalizer_or_run("HttpClient::live connection", _status => {
        gate.close()
        Ok(())
      })
      let content_length : Int64? = match resp_headers.get("content-length") {
        Some(raw) => parse_digits(trim_str(raw))
        None => None
      }
      let stream = scoped_response_stream(conn, max_response_size, done, gate)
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
/// A `101 Switching Protocols` response: hand the connection over to the
/// response (see `HttpClientResponse::upgrade`), detached from its pool.
/// A `101` to a request that asked for no upgrade is a protocol error.
async fn live_switched_response(
  conn : @http.ClientConnection,
  request : HttpClientRequest,
  full_url : String,
  scope : @Async.AsyncScope?,
  done : LiveDone,
  headers : Headers,
  cookies : Cookies,
) -> @Concurrent.Outcome[HttpClientResponse, HttpClientError] noraise {
  if request.headers.get("upgrade") is None {
    done.fire(false)
    return Failure(
      TransportError(
        method_=request.http_method,
        url=full_url,
        description="unexpected 101 Switching Protocols to a request without an Upgrade header",
      ),
    )
  }
  guard done.detach() is Some(close) else {
    return Failure(
      TransportError(
        method_=request.http_method,
        url=full_url,
        description="the connection was released before the upgrade",
      ),
    )
  }
  let switched = @async.handle_cancellation(() => {
    live_upgrade_socket(conn, close, live_remote_address(request))
  }) catch {
    err => {
      close()
      return Failure(live_transport_error(request, full_url, err))
    }
  }
  guard switched is Some(socket) else {
    close()
    return Interrupted(UserRequested("HttpClient::live upgrade cancelled"))
  }
  if scope is Some(s) {
    let _ = s.add_finalizer_or_run("HttpClient::live upgraded connection", _status => {
      socket.close()
      Ok(())
    })
  }
  Success(
    HttpClientResponse::make(request, 101, headers~, cookies~).with_upgraded(
      socket,
    ),
  )
}

///|
/// The peer address of a request's connection (its URL host and port).
fn live_remote_address(request : HttpClientRequest) -> @Net.SocketAddress? {
  let url = request.to_url() catch { _ => return None }
  let port = match url.port {
    "" => if url.protocol == "https:" { 443 } else { 80 }
    p =>
      match parse_digits(p) {
        Some(n) if n <= 65535L => n.to_int()
        _ => return None
      }
  }
  let host = url.hostname
  let host = if host.has_prefix("[") && host.has_suffix("]") {
    host[1:host.length() - 1].to_owned()
  } else {
    host
  }
  Some(@Net.SocketAddress::make(host, port))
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
/// A pooled connection: `conn` speaks HTTP; `raw` is the byte tunnel under
/// it (TCP or proxy CONNECT tunnel, below TLS), used to notice a peer that
/// closed or wrote to an idle connection.
priv struct LiveConn {
  conn : @http.ClientConnection
  raw : @http.ClientConnection?
}

///|
fn LiveConn::close(self : LiveConn) -> Unit {
  self.conn.close()
  if self.raw is Some(raw) {
    raw.close()
  }
}

///|
/// Whether an idle connection is unusable: the peer closed it, reset it, or
/// sent bytes nobody asked for (e.g. a `408` before closing). Never blocks.
async fn LiveConn::is_stale(self : LiveConn) -> Bool {
  guard self.raw is Some(raw) else { return false }
  let probe = @async.with_timeout_opt(0, () => raw.peek()) catch {
    _ => return true
  }
  probe is Some(_)
}

///|
/// Pool key: one pool entry per origin and transport setting.
fn live_pool_key(url : Url, t : LiveClientTransport) -> String {
  let sb = StringBuilder()
  sb.write_string(url.origin())
  sb.write_string("|verify=\{t.verify_tls}")
  if t.custom_ca_pem_path is Some(ca) {
    sb.write_string("|ca=\{ca}")
  }
  if t.proxy_url is Some(p) {
    sb.write_string("|proxy=\{p}")
    sb.write_string("|user=\{t.proxy_username.unwrap_or("")}")
    sb.write_string("|pass=\{t.proxy_password.unwrap_or("").hash()}")
  }
  sb.to_string()
}

///|
/// RFC 9110 9.2.2 idempotent methods whose body can be sent again.
fn live_retryable(request : HttpClientRequest) -> Bool {
  let idempotent = request.http_method
    is (Get | Head | Options | Trace | Put | Delete | Query)
  idempotent && request.body is (Empty | BytesBody(_, ..))
}

///|
fn live_header_has_token(value : String?, token : String) -> Bool {
  guard value is Some(v) else { return false }
  for part in v.split(",") {
    if trim_str(part.to_owned()).to_lower() == token {
      return true
    }
  }
  false
}

///|
/// Whether the connection can carry another request after this response:
/// no `Connection: close`, no protocol switch, and a body delimited by
/// length or chunking (a close-delimited body ends with the connection). A
/// gzip body decoded by the transport loses its `Content-Length`; such a
/// connection is kept and the idle probe discards it if it was closed.
fn live_response_reusable(
  method_ : HttpMethod,
  code : Int32,
  headers : Map[@http.CaseInsensitiveString, String],
) -> Bool {
  let get = (name : String) => headers.get(@http.CaseInsensitiveString(name))
  if code == 101 || live_header_has_token(get("connection"), "close") {
    return false
  }
  if method_ is Head || HttpStatus::omits_body(code) {
    return true
  }
  get("content-length") is Some(_) ||
  get("transfer-encoding") is Some(_) ||
  get("content-encoding") is Some(_)
}

///|
/// Idle timeout from a `Keep-Alive: timeout=N` response header, minus
/// `threshold_ms` and capped at `max_ms` (undici semantics).
fn live_keep_alive_hint_ms(
  headers : Map[@http.CaseInsensitiveString, String],
  threshold_ms : Int64,
  max_ms : Int64,
) -> Int64? {
  guard headers.get(@http.CaseInsensitiveString("keep-alive")) is Some(v) else {
    return None
  }
  for part in v.split(",") {
    let p = trim_str(part.to_owned()).to_lower()
    if p.strip_prefix("timeout=") is Some(rest) &&
      parse_digits(trim_str(rest.to_owned())) is Some(secs) {
      let ms = if secs > 9223372036854775L { max_ms } else { secs * 1000L }
      let hinted = ms - threshold_ms
      return Some(if hinted > max_ms { max_ms } else { hinted })
    }
  }
  None
}

///|
/// Merge client-wide and request headers (request wins) into the transport
/// header map.
fn live_merge_headers(
  client_headers : Map[@http.CaseInsensitiveString, String],
  request_headers : Map[@http.CaseInsensitiveString, String],
) -> Map[@http.CaseInsensitiveString, String] {
  let out : Map[@http.CaseInsensitiveString, String] = Map([])
  for k, v in client_headers {
    out[k] = v
  }
  for k, v in request_headers {
    out[k] = v
  }
  out
}

///|
fn live_connect_timeout_error(
  request : HttpClientRequest,
  full_url : String,
  connect_ms : Int32?,
) -> HttpClientError {
  TransportError(
    method_=request.http_method,
    url=full_url,
    description="connect timed out after \{connect_ms.unwrap_or(0)} ms",
  )
}

///|
/// Open a pooled connection on a slot granted by the pool.
async fn live_pool_open(
  pool : ConnPool[LiveConn],
  key : String,
  url : Url,
  transport : LiveClientTransport,
  request : HttpClientRequest,
  full_url : String,
  connect_ms : Int32?,
) -> Result[PoolEntry[LiveConn], HttpClientOutcome] noraise {
  let opened = @async.handle_cancellation(() => {
    match connect_ms {
      None => Some(live_open_pooled_connection(url, transport))
      Some(ms) =>
        @async.with_timeout_opt(ms, () => {
          live_open_pooled_connection(url, transport)
        })
    }
  }) catch {
    err => {
      pool.free_slot(key)
      return Err(Failure(live_transport_error(request, full_url, err)))
    }
  }
  match opened {
    None => {
      pool.free_slot(key)
      Err(Interrupted(UserRequested("HttpClient::live connect cancelled")))
    }
    Some(None) => {
      pool.free_slot(key)
      Err(Failure(live_connect_timeout_error(request, full_url, connect_ms)))
    }
    Some(Some(conn)) => Ok(pool.register(key, conn))
  }
}

///|
/// Request options shared by the attempts of one pooled exchange.
priv struct LivePooledRequest {
  url : Url
  full_url : String
  req_path : String
  headers : Map[@http.CaseInsensitiveString, String]
  keep_alive : Bool
  request : HttpClientRequest
}

///|
/// One exchange on a pooled connection. `Err` carries the failure of a
/// reused connection that broke before any response arrived.
async fn live_pooled_attempt(
  pool : ConnPool[LiveConn],
  options : HttpClientPoolOptions,
  entry : PoolEntry[LiveConn],
  reused : Bool,
  req : LivePooledRequest,
  scope : @Async.AsyncScope?,
  max_response_size : Int64?,
) -> Result[HttpClientOutcome, HttpClientOutcome] noraise {
  let reusable : Ref[Bool] = { val: false, }
  let hint : Ref[Int64?] = { val: None, }
  let threshold_ms = duration_ms_or(
    Some(options.keep_alive_timeout_threshold),
    0L,
  )
  let max_idle_ms = duration_ms_or(Some(options.max_idle_timeout), pool_never)
  let done = LiveDone::new(
    clean => {
      if clean && reusable.val {
        pool.release(entry, true, idle_timeout_ms?=hint.val)
      } else {
        pool.release(entry, false)
      }
    },
    detach=() => {
      // an upgraded connection belongs to its response, never to the pool
      pool.detach(entry)
      () => entry.conn.close()
    },
  )
  let conn = entry.conn.conn
  let request = req.request
  let sent = @async.handle_cancellation(() => {
    conn.request(
      to_core_method(request.http_method),
      req.req_path,
      extra_headers=req.headers,
    )
  }) catch {
    err => {
      done.fire(false)
      let out : HttpClientOutcome = Failure(
        live_transport_error(request, req.full_url, err),
      )
      return if reused && live_stale_error(err) { Err(out) } else { Ok(out) }
    }
  }
  guard sent is Some(_) else {
    done.fire(false)
    return Ok(Interrupted(UserRequested("HttpClient::live request cancelled")))
  }
  let stale : Ref[Bool] = { val: false, }
  let out = execute_live_connection(
    conn,
    request,
    req.full_url,
    scope,
    max_response_size,
    done,
    on_head=head => {
      reusable.val = req.keep_alive &&
        live_response_reusable(request.http_method, head.code, head.headers)
      hint.val = live_keep_alive_hint_ms(
        head.headers,
        threshold_ms,
        max_idle_ms,
      )
    },
    stale~,
  )
  if reused && stale.val {
    Err(out)
  } else {
    Ok(out)
  }
}

///|
/// Run a request through `pool`: reuse an idle connection to the origin
/// (probing it first) or open one, and retry an idempotent request once on
/// a fresh connection when a reused one turns out to be stale.
async fn live_pooled_execute(
  pool : HttpClientPool,
  transport : LiveClientTransport,
  req : LivePooledRequest,
  scope : @Async.AsyncScope?,
  max_response_size : Int64?,
  connect_ms : Int32?,
) -> HttpClientOutcome noraise {
  let p = pool.pool
  let request = req.request
  let key = live_pool_key(req.url, transport)
  let retryable = live_retryable(request)
  let mut fresh = false
  for ;; {
    let grant = @async.handle_cancellation(() => p.acquire(key, fresh~)) catch {
      _ => None
    }
    let (entry, reused) = match grant {
      None | Some(None) =>
        return Interrupted(
          UserRequested("HttpClient::live connection wait cancelled"),
        )
      Some(Some(Closed)) =>
        return Failure(
          TransportError(
            method_=request.http_method,
            url=req.full_url,
            description="HttpClient connection pool is closed",
          ),
        )
      Some(Some(Reused(e))) => {
        // a retry must not land on another pooled connection, even one
        // handed over by a finishing request
        let probe = if fresh {
          Some(true)
        } else {
          @async.handle_cancellation(() => e.conn.is_stale()) catch {
            _ => Some(true)
          }
        }
        match probe {
          None => {
            p.release(e, false)
            return Interrupted(
              UserRequested("HttpClient::live connection wait cancelled"),
            )
          }
          Some(false) => (e, true)
          Some(true) => {
            p.drop_keep_slot(e)
            match
              live_pool_open(
                p,
                key,
                req.url,
                transport,
                request,
                req.full_url,
                connect_ms,
              ) {
              Ok(e) => (e, false)
              Err(out) => return out
            }
          }
        }
      }
      Some(Some(Slot)) =>
        match
          live_pool_open(
            p,
            key,
            req.url,
            transport,
            request,
            req.full_url,
            connect_ms,
          ) {
          Ok(e) => (e, false)
          Err(out) => return out
        }
    }
    match
      live_pooled_attempt(
        p,
        pool.options,
        entry,
        reused,
        req,
        scope,
        max_response_size,
      ) {
      Ok(out) => return out
      Err(out) => {
        if retryable && !fresh {
          fresh = true
          continue
        }
        return out
      }
    }
  }
}

///|
/// Live HTTP client backed by moonbitlang/core/async/http (native, wasm, and
/// js). Without a scope the response body is fully buffered before execute
/// returns; with a scope the body is streamed and the connection is released
/// once the body has been read to the end, or closed when the scope closes
/// first.
///
/// - `pool`: keep-alive connection pool (see `HttpClientPool`). Without one
///   every request opens and closes its own connection. With one,
///   connections are reused per origin, limited and queued per
///   `HttpClientPoolOptions`; a connection is only reused after a response
///   that was read to the end, did not ask to close and was not cut short by
///   an error or cancellation, and an idle connection is probed before reuse.
///   An idempotent request (GET, HEAD, OPTIONS, TRACE, PUT, DELETE, QUERY)
///   with an empty or in-memory body whose reused connection fails before
///   any response arrives is retried once on a new connection. The pool is
///   ignored on js, where `fetch` pools connections itself.
/// - `headers`: sent with every request (request headers win).
/// - `proxy_url` (+ `proxy_username` / `proxy_password`): HTTP proxy.
/// - `verify_tls` (default true) / `custom_ca_pem_path`: TLS certificate
///   verification for https URLs. Proxy and TLS options are native/wasm only:
///   on js a client using them fails every request with `TransportError`.
/// - `connect_timeout`: bounds DNS, TCP connect, the proxy tunnel and TLS
///   setup; expiry fails with `TransportError`. Use `HttpClient::timeout`
///   to bound a whole exchange.
/// - `max_response_size`: a response whose declared `Content-Length` exceeds
///   it fails with `DecodeError` before its body is read; a buffered body that
///   grows past it fails the same way, and a streamed body fails its stream.
///
/// A request with an `Upgrade` header (`HttpClientRequest::upgrade`) is sent
/// with `Connection: Upgrade`; a `101 Switching Protocols` answer hands its
/// connection over through `HttpClientResponse::upgrade` (detached from the
/// pool). On js such requests fail with `TransportError` up front.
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
  pool? : HttpClientPool,
) -> HttpClient {
  let client_headers = match headers {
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
  let pool = if live_pool_supported() { pool } else { None }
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
    let extra_headers = live_merge_headers(
      client_headers,
      to_core_headers(
        live_body_headers(request, live_userinfo_headers(url, request.headers)),
        omit_content_length=omit_cl,
      ),
    )
    // An upgrade request (`HttpClientRequest::upgrade`) announces it in
    // `Connection` (the header map above drops the request's own).
    let upgrading = request.headers.get("upgrade") is Some(_)
    if upgrading {
      if live_upgrade_unsupported() is Some(msg) {
        return Failure(
          TransportError(
            method_=request.http_method,
            url=full_url,
            description=msg,
          ),
        )
      }
      extra_headers[@http.CaseInsensitiveString("Connection")] = "Upgrade"
    }
    if pool is Some(pool) {
      let keep_alive = !live_header_has_token(
        request.headers.get("connection"),
        "close",
      )
      if !upgrading {
        extra_headers[@http.CaseInsensitiveString("Connection")] = if keep_alive {
          "keep-alive"
        } else {
          "close"
        }
      }
      return live_pooled_execute(
        pool,
        transport,
        {
          url,
          full_url,
          req_path,
          headers: extra_headers,
          keep_alive,
          request,
        },
        scope,
        max_response_size,
        connect_ms,
      )
    }
    // Connect and send the request head, bounded by the connect timeout.
    let opened = @async.handle_cancellation(() => {
      let open = async fn() {
        let conn = live_open_connection(url.origin(), Map([]), transport)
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
        Failure(live_connect_timeout_error(request, full_url, connect_ms))
      Some(Some(conn)) =>
        execute_live_connection(
          conn,
          request,
          full_url,
          scope,
          max_response_size,
          LiveDone::new(_ => conn.close(), detach=() => () => conn.close()),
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
/// Layer providing the live HTTP client under HttpClient::tag(), with a
/// keep-alive connection pool (`pool`, default
/// `HttpClientPoolOptions::new()`) that is closed with the layer's scope
/// (Effect `NodeHttpClient.layerUndici`). `pool=None` opens a connection
/// per request. With `group`, idle connections are also evicted in the
/// background (see `HttpClientPool::scoped`).
pub fn[E] HttpClient::layer_live(
  headers? : Headers,
  pool~ : HttpClientPoolOptions? = Some(HttpClientPoolOptions::new()),
  group? : @async.TaskGroup,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context(fn(_input, scope) {
    let client = match pool {
      Some(options) =>
        HttpClient::live(
          headers?,
          pool=HttpClientPool::scoped(scope, options~, group?),
        )
      None => HttpClient::live(headers?)
    }
    Success(@Layer.Context::make(http_client_tag, client))
  })
}
