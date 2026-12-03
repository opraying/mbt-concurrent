///|
async test "Rpc 4.2.0: RpcServer on_invalid_request reports UnknownTag and InvalidPayload before middleware" {
  let echo = @Rpc.Rpc::make(
    "echo",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let mw_called = Ref(0)
  let mw = @Rpc.RpcMiddleware::make(name="spy", wrap=(ctx, next) => {
    mw_called.val += 1
    next(ctx)
  })
  let group = @Rpc.RpcGroup::empty().add(echo).middleware(mw)
  let handlers = @Rpc.RpcHandlers::empty().handle(echo, (n, _ctx) => {
    Success(n + 1)
  })
  let observed : Array[(@Rpc.InvalidRequestReason, Int32, String)] = []
  let responses : Array[@Rpc.FromServer] = []
  let server = @Rpc.RpcServer::make_no_serialization(
    group,
    handlers,
    on_from_server=(_cid, msg) => responses.push(msg),
    on_invalid_request=inv => {
      observed.push((inv.reason, inv.client_id, inv.request.tag))
    },
  )
  @async.with_task_group(tg => {
    // 1. Unknown tag
    server.write(
      tg,
      7,
      @Rpc.FromClient::Request({
        id: @Rpc.RequestId::from_int64(1L),
        tag: "missing",
        payload: Json::null(),
        headers: [],
        trace_id: None,
        span_id: None,
        sampled: None,
        discard: false,
        is_notification: false,
      }),
    )
    // 2. Invalid payload (string instead of int)
    server.write(
      tg,
      7,
      @Rpc.FromClient::Request({
        id: @Rpc.RequestId::from_int64(2L),
        tag: "echo",
        payload: Json::string("not-an-int"),
        headers: [],
        trace_id: None,
        span_id: None,
        sampled: None,
        discard: false,
        is_notification: false,
      }),
    )
    server.await_idle()
  })
  assert_eq(mw_called.val, 0)
  assert_eq(observed, [(UnknownTag, 7, "missing"), (InvalidPayload, 7, "echo")])
  assert_eq(responses.length(), 2)
}

///|
async test "Rpc 4.2.0: RpcTest::make_client propagates span_prefix and span_attributes to client and server" {
  let ping = @Rpc.Rpc::make(
    "ping",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(ping)
  let handlers = @Rpc.RpcHandlers::empty().handle(ping, (s, _ctx) => {
    Success("pong:" + s)
  })
  let client_tracer = @Observe.Tracer::new()
  let server_tracer = @Observe.Tracer::new()
  let mut reply : @Concurrent.Outcome[String, @Rpc.RpcCallError[String]]? = None
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(
      group,
      handlers,
      tg,
      tracer=client_tracer,
      server_tracer~,
      span_prefix="CustomRpc",
      span_attributes=[("service.env", "test")],
    )
    reply = Some(client.call(ping, "hi"))
  })
  assert_eq(reply, Some(Success("pong:hi")))
  let c_spans = client_tracer.completed_spans()
  let s_spans = server_tracer.completed_spans()
  assert_eq(c_spans.length(), 1)
  assert_eq(s_spans.length(), 1)
  assert_eq(c_spans[0].name, "CustomRpc.ping")
  assert_eq(s_spans[0].name, "CustomRpc.ping")
  assert_true(c_spans[0].attributes.contains(("service.env", "test")))
  assert_true(s_spans[0].attributes.contains(("service.env", "test")))
}

///|
suberror BoomMiddlewareError {
  BoomMiddlewareError(String)
}

///|
async test "Rpc 4.2.0: middleware throw in streaming RPC is isolated from sibling in-flight request (e307b4b8)" {
  let slow = @Rpc.Rpc::make(
    "slow",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let bad_stream = @Rpc.Rpc::make_stream(
    "badStream",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let release : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let throwing_mw = @Rpc.RpcMiddleware::make(
    name="throws",
    wrap=(ctx, next) => next(ctx),
    wrap_stream=(_ctx, _next) => raise BoomMiddlewareError("boom middleware"),
  )
  let group = @Rpc.RpcGroup::empty()
    .add(slow)
    .add(bad_stream.middleware(throwing_mw))
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(slow, (_u, _ctx) => {
      ignore(started.succeed(()))
      ignore(release.wait())
      Success("served")
    })
    .handle_stream(bad_stream, (_u, _ctx) => @Stream.Stream::succeed("never"))
  let responses : Array[@Rpc.FromServer] = []
  let server = @Rpc.RpcServer::make_no_serialization(
    group,
    handlers,
    disable_fatal_defects=true,
    on_from_server=(_cid, msg) => responses.push(msg),
  )
  @async.with_task_group(tg => {
    server.write(
      tg,
      1,
      @Rpc.FromClient::Request({
        id: @Rpc.RequestId::from_int64(1L),
        tag: "slow",
        payload: Json::null(),
        headers: [],
        trace_id: None,
        span_id: None,
        sampled: None,
        discard: false,
        is_notification: false,
      }),
    )
    ignore(started.wait())
    server.write(
      tg,
      1,
      @Rpc.FromClient::Request({
        id: @Rpc.RequestId::from_int64(2L),
        tag: "badStream",
        payload: Json::null(),
        headers: [],
        trace_id: None,
        span_id: None,
        sampled: None,
        discard: false,
        is_notification: false,
      }),
    )
    while responses.length() < 1 {
      @async.pause()
    }
    ignore(release.succeed(()))
    server.await_idle()
  })
  assert_eq(responses.length(), 2)
  assert_true(responses[0] is Exit(request_id=Numeric(2L), exit=Failure(_)))
  assert_true(
    responses[1] is Exit(request_id=Numeric(1L), exit=Success(String("served"))),
  )
}
