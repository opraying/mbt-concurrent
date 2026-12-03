/// - **Overlay**: raii-async — Native and Wasm live HTTP server backed by moonbitlang/core/async/http and socket.

///|
fn from_core_method(m : @http.RequestMethod) -> HttpMethod? {
  match m {
    Get => Some(Get)
    Post => Some(Post)
    Put => Some(Put)
    Delete => Some(Delete)
    Patch => Some(Patch)
    Head => Some(Head)
    Options => Some(Options)
    Trace => Some(Trace)
    Extension(s) => HttpMethod::parse(s)
    Connect => None
  }
}

///|
fn to_core_cookie(c : Cookie) -> @http.Cookie {
  let opts = c.options.unwrap_or(CookieOptions::new())
  let expires_raw : String? = match opts.expires {
    Some(ms) => Some(Headers::format_http_date(ms))
    None => None
  }
  let max_age : Int64? = match opts.max_age {
    Some(d) =>
      match d.to_millis() {
        Some(ms) => Some(ms / 1000L)
        None => None
      }
    None => None
  }
  let extensions : Array[String] = []
  if opts.same_site is Some(ss) {
    match ss {
      Lax => extensions.push("SameSite=Lax")
      Strict => extensions.push("SameSite=Strict")
      NoRestriction => extensions.push("SameSite=None")
    }
  }
  if opts.partitioned {
    extensions.push("Partitioned")
  }
  if opts.priority is Some(p) {
    match p {
      Low => extensions.push("Priority=Low")
      Medium => extensions.push("Priority=Medium")
      High => extensions.push("Priority=High")
    }
  }
  @http.Cookie::Cookie(
    c.name,
    c.value_encoded,
    path?=opts.path,
    expires_raw?,
    max_age?,
    domain?=opts.domain,
    secure=opts.secure,
    http_only=opts.http_only,
    extensions~,
  )
}

///|
fn to_core_cookies(cookies : Cookies) -> Array[@http.Cookie] {
  cookies.to_array().map(to_core_cookie)
}

///|
fn server_request_body(
  conn : @http.ServerConnection,
  headers : Headers,
  http_method : HttpMethod,
  body_consumed : Ref[Bool],
  continue_pending : Ref[Bool],
  response_started : Ref[Bool],
  body_failed : Ref[Bool],
  max_body_size : Int64?,
  body_too_large : Ref[Bool],
) -> HttpBody {
  let has_explicit_len = headers.has("content-length") ||
    headers.has("transfer-encoding")
  if !http_method.has_body() && !has_explicit_len {
    body_consumed.val = true
    return Empty
  }
  let content_type = headers
    .get("content-type")
    .unwrap_or("application/octet-stream")
  let content_length : Int64? = match headers.get("content-length") {
    Some(raw) => parse_digits(trim_str(raw))
    None => None
  }
  if content_length == Some(0L) {
    body_consumed.val = true
    return Empty
  }
  let stream : @Stream.Stream[Bytes, HttpBodyError] = @Stream.Stream::from_pull((
      _scope,
      _tg,
    ) => {
      let done : Ref[Bool] = { val: false, }
      let received : Ref[Int64] = { val: 0L, }
      @Stream.Pull::new(async fn() {
        if done.val {
          return End
        }
        // RFC 9110 10.1.1: a client that sent `Expect: 100-continue` may be
        // waiting for an interim response before it transmits the body, so
        // send `100 Continue` the first time the application pulls the body
        // (only possible while the final response has not started yet).
        if continue_pending.val && !response_started.val {
          continue_pending.val = false
          let sent = @async.handle_cancellation(() => {
            conn.send_response(100, "Continue")
            conn.end_response()
          }) catch {
            err => {
              done.val = true
              body_failed.val = true
              return Halt(
                @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
              )
            }
          }
          if sent is None {
            done.val = true
            body_failed.val = true
            return Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("HttpServerRequest stream cancelled"),
              ),
            )
          }
        }
        let res = @async.handle_cancellation(() => conn.read()) catch {
          @io.ReaderError::_ as err => {
            done.val = true
            body_consumed.val = true
            body_failed.val = true
            return Halt(
              @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
            )
          }
          err => {
            done.val = true
            body_consumed.val = true
            body_failed.val = true
            return Halt(
              @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
            )
          }
        }
        match res {
          None => {
            done.val = true
            body_consumed.val = true
            body_failed.val = true
            Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("HttpServerRequest stream cancelled"),
              ),
            )
          }
          Some(Some(chunk)) => {
            received.val = received.val + chunk.length().to_int64()
            if max_body_size is Some(limit) && received.val > limit {
              done.val = true
              body_consumed.val = true
              body_failed.val = true
              body_too_large.val = true
              return Halt(@Concurrent.Cause::fail(TooLarge(limit)))
            }
            Emit([chunk])
          }
          Some(None) => {
            done.val = true
            body_consumed.val = true
            End
          }
        }
      })
    },
  )
  StreamBody(stream, content_type~, content_length~)
}

///|
fn response_wire_map(
  response : HttpServerResponse,
  content_length~ : Int64?,
) -> Map[@http.CaseInsensitiveString, String] {
  let out : Map[@http.CaseInsensitiveString, String] = Map([])
  for entry in response.wire_headers().to_array() {
    let k = entry.0
    if k == "host" ||
      k == "transfer-encoding" ||
      k == "content-length" ||
      k == "set-cookie" {
      continue
    }
    out[@http.CaseInsensitiveString(k)] = entry.1
  }
  if content_length is Some(n) {
    out[@http.CaseInsensitiveString("content-length")] = n.to_string()
  }
  out
}

///|
/// Whether the comma-separated header `name` contains `token`
/// (ASCII case-insensitive).
fn header_has_token(headers : Headers, name : String, token : String) -> Bool {
  guard headers.get(name) is Some(raw) else { return false }
  for part in raw.split(",") {
    if trim_str(part.to_owned()).to_lower() == token {
      return true
    }
  }
  false
}

///|
/// Send an empty error response announcing `Connection: close`; failures to
/// write are ignored because the caller closes the connection anyway.
async fn reject_live_request(
  conn : @http.ServerConnection,
  status : Int32,
) -> Unit {
  let extra_headers : Map[@http.CaseInsensitiveString, String] = Map([])
  extra_headers[@http.CaseInsensitiveString("connection")] = "close"
  conn.send_response(status, HttpStatus::reason_phrase(status), extra_headers~) catch {
    _ => return
  }
  conn.end_response() catch {
    _ => ()
  }
}

///|
/// Write `response` to `conn`. Returns `false` when the connection must not
/// be reused: a streamed body failed or was interrupted part-way, so the
/// message could not be framed completely (the peer must observe an aborted
/// connection instead of a truncated body that looks complete).
async fn send_live_response(
  conn : @http.ServerConnection,
  http_method : HttpMethod,
  response : HttpServerResponse,
  close~ : Bool,
  announce_keep_alive~ : Bool = false,
) -> Bool {
  let reason = response.status_text.unwrap_or(
    HttpStatus::reason_phrase(response.status),
  )
  let cookies = to_core_cookies(response.cookies)
  let with_close = (extra_headers : Map[@http.CaseInsensitiveString, String]) => {
    if close {
      extra_headers[@http.CaseInsensitiveString("connection")] = "close"
    } else if announce_keep_alive {
      extra_headers[@http.CaseInsensitiveString("connection")] = "keep-alive"
    }
    extra_headers
  }
  if response.omits_body(http_method) {
    let head_content_length : Int64? = if http_method is Head &&
      !HttpStatus::omits_body(response.status) {
      match response.body {
        Empty => Some(0L)
        BytesBody(bytes, ..) => Some(bytes.length().to_int64())
        StreamBody(_, content_length~, ..) => content_length
      }
    } else {
      None
    }
    let extra_headers = with_close(
      response_wire_map(response, content_length=head_content_length),
    )
    conn.send_response(response.status, reason, extra_headers~, cookies~)
    conn.end_response()
    return true
  }
  match response.body {
    Empty => {
      let extra_headers = with_close(
        response_wire_map(response, content_length=Some(0L)),
      )
      conn.send_response(response.status, reason, extra_headers~, cookies~)
      conn.end_response()
      true
    }
    BytesBody(bytes, ..) => {
      let extra_headers = with_close(
        response_wire_map(
          response,
          content_length=Some(bytes.length().to_int64()),
        ),
      )
      conn.send_response(response.status, reason, extra_headers~, cookies~)
      if bytes.length() > 0 {
        conn.write(bytes[:])
      }
      conn.end_response()
      true
    }
    StreamBody(stream, content_length~, ..) => {
      let extra_headers = with_close(
        response_wire_map(response, content_length~),
      )
      conn.send_response(response.status, reason, extra_headers~, cookies~)
      let streamed = stream.run_for_each(async fn(chunk) {
        if chunk.length() > 0 {
          let wrote = @async.handle_cancellation(() => {
            conn.write(chunk[:])
            conn.flush_partial_data()
          }) catch {
            err => return Failure(StreamError(@debug.to_string(err)))
          }
          if wrote is None {
            return Interrupted(
              UserRequested("HttpServerResponse stream write cancelled"),
            )
          }
        }
        Success(())
      })
      guard streamed is Success(_) else {
        // Do NOT terminate the chunked body: `end_response` would emit the
        // final `0\r\n\r\n` chunk and the client would accept a truncated
        // body as complete. Abort the connection instead.
        conn.close()
        return false
      }
      conn.end_response()
      true
    }
  }
}

///|
/// Handle one request on a keep-alive connection. Returns whether the
/// connection may be reused for the next request.
async fn handle_live_connection_request(
  app : HttpApp,
  req_hdr : @http.RequestHeader,
  conn : @http.ServerConnection,
  tcp : @socket.Tcp,
  max_body_size : Int64?,
  draining~ : () -> Bool = () => false,
  http10~ : Bool = false,
  ws_group? : @async.TaskGroup,
  on_websocket~ : (@Net.WebSocketConn) -> Unit = _ => (),
) -> Bool {
  let headers = from_core_headers(req_hdr.headers)
  // RFC 9112 6.1 / 6.3: a message carrying both Transfer-Encoding and
  // Content-Length is a request-smuggling vector; reject it and close.
  if headers.has("transfer-encoding") && headers.has("content-length") {
    reject_live_request(conn, 400)
    live_linger_drain(tcp)
    return false
  }
  // A declared body larger than the limit is refused before it is read.
  if max_body_size is Some(limit) &&
    headers.get("content-length") is Some(raw) &&
    parse_digits(trim_str(raw)) is Some(declared) &&
    declared > limit {
    reject_live_request(conn, 413)
    live_linger_drain(tcp)
    return false
  }
  let http_method = match from_core_method(req_hdr.meth) {
    Some(m) => m
    None => {
      conn.skip_request_body() catch {
        _ => return false
      }
      conn.send_response(405, "Method Not Allowed")
      conn.end_response()
      return true
    }
  }
  // RFC 9112 9.3: an HTTP/1.0 connection persists only when the client asks
  // for it with `Connection: keep-alive` (the response then confirms it).
  let client_close = header_has_token(headers, "connection", "close") ||
    (http10 && !header_has_token(headers, "connection", "keep-alive"))
  let body_consumed : Ref[Bool] = { val: false, }
  let continue_pending : Ref[Bool] = {
    val: header_has_token(headers, "expect", "100-continue"),
  }
  let response_started : Ref[Bool] = { val: false, }
  let body_failed : Ref[Bool] = { val: false, }
  let body_too_large : Ref[Bool] = { val: false, }
  let body = server_request_body(
    conn, headers, http_method, body_consumed, continue_pending, response_started,
    body_failed, max_body_size, body_too_large,
  )
  let remote_address = conn.client_addr().to_string()
  let request = HttpServerRequest::make(
    http_method,
    req_hdr.path,
    headers~,
    body~,
    remote_address~,
  )
  let upgrade : Ref[LiveUpgrade] = { val: NotUpgraded, }
  let request = match ws_group {
    Some(group) =>
      request.with_upgrader({
        available: () => upgrade.val is NotUpgraded,
        draining,
        http10,
        has_body: !(body is Empty),
        refuse: async fn(status, reason, extra) noraise {
          upgrade.val = Rejected
          reject_live_upgrade(conn, http_method, status, reason, extra)
        },
        switch_protocols: async fn(extra, drain_body) noraise {
          live_switch_protocols(
            conn,
            upgrade,
            request,
            extra,
            drain_body~,
            body_pending=!(body is Empty) && !body_consumed.val,
            send_continue=continue_pending.val && !response_started.val,
            max_body_size~,
          )
        },
        group,
        adopt_websocket: ws => {
          upgrade.val = Upgraded(ws)
          on_websocket(ws)
        },
      })
    None => request
  }
  let outcome = run_app(app, request)
  match upgrade.val {
    NotUpgraded => ()
    // the upgrade was refused and answered: the connection is done
    Rejected => return false
    Upgraded(ws) => {
      finish_live_websocket(ws, outcome)
      return false
    }
    Switched(socket) => {
      socket.close()
      return false
    }
  }
  let response = match outcome {
    // The body parse failure was caused by the size limit: report 413.
    Failure(RequestParseError(..))
    | FailureWithCleanup(RequestParseError(..), _) if body_too_large.val =>
      HttpServerResponse::empty(status=413)
    Success(resp) => resp
    Failure(err) | FailureWithCleanup(err, _) => err.to_response()
    Defect(_) => HttpServerResponse::empty(status=500)
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      HttpServerResponse::empty(status=503)
  }
  let response = match request.run_pre_response_handlers(response) {
    Success(resp) => resp
    Failure(err) | FailureWithCleanup(err, _) => err.to_response()
    Defect(_) => HttpServerResponse::empty(status=500)
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      HttpServerResponse::empty(status=503)
  }
  let body_unread = !(body is Empty) && !body_consumed.val
  // When the client is still waiting for `100 Continue` it may never send
  // the body, so draining it could hang: close after the response instead.
  // A body that failed to parse (malformed chunk, early EOF) leaves the
  // connection unframed, so it can never be reused.
  // A draining server answers the request in flight with `Connection: close`.
  let keep_alive = !client_close &&
    !draining() &&
    !body_failed.val &&
    !(body_unread && continue_pending.val) &&
    !header_has_token(response.headers, "connection", "close")
  response_started.val = true
  if !send_live_response(
      conn,
      http_method,
      response,
      close=!keep_alive,
      announce_keep_alive=http10,
    ) {
    return false
  }
  if !keep_alive {
    // Unread request bytes would turn the close into a reset that can destroy
    // the response before the client reads it (e.g. a 413 for a body that
    // grew past the limit): drain them first, bounded.
    if (body_too_large.val || body_unread) && !continue_pending.val {
      live_linger_drain(tcp)
    }
    return false
  }
  // Discard the unread request body only after the response went out, so a
  // client that is still uploading gets an early answer (e.g. 401/413).
  if !(body is Empty) && !body_consumed.val {
    conn.skip_request_body() catch {
      _ => return false
    }
  }
  true
}

///|
/// Whether the request on a connection switched protocols.
priv enum LiveUpgrade {
  NotUpgraded
  /// The upgrade was refused (and answered) or failed part-way.
  Rejected
  /// The connection was switched and handed over as a raw socket.
  Switched(@Net.Socket)
  /// A WebSocket runs over the switched connection.
  Upgraded(@Net.WebSocketConn)
}

///|
/// Answer a refused upgrade with `status`, `reason` as text and
/// `Connection: close`.
async fn reject_live_upgrade(
  conn : @http.ServerConnection,
  http_method : HttpMethod,
  status : Int32,
  reason : String,
  headers : Array[(String, String)],
) -> Unit noraise {
  let response = HttpServerResponse::text(
    reason,
    status~,
    headers=Headers::from_input(headers[:]),
  )
  let _ = @async.handle_cancellation(() => {
    ignore(send_live_response(conn, http_method, response, close=true))
  }) catch {
    _ => None
  }
}

///|
/// A byte Socket over a connection in passthrough mode (after 101).
fn live_passthrough_socket(conn : @http.ServerConnection) -> @Net.Socket {
  let closed : Ref[Bool] = { val: false, }
  // Completed by `close`: closing the connection does not wake a pending
  // read, so every read races this signal and ends with EOF once the socket
  // is closed (for example by `end()` from a channel whose input finished).
  // Upstream issue: docs/UPSTREAM_ISSUES.md#u1.
  let closed_signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let addr = conn.client_addr()
  @Net.Socket::make(
    read=() => {
      if closed.val {
        return Success(None)
      }
      let got : Ref[Bytes??] = { val: None, }
      let res = @async.handle_cancellation(() => {
        @async.with_task_group(group => {
          group.spawn_bg(no_wait=true, () => {
            ignore(closed_signal.wait())
            group.return_immediately()
          })
          got.val = Some(conn.read())
          group.return_immediately()
        })
      }) catch {
        err =>
          return if closed.val {
            Success(None)
          } else {
            Failure(ReadError(@debug.to_string(err)))
          }
      }
      match (res, got.val) {
        (None, _) =>
          Interrupted(UserRequested("upgraded connection read cancelled"))
        (Some(_), Some(chunk)) => Success(chunk)
        // woken by close
        (Some(_), None) => Success(None)
      }
    },
    write=bytes => {
      let res = @async.handle_cancellation(() => conn.write(bytes[:])) catch {
        err => return Failure(WriteError(@debug.to_string(err)))
      }
      match res {
        Some(_) => Success(())
        None =>
          Interrupted(UserRequested("upgraded connection write cancelled"))
      }
    },
    close=() => {
      if !closed.val {
        closed.val = true
        conn.close()
        ignore(closed_signal.succeed(()))
      }
    },
    is_closed=() => closed.val,
    remote_address=@Net.SocketAddress::make(
      addr.ip.to_string(),
      addr.port.to_int(),
    ),
  )
}

///|
/// Raised when the unread body of an upgrade request exceeds the limit.
priv suberror LiveUpgradeBodyTooLarge {
  LiveUpgradeBodyTooLarge
}

///|
/// Discard the unread body of an upgrade request (at most `limit` bytes),
/// first sending `100 Continue` when the client waits for it.
async fn drain_live_upgrade_body(
  conn : @http.ServerConnection,
  send_continue : Bool,
  limit : Int64?,
) -> Unit {
  if send_continue {
    conn.send_response(100, "Continue")
    conn.end_response()
  }
  let mut drained = 0L
  while conn.read() is Some(chunk) {
    drained = drained + chunk.length().to_int64()
    if limit is Some(max) && drained > max {
      raise LiveUpgradeBodyTooLarge
    }
  }
}

///|
/// The live server's protocol switch: discard an unread request body (when
/// `drain_body`), answer `101 Switching Protocols` with `headers` (later
/// entries win), put the connection in passthrough mode and hand it over.
async fn live_switch_protocols(
  conn : @http.ServerConnection,
  state : Ref[LiveUpgrade],
  request : HttpServerRequest,
  headers : Array[(String, String)],
  drain_body~ : Bool,
  body_pending~ : Bool,
  send_continue~ : Bool,
  max_body_size~ : Int64?,
) -> @Concurrent.Outcome[@Net.Socket, HttpServerError] noraise {
  guard state.val is NotUpgraded else {
    return Failure(
      request.upgrade_error("the connection was already upgraded or answered"),
    )
  }
  let failed = (err : Error) => {
    HttpServerError::InternalError(
      method_=request.http_method,
      url=request.url,
      description="protocol upgrade failed: \{@debug.to_string(err)}",
    )
  }
  if drain_body && body_pending {
    let drained = @async.handle_cancellation(() => {
      drain_live_upgrade_body(conn, send_continue, max_body_size)
    }) catch {
      LiveUpgradeBodyTooLarge => {
        state.val = Rejected
        reject_live_upgrade(
          conn,
          request.http_method,
          413,
          "request body too large",
          [],
        )
        return Failure(
          RequestParseError(
            method_=request.http_method,
            url=request.url,
            description="request body too large",
            body_too_large=true,
          ),
        )
      }
      err => {
        state.val = Rejected
        return Failure(failed(err))
      }
    }
    guard drained is Some(_) else {
      state.val = Rejected
      return Interrupted(UserRequested("HttpServerRequest upgrade cancelled"))
    }
  }
  let extra : Map[@http.CaseInsensitiveString, String] = Map([])
  for pair in headers {
    extra[@http.CaseInsensitiveString(pair.0)] = pair.1
  }
  // From here on a failure leaves the connection in an unknown state.
  state.val = Rejected
  let sent = @async.handle_cancellation(() => {
    conn.send_response(101, "Switching Protocols", extra_headers=extra)
    conn.end_response()
    conn.enter_passthrough_mode()
  }) catch {
    err => return Failure(failed(err))
  }
  guard sent is Some(_) else {
    return Interrupted(UserRequested("HttpServerRequest upgrade cancelled"))
  }
  let socket = live_passthrough_socket(conn)
  state.val = Switched(socket)
  Success(socket)
}

///|
/// After the handler of an upgraded request returned: close the WebSocket
/// with 1000 (1011 when the handler failed, 1001 when it was interrupted),
/// waiting for the close handshake at most for the connection's close
/// timeout.
async fn finish_live_websocket(
  ws : @Net.WebSocketConn,
  outcome : HttpServerOutcome,
) -> Unit {
  if !ws.is_closed() {
    let (code, reason) = match outcome {
      Success(_) => (1000, "")
      Interrupted(_) | InterruptedWithCleanup(_, _) =>
        (1001, "server shutting down")
      _ => (1011, "internal error")
    }
    let _ = @async.protect_from_cancel(() => {
      ignore(ws.send_close(code~, reason~))
    }) catch {
      _ => ()
    }
  }
  ws.close()
}

///|
/// Shutdown: send Close 1001 to every upgraded WebSocket and wait for their
/// close handshakes, at most `drain_ms` (2 s when draining is disabled).
async fn close_live_websockets(
  state : LiveServerState,
  drain_ms : Int32,
) -> Unit {
  let open = state.websockets.values().collect()
  if open.is_empty() {
    return
  }
  let limit = if drain_ms > 0 { drain_ms } else { 2000 }
  let _ = @async.with_timeout_opt(limit, () => {
    @async.with_task_group(group => {
      for ws in open {
        group.spawn_bg(allow_failure=true, () => {
          ignore(ws.send_close(code=1001, reason="server shutting down"))
        })
      }
    })
  }) catch {
    _ => None
  }
}

///|
/// Limits enforced on every connection of one live server (durations in
/// milliseconds), resolved from `HttpServerOptions`.
priv struct LiveLimits {
  idle_ms : Int32?
  header_ms : Int32?
  max_header_size : Int32
  max_header_count : Int32
  max_body_size : Int64?
}

///|
fn LiveLimits::from_options(options : HttpServerOptions) -> LiveLimits {
  {
    idle_ms: duration_to_timeout_ms(options.idle_timeout),
    header_ms: duration_to_timeout_ms(options.header_read_timeout),
    max_header_size: if options.max_header_size < 64 {
      64
    } else {
      options.max_header_size
    },
    max_header_count: if options.max_header_count < 0 {
      0
    } else {
      options.max_header_count
    },
    max_body_size: options.max_body_size,
  }
}

///|
/// How the pre-read of a request head ended.
priv enum LiveHeadScan {
  /// The complete head (up to its empty line) is buffered; `true` when the
  /// request line names HTTP/1.0 (persistent only on `Connection: keep-alive`).
  Complete(Bool)
  /// The head is larger than `max_header_size`.
  TooLarge
  /// The head has more than `max_header_count` header fields.
  TooManyFields
}

///|
/// Buffer the next request head on `tcp` without consuming it, and check it
/// against the size and field-count limits before the HTTP parser (which has
/// no limits of its own) reads it. The upstream parser splits lines on CRLF
/// only and stops at the first empty line, so the head ends at the first
/// CRLF CRLF. Raises `UnexpectedEof` when the peer closes first.
async fn scan_live_request_head(
  tcp : @socket.Tcp,
  max_size : Int32,
  max_fields : Int32,
) -> LiveHeadScan {
  let mut need = 1
  // Bytes already scanned, and CRLF line ends seen in them.
  let mut pos = 0
  let mut lines = 0
  let mut http10 = false
  for ;; {
    let view = tcp.peek_at_least(need)
    let avail = if view.length() < max_size { view.length() } else { max_size }
    let mut i = pos
    while i + 1 < avail {
      if view[i] == b'\r' && view[i + 1] == b'\n' {
        if i >= 2 && view[i - 2] == b'\r' && view[i - 1] == b'\n' {
          return Complete(http10)
        }
        if lines == 0 {
          http10 = request_line_is_http10(view, i)
        }
        lines = lines + 1
        // `lines - 1` header fields so far: the first line is the request line.
        if lines - 1 > max_fields {
          return TooManyFields
        }
        i = i + 2
      } else {
        i = i + 1
      }
    }
    pos = i
    if view.length() >= max_size {
      return TooLarge
    }
    need = view.length() + 1
  }
}

///|
/// Whether the request line ending at `end` (its CR) ends in `HTTP/1.0`.
fn request_line_is_http10(view : BytesView, end : Int32) -> Bool {
  let tag = b"HTTP/1.0"
  if end < tag.length() {
    return false
  }
  for k in 0..<tag.length() {
    if view[end - tag.length() + k] != tag[k] {
      return false
    }
  }
  true
}

///|
/// After a request head was rejected, discard what the client may still be
/// sending (at most 256 KiB, for at most 1 s) before the connection is
/// closed: closing a socket with unread input resets it, and the reset can
/// destroy the error response before the client reads it.
async fn live_linger_drain(tcp : @socket.Tcp) -> Unit {
  let _ = @async.with_timeout_opt(1000, () => {
    let mut drained = 0
    while drained < 262144 {
      guard tcp.read() is Some(chunk) else { break }
      drained = drained + chunk.length()
    }
  }) catch {
    _ => None
  }
}

///|
/// Run `f` bounded by `ms` (unbounded when `None`); `None` on timeout.
async fn[T] live_with_timeout(ms : Int32?, f : async () -> T) -> T? {
  match ms {
    None => Some(f())
    Some(ms) => @async.with_timeout_opt(ms, f)
  }
}

///|
/// Read the next request head on a connection. Returns `None` when the
/// connection should be closed: the peer closed it, it stayed idle past the
/// idle timeout, or the head was rejected (408 when it was not complete in
/// time, 431 when it is too large, 400/501/505 when it is malformed).
async fn read_live_request_head(
  conn : @http.ServerConnection,
  tcp : @socket.Tcp,
  limits : LiveLimits,
  first~ : Bool,
) -> (@http.RequestHeader, Bool)? {
  let mut http10 = false
  let started : Ref[Bool] = { val: false, }
  let wait_first_byte = async fn() {
    // Drop whatever the handler left of the previous body (no-op otherwise).
    conn.skip_request_body()
    ignore(tcp.peek_at_least(1))
    started.val = true
  }
  let scan = async fn() {
    scan_live_request_head(tcp, limits.max_header_size, limits.max_header_count)
  }
  let scanned : LiveHeadScan?? = try {
    if first {
      // A new connection must deliver its whole head within the head
      // timeout, counted from accept (falls back to the idle timeout).
      let ms = match limits.header_ms {
        Some(_) => limits.header_ms
        None => limits.idle_ms
      }
      Some(
        live_with_timeout(ms, () => {
          wait_first_byte()
          scan()
        }),
      )
    } else {
      match live_with_timeout(limits.idle_ms, wait_first_byte) {
        None => None
        Some(_) => Some(live_with_timeout(limits.header_ms, scan))
      }
    }
  } catch {
    // EOF, reset, or a transport error before the head was complete.
    _ => return None
  }
  match scanned {
    // Idle keep-alive connection (or a fresh one that never sent a byte).
    None | Some(None) if !started.val => return None
    None | Some(None) => {
      reject_live_request(conn, 408)
      live_linger_drain(tcp)
      return None
    }
    Some(Some(TooLarge)) | Some(Some(TooManyFields)) => {
      reject_live_request(conn, 431)
      live_linger_drain(tcp)
      return None
    }
    Some(Some(Complete(v))) => http10 = v
  }
  // The whole head is buffered: parsing it does not wait on the network.
  Some((conn.read_request(), http10)) catch {
    @io.ReaderError::_ => None
    @http.HttpProtocolError::HttpVersionNotSupported(_) => {
      reject_live_request(conn, 505)
      None
    }
    @http.HttpProtocolError::NotImplemented => {
      reject_live_request(conn, 501)
      None
    }
    _ => {
      reject_live_request(conn, 400)
      None
    }
  }
}

///|
/// Shared state of one live server's accept loop: shutdown flags and the
/// connection tasks that may be interrupted when a graceful drain starts.
priv struct LiveServerState {
  /// Set by `close`: stop accepting.
  closed : Ref[Bool]
  /// Set when shutdown starts: finish in-flight requests, read no new ones.
  mut draining : Bool
  /// Ids of connections currently waiting for a request head (idle keep-alive
  /// or nothing sent yet). They are cancelled when draining starts.
  idle : Map[Int32, Unit]
  /// Serving task of every open connection, by connection id.
  tasks : Map[Int32, @async.Task[Unit]]
  /// Upgraded WebSocket connections, by connection id; they are sent
  /// Close 1001 when shutdown starts.
  websockets : Map[Int32, @Net.WebSocketConn]
  /// Connections still being served.
  mut active : Int32
  mut next_id : Int32
}

///|
fn LiveServerState::new(closed : Ref[Bool]) -> LiveServerState {
  {
    closed,
    draining: false,
    idle: Map([]),
    tasks: Map([]),
    websockets: Map([]),
    active: 0,
    next_id: 0,
  }
}

///|
/// Start draining: no connection reads another request, and connections that
/// are idle between requests are closed right away.
fn LiveServerState::start_drain(self : LiveServerState) -> Unit {
  if self.draining {
    return
  }
  self.draining = true
  let idle = self.idle.keys().collect()
  self.idle.clear()
  for id in idle {
    if self.tasks.get(id) is Some(task) {
      task.cancel()
    }
  }
}

///|
/// Serve requests on one accepted connection until it must be closed.
async fn serve_live_connection(
  app : HttpApp,
  tcp : @socket.Tcp,
  limits : LiveLimits,
  state : LiveServerState,
  id : Int32,
) -> Unit {
  let conn = @http.ServerConnection(tcp)
  defer conn.close()
  defer state.idle.remove(id)
  defer state.websockets.remove(id)
  // An upgraded WebSocket runs its reader in this group while the handler
  // keeps the connection (and its max_connections slot) busy.
  @async.with_task_group(group => {
    let mut first = true
    while !state.draining {
      state.idle[id] = ()
      let head = read_live_request_head(conn, tcp, limits, first~)
      first = false
      state.idle.remove(id)
      guard head is Some((req_hdr, http10)) else { break }
      let keep = handle_live_connection_request(
        app,
        req_hdr,
        conn,
        tcp,
        limits.max_body_size,
        draining=() => state.draining,
        http10~,
        ws_group=group,
        on_websocket=ws => state.websockets[id] = ws,
      )
      if !keep {
        break
      }
    }
  })
}

///|
fn release_connection_slot(limit : @async.Semaphore?) -> Unit {
  if limit is Some(l) {
    l.release()
  }
}

///|
/// Wait for a free connection slot (when limited), then accept one client.
/// The slot is given back when accepting fails or is cancelled.
async fn accept_with_slot(
  accept : async () -> @socket.Tcp,
  limit : @async.Semaphore?,
) -> @socket.Tcp {
  if limit is Some(l) {
    l.acquire()
  }
  errdefer release_connection_slot(limit)
  accept()
}

///|
/// Whether an `accept` failure means the listening socket itself is unusable
/// (EBADF). Everything else (EMFILE/ENFILE when out of descriptors,
/// ECONNABORTED/EPROTO for a client that reset before being accepted, ENOBUFS,
/// a failed TCP_NODELAY on a dead peer, ...) concerns one connection or a
/// transient resource shortage, and must not stop the server.
fn live_accept_error_is_fatal(err : Error) -> Bool {
  err is @os_error.OsError(_, raw_code=9, ..)
}

///|
/// Next accept back-off delay: 5 ms doubling up to 1 s (like Go's net/http).
fn live_accept_backoff(prev : Int32) -> Int32 {
  if prev <= 0 {
    5
  } else if prev >= 500 {
    1000
  } else {
    prev * 2
  }
}

///|
/// Accept connections until the server is closed (`closed_signal`), serving
/// each one in its own task. A failing connection never brings the server
/// down, and a transient `accept` failure is retried with back-off; at most
/// `max_connections` connections are served concurrently when it is set.
///
/// The acceptor runs in its own task and is cancelled once `closed_signal`
/// completes, so shutdown never depends on a closed listener waking a pending
/// `accept`. When `drain_ms` is positive, in-flight requests then get up to
/// that long to finish (idle keep-alive connections are closed at once);
/// whatever still runs afterwards is cancelled.
/// Upstream issue: docs/UPSTREAM_ISSUES.md#u1.
async fn run_live_accept_loop(
  accept : async () -> @socket.Tcp,
  app : HttpApp,
  max_connections : Int32?,
  limits : LiveLimits,
  state : LiveServerState,
  drain_ms : Int32,
  closed_signal : @Async.Deferred[Unit, Unit],
) -> Unit {
  let limit : @async.Semaphore? = match max_connections {
    Some(n) => Some(@async.Semaphore(if n < 1 { 1 } else { n }))
    None => None
  }
  @async.with_task_group(group => {
    let acceptor = group.spawn(no_wait=true, async fn() {
      let mut backoff = 0
      while !state.closed.val {
        let accepted : @socket.Tcp? = Some(accept_with_slot(accept, limit)) catch {
          err => {
            if state.closed.val || @async.is_being_cancelled() {
              break
            }
            if live_accept_error_is_fatal(err) {
              raise err
            }
            backoff = live_accept_backoff(backoff)
            @async.sleep(backoff)
            None
          }
        }
        guard accepted is Some(tcp) else { continue }
        backoff = 0
        if state.closed.val {
          // closed while the connection was being accepted
          tcp.close()
          release_connection_slot(limit)
          break
        }
        let id = state.next_id
        state.next_id = id + 1
        state.active = state.active + 1
        let finished : Ref[Bool] = { val: false, }
        let task = group.spawn(allow_failure=true, async fn() {
          defer {
            finished.val = true
            state.active = state.active - 1
            state.tasks.remove(id)
            release_connection_slot(limit)
          }
          serve_live_connection(app, tcp, limits, state, id)
        })
        // Registered before shutdown can start, so a drain always sees it.
        if !finished.val {
          state.tasks[id] = task
        }
      }
    })
    ignore(closed_signal.wait())
    acceptor.cancel()
    close_live_websockets(state, drain_ms)
    if drain_ms > 0 {
      state.start_drain()
      let _ = @async.with_timeout_opt(drain_ms, () => {
        while state.active > 0 {
          @async.sleep(5)
        }
      })
    }
    group.return_immediately()
  })
}

///|
fn duration_to_timeout_ms(d : @Concurrent.Duration?) -> Int32? {
  guard d is Some(duration) else { return None }
  match duration.to_millis() {
    None => None
    Some(ms) if ms <= 0L => Some(1)
    Some(ms) if ms > 2147483647L => None
    Some(ms) => Some(ms.to_int())
  }
}

///|
async fn open_live_server(
  host : String,
  port : Int32,
  options : HttpServerOptions,
) -> @Concurrent.Outcome[HttpServer, HttpServerError] noraise {
  let limits = LiveLimits::from_options(options)
  let max_connections = options.max_connections
  let drain_ms : Int32 = match options.graceful_shutdown_timeout.to_millis() {
    Some(ms) if ms <= 0L => 0
    Some(ms) if ms > 2147483647L => 2147483647
    Some(ms) => ms.to_int()
    None => 2147483647
  }
  let addr_str = if host.contains(":") {
    "[\{host}]:\{port}"
  } else {
    "\{host}:\{port}"
  }
  let parsed = @socket.Addr::parse(addr_str) catch {
    err =>
      return Failure(
        ServeError("invalid address \{addr_str}: \{@debug.to_string(err)}"),
      )
  }
  let opened = @async.handle_cancellation(() => {
    @socket.TcpServer::TcpServer(parsed, reuse_addr=true)
  }) catch {
    err =>
      return Failure(
        ServeError("failed to bind \{addr_str}: \{@debug.to_string(err)}"),
      )
  }
  guard opened is Some(raw_server) else {
    return Interrupted(UserRequested("HttpServer::live cancelled"))
  }
  let bound : ServerAddress = {
    host: raw_server.addr.ip.to_string(),
    port: raw_server.addr.port.to_int(),
  }
  let closed : Ref[Bool] = { val: false, }
  // Completed by `close_fn`; wakes the accept loop's shutdown watcher.
  let closed_signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      raw_server.close()
      ignore(closed_signal.succeed(()))
    }
  }
  let serve_fn : async (HttpApp, @Async.AsyncScope) -> @Concurrent.Outcome[
    Unit,
    HttpServerError,
  ] noraise = (app, scope) => {
    let _ = scope.add_finalizer_or_run("HttpServer::live(\{bound})", _status => {
      close_fn()
      Ok(())
    })
    defer close_fn()
    let state = LiveServerState::new(closed)
    let accept = async fn() -> @socket.Tcp {
      let (tcp, _) = raw_server.accept()
      tcp
    }
    let res = @async.handle_cancellation(() => {
      if drain_ms <= 0 {
        run_live_accept_loop(
          accept, app, max_connections, limits, state, 0, closed_signal,
        )
      } else {
        // Graceful mode: the accept loop and its connections run shielded
        // from cancellation, so cancelling the serving fiber (or closing the
        // server) only closes the listener; the loop then drains in-flight
        // requests for up to `drain_ms` before cancelling the rest.
        @async.with_task_group(outer => {
          outer.spawn_bg(() => {
            @async.protect_from_cancel(() => {
              run_live_accept_loop(
                accept, app, max_connections, limits, state, drain_ms, closed_signal,
              )
            })
          })
          let _ = @async.handle_cancellation(() => closed_signal.wait())
          close_fn()
        })
      }
    }) catch {
      err =>
        return if closed.val {
          Success(())
        } else {
          Failure(ServeError(@debug.to_string(err)))
        }
    }
    match res {
      Some(_) => Success(())
      None => Interrupted(UserRequested("HttpServer::serve cancelled"))
    }
  }
  Success(HttpServer::make(bound, serve_fn, close=close_fn))
}
