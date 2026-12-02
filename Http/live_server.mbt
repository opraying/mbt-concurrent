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
      @Stream.Pull::new(async fn() {
        if done.val {
          return End
        }
        let res = @async.handle_cancellation(() => conn.read()) catch {
          @io.ReaderError::_ as err => {
            done.val = true
            body_consumed.val = true
            return Halt(
              @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
            )
          }
          err => {
            done.val = true
            body_consumed.val = true
            return Halt(
              @Concurrent.Cause::fail(StreamError(@debug.to_string(err))),
            )
          }
        }
        match res {
          None => {
            done.val = true
            body_consumed.val = true
            Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("HttpServerRequest stream cancelled"),
              ),
            )
          }
          Some(Some(chunk)) => Emit([chunk])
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
async fn send_live_response(
  conn : @http.ServerConnection,
  http_method : HttpMethod,
  response : HttpServerResponse,
) -> Unit {
  let reason = response.status_text.unwrap_or(
    HttpStatus::reason_phrase(response.status),
  )
  let cookies = to_core_cookies(response.cookies)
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
    let extra_headers = response_wire_map(
      response,
      content_length=head_content_length,
    )
    conn.send_response(response.status, reason, extra_headers~, cookies~)
    conn.end_response()
    return
  }
  match response.body {
    Empty => {
      let extra_headers = response_wire_map(response, content_length=Some(0L))
      conn.send_response(response.status, reason, extra_headers~, cookies~)
      conn.end_response()
    }
    BytesBody(bytes, ..) => {
      let extra_headers = response_wire_map(
        response,
        content_length=Some(bytes.length().to_int64()),
      )
      conn.send_response(response.status, reason, extra_headers~, cookies~)
      if bytes.length() > 0 {
        conn.write(bytes[:])
      }
      conn.end_response()
    }
    StreamBody(stream, content_length~, ..) => {
      let extra_headers = response_wire_map(response, content_length~)
      conn.send_response(response.status, reason, extra_headers~, cookies~)
      let _ = stream.run_for_each(async fn(chunk) {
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
      conn.end_response()
    }
  }
}

///|
async fn handle_live_connection_request(
  app : HttpApp,
  req_hdr : @http.RequestHeader,
  conn : @http.ServerConnection,
) -> Unit {
  let http_method = match from_core_method(req_hdr.meth) {
    Some(m) => m
    None => {
      conn.skip_request_body() catch {
        _ => ()
      }
      conn.send_response(405, "Method Not Allowed")
      conn.end_response()
      return
    }
  }
  let headers = from_core_headers(req_hdr.headers)
  let body_consumed : Ref[Bool] = { val: false, }
  let body = server_request_body(conn, headers, http_method, body_consumed)
  let remote_address = conn.client_addr().to_string()
  let request = HttpServerRequest::make(
    http_method,
    req_hdr.path,
    headers~,
    body~,
    remote_address~,
  )
  let outcome = run_app(app, request)
  if !(body is Empty) && !body_consumed.val {
    conn.skip_request_body() catch {
      _ => ()
    }
  }
  let response = match outcome {
    Success(resp) => resp
    Failure(err) | FailureWithCleanup(err, _) => err.to_response()
    Defect(_) => HttpServerResponse::empty(status=500)
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      HttpServerResponse::empty(status=503)
  }
  send_live_response(conn, http_method, response)
}

///|
async fn open_live_server(
  host : String,
  port : Int32,
  max_connections : Int32?,
) -> @Concurrent.Outcome[HttpServer, HttpServerError] noraise {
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
    @http.Server::Server(parsed, reuse_addr=true)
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
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      raw_server.close()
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
    let res = @async.handle_cancellation(() => {
      raw_server.run_forever(allow_failure=true, max_connections?, async fn(
        req_hdr,
        conn,
      ) {
        handle_live_connection_request(app, req_hdr, conn)
      })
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
