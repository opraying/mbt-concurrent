///|
fn w5_request(
  id : Int64,
  tag : String,
  payload : Json,
  is_notification~ : Bool = false,
) -> @Rpc.FromClient {
  Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_int64(id),
      tag~,
      payload~,
      is_notification~,
    ),
  )
}

///|
async test "RpcServer on_invalid_request sees unknown tags and invalid payloads before middleware" {
  let get = @Rpc.Rpc::make(
    "Get",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let middleware_runs : Ref[Int32] = { val: 0, }
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(get, (s, _ctx) => Success(s.length()))
    .middleware(
      @Rpc.RpcMiddleware::make(name="count", wrap=(ctx, next) => {
        middleware_runs.val += 1
        next(ctx)
      }),
    )
  let invalid : Array[@Rpc.RpcInvalidRequest] = []
  let sent : Array[@Rpc.FromServer] = []
  let order : Array[Int32] = []
  @async.with_task_group(tg => {
    let server = @Rpc.RpcServer::make_no_serialization(
      @Rpc.RpcGroup::empty(),
      handlers,
      on_from_server=(_cid, msg) => sent.push(msg),
      on_invalid_request=req => {
        // runs before the rejection is sent
        order.push(sent.length())
        invalid.push(req)
      },
    )
    server.write(tg, 7, w5_request(1L, "Missing", Json::null()))
    server.write(tg, 7, w5_request(2L, "Get", Json::number(3.0)))
    server.write(
      tg,
      7,
      w5_request(3L, "Get", Json::number(3.0), is_notification=true),
    )
    server.write(tg, 7, w5_request(4L, "Get", Json::string("abc")))
    server.await_idle()
  })
  assert_eq(invalid.map(i => (i.reason, i.client_id, i.request.tag)), [
    (UnknownTag, 7, "Missing"),
    (InvalidPayload, 7, "Get"),
    (InvalidPayload, 7, "Get"),
  ])
  inspect(
    invalid[1].message,
    content=(
      #|Expected string
    ),
  )
  // each hook ran before its rejection was sent
  assert_eq(order, [0, 1, 2])
  assert_true(invalid[2].request.is_notification)
  // only the valid request reached the middleware
  assert_eq(middleware_runs.val, 1)
  // rejections are answered with a defect; the notification is dropped
  assert_eq(sent.length(), 3)
  guard sent[0] is Exit(request_id=Numeric(1L), exit=Failure([Die(String(m))])) else {
    fail("expected a defect for the unknown tag")
  }
  assert_true(m.contains("Missing"))
  guard sent[1] is Exit(request_id=Numeric(2L), exit=Failure([Die(_)])) else {
    fail("expected a defect for the invalid payload")
  }
  guard sent[2] is Exit(request_id=Numeric(4L), exit=Success(Number(3.0, ..))) else {
    fail("expected the valid request to succeed")
  }
}

///|
async test "RpcTest span_prefix and span_attributes name and annotate client and server spans" {
  let ping = @Rpc.Rpc::make(
    "Ping",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(ping)
  let handlers = @Rpc.RpcHandlers::empty().handle(ping, (s, _ctx) => Success(s))
  let client_tracer = @Observe.Tracer::new()
  let server_tracer = @Observe.Tracer::new()
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(
      group,
      handlers,
      tg,
      tracer=client_tracer,
      server_tracer~,
      span_prefix="Test",
      span_attributes=[("suite", "wave5")],
    )
    assert_eq(client.call(ping, "x"), Success("x"))
  })
  let check = (spans : Array[@Observe.SpanSnapshot]) => {
    guard spans.search_by(sp => sp.name == "Test.Ping") is Some(i) else {
      return false
    }
    spans[i].attributes.contains(("suite", "wave5")) &&
    spans[i].attributes.contains(("rpc.method", "Ping"))
  }
  assert_true(check(client_tracer.completed_spans()))
  assert_true(check(server_tracer.completed_spans()))
  // without a prefix the defaults stay
  let http = @Rpc.RpcTest::make_http_client(
    group,
    handlers,
    tracer=client_tracer,
    server_tracer~,
    span_attributes=[("suite", "http")],
  )
  assert_eq(http.call(ping, "y"), Success("y"))
  assert_true(
    client_tracer
    .completed_spans()
    .iter()
    .any(sp => {
      sp.name == "RpcClient.Ping" && sp.attributes.contains(("suite", "http"))
    }),
  )
  assert_true(
    server_tracer
    .completed_spans()
    .iter()
    .any(sp => {
      sp.name == "RpcServer.Ping" && sp.attributes.contains(("suite", "http"))
    }),
  )
}
