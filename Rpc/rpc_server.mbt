/// - **Overlay**: raii-async — Scoped RPC server dispatching unary and streaming handlers with middleware, cancellation propagation, and HTTP/duplex protocols.

///|
priv enum ClientStreamFrame {
  ClientFrameChunks(Array[Json])
  ClientFrameEnd
  ClientFrameError(RpcClientError)
}

///|
priv enum RegisteredHandler {
  Unary(
    async (Json, RpcServerContext) -> @Concurrent.Outcome[Json, Json] noraise,
    Bool, // fork
    Bool, // uninterruptible
    Array[RpcMiddleware],
    @Schema.Schema[@Concurrent.Defect]?,
  )
  Streaming(
    async (Json, RpcServerContext) -> @Stream.Stream[Json, Json],
    Bool, // uninterruptible
    Array[RpcMiddleware],
    @Schema.Schema[@Concurrent.Defect]?,
  )
  ClientStreaming(
    async (@Stream.Stream[Json, RpcClientError], RpcServerContext) -> @Concurrent.Outcome[
      Json,
      Json,
    ] noraise,
    Bool, // uninterruptible
    Array[RpcMiddleware],
    @Schema.Schema[@Concurrent.Defect]?,
  )
}

///|
/// Immutable registry of type-checked unary and streaming RPC handlers keyed by
/// procedure tag.
pub struct RpcHandlers {
  priv handlers : Map[String, RegisteredHandler]
  priv middlewares : Array[RpcMiddleware]
}

///|
/// Create an empty `RpcHandlers` registry.
pub fn RpcHandlers::empty() -> RpcHandlers {
  { handlers: Map([]), middlewares: [], }
}

///|
/// Register a typed unary handler for `rpc`. Request payloads are decoded using
/// `rpc.payload_schema` and outcomes are encoded with `rpc.success_schema` and
/// `rpc.error_schema`.
pub fn[Req, Res, Err] RpcHandlers::handle(
  self : RpcHandlers,
  rpc : Rpc[Req, Res, Err],
  handler : async (Req, RpcServerContext) -> @Concurrent.Outcome[Res, Err],
  fork~ : Bool = false,
  uninterruptible~ : Bool = false,
) -> RpcHandlers {
  let payload_s = rpc.payload_schema
  let success_s = rpc.success_schema
  let error_s = rpc.error_schema
  let rpc_tag = rpc.tag
  let rpc_mws = rpc.middlewares.copy()
  let erased : async (Json, RpcServerContext) -> @Concurrent.Outcome[Json, Json] noraise = (
    raw_payload,
    ctx,
  ) => {
    let decoded = match payload_s.decode_result(raw_payload) {
      Ok(v) => v
      Err(issue) =>
        return Defect({
          message: "RPC '\{rpc_tag}' payload decode failed: \{issue.format()}",
          location: "RpcHandlers::handle",
        })
    }
    let out = run_guarded_outcome("RpcHandlers::handle(\{rpc_tag})", () => {
      handler(decoded, ctx)
    })
    match out {
      Success(res) =>
        match success_s.encode_result(res) {
          Ok(j) => Success(j)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' success encode failed: \{issue.format()}",
              location: "RpcHandlers::handle",
            })
        }
      Failure(err) =>
        match error_s.encode_result(err) {
          Ok(j) => Failure(j)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' error encode failed: \{issue.format()}",
              location: "RpcHandlers::handle",
            })
        }
      FailureWithCleanup(err, cleanup) =>
        match error_s.encode_result(err) {
          Ok(j) => FailureWithCleanup(j, cleanup)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' error encode failed: \{issue.format()}",
              location: "RpcHandlers::handle",
            })
        }
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
  let handlers = self.handlers.copy()
  handlers[rpc_tag] = Unary(
    erased,
    fork,
    uninterruptible,
    rpc_mws,
    rpc.defect_schema,
  )
  { ..self, handlers, }
}

///|
/// Register a typed unary handler whose execution options (`fork`, `uninterruptible`)
/// are specified via an `RpcWrapper`.
pub fn[Req, Res, Err] RpcHandlers::handle_wrapped(
  self : RpcHandlers,
  rpc : Rpc[Req, Res, Err],
  handler : (Req, RpcServerContext) -> RpcWrapper[
    async () -> @Concurrent.Outcome[Res, Err],
  ],
) -> RpcHandlers {
  let payload_s = rpc.payload_schema
  let success_s = rpc.success_schema
  let error_s = rpc.error_schema
  let rpc_tag = rpc.tag
  let rpc_mws = rpc.middlewares.copy()
  let erased : async (Json, RpcServerContext) -> @Concurrent.Outcome[Json, Json] noraise = (
    raw_payload,
    ctx,
  ) => {
    let decoded = match payload_s.decode_result(raw_payload) {
      Ok(v) => v
      Err(issue) =>
        return Defect({
          message: "RPC '\{rpc_tag}' payload decode failed: \{issue.format()}",
          location: "RpcHandlers::handle_wrapped",
        })
    }
    let wrapped = handler(decoded, ctx)
    let out = if wrapped.uninterruptible {
      @async.protect_from_cancel(() => {
        run_guarded_outcome(
          "RpcHandlers::handle_wrapped(\{rpc_tag})",
          wrapped.value,
        )
      }) catch {
        _ => Interrupted(UserRequested("unreachable"))
      }
    } else {
      run_guarded_outcome(
        "RpcHandlers::handle_wrapped(\{rpc_tag})",
        wrapped.value,
      )
    }
    match out {
      Success(res) =>
        match success_s.encode_result(res) {
          Ok(j) => Success(j)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' success encode failed: \{issue.format()}",
              location: "RpcHandlers::handle_wrapped",
            })
        }
      Failure(err) =>
        match error_s.encode_result(err) {
          Ok(j) => Failure(j)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' error encode failed: \{issue.format()}",
              location: "RpcHandlers::handle_wrapped",
            })
        }
      FailureWithCleanup(err, cleanup) =>
        match error_s.encode_result(err) {
          Ok(j) => FailureWithCleanup(j, cleanup)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' error encode failed: \{issue.format()}",
              location: "RpcHandlers::handle_wrapped",
            })
        }
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
  let handlers = self.handlers.copy()
  handlers[rpc_tag] = Unary(erased, true, false, rpc_mws, rpc.defect_schema)
  { ..self, handlers, }
}

///|
/// Register a typed streaming handler for `rpc`. Request payloads are decoded
/// using `rpc.payload_schema` and each emitted element / failure is encoded via
/// `rpc.success_schema` and `rpc.error_schema`.
pub fn[Req, Res, Err] RpcHandlers::handle_stream(
  self : RpcHandlers,
  rpc : Rpc[Req, Res, Err],
  handler : async (Req, RpcServerContext) -> @Stream.Stream[Res, Err],
  uninterruptible~ : Bool = false,
) -> RpcHandlers {
  let payload_s = rpc.payload_schema
  let success_s = rpc.success_schema
  let error_s = rpc.error_schema
  let rpc_tag = rpc.tag
  let rpc_mws = rpc.middlewares.copy()
  let erased : async (Json, RpcServerContext) -> @Stream.Stream[Json, Json] = async fn(
    raw_payload,
    ctx,
  ) {
    let decoded = match payload_s.decode_result(raw_payload) {
      Ok(v) => v
      Err(issue) =>
        return @Stream.Stream::die(
          "RPC '\{rpc_tag}' stream payload decode failed: \{issue.format()}",
          location="RpcHandlers::handle_stream",
        )
    }
    let raw_stream = handler(decoded, ctx)
    @Stream.Stream::from_pull(async fn(scope, tg) {
      let pull = raw_stream.to_pull(scope, tg)
      @Stream.Pull::new(async fn() {
        match pull.next() {
          Emit(items) => {
            let encoded : Array[Json] = []
            for item in items {
              match success_s.encode_result(item) {
                Ok(j) => encoded.push(j)
                Err(issue) =>
                  return Halt(
                    @Concurrent.Cause::die({
                      message: "RPC '\{rpc_tag}' stream item encode failed: \{issue.format()}",
                      location: "RpcHandlers::handle_stream",
                    }),
                  )
              }
            }
            Emit(encoded)
          }
          End => End
          Halt(cause) => {
            let reasons : Array[@Concurrent.Reason[Json]] = []
            for r in cause.reasons {
              match r {
                Fail(e) =>
                  match error_s.encode_result(e) {
                    Ok(j) => reasons.push(Fail(j))
                    Err(issue) =>
                      reasons.push(
                        Die({
                          message: "RPC '\{rpc_tag}' stream error encode failed: \{issue.format()}",
                          location: "RpcHandlers::handle_stream",
                        }),
                      )
                  }
                Die(d) => reasons.push(Die(d))
                Interrupt(c) => reasons.push(Interrupt(c))
                Cleanup(cf) => reasons.push(Cleanup(cf))
              }
            }
            Halt({ reasons, })
          }
        }
      })
    })
  }
  let handlers = self.handlers.copy()
  handlers[rpc_tag] = Streaming(
    erased,
    uninterruptible,
    rpc_mws,
    rpc.defect_schema,
  )
  { ..self, handlers, }
}

///|
/// Register a typed client-to-server streaming handler for `rpc` that consumes a
/// `@Stream.Stream[Req, RpcClientError]` of uploaded client chunks and produces
/// a single `@Concurrent.Outcome[Res, Err]` response.
pub fn[Req, Res, Err] RpcHandlers::handle_client_stream(
  self : RpcHandlers,
  rpc : Rpc[Req, Res, Err],
  handler : async (@Stream.Stream[Req, RpcClientError], RpcServerContext) -> @Concurrent.Outcome[
    Res,
    Err,
  ],
  uninterruptible~ : Bool = false,
) -> RpcHandlers {
  let payload_s = rpc.payload_schema
  let success_s = rpc.success_schema
  let error_s = rpc.error_schema
  let rpc_tag = rpc.tag
  let rpc_mws = rpc.middlewares.copy()
  let erased : async (@Stream.Stream[Json, RpcClientError], RpcServerContext) -> @Concurrent.Outcome[
    Json,
    Json,
  ] noraise = (raw_stream, ctx) => {
    let decoded_stream : @Stream.Stream[Req, RpcClientError] = @Stream.Stream::from_pull(async fn(
        scope,
        tg,
      ) {
        let pull = raw_stream.to_pull(scope, tg)
        @Stream.Pull::new(async fn() {
          match pull.next() {
            Emit(raw_items) => {
              let decoded : Array[Req] = []
              for raw in raw_items {
                match payload_s.decode_result(raw) {
                  Ok(v) => decoded.push(v)
                  Err(issue) =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        RpcClientError::decode(
                          "RPC '\{rpc_tag}' client stream chunk decode failed: \{issue.format()}",
                        ),
                      ),
                    )
                }
              }
              Emit(decoded)
            }
            End => End
            Halt(cause) => Halt(cause)
          }
        })
      },
    )
    let out = run_guarded_outcome(
      "RpcHandlers::handle_client_stream(\{rpc_tag})",
      () => handler(decoded_stream, ctx),
    )
    match out {
      Success(res) =>
        match success_s.encode_result(res) {
          Ok(j) => Success(j)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' success encode failed: \{issue.format()}",
              location: "RpcHandlers::handle_client_stream",
            })
        }
      Failure(err) =>
        match error_s.encode_result(err) {
          Ok(j) => Failure(j)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' error encode failed: \{issue.format()}",
              location: "RpcHandlers::handle_client_stream",
            })
        }
      FailureWithCleanup(err, cleanup) =>
        match error_s.encode_result(err) {
          Ok(j) => FailureWithCleanup(j, cleanup)
          Err(issue) =>
            Defect({
              message: "RPC '\{rpc_tag}' error encode failed: \{issue.format()}",
              location: "RpcHandlers::handle_client_stream",
            })
        }
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  }
  let handlers = self.handlers.copy()
  handlers[rpc_tag] = ClientStreaming(
    erased,
    uninterruptible,
    rpc_mws,
    rpc.defect_schema,
  )
  { ..self, handlers, }
}

///|
/// Merge another `RpcHandlers` registry into `self`.
pub fn RpcHandlers::merge(
  self : RpcHandlers,
  other : RpcHandlers,
) -> RpcHandlers {
  let handlers = self.handlers.copy()
  for k, v in other.handlers {
    handlers[k] = v
  }
  let middlewares = self.middlewares.copy()
  for mw in other.middlewares {
    middlewares.push(mw)
  }
  { handlers, middlewares, }
}

///|
/// Prefix every registered handler tag with `prefix`.
pub fn RpcHandlers::prefix(self : RpcHandlers, prefix : String) -> RpcHandlers {
  let handlers : Map[String, RegisteredHandler] = Map([])
  for k, v in self.handlers {
    handlers[prefix + k] = v
  }
  { ..self, handlers, }
}

///|
/// Attach a server `RpcMiddleware` that runs for all handlers in this registry.
pub fn RpcHandlers::middleware(
  self : RpcHandlers,
  mw : RpcMiddleware,
) -> RpcHandlers {
  let middlewares = self.middlewares.copy()
  middlewares.push(mw)
  { ..self, middlewares, }
}

///|
/// Returns `true` if a handler is registered for `tag`.
pub fn RpcHandlers::has(self : RpcHandlers, tag : String) -> Bool {
  self.handlers.contains(tag)
}

///|
/// Number of registered handlers.
pub fn RpcHandlers::size(self : RpcHandlers) -> Int32 {
  self.handlers.length()
}

///|
let rpc_handlers_tag : @Layer.ServiceTag[RpcHandlers] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcHandlers",
)

///|
/// Service tag under which `RpcHandlers` is provided in a `@Layer.Context`.
pub fn RpcHandlers::tag() -> @Layer.ServiceTag[RpcHandlers] {
  rpc_handlers_tag
}

///|
/// Layer providing `handlers` under `RpcHandlers::tag()`.
pub fn[E] RpcHandlers::layer(handlers : RpcHandlers) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(rpc_handlers_tag, handlers)
}

///|
/// Server-side transport protocol binding incoming `FromClient` frames to
/// outgoing `FromServer` frames (Effect `RpcServer.Protocol`).
pub struct RpcServerProtocol {
  supports_ack : Bool
  send : async (Int32, FromServer) -> Unit noraise
  end_client : async (Int32) -> Unit noraise
  priv register_handler : (async (Int32, FromClient) -> Unit noraise) -> Unit
}

///|
/// Construct a custom `RpcServerProtocol` with an explicit send callback and
/// incoming frame hook.
pub fn RpcServerProtocol::make(
  send~ : async (Int32, FromServer) -> Unit noraise,
  end_client? : async (Int32) -> Unit noraise,
  supports_ack~ : Bool = false,
  register_handler? : (async (Int32, FromClient) -> Unit noraise) -> Unit,
) -> RpcServerProtocol {
  let end_fn : async (Int32) -> Unit noraise = match end_client {
    Some(f) => f
    None => _client_id => ()
  }
  let reg_fn = match register_handler {
    Some(f) => f
    None => _ => ()
  }
  { supports_ack, send, end_client: end_fn, register_handler: reg_fn, }
}

///|
let rpc_server_protocol_tag : @Layer.ServiceTag[RpcServerProtocol] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcServer/Protocol",
)

///|
/// Service tag under which `RpcServerProtocol` is stored in a `@Layer.Context`.
pub fn RpcServerProtocol::tag() -> @Layer.ServiceTag[RpcServerProtocol] {
  rpc_server_protocol_tag
}

///|
fn flight_key(client_id : Int32, request_id : RequestId) -> String {
  "\{client_id}:\{request_id.to_string()}"
}

///|
fn extract_remote_parent_span(
  env : RpcRequestEnvelope,
  headers : @Http.Headers,
) -> @Observe.ExternalSpan? {
  match @Http.HttpTraceContext::from_headers(headers) {
    Some(tc) =>
      Some(
        @Observe.Tracer::external_span(
          trace_id=tc.trace_id,
          span_id=tc.span_id,
          sampled=tc.sampled,
        ),
      )
    None =>
      match (env.trace_id, env.span_id) {
        (Some(trace_id), Some(span_id)) =>
          Some(
            @Observe.Tracer::external_span(
              trace_id~,
              span_id~,
              sampled=env.sampled.unwrap_or(true),
            ),
          )
        _ => None
      }
  }
}

///|
/// Stateful RPC server managing handler dispatch, middleware pipelines,
/// streaming chunk emission, and clean client-to-server `Interrupt` propagation
/// (Effect `RpcServer`).
pub struct RpcServer {
  group : RpcGroup
  handlers : RpcHandlers
  tracer : @Observe.Tracer?
  span_prefix : String
  disable_tracing : Bool
  disable_fatal_defects : Bool
  supports_ack : Bool
  base_context : @Layer.Context
  priv on_from_server : async (Int32, FromServer) -> Unit noraise
  priv on_client_end : async (Int32) -> Unit noraise
  priv in_flight : Map[String, @Async.Fiber[Unit, Unit]]
  priv client_flights : Map[Int32, Array[String]]
  priv ack_waiters : Map[String, @Async.Deferred[Unit, Unit]]
  priv ended_clients : Map[Int32, Bool]
  priv client_streams : Map[String, @async.Queue[ClientStreamFrame]]
}

///|
/// Create an in-memory `RpcServer` communicating directly via `FromClient` and
/// `FromServer` messages without wire serialization (Effect `RpcServer.makeNoSerialization`).
pub fn RpcServer::make_no_serialization(
  group : RpcGroup,
  handlers : RpcHandlers,
  on_from_server~ : async (Int32, FromServer) -> Unit noraise,
  on_client_end? : async (Int32) -> Unit noraise,
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  supports_ack~ : Bool = false,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> RpcServer {
  let end_fn : async (Int32) -> Unit noraise = match on_client_end {
    Some(f) => f
    None => _cid => ()
  }
  {
    group,
    handlers,
    tracer,
    span_prefix,
    disable_tracing,
    disable_fatal_defects,
    supports_ack,
    base_context: context,
    on_from_server,
    on_client_end: end_fn,
    in_flight: Map([]),
    client_flights: Map([]),
    ack_waiters: Map([]),
    ended_clients: Map([]),
    client_streams: Map([]),
  }
}

///|
/// Create an `RpcServer` wired to an `RpcServerProtocol` (Effect `RpcServer.make`).
pub fn RpcServer::make(
  group : RpcGroup,
  handlers : RpcHandlers,
  protocol : RpcServerProtocol,
  tg : @async.TaskGroup,
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> RpcServer {
  let server = RpcServer::make_no_serialization(
    group,
    handlers,
    on_from_server=protocol.send,
    on_client_end=protocol.end_client,
    tracer?,
    span_prefix~,
    disable_tracing~,
    disable_fatal_defects~,
    supports_ack=protocol.supports_ack,
    context~,
  )
  (protocol.register_handler)((client_id, msg) => {
    server.write(tg, client_id, msg)
  })
  server
}

///|
/// Return the number of currently active in-flight RPC fibers on this server.
pub fn RpcServer::in_flight_count(self : RpcServer) -> Int32 {
  self.in_flight.length()
}

///|
/// Wait until all currently in-flight server fibers have settled and unregistered.
pub async fn RpcServer::await_idle(self : RpcServer) -> Unit noraise {
  while self.in_flight.length() > 0 {
    let mut next_fiber : @Async.Fiber[Unit, Unit]? = None
    for _, fiber in self.in_flight {
      next_fiber = Some(fiber)
      break
    }
    match next_fiber {
      Some(f) => ignore(f.join())
      None => break
    }
  }
}

///|
fn RpcServer::disconnect_fork(self : RpcServer, client_id : Int32) -> Unit {
  match self.client_flights.get(client_id) {
    None => ()
    Some(keys) => {
      let snapshot = keys.copy()
      for k in snapshot {
        if self.client_streams.get(k) is Some(q) {
          ignore(
            q.try_put(
              ClientFrameError(
                RpcClientError::disconnected("Client disconnected"),
              ),
            ) catch {
              _ => false
            },
          )
          self.client_streams.remove(k)
        }
        if self.in_flight.get(k) is Some(fiber) {
          fiber.interrupt_fork()
        }
        if self.ack_waiters.get(k) is Some(waiter) {
          ignore(waiter.interrupt(RpcSchema::client_abort_reason()))
          self.ack_waiters.remove(k)
        }
      }
      self.client_flights.remove(client_id)
    }
  }
}

///|
/// Interrupt every currently in-flight request belonging to `client_id`.
pub async fn RpcServer::disconnect(
  self : RpcServer,
  client_id : Int32,
) -> Unit noraise {
  match self.client_flights.get(client_id) {
    None => ()
    Some(keys) => {
      let snapshot = keys.copy()
      for k in snapshot {
        if self.client_streams.get(k) is Some(q) {
          ignore(
            q.try_put(
              ClientFrameError(
                RpcClientError::disconnected("Client disconnected"),
              ),
            ) catch {
              _ => false
            },
          )
          self.client_streams.remove(k)
        }
        if self.in_flight.get(k) is Some(fiber) {
          ignore(fiber.interrupt_as(RpcSchema::client_abort_reason()))
        }
        if self.ack_waiters.get(k) is Some(waiter) {
          ignore(waiter.interrupt(RpcSchema::client_abort_reason()))
          self.ack_waiters.remove(k)
        }
      }
      self.client_flights.remove(client_id)
    }
  }
}

///|
fn RpcServer::register_flight(
  self : RpcServer,
  client_id : Int32,
  key : String,
  fiber : @Async.Fiber[Unit, Unit],
) -> Unit {
  self.in_flight[key] = fiber
  match self.client_flights.get(client_id) {
    Some(arr) => arr.push(key)
    None => self.client_flights[client_id] = [key]
  }
}

///|
fn RpcServer::unregister_flight(
  self : RpcServer,
  client_id : Int32,
  key : String,
) -> Unit {
  self.in_flight.remove(key)
  self.ack_waiters.remove(key)
  self.client_streams.remove(key)
  if self.client_flights.get(client_id) is Some(arr) {
    let kept : Array[String] = []
    for k in arr {
      if k != key {
        kept.push(k)
      }
    }
    if kept.length() == 0 {
      self.client_flights.remove(client_id)
    } else {
      self.client_flights[client_id] = kept
    }
  }
}

///|
fn RpcServer::collect_middlewares(
  self : RpcServer,
  tag : String,
  handler_mws : Array[RpcMiddleware],
) -> Array[RpcMiddleware] {
  let all : Array[RpcMiddleware] = []
  if !self.disable_tracing {
    if self.tracer is Some(tr) {
      all.push(RpcMiddleware::tracer(tr, span_prefix=self.span_prefix))
    }
  }
  for mw in self.group.middlewares {
    all.push(mw)
  }
  if self.group.get(tag) is Some(def) {
    for mw in def.middlewares {
      all.push(mw)
    }
  }
  for mw in self.handlers.middlewares {
    all.push(mw)
  }
  for mw in handler_mws {
    all.push(mw)
  }
  all
}

///|
/// Process a single incoming `FromClient` frame for `client_id`, spawning
/// handler fibers in `tg` and emitting `FromServer` frames via `on_from_server`.
pub async fn RpcServer::write(
  self : RpcServer,
  tg : @async.TaskGroup,
  client_id : Int32,
  message : FromClient,
) -> Unit noraise {
  match message {
    Ping => (self.on_from_server)(client_id, Pong)
    Eof => {
      self.ended_clients[client_id] = true
      while self.client_flights.get(client_id) is Some(keys) &&
            keys.length() > 0 {
        if @async.is_being_cancelled() {
          return
        }
        let key = keys[0]
        match self.in_flight.get(key) {
          Some(fiber) => {
            ignore(fiber.join())
            if @async.is_being_cancelled() {
              return
            }
          }
          None => break
        }
      }
      @async.protect_from_cancel(() => (self.on_client_end)(client_id)) catch {
        _ => ()
      }
    }
    Ack(request_id~) => {
      let key = flight_key(client_id, request_id)
      if self.ack_waiters.get(key) is Some(waiter) {
        self.ack_waiters.remove(key)
        ignore(waiter.succeed(()))
      }
    }
    ClientChunk(request_id~, values~) => {
      let key = flight_key(client_id, request_id)
      if self.client_streams.get(key) is Some(q) {
        ignore(q.try_put(ClientFrameChunks(values)) catch { _ => false })
      }
    }
    ClientEnd(request_id~) => {
      let key = flight_key(client_id, request_id)
      if self.client_streams.get(key) is Some(q) {
        self.client_streams.remove(key)
        ignore(q.try_put(ClientFrameEnd) catch { _ => false })
      }
    }
    Interrupt(request_id~) => {
      let key = flight_key(client_id, request_id)
      if self.client_streams.get(key) is Some(q) {
        self.client_streams.remove(key)
        ignore(
          q.try_put(
            ClientFrameError(
              RpcClientError::disconnected("Client aborted stream"),
            ),
          ) catch {
            _ => false
          },
        )
      }
      if self.ack_waiters.get(key) is Some(waiter) {
        self.ack_waiters.remove(key)
        ignore(waiter.interrupt(RpcSchema::client_abort_reason()))
      }
      if self.in_flight.get(key) is Some(fiber) {
        fiber.interrupt_fork()
      }
    }
    Request(env) => {
      if self.ended_clients.contains(client_id) {
        if !env.is_notification {
          (self.on_from_server)(
            client_id,
            RpcMessage::response_exit_die(
              env.id,
              Json::string("Client input has ended"),
            ),
          )
        }
        return
      }
      let key = flight_key(client_id, env.id)
      let headers = @Http.Headers::from_input(env.headers)
      let remote_parent_span = extract_remote_parent_span(env, headers)
      let info : RpcRequestInfo = {
        client_id,
        request_id: env.id,
        rpc_tag: env.tag,
        payload: env.payload,
        headers,
        remote_parent_span,
      }
      let ctx = RpcServerContext::make(info, context=self.base_context)
      match self.handlers.handlers.get(env.tag) {
        None =>
          if !env.is_notification {
            (self.on_from_server)(
              client_id,
              RpcMessage::response_exit_die(
                env.id,
                Json::string("Unknown RPC procedure: \{env.tag}"),
              ),
            )
          }
        Some(
          Unary(handler_fn, _fork, uninterruptible, handler_mws, defect_schema),
        ) => {
          if env.discard && !env.is_notification {
            (self.on_from_server)(
              client_id,
              Exit(request_id=env.id, exit=Success(Json::null())),
            )
          }
          let mws = self.collect_middlewares(env.tag, handler_mws)
          let mut pipeline : async (RpcServerContext) -> @Concurrent.Outcome[
            Json,
            Json,
          ] noraise = c => handler_fn(env.payload, c)
          let mut i = mws.length() - 1
          while i >= 0 {
            let mw = mws[i]
            let next = pipeline
            pipeline = c => mw.apply_unary(c, next)
            i -= 1
          }
          let fiber = @Async.Fiber::fork(tg, async fn() {
            defer self.unregister_flight(client_id, key)
            let out = if uninterruptible {
              @async.protect_from_cancel(() => pipeline(ctx)) catch {
                _ => Interrupted(UserRequested("unreachable"))
              }
            } else {
              run_guarded_outcome("RpcServer::unary(\{env.tag})", () => {
                pipeline(ctx)
              })
            }
            if !env.is_notification && !env.discard {
              let exit_enc = exit_encoded_from_outcome_with_defect(
                out, defect_schema,
              )
              @async.protect_from_cancel(() => {
                (self.on_from_server)(
                  client_id,
                  Exit(request_id=env.id, exit=exit_enc),
                )
              }) catch {
                _ => ()
              }
            }
            @Concurrent.Exit::succeed(())
          })
          self.register_flight(client_id, key, fiber)
        }
        Some(Streaming(handler_fn, uninterruptible, handler_mws, defect_schema)) => {
          if env.discard && !env.is_notification {
            (self.on_from_server)(
              client_id,
              Exit(request_id=env.id, exit=Success(Json::null())),
            )
          }
          let mws = self.collect_middlewares(env.tag, handler_mws)
          let mut pipeline : async (RpcServerContext) -> @Stream.Stream[
            Json,
            Json,
          ] = async fn(c) { handler_fn(env.payload, c) }
          let mut i = mws.length() - 1
          while i >= 0 {
            let mw = mws[i]
            let next = pipeline
            pipeline = async fn(c) { mw.apply_stream(c, next) }
            i -= 1
          }
          let fiber = @Async.Fiber::fork(tg, async fn() {
            defer self.unregister_flight(client_id, key)
            let halt_cause : Ref[@Concurrent.Cause[Json]?] = { val: None, }
            let run_stream : async () -> @Concurrent.Outcome[Unit, Json] = async fn() {
              let stream = pipeline(ctx)
              stream.with_pull(async fn(pull) {
                while true {
                  if @async.is_being_cancelled() {
                    return Interrupted(RpcSchema::client_abort_reason())
                  }
                  match pull.next() {
                    Emit(items) =>
                      if items.length() > 0 &&
                        !env.is_notification &&
                        !env.discard {
                        let ack_waiter : @Async.Deferred[Unit, Unit]? = if self.supports_ack {
                          let d : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
                          self.ack_waiters[key] = d
                          Some(d)
                        } else {
                          None
                        }
                        (self.on_from_server)(
                          client_id,
                          Chunk(request_id=env.id, values=items),
                        )
                        if ack_waiter is Some(waiter) {
                          match waiter.wait() {
                            ExitSuccess(_) => ()
                            ExitFailure(_) => {
                              self.ack_waiters.remove(key)
                              return Interrupted(
                                RpcSchema::client_abort_reason(),
                              )
                            }
                          }
                        }
                      }
                    End => return Success(())
                    Halt(cause) => {
                      halt_cause.val = Some(cause)
                      return @Concurrent.Outcome::from_cause(cause)
                    }
                  }
                }
                Success(())
              })
            }
            let out = if uninterruptible {
              @async.protect_from_cancel(() => {
                run_guarded_outcome("RpcServer::stream(\{env.tag})", run_stream)
              }) catch {
                _ => Interrupted(UserRequested("unreachable"))
              }
            } else {
              run_guarded_outcome("RpcServer::stream(\{env.tag})", run_stream)
            }
            if !env.is_notification && !env.discard {
              let exit_enc = match halt_cause.val {
                Some(cause) =>
                  exit_encoded_from_cause_with_defect(cause, defect_schema)
                None =>
                  match out {
                    Success(_) => ExitEncoded::Success(Json::null())
                    Failure(e) | FailureWithCleanup(e, _) =>
                      ExitEncoded::Failure([Fail(e)])
                    Defect(d) =>
                      ExitEncoded::Failure([
                        Die(encode_defect_json(d, defect_schema)),
                      ])
                    Interrupted(_) | InterruptedWithCleanup(_, _) =>
                      ExitEncoded::Failure([Interrupt(None)])
                  }
              }
              @async.protect_from_cancel(() => {
                (self.on_from_server)(
                  client_id,
                  Exit(request_id=env.id, exit=exit_enc),
                )
              }) catch {
                _ => ()
              }
            }
            @Concurrent.Exit::succeed(())
          })
          self.register_flight(client_id, key, fiber)
        }
        Some(
          ClientStreaming(
            handler_fn,
            uninterruptible,
            handler_mws,
            defect_schema,
          ),
        ) => {
          if env.discard && !env.is_notification {
            (self.on_from_server)(
              client_id,
              Exit(request_id=env.id, exit=Success(Json::null())),
            )
          }
          let input_q : @async.Queue[ClientStreamFrame] = @async.Queue(
            kind=Unbounded,
          )
          self.client_streams[key] = input_q
          let input_stream : @Stream.Stream[Json, RpcClientError] = @Stream.Stream::from_pull(fn(
              _scope,
              _tg,
            ) {
              let ended : Ref[Bool] = { val: false, }
              @Stream.Pull::new(async fn() {
                if ended.val {
                  return End
                }
                let frame_opt = @async.handle_cancellation(() => input_q.get()) catch {
                  err => {
                    ended.val = true
                    return Halt(
                      @Concurrent.Cause::die({
                        message: "RpcServer client stream queue raised: \{@debug.to_string(err)}",
                        location: "RpcServer::client_stream",
                      }),
                    )
                  }
                }
                match frame_opt {
                  None => {
                    ended.val = true
                    Halt(
                      @Concurrent.Cause::interrupt(
                        RpcSchema::client_abort_reason(),
                      ),
                    )
                  }
                  Some(ClientFrameChunks(values)) => Emit(values)
                  Some(ClientFrameEnd) => {
                    ended.val = true
                    End
                  }
                  Some(ClientFrameError(err)) => {
                    ended.val = true
                    Halt(@Concurrent.Cause::fail(err))
                  }
                }
              })
            },
          )
          let mws = self.collect_middlewares(env.tag, handler_mws)
          let mut pipeline : async (RpcServerContext) -> @Concurrent.Outcome[
            Json,
            Json,
          ] noraise = c => handler_fn(input_stream, c)
          let mut i = mws.length() - 1
          while i >= 0 {
            let mw = mws[i]
            let next = pipeline
            pipeline = c => mw.apply_unary(c, next)
            i -= 1
          }
          let fiber = @Async.Fiber::fork(tg, async fn() {
            defer self.unregister_flight(client_id, key)
            let out = if uninterruptible {
              @async.protect_from_cancel(() => pipeline(ctx)) catch {
                _ => Interrupted(UserRequested("unreachable"))
              }
            } else {
              run_guarded_outcome("RpcServer::client_stream(\{env.tag})", () => {
                pipeline(ctx)
              })
            }
            if !env.is_notification && !env.discard {
              let exit_enc = exit_encoded_from_outcome_with_defect(
                out, defect_schema,
              )
              @async.protect_from_cancel(() => {
                (self.on_from_server)(
                  client_id,
                  Exit(request_id=env.id, exit=exit_enc),
                )
              }) catch {
                _ => ()
              }
            }
            @Concurrent.Exit::succeed(())
          })
          self.register_flight(client_id, key, fiber)
        }
      }
    }
  }
}

///|
/// Build an `@Http.HttpApp` handling HTTP POST RPC requests using `serialization`
/// (defaults to `RpcSerialization::ndjson()`). Supports both unframed JSON
/// batch responses and live streaming NDJSON responses (Effect `RpcServer.toHttpEffect`).
#alias(to_http_effect)
pub fn RpcServer::to_http_app(
  group : RpcGroup,
  handlers : RpcHandlers,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> @Http.HttpApp {
  let next_client_id : Ref[Int32] = { val: 1, }
  async fn(request : @Http.HttpServerRequest) {
    let client_id = next_client_id.val
    next_client_id.val = client_id + 1
    let parser = serialization.make_parser()
    let incoming = if serialization.is_binary() {
      let body_bytes = match request.bytes() {
        Success(b) => b
        Failure(err) | FailureWithCleanup(err, _) => return Failure(err)
        Defect(d) => return Defect(d)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      }
      if body_bytes.length() == 0 {
        return Success(
          @Http.HttpServerResponse::uint8_array(
            b"",
            status=200,
            content_type=serialization.content_type,
          ),
        )
      }
      parser.decode_from_client_bytes(body_bytes) catch {
        err => {
          let defect_msg = RpcMessage::response_defect(
            Json::string(err.message()),
          )
          let encoded = parser
            .encode_from_server_bytes(defect_msg)
            .unwrap_or(b"")
          return Success(
            @Http.HttpServerResponse::uint8_array(
              encoded,
              status=400,
              content_type=serialization.content_type,
            ),
          )
        }
      }
    } else {
      let body_text = match request.text() {
        Success(s) => s
        Failure(err) | FailureWithCleanup(err, _) => return Failure(err)
        Defect(d) => return Defect(d)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      }
      if body_text.length() == 0 {
        return Success(
          @Http.HttpServerResponse::text(
            "",
            status=200,
            content_type=serialization.content_type,
          ),
        )
      }
      parser.decode_from_client(body_text) catch {
        err => {
          let defect_msg = RpcMessage::response_defect(
            Json::string(err.message()),
          )
          let encoded = parser.encode_from_server(defect_msg).unwrap_or("")
          return Success(
            @Http.HttpServerResponse::text(
              encoded,
              status=400,
              content_type=serialization.content_type,
            ),
          )
        }
      }
    }
    if incoming.length() == 0 {
      return Success(
        @Http.HttpServerResponse::text(
          "",
          status=200,
          content_type=serialization.content_type,
        ),
      )
    }
    let enriched : Array[FromClient] = []
    for msg in incoming {
      match msg {
        Request(env) => {
          // Merge HTTP headers beneath envelope headers so explicit envelope headers win.
          let merged = request.headers.merge(
            @Http.Headers::from_input(env.headers),
          )
          enriched.push(Request({ ..env, headers: merged.to_array(), }))
        }
        other => enriched.push(other)
      }
    }
    if !serialization.includes_framing {
      let collected : Array[FromServer] = []
      let server = RpcServer::make_no_serialization(
        group,
        handlers,
        on_from_server=(_cid, resp) => collected.push(resp),
        tracer?,
        span_prefix~,
        disable_tracing~,
        disable_fatal_defects~,
        supports_ack=false,
        context~,
      )
      let res = @async.handle_cancellation(() => {
        @async.with_task_group(tg => {
          defer (@async.protect_from_cancel(() => server.disconnect(client_id)) catch {
            _ => ()
          })
          for msg in enriched {
            server.write(tg, client_id, msg)
          }
          server.write(tg, client_id, Eof)
        })
      }) catch {
        err => {
          collected.push(
            RpcMessage::response_defect(Json::string(@debug.to_string(err))),
          )
          Some(())
        }
      }
      if res is None {
        return Interrupted(UserRequested("HTTP RPC request cancelled"))
      }
      let out_text = parser.encode_from_server_batch(collected).unwrap_or("")
      return Success(
        @Http.HttpServerResponse::text(
          out_text,
          content_type=serialization.content_type,
        ),
      )
    }
    // Framed streaming response (e.g., NDJSON / ND-JSON-RPC): emit frames live via Stream::callback.
    let stream_body : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::callback(async fn(
        emitter,
      ) {
        let server_ref : Ref[RpcServer?] = { val: None, }
        let server = RpcServer::make_no_serialization(
          group,
          handlers,
          on_from_server=(_cid, resp) => {
            if parser.encode_from_server_bytes(resp) is Some(frame_bytes) {
              if !emitter.emit(frame_bytes) {
                if server_ref.val is Some(s) {
                  s.disconnect_fork(client_id)
                }
              }
            }
          },
          tracer?,
          span_prefix~,
          disable_tracing~,
          disable_fatal_defects~,
          supports_ack=false,
          context~,
        )
        server_ref.val = Some(server)
        let _ = @async.handle_cancellation(() => {
          @async.with_task_group(tg => {
            defer (@async.protect_from_cancel(() => server.disconnect(client_id)) catch {
              _ => ()
            })
            for msg in enriched {
              server.write(tg, client_id, msg)
            }
            server.write(tg, client_id, Eof)
          })
        }) catch {
          err => {
            let defect_frame = RpcMessage::response_defect(
              Json::string(@debug.to_string(err)),
            )
            if parser.encode_from_server_bytes(defect_frame) is Some(bytes) {
              ignore(emitter.emit(bytes))
            }
            Some(())
          }
        }
        emitter.end()
      },
    )
    Success(
      @Http.HttpServerResponse::stream(
        stream_body,
        content_type=serialization.content_type,
      ),
    )
  }
}

///|
/// Mount this RPC server as a POST route on an `@Http.HttpRouter` at `path`
/// (defaults to `"/rpc"`).
pub fn RpcServer::to_http_router(
  group : RpcGroup,
  handlers : RpcHandlers,
  path~ : String = "/rpc",
  router~ : @Http.HttpRouter = @Http.HttpRouter::empty(),
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> @Http.HttpRouter {
  let app = RpcServer::to_http_app(
    group,
    handlers,
    serialization~,
    tracer?,
    span_prefix~,
    disable_tracing~,
    disable_fatal_defects~,
    context~,
  )
  router.post(path, app)
}

///|
/// Create an HTTP server `RpcServerProtocol` paired with its `@Http.HttpApp`
/// handler (Effect `RpcServer.makeProtocolWithHttpEffect`).
pub fn RpcServer::make_protocol_with_http_effect(
  group : RpcGroup,
  handlers : RpcHandlers,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> (RpcServerProtocol, @Http.HttpApp) {
  let http_app = RpcServer::to_http_app(
    group,
    handlers,
    serialization~,
    tracer?,
    span_prefix~,
    disable_tracing~,
    disable_fatal_defects~,
    context~,
  )
  let protocol = RpcServerProtocol::make(supports_ack=false, send=(_cid, _resp) => {
    ()
  })
  (protocol, http_app)
}

///|
/// Mount the HTTP RPC POST endpoint onto `router` at `path` and return both the
/// updated router and server protocol (Effect `RpcServer.makeProtocolHttp`).
pub fn RpcServer::make_protocol_http(
  group : RpcGroup,
  handlers : RpcHandlers,
  path~ : String = "/rpc",
  router~ : @Http.HttpRouter = @Http.HttpRouter::empty(),
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> (RpcServerProtocol, @Http.HttpRouter) {
  let (protocol, http_app) = RpcServer::make_protocol_with_http_effect(
    group,
    handlers,
    serialization~,
    tracer?,
    span_prefix~,
    disable_tracing~,
    disable_fatal_defects~,
    context~,
  )
  (protocol, router.post(path, http_app))
}

///|
/// Layer providing `RpcServerProtocol` and updating `@Http.HttpRouter::tag()`
/// with the mounted POST RPC route (Effect `RpcServer.layerProtocolHttp`).
pub fn[E] RpcServer::layer_protocol_http(
  group : RpcGroup,
  handlers : RpcHandlers,
  path~ : String = "/rpc",
  serialization? : RpcSerialization,
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((ctx, _scope) => {
    let ser = match serialization {
      Some(s) => s
      None =>
        ctx.get(RpcSerialization::tag()).unwrap_or(RpcSerialization::ndjson())
    }
    let base_router = ctx
      .get(@Http.HttpRouter::tag())
      .unwrap_or(@Http.HttpRouter::empty())
    let (protocol, updated_router) = RpcServer::make_protocol_http(
      group,
      handlers,
      path~,
      router=base_router,
      serialization=ser,
      tracer?,
      span_prefix~,
      disable_tracing~,
      disable_fatal_defects~,
      context=ctx,
    )
    Success(
      ctx
      .add(RpcServerProtocol::tag(), protocol)
      .add(@Http.HttpRouter::tag(), updated_router),
    )
  })
}

///|
let rpc_server_tag : @Layer.ServiceTag[RpcServer] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcServer",
)

///|
/// Service tag under which an `RpcServer` is stored in a `@Layer.Context`.
pub fn RpcServer::tag() -> @Layer.ServiceTag[RpcServer] {
  rpc_server_tag
}

///|
/// Layer that creates and provides an `RpcServer` backed by `RpcServerProtocol::tag()`
/// in the context (Effect `RpcServer.layer`).
pub fn[E] RpcServer::layer(
  group : RpcGroup,
  handlers : RpcHandlers,
  tg : @async.TaskGroup,
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_async(rpc_server_tag, ctx => {
    let protocol = match ctx.get(RpcServerProtocol::tag()) {
      Some(p) => p
      None =>
        return Defect({
          message: "RpcServer::layer requires RpcServerProtocol in Layer.Context",
          location: "RpcServer::layer",
        })
    }
    let server = RpcServer::make(
      group,
      handlers,
      protocol,
      tg,
      tracer?,
      span_prefix~,
      disable_tracing~,
      disable_fatal_defects~,
      context=ctx,
    )
    Success(server)
  })
}

///|
/// Convenience layer mounting an HTTP RPC server route onto `@Http.HttpRouter::tag()`
/// using `RpcSerialization::tag()` (defaults to NDJSON) (Effect `RpcServer.layerHttp`).
pub fn[E] RpcServer::layer_http(
  group : RpcGroup,
  handlers : RpcHandlers,
  path~ : String = "/rpc",
  serialization? : RpcSerialization,
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
) -> @Layer.Layer[E] {
  RpcServer::layer_protocol_http(
    group,
    handlers,
    path~,
    serialization?,
    tracer?,
    span_prefix~,
    disable_tracing~,
    disable_fatal_defects~,
  )
}

///|
fn encode_server_wire_frame(
  serialization : RpcSerialization,
  parser : RpcParser,
  msg : FromServer,
) -> Bytes? {
  if serialization.includes_framing {
    parser.encode_from_server_bytes(msg)
  } else {
    parser.encode_from_server(msg).map(s => @utf8.encode(s + "\n"))
  }
}

///|
fn make_client_frame_decoder(
  serialization : RpcSerialization,
  parser : RpcParser,
) -> (Bytes) -> Array[FromClient] raise RpcSerializationError {
  let unframed_buf : Ref[String] = { val: "", }
  fn(chunk : Bytes) -> Array[FromClient] raise RpcSerializationError {
    if serialization.includes_framing {
      return parser.decode_from_client_bytes(chunk)
    }
    let text = parser.decode_utf8_incremental(chunk)
    if text.length() == 0 {
      return []
    }
    unframed_buf.val = unframed_buf.val + text
    let current = unframed_buf.val
    let out : Array[FromClient] = []
    let mut pos = 0
    let mut nl = find_newline(current, pos)
    while nl >= 0 {
      let end_idx = if nl > pos && current.code_unit_at(nl - 1) == 13 {
        nl - 1
      } else {
        nl
      }
      let line = slice_str(current, pos, end_idx)
      pos = nl + 1
      if line.length() > 0 {
        for msg in parser.decode_from_client(line) {
          out.push(msg)
        }
      }
      nl = find_newline(current, pos)
    }
    unframed_buf.val = slice_str(current, pos, current.length())
    out
  }
}

///|
priv struct SocketClientConn {
  socket : @Net.Socket
  parser : RpcParser
  mut closed : Bool
}

///|
/// Build a server `RpcServerProtocol` backed by `@Net.SocketServer`, accepting
/// incoming `@Net.Socket` connections in `tg` and routing framed `FromClient` /
/// `FromServer` messages using `serialization` (defaults to
/// `RpcSerialization::ndjson()`, also supporting `schema_binary`, `nd_json_rpc`,
/// and newline-framed `json`/`json_rpc`) (Effect `RpcServer.makeProtocolSocketServer`).
pub fn RpcServer::make_protocol_socket_server(
  socket_server~ : @Net.SocketServer,
  tg~ : @async.TaskGroup,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
) -> RpcServerProtocol {
  let clients : Map[Int32, SocketClientConn] = Map([])
  let next_client_id : Ref[Int32] = { val: 1, }
  let handler_ready : @Async.Deferred[
    async (Int32, FromClient) -> Unit noraise,
    Unit,
  ] = @Async.Deferred::new()
  let run_scope = match scope {
    Some(sc) => sc
    None => @Async.AsyncScope::new()
  }
  let write_to_socket : async (SocketClientConn, FromServer) -> Unit noraise = (
    conn,
    resp,
  ) => {
    if conn.closed {
      return
    }
    if encode_server_wire_frame(serialization, conn.parser, resp) is Some(bytes) {
      ignore(conn.socket.write(bytes))
    }
  }
  let accept_task = tg.spawn(no_wait=true, allow_failure=true, async fn() {
    let write_request = match handler_ready.wait() {
      ExitSuccess(h) => h
      ExitFailure(_) => return
    }
    ignore(
      socket_server.run(
        async fn(socket, _conn_scope) {
          let client_id = next_client_id.val
          next_client_id.val = client_id + 1
          let decode_errors : Array[RpcSerializationError] = []
          let parser = serialization.make_parser(on_decode_error=err => {
            decode_errors.push(err)
          })
          let decode_chunk = make_client_frame_decoder(serialization, parser)
          let conn : SocketClientConn = { socket, parser, closed: false, }
          clients[client_id] = conn
          defer {
            conn.closed = true
            clients.remove(client_id)
            socket.close()
          }
          while !conn.closed {
            match socket.read() {
              Success(None) => {
                write_request(client_id, Eof)
                return
              }
              Success(Some(chunk)) => {
                if chunk.length() == 0 {
                  continue
                }
                let decoded = decode_chunk(chunk) catch {
                  err => {
                    decode_errors.push(err)
                    []
                  }
                }
                if decode_errors.length() > 0 {
                  let errs = decode_errors.copy()
                  decode_errors.clear()
                  for err in errs {
                    write_to_socket(
                      conn,
                      RpcMessage::response_defect(Json::string(err.message())),
                    )
                  }
                }
                for msg in decoded {
                  write_request(client_id, msg)
                }
              }
              Failure(_)
              | FailureWithCleanup(_, _)
              | Defect(_)
              | Interrupted(_)
              | InterruptedWithCleanup(_, _) => {
                write_request(client_id, Eof)
                return
              }
            }
          }
        },
        run_scope,
      ),
    )
  })
  if scope is Some(sc) {
    ignore(
      sc.add_finalizer("RpcServer::make_protocol_socket_server", _ => {
        ignore(
          handler_ready.interrupt(
            UserRequested("RpcServer socket server scope closed"),
          ),
        )
        accept_task.cancel()
        socket_server.close()
        for _, conn in clients {
          conn.closed = true
          conn.socket.close()
        }
        clients.clear()
        Ok(())
      }),
    )
  }
  RpcServerProtocol::make(
    supports_ack~,
    send=(client_id, resp) => {
      if clients.get(client_id) is Some(conn) {
        write_to_socket(conn, resp)
      }
    },
    end_client=client_id => {
      if clients.get(client_id) is Some(conn) {
        conn.closed = true
        ignore(conn.socket.end())
      }
    },
    register_handler=h => ignore(handler_ready.succeed(h)),
  )
}

///|
/// Layer providing a socket-server `RpcServerProtocol` resolved from
/// `@Net.SocketServer::tag()` and `RpcSerialization::tag()` (defaults to NDJSON)
/// in the `@Layer.Context` (Effect `RpcServer.layerProtocolSocketServer`).
pub fn[E] RpcServer::layer_protocol_socket_server(
  tg : @async.TaskGroup,
  socket_server? : @Net.SocketServer,
  serialization? : RpcSerialization,
  supports_ack~ : Bool = true,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((ctx, scope) => {
    let sock_server = match socket_server {
      Some(s) => s
      None =>
        match ctx.get(@Net.SocketServer::tag()) {
          Some(s) => s
          None =>
            return Defect({
              message: "RpcServer::layer_protocol_socket_server requires @Net.SocketServer in Layer.Context",
              location: "RpcServer::layer_protocol_socket_server",
            })
        }
    }
    let ser = match serialization {
      Some(s) => s
      None =>
        ctx.get(RpcSerialization::tag()).unwrap_or(RpcSerialization::ndjson())
    }
    let protocol = RpcServer::make_protocol_socket_server(
      socket_server=sock_server,
      tg~,
      serialization=ser,
      scope~,
      supports_ack~,
    )
    Success(ctx.add(RpcServerProtocol::tag(), protocol))
  })
}

///|
/// Build a server `RpcServerProtocol` that reads framed RPC messages from
/// `stdio.stdin()` and writes encoded responses to `stdio.stdout()`
/// (Effect `RpcServer.makeProtocolStdio`). Testable across all targets using
/// `@Platform.Stdio::memory()`.
pub fn RpcServer::make_protocol_stdio(
  stdio~ : @Platform.Stdio,
  tg~ : @async.TaskGroup,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
) -> RpcServerProtocol {
  let handler_ready : @Async.Deferred[
    async (Int32, FromClient) -> Unit noraise,
    Unit,
  ] = @Async.Deferred::new()
  let out_q : @async.Queue[Bytes?] = @async.Queue(kind=Unbounded)
  let stdout_done : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let stdout_ended : Ref[Bool] = { val: false, }
  let decode_errors : Array[RpcSerializationError] = []
  let parser = serialization.make_parser(on_decode_error=err => {
    decode_errors.push(err)
  })
  let decode_chunk = make_client_frame_decoder(serialization, parser)
  let write_msg = fn(resp : FromServer) {
    if stdout_ended.val {
      return
    }
    if encode_server_wire_frame(serialization, parser, resp) is Some(bytes) {
      ignore(out_q.try_put(Some(bytes)) catch { _ => false })
    }
  }
  let end_stdout = fn() {
    if !stdout_ended.val {
      stdout_ended.val = true
      ignore(out_q.try_put(None) catch { _ => false })
    }
  }
  let out_stream : @Stream.Stream[Bytes, @Platform.PlatformError] = @Stream.Stream::from_pull(fn(
      _scope,
      _tg,
    ) {
      let finished : Ref[Bool] = { val: false, }
      @Stream.Pull::new(async fn() {
        if finished.val {
          return End
        }
        let item_opt = @async.handle_cancellation(() => out_q.get()) catch {
          _ => {
            finished.val = true
            return End
          }
        }
        match item_opt {
          None | Some(None) => {
            finished.val = true
            End
          }
          Some(Some(chunk)) => Emit([chunk])
        }
      })
    },
  )
  let writer_task = tg.spawn(allow_failure=true, async fn() {
    defer ignore(stdout_done.succeed(()))
    ignore(out_stream.run(stdio.stdout()))
  })
  let reader_task = tg.spawn(allow_failure=true, async fn() {
    let write_request = match handler_ready.wait() {
      ExitSuccess(h) => h
      ExitFailure(_) => {
        end_stdout()
        return
      }
    }
    let _ = stdio
      .stdin()
      .run_for_each(async fn(chunk) {
        if chunk.length() == 0 {
          return Success(())
        }
        let decoded = decode_chunk(chunk) catch {
          err => {
            decode_errors.push(err)
            []
          }
        }
        if decode_errors.length() > 0 {
          let errs = decode_errors.copy()
          decode_errors.clear()
          for err in errs {
            write_msg(RpcMessage::response_defect(Json::string(err.message())))
          }
        }
        for msg in decoded {
          write_request(0, msg)
        }
        Success(())
      })
    if !@async.is_being_cancelled() {
      write_request(0, Eof)
    } else {
      end_stdout()
    }
  })
  if scope is Some(sc) {
    ignore(
      sc.add_finalizer("RpcServer::make_protocol_stdio", _ => {
        ignore(
          handler_ready.interrupt(UserRequested("RpcServer stdio scope closed")),
        )
        end_stdout()
        reader_task.cancel()
        writer_task.cancel()
        Ok(())
      }),
    )
  }
  RpcServerProtocol::make(
    supports_ack~,
    send=(_client_id, resp) => write_msg(resp),
    end_client=_client_id => {
      end_stdout()
      @async.protect_from_cancel(() => ignore(stdout_done.wait())) catch {
        _ => ()
      }
    },
    register_handler=h => ignore(handler_ready.succeed(h)),
  )
}

///|
/// Layer providing a stdio `RpcServerProtocol` resolved from
/// `@Platform.Stdio::tag()` and `RpcSerialization::tag()` (defaults to NDJSON)
/// in the `@Layer.Context` (Effect `RpcServer.layerProtocolStdio`).
pub fn[E] RpcServer::layer_protocol_stdio(
  tg : @async.TaskGroup,
  stdio? : @Platform.Stdio,
  serialization? : RpcSerialization,
  supports_ack~ : Bool = true,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((ctx, scope) => {
    let io = match stdio {
      Some(s) => s
      None => ctx.get(@Platform.Stdio::tag()).unwrap_or(@Platform.Stdio::live())
    }
    let ser = match serialization {
      Some(s) => s
      None =>
        ctx.get(RpcSerialization::tag()).unwrap_or(RpcSerialization::ndjson())
    }
    let protocol = RpcServer::make_protocol_stdio(
      stdio=io,
      tg~,
      serialization=ser,
      scope~,
      supports_ack~,
    )
    Success(ctx.add(RpcServerProtocol::tag(), protocol))
  })
}
