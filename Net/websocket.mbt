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
) -> WebSocketConn {
  {
    protocol_val: protocol,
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
/// Validate a WebSocket URL and normalize its scheme to lowercase. Returns
/// `Err(message)` for anything other than `ws://host...` or `wss://host...`.
fn ws_normalize_url(url : String) -> Result[String, String] {
  guard url.find("://") is Some(sep) else {
    return Err("invalid WebSocket URL \{url}: missing ws:// or wss:// scheme")
  }
  let scheme = url[:sep].to_owned().to_lower()
  guard scheme == "ws" || scheme == "wss" else {
    return Err(
      "invalid WebSocket URL \{url}: unsupported scheme \{scheme} (expected ws or wss)",
    )
  }
  let rest = url[sep + 3:]
  let authority_end = match rest.find("/") {
    Some(i) => i
    None => rest.length()
  }
  if authority_end == 0 {
    return Err("invalid WebSocket URL \{url}: missing host")
  }
  Ok("\{scheme}://\{rest}")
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
/// Default `max_message_size` of a live WebSocket client: 16 MiB.
pub const WS_DEFAULT_MAX_MESSAGE_SIZE : Int32 = 16777216

///|
/// Open a live RFC 6455 WebSocket client connection to `url` (`ws://` or `wss://`,
/// scheme matched case-insensitively). Malformed URLs and other schemes return
/// `Failure(OpenError(_))` on every target.
///
/// - `scope`: closing it closes the connection.
/// - `max_message_size` (default 16 MiB, `None` for unbounded): `recv` rejects a
///   message whose payload exceeds that many bytes as soon as it is seen: it sends
///   Close 1009 (message too big), closes the connection, and returns
///   `Failure(CloseError(code=1009, ..))` instead of buffering the whole message.
///   A negative limit returns `Failure(OpenError(_))`.
/// - `timeout` bounds the TCP connect, TLS handshake, and HTTP upgrade; expiry
///   returns `Failure(OpenError(_))` (Effect `openTimeout`).
/// - `trust` is the certificate policy of `wss://` URLs: `SystemRoot` (default),
///   `NoVerification` (testing only), or `CustomPemFile(path)` for a private CA.
///
/// Supported on native and wasm; returns `UnsupportedError` on js.
pub async fn WebSocketConn::connect(
  url : String,
  headers~ : ArrayView[(String, String)] = [],
  scope? : @Async.AsyncScope,
  max_message_size~ : Int32? = Some(WS_DEFAULT_MAX_MESSAGE_SIZE),
  timeout? : @Concurrent.Duration,
  trust~ : TlsTrust = SystemRoot,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  let normalized = match ws_normalize_url(url) {
    Ok(u) => u
    Err(msg) => return Failure(OpenError(msg))
  }
  if max_message_size is Some(limit) && limit < 0 {
    return Failure(OpenError("max_message_size must be non-negative: \{limit}"))
  }
  let explicit_trust = if trust is SystemRoot { None } else { Some(trust) }
  open_with_timeout("WebSocketConn::connect", normalized, timeout, () => {
    ws_connect(normalized, headers, scope, max_message_size, explicit_trust)
  })
}

///|
/// Connect a live WebSocket to `url` (all options as in `WebSocketConn::connect`),
/// pass it to `f`, and always close the connection on return, error, or
/// cancellation.
///
/// - When `f` returns normally and the connection is still open, a Close 1000
///   frame is sent first, bounded by `close_timeout` (default 2 s), so the peer
///   sees a clean RFC 6455 close handshake.
/// - `keepalive_interval`: while `f` runs, a ping is sent every interval; when its
///   pong does not arrive within the next interval the peer is considered dead
///   and `f` is cancelled, the connection closed, and `Failure(ReadError(_))`
///   returned. Pongs are processed by `recv`, so `f` must keep receiving for
///   keepalive to work.
pub async fn[A] WebSocketConn::with_connect(
  url : String,
  f : async (WebSocketConn) -> @Concurrent.Outcome[A, SocketError],
  headers~ : ArrayView[(String, String)] = [],
  max_message_size~ : Int32? = Some(WS_DEFAULT_MAX_MESSAGE_SIZE),
  timeout? : @Concurrent.Duration,
  trust~ : TlsTrust = SystemRoot,
  close_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(2L),
  keepalive_interval? : @Concurrent.Duration,
) -> @Concurrent.Outcome[A, SocketError] noraise {
  let conn = match
    WebSocketConn::connect(url, headers~, max_message_size~, timeout?, trust~) {
    Success(c) => c
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  defer conn.close()
  let keepalive_ms = ws_duration_ms(keepalive_interval)
  let result : Ref[@Concurrent.Outcome[A, SocketError]?] = { val: None, }
  let dead : Ref[Bool] = { val: false, }
  let ran = @async.handle_cancellation(() => {
    @async.with_task_group(tg => {
      let body = tg.spawn(allow_failure=true, () => result.val = Some(f(conn)))
      if keepalive_ms is Some(ms) {
        // Ping every interval; a pong missing for a whole interval means the
        // peer is dead: `f` is cancelled first, then the connection closed.
        tg.spawn_bg(no_wait=true, allow_failure=true, () => {
          while !conn.is_closed() {
            let answered : Ref[Bool?] = { val: None, }
            tg.spawn_bg(no_wait=true, allow_failure=true, () => {
              answered.val = Some(conn.ping() is Success(_))
            })
            @async.sleep(ms)
            if !(answered.val is Some(true)) {
              dead.val = true
              body.cancel()
              return
            }
          }
        })
      }
    })
  }) catch {
    err =>
      return Defect({
        message: "WebSocketConn::with_connect raised: \{@debug.to_string(err)}",
        location: "WebSocketConn::with_connect",
      })
  }
  if dead.val {
    conn.close()
    return Failure(
      ReadError(
        "WebSocket keepalive: no pong within \{keepalive_ms.unwrap_or(0)} ms",
      ),
    )
  }
  match (ran, result.val) {
    (Some(_), Some(out)) => {
      if !conn.is_closed() {
        let close_ms = ws_duration_ms(Some(close_timeout)).unwrap_or(1)
        let _ = @async.with_timeout_opt(close_ms, () => {
          ignore(conn.send_close())
        }) catch {
          _ => None
        }
      }
      out
    }
    _ => Interrupted(UserRequested("WebSocketConn::with_connect cancelled"))
  }
}

///|
/// A bidirectional byte `@Stream.Channel` over a live WebSocket client
/// connection to `url` (Effect `Socket.makeWebSocketChannel`): the connection
/// opens when the channel starts (options as in `WebSocketConn::connect`),
/// received text and binary messages are emitted as bytes, written chunks are
/// sent as binary messages, and ending the input closes the connection with
/// Close 1000. Opening failures halt the channel with the `SocketError`.
pub fn WebSocketConn::make_channel(
  url : String,
  headers~ : ArrayView[(String, String)] = [],
  max_message_size~ : Int32? = Some(WS_DEFAULT_MAX_MESSAGE_SIZE),
  timeout? : @Concurrent.Duration,
  trust~ : TlsTrust = SystemRoot,
) -> @Stream.Channel[Bytes, Bytes, SocketError, SocketError, Unit, Unit] {
  let headers = headers.to_owned()
  @Stream.Channel::unwrap(async fn() {
    match
      WebSocketConn::connect(
        url,
        headers=headers[:],
        max_message_size~,
        timeout?,
        trust~,
      ) {
      Success(conn) => Success(conn.to_socket().to_channel())
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })
}

///|
/// Duration in whole milliseconds clamped to `1..=Int32::MAX` (`None` stays None).
fn ws_duration_ms(d : @Concurrent.Duration?) -> Int32? {
  guard d is Some(duration) else { return None }
  match duration.to_millis() {
    Some(ms) if ms <= 0L => Some(1)
    Some(ms) if ms > 2147483647L => Some(2147483647)
    Some(ms) => Some(ms.to_int())
    None => Some(2147483647)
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
/// (`Sec-WebSocket-Protocol`), when one was selected. Connections accepted by
/// the HTTP server report it; live clients and loopback pairs return `None`.
pub fn WebSocketConn::protocol(self : WebSocketConn) -> String? {
  self.protocol_val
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
