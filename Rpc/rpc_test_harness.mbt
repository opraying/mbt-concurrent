/// - **Overlay**: raii-async — In-memory duplex and HTTP test harnesses connecting RpcClient directly to RpcServer.

///|
/// In-memory test harness connecting `RpcClient` directly to `RpcServer`
/// without opening network sockets (Effect `RpcTest`).
pub(all) struct RpcTest {}

///|
/// Create an in-memory duplex `RpcClient` backed directly by `RpcServer`
/// handlers using the no-serialization path, with full `Ack`, `Interrupt`,
/// middleware, header, and trace context propagation (Effect `RpcTest.makeClient`).
///
/// `span_prefix`, when given, names the spans of both the client and the server
/// (`<prefix>.<tag>`; by default `RpcClient` and `RpcServer`), and
/// `span_attributes` are added to both (Effect `spanPrefix` / `spanAttributes`).
pub fn RpcTest::make_client(
  group : RpcGroup,
  handlers : RpcHandlers,
  tg : @async.TaskGroup,
  headers~ : @Http.Headers = @Http.Headers::empty(),
  middlewares? : ArrayView[RpcMiddlewareClient],
  tracer? : @Observe.Tracer,
  server_tracer? : @Observe.Tracer,
  parent_span? : @Observe.Span,
  supports_ack~ : Bool = true,
  disable_tracing~ : Bool = false,
  disable_fatal_defects~ : Bool = false,
  span_prefix? : String,
  span_attributes~ : ArrayView[(String, String)] = [],
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> RpcClient {
  let deliver_ref : Ref[(FromServer) -> Unit] = { val: _ => (), }
  let server = RpcServer::make_no_serialization(
    group,
    handlers,
    on_from_server=(_cid, resp) => (deliver_ref.val)(resp),
    tracer?=server_tracer,
    span_prefix=span_prefix.unwrap_or("RpcServer"),
    span_attributes~,
    disable_tracing~,
    disable_fatal_defects~,
    supports_ack~,
    context~,
  )
  let (client, write_from_server) = RpcClient::make_no_serialization(
    on_from_client=msg => server.write(tg, 0, msg),
    supports_ack~,
    headers~,
    middlewares?,
    tracer?,
    parent_span?,
    span_prefix=span_prefix.unwrap_or("RpcClient"),
    span_attributes~,
    disable_tracing~,
  )
  deliver_ref.val = write_from_server
  client
}

///|
/// Create an in-process HTTP-backed `RpcClient` routed through `RpcServer::to_http_router`
/// and `@Http.HttpRouter::to_client()`, exercising full wire serialization
/// (JSON, NDJSON, or JSON-RPC) without opening a network socket. `span_prefix` and
/// `span_attributes` are as in `RpcTest::make_client`.
pub fn RpcTest::make_http_client(
  group : RpcGroup,
  handlers : RpcHandlers,
  path~ : String = "/rpc",
  serialization~ : RpcSerialization = RpcSerialization::ndjson(),
  headers~ : @Http.Headers = @Http.Headers::empty(),
  middlewares? : ArrayView[RpcMiddlewareClient],
  tracer? : @Observe.Tracer,
  server_tracer? : @Observe.Tracer,
  parent_span? : @Observe.Span,
  batch_window_ms~ : Int32 = 0,
  batch_max_size~ : Int32 = 32,
  disable_tracing~ : Bool = false,
  span_prefix? : String,
  span_attributes~ : ArrayView[(String, String)] = [],
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> RpcClient {
  let router = RpcServer::to_http_router(
    group,
    handlers,
    path~,
    serialization~,
    tracer?=server_tracer,
    span_prefix=span_prefix.unwrap_or("RpcServer"),
    span_attributes~,
    disable_tracing~,
    context~,
  )
  let http_client = router.to_client()
  let protocol = RpcClient::make_protocol_http(
    url="http://localhost\{path}",
    http_client~,
    serialization~,
    batch_window_ms~,
    batch_max_size~,
  )
  RpcClient::make(
    protocol,
    headers~,
    middlewares?,
    tracer?,
    parent_span?,
    span_prefix=span_prefix.unwrap_or("RpcClient"),
    span_attributes~,
    disable_tracing~,
  )
}
