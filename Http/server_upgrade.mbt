/// - **Overlay**: raii-async — Connection upgrades of an incoming request: a generic HTTP/1.1 protocol switch handing over the raw connection, the WebSocket upgrade built on it (Effect HttpServerRequest.upgrade / upgradeWith / upgradeChannel) and the HttpRouter::websocket route helper.

///|
/// The live server's hooks for upgrading the connection a request arrived on
/// (built by the native/wasm live server only, hence never on js).
#warnings("-struct_never_constructed")
priv struct HttpUpgrader {
  /// False once the connection was upgraded or a refusal was answered.
  available : () -> Bool
  /// Whether the server is shutting down.
  draining : () -> Bool
  /// Whether the request was sent as HTTP/1.0 (which cannot upgrade).
  http10 : Bool
  /// Whether the request carries a body.
  has_body : Bool
  /// Answer a refused upgrade with the status, reason (as a text body) and
  /// headers, closing the connection afterwards.
  refuse : async (Int32, String, Array[(String, String)]) -> Unit noraise
  /// Write `101 Switching Protocols` with the headers (after discarding an
  /// unread request body when asked to) and hand over the raw connection.
  switch_protocols : async (Array[(String, String)], Bool) -> @Concurrent.Outcome[
    @Net.Socket,
    HttpServerError,
  ] noraise
  /// Task group in which the WebSocket engine of an upgraded connection runs.
  group : @async.TaskGroup
  /// Record a WebSocket running over the switched connection: the server
  /// closes it when the handler returns and on shutdown.
  adopt_websocket : (@Net.WebSocketConn) -> Unit
}

///|
/// The request with the live server's upgrade hooks attached (native/wasm
/// live server only, hence unused on js).
#warnings("-unused_value")
fn HttpServerRequest::with_upgrader(
  self : HttpServerRequest,
  upgrader : HttpUpgrader,
) -> HttpServerRequest {
  { ..self, upgrader: Some(upgrader), }
}

///|
fn HttpServerRequest::upgrade_error(
  self : HttpServerRequest,
  description : String,
) -> HttpServerError {
  RequestParseError(
    method_=self.http_method,
    url=self.url,
    description~,
    body_too_large=false,
  )
}

///|
/// The upgrade hooks of a request that may still be upgraded; raises the
/// failure to return otherwise: requests that did not come from the live server fail with
/// "Not an upgradeable ServerRequest" (like Effect).
fn HttpServerRequest::live_upgrader(
  self : HttpServerRequest,
) -> HttpUpgrader raise HttpServerError {
  guard self.upgrader is Some(u) else {
    raise self.upgrade_error("Not an upgradeable ServerRequest")
  }
  guard (u.available)() else {
    raise self.upgrade_error("the connection was already upgraded or answered")
  }
  u
}

///|
/// Answer a refused upgrade and return the matching failure.
async fn[A] HttpServerRequest::refuse_upgrade(
  self : HttpServerRequest,
  u : HttpUpgrader,
  status : Int32,
  reason : String,
  headers~ : Array[(String, String)] = [],
) -> @Concurrent.Outcome[A, HttpServerError] noraise {
  (u.refuse)(status, reason, headers)
  Failure(self.upgrade_error(reason))
}

///|
/// Whether the comma-separated header `name` of the request contains `token`
/// (ASCII case-insensitive).
fn HttpServerRequest::header_token(
  self : HttpServerRequest,
  name : String,
  token : String,
) -> Bool {
  guard self.headers.get(name) is Some(raw) else { return false }
  raw
  .split(",")
  .any(part => part.trim(chars=" \t").to_owned().to_lower() == token)
}

///|
/// True for a WebSocket opening handshake: a GET whose `Upgrade` header
/// contains the `websocket` token (case-insensitive). The full handshake is
/// validated by `upgrade`.
pub fn HttpServerRequest::is_websocket_upgrade(
  self : HttpServerRequest,
) -> Bool {
  guard self.http_method is Get else { return false }
  self.header_token("upgrade", "websocket")
}

///|
/// The protocols the client offers to switch to, in its order of
/// preference: the comma-separated entries of the `Upgrade` header (e.g.
/// `["websocket"]` or `["h2c", "custom/1.0"]`), empty when there is none.
pub fn HttpServerRequest::upgrade_protocols(
  self : HttpServerRequest,
) -> Array[String] {
  guard self.headers.get("upgrade") is Some(raw) else { return [] }
  raw
  .split(",")
  .map(part => part.trim(chars=" \t").to_owned())
  .filter(p => p != "")
  .collect()
}

///|
/// Whether `name`/`value` may be written as a response header field: an
/// RFC 9110 token name and a value without CR, LF or NUL.
fn upgrade_header_valid(name : String, value : String) -> Bool {
  if name == "" {
    return false
  }
  for c in name {
    let code = c.to_int()
    let token = (code >= 0x30 && code <= 0x39) ||
      (code >= 0x41 && code <= 0x5A) ||
      (code >= 0x61 && code <= 0x7A) ||
      "!#$%&'*+-.^_`|~".contains_char(c)
    if !token {
      return false
    }
  }
  !value.iter().any(c => c == '\r' || c == '\n' || c == '\u{0}')
}

///|
/// Switch the connection this request arrived on to another protocol and
/// take it over as a raw byte `@Net.Socket` (Effect
/// `HttpServerRequest.upgradeWith` for protocols other than WebSocket).
///
/// The switch is answered with `101 Switching Protocols`, `Connection:
/// Upgrade` and `Upgrade: <protocol>` plus `headers`. `protocol` must be
/// one of the protocols the client offers in its `Upgrade` header (see
/// `upgrade_protocols`, compared case-insensitively); by default the first
/// one is chosen. Bytes the client sent after the request come first on the
/// socket. An unread request body is discarded before the `101` (at most
/// `max_body_size`; a larger one is refused with 413).
///
/// On the live server (`HttpServer::live`) a refused upgrade is answered at
/// once and `Failure(RequestParseError(..))` is returned: `426 Upgrade
/// Required` (announcing `protocol` when given) when the request offers no
/// upgrade (or only other protocols, or came as HTTP/1.0), 400 when its
/// `Connection` header lacks the `upgrade` token, and 503 while the server
/// shuts down. Invalid `headers` (a name that is not a token, a value with
/// CR/LF, or one of `Connection`, `Upgrade`, `Content-Length`,
/// `Transfer-Encoding`) fail without answering. Once switched, the
/// connection leaves the HTTP keep-alive loop: the handler's response is not
/// sent and the connection is closed when the handler returns (or when the
/// server's graceful shutdown ends). Requests that did not come from the live
/// server fail with "Not an upgradeable ServerRequest", like Effect.
pub async fn HttpServerRequest::upgrade_socket(
  self : HttpServerRequest,
  protocol? : String,
  headers~ : ArrayView[(String, String)] = [],
) -> @Concurrent.Outcome[@Net.Socket, HttpServerError] noraise {
  let u = self.live_upgrader() catch { e => return Failure(e) }
  for pair in headers {
    let lower = pair.0.to_lower()
    if lower
      is ("connection" | "upgrade" | "content-length" | "transfer-encoding") ||
      !upgrade_header_valid(pair.0, pair.1) {
      return Failure(
        self.upgrade_error("invalid upgrade response header \{repr(pair.0)}"),
      )
    }
  }
  let required = match protocol {
    Some(p) => [("Upgrade", p), ("Connection", "Upgrade")]
    None => []
  }
  // RFC 9110 7.8: an Upgrade header received in an HTTP/1.0 request is ignored.
  let offered = if u.http10 { [] } else { self.upgrade_protocols() }
  if offered.is_empty() {
    return self.refuse_upgrade(
      u,
      if protocol is Some(_) {
        426
      } else {
        400
      },
      "the request offers no protocol upgrade",
      headers=required,
    )
  }
  if !self.header_token("connection", "upgrade") {
    return self.refuse_upgrade(
      u, 400, "missing 'upgrade' token in the Connection header",
    )
  }
  let chosen = match protocol {
    None => offered[0]
    Some(p) => {
      let wanted = p.to_lower()
      match offered.search_by(o => o.to_lower() == wanted) {
        Some(i) => offered[i]
        None =>
          return self.refuse_upgrade(
            u,
            426,
            "the request does not offer the \{repr(p)} protocol",
            headers=required,
          )
      }
    }
  }
  if (u.draining)() {
    return self.refuse_upgrade(u, 503, "server is shutting down")
  }
  let response_headers = [("Connection", "Upgrade"), ("Upgrade", chosen)]
  response_headers.append(headers.to_owned())
  (u.switch_protocols)(response_headers, true)
}

///|
/// Complete the WebSocket opening handshake for this request and take over
/// its connection (Effect `HttpServerRequest.upgrade` / `upgradeWith`). Built
/// on the same protocol switch as `upgrade_socket`.
///
/// The handshake is validated with `@Net.WebSocketHandshake::validate` (GET,
/// `Upgrade`/`Connection` tokens, version 13, `Sec-WebSocket-Key`, `Host`,
/// origin) and the subprotocol is the first of `protocols` the client offered
/// (see `@Net.WebSocketConn::protocol`). `check_origin` receives the `Origin`
/// header; by default only same-origin browser pages and clients without an
/// Origin are accepted. `headers` are added to the `101 Switching Protocols`
/// response. `options` sets frame and message limits, keepalive, idle and
/// close timeouts of the connection.
///
/// On the live server (`HttpServer::live`) a refused handshake is answered at
/// once with its status (400, 403, 405, 426, or 503 while the server shuts
/// down) and `Failure(RequestParseError(..))` is returned. Once upgraded, the
/// connection leaves the HTTP keep-alive loop and stays open while the
/// handler runs: the handler's response is not sent, and when the handler
/// returns the connection is closed with Close 1000 (1011 when the handler
/// failed). Requests that did not come from the live server (in-process
/// `HttpRouter::to_client`, `HttpServerRequest::make`) fail with
/// "Not an upgradeable ServerRequest", like Effect.
pub async fn HttpServerRequest::upgrade(
  self : HttpServerRequest,
  protocols~ : ArrayView[String] = [],
  check_origin? : (String?) -> Bool,
  headers~ : ArrayView[(String, String)] = [],
  options~ : @Net.WebSocketOptions = @Net.WebSocketOptions::new(),
) -> @Concurrent.Outcome[@Net.WebSocketConn, HttpServerError] noraise {
  let u = self.live_upgrader() catch { e => return Failure(e) }
  if (u.draining)() {
    return self.refuse_upgrade(u, 503, "server is shutting down")
  }
  let handshake = @Net.WebSocketHandshake::validate(
    self.http_method.to_string(),
    self.headers.to_array(),
    protocols=protocols.to_owned(),
    check_origin?,
    permessage_deflate=options.permessage_deflate,
  ) catch {
    @Net.WebSocketHandshakeError(status~, reason~, headers~) =>
      return self.refuse_upgrade(u, status, reason, headers~)
  }
  if u.has_body {
    return self.refuse_upgrade(
      u, 400, "a WebSocket handshake request has no body",
    )
  }
  let response_headers = headers.to_owned()
  response_headers.append(handshake.response_headers())
  match (u.switch_protocols)(response_headers, false) {
    Success(socket) => {
      let ws = @Net.WebSocketConn::from_socket(
        socket,
        u.group,
        role=Server,
        options~,
        protocol?=handshake.protocol,
        deflate?=handshake.deflate,
      )
      (u.adopt_websocket)(ws)
      Success(ws)
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Upgrade this request and expose the connection as a bidirectional byte
/// `@Stream.Channel` (Effect `HttpServerRequest.upgradeChannel`). A WebSocket
/// handshake (`is_websocket_upgrade`) is completed with `upgrade`: received
/// text and binary messages are emitted as bytes, written chunks are sent as
/// binary messages, and ending the input closes the WebSocket with Close
/// 1000. Any other protocol is switched with `upgrade_socket` and the raw
/// connection bytes flow through the channel; ending the input closes the
/// connection (the live server's TCP transport has no write-side shutdown),
/// which also ends the channel's output. The upgrade runs when the
/// channel starts. Fails at once with `RequestParseError` when the request
/// has no `Upgrade` header or did not come from the live server.
pub fn HttpServerRequest::upgrade_channel(
  self : HttpServerRequest,
) -> @Concurrent.Outcome[
  @Stream.Channel[Bytes, Bytes, HttpServerError, HttpServerError, Unit, Unit],
  HttpServerError,
] {
  if self.headers.get("upgrade") is None {
    return Failure(self.upgrade_error("missing Upgrade header"))
  }
  if self.upgrader is None {
    return Failure(self.upgrade_error("Not an upgradeable ServerRequest"))
  }
  let socket_error = (e : @Net.SocketError) => {
    HttpServerError::InternalError(
      method_=self.http_method,
      url=self.url,
      description=e.message(),
    )
  }
  let websocket = self.is_websocket_upgrade()
  Success(
    @Stream.Channel::unwrap(async fn() {
      let upgraded = if websocket {
        self.upgrade().map(ws => ws.to_socket())
      } else {
        self.upgrade_socket()
      }
      upgraded.map(socket => {
        socket
        .to_channel_with((e : HttpServerError) => WriteError(e.message()))
        .map_error(socket_error)
      })
    }),
  )
}

///|
/// Add a GET route at `path` that upgrades to a WebSocket (see
/// `HttpServerRequest::upgrade` for `protocols`, `check_origin` and `options`)
/// and runs `handler` with the connection and the request. The connection is
/// closed with Close 1000 when `handler` returns (1011 when it raises); a
/// refused handshake is answered with its error status.
pub fn HttpRouter::websocket(
  self : HttpRouter,
  path : String,
  handler : async (@Net.WebSocketConn, HttpServerRequest) -> Unit,
  protocols~ : ArrayView[String] = [],
  check_origin? : (String?) -> Bool,
  options~ : @Net.WebSocketOptions = @Net.WebSocketOptions::new(),
) -> HttpRouter {
  let protocols = protocols.to_owned()
  self.get(path, async fn(request) {
    match request.upgrade(protocols=protocols[:], check_origin?, options~) {
      Success(ws) => {
        handler(ws, request)
        Success(HttpServerResponse::empty())
      }
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })
}
