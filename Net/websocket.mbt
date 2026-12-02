/// - **Overlay**: raii-async — Tri-target WebSocketConn, WebSocketMessage, loopback WebSocketConn::pair(), and Socket adapter.

///|
/// A framed WebSocket message carrying either UTF-8 text or raw binary bytes.
#derive(Eq, @debug.Debug)
pub(all) enum WebSocketMessage {
  /// UTF-8 text frame payload.
  Text(String)
  /// Raw binary frame payload.
  Binary(Bytes)
}

///|
/// Write a human-readable representation of this WebSocketMessage to `logger`.
pub fn WebSocketMessage::output(
  self : WebSocketMessage,
  logger : &Logger,
) -> Unit {
  match self {
    Text(s) => logger.write_string("WebSocketMessage::Text(\{s})")
    Binary(b) => logger.write_string("WebSocketMessage::Binary(\{b.length()}B)")
  }
}

///|
pub impl Show for WebSocketMessage with fn output(self, logger) {
  self.output(logger)
}

///|
/// Bidirectional framed WebSocket connection supporting both live RFC 6455
/// client transport (native/wasm) and tri-target in-memory loopback pairs.
pub struct WebSocketConn {
  priv send_text_fn : async (StringView) -> @Concurrent.Outcome[
    Unit,
    SocketError,
  ] noraise
  priv send_bytes_fn : async (BytesView) -> @Concurrent.Outcome[
    Unit,
    SocketError,
  ] noraise
  priv ping_fn : async (BytesView) -> @Concurrent.Outcome[Unit, SocketError] noraise
  priv recv_fn : async () -> @Concurrent.Outcome[WebSocketMessage?, SocketError] noraise
  priv close_fn : () -> Unit
  priv is_closed_fn : () -> Bool
}

///|
fn make_ws_conn(
  send_text~ : async (StringView) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  send_bytes~ : async (BytesView) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  ping~ : async (BytesView) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  recv~ : async () -> @Concurrent.Outcome[WebSocketMessage?, SocketError] noraise,
  close~ : () -> Unit,
  is_closed~ : () -> Bool,
) -> WebSocketConn {
  {
    send_text_fn: send_text,
    send_bytes_fn: send_bytes,
    ping_fn: ping,
    recv_fn: recv,
    close_fn: close,
    is_closed_fn: is_closed,
  }
}

///|
fn make_ws_loopback_endpoint(
  inbound : @State.Queue[WebSocketMessage, SocketError],
  outbound : @State.Queue[WebSocketMessage, SocketError],
) -> WebSocketConn {
  let closed : Ref[Bool] = { val: false, }
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      ignore(outbound.end())
      ignore(inbound.shutdown())
    }
  }
  make_ws_conn(
    send_text=text => {
      if closed.val || outbound.is_done() {
        return Failure(WriteError("loopback websocket is closed"))
      }
      if outbound.offer(Text(text.to_owned())) {
        Success(())
      } else {
        Failure(WriteError("peer closed loopback websocket"))
      }
    },
    send_bytes=bytes => {
      if closed.val || outbound.is_done() {
        return Failure(WriteError("loopback websocket is closed"))
      }
      if outbound.offer(Binary(bytes.to_owned())) {
        Success(())
      } else {
        Failure(WriteError("peer closed loopback websocket"))
      }
    },
    ping=_payload => {
      if closed.val || outbound.is_done() {
        return Failure(WriteError("loopback websocket is closed"))
      }
      Success(())
    },
    recv=() => {
      if closed.val {
        return Success(None)
      }
      match inbound.take() {
        Value(msg) => Success(Some(msg))
        Done => Success(None)
        Failed(cause) =>
          match cause.first_failure() {
            Some(e) => Failure(e)
            None => Failure(ReadError(@debug.to_string(cause)))
          }
        Interrupted(reason) => Interrupted(reason)
      }
    },
    close=close_fn,
    is_closed=() => closed.val,
  )
}

///|
/// Create a connected pair of in-memory bidirectional loopback WebSocketConns
/// (works identically on native, wasm, and js targets without OS sockets).
pub fn WebSocketConn::pair(
  capacity~ : Int32 = 64,
) -> (WebSocketConn, WebSocketConn) {
  let cap = if capacity > 0 { capacity } else { 1 }
  let a_to_b : @State.Queue[WebSocketMessage, SocketError] = @State.Queue::bounded(
    cap,
  )
  let b_to_a : @State.Queue[WebSocketMessage, SocketError] = @State.Queue::bounded(
    cap,
  )
  (
    make_ws_loopback_endpoint(b_to_a, a_to_b),
    make_ws_loopback_endpoint(a_to_b, b_to_a),
  )
}

///|
/// Open a live RFC 6455 WebSocket client connection to `url` (`ws://` or `wss://`).
/// When `scope` is given, registers a finalizer so closing the scope closes the connection.
/// Supported on native and wasm; returns `UnsupportedError` on js.
pub async fn WebSocketConn::connect(
  url : String,
  headers~ : ArrayView[(String, String)] = [],
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  ws_connect(url, headers, scope)
}

///|
/// Connect a live WebSocket to `url`, pass it to `f`, and always close the
/// connection on return, error, or cancellation.
pub async fn[A] WebSocketConn::with_connect(
  url : String,
  f : async (WebSocketConn) -> @Concurrent.Outcome[A, SocketError],
  headers~ : ArrayView[(String, String)] = [],
) -> @Concurrent.Outcome[A, SocketError] noraise {
  let conn = match WebSocketConn::connect(url, headers~) {
    Success(c) => c
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  defer conn.close()
  let ran = @async.handle_cancellation(() => f(conn)) catch {
    err =>
      return Defect({
        message: "WebSocketConn::with_connect raised: \{@debug.to_string(err)}",
        location: "WebSocketConn::with_connect",
      })
  }
  match ran {
    Some(out) => out
    None => Interrupted(UserRequested("WebSocketConn::with_connect cancelled"))
  }
}

///|
/// Send a UTF-8 text WebSocket frame.
pub async fn WebSocketConn::send_text(
  self : WebSocketConn,
  text : StringView,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  (self.send_text_fn)(text)
}

///|
/// Send a binary WebSocket frame.
pub async fn WebSocketConn::send_bytes(
  self : WebSocketConn,
  bytes : BytesView,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  (self.send_bytes_fn)(bytes)
}

///|
/// Send a WebSocket ping control frame with an optional payload.
pub async fn WebSocketConn::ping(
  self : WebSocketConn,
  payload~ : BytesView = b""[:],
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  (self.ping_fn)(payload)
}

///|
/// Receive the next framed WebSocketMessage, returning `Success(None)` on clean close.
pub async fn WebSocketConn::recv(
  self : WebSocketConn,
) -> @Concurrent.Outcome[WebSocketMessage?, SocketError] noraise {
  (self.recv_fn)()
}

///|
/// Close the WebSocket connection immediately (idempotent).
pub fn WebSocketConn::close(self : WebSocketConn) -> Unit {
  (self.close_fn)()
}

///|
/// Return true when this WebSocket connection has been closed.
pub fn WebSocketConn::is_closed(self : WebSocketConn) -> Bool {
  (self.is_closed_fn)()
}

///|
/// Adapt this WebSocketConn into a byte-streaming `Socket`: incoming `Text` frames
/// are UTF-8 encoded into bytes, `Binary` frames pass through directly, and writes
/// are sent as binary frames.
pub fn WebSocketConn::to_socket(self : WebSocketConn) -> Socket {
  Socket::make(
    read=() => {
      match self.recv() {
        Success(Some(Text(s))) => Success(Some(@utf8.encode(s[:])))
        Success(Some(Binary(b))) => Success(Some(b))
        Success(None) => Success(None)
        Failure(e) => Failure(e)
        FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    },
    write=chunk => self.send_bytes(chunk[:]),
    end=() => {
      self.close()
      Success(())
    },
    close=() => self.close(),
    is_closed=() => self.is_closed(),
  )
}
