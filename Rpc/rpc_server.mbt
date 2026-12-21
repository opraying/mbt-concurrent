/// - **Overlay**: raii-async — Scoped RPC server dispatching unary and streaming handlers with middleware, cancellation propagation, and HTTP/duplex protocols.

///|
priv enum ClientStreamFrame {
  ClientFrameChunks(Array[Json])
  ClientFrameEnd
  ClientFrameError(RpcClientError)
}

///|
priv enum RegisteredHandler {
  /// The handler decodes the payload first: `Err` carries the decoding failure
  /// (the request is rejected before middleware runs), `Ok` the call to run.
  Unary(
    (Json) -> Result[
      async (RpcServerContext) -> @Concurrent.Outcome[Json, Json] noraise,
      String,
    ],
    Bool, // fork
    Bool, // uninterruptible
    Array[RpcMiddleware],
    @Schema.Schema[@Concurrent.Defect]?,
  )
  Streaming(
    (Json) -> Result[
      async (RpcServerContext) -> @Stream.Stream[Json, Json],
      String,
    ],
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
  let erased = (raw_payload : Json) => {
    let decoded = match payload_s.decode_result(raw_payload) {
      Ok(v) => v
      Err(issue) =>
        return Err(
          wire_issue_message(issue, [], schema=payload_s.to_json_schema()),
        )
    }
    Ok(async fn(
      ctx : RpcServerContext,
    ) -> @Concurrent.Outcome[Json, Json] noraise {
      let out = run_guarded_outcome("RpcHandlers::handle(\{rpc_tag})", () => {
        handler(decoded, ctx)
      })
      match out {
        Success(res) =>
          match success_s.encode_result(res) {
            Ok(j) => Success(j)
            Err(issue) =>
              Defect(wire_encode_defect(rpc_tag, issue, wire_success_path))
          }
        Failure(err) =>
          match error_s.encode_result(err) {
            Ok(j) => Failure(j)
            Err(issue) =>
              Defect(wire_encode_defect(rpc_tag, issue, wire_failure_path))
          }
        FailureWithCleanup(err, cleanup) =>
          match error_s.encode_result(err) {
            Ok(j) => FailureWithCleanup(j, cleanup)
            Err(issue) =>
              Defect(wire_encode_defect(rpc_tag, issue, wire_failure_path))
          }
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
    })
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
  let erased = (raw_payload : Json) => {
    let decoded = match payload_s.decode_result(raw_payload) {
      Ok(v) => v
      Err(issue) =>
        return Err(
          wire_issue_message(issue, [], schema=payload_s.to_json_schema()),
        )
    }
    Ok(async fn(
      ctx : RpcServerContext,
    ) -> @Concurrent.Outcome[Json, Json] noraise {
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
              Defect(wire_encode_defect(rpc_tag, issue, wire_success_path))
          }
        Failure(err) =>
          match error_s.encode_result(err) {
            Ok(j) => Failure(j)
            Err(issue) =>
              Defect(wire_encode_defect(rpc_tag, issue, wire_failure_path))
          }
        FailureWithCleanup(err, cleanup) =>
          match error_s.encode_result(err) {
            Ok(j) => FailureWithCleanup(j, cleanup)
            Err(issue) =>
              Defect(wire_encode_defect(rpc_tag, issue, wire_failure_path))
          }
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
    })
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
  let erased = (raw_payload : Json) => {
    let decoded = match payload_s.decode_result(raw_payload) {
      Ok(v) => v
      Err(issue) =>
        return Err(
          wire_issue_message(issue, [], schema=payload_s.to_json_schema()),
        )
    }
    Ok(async fn(ctx : RpcServerContext) -> @Stream.Stream[Json, Json] {
      let raw_stream = handler(decoded, ctx)
      @Stream.Stream::from_pull(async fn(scope, tg) {
        let pull = raw_stream.to_pull(scope, tg)
        @Stream.Pull::new(async fn() {
          match pull.next() {
            Emit(items) => {
              let encoded : Array[Json] = []
              for i, item in items {
                match success_s.encode_result(item) {
                  Ok(j) => encoded.push(j)
                  Err(issue) =>
                    return Halt(
                      @Concurrent.Cause::die(
                        wire_encode_defect(rpc_tag, issue, [Index(i)]),
                      ),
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
                          Die(
                            wire_encode_defect(
                              rpc_tag, issue, wire_failure_path,
                            ),
                          ),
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
                        RpcClientError::decode(wire_issue_message(issue, [])),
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
            Defect(wire_encode_defect(rpc_tag, issue, wire_success_path))
        }
      Failure(err) =>
        match error_s.encode_result(err) {
          Ok(j) => Failure(j)
          Err(issue) =>
            Defect(wire_encode_defect(rpc_tag, issue, wire_failure_path))
        }
      FailureWithCleanup(err, cleanup) =>
        match error_s.encode_result(err) {
          Ok(j) => FailureWithCleanup(j, cleanup)
          Err(issue) =>
            Defect(wire_encode_defect(rpc_tag, issue, wire_failure_path))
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
  priv serialization : RpcSerialization?
}

///|
/// Construct a custom `RpcServerProtocol` with an explicit send callback and
/// incoming frame hook. `serialization` is the wire format whose hole codec
/// `RpcServer::make` applies to payloads, chunks and exits (Effect
/// `Protocol.codecFor`); omit it for JSON holes.
pub fn RpcServerProtocol::make(
  send~ : async (Int32, FromServer) -> Unit noraise,
  end_client? : async (Int32) -> Unit noraise,
  supports_ack~ : Bool = false,
  register_handler? : (async (Int32, FromClient) -> Unit noraise) -> Unit,
  serialization? : RpcSerialization,
) -> RpcServerProtocol {
  let end_fn : async (Int32) -> Unit noraise = match end_client {
    Some(f) => f
    None => _client_id => ()
  }
  let reg_fn = match register_handler {
    Some(f) => f
    None => _ => ()
  }
  {
    supports_ack,
    send,
    end_client: end_fn,
    register_handler: reg_fn,
    serialization,
  }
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
/// One registered in-flight request fiber. `seq` is unique per registration so
/// that a settling fiber only ever unregisters its own entry, even when a later
/// request reuses the same wire request id.
priv struct FlightEntry {
  seq : Int32
  client_id : Int32
  request_id : RequestId
  /// Whether the client expects an `Exit` for this request.
  respond : Bool
  fiber : @Async.Fiber[Unit, Unit]
}

///|
/// Why `RpcServer` rejected a request before dispatching it (Effect
/// `RpcServer.InvalidRequest["reason"]`).
#derive(Eq, @debug.Debug)
pub(all) enum RpcInvalidRequestReason {
  /// No handler is registered for the request's tag.
  UnknownTag
  /// The payload does not decode with the procedure's payload schema.
  InvalidPayload
}

///|
/// A request rejected before dispatch, passed to the server's
/// `on_invalid_request` hook (Effect `RpcServer.InvalidRequest`): the `reason`,
/// the defect `message` sent to the client (or dropped for a notification), the
/// `client_id` and the undecoded `request` envelope.
///
/// Effect also reports `InvalidHeaders` and `InvalidId`; here request ids and
/// headers are validated by the protocol's decoder, which answers a malformed
/// frame with a connection-level defect before it reaches the server.
#derive(Eq, @debug.Debug)
pub(all) struct RpcInvalidRequest {
  reason : RpcInvalidRequestReason
  message : String
  client_id : Int32
  request : RpcRequestEnvelope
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
  priv on_invalid_request : (async (RpcInvalidRequest) -> Unit noraise)?
  /// Extra attributes of every request span (Effect `spanAttributes`).
  span_attributes : Array[(String, String)]
  base_context : @Layer.Context
  priv on_from_server : async (Int32, FromServer) -> Unit noraise
  priv on_client_end : async (Int32) -> Unit noraise
  priv in_flight : Map[String, FlightEntry]
  priv next_flight_seq : Ref[Int32]
  priv client_flights : Map[Int32, Array[String]]
  priv ack_waiters : Map[String, @Async.Deferred[Unit, Unit]]
  priv ended_clients : Map[Int32, Int32]
  priv client_streams : Map[String, @async.Queue[ClientStreamFrame]]
  priv holes : RpcServerHoles?
}

///|
/// Create an in-memory `RpcServer` communicating directly via `FromClient` and
/// `FromServer` messages without wire serialization (Effect `RpcServer.makeNoSerialization`).
/// `on_invalid_request` is as in `RpcServer::make`; `span_attributes` are added to
/// every request span (Effect `spanAttributes`). `serialization`, when its
/// holes are binary (`RpcSerialization::schema_binary`), makes the server
/// decode request payloads and encode chunks and exits with it (Effect
/// `codecFor`).
pub fn RpcServer::make_no_serialization(
  group : RpcGroup,
  handlers : RpcHandlers,
  on_from_server~ : async (Int32, FromServer) -> Unit noraise,
  on_client_end? : async (Int32) -> Unit noraise,
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
  supports_ack~ : Bool = false,
  context~ : @Layer.Context = @Layer.Context::empty(),
  serialization? : RpcSerialization,
) -> RpcServer {
  let end_fn : async (Int32) -> Unit noraise = match on_client_end {
    Some(f) => f
    None => _cid => ()
  }
  let holes : RpcServerHoles? = match serialization.bind(s => s.hole_codec()) {
    Some(codec) => Some({ codec, routes: Map([]), })
    None => None
  }
  let (on_from_server, end_fn) = match holes {
    Some(h) =>
      (
        h.wrap_send(on_from_server),
        async fn(cid : Int32) noraise {
          h.forget_client(cid)
          end_fn(cid)
        },
      )
    None => (on_from_server, end_fn)
  }
  {
    group,
    handlers,
    tracer,
    span_prefix,
    disable_tracing,
    disable_fatal_defects,
    supports_ack,
    on_invalid_request,
    span_attributes: span_attributes.to_owned(),
    base_context: context,
    on_from_server,
    on_client_end: end_fn,
    in_flight: Map([]),
    next_flight_seq: { val: 0, },
    client_flights: Map([]),
    ack_waiters: Map([]),
    ended_clients: Map([]),
    client_streams: Map([]),
    holes,
  }
}

///|
/// Create an `RpcServer` wired to an `RpcServerProtocol` (Effect `RpcServer.make`).
///
/// `on_invalid_request` observes requests rejected before dispatch (an unknown
/// tag or a payload that does not decode; see `RpcInvalidRequest`): they never
/// reach middleware or handlers. It runs before the rejection is sent (or the
/// notification dropped) and delays the following messages of that delivery.
pub fn RpcServer::make(
  group : RpcGroup,
  handlers : RpcHandlers,
  protocol : RpcServerProtocol,
  tg : @async.TaskGroup,
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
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
    on_invalid_request?,
    span_attributes~,
    supports_ack=protocol.supports_ack,
    context~,
    serialization?=protocol.serialization,
  )
  (protocol.register_handler)((client_id, msg) => {
    server.write(tg, client_id, msg)
  })
  server
}

///|
/// Reject `env` before dispatch: run the `on_invalid_request` hook, then answer
/// the request with a defect `Exit` (a notification is dropped). Neither the
/// middleware nor the handler runs.
async fn RpcServer::reject_request(
  self : RpcServer,
  client_id : Int32,
  env : RpcRequestEnvelope,
  reason : RpcInvalidRequestReason,
  message : String,
) -> Unit noraise {
  if self.on_invalid_request is Some(hook) {
    hook({ reason, message, client_id, request: env, })
  }
  if !env.is_notification {
    (self.on_from_server)(
      client_id,
      RpcMessage::response_exit_die(env.id, Json::string(message)),
    )
  }
}

///|
/// Return the number of currently active in-flight RPC fibers on this server.
pub fn RpcServer::in_flight_count(self : RpcServer) -> Int32 {
  self.in_flight.length()
}

///|
/// Wait until all currently in-flight server fibers have settled and unregistered.
/// Returns early (without waiting further) when the calling fiber is cancelled.
pub async fn RpcServer::await_idle(self : RpcServer) -> Unit noraise {
  while self.in_flight.length() > 0 {
    if @async.is_being_cancelled() {
      return
    }
    let mut next : (String, FlightEntry)? = None
    for key, entry in self.in_flight {
      next = Some((key, entry))
      break
    }
    match next {
      Some((key, entry)) => {
        ignore(entry.fiber.join())
        if @async.is_being_cancelled() {
          return
        }
        // A fiber cancelled before it started never runs its own cleanup, so
        // drop its registration here to guarantee progress.
        if entry.fiber.is_done() {
          self.settle_flight(key, entry)
        }
      }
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
        if self.in_flight.get(k) is Some(entry) {
          entry.fiber.interrupt_fork()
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
        if self.in_flight.get(k) is Some(entry) {
          ignore(entry.fiber.interrupt_as(RpcSchema::client_abort_reason()))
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
  seq : Int32,
  env : RpcRequestEnvelope,
  fiber : @Async.Fiber[Unit, Unit],
) -> Unit {
  self.in_flight[key] = {
    seq,
    client_id,
    request_id: env.id,
    respond: !env.is_notification && !env.discard,
    fiber,
  }
  match self.client_flights.get(client_id) {
    Some(arr) => arr.push(key)
    None => self.client_flights[client_id] = [key]
  }
}

///|
fn RpcServer::alloc_flight_seq(self : RpcServer) -> Int32 {
  let seq = self.next_flight_seq.val
  self.next_flight_seq.val = seq + 1
  seq
}

///|
/// Called once `entry.fiber` has settled. A fiber interrupted before it ever
/// started never ran its own cleanup (unregistering and sending its `Exit`), so
/// do both here; for fibers that did run this is a no-op.
async fn RpcServer::settle_flight(
  self : RpcServer,
  key : String,
  entry : FlightEntry,
) -> Unit noraise {
  guard self.in_flight.get(key) is Some(current) && current.seq == entry.seq else {
    return
  }
  self.unregister_flight(entry.client_id, key, entry.seq)
  if entry.respond {
    @async.protect_from_cancel(() => {
      (self.on_from_server)(
        entry.client_id,
        Exit(request_id=entry.request_id, exit=Failure([Interrupt(None)])),
      )
    }) catch {
      _ => ()
    }
  }
}

///|
/// Drop the registration created for flight `seq`. Entries registered later
/// under the same key (duplicate request id) are left untouched.
fn RpcServer::unregister_flight(
  self : RpcServer,
  client_id : Int32,
  key : String,
  seq : Int32,
) -> Unit {
  if self.in_flight.get(key) is Some(entry) && entry.seq == seq {
    self.in_flight.remove(key)
    self.ack_waiters.remove(key)
    if self.client_streams.get(key) is Some(q) {
      self.client_streams.remove(key)
      q.close()
    }
  }
  if self.client_flights.get(client_id) is Some(arr) {
    let kept : Array[String] = []
    let mut dropped = false
    for k in arr {
      if !dropped && k == key {
        dropped = true
      } else {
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
      all.push(
        RpcMiddleware::tracer(
          tr,
          span_prefix=self.span_prefix,
          span_attributes=self.span_attributes,
        ),
      )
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
    Unexpected(json) => {
      let tag = match json {
        Object(o) =>
          match o.get("_tag") {
            Some(String(t)) => t
            Some(other) => other.stringify()
            None => "undefined"
          }
        _ => "undefined"
      }
      (self.on_from_server)(
        client_id,
        Defect(Json::string("Unknown request tag: \{tag}")),
      )
    }
    Eof => {
      // Requests arriving while the client's in-flight calls drain are
      // rejected. The mark is dropped once this `Eof` is fully handled (or
      // cancelled), like Effect's `clients.delete`, so a long-lived server does
      // not retain one entry per connection forever.
      self.ended_clients[client_id] = self.ended_clients
        .get(client_id)
        .unwrap_or(0) +
        1
      defer (match self.ended_clients.get(client_id) {
        Some(n) if n > 1 => self.ended_clients[client_id] = n - 1
        _ => self.ended_clients.remove(client_id)
      })
      while self.client_flights.get(client_id) is Some(keys) &&
            keys.length() > 0 {
        if @async.is_being_cancelled() {
          return
        }
        let key = keys[0]
        match self.in_flight.get(key) {
          Some(entry) => {
            ignore(entry.fiber.join())
            if @async.is_being_cancelled() {
              return
            }
            // Guarantee progress for fibers cancelled before they started
            // (their own cleanup never ran).
            if entry.fiber.is_done() {
              self.settle_flight(key, entry)
            }
          }
          None => keys.remove(0) |> ignore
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
        q.put(ClientFrameChunks(values)) catch {
          _ => ()
        }
      }
    }
    ClientEnd(request_id~) => {
      let key = flight_key(client_id, request_id)
      if self.client_streams.get(key) is Some(q) {
        self.client_streams.remove(key)
        q.put(ClientFrameEnd) catch {
          _ => ()
        }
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
      if self.in_flight.get(key) is Some(entry) {
        entry.fiber.interrupt_fork()
        // If the fiber had not started yet it settles without running its
        // cleanup; settle it in the background so the registration (and the
        // client's `Exit`) is not lost.
        ignore(
          tg.spawn(allow_failure=true, async fn() {
            ignore(entry.fiber.join())
            self.settle_flight(key, entry)
          }),
        )
      }
    }
    Request(wire_env) => {
      let env = match self.holes {
        None => wire_env
        Some(h) => {
          let def = self.group.get(wire_env.tag)
          if !wire_env.is_notification {
            h.routes[flight_key(client_id, wire_env.id)] = h.codec.route(
              def,
              wire_env.discard,
            )
          }
          match def {
            None => wire_env
            Some(def) =>
              {
                ..wire_env,
                payload: h.codec.decode_payload(def, wire_env.payload),
              } catch {
                err =>
                  return self.reject_request(
                    client_id,
                    wire_env,
                    InvalidPayload,
                    err.message(),
                  )
              }
          }
        }
      }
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
      let seq = self.alloc_flight_seq()
      // Notifications all decode with the same placeholder id, so give each
      // one a private key that can never collide with a real request id.
      let key = if env.is_notification {
        "\{client_id}:~notification:\{seq}"
      } else {
        flight_key(client_id, env.id)
      }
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
          self.reject_request(
            client_id,
            env,
            UnknownTag,
            "\{unknown_procedure_prefix}\{env.tag}",
          )
        Some(Unary(prepare, _fork, uninterruptible, handler_mws, defect_schema)) => {
          let handler_fn = match prepare(env.payload) {
            Ok(run) => run
            Err(message) =>
              return self.reject_request(
                client_id,
                env,
                InvalidPayload,
                message,
              )
          }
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
          ] noraise = c => handler_fn(c)
          let mut i = mws.length() - 1
          while i >= 0 {
            let mw = mws[i]
            let next = pipeline
            pipeline = c => mw.apply_unary(c, next)
            i -= 1
          }
          let fiber = @Async.Fiber::fork(tg, async fn() {
            defer self.unregister_flight(client_id, key, seq)
            let out = if uninterruptible {
              @async.protect_from_cancel(() => {
                run_guarded_outcome("RpcServer::unary(\{env.tag})", () => {
                  pipeline(ctx)
                })
              }) catch {
                _ => Interrupted(UserRequested("unreachable"))
              }
            } else {
              run_guarded_outcome("RpcServer::unary(\{env.tag})", () => {
                pipeline(ctx)
              })
            }
            if !env.is_notification && !env.discard {
              let msg : FromServer = match
                self.fatal_defect(out.to_cause(), defect_schema) {
                Some(defect) => Defect(defect)
                None =>
                  Exit(
                    request_id=env.id,
                    exit=exit_encoded_from_outcome_with_defect(
                      out, defect_schema,
                    ),
                  )
              }
              @async.protect_from_cancel(() => {
                (self.on_from_server)(client_id, msg)
              }) catch {
                _ => ()
              }
            }
            @Concurrent.Exit::succeed(())
          })
          self.register_flight(client_id, key, seq, env, fiber)
        }
        Some(Streaming(prepare, uninterruptible, handler_mws, defect_schema)) => {
          let handler_fn = match prepare(env.payload) {
            Ok(run) => run
            Err(message) =>
              return self.reject_request(
                client_id,
                env,
                InvalidPayload,
                message,
              )
          }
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
          ] = async fn(c) { handler_fn(c) }
          let mut i = mws.length() - 1
          while i >= 0 {
            let mw = mws[i]
            let next = pipeline
            pipeline = async fn(c) { mw.apply_stream(c, next) }
            i -= 1
          }
          let fiber = @Async.Fiber::fork(tg, async fn() {
            defer self.unregister_flight(client_id, key, seq)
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
              let fatal = match halt_cause.val {
                Some(cause) => self.fatal_defect(cause, defect_schema)
                None => self.fatal_defect(out.to_cause(), defect_schema)
              }
              let msg : FromServer = match fatal {
                Some(defect) => Defect(defect)
                None => Exit(request_id=env.id, exit=exit_enc)
              }
              @async.protect_from_cancel(() => {
                (self.on_from_server)(client_id, msg)
              }) catch {
                _ => ()
              }
            }
            @Concurrent.Exit::succeed(())
          })
          self.register_flight(client_id, key, seq, env, fiber)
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
            kind=Blocking(CLIENT_STREAM_INPUT_QUEUE_FRAMES),
          )
          self.client_streams[key] = input_q
          let input_stream : @Stream.Stream[Json, RpcClientError] = @Stream.Stream::from_pull(fn(
              scope,
              _tg,
            ) {
              ignore(
                scope.add_finalizer("RpcServer::client_stream_input", _ => {
                  self.client_streams.remove(key)
                  input_q.close()
                  Ok(())
                }),
              )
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
            defer self.unregister_flight(client_id, key, seq)
            let out = if uninterruptible {
              @async.protect_from_cancel(() => {
                run_guarded_outcome("RpcServer::client_stream(\{env.tag})", () => {
                  pipeline(ctx)
                })
              }) catch {
                _ => Interrupted(UserRequested("unreachable"))
              }
            } else {
              run_guarded_outcome("RpcServer::client_stream(\{env.tag})", () => {
                pipeline(ctx)
              })
            }
            if !env.is_notification && !env.discard {
              let msg : FromServer = match
                self.fatal_defect(out.to_cause(), defect_schema) {
                Some(defect) => Defect(defect)
                None =>
                  Exit(
                    request_id=env.id,
                    exit=exit_encoded_from_outcome_with_defect(
                      out, defect_schema,
                    ),
                  )
              }
              @async.protect_from_cancel(() => {
                (self.on_from_server)(client_id, msg)
              }) catch {
                _ => ()
              }
            }
            @Concurrent.Exit::succeed(())
          })
          self.register_flight(client_id, key, seq, env, fiber)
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
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> @Http.HttpApp {
  let next_client_id : Ref[Int32] = { val: 1, }
  async fn(request : @Http.HttpServerRequest) {
    let client_id = next_client_id.val
    next_client_id.val = client_id + 1
    // JSON-RPC answers each malformed message in a payload with its own
    // `Invalid Request` error (JSON-RPC 2.0 §6) instead of rejecting the whole
    // body; other formats keep failing the request as a unit.
    let decode_errors : Array[RpcSerializationError] = []
    let parser = if serialization.is_json_rpc_format {
      serialization.make_parser(on_decode_error=err => decode_errors.push(err))
    } else {
      serialization.make_parser()
    }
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
    let error_frames : Array[FromServer] = []
    for err in decode_errors {
      error_frames.push(
        RpcMessage::response_defect(Json::string(err.message())),
      )
    }
    if incoming.length() == 0 {
      let body = parser.encode_from_server_batch(error_frames).unwrap_or("")
      return Success(
        @Http.HttpServerResponse::text(
          body,
          status=200,
          content_type=serialization.content_type,
        ),
      )
    }
    let enriched : Array[FromClient] = []
    for msg in incoming {
      match msg {
        Request(env) => {
          // Combine HTTP headers and envelope headers with Headers::from_input so duplicate names join with ", ".
          let combined = request.headers.to_array()
          for pair in env.headers {
            combined.push(pair)
          }
          let merged = @Http.Headers::from_input(combined)
          enriched.push(Request({ ..env, headers: merged.to_array(), }))
        }
        other => enriched.push(other)
      }
    }
    if !serialization.includes_framing {
      let collected : Array[FromServer] = error_frames.copy()
      let server = RpcServer::make_no_serialization(
        group,
        handlers,
        on_from_server=(_cid, resp) => collected.push(resp),
        tracer?,
        span_prefix~,
        disable_tracing~,
        disable_fatal_defects~,
        on_invalid_request?,
        span_attributes~,
        supports_ack=false,
        context~,
        serialization~,
      )
      let res = @async.handle_cancellation(() => {
        @async.with_task_group(tg => {
          defer (@async.protect_from_cancel(() => server.disconnect(client_id)) catch {
            _ => ()
          })
          for msg in enriched {
            server.write(tg, client_id, msg)
            @async.pause()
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
          on_invalid_request?,
          span_attributes~,
          supports_ack=false,
          context~,
          serialization~,
        )
        server_ref.val = Some(server)
        for frame in error_frames {
          if parser.encode_from_server_bytes(frame) is Some(bytes) {
            ignore(emitter.emit(bytes))
          }
        }
        let _ = @async.handle_cancellation(() => {
          @async.with_task_group(tg => {
            defer (@async.protect_from_cancel(() => server.disconnect(client_id)) catch {
              _ => ()
            })
            for msg in enriched {
              server.write(tg, client_id, msg)
              @async.pause()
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
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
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
    on_invalid_request?,
    span_attributes~,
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
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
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
    on_invalid_request?,
    span_attributes~,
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
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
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
    on_invalid_request?,
    span_attributes~,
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
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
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
      on_invalid_request?,
      span_attributes~,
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
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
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
      on_invalid_request?,
      span_attributes~,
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
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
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
    on_invalid_request?,
    span_attributes~,
  )
}

///|
fn encode_server_wire_frame(
  serialization : RpcSerialization,
  parser : RpcParser,
  msg : FromServer,
  message_framed~ : Bool,
) -> Bytes? {
  if serialization.includes_framing {
    parser.encode_from_server_bytes(msg)
  } else if message_framed {
    parser.encode_from_server(msg).map(s => @utf8.encode(s))
  } else {
    parser.encode_from_server(msg).map(s => @utf8.encode(s + "\n"))
  }
}

///|
fn make_client_frame_decoder(
  serialization : RpcSerialization,
  parser : RpcParser,
  message_framed~ : Bool,
) -> (Bytes) -> Array[FromClient] raise RpcSerializationError {
  // Unframed formats are newline-framed on sockets; the splitter keeps the
  // partial line between reads in linear time and bounds it (16 MiB).
  let unframed_lines = LineSplitter::new(default_max_buffer_size)
  fn(chunk : Bytes) -> Array[FromClient] raise RpcSerializationError {
    if serialization.includes_framing {
      return parser.decode_from_client_bytes(chunk)
    }
    if message_framed {
      // One transport message is one whole payload (Effect decodes each
      // socket frame on its own).
      return parser.decode_from_client(@utf8.decode_lossy(chunk[:]))
    }
    let text = parser.decode_utf8_incremental(chunk)
    if text.length() == 0 {
      return []
    }
    let out : Array[FromClient] = []
    for line in unframed_lines.push(text) {
      for msg in parser.decode_from_client(line) {
        out.push(msg)
      }
    }
    out
  }
}

///|
/// Frames queued per socket client before `send` waits for the writer.
const SOCKET_WRITE_QUEUE_FRAMES : Int32 = 64

///|
const CLIENT_STREAM_INPUT_QUEUE_FRAMES : Int32 = 256

///|
priv struct SocketClientConn {
  socket : @Net.Socket
  parser : RpcParser
  /// Encoded frames waiting for the writer task; `None` ends the client.
  out : @async.Queue[Bytes?]
  mut closed : Bool
  /// Request ids received on this connection that have not seen their `Exit`
  /// yet; interrupted when the connection drops.
  pending : Map[RequestId, Bool]
}

///|
/// The transport-independent half of the socket server protocols: one
/// `on_socket` per accepted connection (raw TCP or WebSocket) sharing the
/// client table and the handler registered by `RpcServer::make`
/// (Effect's internal `makeSocketProtocol`).
priv struct SocketProtocolCore {
  protocol : RpcServerProtocol
  /// Wait for the server to register its handler; `None` once shut down.
  wait_ready : async () -> (async (Int32, FromClient) -> Unit noraise)?
  /// Serve one connection until it ends; `headers` (the WebSocket upgrade
  /// request's) are merged beneath each request's own headers.
  on_socket : async (@Net.Socket, @Http.Headers?) -> Unit
  /// Stop waiting for a handler and close every open connection.
  shutdown : (String) -> Unit
}

///|
fn write_timeout_millis(write_timeout : @Concurrent.Duration?) -> Int32? {
  match write_timeout {
    None => None
    Some(d) =>
      match d.to_millis() {
        Some(ms) if ms <= 0L => Some(1)
        Some(ms) if ms > 2147483647L => None
        Some(ms) => Some(ms.to_int())
        None => None
      }
  }
}

///|
/// `message_framed`: every transport read is one whole message and every
/// write is sent as one message (WebSocket), so unframed formats (`json`,
/// `json_rpc`) are neither newline-split nor newline-terminated, exactly as
/// Effect's socket protocol treats each socket frame.
fn make_socket_protocol_core(
  serialization : RpcSerialization,
  supports_ack : Bool,
  write_timeout : @Concurrent.Duration?,
  message_framed : Bool,
) -> SocketProtocolCore {
  let write_timeout_ms = write_timeout_millis(write_timeout)
  let clients : Map[Int32, SocketClientConn] = Map([])
  let next_client_id : Ref[Int32] = { val: 1, }
  let handler_ready : @Async.Deferred[
    async (Int32, FromClient) -> Unit noraise,
    Unit,
  ] = @Async.Deferred::new()
  // Frames are queued per client (bounded: a slow reader holds producers
  // back) and written by one writer task per connection, so a handler
  // cancelled while waiting for queue space never leaves half a frame on the
  // wire, and a write stuck on a peer that stopped reading can time out.
  let write_to_socket : async (SocketClientConn, FromServer) -> Unit noraise = (
    conn,
    resp,
  ) => {
    if conn.closed {
      // Yield: a producer that never suspends on its own (an unpaced
      // synchronous stream) would otherwise spin here forever and starve the
      // task that disconnects the client and cancels it.
      @async.pause()
      return
    }
    if encode_server_wire_frame(
        serialization,
        conn.parser,
        resp,
        message_framed~,
      )
      is Some(bytes) {
      conn.out.put(Some(bytes)) catch {
        _ => ()
      }
    }
  }
  // Returns true when the client was evicted (failed or timed-out write).
  let run_writer = async fn(conn : SocketClientConn) -> Bool {
    while true {
      let item = conn.out.get() catch { _ => return false }
      guard item is Some(bytes) else {
        // `end_client`: everything queued before it has been written.
        conn.closed = true
        ignore(conn.socket.end())
        return false
      }
      let wrote = match write_timeout_ms {
        None => Some(conn.socket.write(bytes) is Success(_))
        Some(ms) =>
          @async.with_timeout_opt(ms, () => {
            conn.socket.write(bytes) is Success(_)
          })
      }
      if !(wrote is Some(true)) {
        // The peer is gone or too slow: stop writing and close the socket so
        // the reader ends and the connection's requests get interrupted.
        conn.closed = true
        conn.out.close()
        conn.socket.close()
        return true
      }
    }
    false
  }
  let wait_ready = async fn() -> (async (Int32, FromClient) -> Unit noraise)? {
    match handler_ready.wait() {
      ExitSuccess(h) => Some(h)
      ExitFailure(_) => None
    }
  }
  let on_socket = async fn(socket : @Net.Socket, headers : @Http.Headers?) {
    guard wait_ready() is Some(write_request) else {
      socket.close()
      return
    }
    let client_id = next_client_id.val
    next_client_id.val = client_id + 1
    let decode_errors : Array[RpcSerializationError] = []
    let parser = serialization.make_parser(on_decode_error=err => {
      decode_errors.push(err)
    })
    let decode_chunk = make_client_frame_decoder(
      serialization,
      parser,
      message_framed~,
    )
    let conn : SocketClientConn = {
      socket,
      parser,
      out: @async.Queue(kind=Blocking(SOCKET_WRITE_QUEUE_FRAMES)),
      closed: false,
      pending: Map([]),
    }
    clients[client_id] = conn
    defer {
      conn.closed = true
      conn.out.close()
      clients.remove(client_id)
      socket.close()
    }
    // A dropped connection is a disconnect (Effect `Protocol.disconnects`):
    // interrupt every request still running for it, then end the client.
    let disconnected : Ref[Bool] = { val: false, }
    let disconnect = async fn() noraise {
      if disconnected.val {
        return
      }
      disconnected.val = true
      conn.closed = true
      let ids : Array[RequestId] = []
      for id, _ in conn.pending {
        ids.push(id)
      }
      conn.pending.clear()
      for id in ids {
        write_request(client_id, Interrupt(request_id=id))
      }
      write_request(client_id, Eof)
    }
    @async.with_task_group(ctg => {
      let reader = ctg.spawn(allow_failure=true, async fn() {
        while true {
          match socket.read() {
            Success(None) => {
              disconnect()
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
                let msg = match (msg, headers) {
                  (Request(env), Some(upgrade_headers)) =>
                    // Upgrade headers sit beneath the request's own headers.
                    Request({
                      ..env,
                      headers: upgrade_headers
                      .merge(@Http.Headers::from_input(env.headers))
                      .to_array(),
                    })
                  _ => msg
                }
                if msg is Request(env) && !env.is_notification {
                  conn.pending[env.id] = true
                }
                write_request(client_id, msg)
              }
              if conn.closed {
                disconnect()
                return
              }
            }
            Failure(_)
            | FailureWithCleanup(_, _)
            | Defect(_)
            | Interrupted(_)
            | InterruptedWithCleanup(_, _) => {
              disconnect()
              return
            }
          }
        }
      })
      ctg.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        // Closing the socket does not wake a pending read, so an
        // evicted client is disconnected here and its reader cancelled.
        // Upstream issue: docs/UPSTREAM_ISSUES.md#u1.
        if run_writer(conn) {
          disconnect()
          reader.cancel()
        }
      })
    }) catch {
      _ => ()
    }
  }
  let shutdown = fn(reason : String) {
    ignore(handler_ready.interrupt(UserRequested(reason)))
    for _, conn in clients {
      conn.closed = true
      conn.out.close()
      conn.socket.close()
    }
    clients.clear()
  }
  let protocol = RpcServerProtocol::make(
    supports_ack~,
    send=(client_id, resp) => {
      if clients.get(client_id) is Some(conn) {
        if resp is Exit(request_id~, ..) {
          conn.pending.remove(request_id)
        }
        write_to_socket(conn, resp)
      }
    },
    end_client=client_id => {
      if clients.get(client_id) is Some(conn) && !conn.closed {
        conn.out.put(None) catch {
          _ => ()
        }
      }
    },
    register_handler=h => ignore(handler_ready.succeed(h)),
    serialization~,
  )
  { protocol, wait_ready, on_socket, shutdown, }
}

///|
/// Build a server `RpcServerProtocol` backed by `@Net.SocketServer`, accepting
/// incoming `@Net.Socket` connections in `tg` and routing framed `FromClient` /
/// `FromServer` messages using `serialization` (defaults to
/// `RpcSerialization::ndjson()`, also supporting `schema_binary`, `nd_json_rpc`,
/// and newline-framed `json`/`json_rpc`) (Effect `RpcServer.makeProtocolSocketServer`).
///
/// Responses are written to each client in order; a client that stops reading
/// holds back the handlers producing for it (backpressure). When a single
/// frame cannot be written within `write_timeout` (default 30 s, `None` to
/// wait forever) the client is disconnected and its requests interrupted.
/// Incoming frames are bounded by the serialization's buffer limit (16 MiB by
/// default, see `RpcSerialization::make_ndjson` / `schema_binary`).
pub fn RpcServer::make_protocol_socket_server(
  socket_server~ : @Net.SocketServer,
  tg~ : @async.TaskGroup,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
  write_timeout~ : @Concurrent.Duration? = Some(
    @Concurrent.Duration::seconds(30L),
  ),
) -> RpcServerProtocol {
  let core = make_socket_protocol_core(
    serialization, supports_ack, write_timeout, false,
  )
  let run_scope = match scope {
    Some(sc) => sc
    None => @Async.AsyncScope::new()
  }
  let accept_task = tg.spawn(no_wait=true, allow_failure=true, async fn() {
    if (core.wait_ready)() is None {
      return
    }
    ignore(
      socket_server.run(
        async fn(socket, _conn_scope) { (core.on_socket)(socket, None) },
        run_scope,
      ),
    )
  })
  if scope is Some(sc) {
    ignore(
      sc.add_finalizer("RpcServer::make_protocol_socket_server", _ => {
        (core.shutdown)("RpcServer socket server scope closed")
        accept_task.cancel()
        socket_server.close()
        Ok(())
      }),
    )
  }
  core.protocol
}

///|
/// Adapt a WebSocket connection to the `@Net.Socket` the socket protocols
/// use: text serializations travel as text messages (what Effect's
/// `Socket.fromWebSocket` writes for strings), binary ones as binary messages.
fn websocket_rpc_socket(
  conn : @Net.WebSocketConn,
  serialization : RpcSerialization,
) -> @Net.Socket {
  let base = conn.to_socket()
  if serialization.is_binary() {
    return base
  }
  @Net.Socket::make(
    read=() => base.read(),
    write=chunk => conn.send_text(@utf8.decode_lossy(chunk[:])),
    end=() => base.end(),
    close=() => base.close(),
    is_closed=() => base.is_closed(),
  )
}

///|
/// Create a WebSocket server `RpcServerProtocol` paired with the HTTP handler
/// that upgrades a request with `HttpServerRequest::upgrade` and serves the
/// connection until it closes (Effect
/// `RpcServer.makeProtocolWithHttpEffectWebsocket`). Mount the handler as a GET
/// route (or call it from your own handler) and pass the protocol to
/// `RpcServer::make`. A refused or failed upgrade is the handler's failure;
/// after serving the connection it answers with an empty response, which the
/// live server does not send once upgraded.
///
/// Each WebSocket message carries whole messages: unframed formats (`json`,
/// `json_rpc`) send one message per WebSocket message without a trailing
/// newline, framed ones (`ndjson`, `nd_json_rpc`, `schema_binary`) frame as
/// usual. Text formats use text messages. The upgrade request's headers are
/// merged beneath every request's own headers, as in Effect. `write_timeout`
/// and the backpressure rules are those of `make_protocol_socket_server`;
/// closing `scope` closes every connection.
pub fn RpcServer::make_protocol_with_http_effect_websocket(
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
  write_timeout~ : @Concurrent.Duration? = Some(
    @Concurrent.Duration::seconds(30L),
  ),
) -> (
  RpcServerProtocol,
  async (@Http.HttpServerRequest) -> @Concurrent.Outcome[
    @Http.HttpServerResponse,
    @Http.HttpServerError,
  ],
) {
  let core = make_socket_protocol_core(
    serialization, supports_ack, write_timeout, true,
  )
  if scope is Some(sc) {
    ignore(
      sc.add_finalizer("RpcServer::make_protocol_websocket", _ => {
        (core.shutdown)("RpcServer websocket protocol scope closed")
        Ok(())
      }),
    )
  }
  let http_effect = async fn(
    request : @Http.HttpServerRequest,
  ) -> @Concurrent.Outcome[@Http.HttpServerResponse, @Http.HttpServerError] {
    match request.upgrade() {
      Success(conn) => {
        (core.on_socket)(
          websocket_rpc_socket(conn, serialization),
          Some(request.headers),
        ) catch {
          err =>
            return Failure(
              InternalError(
                method_=request.http_method,
                url=request.url,
                description=err.to_string(),
              ),
            )
        }
        Success(@Http.HttpServerResponse::empty())
      }
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  }
  (core.protocol, http_effect)
}

///|
/// Mount a WebSocket RPC endpoint as a GET route at `path` on `router` and
/// return the server `RpcServerProtocol` serving its connections together with
/// the updated router (Effect `RpcServer.makeProtocolWebsocket`; pass the
/// protocol to `RpcServer::make`). Built on
/// `make_protocol_with_http_effect_websocket`, whose notes on framing,
/// headers, `write_timeout` and `scope` apply.
pub fn RpcServer::make_protocol_websocket(
  path~ : String = "/rpc",
  router~ : @Http.HttpRouter = @Http.HttpRouter::empty(),
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
  write_timeout~ : @Concurrent.Duration? = Some(
    @Concurrent.Duration::seconds(30L),
  ),
) -> (RpcServerProtocol, @Http.HttpRouter) {
  let (protocol, http_effect) = RpcServer::make_protocol_with_http_effect_websocket(
    serialization~,
    scope?,
    supports_ack~,
    write_timeout~,
  )
  (protocol, router.get(path, http_effect))
}

///|
/// Layer providing a WebSocket `RpcServerProtocol` and updating
/// `@Http.HttpRouter::tag()` (default: an empty router) with its GET route at
/// `path`; the serialization comes from `serialization` or
/// `RpcSerialization::tag()` (default NDJSON). Connections close with the
/// layer's scope (Effect `RpcServer.layerProtocolWebsocket`).
pub fn[E] RpcServer::layer_protocol_websocket(
  path~ : String = "/rpc",
  serialization? : RpcSerialization,
  supports_ack~ : Bool = true,
  write_timeout~ : @Concurrent.Duration? = Some(
    @Concurrent.Duration::seconds(30L),
  ),
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context((ctx, scope) => {
    let ser = match serialization {
      Some(s) => s
      None =>
        ctx.get(RpcSerialization::tag()).unwrap_or(RpcSerialization::ndjson())
    }
    let base_router = ctx
      .get(@Http.HttpRouter::tag())
      .unwrap_or(@Http.HttpRouter::empty())
    let (protocol, router) = RpcServer::make_protocol_websocket(
      path~,
      router=base_router,
      serialization=ser,
      scope~,
      supports_ack~,
      write_timeout~,
    )
    Success(
      ctx
      .add(RpcServerProtocol::tag(), protocol)
      .add(@Http.HttpRouter::tag(), router),
    )
  })
}

///|
/// Serve `group` with `handlers` over WebSocket and return the HTTP handler
/// upgrading each request (Effect `RpcServer.toHttpEffectWebsocket`): an
/// `RpcServer::make` runs in `tg` on the protocol of
/// `make_protocol_with_http_effect_websocket`. Mount the handler as a GET
/// route.
pub fn RpcServer::to_http_effect_websocket(
  group : RpcGroup,
  handlers : RpcHandlers,
  tg : @async.TaskGroup,
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  scope? : @Async.AsyncScope,
  supports_ack~ : Bool = true,
  write_timeout~ : @Concurrent.Duration? = Some(
    @Concurrent.Duration::seconds(30L),
  ),
  tracer? : @Observe.Tracer,
  span_prefix~ : String = "RpcServer",
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise,
  span_attributes~ : ArrayView[(String, String)] = [],
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> async (@Http.HttpServerRequest) -> @Concurrent.Outcome[
  @Http.HttpServerResponse,
  @Http.HttpServerError,
] {
  let (protocol, http_effect) = RpcServer::make_protocol_with_http_effect_websocket(
    serialization~,
    scope?,
    supports_ack~,
    write_timeout~,
  )
  ignore(
    RpcServer::make(
      group,
      handlers,
      protocol,
      tg,
      tracer?,
      span_prefix~,
      disable_tracing~,
      disable_fatal_defects~,
      on_invalid_request?,
      span_attributes~,
      context~,
    ),
  )
  http_effect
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
  let out_q : @async.Queue[Bytes?] = @async.Queue(
    kind=Blocking(SOCKET_WRITE_QUEUE_FRAMES),
  )
  let stdout_done : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let stdout_ended : Ref[Bool] = { val: false, }
  let decode_errors : Array[RpcSerializationError] = []
  let parser = serialization.make_parser(on_decode_error=err => {
    decode_errors.push(err)
  })
  let decode_chunk = make_client_frame_decoder(
    serialization,
    parser,
    message_framed=false,
  )
  let write_msg = async fn(resp : FromServer) noraise {
    if stdout_ended.val {
      return
    }
    if encode_server_wire_frame(
        serialization,
        parser,
        resp,
        message_framed=false,
      )
      is Some(bytes) {
      out_q.put(Some(bytes)) catch {
        _ => ()
      }
    }
  }
  let end_stdout = async fn() noraise {
    if !stdout_ended.val {
      stdout_ended.val = true
      out_q.put(None) catch {
        _ => ()
      }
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
    defer {
      stdout_ended.val = true
      out_q.close()
      ignore(stdout_done.succeed(()))
    }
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
        stdout_ended.val = true
        out_q.close()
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
    serialization~,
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
