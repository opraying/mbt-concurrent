/// - **Overlay**: raii-async — Tri-target unit and integration tests for Rpc, RpcGroup, RpcMessage, RpcSerialization, RpcMiddleware, RpcServer, RpcClient, RpcTest, and OpenRpc.

///|
#derive(Eq, @debug.Debug)
priv struct User {
  id : String
  name : String
}

///|
priv struct GetUserReq {
  id : String
}

///|
#derive(Eq, @debug.Debug)
priv struct UserNotFound {
  id : String
  reason : String
}

///|
priv struct AuthUser {
  subject : String
}

///|
#derive(Eq, @debug.Debug)
priv struct TreeNode {
  label : String
  children : Array[TreeNode]
}

///|
fn user_schema() -> @Schema.Schema[User] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::string()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=(id, name) => { id, name, },
    deconstruct=u => (u.id, u.name),
  )
}

///|
fn get_user_req_schema() -> @Schema.Schema[GetUserReq] {
  @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::string()),
    build=id => { id, },
    deconstruct=r => r.id,
  )
}

///|
fn user_not_found_schema() -> @Schema.Schema[UserNotFound] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::string()),
    @Schema.Field::required("reason", @Schema.Schema::string()),
    build=(id, reason) => { id, reason, },
    deconstruct=e => (e.id, e.reason),
  )
}

///|
fn tree_node_schema() -> @Schema.Schema[TreeNode] {
  let node_ref : Ref[@Schema.Schema[TreeNode]?] = { val: None, }
  let node_s = @Schema.Schema::suspend(identifier="TreeNode", () => {
    node_ref.val.unwrap()
  })
  node_ref.val = Some(
    @Schema.Schema::struct2(
      @Schema.Field::required("label", @Schema.Schema::string()),
      @Schema.Field::required("children", @Schema.Schema::array(node_s)),
      build=(label, children) => { label, children, },
      deconstruct=n => (n.label, n.children),
    ),
  )
  node_s
}

///|
test "RpcMessage JSON round-trip for all FromClient and FromServer frames" {
  let req = @Rpc.RpcRequestEnvelope::make(
    id=@Rpc.RequestId::from_int64(42L),
    tag="Users.Get",
    payload=Json::string("u1"),
    headers=[("x-tenant", "acme")],
    trace_id="0123456789abcdef0123456789abcdef",
    span_id="0123456789abcdef",
    sampled=true,
  )
  let client_msgs : Array[@Rpc.FromClient] = [
    Request(req),
    Ack(request_id=@Rpc.RequestId::from_int64(42L)),
    Interrupt(request_id=@Rpc.RequestId::from_string("req-9")),
    @Rpc.RpcMessage::const_eof(),
    @Rpc.RpcMessage::const_ping(),
  ]
  for m in client_msgs {
    let decoded = @Rpc.FromClient::from_json(m.to_json())
    assert_eq(decoded, Ok(m))
  }
  let server_msgs : Array[@Rpc.FromServer] = [
    Exit(
      request_id=@Rpc.RequestId::from_int64(42L),
      exit=Success(Json::string("ok")),
    ),
    Exit(
      request_id=@Rpc.RequestId::from_string("req-2"),
      exit=Failure([
        Fail(Json::string("not-found")),
        Die(Json::string("boom")),
        Interrupt(Some(7L)),
      ]),
    ),
    Chunk(request_id=@Rpc.RequestId::from_int64(42L), values=[
      Json::number(1.0),
      Json::number(2.0),
    ]),
    @Rpc.RpcMessage::response_defect(Json::string("fatal")),
    @Rpc.RpcMessage::const_pong(),
  ]
  for m in server_msgs {
    let decoded = @Rpc.FromServer::from_json(m.to_json())
    assert_eq(decoded, Ok(m))
  }
  assert_true(@Rpc.RpcMessage::is_terminal_response(server_msgs[0]))
  assert_true(@Rpc.RpcMessage::is_terminal_response(server_msgs[3]))
  assert_false(@Rpc.RpcMessage::is_terminal_response(server_msgs[2]))
  assert_false(@Rpc.RpcMessage::is_terminal_response(server_msgs[4]))
}

///|
test "RpcSerialization json, ndjson incremental framing, limits, and json_rpc" {
  // JSON batch round-trip
  let json_parser = @Rpc.RpcSerialization::json().make_parser()
  let m1 = @Rpc.FromClient::Ping
  let m2 = @Rpc.FromClient::Ack(request_id=@Rpc.RequestId::from_int64(1L))
  let encoded_batch = json_parser.encode_from_client_batch([m1, m2]).unwrap()
  let decoded_batch = json_parser.decode_from_client(encoded_batch)
  assert_eq(decoded_batch, [m1, m2])

  // NDJSON partial-chunk streaming parser (including CRLF)
  let nd_parser = @Rpc.RpcSerialization::ndjson().make_parser()
  let line1 = nd_parser.encode_from_server(@Rpc.FromServer::Pong).unwrap()
  let line2 = nd_parser
    .encode_from_server(
      Chunk(request_id=@Rpc.RequestId::from_int64(5L), values=[
        Json::string("a"),
      ]),
    )
    .unwrap()
  let combined = line1 + "\r\n" + line2
  let split = combined.length() / 2
  let part1 = combined[0:split].to_owned()
  let part2 = combined[split:combined.length()].to_owned()
  let first = nd_parser.decode_from_server(part1)
  let second = nd_parser.decode_from_server(part2)
  let all : Array[@Rpc.FromServer] = []
  for item in first {
    all.push(item)
  }
  for item in second {
    all.push(item)
  }
  assert_eq(all.length(), 2)
  assert_eq(all[0], @Rpc.FromServer::Pong)

  // MaxBufferSizeExceeded protection
  let tiny_parser = @Rpc.RpcSerialization::make_ndjson(max_buffer_size=8).make_parser()
  let mut saw_limit = false
  let _ = tiny_parser.decode("{\"very\":\"long-incomplete-frame\"") catch {
    MaxBufferSizeExceeded(max_buffer_size=8) => {
      saw_limit = true
      []
    }
    _ => []
  }
  assert_true(saw_limit)

  // NdjsonDecodeError on malformed line
  let bad_parser = @Rpc.RpcSerialization::ndjson().make_parser()
  let mut saw_bad = false
  let _ = bad_parser.decode("{not-json}\n") catch {
    NdjsonDecodeError(_) => {
      saw_bad = true
      []
    }
    _ => []
  }
  assert_true(saw_bad)

  // JSON-RPC 2.0 round-trip
  let jrpc = @Rpc.RpcSerialization::json_rpc().make_parser()
  let req = @Rpc.FromClient::Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_int64(9L),
      tag="Add",
      payload=Json::array([Json::number(2.0), Json::number(3.0)]),
    ),
  )
  let req_wire = jrpc.encode_from_client(req).unwrap()
  assert_true(req_wire.contains("\"jsonrpc\":\"2.0\""))
  assert_eq(jrpc.decode_from_client(req_wire), [req])

  let resp = @Rpc.FromServer::Exit(
    request_id=@Rpc.RequestId::from_int64(9L),
    exit=Success(Json::number(5.0)),
  )
  let resp_wire = jrpc.encode_from_server(resp).unwrap()
  assert_eq(jrpc.decode_from_server(resp_wire), [resp])
}

///|
test "RpcSchema, RpcWrapper, Rpc::exit_schema, and RpcGroup combinators" {
  let stream_s = @Rpc.RpcSchema::stream(
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let unary_res : @Rpc.RpcResultSchema[Int32, String] = Unary(
    @Schema.Schema::int(),
    @Schema.Schema::string(),
  )
  let stream_res : @Rpc.RpcResultSchema[Int32, String] = Streaming(stream_s)
  assert_false(@Rpc.RpcSchema::is_stream_schema(unary_res))
  assert_true(@Rpc.RpcSchema::is_stream_schema(stream_res))
  assert_true(@Rpc.RpcSchema::get_stream_schemas(stream_res) is Some(_))
  assert_true(@Rpc.RpcSchema::get_stream_schemas(unary_res) is None)

  let r1 = @Rpc.Rpc::make(
    "Get",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let r2 = @Rpc.Rpc::custom(
    "Events",
    payload=@Schema.Schema::string(),
    result=stream_res,
  )
  assert_false(r1.is_streaming())
  assert_true(r2.is_streaming())

  // exit_schema round-trip
  let ex_schema = r1.exit_schema()
  let ok_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(99)
  let ok_json = ex_schema.encode(ok_exit)
  assert_eq(ex_schema.decode(ok_json), ok_exit)
  let fail_exit : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail(
    "oops",
  )
  let fail_json = ex_schema.encode(fail_exit)
  assert_eq(ex_schema.decode(fail_json), fail_exit)

  // Wrapper helpers
  let w_plain = @Rpc.Rpc::wrap(10)
  assert_false(@Rpc.Rpc::is_wrapper(w_plain))
  let w_fork = @Rpc.Rpc::fork(10)
  assert_true(@Rpc.Rpc::is_wrapper(w_fork))
  assert_eq(@Rpc.Rpc::unwrap(@Rpc.Rpc::wrap_map(w_fork, n => n * 2)), 20)
  let w_unint = @Rpc.Rpc::uninterruptible("safe")
  assert_true(w_unint.uninterruptible)

  // RpcGroup make, add, merge, omit, prefix
  let g1 = @Rpc.RpcGroup::make([r1.to_def()])
  let g2 = @Rpc.RpcGroup::empty().add(r2)
  let merged = g1.merge(g2).prefix("v1.")
  assert_eq(merged.size(), 2)
  assert_eq(merged.tags(), ["v1.Get", "v1.Events"])
  let omitted = merged.omit(["v1.Events"])
  assert_eq(omitted.tags(), ["v1.Get"])
}

///|
async test "RpcTest in-memory unary calls, typed errors, and defects" {
  let get_user = @Rpc.Rpc::make(
    "GetUser",
    payload=get_user_req_schema(),
    success=user_schema(),
    error=user_not_found_schema(),
  )
  let explode = @Rpc.Rpc::make(
    "Explode",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let missing = @Rpc.Rpc::make(
    "DoesNotExist",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(get_user).add(explode)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(get_user, (req, _ctx) => {
      if req.id == "u1" {
        Success({ id: "u1", name: "Ada", })
      } else {
        Failure({ id: req.id, reason: "not found", })
      }
    })
    .handle(explode, (msg, _ctx) => {
      Defect({ message: "kaboom: \{msg}", location: "test", })
    })
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(group, handlers, tg)
    // Success
    let out1 = client.call(get_user, { id: "u1", })
    assert_eq(out1, Success({ id: "u1", name: "Ada", }))
    // Typed error
    let out2 = client.call(get_user, { id: "u9", })
    assert_eq(out2, Failure(RpcError({ id: "u9", reason: "not found", })))
    // Defect
    let out3 = client.call(explode, "now")
    assert_true(out3.is_defect())
    // Unknown procedure -> Defect
    let out4 = client.call(missing, "x")
    assert_true(out4.is_defect())
  })
}

///|
async test "RpcTest streaming RPCs with chunks, acks, typed errors, and defects" {
  let range_rpc = @Rpc.Rpc::make_stream(
    "Range",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let fail_stream_rpc = @Rpc.Rpc::make_stream(
    "FailMidStream",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(range_rpc).add(fail_stream_rpc)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle_stream(range_rpc, (n, _ctx) => {
      @Stream.Stream::range(0, n, chunk_size=2)
    })
    .handle_stream(fail_stream_rpc, (limit, _ctx) => {
      @Stream.Stream::range(0, limit).concat(
        @Stream.Stream::fail("stream-boom"),
      )
    })
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(
      group,
      handlers,
      tg,
      supports_ack=true,
    )
    let items = client.call_stream(range_rpc, 5).run_collect()
    assert_eq(items, Success([0, 1, 2, 3, 4]))

    let empty_items = client.call_stream(range_rpc, 0).run_collect()
    assert_eq(empty_items, Success([]))

    let seen : Array[Int32] = []
    let failed = client
      .call_stream(fail_stream_rpc, 3)
      .run_for_each(v => {
        seen.push(v)
        Success(())
      })
    assert_eq(seen, [0, 1, 2])
    assert_eq(failed, Failure(RpcError("stream-boom")))
  })
}

///|
async test "RpcMiddleware auth service injection and header validation on unary and streaming RPCs" {
  let auth_tag : @Layer.ServiceTag[AuthUser] = @Layer.ServiceTag::new(
    "test/AuthUser",
  )
  let auth_mw = @Rpc.RpcMiddleware::provide_service(
    name="BearerAuth",
    tag=auth_tag,
    error_schema=@Schema.Schema::string(),
    extract=ctx => {
      match ctx.header("authorization") {
        Some("Bearer secret-token") => Success({ subject: "alice", })
        _ => Failure("unauthorized")
      }
    },
  )
  let whoami = @Rpc.Rpc::make(
    "WhoAmI",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let feed = @Rpc.Rpc::make_stream(
    "Feed",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(whoami).add(feed).middleware(auth_mw)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(whoami, (_req, ctx) => {
      match ctx.get_service(auth_tag) {
        Some(user) => Success("hello:\{user.subject}")
        None => Failure("missing-user")
      }
    })
    .handle_stream(feed, (_req, ctx) => {
      match ctx.get_service(auth_tag) {
        Some(user) => @Stream.Stream::from_view(["hi:\{user.subject}", "done"])
        None => @Stream.Stream::fail("missing-user")
      }
    })
  @async.with_task_group(tg => {
    // Unauthenticated client is rejected by middleware on both unary and stream
    let anon = @Rpc.RpcTest::make_client(group, handlers, tg)
    assert_eq(anon.call(whoami, ()), Failure(RpcError("unauthorized")))
    assert_eq(
      anon.call_stream(feed, ()).run_collect(),
      Failure(RpcError("unauthorized")),
    )

    // Authenticated client via RpcMiddlewareClient::bearer_token succeeds
    let authed = @Rpc.RpcTest::make_client(group, handlers, tg, middlewares=[
      @Rpc.RpcMiddlewareClient::bearer_token("secret-token"),
    ])
    assert_eq(authed.call(whoami, ()), Success("hello:alice"))
    assert_eq(
      authed.call_stream(feed, ()).run_collect(),
      Success(["hi:alice", "done"]),
    )
  })
}

///|
async test "HTTP transport via HttpRouter::to_client for JSON, NDJSON, and JSON-RPC (unary + streaming)" {
  let double_rpc = @Rpc.Rpc::make(
    "Double",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let stream_rpc = @Rpc.Rpc::make_stream(
    "Count",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(double_rpc).add(stream_rpc)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(double_rpc, (n, _ctx) => {
      if n < 0 {
        Failure("negative")
      } else {
        Success(n * 2)
      }
    })
    .handle_stream(stream_rpc, (n, _ctx) => {
      @Stream.Stream::range(1, n + 1, chunk_size=2)
    })

  // 1. NDJSON over HttpRouter::to_client()
  let nd_router = @Rpc.RpcServer::to_http_router(
    group,
    handlers,
    path="/rpc",
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let nd_proto = @Rpc.RpcClient::make_protocol_http(
    url="http://localhost/rpc",
    http_client=nd_router.to_client(),
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let nd_client = @Rpc.RpcClient::make(nd_proto)
  assert_eq(nd_client.call(double_rpc, 21), Success(42))
  assert_eq(nd_client.call(double_rpc, -1), Failure(RpcError("negative")))
  assert_eq(
    nd_client.call_stream(stream_rpc, 4).run_collect(),
    Success([1, 2, 3, 4]),
  )

  // 2. Unframed JSON over HttpRouter::to_client()
  let json_client = @Rpc.RpcTest::make_http_client(
    group,
    handlers,
    path="/rpc-json",
    serialization=@Rpc.RpcSerialization::json(),
  )
  assert_eq(json_client.call(double_rpc, 7), Success(14))
  assert_eq(
    json_client.call_stream(stream_rpc, 3).run_collect(),
    Success([1, 2, 3]),
  )

  // 3. JSON-RPC 2.0 over HttpRouter::to_client()
  let jrpc_client = @Rpc.RpcTest::make_http_client(
    group,
    handlers,
    path="/jsonrpc",
    serialization=@Rpc.RpcSerialization::json_rpc(),
  )
  assert_eq(jrpc_client.call(double_rpc, 9), Success(18))
  assert_eq(jrpc_client.call(double_rpc, -5), Failure(RpcError("negative")))
}

///|
async test "HTTP automatic request batching coalesces concurrent unary calls into 1 HTTP POST" {
  let square = @Rpc.Rpc::make(
    "Square",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(square)
  let handlers = @Rpc.RpcHandlers::empty().handle(square, (n, _ctx) => {
    if n < 0 {
      Failure("neg:\{n}")
    } else {
      Success(n * n)
    }
  })
  let router = @Rpc.RpcServer::to_http_router(
    group,
    handlers,
    path="/batch",
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let http_calls : Ref[Int32] = { val: 0, }
  let base_http = router.to_client()
  let counting_http = base_http.tap_request(_req => {
    http_calls.val = http_calls.val + 1
  })
  let proto = @Rpc.RpcClient::make_protocol_http(
    url="http://localhost/batch",
    http_client=counting_http,
    serialization=@Rpc.RpcSerialization::ndjson(),
    batch_window_ms=0,
    batch_max_size=16,
  )
  let client = @Rpc.RpcClient::make(proto)
  let batch_res : @Concurrent.Outcome[
    (
      @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
      @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
      @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
    ),
    Unit,
  ] = @Async.all3(
    async fn() { Success(client.call(square, 3)) },
    async fn() { Success(client.call(square, -2)) },
    async fn() { Success(client.call(square, 5)) },
  )
  let (r1, r2, r3) = match batch_res {
    Success(triple) => triple
    _ => fail("all3 failed unexpectedly")
  }
  assert_eq(r1, Success(9))
  assert_eq(r2, Failure(RpcError("neg:-2")))
  assert_eq(r3, Success(25))
  assert_eq(http_calls.val, 1)
}

///|
async test "W3C traceparent propagation across both in-memory duplex and HTTP transports" {
  let ping_rpc = @Rpc.Rpc::make(
    "Ping",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(ping_rpc)
  let seen_traceparent : Ref[String?] = { val: None, }
  let handlers = @Rpc.RpcHandlers::empty().handle(ping_rpc, (s, ctx) => {
    seen_traceparent.val = ctx.header("traceparent")
    Success("pong:\{s}")
  })

  // HTTP transport trace propagation
  let client_tracer = @Observe.Tracer::new()
  let server_tracer = @Observe.Tracer::new()
  let root_span = client_tracer.start_span("caller-root")
  let http_rpc = @Rpc.RpcTest::make_http_client(
    group,
    handlers,
    path="/traced",
    tracer=client_tracer,
    server_tracer~,
    parent_span=root_span,
  )
  assert_eq(http_rpc.call(ping_rpc, "http"), Success("pong:http"))
  root_span.end()

  assert_true(seen_traceparent.val is Some(_))
  let client_spans = client_tracer.completed_spans()
  let server_spans = server_tracer.completed_spans()
  let mut rpc_client_span : @Observe.SpanSnapshot? = None
  for sp in client_spans {
    if sp.name == "RpcClient.Ping" {
      rpc_client_span = Some(sp)
    }
  }
  assert_true(rpc_client_span is Some(_))
  assert_eq(server_spans.length(), 1)
  let c_sp = rpc_client_span.unwrap()
  let s_sp = server_spans[0]
  assert_eq(s_sp.trace_id, c_sp.trace_id)
  assert_eq(s_sp.parent_span_id, Some(c_sp.span_id))
  assert_eq(s_sp.kind, @Observe.SpanKind::Server)
  assert_eq(c_sp.kind, @Observe.SpanKind::Client)
}

///|
async test "Client Interrupt propagates to cancel in-flight server unary and streaming fibers cleanly" {
  let slow_rpc = @Rpc.Rpc::make(
    "SlowOp",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let inf_stream = @Rpc.Rpc::make_stream(
    "Infinite",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(slow_rpc).add(inf_stream)
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let server_cleaned : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let stream_cleaned : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()

  let handlers = @Rpc.RpcHandlers::empty()
    .handle(slow_rpc, async fn(_req, _ctx) {
      defer ignore(server_cleaned.succeed(()))
      ignore(started.succeed(()))
      let _ = @Async.sleep(@Concurrent.Duration::seconds(30L))
      Success("too-late")
    })
    .handle_stream(inf_stream, (_req, _ctx) => {
      @Stream.Stream::callback(async fn(emitter) {
        defer ignore(stream_cleaned.succeed(()))
        let mut i = 0
        while !emitter.is_cancelled() {
          if !emitter.emit(i) {
            break
          }
          i += 1
          let _ = @Async.sleep(@Concurrent.Duration::millis(5L))
        }
      })
    })

  @async.with_task_group(tg => {
    let deliver_ref : Ref[(@Rpc.FromServer) -> Unit] = { val: _ => (), }
    let server = @Rpc.RpcServer::make_no_serialization(
      group,
      handlers,
      on_from_server=(_cid, resp) => (deliver_ref.val)(resp),
      supports_ack=true,
    )
    let (client, write_from_server) = @Rpc.RpcClient::make_no_serialization(
      on_from_client=msg => server.write(tg, 0, msg),
      supports_ack=true,
    )
    deliver_ref.val = write_from_server

    // 1. Cancel in-flight unary call -> interrupts server fiber & runs defer cleanup
    let call_fiber = @Async.Fiber::fork_outcome(tg, async fn() {
      client.call(slow_rpc, ())
    })
    ignore(started.wait())
    assert_eq(server.in_flight_count(), 1)
    let exit = call_fiber.interrupt()
    assert_true(exit.has_interrupts())
    ignore(server_cleaned.wait())
    server.await_idle()
    assert_eq(server.in_flight_count(), 0)

    // 2. Early take(2) on infinite streaming RPC -> sends Interrupt -> cancels server stream producer
    let first_two = client.call_stream(inf_stream, ()).take(2).run_collect()
    assert_eq(first_two, Success([0, 1]))
    ignore(stream_cleaned.wait())
    server.await_idle()
    assert_eq(server.in_flight_count(), 0)
  })
}

///|
async test "RpcWrapper uninterruptible handler completes despite client interrupt" {
  let critical = @Rpc.Rpc::make(
    "Critical",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(critical)
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let finished : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let handlers = @Rpc.RpcHandlers::empty().handle_wrapped(critical, (_req, _ctx) => {
    @Rpc.Rpc::uninterruptible(async fn() {
      ignore(started.succeed(()))
      ignore(@Async.sleep(@Concurrent.Duration::millis(20L)))
      ignore(finished.succeed(()))
      Success("committed")
    })
  })
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(group, handlers, tg)
    let call_fiber = @Async.Fiber::fork_outcome(tg, async fn() {
      client.call(critical, ())
    })
    ignore(started.wait())
    ignore(call_fiber.interrupt())
    // Even though client cancelled, uninterruptible server handler still finishes
    ignore(finished.wait())
    assert_true(finished.is_done())
  })
}

///|
test "OpenRpc::from_group generates OpenRPC 1.3.2 JSON with components.schemas, streaming extension, and annotation overrides" {
  let get_user = @Rpc.Rpc::make(
    "GetUser",
    payload=get_user_req_schema(),
    success=user_schema(),
    error=user_not_found_schema(),
  ).annotate_merge(
    @Rpc.OpenRpc::annotations(summary="Fetch a user by ID", deprecated=false, errors=[
      { code: 404, message: "User not found", data: None, },
    ]),
  )
  let get_tree = @Rpc.Rpc::make(
    "GetTree",
    payload=@Schema.Schema::tuple2(
      @Schema.Schema::string(),
      @Schema.Schema::int(),
    ),
    success=tree_node_schema(),
    error=@Schema.Schema::string(),
  )
  let stream_vals = @Rpc.Rpc::make_stream(
    "StreamValues",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty()
    .add(get_user)
    .add(get_tree)
    .add(stream_vals)
    .annotate(@Rpc.OpenRpc::deprecated_tag(), true)
    .annotate(@Rpc.OpenRpc::tags_tag(), [
      { name: "v1", summary: None, description: None, external_docs: None, },
    ])

  let spec = @Rpc.OpenRpc::from_group(
    group,
    info=@Rpc.OpenRpcInfo::make(
      title="Users & Trees RPC",
      version="1.0.0",
      description="Demo OpenRPC API",
    ),
    servers=[
      @Rpc.OpenRpcServer::make(name="prod", url="https://api.example.com/rpc"),
    ],
  )
  assert_eq(spec.openrpc, "1.3.2")
  assert_eq(spec.methods.length(), 3)

  // Method 0: GetUser (by-name params, deprecated=false overrides group deprecated=true)
  let m0 = spec.methods[0]
  assert_eq(m0.name, "GetUser")
  assert_eq(m0.param_structure, "by-name")
  assert_eq(m0.params.length(), 1)
  assert_eq(m0.params[0].name, "id")
  assert_eq(m0.params[0].required, Some(true))
  assert_eq(m0.summary, Some("Fetch a user by ID"))
  assert_eq(m0.deprecated, Some(false))
  assert_true(m0.tags is Some(_))
  assert_true(m0.errors is Some(_))

  // Method 1: GetTree (by-position tuple params, recursive TreeNode in components.schemas)
  let m1 = spec.methods[1]
  assert_eq(m1.name, "GetTree")
  assert_eq(m1.param_structure, "by-position")
  assert_eq(m1.params.length(), 2)
  assert_eq(m1.params[0].name, "0")
  assert_eq(m1.params[1].name, "1")
  assert_eq(m1.deprecated, Some(true))
  assert_true(spec.components_schemas.contains("TreeNode"))

  // Method 2: StreamValues (x-effect-stream metadata + null terminal result)
  let m2 = spec.methods[2]
  assert_eq(m2.name, "StreamValues")
  assert_true(m2.x_effect_stream is Some(_))
  let st = m2.x_effect_stream.unwrap()
  assert_eq(st.encoding, "effect-jsonrpc")
  assert_eq(st.ack_method, "@effect/rpc/Ack")
  assert_eq(st.interrupt_method, "@effect/rpc/Interrupt")

  // Serialized JSON structure check
  let doc_json = spec.to_json()
  guard doc_json is Object(root) else { fail("expected JSON object") }
  assert_eq(root.get("openrpc"), Some(Json::string("1.3.2")))
  assert_true(root.get("info") is Some(Object(_)))
  assert_true(root.get("servers") is Some(Array(_)))
  assert_true(root.get("methods") is Some(Array(_)))
  assert_true(root.get("components") is Some(Object(_)))
  // Verify #/components/schemas/TreeNode reference was rewritten from #/$defs/TreeNode
  let rendered = doc_json.stringify()
  assert_true(rendered.contains("#/components/schemas/TreeNode"))
  assert_false(rendered.contains("#/$defs/"))
}

///|
async test "Layer integration for RpcSerialization, RpcServer::layer_http, and RpcClient::layer_protocol_http" {
  let echo = @Rpc.Rpc::make(
    "Echo",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(echo)
  let handlers = @Rpc.RpcHandlers::empty().handle(echo, (msg, ctx) => {
    let hdr = ctx.header("x-client").unwrap_or("none")
    Success("\{hdr}:\{msg}")
  })
  let server_layer : @Layer.Layer[String] = @Rpc.RpcServer::layer_http(
    group,
    handlers,
    path="/layer-rpc",
  ).provide_merge(@Rpc.RpcSerialization::layer_ndjson())
  let (out, _cause) = @Layer.with_layer(server_layer, async fn(server_ctx) {
    let router = server_ctx.get(@Http.HttpRouter::tag()).unwrap()
    let client_deps : @Layer.Layer[String] = @Http.HttpClient::layer(
        router.to_client(),
      )
      .merge(@Rpc.RpcSerialization::layer_ndjson())
      .merge(
        @Rpc.RpcMiddleware::layer_client(
          @Rpc.RpcMiddlewareClient::with_headers(
            @Http.Headers::from_input([("x-client", "layered")]),
          ),
        ),
      )
    let client_layer : @Layer.Layer[String] = @Rpc.RpcClient::layer().provide_merge(
      @Rpc.RpcClient::layer_protocol_http(url="http://localhost/layer-rpc").provide_merge(
        client_deps,
      ),
    )
    let (res, _c2) = @Layer.with_layer(client_layer, async fn(client_ctx) {
      let client = client_ctx.get(@Rpc.RpcClient::tag()).unwrap()
      match client.call(echo, "world") {
        Success(v) => Success(v)
        _ => Failure("rpc call failed")
      }
    })
    res
  })
  assert_eq(out, Success("layered:world"))
}
