/// - **Overlay**: raii-async — Typed RPC client with unary/streaming calls, automatic request batching, W3C traceparent propagation, and HTTP/duplex protocols.

///|
const CLIENT_STREAM_RECV_QUEUE_FRAMES : Int32 = 256

///|
priv enum StreamFrame {
  FrameChunks(Array[Json])
  FrameExit(ExitEncoded)
  FrameError(RpcClientError)
  FrameInterrupt(@Concurrent.CancelReason)
}

///|
priv struct PendingStreamEntry {
  queue : @async.Queue[StreamFrame]
  mut overflowed : RpcClientError?
  mut interrupted : @Concurrent.CancelReason?
}

///|
fn PendingStreamEntry::new() -> PendingStreamEntry {
  {
    queue: @async.Queue(kind=Blocking(CLIENT_STREAM_RECV_QUEUE_FRAMES)),
    overflowed: None,
    interrupted: None,
  }
}

///|
priv enum PendingCall {
  PendingUnary(@Async.Deferred[ExitEncoded, RpcClientError])
  PendingStream(PendingStreamEntry)
}

///|
priv struct ClientRouterState {
  pending : Map[RequestId, PendingCall]
  mut closed : Bool
  /// The serialization's hole codec (`None`: JSON holes) and the hole
  /// layouts of each pending request.
  holes : RpcHoleCodec?
  routes : Map[RequestId, RpcHoleRoute]
}

///|
fn ClientRouterState::new(
  serialization? : RpcSerialization,
) -> ClientRouterState {
  {
    pending: Map([]),
    closed: false,
    holes: serialization.bind(s => s.hole_codec()),
    routes: Map([]),
  }
}

///|
/// Fill the payload hole of a request for `def` and remember the layouts its
/// responses decode with.
fn ClientRouterState::forget(self : ClientRouterState, id : RequestId) -> Unit {
  self.pending.remove(id)
  self.routes.remove(id)
}

///|
fn ClientRouterState::prepare_request(
  self : ClientRouterState,
  id : RequestId,
  def : RpcDef,
  payload : Json,
  discard : Bool,
) -> Json raise RpcClientError {
  guard self.holes is Some(h) else { payload }
  let filled = h.encode_payload(def, payload) catch {
    err =>
      raise RpcClientError::encode(
        "RPC payload encode failed: \{err.message()}",
      )
  }
  self.routes[id] = h.route(Some(def), discard)
  filled
}

///|
/// Decode the holes of a response from the server (exits and chunks).
fn ClientRouterState::resolve(
  self : ClientRouterState,
  msg : FromServer,
) -> FromServer raise @Encoding.EncodingError {
  guard self.holes is Some(h) else { msg }
  match msg {
    Exit(request_id~, exit~) =>
      match self.routes.get(request_id) {
        Some(route) => {
          self.routes.remove(request_id)
          Exit(request_id~, exit=h.decode_exit(route, exit))
        }
        None => msg
      }
    Chunk(request_id~, values~) =>
      match self.routes.get(request_id) {
        Some(route) => Chunk(request_id~, values=h.decode_chunk(route, values))
        None => msg
      }
    _ => msg
  }
}

///|
fn PendingStreamEntry::try_push_or_overflow(
  self : PendingStreamEntry,
  frame : StreamFrame,
  fallback_err? : RpcClientError,
) -> Bool {
  let ok = self.queue.try_put(frame) catch { _ => false }
  if !ok {
    if self.overflowed is None {
      self.overflowed = Some(
        fallback_err.unwrap_or(
          RpcClientError::protocol("RPC stream receive buffer overflow"),
        ),
      )
    }
    self.queue.close()
  }
  ok
}

///|
fn ClientRouterState::deliver(
  self : ClientRouterState,
  wire_msg : FromServer,
) -> Unit {
  let msg = self.resolve(wire_msg) catch {
    err => {
      if wire_msg is (Exit(request_id~, ..) | Chunk(request_id~, ..)) {
        self.routes.remove(request_id)
        self.fail_one(
          request_id,
          RpcClientError::decode("RPC response decode failed: \{err.message()}"),
        )
      }
      return
    }
  }
  match msg {
    Pong => ()
    Exit(request_id~, exit~) =>
      if self.pending.get(request_id) is Some(entry) {
        self.pending.remove(request_id)
        match entry {
          PendingUnary(d) => ignore(d.succeed(exit))
          PendingStream(s) => ignore(s.try_push_or_overflow(FrameExit(exit)))
        }
      }
    Chunk(request_id~, values~) =>
      if self.pending.get(request_id) is Some(PendingStream(s)) {
        if !s.try_push_or_overflow(FrameChunks(values)) {
          self.pending.remove(request_id)
          self.routes.remove(request_id)
        }
      }
    // A server `Defect` ends every pending call with that defect (Effect
    // `clearEntries(Exit.die(defect))`): calls see a `Defect` outcome.
    Defect(defect_json) => self.exit_all(Failure([Die(defect_json)]))
    ClientProtocolError(error~, request_ids~) =>
      match request_ids {
        Some(ids) =>
          for id in ids {
            self.fail_one(id, error)
          }
        None => self.fail_all(error)
      }
  }
}

///|
async fn ClientRouterState::deliver_async(
  self : ClientRouterState,
  wire_msg : FromServer,
) -> Unit noraise {
  let msg = self.resolve(wire_msg) catch {
    err => {
      if wire_msg is (Exit(request_id~, ..) | Chunk(request_id~, ..)) {
        self.routes.remove(request_id)
        self.fail_one(
          request_id,
          RpcClientError::decode("RPC response decode failed: \{err.message()}"),
        )
      }
      return
    }
  }
  match msg {
    Pong => ()
    Exit(request_id~, exit~) =>
      if self.pending.get(request_id) is Some(entry) {
        self.pending.remove(request_id)
        match entry {
          PendingUnary(d) => ignore(d.succeed(exit))
          PendingStream(s) => s.queue.put(FrameExit(exit)) catch { _ => () }
        }
      }
    Chunk(request_id~, values~) =>
      if self.pending.get(request_id) is Some(PendingStream(s)) {
        s.queue.put(FrameChunks(values)) catch {
          _ => ()
        }
      }
    Defect(defect_json) => self.exit_all(Failure([Die(defect_json)]))
    ClientProtocolError(error~, request_ids~) =>
      match request_ids {
        Some(ids) =>
          for id in ids {
            self.fail_one(id, error)
          }
        None => self.fail_all(error)
      }
  }
}

///|
fn ClientRouterState::fail_one(
  self : ClientRouterState,
  request_id : RequestId,
  err : RpcClientError,
) -> Unit {
  self.routes.remove(request_id)
  if self.pending.get(request_id) is Some(entry) {
    self.pending.remove(request_id)
    match entry {
      PendingUnary(d) => ignore(d.fail(err))
      PendingStream(s) =>
        ignore(s.try_push_or_overflow(FrameError(err), fallback_err=err))
    }
  }
}

///|
fn ClientRouterState::interrupt_one(
  self : ClientRouterState,
  request_id : RequestId,
  reason : @Concurrent.CancelReason,
) -> Unit {
  self.routes.remove(request_id)
  if self.pending.get(request_id) is Some(entry) {
    self.pending.remove(request_id)
    match entry {
      PendingUnary(d) => ignore(d.interrupt(reason))
      PendingStream(s) => {
        let ok = s.queue.try_put(FrameInterrupt(reason)) catch { _ => false }
        if !ok {
          s.interrupted = Some(reason)
          s.queue.close()
        }
      }
    }
  }
}

///|
fn ClientRouterState::exit_all(
  self : ClientRouterState,
  exit : ExitEncoded,
) -> Unit {
  let entries : Array[PendingCall] = []
  for _, v in self.pending {
    entries.push(v)
  }
  self.pending.clear()
  self.routes.clear()
  for entry in entries {
    match entry {
      PendingUnary(d) => ignore(d.succeed(exit))
      PendingStream(s) => ignore(s.try_push_or_overflow(FrameExit(exit)))
    }
  }
}

///|
fn ClientRouterState::fail_all(
  self : ClientRouterState,
  err : RpcClientError,
) -> Unit {
  let entries : Array[(RequestId, PendingCall)] = []
  for k, v in self.pending {
    entries.push((k, v))
  }
  self.pending.clear()
  self.routes.clear()
  for pair in entries {
    match pair.1 {
      PendingUnary(d) => ignore(d.fail(err))
      PendingStream(s) =>
        ignore(s.try_push_or_overflow(FrameError(err), fallback_err=err))
    }
  }
}

///|
/// Client-side RPC transport protocol (Effect `RpcClient.Protocol`).
pub struct RpcClientProtocol {
  supports_ack : Bool
  supports_span_propagation : Bool
  priv state : ClientRouterState
  priv send_unary : async (RpcRequestEnvelope) -> @Concurrent.Outcome[
    Unit,
    RpcClientError,
  ] noraise
  priv send_stream : async (RpcRequestEnvelope) -> @Concurrent.Outcome[
    Unit,
    RpcClientError,
  ] noraise
  priv send_client_stream : async (
    RpcRequestEnvelope,
    @Stream.Stream[Array[Json], RpcClientError],
  ) -> @Concurrent.Outcome[Unit, RpcClientError] noraise
  priv send_control : async (FromClient) -> @Concurrent.Outcome[
    Unit,
    RpcClientError,
  ] noraise
  priv on_close : () -> Unit
}

///|
/// Feed an incoming `FromServer` message into this client protocol.
pub fn RpcClientProtocol::write(
  self : RpcClientProtocol,
  message : FromServer,
) -> Unit {
  self.state.deliver(message)
}

///|
/// Close this client protocol and fail all stranded pending calls with
/// `RpcClientError::Disconnected`.
pub fn RpcClientProtocol::close(
  self : RpcClientProtocol,
  reason~ : String = "RpcClient closed",
) -> Unit {
  let was_closed = self.state.closed
  self.state.closed = true
  self.state.fail_all(RpcClientError::disconnected(reason))
  if !was_closed {
    (self.on_close)()
  }
}

///|
/// Returns `true` when this client protocol has been closed.
pub fn RpcClientProtocol::is_closed(self : RpcClientProtocol) -> Bool {
  self.state.closed
}

///|
let rpc_client_protocol_tag : @Layer.ServiceTag[RpcClientProtocol] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcClient/Protocol",
)

///|
/// Service tag under which `RpcClientProtocol` is stored in a `@Layer.Context`.
pub fn RpcClientProtocol::tag() -> @Layer.ServiceTag[RpcClientProtocol] {
  rpc_client_protocol_tag
}

///|
/// Build an in-memory duplex `RpcClientProtocol` backed by a direct `on_from_client`
/// callback without wire serialization. `serialization` (optional) supplies
/// the hole codec of a binary serialization (Effect `Protocol.codecFor`).
pub fn RpcClientProtocol::make_duplex(
  on_from_client~ : async (FromClient) -> Unit noraise,
  supports_ack~ : Bool = true,
  supports_span_propagation~ : Bool = true,
  serialization? : RpcSerialization,
) -> RpcClientProtocol {
  let state = ClientRouterState::new(serialization?)
  let send_any : async (FromClient) -> @Concurrent.Outcome[Unit, RpcClientError] noraise = msg => {
    on_from_client(msg)
    Success(())
  }
  let send_client_stream : async (
    RpcRequestEnvelope,
    @Stream.Stream[Array[Json], RpcClientError],
  ) -> @Concurrent.Outcome[Unit, RpcClientError] noraise = (env, chunks) => {
    on_from_client(Request(env))
    let out = chunks.run_for_each(async fn(values) {
      if values.length() > 0 {
        on_from_client(ClientChunk(request_id=env.id, values~))
      }
      Success(())
    })
    match out {
      Success(_) => {
        on_from_client(ClientEnd(request_id=env.id))
        Success(())
      }
      Failure(err) | FailureWithCleanup(err, _) => {
        on_from_client(Interrupt(request_id=env.id))
        Failure(err)
      }
      Defect(d) => {
        on_from_client(Interrupt(request_id=env.id))
        Defect(d)
      }
      Interrupted(r) => {
        on_from_client(Interrupt(request_id=env.id))
        Interrupted(r)
      }
      InterruptedWithCleanup(r, c) => {
        on_from_client(Interrupt(request_id=env.id))
        InterruptedWithCleanup(r, c)
      }
    }
  }
  {
    supports_ack,
    supports_span_propagation,
    state,
    send_unary: env => send_any(Request(env)),
    send_stream: env => send_any(Request(env)),
    send_client_stream,
    send_control: send_any,
    on_close: () => (),
  }
}

///|
priv struct HttpBatchState {
  queued : Array[RpcRequestEnvelope]
  mut flush_scheduled : Bool
}

///|
async fn execute_http_frames(
  http_client : @Http.HttpClient,
  url : String,
  serialization : RpcSerialization,
  state : ClientRouterState,
  requests : Array[RpcRequestEnvelope],
  frames : Array[FromClient],
) -> @Concurrent.Outcome[Unit, RpcClientError] noraise {
  if requests.length() == 0 {
    return Success(())
  }
  let parser = serialization.make_parser()
  let mut req_headers = @Http.Headers::empty()
  for env in requests {
    req_headers = req_headers.merge(@Http.Headers::from_input(env.headers))
    if env.trace_id is Some(tid) && env.span_id is Some(sid) {
      let flags = if env.sampled.unwrap_or(true) { "01" } else { "00" }
      let trace32 = tid.pad_start(32, '0')
      req_headers = req_headers.set(
        "traceparent",
        "00-\{trace32}-\{sid}-\{flags}",
      )
    }
  }
  // Headers travel on the HTTP request, so the wire frames carry none.
  let frames = frames.map(frame => {
    match frame {
      Request(env) if env.headers.length() > 0 =>
        Request({ ..env, headers: [], })
      other => other
    }
  })
  let body = if serialization.is_binary() {
    match parser.encode_from_client_batch_bytes(frames) {
      Some(bytes) =>
        @Http.HttpBody::uint8_array(
          bytes,
          content_type=serialization.content_type,
        )
      None => {
        let err = RpcClientError::encode(
          "Failed to encode binary RPC HTTP request batch",
        )
        for env in requests {
          state.fail_one(env.id, err)
        }
        return Success(())
      }
    }
  } else {
    let encoded = match parser.encode_from_client_batch(frames) {
      Some(s) => s
      None => {
        let err = RpcClientError::encode(
          "Failed to encode RPC HTTP request batch",
        )
        for env in requests {
          state.fail_one(env.id, err)
        }
        return Success(())
      }
    }
    @Http.HttpBody::text(encoded, content_type=serialization.content_type)
  }
  let http_out = http_client.post(url, headers=req_headers, body~)
  let response = match http_out {
    Success(resp) => resp
    Failure(err) | FailureWithCleanup(err, _) => {
      let rpc_err = RpcClientError::http(err)
      for env in requests {
        state.fail_one(env.id, rpc_err)
      }
      return Success(())
    }
    Defect(d) => {
      let rpc_err = RpcClientError::defect(d.message, cause=d.location)
      for env in requests {
        state.fail_one(env.id, rpc_err)
      }
      return Success(())
    }
    Interrupted(r) => {
      for env in requests {
        state.interrupt_one(env.id, r)
      }
      return Interrupted(r)
    }
    InterruptedWithCleanup(r, c) => {
      for env in requests {
        state.interrupt_one(env.id, r)
      }
      return InterruptedWithCleanup(r, c)
    }
  }
  if response.status < 200 || response.status >= 300 {
    let body_desc = match response.text() {
      Success(s) =>
        if s.length() > 0 {
          s
        } else {
          "HTTP status \{response.status}"
        }
      Interrupted(r) => {
        for env in requests {
          state.interrupt_one(env.id, r)
        }
        return Interrupted(r)
      }
      InterruptedWithCleanup(r, c) => {
        for env in requests {
          state.interrupt_one(env.id, r)
        }
        return InterruptedWithCleanup(r, c)
      }
      _ => "HTTP status \{response.status}"
    }
    let rpc_err = RpcClientError::http(
      @Http.HttpClientError::StatusCodeError(
        method_=Post,
        url~,
        status=response.status,
        headers=response.headers,
        description=body_desc,
      ),
    )
    for env in requests {
      state.fail_one(env.id, rpc_err)
    }
    return Success(())
  }
  let pending_ids : Map[RequestId, Bool] = Map([])
  for env in requests {
    pending_ids[env.id] = true
  }
  let deliver_one = async fn(msg : FromServer) noraise {
    match msg {
      Exit(request_id~, ..) => pending_ids.remove(request_id)
      Defect(_) | ClientProtocolError(..) => pending_ids.clear()
      _ => ()
    }
    state.deliver_async(msg)
  }
  if !serialization.includes_framing {
    match response.text() {
      Success(text) => {
        if text.length() == 0 {
          for env in requests {
            if pending_ids.contains(env.id) {
              state.fail_one(
                env.id,
                RpcClientError::protocol(
                  "Received empty HTTP response from RPC server",
                ),
              )
            }
          }
          return Success(())
        }
        let msgs = parser.decode_from_server(text) catch {
          err => {
            let rpc_err = RpcClientError::decode(err.message())
            for env in requests {
              state.fail_one(env.id, rpc_err)
            }
            return Success(())
          }
        }
        for msg in msgs {
          deliver_one(msg)
        }
      }
      Failure(err) | FailureWithCleanup(err, _) => {
        let rpc_err = RpcClientError::http(err)
        for env in requests {
          state.fail_one(env.id, rpc_err)
        }
        return Success(())
      }
      Defect(d) => {
        let rpc_err = RpcClientError::defect(d.message, cause=d.location)
        for env in requests {
          state.fail_one(env.id, rpc_err)
        }
        return Success(())
      }
      Interrupted(r) => {
        for env in requests {
          state.interrupt_one(env.id, r)
        }
        return Interrupted(r)
      }
      InterruptedWithCleanup(r, c) => {
        for env in requests {
          state.interrupt_one(env.id, r)
        }
        return InterruptedWithCleanup(r, c)
      }
    }
  } else {
    let stream_out = response
      .stream()
      .run_for_each(async fn(chunk) {
        let msgs = parser.decode_from_server_bytes(chunk) catch {
          err =>
            return Failure(
              @Http.HttpClientError::DecodeError(
                method_=Post,
                url~,
                status=response.status,
                description=err.message(),
              ),
            )
        }
        for msg in msgs {
          deliver_one(msg)
        }
        Success(())
      })
    match stream_out {
      Success(_) => ()
      Failure(err) | FailureWithCleanup(err, _) => {
        let rpc_err = RpcClientError::http(err)
        for env in requests {
          if pending_ids.contains(env.id) {
            state.fail_one(env.id, rpc_err)
          }
        }
        return Success(())
      }
      Defect(d) => {
        let rpc_err = RpcClientError::defect(d.message, cause=d.location)
        for env in requests {
          if pending_ids.contains(env.id) {
            state.fail_one(env.id, rpc_err)
          }
        }
        return Success(())
      }
      Interrupted(r) => {
        for env in requests {
          if pending_ids.contains(env.id) {
            state.interrupt_one(env.id, r)
          }
        }
        return Interrupted(r)
      }
      InterruptedWithCleanup(r, c) => {
        for env in requests {
          if pending_ids.contains(env.id) {
            state.interrupt_one(env.id, r)
          }
        }
        return InterruptedWithCleanup(r, c)
      }
    }
  }
  for env in requests {
    if pending_ids.contains(env.id) {
      state.fail_one(
        env.id,
        RpcClientError::protocol(
          "HTTP response ended before RPC request completed",
        ),
      )
    }
  }
  Success(())
}

///|
async fn execute_http_exchange(
  http_client : @Http.HttpClient,
  url : String,
  serialization : RpcSerialization,
  state : ClientRouterState,
  requests : Array[RpcRequestEnvelope],
) -> @Concurrent.Outcome[Unit, RpcClientError] noraise {
  let frames : Array[FromClient] = []
  for env in requests {
    frames.push(Request(env))
  }
  execute_http_frames(http_client, url, serialization, state, requests, frames)
}

///|
/// Build an HTTP client `RpcClientProtocol` over `@Http.HttpClient`, supporting
/// automatic coalescing batching for concurrent unary requests (`batch_max_size > 1`)
/// and live streaming NDJSON responses for streaming RPCs
/// (Effect `RpcClient.makeProtocolHttp`).
pub fn RpcClient::make_protocol_http(
  url~ : String,
  http_client~ : @Http.HttpClient,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  batch_window_ms~ : Int32 = 0,
  batch_max_size~ : Int32 = 32,
) -> RpcClientProtocol {
  let state = ClientRouterState::new(serialization~)
  let batch : HttpBatchState = { queued: [], flush_scheduled: false, }
  let send_unary : async (RpcRequestEnvelope) -> @Concurrent.Outcome[
    Unit,
    RpcClientError,
  ] noraise = env => {
    if batch_max_size <= 1 {
      return execute_http_exchange(http_client, url, serialization, state, [env])
    }
    batch.queued.push(env)
    if batch.flush_scheduled {
      return Success(())
    }
    batch.flush_scheduled = true
    let mut owns_flush = true
    defer (if owns_flush { batch.flush_scheduled = false })
    let wait_out = if batch_window_ms > 0 {
      @Async.sleep(@Concurrent.Duration::millis(batch_window_ms.to_int64()))
    } else {
      @Async.yield_now()
    }
    let cancelled_wait : @Concurrent.Outcome[Unit, RpcClientError]? = if !wait_out ||
      @async.is_being_cancelled() {
      Some(Interrupted(UserRequested("HTTP RPC batch flush cancelled")))
    } else {
      None
    }
    if cancelled_wait is Some(_) {
      let kept : Array[RpcRequestEnvelope] = []
      for item in batch.queued {
        if item.id != env.id {
          kept.push(item)
        }
      }
      batch.queued.clear()
      for item in kept {
        batch.queued.push(item)
      }
    }
    while batch.queued.length() > 0 {
      let take_n = if batch.queued.length() > batch_max_size {
        batch_max_size
      } else {
        batch.queued.length()
      }
      let chunk : Array[RpcRequestEnvelope] = []
      let rest : Array[RpcRequestEnvelope] = []
      for i = 0; i < batch.queued.length(); i = i + 1 {
        if i < take_n {
          chunk.push(batch.queued[i])
        } else {
          rest.push(batch.queued[i])
        }
      }
      batch.queued.clear()
      for r in rest {
        batch.queued.push(r)
      }
      if batch.queued.length() == 0 {
        batch.flush_scheduled = false
        owns_flush = false
      }
      @async.protect_from_cancel(() => {
        ignore(
          execute_http_exchange(http_client, url, serialization, state, chunk),
        )
      }) catch {
        _ => ()
      }
    }
    if owns_flush {
      batch.flush_scheduled = false
      owns_flush = false
    }
    match cancelled_wait {
      Some(interrupted) => interrupted
      None => Success(())
    }
  }
  let send_stream : async (RpcRequestEnvelope) -> @Concurrent.Outcome[
    Unit,
    RpcClientError,
  ] noraise = env => {
    execute_http_exchange(http_client, url, serialization, state, [env])
  }
  let send_client_stream : async (
    RpcRequestEnvelope,
    @Stream.Stream[Array[Json], RpcClientError],
  ) -> @Concurrent.Outcome[Unit, RpcClientError] noraise = (env, chunks) => {
    let frames : Array[FromClient] = [Request(env)]
    let collect_out = chunks.run_for_each(fn(values) {
      if values.length() > 0 {
        frames.push(ClientChunk(request_id=env.id, values~))
      }
      Success(())
    })
    match collect_out {
      Success(_) => {
        frames.push(ClientEnd(request_id=env.id))
        execute_http_frames(
          http_client,
          url,
          serialization,
          state,
          [env],
          frames,
        )
      }
      Failure(err) | FailureWithCleanup(err, _) => Failure(err)
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
  {
    supports_ack: false,
    supports_span_propagation: true,
    state,
    send_unary,
    send_stream,
    send_client_stream,
    send_control: _msg => Success(()),
    on_close: () => (),
  }
}

///|
/// Layer providing an HTTP `RpcClientProtocol` resolved from `@Http.HttpClient::tag()`
/// and `RpcSerialization::tag()` (Effect `RpcClient.layerProtocolHttp`).
pub fn[E] RpcClient::layer_protocol_http(
  url~ : String,
  http_client? : @Http.HttpClient,
  serialization? : RpcSerialization,
  batch_window_ms~ : Int32 = 0,
  batch_max_size~ : Int32 = 32,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_async(rpc_client_protocol_tag, ctx => {
    let client = match http_client {
      Some(c) => c
      None =>
        ctx.get(@Http.HttpClient::tag()).unwrap_or(@Http.HttpClient::live())
    }
    let ser = match serialization {
      Some(s) => s
      None =>
        ctx.get(RpcSerialization::tag()).unwrap_or(RpcSerialization::ndjson())
    }
    Success(
      RpcClient::make_protocol_http(
        url~,
        http_client=client,
        serialization=ser,
        batch_window_ms~,
        batch_max_size~,
      ),
    )
  })
}

///|
fn encode_client_wire_frame(
  serialization : RpcSerialization,
  parser : RpcParser,
  msg : FromClient,
  message_framed~ : Bool,
) -> Bytes? {
  if serialization.includes_framing {
    parser.encode_from_client_bytes(msg)
  } else if message_framed {
    parser.encode_from_client(msg).map(s => @utf8.encode(s))
  } else {
    parser.encode_from_client(msg).map(s => @utf8.encode(s + "\n"))
  }
}

///|
/// Build a socket-backed `RpcClientProtocol` over `@Net.Socket` using
/// `serialization` (defaults to `RpcSerialization::ndjson()`, also supporting
/// `RpcSerialization::schema_binary()`, `nd_json_rpc`, and newline-framed
/// `json`/`json_rpc`). Spawns a background reader task in `tg` that decodes
/// incoming `FromServer` frames and routes them to in-flight unary, streaming,
/// and client-streaming RPC calls (Effect `RpcClient.makeProtocolSocket`).
pub fn RpcClient::make_protocol_socket(
  socket~ : @Net.Socket,
  tg~ : @async.TaskGroup,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
  supports_span_propagation~ : Bool = true,
) -> RpcClientProtocol {
  make_socket_client_protocol(
    socket, tg, serialization, scope, supports_ack, supports_span_propagation, false,
  )
}

///|
/// Build a WebSocket-backed `RpcClientProtocol` over an open
/// `@Net.WebSocketConn` (Effect `RpcClient.makeProtocolSocket` over
/// `Socket.makeWebSocket`), e.g. from `@Net.WebSocketConn::connect(url)`.
///
/// Each WebSocket message carries whole messages: unframed formats (`json`,
/// `json_rpc`) send one message per WebSocket message without a trailing
/// newline, framed ones (`ndjson`, `nd_json_rpc`, `schema_binary`) frame as
/// usual; text formats use text messages. Pairs with
/// `RpcServer::make_protocol_websocket` and Effect's websocket RPC servers.
pub fn RpcClient::make_protocol_websocket(
  conn~ : @Net.WebSocketConn,
  tg~ : @async.TaskGroup,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
  supports_span_propagation~ : Bool = true,
) -> RpcClientProtocol {
  make_socket_client_protocol(
    websocket_rpc_socket(conn, serialization),
    tg,
    serialization,
    scope,
    supports_ack,
    supports_span_propagation,
    true,
  )
}

///|
/// `message_framed`: see `make_socket_protocol_core`.
fn make_socket_client_protocol(
  socket : @Net.Socket,
  tg : @async.TaskGroup,
  serialization : RpcSerialization,
  scope : @Async.AsyncScope?,
  supports_ack : Bool,
  supports_span_propagation : Bool,
  message_framed : Bool,
) -> RpcClientProtocol {
  let state = ClientRouterState::new(serialization~)
  let parser = serialization.make_parser()
  // Unframed formats are newline-framed on sockets; the splitter keeps the
  // partial line between reads in linear time and bounds it (16 MiB).
  let unframed_lines = LineSplitter::new(default_max_buffer_size)
  let decode_server_chunk = fn(
    chunk : Bytes,
  ) -> Array[FromServer] raise RpcSerializationError {
    if serialization.includes_framing {
      return parser.decode_from_server_bytes(chunk)
    }
    if message_framed {
      return parser.decode_from_server(@utf8.decode_lossy(chunk[:]))
    }
    let text = parser.decode_utf8_incremental(chunk)
    if text.length() == 0 {
      return []
    }
    let out : Array[FromServer] = []
    for line in unframed_lines.push(text) {
      for msg in parser.decode_from_server(line) {
        out.push(msg)
      }
    }
    out
  }
  // Reader termination always fails stranded calls, marks the protocol closed
  // (so later calls fail fast instead of waiting for a reader that is gone),
  // and releases the socket even when `close()` is never called.
  let shutdown_reader = fn(err : RpcClientError) {
    if !state.closed {
      state.closed = true
      state.fail_all(err)
    }
    socket.close()
  }
  let reader_task = tg.spawn(no_wait=true, allow_failure=true, async fn() {
    while !state.closed {
      match socket.read() {
        Success(None) => {
          shutdown_reader(
            RpcClientError::disconnected("RPC socket closed by peer"),
          )
          return
        }
        Success(Some(chunk)) => {
          if chunk.length() == 0 {
            continue
          }
          let msgs = decode_server_chunk(chunk) catch {
            err => {
              // Framing state is unrecoverable after a decode failure.
              shutdown_reader(RpcClientError::decode(err.message()))
              return
            }
          }
          for msg in msgs {
            state.deliver_async(msg)
          }
        }
        Failure(err) | FailureWithCleanup(err, _) => {
          shutdown_reader(RpcClientError::disconnected(err.message()))
          return
        }
        Defect(d) => {
          shutdown_reader(RpcClientError::defect(d.message, cause=d.location))
          return
        }
        Interrupted(_) | InterruptedWithCleanup(_, _) => {
          shutdown_reader(
            RpcClientError::disconnected("RPC socket reader cancelled"),
          )
          return
        }
      }
    }
  })
  let send_frame : async (FromClient) -> @Concurrent.Outcome[
    Unit,
    RpcClientError,
  ] noraise = msg => {
    if state.closed && !(msg is Eof) {
      return Failure(RpcClientError::disconnected("RPC socket closed"))
    }
    let bytes = match
      encode_client_wire_frame(serialization, parser, msg, message_framed~) {
      Some(b) => b
      None =>
        return Failure(
          RpcClientError::encode("Failed to encode RPC socket frame"),
        )
    }
    match socket.write(bytes) {
      Success(_) => Success(())
      Failure(err) | FailureWithCleanup(err, _) =>
        Failure(RpcClientError::disconnected(err.message()))
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
  let send_client_stream : async (
    RpcRequestEnvelope,
    @Stream.Stream[Array[Json], RpcClientError],
  ) -> @Concurrent.Outcome[Unit, RpcClientError] noraise = (env, chunks) => {
    match send_frame(Request(env)) {
      Success(_) => ()
      other => return other
    }
    let out = chunks.run_for_each(async fn(values) {
      if values.length() > 0 {
        return send_frame(ClientChunk(request_id=env.id, values~))
      }
      Success(())
    })
    match out {
      Success(_) => send_frame(ClientEnd(request_id=env.id))
      Failure(err) | FailureWithCleanup(err, _) => {
        ignore(send_frame(Interrupt(request_id=env.id)))
        Failure(err)
      }
      Defect(d) => {
        ignore(send_frame(Interrupt(request_id=env.id)))
        Defect(d)
      }
      Interrupted(r) => {
        ignore(send_frame(Interrupt(request_id=env.id)))
        Interrupted(r)
      }
      InterruptedWithCleanup(r, c) => {
        ignore(send_frame(Interrupt(request_id=env.id)))
        InterruptedWithCleanup(r, c)
      }
    }
  }
  let on_close = () => {
    reader_task.cancel()
    socket.close()
  }
  let protocol : RpcClientProtocol = {
    supports_ack,
    supports_span_propagation,
    state,
    send_unary: env => send_frame(Request(env)),
    send_stream: env => send_frame(Request(env)),
    send_client_stream,
    send_control: send_frame,
    on_close,
  }
  if scope is Some(sc) {
    ignore(
      sc.add_finalizer("RpcClient::make_protocol_socket", _ => {
        protocol.close(reason="RpcClient socket scope closed")
        Ok(())
      }),
    )
  }
  protocol
}

///|
/// Layer providing a socket-backed `RpcClientProtocol` resolved from
/// `@Net.Socket::tag()` and `RpcSerialization::tag()` (defaults to NDJSON)
/// in the `@Layer.Context` (Effect `RpcClient.layerProtocolSocket`).
pub fn[E] RpcClient::layer_protocol_socket(
  tg : @async.TaskGroup,
  socket? : @Net.Socket,
  serialization? : RpcSerialization,
  supports_ack~ : Bool = true,
  supports_span_propagation~ : Bool = true,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((ctx, scope) => {
    let sock = match socket {
      Some(s) => s
      None =>
        match ctx.get(@Net.Socket::tag()) {
          Some(s) => s
          None =>
            return Defect({
              message: "RpcClient::layer_protocol_socket requires @Net.Socket in Layer.Context",
              location: "RpcClient::layer_protocol_socket",
            })
        }
    }
    let ser = match serialization {
      Some(s) => s
      None =>
        ctx.get(RpcSerialization::tag()).unwrap_or(RpcSerialization::ndjson())
    }
    let protocol = RpcClient::make_protocol_socket(
      socket=sock,
      tg~,
      serialization=ser,
      scope~,
      supports_ack~,
      supports_span_propagation~,
    )
    Success(ctx.add(rpc_client_protocol_tag, protocol))
  })
}

///|
/// Schema-typed RPC client supporting unary (`call`) and streaming (`call_stream`)
/// invocations, custom headers, client middleware, and W3C `traceparent`
/// distributed trace propagation (Effect `RpcClient`).
pub struct RpcClient {
  protocol : RpcClientProtocol
  headers : @Http.Headers
  middlewares : Array[RpcMiddlewareClient]
  tracer : @Observe.Tracer?
  parent_span : @Observe.Span?
  span_prefix : String
  /// Extra attributes of every client span (Effect `spanAttributes`).
  span_attributes : Array[(String, String)]
  disable_tracing : Bool
  priv next_id : Ref[Int64]
}

///|
/// Construct an `RpcClient` over `protocol` (Effect `RpcClient.make`).
/// `span_attributes` are added to every client span (Effect `spanAttributes`).
pub fn RpcClient::make(
  protocol : RpcClientProtocol,
  headers~ : @Http.Headers = @Http.Headers::empty(),
  middlewares? : ArrayView[RpcMiddlewareClient],
  tracer? : @Observe.Tracer,
  parent_span? : @Observe.Span,
  span_prefix~ : String = "RpcClient",
  span_attributes~ : ArrayView[(String, String)] = [],
  disable_tracing~ : Bool = false,
) -> RpcClient {
  let mws = match middlewares {
    Some(view) => view.to_owned()
    None => []
  }
  {
    protocol,
    headers,
    middlewares: mws,
    tracer,
    parent_span,
    span_prefix,
    span_attributes: span_attributes.to_owned(),
    disable_tracing,
    next_id: { val: 1L, },
  }
}

///|
/// Construct an `RpcClient` communicating directly via `FromClient` / `FromServer`
/// callbacks without serialization (Effect `RpcClient.makeNoSerialization`).
/// Returns both the client and a `write` callback for feeding `FromServer` frames.
/// `serialization`, when its holes are binary (`RpcSerialization::schema_binary`),
/// makes the client encode payloads and decode chunks and exits with it.
pub fn RpcClient::make_no_serialization(
  on_from_client~ : async (FromClient) -> Unit noraise,
  supports_ack~ : Bool = true,
  headers~ : @Http.Headers = @Http.Headers::empty(),
  middlewares? : ArrayView[RpcMiddlewareClient],
  tracer? : @Observe.Tracer,
  parent_span? : @Observe.Span,
  span_prefix~ : String = "RpcClient",
  span_attributes~ : ArrayView[(String, String)] = [],
  disable_tracing~ : Bool = false,
  serialization? : RpcSerialization,
) -> (RpcClient, (FromServer) -> Unit) {
  let protocol = RpcClientProtocol::make_duplex(
    on_from_client~,
    supports_ack~,
    serialization?,
  )
  let client = RpcClient::make(
    protocol,
    headers~,
    middlewares?,
    tracer?,
    parent_span?,
    span_prefix~,
    span_attributes~,
    disable_tracing~,
  )
  (client, msg => protocol.write(msg))
}

///|
/// Return a copy of this client with additional default headers merged on every
/// outgoing RPC request (Effect `RpcClient.withHeaders`).
pub fn RpcClient::with_headers(
  self : RpcClient,
  extra : @Http.Headers,
) -> RpcClient {
  { ..self, headers: self.headers.merge(extra), }
}

///|
/// Return a copy of this client with an appended `RpcMiddlewareClient`.
pub fn RpcClient::with_middleware(
  self : RpcClient,
  mw : RpcMiddlewareClient,
) -> RpcClient {
  let middlewares = self.middlewares.copy()
  middlewares.push(mw)
  { ..self, middlewares, }
}

///|
/// Return a copy of this client configured with a `@Observe.Tracer` and optional
/// parent span for W3C `traceparent` propagation.
pub fn RpcClient::with_tracer(
  self : RpcClient,
  tracer : @Observe.Tracer,
  parent_span? : @Observe.Span,
  span_prefix? : String,
) -> RpcClient {
  {
    ..self,
    tracer: Some(tracer),
    parent_span: match parent_span {
      Some(s) => Some(s)
      None => self.parent_span
    },
    span_prefix: match span_prefix {
      Some(p) => p
      None => self.span_prefix
    },
  }
}

///|
fn RpcClient::alloc_id(self : RpcClient) -> RequestId {
  let id = self.next_id.val
  self.next_id.val = id + 1L
  RequestId::from_int64(id)
}

///|
async fn RpcClient::prepare_envelope(
  self : RpcClient,
  id : RequestId,
  tag : String,
  payload : Json,
  extra_headers : @Http.Headers?,
  discard : Bool,
) -> (@Concurrent.Outcome[RpcRequestEnvelope, RpcClientError], @Observe.Span?) noraise {
  let mut hdrs = self.headers
  if extra_headers is Some(h) {
    hdrs = hdrs.merge(h)
  }
  let mut trace_id : String? = None
  let mut span_id : String? = None
  let mut sampled : Bool? = None
  let span : @Observe.Span? = if !self.disable_tracing {
    match self.tracer {
      Some(tr) => {
        let sp = tr.start_span(
          "\{self.span_prefix}.\{tag}",
          parent?=self.parent_span,
          attributes=[
            ("rpc.system", "effect-rpc"),
            ("rpc.method", tag),
            ("rpc.request_id", id.to_string()),
            ..self.span_attributes,
          ],
          kind=Client,
        )
        Some(sp)
      }
      None => None
    }
  } else {
    None
  }
  if !self.disable_tracing && self.protocol.supports_span_propagation {
    let active_span = match span {
      Some(s) => Some(s)
      None => self.parent_span
    }
    if active_span is Some(s) {
      let tc = @Http.HttpTraceContext::from_span(s, sampled=true)
      hdrs = hdrs.merge(tc.to_headers())
      trace_id = Some(tc.trace_id)
      span_id = Some(tc.span_id)
      sampled = Some(tc.sampled)
    }
  }
  let mut env : RpcRequestEnvelope = {
    id,
    tag,
    payload,
    headers: hdrs.to_array(),
    is_notification: false,
    discard,
    trace_id,
    span_id,
    sampled,
  }
  for mw in self.middlewares {
    match mw.apply(env) {
      Success(next_env) => env = next_env
      other => return (other, span)
    }
  }
  (Success(env), span)
}

///|
fn try_decode_middleware_error(
  middlewares : Array[RpcMiddleware],
  raw : Json,
) -> (String, Json)? {
  for mw in middlewares {
    if mw.try_decode_error(raw) is Some(decoded) {
      return Some(decoded)
    }
  }
  None
}

///|
fn decode_defect_json(
  raw : Json,
  defect_schema : @Schema.Schema[@Concurrent.Defect]?,
  fallback_location : String,
) -> @Concurrent.Defect {
  match defect_schema {
    Some(ds) =>
      match ds.decode_result(raw) {
        Ok(d) => d
        Err(_) => { message: defect_message(raw), location: fallback_location, }
      }
    None => { message: defect_message(raw), location: fallback_location, }
  }
}

///|
/// The message of an encoded defect: Effect's `Schema.Defect` decodes an
/// object with a string `message` (an encoded `Error`) to that error; any
/// other value is the defect itself.
fn defect_message(raw : Json) -> String {
  match raw {
    Object({ "message": String(message), .. }) => message
    other => json_to_message(other)
  }
}

///|
fn[Res, Err] decode_exit_outcome(
  exit : ExitEncoded,
  success_schema : @Schema.Schema[Res],
  error_schema : @Schema.Schema[Err],
  middlewares : Array[RpcMiddleware],
  defect_schema : @Schema.Schema[@Concurrent.Defect]?,
) -> @Concurrent.Outcome[Res, RpcCallError[Err]] {
  match exit {
    Hole(_) =>
      Failure(ClientError(RpcClientError::decode("Undecoded binary RPC exit")))
    Success(v) =>
      match success_schema.decode_result(v) {
        Ok(decoded) => Success(decoded)
        Err(issue) =>
          Failure(
            ClientError(
              RpcClientError::decode(
                "RPC success decode failed: \{issue.format()}",
              ),
            ),
          )
      }
    Failure(entries) => {
      for entry in entries {
        match entry {
          Fail(e_json) =>
            return match error_schema.decode_result(e_json) {
              Ok(err) => Failure(RpcError(err))
              Err(issue) =>
                match try_decode_middleware_error(middlewares, e_json) {
                  Some((middleware, error)) =>
                    Failure(MiddlewareError(middleware~, error~))
                  None =>
                    Failure(
                      ClientError(
                        RpcClientError::decode(
                          "RPC error decode failed: \{issue.format()}",
                        ),
                      ),
                    )
                }
            }
          Die(d_json) =>
            return Defect(
              decode_defect_json(d_json, defect_schema, "RpcClient::call"),
            )
          Interrupt(_) =>
            return Interrupted(UserRequested("Remote RPC interrupted"))
        }
      }
      Defect({
        message: "Empty RPC failure cause",
        location: "RpcClient::call",
      })
    }
  }
}

///|
fn[Err] decode_exit_cause(
  exit : ExitEncoded,
  error_schema : @Schema.Schema[Err],
  middlewares : Array[RpcMiddleware],
  defect_schema : @Schema.Schema[@Concurrent.Defect]?,
) -> @Concurrent.Cause[RpcCallError[Err]]? {
  match exit {
    Success(_) => None
    Hole(_) =>
      Some(
        @Concurrent.Cause::fail(
          ClientError(RpcClientError::decode("Undecoded binary RPC exit")),
        ),
      )
    Failure(entries) => {
      let reasons : Array[@Concurrent.Reason[RpcCallError[Err]]] = []
      for entry in entries {
        match entry {
          Fail(e_json) =>
            match error_schema.decode_result(e_json) {
              Ok(err) => reasons.push(Fail(RpcError(err)))
              Err(issue) =>
                match try_decode_middleware_error(middlewares, e_json) {
                  Some((middleware, error)) =>
                    reasons.push(Fail(MiddlewareError(middleware~, error~)))
                  None =>
                    reasons.push(
                      Fail(
                        ClientError(
                          RpcClientError::decode(
                            "RPC stream error decode failed: \{issue.format()}",
                          ),
                        ),
                      ),
                    )
                }
            }
          Die(d_json) =>
            reasons.push(
              Die(
                decode_defect_json(
                  d_json, defect_schema, "RpcClient::call_stream",
                ),
              ),
            )
          Interrupt(_) =>
            reasons.push(Interrupt(UserRequested("Remote RPC interrupted")))
        }
      }
      if reasons.length() == 0 {
        reasons.push(
          Die({
            message: "Empty RPC stream failure cause",
            location: "RpcClient::call_stream",
          }),
        )
      }
      Some({ reasons, })
    }
  }
}

///|
/// Invoke a typed unary RPC procedure, encoding `payload` with `rpc.payload_schema`
/// and decoding the server response with `rpc.success_schema` / `rpc.error_schema`.
/// If the calling fiber is cancelled while awaiting the response, an `Interrupt`
/// frame is sent to cancel the in-flight server fiber cleanly.
pub async fn[Req, Res, Err] RpcClient::call(
  self : RpcClient,
  rpc : Rpc[Req, Res, Err],
  payload : Req,
  headers? : @Http.Headers,
  discard~ : Bool = false,
) -> @Concurrent.Outcome[Res, RpcCallError[Err]] noraise {
  if self.protocol.state.closed {
    return Failure(
      ClientError(RpcClientError::disconnected("RpcClient closed")),
    )
  }
  let encoded_payload = match rpc.payload_schema.encode_result(payload) {
    Ok(j) => j
    Err(issue) =>
      return Failure(
        ClientError(
          RpcClientError::encode("RPC payload encode failed: \{issue.format()}"),
        ),
      )
  }
  let id = self.alloc_id()
  let encoded_payload = self.protocol.state.prepare_request(
    id,
    rpc.to_def(),
    encoded_payload,
    discard,
  ) catch {
    err => return Failure(ClientError(err))
  }
  let (env_out, span) = self.prepare_envelope(
    id,
    rpc.tag,
    encoded_payload,
    headers,
    discard,
  )
  let finish_span = fn(out : @Concurrent.Outcome[Res, RpcCallError[Err]]) {
    if span is Some(sp) {
      sp.end(status=out.exit_status())
    }
    out
  }
  let env = match env_out {
    Success(e) => e
    Failure(err) | FailureWithCleanup(err, _) =>
      return finish_span(Failure(ClientError(err)))
    Defect(d) => return finish_span(Defect(d))
    Interrupted(r) => return finish_span(Interrupted(r))
    InterruptedWithCleanup(r, c) =>
      return finish_span(InterruptedWithCleanup(r, c))
  }
  let deferred : @Async.Deferred[ExitEncoded, RpcClientError] = @Async.Deferred::new()
  self.protocol.state.pending[id] = PendingUnary(deferred)
  let completed : Ref[Bool] = { val: false, }
  defer {
    self.protocol.state.forget(id)
    if !completed.val {
      if span is Some(sp) {
        if !sp.is_ended() {
          sp.end(status=Interrupted(UserRequested("RpcClient::call cancelled")))
        }
      }
    }
  }
  let send_res = @async.handle_cancellation(() => {
    (self.protocol.send_unary)(env)
  }) catch {
    err =>
      Some(
        Defect({
          message: "RpcClient send raised: \{@debug.to_string(err)}",
          location: "RpcClient::call",
        }),
      )
  }
  match send_res {
    None => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      completed.val = true
      return finish_span(
        Interrupted(UserRequested("RpcClient::call cancelled")),
      )
    }
    Some(Failure(err)) | Some(FailureWithCleanup(err, _)) => {
      completed.val = true
      return finish_span(Failure(ClientError(err)))
    }
    Some(Defect(d)) => {
      completed.val = true
      return finish_span(Defect(d))
    }
    Some(Interrupted(r)) => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      completed.val = true
      return finish_span(Interrupted(r))
    }
    Some(InterruptedWithCleanup(r, c)) => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      completed.val = true
      return finish_span(InterruptedWithCleanup(r, c))
    }
    Some(Success(_)) => ()
  }
  let waited = @async.handle_cancellation(() => deferred.wait()) catch {
    err =>
      Some(
        @Concurrent.Exit::die({
          message: "RpcClient wait raised: \{@debug.to_string(err)}",
          location: "RpcClient::call",
        }),
      )
  }
  completed.val = true
  match waited {
    None => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      finish_span(Interrupted(UserRequested("RpcClient::call cancelled")))
    }
    Some(ExitSuccess(exit_enc)) =>
      finish_span(
        decode_exit_outcome(
          exit_enc,
          rpc.success_schema,
          rpc.error_schema,
          rpc.middlewares,
          rpc.defect_schema,
        ),
      )
    Some(ExitFailure(cause)) => {
      if cause.has_interrupts() {
        @async.protect_from_cancel(() => {
          ignore((self.protocol.send_control)(Interrupt(request_id=id)))
        }) catch {
          _ => ()
        }
      }
      let out : @Concurrent.Outcome[Res, RpcCallError[Err]] = match
        cause.find_fail() {
        Some(client_err) => Failure(ClientError(client_err))
        None =>
          match cause.find_die() {
            Some(d) => Defect(d)
            None =>
              Interrupted(
                cause
                .find_interrupt()
                .unwrap_or(UserRequested("RpcClient::call interrupted")),
              )
          }
      }
      finish_span(out)
    }
  }
}

///|
/// Invoke a typed streaming RPC procedure, returning a back-pressured
/// `@Stream.Stream[Res, RpcCallError[Err]]`. Early termination (e.g. `take(n)`)
/// or fiber cancellation automatically sends an `Interrupt` frame to cancel the
/// server's streaming producer cleanly.
pub fn[Req, Res, Err] RpcClient::call_stream(
  self : RpcClient,
  rpc : Rpc[Req, Res, Err],
  payload : Req,
  headers? : @Http.Headers,
) -> @Stream.Stream[Res, RpcCallError[Err]] {
  @Stream.Stream::from_pull(async fn(scope, tg) {
    if self.protocol.state.closed {
      return @Stream.Pull::halt(
        @Concurrent.Cause::fail(
          ClientError(RpcClientError::disconnected("RpcClient closed")),
        ),
      )
    }
    let encoded_payload = match rpc.payload_schema.encode_result(payload) {
      Ok(j) => j
      Err(issue) =>
        return @Stream.Pull::halt(
          @Concurrent.Cause::fail(
            ClientError(
              RpcClientError::encode(
                "RPC stream payload encode failed: \{issue.format()}",
              ),
            ),
          ),
        )
    }
    let id = self.alloc_id()
    let encoded_payload = self.protocol.state.prepare_request(
      id,
      rpc.to_def(),
      encoded_payload,
      false,
    ) catch {
      err =>
        return @Stream.Pull::halt(@Concurrent.Cause::fail(ClientError(err)))
    }
    let (env_out, span) = self.prepare_envelope(
      id,
      rpc.tag,
      encoded_payload,
      headers,
      false,
    )
    let env = match env_out {
      Success(e) => e
      Failure(err) | FailureWithCleanup(err, _) => {
        if span is Some(sp) {
          sp.end(status=Failed(err.message()))
        }
        return @Stream.Pull::halt(@Concurrent.Cause::fail(ClientError(err)))
      }
      Defect(d) => {
        if span is Some(sp) {
          sp.end(status=Defected(d))
        }
        return @Stream.Pull::halt(@Concurrent.Cause::die(d))
      }
      Interrupted(r) | InterruptedWithCleanup(r, _) => {
        if span is Some(sp) {
          sp.end(status=Interrupted(r))
        }
        return @Stream.Pull::halt(@Concurrent.Cause::interrupt(r))
      }
    }
    let stream_entry = PendingStreamEntry::new()
    let queue = stream_entry.queue
    self.protocol.state.pending[id] = PendingStream(stream_entry)
    let finished : Ref[Bool] = { val: false, }
    let send_task = tg.spawn(allow_failure=true, async fn() {
      match (self.protocol.send_stream)(env) {
        Success(_) => ()
        Failure(err) | FailureWithCleanup(err, _) =>
          self.protocol.state.fail_one(id, err)
        Defect(d) =>
          self.protocol.state.fail_one(
            id,
            RpcClientError::defect(d.message, cause=d.location),
          )
        Interrupted(r) | InterruptedWithCleanup(r, _) =>
          self.protocol.state.interrupt_one(id, r)
      }
    })
    ignore(
      scope.add_finalizer_or_run("RpcClient::call_stream", async fn(
        exit_status,
      ) {
        self.protocol.state.forget(id)
        queue.close()
        if !finished.val {
          finished.val = true
          send_task.cancel()
          @async.protect_from_cancel(() => {
            ignore((self.protocol.send_control)(Interrupt(request_id=id)))
          })
        }
        if span is Some(sp) {
          if !sp.is_ended() {
            sp.end(status=exit_status)
          }
        }
        Ok(())
      }),
    )
    @Stream.Pull::new(async fn() {
      if finished.val {
        return End
      }
      let frame_opt = @async.handle_cancellation(() => queue.get()) catch {
        err => {
          finished.val = true
          self.protocol.state.forget(id)
          if stream_entry.overflowed is Some(ov_err) {
            return Halt(@Concurrent.Cause::fail(ClientError(ov_err)))
          }
          if stream_entry.interrupted is Some(reason) {
            return Halt(@Concurrent.Cause::interrupt(reason))
          }
          return Halt(
            @Concurrent.Cause::die({
              message: "RpcClient stream queue raised: \{@debug.to_string(err)}",
              location: "RpcClient::call_stream",
            }),
          )
        }
      }
      match frame_opt {
        None => {
          finished.val = true
          @async.protect_from_cancel(() => {
            ignore((self.protocol.send_control)(Interrupt(request_id=id)))
          })
          Halt(@Concurrent.Cause::interrupt(UserRequested("Stream cancelled")))
        }
        Some(FrameChunks(raw_items)) => {
          let decoded : Array[Res] = []
          for raw in raw_items {
            match rpc.success_schema.decode_result(raw) {
              Ok(item) => decoded.push(item)
              Err(issue) => {
                finished.val = true
                @async.protect_from_cancel(() => {
                  ignore((self.protocol.send_control)(Interrupt(request_id=id)))
                })
                return Halt(
                  @Concurrent.Cause::fail(
                    ClientError(
                      RpcClientError::decode(
                        "RPC stream item decode failed: \{issue.format()}",
                      ),
                    ),
                  ),
                )
              }
            }
          }
          if self.protocol.supports_ack {
            ignore((self.protocol.send_control)(Ack(request_id=id)))
          }
          Emit(decoded)
        }
        Some(FrameExit(exit_enc)) => {
          finished.val = true
          self.protocol.state.forget(id)
          match
            decode_exit_cause(
              exit_enc,
              rpc.error_schema,
              rpc.middlewares,
              rpc.defect_schema,
            ) {
            None => End
            Some(cause) => Halt(cause)
          }
        }
        Some(FrameError(err)) => {
          finished.val = true
          self.protocol.state.forget(id)
          Halt(@Concurrent.Cause::fail(ClientError(err)))
        }
        Some(FrameInterrupt(reason)) => {
          finished.val = true
          self.protocol.state.forget(id)
          Halt(@Concurrent.Cause::interrupt(reason))
        }
      }
    })
  })
}

///|
/// Invoke a client-to-server streaming RPC procedure, uploading `payload_stream`
/// items as `FromClient::ClientChunk` frames terminated by `FromClient::ClientEnd`
/// and returning the server's unary `@Concurrent.Outcome[Res, RpcCallError[Err]]`.
pub async fn[Req, Res, Err, StreamErr] RpcClient::call_client_stream(
  self : RpcClient,
  rpc : Rpc[Req, Res, Err],
  payload_stream : @Stream.Stream[Req, StreamErr],
  headers? : @Http.Headers,
) -> @Concurrent.Outcome[Res, RpcCallError[Err]] noraise {
  if self.protocol.state.closed {
    return Failure(
      ClientError(RpcClientError::disconnected("RpcClient closed")),
    )
  }
  // Effect 4.2.0 has no client streams, and its SchemaBinary parser throws a
  // SchemaError on a message outside its envelope union, which kills the call
  // with that defect. Over schema_binary the call dies the same way, before
  // anything is sent.
  if self.protocol.state.holes is Some(_) {
    return Defect({
      message: schema_binary_envelope_error,
      location: "RpcClient::call_client_stream",
    })
  }
  let id = self.alloc_id()
  let (env_out, span) = self.prepare_envelope(
    id,
    rpc.tag,
    Json::null(),
    headers,
    false,
  )
  let finish_span = fn(out : @Concurrent.Outcome[Res, RpcCallError[Err]]) {
    if span is Some(sp) {
      sp.end(status=out.exit_status())
    }
    out
  }
  let env = match env_out {
    Success(e) => e
    Failure(err) | FailureWithCleanup(err, _) =>
      return finish_span(Failure(ClientError(err)))
    Defect(d) => return finish_span(Defect(d))
    Interrupted(r) => return finish_span(Interrupted(r))
    InterruptedWithCleanup(r, c) =>
      return finish_span(InterruptedWithCleanup(r, c))
  }
  let payload_s = rpc.payload_schema
  let encoded_chunks : @Stream.Stream[Array[Json], RpcClientError] = @Stream.Stream::from_pull(async fn(
      scope,
      tg,
    ) {
      let pull = payload_stream.to_pull(scope, tg)
      @Stream.Pull::new(async fn() {
        match pull.next() {
          Emit(items) => {
            let encoded : Array[Json] = []
            for item in items {
              match payload_s.encode_result(item) {
                Ok(j) => encoded.push(j)
                Err(issue) =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      RpcClientError::encode(
                        "RPC client stream item encode failed: \{issue.format()}",
                      ),
                    ),
                  )
              }
            }
            Emit([encoded])
          }
          End => End
          Halt(cause) =>
            match cause.find_die() {
              Some(d) => Halt(@Concurrent.Cause::die(d))
              None =>
                match cause.find_interrupt() {
                  Some(r) => Halt(@Concurrent.Cause::interrupt(r))
                  None =>
                    Halt(
                      @Concurrent.Cause::fail(
                        RpcClientError::protocol("Client input stream failed"),
                      ),
                    )
                }
            }
        }
      })
    },
  )
  let deferred : @Async.Deferred[ExitEncoded, RpcClientError] = @Async.Deferred::new()
  self.protocol.state.pending[id] = PendingUnary(deferred)
  let completed : Ref[Bool] = { val: false, }
  defer {
    self.protocol.state.forget(id)
    if !completed.val {
      if span is Some(sp) {
        if !sp.is_ended() {
          sp.end(
            status=Interrupted(
              UserRequested("RpcClient::call_client_stream cancelled"),
            ),
          )
        }
      }
    }
  }
  let send_res = @async.handle_cancellation(() => {
    (self.protocol.send_client_stream)(env, encoded_chunks)
  }) catch {
    err =>
      Some(
        Defect({
          message: "RpcClient client stream send raised: \{@debug.to_string(err)}",
          location: "RpcClient::call_client_stream",
        }),
      )
  }
  match send_res {
    None => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      completed.val = true
      return finish_span(
        Interrupted(UserRequested("RpcClient::call_client_stream cancelled")),
      )
    }
    Some(Failure(err)) | Some(FailureWithCleanup(err, _)) => {
      completed.val = true
      return finish_span(Failure(ClientError(err)))
    }
    Some(Defect(d)) => {
      completed.val = true
      return finish_span(Defect(d))
    }
    Some(Interrupted(r)) => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      completed.val = true
      return finish_span(Interrupted(r))
    }
    Some(InterruptedWithCleanup(r, c)) => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      completed.val = true
      return finish_span(InterruptedWithCleanup(r, c))
    }
    Some(Success(_)) => ()
  }
  let waited = @async.handle_cancellation(() => deferred.wait()) catch {
    err =>
      Some(
        @Concurrent.Exit::die({
          message: "RpcClient client stream wait raised: \{@debug.to_string(err)}",
          location: "RpcClient::call_client_stream",
        }),
      )
  }
  completed.val = true
  match waited {
    None => {
      @async.protect_from_cancel(() => {
        ignore((self.protocol.send_control)(Interrupt(request_id=id)))
      }) catch {
        _ => ()
      }
      finish_span(
        Interrupted(UserRequested("RpcClient::call_client_stream cancelled")),
      )
    }
    Some(ExitSuccess(exit_enc)) =>
      finish_span(
        decode_exit_outcome(
          exit_enc,
          rpc.success_schema,
          rpc.error_schema,
          rpc.middlewares,
          rpc.defect_schema,
        ),
      )
    Some(ExitFailure(cause)) => {
      if cause.has_interrupts() {
        @async.protect_from_cancel(() => {
          ignore((self.protocol.send_control)(Interrupt(request_id=id)))
        }) catch {
          _ => ()
        }
      }
      let out : @Concurrent.Outcome[Res, RpcCallError[Err]] = match
        cause.find_fail() {
        Some(client_err) => Failure(ClientError(client_err))
        None =>
          match cause.find_die() {
            Some(d) => Defect(d)
            None =>
              Interrupted(
                cause
                .find_interrupt()
                .unwrap_or(
                  UserRequested("RpcClient::call_client_stream interrupted"),
                ),
              )
          }
      }
      finish_span(out)
    }
  }
}

///|
/// Close this `RpcClient`, failing any stranded pending unary or streaming calls
/// with `RpcClientError::Disconnected` and sending a best-effort `Eof` frame.
/// The `Eof` is written before the transport is torn down (for socket
/// protocols: before the socket is closed), so the server observes it.
pub async fn RpcClient::close(self : RpcClient) -> Unit noraise {
  let protocol = self.protocol
  if protocol.state.closed {
    return
  }
  // Mark closed and fail stranded calls first (later calls fail fast and only
  // `Eof` may still be sent), then send `Eof`, then release the transport.
  protocol.state.closed = true
  protocol.state.fail_all(RpcClientError::disconnected("RpcClient closed"))
  @async.protect_from_cancel(() => ignore((protocol.send_control)(Eof))) catch {
    _ => ()
  }
  (protocol.on_close)()
}

///|
/// Returns `true` when this `RpcClient` has been closed.
pub fn RpcClient::is_closed(self : RpcClient) -> Bool {
  self.protocol.is_closed()
}

///|
/// Send a `Ping` keepalive frame over this client's protocol.
pub async fn RpcClient::ping(
  self : RpcClient,
) -> @Concurrent.Outcome[Unit, RpcClientError] noraise {
  (self.protocol.send_control)(Ping)
}

///|
let rpc_client_tag : @Layer.ServiceTag[RpcClient] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcClient",
)

///|
/// Service tag under which `RpcClient` is stored in a `@Layer.Context`.
pub fn RpcClient::tag() -> @Layer.ServiceTag[RpcClient] {
  rpc_client_tag
}

///|
/// Layer providing an `RpcClient` built from `RpcClientProtocol::tag()` and any
/// `RpcMiddlewareClient::tag()` present in the context. Automatically closes
/// the client and fails stranded pending calls when the layer's scope closes.
pub fn[E] RpcClient::layer(
  headers~ : @Http.Headers = @Http.Headers::empty(),
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcClient",
  span_attributes~ : ArrayView[(String, String)] = [],
  disable_tracing~ : Bool = false,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((ctx, scope) => {
    let protocol = match ctx.get(RpcClientProtocol::tag()) {
      Some(p) => p
      None =>
        return Defect({
          message: "RpcClient::layer requires RpcClientProtocol in Layer.Context",
          location: "RpcClient::layer",
        })
    }
    let mws : Array[RpcMiddlewareClient] = []
    if ctx.get(RpcMiddlewareClient::tag()) is Some(mw) {
      mws.push(mw)
    }
    let client = RpcClient::make(
      protocol,
      headers~,
      middlewares=mws,
      tracer?,
      span_prefix~,
      span_attributes~,
      disable_tracing~,
    )
    ignore(
      scope.add_finalizer_or_run("RpcClient::layer", async fn(_) {
        client.close()
        Ok(())
      }),
    )
    Success(ctx.add(rpc_client_tag, client))
  })
}

///|
/// The message of the `SchemaError` Effect's SchemaBinary parser throws when
/// asked to encode a message outside its envelope union.
let schema_binary_envelope_error : String =
  #|Expected { readonly "_tag": "Request", ... } | { readonly "_tag": "Ack", ... } | { readonly "_tag": "Interrupt", ... } | { readonly "_tag": "Ping", ... } | { readonly "_tag": "Eof", ... } | { readonly "_tag": "Chunk", ... } | { readonly "_tag": "Exit", ... } | { readonly "_tag": "Defect", ... } | { readonly "_tag": "Pong", ... }
