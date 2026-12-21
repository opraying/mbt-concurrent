/// - **Overlay**: raii-async — Tri-target RFC 6455 connection engine over any byte Socket (server or client role): reader (background task or driven by recv) with automatic pong, close handshake, size limits, permessage-deflate, secure client masking, keepalive pings, idle timeout, byte-bounded receive buffer and serialized backpressured sends.

///|
/// Behaviour of a WebSocket connection (server or client).
///
/// - `max_frame_size` / `max_message_size`: larger incoming frames or
///   messages fail the connection with Close 1009 as soon as their header is
///   read (`None` lifts a limit). For compressed messages
///   `max_message_size` also bounds the inflated size.
/// - `keepalive_interval`: a ping is sent every interval; when nothing at all
///   was received during the following interval the peer is considered dead
///   and the connection is dropped (pending and later `recv` calls fail with
///   `ReadError`). Any received byte counts, so a pong that races the next
///   tick is never lost.
/// - `idle_timeout`: when no data message was sent or received for this long,
///   the connection is closed with 1001 (going away).
/// - `close_timeout`: how long the close handshake waits for the peer's Close
///   frame (or, for a client, for the server to drop the TCP connection)
///   before the transport is closed anyway.
/// - `clock`: drives the three timers (a TestClock makes them deterministic).
/// - `permessage_deflate`: offer (client) or accept (server) the RFC 7692
///   permessage-deflate extension. Off by default: compression costs memory
///   (two 32 KiB windows per connection) and CPU, and compressing secrets
///   next to attacker-controlled data can leak them (CRIME/BREACH).
/// - `random`: the source of client masking keys and `Sec-WebSocket-Key`
///   nonces; `None` uses `@Crypto.SecureRandom::system()`. Where the platform
///   has no entropy source a client cannot send frames, unless one is given.
///
/// Keepalive and the idle timeout need a task group to run in: they apply to
/// connections made by `from_socket`, `with_socket`, `accept`, the HTTP server,
/// and clients opened with a `group` (or by `with_connect`).
pub struct WebSocketOptions {
  max_frame_size : Int32?
  max_message_size : Int32?
  keepalive_interval : @Concurrent.Duration?
  idle_timeout : @Concurrent.Duration?
  close_timeout : @Concurrent.Duration
  clock : @Async.AsyncClock
  permessage_deflate : Bool
  random : @Crypto.SecureRandom?
}

///|
/// Connection options with bounded defaults: 16 MiB frames and messages, a
/// keepalive ping every 30 s, no idle timeout, a 2 s close timeout, no
/// compression, on the live clock with the system random source. See
/// `WebSocketOptions` for each field.
pub fn WebSocketOptions::new(
  max_frame_size~ : Int32? = Some(WS_DEFAULT_MAX_FRAME_SIZE),
  max_message_size~ : Int32? = Some(WS_DEFAULT_MAX_MESSAGE_SIZE),
  keepalive_interval~ : @Concurrent.Duration? = Some(
    @Concurrent.Duration::seconds(30L),
  ),
  idle_timeout~ : @Concurrent.Duration? = None,
  close_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(2L),
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
  permessage_deflate~ : Bool = false,
  random? : @Crypto.SecureRandom,
) -> WebSocketOptions {
  {
    max_frame_size,
    max_message_size,
    keepalive_interval,
    idle_timeout,
    close_timeout,
    clock,
    permessage_deflate,
    random,
  }
}

///|
/// The secure random source of these options (`random`, else the system
/// source); `None` when the platform has none.
fn WebSocketOptions::secure_random(
  self : WebSocketOptions,
) -> @Crypto.SecureRandom? {
  match self.random {
    Some(r) => Some(r)
    None =>
      match @Crypto.SecureRandom::system() {
        Success(r) => Some(r)
        _ => None
      }
  }
}

///|
/// Client masking keys (RFC 6455 section 5.3) drawn from a secure random
/// source, 64 keys per refill.
priv struct WsMasker {
  random : @Crypto.SecureRandom?
  mut pool : Bytes
  mut pos : Int32
}

///|
fn WsMasker::new(random : @Crypto.SecureRandom?) -> WsMasker {
  { random, pool: b"", pos: 0, }
}

///|
/// The next 4-byte key; `None` without a working random source.
fn WsMasker::next(self : WsMasker) -> Bytes? {
  if self.pos + 4 > self.pool.length() {
    guard self.random is Some(r) else { return None }
    guard r.random_bytes(256) is Success(fresh) else { return None }
    self.pool = fresh
    self.pos = 0
  }
  let key = self.pool[self.pos:self.pos + 4].to_owned()
  self.pos = self.pos + 4
  Some(key)
}

///|
/// State of one connection.
priv struct WsEngine {
  socket : Socket
  /// Where the reader and timers run; `None`: `recv` drives the reader.
  group : @async.TaskGroup?
  role : WebSocketRole
  options : WebSocketOptions
  decoder : WebSocketDecoder
  /// Serializes frame writes (and the compressor, whose context must follow
  /// wire order): the reader (pongs, close replies) and the application
  /// write concurrently.
  send_lock : @async.Mutex
  /// Serializes readers when `recv` drives the reader.
  recv_lock : @async.Mutex
  deflater : WsDeflater?
  masker : WsMasker
  inbound : @State.Queue[WebSocketMessage, SocketError]
  /// Most bytes of received messages buffered before the reader stops
  /// reading (one message is always admitted).
  budget : Int32
  mut buffered : Int32
  mut space_waiter : @Async.Deferred[Unit, Unit]?
  /// The transport is closed.
  mut closed : Bool
  /// The application called `close`.
  mut closed_locally : Bool
  mut close_sent : Bool
  mut close_received : Bool
  /// Completed when the transport is closed.
  done : @Async.Deferred[Unit, Unit]
  pings : Map[Bytes, @Async.Deferred[Unit, SocketError]]
  /// Something was received since the last keepalive tick.
  mut rx_since_tick : Bool
  /// Clock time of the last data message sent or received.
  mut last_activity : Int64
  close_ms : Int64
  /// A failure was returned by `recv`; later calls report the end.
  mut failure_reported : Bool
  /// Set when keepalive declared the peer dead.
  mut keepalive_error : SocketError?
}

///|
/// Milliseconds of a duration, at least 1.
fn ws_millis(d : @Concurrent.Duration) -> Int64 {
  match d.to_millis() {
    Some(ms) if ms <= 0L => 1L
    Some(ms) => ms
    None => 9223372036854775807L
  }
}

///|
fn ws_message_size(m : WebSocketMessage) -> Int32 {
  let len = match m {
    Text(s) => s.length()
    Binary(b) => b.length()
  }
  if len <= 0 {
    1
  } else {
    len
  }
}

///|
/// A close reason that fits a control frame (at most 123 UTF-8 bytes).
fn ws_fit_reason(reason : String) -> String {
  if @utf8.encode(reason[:]).length() <= WS_MAX_CONTROL_PAYLOAD - 2 {
    reason
  } else {
    ""
  }
}

///|
/// Close the transport (idempotent): end the receive queue unless a failure
/// was recorded first, and wake every waiter.
fn WsEngine::shutdown(self : WsEngine) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  ignore(self.inbound.end())
  self.socket.close()
  for _, waiter in self.pings {
    ignore(waiter.fail(WriteError("websocket closed before the pong arrived")))
  }
  if self.space_waiter is Some(d) {
    self.space_waiter = None
    ignore(d.succeed(()))
  }
  ignore(self.done.succeed(()))
}

///|
/// Record a failure for the receiver, then close the transport.
fn WsEngine::fail(self : WsEngine, err : SocketError) -> Unit {
  if !self.closed {
    ignore(self.inbound.fail(err))
  }
  self.shutdown()
}

///|
/// Serialize a frame for the wire: compress data frames when asked and
/// permessage-deflate is in use, mask client frames.
fn WsEngine::encode(
  self : WsEngine,
  frame : WebSocketFrame,
  compress : Bool,
) -> Bytes? {
  let frame = match self.deflater {
    Some(d) if compress =>
      { ..frame, rsv: 4, payload: d.compress(frame.payload[:]), }
    _ => frame
  }
  match self.role {
    Client =>
      match self.masker.next() {
        Some(key) => Some(frame.encode(mask_key=key))
        None => None
      }
    Server => Some(frame.encode())
  }
}

///|
/// Write one frame under the send lock. A failed or cancelled write may leave
/// a partial frame on the wire, so it closes the transport.
async fn WsEngine::write_frame(
  self : WsEngine,
  frame : WebSocketFrame,
  what : String,
  compress~ : Bool = false,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  if self.closed {
    return Failure(WriteError("websocket is closed"))
  }
  let writing : Ref[Bool] = { val: false, }
  let no_random : Ref[Bool] = { val: false, }
  let res = @async.handle_cancellation(() => {
    self.send_lock.acquire()
    defer self.send_lock.release()
    if self.closed || @async.is_being_cancelled() {
      return None
    }
    guard self.encode(frame, compress) is Some(bytes) else {
      no_random.val = true
      return None
    }
    writing.val = true
    Some(self.socket.write(bytes))
  }) catch {
    err => {
      self.shutdown()
      return Failure(WriteError(@debug.to_string(err)))
    }
  }
  if no_random.val {
    return Failure(
      WriteError(
        "no secure random source for client masking keys; pass WebSocketOptions random",
      ),
    )
  }
  match res {
    Some(Some(Success(_))) => Success(())
    Some(Some(Failure(e))) | Some(Some(FailureWithCleanup(e, _))) => {
      self.shutdown()
      Failure(e)
    }
    Some(Some(Defect(d))) => {
      self.shutdown()
      Defect(d)
    }
    Some(Some(Interrupted(_))) | Some(Some(InterruptedWithCleanup(_, _))) => {
      self.shutdown()
      Interrupted(UserRequested("WebSocketConn::\{what} cancelled"))
    }
    Some(None) =>
      if self.closed {
        Failure(WriteError("websocket is closed"))
      } else {
        Interrupted(UserRequested("WebSocketConn::\{what} cancelled"))
      }
    None => {
      if writing.val {
        self.shutdown()
      }
      Interrupted(UserRequested("WebSocketConn::\{what} cancelled"))
    }
  }
}

///|
/// Write a control frame bounded by the close timeout; the transport is
/// closed when it does not finish in time.
async fn WsEngine::bounded_write(
  self : WsEngine,
  frame : WebSocketFrame,
  what : String,
) -> Unit {
  let exit = self.options.clock.timeout_exit(
    @Concurrent.Duration::millis(self.close_ms),
    async fn() -> @Concurrent.Exit[Unit, SocketError] {
      match self.write_frame(frame, what) {
        Success(_) => ExitSuccess(())
        _ => ExitFailure(@Concurrent.Cause::fail(WriteError(what)))
      }
    },
  )
  if !(exit is ExitSuccess(_)) {
    self.shutdown()
  }
}

///|
async fn WsEngine::send_data(
  self : WsEngine,
  opcode : WebSocketOpcode,
  payload : Bytes,
  what : String,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  if self.closed || self.close_sent {
    return Failure(WriteError("websocket is closed"))
  }
  let out = self.write_frame(
    { fin: true, rsv: 0, opcode, payload, },
    what,
    compress=true,
  )
  if out is Success(_) {
    self.last_activity = self.options.clock.now_ms()
  }
  out
}

///|
/// Start the close handshake: send Close, wait (bounded by the close
/// timeout) for the peer's answer, then close the transport.
async fn WsEngine::send_close(
  self : WsEngine,
  code : Int32,
  reason : String,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  if self.closed || self.close_sent {
    return Failure(WriteError("websocket is closed"))
  }
  self.close_sent = true
  match self.write_frame(WebSocketFrame::close(code~, reason~), "send_close") {
    Success(_) => ()
    other => {
      self.shutdown()
      return other
    }
  }
  if !self.closed {
    let _ = self.options.clock.timeout_exit(
      @Concurrent.Duration::millis(self.close_ms),
      async fn() -> @Concurrent.Exit[Unit, Unit] {
        match self.group {
          Some(_) => self.done.wait()
          None => {
            // Nobody else reads: drive the reader until the peer's Close
            // (data still in flight is discarded).
            self.recv_lock.acquire()
            defer self.recv_lock.release()
            while !self.closed {
              if self.pump() is None {
                break
              }
            }
            ExitSuccess(())
          }
        }
      },
    )
  }
  self.shutdown()
  Success(())
}

///|
/// Read and discard until the peer closes the transport, at most for the
/// close timeout and 256 KiB: closing a TCP socket with unread input resets
/// it, and the reset can destroy our last frame before the peer reads it.
async fn WsEngine::drain_until_eof(self : WsEngine) -> Unit {
  if self.closed {
    return
  }
  let _ = self.options.clock.timeout_exit(
    @Concurrent.Duration::millis(self.close_ms),
    async fn() -> @Concurrent.Exit[Unit, Unit] {
      let mut drained = 0
      while drained < 262144 && !self.closed {
        guard self.socket.read() is Success(Some(chunk)) else { break }
        drained = drained + chunk.length()
      }
      ExitSuccess(())
    },
  )
}

///|
/// The peer sent Close: answer it (unless we started the handshake), then
/// report the code to the receiver, so that `recv` returns only after the
/// answer is on the wire. A server then closes the TCP connection (RFC 6455
/// section 7.1.1: the server closes first); a client waits for the server to
/// do so, at most for the close timeout.
async fn WsEngine::on_close_frame(
  self : WsEngine,
  code : Int32?,
  reason : String,
) -> Unit {
  self.close_received = true
  let initiated_here = self.close_sent
  if !self.close_sent {
    self.close_sent = true
    self.bounded_write(WebSocketFrame::close(code?), "close")
  }
  if !initiated_here {
    match code {
      None | Some(1000) | Some(1001) => ()
      Some(c) => ignore(self.inbound.fail(CloseError(code=c, reason~)))
    }
  }
  match self.role {
    Server => self.shutdown()
    Client => {
      ignore(self.inbound.end())
      self.drain_until_eof()
      self.shutdown()
    }
  }
}

///|
/// Fail the connection after a protocol violation (RFC 6455 section 7.1.7):
/// send Close with the violation's code, then discard what the peer still
/// sends until it closes (see `drain_until_eof`). The receiver sees the
/// failure once the transport is closed.
async fn WsEngine::on_violation(
  self : WsEngine,
  code : Int32,
  reason : String,
) -> Unit {
  if !self.close_sent {
    self.close_sent = true
    self.bounded_write(
      WebSocketFrame::close(code~, reason=ws_fit_reason(reason)),
      "close",
    )
  }
  self.drain_until_eof()
  self.fail(CloseError(code~, reason~))
}

///|
/// Hand a received message to `recv`, waiting while the receive buffer is
/// over budget. Returns false when the reader must stop.
async fn WsEngine::deliver(self : WsEngine, m : WebSocketMessage) -> Bool {
  let size = ws_message_size(m)
  while !self.closed &&
        self.buffered > 0 &&
        self.buffered.to_int64() + size.to_int64() > self.budget.to_int64() {
    let waiter : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    self.space_waiter = Some(waiter)
    guard waiter.wait() is ExitSuccess(_) else { return false }
  }
  if self.closed {
    return false
  }
  self.buffered = self.buffered + size
  ignore(self.inbound.offer(m))
  true
}

///|
/// Decode (reading the transport as needed) until the next data message,
/// handling control frames on the way. `None` once the connection is over:
/// the outcome (end or failure) is then recorded in `inbound` and the
/// transport closed. Bytes after the message stay in the decoder, so one
/// call never inflates more than one message.
async fn WsEngine::pump(self : WsEngine) -> WebSocketMessage? {
  for ;; {
    if self.closed {
      return None
    }
    let event = self.decoder.next() catch {
      WebSocketProtocolError(code~, reason~) => {
        self.on_violation(code, reason)
        return None
      }
    }
    match event {
      Some(Message(m)) => {
        self.last_activity = self.options.clock.now_ms()
        return Some(m)
      }
      Some(Ping(payload)) =>
        if !self.close_sent {
          ignore(
            self.write_frame(WebSocketFrame::new(Pong, payload[:]), "pong"),
          )
        }
      Some(Pong(payload)) =>
        if self.pings.get(payload) is Some(waiter) {
          ignore(waiter.succeed(()))
        }
      Some(Close(code~, reason~)) => {
        self.on_close_frame(code, reason)
        self.shutdown()
        return None
      }
      None => {
        let chunk = match self.socket.read() {
          Success(Some(c)) => c
          Success(None) => {
            if !(self.close_received || self.close_sent) {
              self.fail(
                CloseError(
                  code=1006,
                  reason="connection closed without a close frame",
                ),
              )
            }
            self.shutdown()
            return None
          }
          Failure(e) | FailureWithCleanup(e, _) => {
            if !(self.close_received || self.close_sent) {
              self.fail(e)
            }
            self.shutdown()
            return None
          }
          _ => {
            self.shutdown()
            return None
          }
        }
        if @async.is_being_cancelled() {
          self.shutdown()
          return None
        }
        self.rx_since_tick = true
        self.decoder.feed(chunk[:])
      }
    }
  }
}

///|
/// The background reader: pump messages into the receive buffer until the
/// connection ends.
async fn WsEngine::run_reader(self : WsEngine) -> Unit {
  while self.pump() is Some(m) {
    if !self.deliver(m) {
      return
    }
  }
}

///|
/// Keepalive: ping every interval; drop the connection when nothing was
/// received during the interval after a ping.
async fn WsEngine::run_keepalive(
  self : WsEngine,
  group : @async.TaskGroup,
  interval_ms : Int64,
) -> Unit {
  let mut pinged = false
  let mut seq = 0
  while !self.closed {
    if !self.options.clock.sleep_ms(interval_ms) || @async.is_being_cancelled() {
      return
    }
    if self.closed || self.close_sent {
      return
    }
    if pinged && !self.rx_since_tick {
      let err = ReadError(
        "WebSocket keepalive: nothing received within \{interval_ms} ms of a ping",
      )
      self.keepalive_error = Some(err)
      self.fail(err)
      return
    }
    self.rx_since_tick = false
    pinged = true
    seq = seq + 1
    let payload = @utf8.encode("keepalive-\{seq}")
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      ignore(
        self.write_frame(WebSocketFrame::new(Ping, payload[:]), "keepalive"),
      )
    })
  }
}

///|
/// Idle timeout: close with 1001 once no data message moved for `idle_ms`.
async fn WsEngine::run_idle(self : WsEngine, idle_ms : Int64) -> Unit {
  while !self.closed && !self.close_sent {
    let now = self.options.clock.now_ms()
    let deadline = self.last_activity + idle_ms
    if now >= deadline {
      ignore(self.send_close(1001, "idle timeout"))
      return
    }
    if !self.options.clock.sleep_ms(deadline - now) ||
      @async.is_being_cancelled() {
      return
    }
  }
}

///|
async fn WsEngine::recv(
  self : WsEngine,
) -> @Concurrent.Outcome[WebSocketMessage?, SocketError] noraise {
  if self.closed_locally || self.failure_reported {
    return Success(None)
  }
  if self.group is None {
    // No background reader: this call reads.
    let got = @async.handle_cancellation(() => {
      self.recv_lock.acquire()
      defer self.recv_lock.release()
      if self.closed {
        return None
      }
      self.pump()
    }) catch {
      err => {
        self.fail(ReadError(@debug.to_string(err)))
        return Failure(ReadError(@debug.to_string(err)))
      }
    }
    match got {
      Some(Some(m)) => return Success(Some(m))
      Some(None) =>
        if @async.is_being_cancelled() {
          return Interrupted(UserRequested("WebSocketConn::recv cancelled"))
        }
      None => return Interrupted(UserRequested("WebSocketConn::recv cancelled"))
    }
    // The connection is over: the outcome is in inbound.
    self.shutdown()
  }
  match self.inbound.take() {
    Value(m) => {
      self.buffered = self.buffered - ws_message_size(m)
      if self.space_waiter is Some(d) {
        self.space_waiter = None
        ignore(d.succeed(()))
      }
      Success(Some(m))
    }
    Done => Success(None)
    Failed(_) if self.closed_locally => Success(None)
    Failed(cause) => {
      self.failure_reported = true
      match cause.first_failure() {
        Some(e) => Failure(e)
        None => Failure(ReadError(@debug.to_string(cause)))
      }
    }
    Interrupted(_) if self.closed_locally => Success(None)
    Interrupted(reason) => Interrupted(reason)
  }
}

///|
async fn WsEngine::ping(
  self : WsEngine,
  payload : BytesView,
) -> @Concurrent.Outcome[Unit, SocketError] noraise {
  if self.closed || self.close_sent {
    return Failure(WriteError("websocket is closed"))
  }
  let key = payload.to_owned()
  if self.pings.contains(key) {
    return Failure(
      WriteError("a ping with the same payload is already waiting for its pong"),
    )
  }
  let waiter : @Async.Deferred[Unit, SocketError] = @Async.Deferred::new()
  self.pings[key] = waiter
  defer self.pings.remove(key)
  match self.write_frame(WebSocketFrame::new(Ping, payload), "ping") {
    Success(_) => ()
    other => return other
  }
  match waiter.wait() {
    ExitSuccess(_) => Success(())
    ExitFailure(cause) =>
      match cause.first_failure() {
        Some(e) => Failure(e)
        None => Interrupted(UserRequested("WebSocketConn::ping cancelled"))
      }
  }
}

///|
/// Start the engine over an upgraded `socket`. With a `group` the reader,
/// keepalive and idle timer run there; without one `recv` drives the reader
/// and there are no timers.
fn ws_start_engine(
  socket : Socket,
  group : @async.TaskGroup?,
  role : WebSocketRole,
  options : WebSocketOptions,
  protocol : String?,
  deflate : WebSocketDeflate?,
) -> WebSocketConn {
  let budget = match options.max_message_size {
    Some(n) if n > 0 => n
    Some(_) => 1
    None => WS_DEFAULT_MAX_MESSAGE_SIZE
  }
  let engine : WsEngine = {
    socket,
    group,
    role,
    options,
    decoder: WebSocketDecoder::new(
      role~,
      max_frame_size=options.max_frame_size,
      max_message_size=options.max_message_size,
      permessage_deflate?=deflate,
    ),
    send_lock: @async.Mutex(),
    recv_lock: @async.Mutex(),
    deflater: match deflate {
      Some(p) => WsDeflater::for_role(p, role)
      None => None
    },
    masker: WsMasker::new(
      if role is Client {
        options.secure_random()
      } else {
        None
      },
    ),
    inbound: @State.Queue::unbounded(),
    budget,
    buffered: 0,
    space_waiter: None,
    closed: false,
    closed_locally: false,
    close_sent: false,
    close_received: false,
    done: @Async.Deferred::new(),
    pings: Map([]),
    rx_since_tick: false,
    last_activity: options.clock.now_ms(),
    close_ms: ws_millis(options.close_timeout),
    failure_reported: false,
    keepalive_error: None,
  }
  if group is Some(g) {
    g.spawn_bg(no_wait=true, allow_failure=true, () => engine.run_reader())
    if options.keepalive_interval is Some(d) {
      let ms = ws_millis(d)
      g.spawn_bg(no_wait=true, allow_failure=true, () => {
        engine.run_keepalive(g, ms)
      })
    }
    if options.idle_timeout is Some(d) {
      let ms = ws_millis(d)
      g.spawn_bg(no_wait=true, allow_failure=true, () => engine.run_idle(ms))
    }
  }
  make_ws_conn(
    send_text=text => engine.send_data(Text, @utf8.encode(text), "send_text"),
    send_bytes=bytes => engine.send_data(Binary, bytes.to_owned(), "send_bytes"),
    ping=payload => engine.ping(payload),
    recv=() => engine.recv(),
    close=() => {
      engine.closed_locally = true
      engine.shutdown()
    },
    is_closed=() => engine.closed || engine.close_sent,
    send_close=(code, reason) => engine.send_close(code, reason),
    protocol?,
    keepalive_error=() => engine.keepalive_error,
    extensions=match deflate {
      Some(d) => d.to_header()
      None => ""
    },
  )
}

///|
/// Run the WebSocket protocol over an already upgraded byte `socket` (after
/// the HTTP handshake) and return the connection. A background reader is
/// spawned in `group` and runs until the connection closes; it answers pings,
/// completes the close handshake, enforces `options` and buffers received
/// messages for `recv` (at most about `max_message_size` bytes; beyond that it
/// stops reading, which pushes back on the peer through TCP). Keepalive and
/// idle timers also run in `group`.
///
/// - `role`: `Server` (default) requires masked frames from the peer and sends
///   unmasked ones; `Client` does the opposite with keys from the secure
///   random source of `options`.
/// - `protocol`: the subprotocol negotiated by the handshake, reported by
///   `WebSocketConn::protocol`.
/// - `deflate`: the permessage-deflate parameters negotiated by the
///   handshake (RFC 7692); data messages are then compressed and compressed
///   messages accepted.
///
/// Sends wait for the transport to accept the frame (backpressure) and are
/// serialized with each other and with the reader's control frames, so any
/// number of tasks may send at once. `recv` returns `Success(None)`
/// after a 1000/1001/1005 close or a local close, and
/// `Failure(CloseError(code~, reason~))` for any other code, for a protocol
/// violation (1002, 1007, 1009, sent to the peer too) and for a transport that
/// ends without a Close frame (1006). `send_close` waits up to
/// `close_timeout` for the peer's Close before closing the transport.
pub fn WebSocketConn::from_socket(
  socket : Socket,
  group : @async.TaskGroup,
  role~ : WebSocketRole = Server,
  options~ : WebSocketOptions = WebSocketOptions::new(),
  protocol? : String,
  deflate? : WebSocketDeflate,
) -> WebSocketConn {
  ws_start_engine(socket, Some(group), role, options, protocol, deflate)
}

///|
/// Run the WebSocket protocol over an already upgraded byte `socket` (see
/// `WebSocketConn::from_socket` for `role`, `options` and `deflate`), pass the
/// connection to `f`, and always close it on return, error, or cancellation.
/// When `f` returns with the connection still open, the close handshake runs
/// first (Close 1000, bounded by `close_timeout`).
pub async fn[A] WebSocketConn::with_socket(
  socket : Socket,
  f : async (WebSocketConn) -> @Concurrent.Outcome[A, SocketError],
  role~ : WebSocketRole = Server,
  options~ : WebSocketOptions = WebSocketOptions::new(),
  deflate? : WebSocketDeflate,
) -> @Concurrent.Outcome[A, SocketError] noraise {
  let result : Ref[@Concurrent.Outcome[A, SocketError]?] = { val: None, }
  let ran = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let conn = WebSocketConn::from_socket(
        socket,
        group,
        role~,
        options~,
        deflate?,
      )
      defer conn.close()
      result.val = Some(f(conn))
      if !conn.is_closed() {
        ignore(conn.send_close())
      }
    })
  }) catch {
    err => {
      socket.close()
      return Defect({
        message: "WebSocketConn::with_socket raised: \{@debug.to_string(err)}",
        location: "WebSocketConn::with_socket",
      })
    }
  }
  match (ran, result.val) {
    (Some(_), Some(out)) => out
    _ => {
      socket.close()
      Interrupted(UserRequested("WebSocketConn::with_socket cancelled"))
    }
  }
}
