/// - **Overlay**: raii-async — MCP streamable HTTP server transport: POST + SSE, sessions, origin and header checks (Effect McpServer.layerHttp).

///|
/// Lower-case header carrying the streamable-HTTP session id.
pub const MCP_SESSION_ID_HEADER : String = "mcp-session-id"

///|
/// Lower-case header carrying the negotiated protocol revision.
pub const MCP_PROTOCOL_VERSION_HEADER : String = "mcp-protocol-version"

///|
/// The process-wide session-id source: `@Crypto.SecureRandom::system()`, created on
/// first use.
let session_random_cell : Ref[@Crypto.SecureRandom?] = Ref(None)

///|
fn session_random() -> @Crypto.SecureRandom {
  match session_random_cell.val {
    Some(r) => r
    None =>
      match @Crypto.SecureRandom::system() {
        Success(r) => {
          session_random_cell.val = Some(r)
          r
        }
        // Session ids are bearer credentials: never fall back to a predictable
        // generator.
        _ =>
          abort(
            "McpServer: no operating-system entropy source for session ids; pass session_id_generator",
          )
      }
  }
}

///|
/// A random RFC 4122 version-4 UUID from `@Crypto.SecureRandom::system()` (the
/// default HTTP session id generator). Session ids are bearer credentials for a
/// session, so they come from the operating system's entropy source (a ChaCha20
/// DRBG seeded and reseeded from `moonbitlang/core/env`'s `rand`) on every target;
/// where a target has no entropy source this aborts rather than issue predictable
/// ids, so pass a `session_id_generator` to `McpServer::http_router` there.
pub fn random_uuid_v4() -> String {
  session_random().uuid_v4()
}

///|
priv suberror HttpReject {
  HttpReject(Int32, McpError?)
}

///|
fn json_rpc_error_response(
  status : Int32,
  error : McpError,
  id : @Rpc.RequestId?,
) -> @Http.HttpServerResponse {
  @Http.HttpServerResponse::json(
    batch_response_to_json(ErrorResponse(id~, error~)),
    status~,
  )
}

///|
fn reject_response(
  status : Int32,
  error : McpError?,
  id : @Rpc.RequestId?,
) -> @Http.HttpServerResponse {
  match error {
    Some(e) => json_rpc_error_response(status, e, id)
    None => @Http.HttpServerResponse::empty(status~)
  }
}

///|
/// Media types of a header value, lower-cased and without parameters.
fn media_types(header : String?) -> Array[String] {
  match header {
    None => []
    Some(h) =>
      h
      .split(",")
      .map(part => {
        let t = match part.find(";") {
          Some(i) => part[:i]
          None => part
        }
        t.trim().to_owned().to_lower()
      })
      .filter(t => t != "")
      .to_array()
  }
}

///|
fn McpServer::version_strings(self : McpServer) -> Array[String] {
  self.protocols.map(p => p.to_string())
}

///|
/// Effect `selectHttpSession`: resolve the session header and validate the
/// protocol-version header against the configured and negotiated revisions.
fn McpServer::select_http_session(
  self : McpServer,
  headers : @Http.Headers,
  is_initialize : Bool,
) -> Session? raise HttpReject {
  let binding = match headers.get(MCP_SESSION_ID_HEADER) {
    None => None
    Some(sid) =>
      match self.http_sessions.get(sid) {
        Some(s) => {
          s.last_used = self.touch()
          Some(s)
        }
        None =>
          raise HttpReject(
            404,
            Some(
              McpError::invalid_request(
                "Unknown or expired MCP-Session-Id; send initialize without an MCP-Session-Id header to start a new session",
              ),
            ),
          )
      }
  }
  if !is_initialize && headers.get(MCP_PROTOCOL_VERSION_HEADER) is Some(h) {
    guard ProtocolVersion::parse(h) is Some(pv) && self.protocols.contains(pv) else {
      raise HttpReject(
        400,
        Some(unsupported_version_error(h, self.version_strings())),
      )
    }
    if binding is Some(s) &&
      s.version.requires_version_header() &&
      pv != s.version {
      raise HttpReject(
        400,
        Some(
          McpErrorBase(
            code=HEADER_MISMATCH_ERROR_CODE,
            message="MCP-Protocol-Version header '\{h}' does not match negotiated protocol version '\{s.version}'",
            data=None,
          ),
        ),
      )
    }
  }
  binding
}

///|
fn is_final_response(msg : JsonRpcMessage, id : @Rpc.RequestId) -> Bool {
  match msg {
    Response(id=rid, ..) => rid == id
    ErrorResponse(id=Some(rid), ..) => rid == id
    _ => false
  }
}

///|
fn sse_frame(msg : JsonRpcMessage) -> Bytes {
  @utf8.encode("data: \{batch_response_to_json(msg).stringify()}\n\n")
}

///|
fn session_headers(s : Session, with_id : Bool) -> @Http.Headers {
  let h = @Http.Headers::empty().set(
    MCP_PROTOCOL_VERSION_HEADER,
    s.version.to_string(),
  )
  match (with_id, s.http_session_id) {
    (true, Some(id)) => h.set(MCP_SESSION_ID_HEADER, id)
    _ => h
  }
}

///|
/// Run one HTTP-borne request. The response is plain JSON when the final
/// response is the only message, otherwise an SSE stream that carries progress,
/// log messages and server-to-client requests live, ending with the response.
async fn http_request(
  tg : @async.TaskGroup,
  session : Session,
  id : @Rpc.RequestId,
  method_name : String,
  params : Json?,
  headers : @Http.Headers,
  request_headers~ : @Http.Headers = @Http.Headers::empty(),
) -> @Http.HttpServerResponse {
  let q : @async.Queue[JsonRpcMessage?] = @async.Queue(kind=Unbounded)
  let out = (m : JsonRpcMessage) => {
    ignore(q.try_put(Some(m)) catch { _ => false })
  }
  session.flush_backlog(out)
  let key = id_key(id)
  session.active += 1
  let task = tg.spawn(allow_failure=true, async fn() {
    defer {
      session.active -= 1
      session.last_used = session.server.touch()
    }
    defer ignore(q.try_put(None) catch { _ => false })
    let resp = session.process_request(
      id,
      method_name,
      params,
      out,
      headers=request_headers,
    )
    session.inflight.remove(key)
    out(resp)
  })
  session.inflight[key] = () => task.cancel()
  let mut handed_off = false
  defer (if !handed_off { task.cancel() })
  let first = q.get()
  match first {
    None => {
      handed_off = true
      // Cancelled before any output: an empty event stream.
      @Http.HttpServerResponse::stream(
        @Stream.Stream::empty(),
        headers~,
        content_type="text/event-stream",
      )
    }
    Some(msg) if is_final_response(msg, id) => {
      handed_off = true
      @Http.HttpServerResponse::json(batch_response_to_json(msg), headers~)
    }
    Some(msg) => {
      handed_off = true
      let pending : Ref[JsonRpcMessage?] = { val: Some(msg), }
      let finished : Ref[Bool] = { val: false, }
      let events : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_pull(fn(
          scope,
          _tg,
        ) {
          // A client that stops reading the stream cancels the handler.
          ignore(
            scope.add_finalizer("McpServer http stream", fn(_) {
              task.cancel()
              Ok(())
            }),
          )
          @Stream.Pull::new(async fn() {
            if finished.val {
              return End
            }
            let next = match pending.val {
              Some(m) => {
                pending.val = None
                Some(m)
              }
              None => q.get()
            }
            match next {
              None => {
                finished.val = true
                End
              }
              Some(m) => {
                if is_final_response(m, id) {
                  finished.val = true
                }
                Emit([sse_frame(m)])
              }
            }
          })
        },
      )
      @Http.HttpServerResponse::stream(
        events,
        headers=headers.set("cache-control", "no-cache"),
        content_type="text/event-stream",
      )
    }
  }
}

///|
/// `403` for a request whose `Origin` header is not in `origins`.
/// The HTTP handlers are top-level functions rather than closures in
/// `http_router` to avoid a moonc release-mode crash (docs/UPSTREAM_ISSUES.md#u4).
fn origin_rejection(
  origins : Array[String],
  req : @Http.HttpServerRequest,
) -> @Http.HttpServerResponse? {
  match req.headers.get("origin") {
    None => None
    Some(o) if origins.contains(o) => None
    Some(o) =>
      Some(
        json_rpc_error_response(
          403,
          McpError::invalid_request("Origin '\{o}' is not allowed"),
          None,
        ),
      )
  }
}

///|
/// `405` with an `Allow` header (after the origin check).
fn method_not_allowed(
  origins : Array[String],
  allow_session_termination : Bool,
  req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, @Http.HttpServerError] {
  if origin_rejection(origins, req) is Some(r) {
    return Success(r)
  }
  Success(
    @Http.HttpServerResponse::empty(
      status=405,
      headers=@Http.Headers::empty().set(
        "allow",
        if allow_session_termination {
          "POST, DELETE"
        } else {
          "POST"
        },
      ),
    ),
  )
}

///|
/// `DELETE`: terminate the addressed session (`204`), or `405` when
/// session termination is disabled.
fn McpServer::http_delete(
  self : McpServer,
  origins : Array[String],
  allow_session_termination : Bool,
  req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, @Http.HttpServerError] {
  guard allow_session_termination else {
    return method_not_allowed(origins, allow_session_termination, req)
  }
  if origin_rejection(origins, req) is Some(r) {
    return Success(r)
  }
  guard req.headers.get(MCP_SESSION_ID_HEADER) is Some(_) else {
    return Success(@Http.HttpServerResponse::empty(status=400))
  }
  let session = self.select_http_session(req.headers, false) catch {
    HttpReject(status, error) =>
      return Success(reject_response(status, error, None))
  }
  if session is Some(s) {
    self.close_session(s)
  }
  Success(@Http.HttpServerResponse::empty(status=204))
}

///|
/// Serve this server over MCP streamable HTTP (Effect `McpServer.layerHttp`):
/// `POST path` carries JSON-RPC messages (JSON or SSE responses), other methods
/// answer `405` (`DELETE` ends the session when `allow_session_termination`).
/// Requests with an `Origin` header not in `allowed_origins` get `403`.
/// Handlers run in `tg`, so SSE responses outlive the route handler.
/// `session_id_generator` defaults to `random_uuid_v4`.
///
/// `max_sessions` limits the HTTP sessions kept in memory (Effect
/// `maxSessions`, default `Some(10_000)`; `None` keeps every session). At
/// capacity, `initialize` closes the least recently used idle sessions to
/// make room, and requests with an evicted id get `404`. Sessions with a
/// running request are not evicted, so the count can exceed the limit until
/// they become idle. Raises `McpIllegalArgumentError` when the limit is not
/// positive (Effect fails with `IllegalArgumentError`).
pub fn McpServer::http_router(
  self : McpServer,
  tg : @async.TaskGroup,
  path~ : String = "/mcp",
  allowed_origins? : ArrayView[String],
  allow_session_termination~ : Bool = false,
  session_id_generator? : () -> String,
  max_sessions~ : Int32? = Some(10_000),
  request_scoped~ : Bool = false,
) -> @Http.HttpRouter raise McpIllegalArgumentError {
  if invalid_max_sessions(max_sessions) is Some(e) {
    raise McpIllegalArgumentError(e)
  }
  self.http_router_checked(
    tg,
    path~,
    allowed_origins?,
    allow_session_termination~,
    session_id_generator?,
    max_sessions~,
    request_scoped~,
  )
}

///|
/// The error for a non-positive `max_sessions`, if it is one.
fn invalid_max_sessions(
  max_sessions : Int32?,
) -> @Concurrent.IllegalArgumentError? {
  match max_sessions {
    Some(n) if n <= 0 =>
      Some(
        @Concurrent.IllegalArgumentError::make(
          "McpServer max_sessions must be a positive integer or None (unbounded), got \{n}",
        ),
      )
    _ => None
  }
}

///|
/// `http_router` with an already validated `max_sessions`.
fn McpServer::http_router_checked(
  self : McpServer,
  tg : @async.TaskGroup,
  path~ : String,
  allowed_origins? : ArrayView[String],
  allow_session_termination~ : Bool,
  session_id_generator? : () -> String,
  max_sessions~ : Int32?,
  request_scoped~ : Bool = false,
) -> @Http.HttpRouter {
  let origins = match allowed_origins {
    Some(o) => o.to_owned()
    None => []
  }
  let new_session_id = session_id_generator.unwrap_or(random_uuid_v4)
  let post = async fn(
    req : @Http.HttpServerRequest,
  ) -> @Concurrent.Outcome[@Http.HttpServerResponse, @Http.HttpServerError] {
    if origin_rejection(origins, req) is Some(r) {
      return Success(r)
    }
    if media_types(req.headers.get("content-type")).get(0) !=
      Some("application/json") {
      return Success(
        json_rpc_error_response(
          415,
          McpError::invalid_request("Content-Type must be application/json"),
          None,
        ),
      )
    }
    let accepted = media_types(req.headers.get("accept"))
    if !accepted.contains("application/json") ||
      !accepted.contains("text/event-stream") {
      return Success(
        json_rpc_error_response(
          406,
          McpError::invalid_request(
            "Accept header must include both application/json and text/event-stream",
          ),
          None,
        ),
      )
    }
    let buf = Buffer()
    let mut too_large = false
    let read_res = req
      .stream()
      .run_for_each_while(fn(chunk) {
        if buf.length() + chunk.length() > DEFAULT_MAX_MESSAGE_SIZE {
          too_large = true
          return Success(false)
        }
        buf.write_bytesview(chunk)
        Success(true)
      })
    match read_res {
      Success(_) => ()
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
      Failure(_) | FailureWithCleanup(_, _) =>
        return Success(
          json_rpc_error_response(
            400,
            McpError::invalid_request("Failed to read request body"),
            None,
          ),
        )
    }
    if too_large {
      return Success(
        json_rpc_error_response(
          413,
          McpError::invalid_request(
            "Message exceeds the maximum size of \{DEFAULT_MAX_MESSAGE_SIZE} bytes",
          ),
          None,
        ),
      )
    }
    let text = @utf8.decode(buf.to_bytes()) catch {
      _ =>
        return Success(
          json_rpc_error_response(400, McpError::parse_error(), None),
        )
    }
    let text = match text {
      ['\u{FEFF}', .. rest] => rest.to_owned()
      _ => text
    }
    Success(
      self.http_post(
        tg,
        req.headers,
        text,
        new_session_id,
        max_sessions,
        request_scoped~,
      ),
    )
  }
  @Http.HttpRouter::empty()
  .post(path, post)
  .get(path, req => method_not_allowed(origins, allow_session_termination, req))
  .put(path, req => method_not_allowed(origins, allow_session_termination, req))
  .patch(path, req => {
    method_not_allowed(origins, allow_session_termination, req)
  })
  .options(path, req => {
    method_not_allowed(origins, allow_session_termination, req)
  })
  .del(path, req => self.http_delete(origins, allow_session_termination, req))
}

///|
async fn McpServer::http_post(
  self : McpServer,
  tg : @async.TaskGroup,
  headers : @Http.Headers,
  text : String,
  new_session_id : () -> String,
  max_sessions : Int32?,
  request_scoped~ : Bool = false,
) -> @Http.HttpServerResponse {
  if request_scoped {
    return self.http_post_request_scoped(tg, headers, text)
  }

  let parsed = Some(@json.parse(text)) catch { _ => None }
  guard parsed is Some(input) else {
    if headers.get(MCP_PROTOCOL_VERSION_HEADER) is Some(v) &&
      !(ProtocolVersion::parse(v) is Some(pv) && self.protocols.contains(pv)) {
      return json_rpc_error_response(
        400,
        unsupported_version_error(v, self.version_strings()),
        None,
      )
    }
    ignore(self.select_http_session(headers, false)) catch {
      HttpReject(status, error) => return reject_response(status, error, None)
    }
    return json_rpc_error_response(200, McpError::parse_error(), None)
  }
  // JSON-RPC batches (2025-03-26 sessions only).
  if input is Array(items) {
    if items.is_empty() {
      return json_rpc_error_response(
        400,
        McpError::invalid_request("Invalid Request"),
        None,
      )
    }
    let session = self.select_http_session(headers, false) catch {
      HttpReject(status, error) => return reject_response(status, error, None)
    }
    let has_initialize = items
      .iter()
      .any(i => i is Object(m) && m.get("method") is Some(String("initialize")))
    guard session is Some(s) && s.version.accepts_batches() && !has_initialize else {
      return json_rpc_error_response(
        400,
        McpError::invalid_request(
          "JSON-RPC batches are not supported; send each message in its own POST request",
        ),
        None,
      )
    }
    let out = (_ : JsonRpcMessage) => ()
    // Like Effect `decodeJsonRpcRaw`, batch items that are not JSON objects
    // with their own `method`, `result` or `error` member are dropped.
    let kept = items.filter(item => {
      item is Object(m) &&
      (m.contains("method") || m.contains("result") || m.contains("error"))
    })
    if kept.is_empty() {
      return @Http.HttpServerResponse::json(
        Json::null(),
        headers=session_headers(s, false),
      )
    }
    let responses = s.run_batch(kept, out)
    if responses.is_empty() {
      return @Http.HttpServerResponse::empty(
        status=202,
        headers=session_headers(s, false),
      )
    }
    // Collect responses by id (a repeated id replaces the earlier response
    // in place). Like Effect's batch map, a batch whose only distinct
    // response id was repeated is written as the bare response object.
    let order : Array[String] = []
    let by_id : Map[String, Json] = Map([])
    let mut duplicated = false
    for r in responses {
      let key = match r {
        Response(id~, ..) => id_key(id)
        ErrorResponse(id=Some(id), ..) => id_key(id)
        _ => "null"
      }
      if by_id.contains(key) {
        duplicated = true
      } else {
        order.push(key)
      }
      by_id[key] = batch_response_to_json(r)
    }
    let collected = order.map(k => by_id[k])
    return @Http.HttpServerResponse::json(
      if duplicated && collected.length() == 1 {
        collected[0]
      } else {
        Json::array(collected)
      },
      headers=session_headers(s, false),
    )
  }
  let raw_id = raw_request_id(input)
  // raw_id may hold a surrogate for a non-integer numeric id; drop it once
  // this request is answered (error responses restore and release it first).
  defer release_fractional_id(raw_id)
  let is_initialize = input is Object(m) &&
    m.get("jsonrpc") is Some(String("2.0")) &&
    m.get("method") is Some(String("initialize")) &&
    m.get("id") is Some(String(_) | Number(_, ..))
  let session = self.select_http_session(headers, is_initialize) catch {
    HttpReject(status, error) => return reject_response(status, error, raw_id)
  }
  let is_jsonrpc = input is Object(m) && m.get("jsonrpc") is Some(String("2.0"))
  if !is_jsonrpc {
    return json_rpc_error_response(
      200,
      McpError::invalid_request("Invalid Request"),
      raw_id,
    )
  }
  if input is Object(nm) &&
    nm.get("id") is Some(Null) &&
    nm.get("method") is Some(_) {
    // Like Effect, a single HTTP request with `"id": null` is an invalid
    // request (stdio and HTTP batches still read a null id as "").
    return json_rpc_error_response(
      200,
      McpError::invalid_request("Invalid Request"),
      None,
    )
  }
  let msg = JsonRpcMessage::from_json(with_fractional_id_surrogate(input)) catch {
    _ =>
      return json_rpc_error_response(
        200,
        McpError::invalid_request("Invalid Request"),
        raw_id,
      )
  }
  let has_session_header = headers.get(MCP_SESSION_ID_HEADER) is Some(_)
  if is_initialize && has_session_header {
    return json_rpc_error_response(
      400,
      McpError::invalid_request(
        "initialize must not include an MCP-Session-Id header",
      ),
      raw_id,
    )
  }
  if !is_initialize && !has_session_header {
    return json_rpc_error_response(
      400,
      McpError::invalid_request(
        "MCP-Session-Id header is required; send initialize to start a session",
      ),
      raw_id,
    )
  }
  match msg {
    Request(id~, method_name~, params~) if is_initialize => {
      if max_sessions is Some(max) {
        self.evict_http_sessions(max)
      }
      let s = self.open_session(Some(new_session_id()), _ => ())
      let resp = s.process_request(id, method_name, params, _ => (), headers~)
      if resp is ErrorResponse(..) {
        self.close_session(s)
        return @Http.HttpServerResponse::json(batch_response_to_json(resp))
      }
      @Http.HttpServerResponse::json(
        batch_response_to_json(resp),
        headers=session_headers(s, true),
      )
    }
    Request(id~, method_name~, params~) => {
      guard session is Some(s) else {
        return @Http.HttpServerResponse::empty(status=404)
      }
      http_request(
        tg,
        s,
        id,
        method_name,
        params,
        session_headers(s, false),
        request_headers=headers,
      )
    }
    Notification(method_name~, params~) => {
      guard session is Some(s) else {
        return @Http.HttpServerResponse::empty(status=404)
      }
      s.handle_notification(method_name, params)
      @Http.HttpServerResponse::empty(
        status=202,
        headers=session_headers(s, false),
      )
    }
    Response(..) | ErrorResponse(..) => {
      guard session is Some(s) else {
        return @Http.HttpServerResponse::empty(status=404)
      }
      s.handle_response(msg)
      @Http.HttpServerResponse::empty(
        status=202,
        headers=session_headers(s, false),
      )
    }
  }
}

///|
/// Request-scoped streamable HTTP POST: no session id, no `initialize`, one
/// ephemeral session per request (Effect `layerHttpRequestScoped`).
async fn McpServer::http_post_request_scoped(
  self : McpServer,
  tg : @async.TaskGroup,
  headers : @Http.Headers,
  text : String,
) -> @Http.HttpServerResponse {
  let parsed = Some(@json.parse(text)) catch { _ => None }
  guard parsed is Some(input) else {
    return json_rpc_error_response(200, McpError::parse_error(), None)
  }
  if input is Array(_) {
    return json_rpc_error_response(
      400,
      McpError::invalid_request(
        "JSON-RPC batches are not supported; send each message in its own POST request",
      ),
      None,
    )
  }
  let raw_id = raw_request_id(input)
  // raw_id may hold a surrogate for a non-integer numeric id; drop it once
  // this request is answered (error responses restore and release it first).
  defer release_fractional_id(raw_id)
  if input is Object(nm) &&
    nm.get("id") is Some(Null) &&
    nm.get("method") is Some(_) {
    // Like Effect, a single HTTP request with `"id": null` is an invalid
    // request (stdio and HTTP batches still read a null id as "").
    return json_rpc_error_response(
      200,
      McpError::invalid_request("Invalid Request"),
      None,
    )
  }
  let msg = JsonRpcMessage::from_json(with_fractional_id_surrogate(input)) catch {
    _ =>
      return json_rpc_error_response(
        200,
        McpError::invalid_request("Invalid Request"),
        raw_id,
      )
  }
  let resp_headers = {
    let h = @Http.Headers::empty()
    match self.protocols() {
      [v, ..] => h.set(MCP_PROTOCOL_VERSION_HEADER, v.to_string())
      [] => h
    }
  }
  match msg {
    Request(id~, method_name="initialize", params~) => {
      let requested = match params {
        Some(Object(m)) =>
          match m.get("protocolVersion") {
            Some(String(v)) => v
            _ => ""
          }
        _ => ""
      }
      json_rpc_error_response(
        200,
        McpError::invalid_request(
          "initialize is not supported by the configured MCP protocols (requested '\{requested}')",
        ),
        Some(id),
      )
    }
    Request(id~, method_name~, params~) => {
      let s = self.open_session(None, _ => (), request_scoped=true)
      defer self.close_session(s)
      http_request(
        tg,
        s,
        id,
        method_name,
        params,
        resp_headers,
        request_headers=headers,
      )
    }
    Notification(method_name~, params~) => {
      let s = self.open_session(None, _ => (), request_scoped=true)
      defer self.close_session(s)
      s.handle_notification(method_name, params)
      @Http.HttpServerResponse::empty(status=202, headers=resp_headers)
    }
    Response(..) | ErrorResponse(..) =>
      @Http.HttpServerResponse::empty(status=202, headers=resp_headers)
  }
}
