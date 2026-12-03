/// - **Overlay**: raii-async — MCP streamable HTTP server transport: POST + SSE, sessions, origin and header checks (Effect McpServer.layerHttp).

///|
/// Default maximum number of stateful HTTP sessions held in memory by
/// `McpServer::http_router` and `McpServer::layer_http`
/// (Effect `McpServer.layerHttp` `maxSessions` default `10_000`).
pub const DEFAULT_MAX_HTTP_SESSIONS : Int32 = 10000

///|
fn McpServer::acquire_http_session(self : McpServer, s : Session) -> Unit {
  ignore(self)
  s.http_in_flight += 1
}

///|
fn McpServer::release_http_session(self : McpServer, s : Session) -> Unit {
  if s.http_in_flight > 0 {
    s.http_in_flight -= 1
  }
  if s.http_in_flight == 0 && !s.closed {
    if s.http_session_id is Some(id) && self.http_sessions.contains(id) {
      self.http_sessions.remove(id)
      self.http_sessions[id] = s
    }
  }
}

///|
fn McpServer::evict_idle_http_sessions(
  self : McpServer,
  max_sessions : Int32,
) -> Unit {
  let to_evict : Array[Session] = []
  let mut remaining = self.http_sessions.length()
  for _, existing in self.http_sessions {
    if remaining < max_sessions {
      break
    }
    if existing.http_in_flight == 0 {
      to_evict.push(existing)
      remaining -= 1
    }
  }
  for victim in to_evict {
    self.close_session(victim)
  }
}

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
  @Http.HttpServerResponse::json(ErrorResponse(id~, error~).to_json(), status~)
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
        Some(s) => Some(s)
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
  @utf8.encode("data: \{msg.to_text()}\n\n")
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
  server : McpServer,
  tg : @async.TaskGroup,
  session : Session,
  id : @Rpc.RequestId,
  method_name : String,
  params : Json?,
  headers : @Http.Headers,
) -> @Http.HttpServerResponse {
  server.acquire_http_session(session)
  let released = Ref(false)
  let release_once = () => {
    if !released.val {
      released.val = true
      server.release_http_session(session)
    }
  }
  let q : @async.Queue[JsonRpcMessage?] = @async.Queue(kind=Unbounded)
  let out = (m : JsonRpcMessage) => {
    ignore(q.try_put(Some(m)) catch { _ => false })
  }
  session.flush_backlog(out)
  let key = id_key(id)
  let task = tg.spawn(allow_failure=true, async fn() {
    defer ignore(q.try_put(None) catch { _ => false })
    let resp = session.process_request(id, method_name, params, out)
    session.inflight.remove(key)
    out(resp)
  })
  session.inflight[key] = () => task.cancel()
  let mut handed_off = false
  defer (if !handed_off {
    task.cancel()
    release_once()
  })
  let first = q.get()
  match first {
    None => {
      handed_off = true
      release_once()
      // Cancelled before any output: an empty event stream.
      @Http.HttpServerResponse::stream(
        @Stream.Stream::empty(),
        headers~,
        content_type="text/event-stream",
      )
    }
    Some(msg) if is_final_response(msg, id) => {
      handed_off = true
      release_once()
      @Http.HttpServerResponse::json(msg.to_json(), headers~)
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
              release_once()
              Ok(())
            }),
          )
          @Stream.Pull::new(async fn() {
            if finished.val {
              release_once()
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
                release_once()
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
pub fn McpServer::http_router(
  self : McpServer,
  tg : @async.TaskGroup,
  path~ : String = "/mcp",
  allowed_origins? : ArrayView[String],
  allow_session_termination~ : Bool = false,
  max_sessions~ : Int32? = Some(DEFAULT_MAX_HTTP_SESSIONS),
  session_id_generator? : () -> String,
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
    let text = match req.text() {
      Success(t) => t
      _ => ""
    }
    Success(self.http_post(tg, req.headers, text, new_session_id, max_sessions))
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
) -> @Http.HttpServerResponse {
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
    self.acquire_http_session(s)
    defer self.release_http_session(s)
    let out = (_ : JsonRpcMessage) => ()
    let responses = s.run_batch(items, out)
    if responses.is_empty() {
      return @Http.HttpServerResponse::empty(
        status=202,
        headers=session_headers(s, false),
      )
    }
    return @Http.HttpServerResponse::json(
      Json::array(responses.map(r => r.to_json())),
      headers=session_headers(s, false),
    )
  }
  let raw_id = raw_request_id(input)
  let is_initialize = input is Object(m) &&
    m.get("jsonrpc") is Some(String("2.0")) &&
    m.get("method") is Some(String("initialize")) &&
    m.get("id") is Some(String(_) | Number(_, ..))
  let session = self.select_http_session(headers, is_initialize) catch {
    HttpReject(status, error) => return reject_response(status, error, raw_id)
  }
  let msg = JsonRpcMessage::from_json(input) catch {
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
      if max_sessions is Some(limit) && limit > 0 {
        self.evict_idle_http_sessions(limit)
      }
      let s = self.open_session(Some(new_session_id()), _ => ())
      self.acquire_http_session(s)
      defer self.release_http_session(s)
      let resp = s.process_request(id, method_name, params, _ => ())
      if resp is ErrorResponse(..) {
        self.close_session(s)
        return @Http.HttpServerResponse::json(resp.to_json())
      }
      @Http.HttpServerResponse::json(
        resp.to_json(),
        headers=session_headers(s, true),
      )
    }
    Request(id~, method_name~, params~) => {
      guard session is Some(s) else {
        return @Http.HttpServerResponse::empty(status=404)
      }
      http_request(
        self,
        tg,
        s,
        id,
        method_name,
        params,
        session_headers(s, false),
      )
    }
    Notification(method_name~, params~) => {
      guard session is Some(s) else {
        return @Http.HttpServerResponse::empty(status=404)
      }
      self.acquire_http_session(s)
      defer self.release_http_session(s)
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
      self.acquire_http_session(s)
      defer self.release_http_session(s)
      s.handle_response(msg)
      @Http.HttpServerResponse::empty(
        status=202,
        headers=session_headers(s, false),
      )
    }
  }
}
