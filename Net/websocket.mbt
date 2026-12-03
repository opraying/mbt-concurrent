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
  priv send_close_fn : async (Int32, String) -> @Concurrent.Outcome[
    Unit,
    SocketError,
  ] noraise
  priv protocol_val : String?
  priv extensions_val : String
  priv keepalive_error_fn : () -> SocketError?
}

///|
fn make_ws_conn(
  send_text~ : async (StringView) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  send_bytes~ : async (BytesView) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  ping~ : async (BytesView) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  recv~ : async () -> @Concurrent.Outcome[WebSocketMessage?, SocketError] noraise,
  close~ : () -> Unit,
  is_closed~ : () -> Bool,
  send_close~ : async (Int32, String) -> @Concurrent.Outcome[Unit, SocketError] noraise,
  protocol? : String,
  extensions~ : String = "",
  keepalive_error~ : () -> SocketError? = () => None,
) -> WebSocketConn {
  {
    keepalive_error_fn: keepalive_error,
    protocol_val: protocol,
    extensions_val: extensions,
    send_text_fn: send_text,
    send_bytes_fn: send_bytes,
    ping_fn: ping,
    recv_fn: recv,
    close_fn: close,
    is_closed_fn: is_closed,
    send_close_fn: send_close,
  }
}

///|
/// Largest payload allowed in an RFC 6455 control frame (ping, pong, close).
const WS_MAX_CONTROL_PAYLOAD : Int32 = 125

///|
/// True when `code` may be sent in a Close frame (RFC 6455 section 7.4 and the
/// IANA registry): 1000-1003, 1007-1014, and the application range 3000-4999.
fn ws_close_code_is_sendable(code : Int32) -> Bool {
  (code >= 1000 && code <= 1003) ||
  (code >= 1007 && code <= 1014) ||
  (code >= 3000 && code <= 4999)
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
      } else if @async.is_being_cancelled() {
        Interrupted(UserRequested("WebSocketConn::send_text cancelled"))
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
      } else if @async.is_being_cancelled() {
        Interrupted(UserRequested("WebSocketConn::send_bytes cancelled"))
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
    send_close=(code, reason) => {
      if closed.val || outbound.is_done() {
        return Failure(WriteError("loopback websocket is closed"))
      }
      if code != 1000 && code != 1001 {
        // The peer drains buffered messages, then observes the close code.
        ignore(outbound.fail(CloseError(code~, reason~)))
      }
      close_fn()
      Success(())
    },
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
/// Default `max_message_size` of a WebSocket endpoint: 16 MiB.
pub const WS_DEFAULT_MAX_MESSAGE_SIZE : Int32 = 16777216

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
/// Send a WebSocket ping control frame with an optional payload (at most 125 bytes,
/// RFC 6455 section 5.5; longer payloads return `Failure(WriteError(_))`).
///
/// On a live connection the call completes when the matching pong arrives, so
/// another task must be running `recv` concurrently to process the pong. It returns
/// `Failure(WriteError(_))` if the connection closes first, or if a ping with the
/// same payload is already waiting. On a loopback `pair` it completes immediately.
pub async fn WebSocketConn::ping(
  self : WebSocketConn,
  payload~ : BytesView = b""[:],
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  if payload.length() > WS_MAX_CONTROL_PAYLOAD {
    return Failure(
      WriteError(
        "ping payload of \{payload.length()} bytes exceeds the 125-byte control frame limit",
      ),
    )
  }
  (self.ping_fn)(payload)
}

///|
/// Receive the next framed WebSocketMessage, returning `Success(None)` on a
/// clean close (codes 1000, 1001, no code, or a local close) and
/// `Failure(CloseError(code~, reason~))` for any other close code.
pub async fn WebSocketConn::recv(
  self : WebSocketConn,
) -> @Concurrent.Outcome[WebSocketMessage?, SocketError] noraise {
  (self.recv_fn)()
}

///|
/// Close the WebSocket connection immediately (idempotent). This drops the
/// transport without a Close frame; use `send_close` for a graceful RFC 6455 close.
pub fn WebSocketConn::close(self : WebSocketConn) -> Unit {
  (self.close_fn)()
}

///|
/// Start the RFC 6455 close handshake: send a Close frame carrying `code` and
/// `reason`, then close the connection. Connections run by
/// `WebSocketConn::from_socket` (including those accepted by the HTTP server)
/// wait for the peer's Close, at most for their `close_timeout`, before the
/// transport is closed. `code` must be 1000-1003, 1007-1014, or
/// 3000-4999 and `reason` at most 123 UTF-8 bytes; otherwise `Failure(WriteError(_))`
/// is returned and the connection stays open. The peer's `recv` then reports
/// `Success(None)` for codes 1000 and 1001, and `Failure(CloseError(code~, reason~))`
/// for any other code. Returns `Failure(WriteError(_))` if already closed.
pub async fn WebSocketConn::send_close(
  self : WebSocketConn,
  code~ : Int32 = 1000,
  reason~ : String = "",
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  if !ws_close_code_is_sendable(code) {
    return Failure(
      WriteError("close code \{code} may not be sent by an endpoint"),
    )
  }
  let reason_len = @utf8.encode(reason[:]).length()
  if reason_len > WS_MAX_CONTROL_PAYLOAD - 2 {
    return Failure(
      WriteError("close reason of \{reason_len} bytes exceeds 123 bytes"),
    )
  }
  (self.send_close_fn)(code, reason)
}

///|
/// The subprotocol negotiated in the opening handshake
/// (`Sec-WebSocket-Protocol`), when one was selected (Effect/DOM
/// `WebSocket.protocol`). Loopback pairs return `None`.
pub fn WebSocketConn::protocol(self : WebSocketConn) -> String? {
  self.protocol_val
}

///|
/// The extensions negotiated in the opening handshake, as the server's
/// `Sec-WebSocket-Extensions` value (DOM `WebSocket.extensions`), for
/// example `permessage-deflate`; empty when none.
pub fn WebSocketConn::extensions(self : WebSocketConn) -> String {
  self.extensions_val
}

///|
/// Return true when this WebSocket connection has been closed.
pub fn WebSocketConn::is_closed(self : WebSocketConn) -> Bool {
  (self.is_closed_fn)()
}

///|
/// Adapt this WebSocketConn into a byte-streaming `Socket`: incoming `Text` frames
/// are UTF-8 encoded into bytes, `Binary` frames pass through directly, and writes
/// are sent as binary frames. `Socket::end` performs a graceful Close 1000 handshake.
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
      if !self.is_closed() {
        ignore(self.send_close())
      }
      self.close()
      Success(())
    },
    close=() => self.close(),
    is_closed=() => self.is_closed(),
  )
}
