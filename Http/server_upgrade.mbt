/// - **Overlay**: raii-async — WebSocket upgrade of an incoming request (Effect HttpServerRequest.upgrade / upgradeChannel) and the HttpRouter::websocket route helper.

///|
/// What `HttpServerRequest::upgrade` asks of the server connection (read by
/// the native/wasm live server only, hence unused on js).
#warnings("-unused_field")
priv struct UpgradeRequest {
  protocols : Array[String]
  check_origin : ((String?) -> Bool)?
  headers : Array[(String, String)]
  options : @Net.WebSocketOptions
}

///|
/// Server hook that upgrades the connection a request arrived on.
type HttpUpgrader = async (HttpServerRequest, UpgradeRequest) -> @Concurrent.Outcome[
  @Net.WebSocketConn,
  HttpServerError,
] noraise

///|
/// The request with the live server's upgrade hook attached (native/wasm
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
/// True for a WebSocket opening handshake: a GET whose `Upgrade` header
/// contains the `websocket` token (case-insensitive). The full handshake is
/// validated by `upgrade`.
pub fn HttpServerRequest::is_websocket_upgrade(
  self : HttpServerRequest,
) -> Bool {
  guard self.http_method is Get else { return false }
  guard self.headers.get("upgrade") is Some(raw) else { return false }
  raw
  .split(",")
  .any(part => part.trim(chars=" \t").to_owned().to_lower() == "websocket")
}

///|
/// Complete the WebSocket opening handshake for this request and take over
/// its connection (Effect `HttpServerRequest.upgrade` / `upgradeWith`).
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
  guard self.upgrader is Some(upgrader) else {
    return Failure(self.upgrade_error("Not an upgradeable ServerRequest"))
  }
  upgrader(self, {
    protocols: protocols.to_owned(),
    check_origin,
    headers: headers.to_owned(),
    options,
  })
}

///|
/// Upgrade this request to a WebSocket and expose it as a bidirectional byte
/// `@Stream.Channel` (Effect `HttpServerRequest.upgradeChannel`): received text
/// and binary messages are emitted as bytes, written chunks are sent as binary
/// messages, and ending the input closes the WebSocket with Close 1000. The
/// handshake runs when the channel starts. Fails at once with
/// `RequestParseError` when the request has no `Upgrade` header or did not come
/// from the live server.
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
  Success(
    @Stream.Channel::unwrap(async fn() {
      match self.upgrade() {
        Success(ws) =>
          Success(
            ws
            .to_socket()
            .to_channel_with((e : HttpServerError) => WriteError(e.message()))
            .map_error(socket_error),
          )
        Failure(e) => Failure(e)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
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
