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
