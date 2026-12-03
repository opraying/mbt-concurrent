///|
fn custom_defect_schema() -> @Schema.Schema[@Concurrent.Defect] {
  @Schema.Schema::declare_(
    expected="CustomDefect",
    decode=fn(raw : Json) -> @Concurrent.Defect raise {
      guard raw is Object(obj) else { fail("expected defect object") }
      let message = match obj.get("message") {
        Some(String(s)) => s
        _ => fail("missing message")
      }
      let location = match obj.get("location") {
        Some(String(s)) => s
        _ => fail("missing location")
      }
      { message, location, }
    },
    encode=fn(d : @Concurrent.Defect) -> Json {
      Json::object(
        Map([
          ("message", Json::string(d.message)),
          ("location", Json::string(d.location)),
        ]),
      )
    },
  )
}

///|
test "Rpc::exit_schema uses custom defect_schema for structured defects" {
  let rpc = @Rpc.Rpc::make(
    "CustomDefect",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::never(),
    defect=custom_defect_schema(),
  )
  let exit_s = rpc.exit_schema()
  let original : @Concurrent.Exit[String, Unit] = @Concurrent.Exit::die({
    message: "boom",
    location: "foo.mbt:42",
  })
  let encoded = exit_s.encode(original)
  let decoded = exit_s.decode(encoded)
  assert_eq(decoded, original)
}

///|
async test "Rpc custom defect_schema round-trips structured defects end-to-end" {
  let boom_rpc : @Rpc.Rpc[Unit, String, Unit] = @Rpc.Rpc::make(
    "Boom",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::never(),
  ).with_defect_schema(custom_defect_schema())
  let group = @Rpc.RpcGroup::empty().add(boom_rpc)
  let handlers = @Rpc.RpcHandlers::empty().handle(boom_rpc, (_req, _ctx) => {
    Defect({ message: "structured-boom", location: "handler.mbt:10", })
  })
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(group, handlers, tg)
    let out = client.call(boom_rpc, ())
    assert_eq(
      out,
      Defect({ message: "structured-boom", location: "handler.mbt:10", }),
    )
  })
}

///|
test "Rpc::exit_schema JSON-encoded interrupt exits use null for missing fiberId" {
  let rpc : @Rpc.Rpc[Unit, Unit, Unit] = @Rpc.Rpc::make(
    "Probe",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::null(),
    error=@Schema.Schema::never(),
  )
  let exit_s = rpc.exit_schema()
  let encoded = exit_s.encode(
    @Concurrent.Exit::interrupt(UserRequested("cancel")),
  )
  let expected = Json::object(
    Map([
      ("_tag", Json::string("Failure")),
      (
        "cause",
        Json::array([
          Json::object(
            Map([("_tag", Json::string("Interrupt")), ("fiberId", Json::null())]),
          ),
        ]),
      ),
    ]),
  )
  assert_eq(encoded, expected)
  let decoded = exit_s.decode(encoded)
  assert_true(decoded.has_interrupts())
  assert_eq(exit_s.encode(decoded), expected)
}

///|
test "RpcSchema::get_stream_schemas returns None for unary and Some for streaming" {
  let unary : @Rpc.RpcResultSchema[String, Int32] = Unary(
    @Schema.Schema::string(),
    @Schema.Schema::int(),
  )
  let stream_s = @Rpc.RpcSchema::stream(
    success=@Schema.Schema::string(),
    error=@Schema.Schema::int(),
  )
  let streaming : @Rpc.RpcResultSchema[String, Int32] = Streaming(stream_s)
  assert_true(@Rpc.RpcSchema::get_stream_schemas(unary) is None)
  assert_false(@Rpc.RpcSchema::is_stream_schema(unary))
  assert_true(@Rpc.RpcSchema::is_stream_schema(streaming))
  guard @Rpc.RpcSchema::get_stream_schemas(streaming) is Some(got) else {
    fail("expected Some(StreamSchema)")
  }
  assert_eq(got.success_schema().decode(Json::string("hi")), "hi")
  assert_eq(got.error_schema().decode(Json::number(7.0)), 7)
}

///|
async test "RpcClient decodes middleware auth failure on Never-error unary RPC" {
  let auth_mw = @Rpc.RpcMiddleware::require_header(
    name="BearerAuth",
    header_name="authorization",
    error_schema=@Schema.Schema::string(),
    on_missing=() => "missing-auth-token",
    validate=v => if v == "Bearer ok" { Ok(()) } else { Err("bad-auth-token") },
  )
  let secret : @Rpc.Rpc[Unit, String, Unit] = @Rpc.Rpc::make(
    "Secret",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::never(),
  ).middleware(auth_mw)
  let group = @Rpc.RpcGroup::empty().add(secret)
  let handlers = @Rpc.RpcHandlers::empty().handle(secret, (_req, _ctx) => {
    Success("top-secret")
  })
  @async.with_task_group(tg => {
    let anon = @Rpc.RpcTest::make_client(group, handlers, tg)
    let out = anon.call(secret, ())
    match out {
      Failure(err) => {
        assert_true(err.is_middleware_error())
        assert_false(err.is_client_error())
        assert_eq(
          err.as_middleware_error(),
          Some(("BearerAuth", Json::string("missing-auth-token"))),
        )
        assert_eq(
          err.decode_middleware_error(@Schema.Schema::string()),
          Some(Ok("missing-auth-token")),
        )
      }
      _ => fail("expected MiddlewareError, got \{@debug.to_string(out)}")
    }

    let authed = @Rpc.RpcTest::make_client(group, handlers, tg, middlewares=[
      @Rpc.RpcMiddlewareClient::bearer_token("ok"),
    ])
    assert_eq(authed.call(secret, ()), Success("top-secret"))
  })
}

///|
async test "RpcClient decodes middleware auth failure on Never-error streaming RPC" {
  let auth_mw = @Rpc.RpcMiddleware::require_header(
    name="StreamAuth",
    header_name="x-api-key",
    error_schema=@Schema.Schema::string(),
    on_missing=() => "unauthorized-stream",
  )
  let feed : @Rpc.Rpc[Unit, Int32, Unit] = @Rpc.Rpc::make_stream(
    "SecretFeed",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::never(),
  ).middleware(auth_mw)
  let group = @Rpc.RpcGroup::empty().add(feed)
  let handlers = @Rpc.RpcHandlers::empty().handle_stream(feed, (_req, _ctx) => {
    @Stream.Stream::from_view([1, 2, 3][:])
  })
  @async.with_task_group(tg => {
    let anon = @Rpc.RpcTest::make_client(group, handlers, tg)
    let out = anon.call_stream(feed, ()).run_collect()
    assert_eq(
      out,
      Failure(
        MiddlewareError(
          middleware="StreamAuth",
          error=Json::string("unauthorized-stream"),
        ),
      ),
    )
    let authed = @Rpc.RpcTest::make_client(
      group,
      handlers,
      tg,
      headers=@Http.Headers::from_input([("x-api-key", "secret")][:]),
    )
    assert_eq(authed.call_stream(feed, ()).run_collect(), Success([1, 2, 3]))
  })
}

///|
async test "RpcServer stream Halt preserves multi-reason Cause (Fail + Die + Interrupt)" {
  let multi_stream = @Rpc.Rpc::make_stream(
    "MultiCause",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
    defect=custom_defect_schema(),
  )
  let group = @Rpc.RpcGroup::empty().add(multi_stream)
  let handlers = @Rpc.RpcHandlers::empty().handle_stream(multi_stream, (
    _req,
    _ctx,
  ) => {
    let multi_cause : @Concurrent.Cause[String] = {
      reasons: [
        Fail("domain-err"),
        Die({ message: "boom-defect", location: "stream.mbt:9", }),
        Interrupt(UserRequested("remote-stop")),
      ],
    }
    @Stream.Stream::from_view([10][:]).concat(
      @Stream.Stream::fail_cause(multi_cause),
    )
  })
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(group, handlers, tg)
    let seen : Array[Int32] = []
    let halt_cause : Ref[@Concurrent.Cause[@Rpc.RpcCallError[String]]?] = {
      val: None,
    }
    let _ = client
      .call_stream(multi_stream, ())
      .with_pull(async fn(pull) {
        while true {
          match pull.next() {
            Emit(items) =>
              for x in items {
                seen.push(x)
              }
            End => break
            Halt(cause) => {
              halt_cause.val = Some(cause)
              break
            }
          }
        }
        @Concurrent.Outcome::Success(())
      })
    assert_eq(seen, [10])
    guard halt_cause.val is Some(cause) else { fail("expected Halt cause") }
    assert_eq(cause.reasons.length(), 3)
    assert_eq(cause.all_failures(), [RpcError("domain-err")])
    assert_eq(cause.all_defects(), [
      { message: "boom-defect", location: "stream.mbt:9", },
    ])
    assert_eq(cause.all_interrupts().length(), 1)
  })
}

///|
async test "RpcClient batched HTTP POST preserves Authorization and custom headers" {
  let echo = @Rpc.Rpc::make(
    "Echo",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(echo)
  let handlers = @Rpc.RpcHandlers::empty().handle(echo, (n, ctx) => {
    let auth = ctx.header("authorization").unwrap_or("missing")
    Success("\{auth}:\{n}")
  })
  let router = @Rpc.RpcServer::to_http_router(
    group,
    handlers,
    path="/batched-auth",
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let seen_http_auth : Array[String?] = []
  let seen_http_custom : Array[String?] = []
  let counting_http = router
    .to_client()
    .tap_request(req => {
      seen_http_auth.push(req.headers.get("authorization"))
      seen_http_custom.push(req.headers.get("x-tenant"))
    })
  let proto = @Rpc.RpcClient::make_protocol_http(
    url="http://localhost/batched-auth",
    http_client=counting_http,
    serialization=@Rpc.RpcSerialization::ndjson(),
    batch_window_ms=0,
    batch_max_size=16,
  )
  let client = @Rpc.RpcClient::make(
    proto,
    headers=@Http.Headers::from_input(
      [("authorization", "Bearer batch-tok"), ("x-tenant", "acme")][:],
    ),
  )
  let batch_res : @Concurrent.Outcome[
    (
      @Concurrent.Outcome[String, @Rpc.RpcCallError[String]],
      @Concurrent.Outcome[String, @Rpc.RpcCallError[String]],
    ),
    Unit,
  ] = @Async.all2(async fn() { Success(client.call(echo, 1)) }, async fn() {
    Success(client.call(echo, 2))
  })
  let (r1, r2) = match batch_res {
    Success(pair) => pair
    _ => fail("all2 failed")
  }
  assert_eq(r1, Success("Bearer batch-tok:1"))
  assert_eq(r2, Success("Bearer batch-tok:2"))
  assert_eq(seen_http_auth, [Some("Bearer batch-tok")])
  assert_eq(seen_http_custom, [Some("acme")])
}

///|
async test "RpcClient checks non-2xx HTTP status before frame decoding" {
  let ping = @Rpc.Rpc::make(
    "Ping",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let err_router = @Http.HttpRouter::empty().post("/rpc", _req => {
    Success(
      @Http.HttpServerResponse::text(
        "upstream unavailable",
        status=503,
        content_type="text/plain",
      ),
    )
  })
  for ser in [@Rpc.RpcSerialization::ndjson(), @Rpc.RpcSerialization::json()] {
    let proto = @Rpc.RpcClient::make_protocol_http(
      url="http://localhost/rpc",
      http_client=err_router.to_client(),
      serialization=ser,
      batch_max_size=1,
    )
    let client = @Rpc.RpcClient::make(proto)
    match client.call(ping, ()) {
      Failure(
        ClientError(HttpError(StatusCodeError(status~, description~, ..))),
      ) => {
        assert_eq(status, 503)
        assert_eq(description, "upstream unavailable")
      }
      other =>
        fail("expected StatusCodeError(503), got \{@debug.to_string(other)}")
    }
  }
}

///|
async test "RpcServer::to_http_app returns HTTP 200 empty body for empty POST" {
  let ping = @Rpc.Rpc::make(
    "Ping",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(ping)
  let handlers = @Rpc.RpcHandlers::empty().handle(ping, (_req, _ctx) => {
    Success("pong")
  })
  let formats = [
    @Rpc.RpcSerialization::ndjson(),
    @Rpc.RpcSerialization::json(),
    @Rpc.RpcSerialization::json_rpc(),
    @Rpc.RpcSerialization::nd_json_rpc(),
  ]
  for ser in formats {
    let router = @Rpc.RpcServer::to_http_router(
      group,
      handlers,
      path="/rpc",
      serialization=ser,
    )
    let http_client = router.to_client()
    let resp = match
      http_client.post(
        "http://localhost/rpc",
        body=@Http.HttpBody::text("", content_type=ser.content_type),
      ) {
      Success(r) => r
      _ => fail("empty POST failed")
    }
    assert_eq(resp.status, 200)
    assert_eq(resp.text(), Success(""))
  }
}

///|
async test "RpcServer::to_http_app finalizes aborted streaming HTTP RPC before output" {
  let events = @Rpc.Rpc::make_stream(
    "Events",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(events)
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let finalized : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let handlers = @Rpc.RpcHandlers::empty().handle_stream(events, (_req, _ctx) => {
    @Stream.Stream::callback(async fn(_emitter) {
      defer ignore(finalized.succeed(()))
      ignore(started.succeed(()))
      ignore(@Async.sleep(@Concurrent.Duration::seconds(30L)))
    })
  })
  let router = @Rpc.RpcServer::to_http_router(
    group,
    handlers,
    path="/rpc",
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let http_client = router.to_client()
  let req_wire = "{\"_tag\":\"Request\",\"id\":1,\"tag\":\"Events\",\"payload\":null,\"headers\":[]}\n"
  @async.with_task_group(tg => {
    let resp = match
      http_client.post(
        "http://localhost/rpc",
        body=@Http.HttpBody::text(req_wire, content_type="application/x-ndjson"),
      ) {
      Success(r) => r
      _ => fail("POST failed")
    }
    let consumer = @Async.Fiber::fork_outcome(tg, async fn() {
      resp.stream().run_collect()
    })
    ignore(started.wait())
    let exit = consumer.interrupt()
    assert_true(exit.has_interrupts())
    ignore(finalized.wait())
    assert_true(finalized.is_done())
  })
}

///|
async test "RpcServer Eof drains in-flight calls and rejects subsequent Requests" {
  let slow = @Rpc.Rpc::make(
    "Slow",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(slow)
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let ended_clients : Array[Int32] = []
  let responses : Array[@Rpc.FromServer] = []
  let handlers = @Rpc.RpcHandlers::empty().handle(slow, async fn(msg, _ctx) {
    ignore(started.succeed(()))
    ignore(gate.wait())
    Success("done:\{msg}")
  })
  let server = @Rpc.RpcServer::make_no_serialization(
    group,
    handlers,
    on_from_server=(_cid, msg) => responses.push(msg),
    on_client_end=cid => ended_clients.push(cid),
  )
  @async.with_task_group(tg => {
    let req1 = @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_int64(1L),
      tag="Slow",
      payload=Json::string("first"),
    )
    server.write(tg, 7, Request(req1))
    ignore(started.wait())
    // Send Eof concurrently; it must wait until req1 finishes before ending client
    let eof_fiber : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      server.write(tg, 7, Eof)
      @Concurrent.Exit::succeed(())
    })
    @async.pause()
    assert_eq(ended_clients.length(), 0)
    // A new Request after Eof must be rejected immediately
    let req2 = @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_int64(2L),
      tag="Slow",
      payload=Json::string("late"),
    )
    server.write(tg, 7, Request(req2))
    assert_eq(responses.length(), 1)
    assert_true(
      responses[0] is Exit(request_id=Numeric(2L), exit=Failure([Die(_)])),
    )
    // Now release req1 -> Eof finishes draining and fires on_client_end(7)
    ignore(gate.succeed(()))
    ignore(eof_fiber.join())
    assert_eq(ended_clients, [7])
    assert_eq(responses.length(), 2)
    assert_eq(
      responses[1],
      Exit(request_id=Numeric(1L), exit=Success(Json::string("done:first"))),
    )
  })
}

///|
async test "RpcClient::close fails stranded pending unary and streaming calls" {
  let hang = @Rpc.Rpc::make(
    "Hang",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let hang_stream = @Rpc.Rpc::make_stream(
    "HangStream",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let sent : Array[@Rpc.FromClient] = []
  let req_count : Ref[Int32] = { val: 0, }
  let both_sent : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let (client, _write) = @Rpc.RpcClient::make_no_serialization(on_from_client=msg => {
    sent.push(msg)
    if msg is Request(_) {
      req_count.val = req_count.val + 1
      if req_count.val >= 2 {
        ignore(both_sent.succeed(()))
      }
    }
  })
  @async.with_task_group(tg => {
    let f_unary = @Async.Fiber::fork_outcome(tg, async fn() {
      client.call(hang, ())
    })
    let f_stream = @Async.Fiber::fork_outcome(tg, async fn() {
      client.call_stream(hang_stream, ()).run_collect()
    })
    ignore(both_sent.wait())
    client.close()
    assert_true(client.is_closed())
    match f_unary.join() {
      ExitFailure(cause) =>
        assert_true(cause.find_fail() is Some(ClientError(Disconnected(_))))
      other =>
        fail("expected Disconnected for unary, got \{@debug.to_string(other)}")
    }
    match f_stream.join() {
      ExitFailure(cause) =>
        assert_true(cause.find_fail() is Some(ClientError(Disconnected(_))))
      other =>
        fail("expected Disconnected for stream, got \{@debug.to_string(other)}")
    }
    // New calls after close fail immediately
    assert_true(client.call(hang, ()) is Failure(ClientError(Disconnected(_))))
    assert_true(
      client.call_stream(hang_stream, ()).run_collect()
      is Failure(ClientError(Disconnected(_))),
    )
    // Eof was sent on close
    assert_true(sent.contains(@Rpc.FromClient::Eof))
  })
}

///|
async test "RpcClient does not fail new request started after connection defect and ignores late replies" {
  let ping = @Rpc.Rpc::make(
    "Ping",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let req1_sent : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let req2_sent : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let (client, write_from_server) = @Rpc.RpcClient::make_no_serialization(on_from_client=msg => {
    if msg is Request(env) {
      if env.id == @Rpc.RequestId::from_int64(1L) {
        ignore(req1_sent.succeed(()))
      } else if env.id == @Rpc.RequestId::from_int64(2L) {
        ignore(req2_sent.succeed(()))
      }
    }
  })
  @async.with_task_group(tg => {
    let f1 = @Async.Fiber::fork_outcome(tg, async fn() { client.call(ping, 1) })
    ignore(req1_sent.wait())
    // Deliver a server defect -> f1 dies with it (Effect
    // `clearEntries(Exit.die(defect))`)
    write_from_server(
      @Rpc.RpcMessage::response_defect(Json::string("conn-lost")),
    )
    match f1.join() {
      ExitFailure(cause) =>
        assert_true(cause.reasons is [Die({ message: "conn-lost", .. })])
      other => fail("expected Defect, got \{@debug.to_string(other)}")
    }
    // Late reply for request 1 is ignored without error
    write_from_server(
      Exit(
        request_id=@Rpc.RequestId::from_int64(1L),
        exit=Success(Json::number(99.0)),
      ),
    )
    // Subsequent request 2 succeeds cleanly
    let f2 = @Async.Fiber::fork_outcome(tg, async fn() { client.call(ping, 2) })
    ignore(req2_sent.wait())
    write_from_server(
      Exit(
        request_id=@Rpc.RequestId::from_int64(2L),
        exit=Success(Json::number(200.0)),
      ),
    )
    assert_eq(f2.join(), ExitSuccess(200))
  })
}

///|
async test "RpcClient isolates malformed stream chunk and interrupts server request" {
  let nums = @Rpc.Rpc::make_stream(
    "Nums",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let client_frames : Array[@Rpc.FromClient] = []
  let req_sent : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let (client, write_from_server) = @Rpc.RpcClient::make_no_serialization(
    on_from_client=msg => {
      client_frames.push(msg)
      if msg is Request(_) {
        ignore(req_sent.succeed(()))
      }
    },
    supports_ack=false,
  )
  @async.with_task_group(tg => {
    let f = @Async.Fiber::fork_outcome(tg, async fn() {
      client.call_stream(nums, ()).run_collect()
    })
    ignore(req_sent.wait())
    // Send valid chunk, then malformed chunk (string instead of int)
    write_from_server(
      Chunk(request_id=@Rpc.RequestId::from_int64(1L), values=[
        Json::number(1.0),
      ]),
    )
    write_from_server(
      Chunk(request_id=@Rpc.RequestId::from_int64(1L), values=[
        Json::string("not-an-int"),
      ]),
    )
    match f.join() {
      ExitFailure(cause) =>
        assert_true(cause.find_fail() is Some(ClientError(DecodeError(_))))
      other => fail("expected DecodeError, got \{@debug.to_string(other)}")
    }
    assert_true(
      client_frames.contains(
        Interrupt(request_id=@Rpc.RequestId::from_int64(1L)),
      ),
    )
  })
}

///|
async test "RpcClient fails request on empty HTTP response or premature stream close" {
  let ping = @Rpc.Rpc::make(
    "Ping",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let empty_router = @Http.HttpRouter::empty().post("/rpc", _req => {
    Success(@Http.HttpServerResponse::text("", status=200))
  })
  for ser in [@Rpc.RpcSerialization::json(), @Rpc.RpcSerialization::ndjson()] {
    let proto = @Rpc.RpcClient::make_protocol_http(
      url="http://localhost/rpc",
      http_client=empty_router.to_client(),
      serialization=ser,
      batch_max_size=1,
    )
    let client = @Rpc.RpcClient::make(proto)
    assert_true(client.call(ping, ()) is Failure(ClientError(ProtocolError(_))))
  }
}

///|
async test "Rpc client-to-server chunk streaming works over both duplex and HTTP" {
  let upload = @Rpc.Rpc::make(
    "UploadSum",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(upload)
  let handlers = @Rpc.RpcHandlers::empty().handle_client_stream(upload, async fn(
    stream,
    _ctx,
  ) {
    match stream.run_fold(0, (acc, x) => acc + x) {
      Success(total) =>
        if total < 0 {
          Failure("negative-sum")
        } else {
          Success(total)
        }
      _ => Failure("stream-read-failed")
    }
  })

  // 1. In-memory duplex live chunk streaming
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(group, handlers, tg)
    let s1 : @Stream.Stream[Int32, Unit] = @Stream.Stream::range(
      1,
      6,
      chunk_size=2,
    )
    assert_eq(client.call_client_stream(upload, s1), Success(15))
    let s_neg : @Stream.Stream[Int32, Unit] = @Stream.Stream::from_view(
      [-10, 2][:],
    )
    assert_eq(
      client.call_client_stream(upload, s_neg),
      Failure(RpcError("negative-sum")),
    )
  })

  // 2. HTTP NDJSON transport client-to-server streaming
  let http_client = @Rpc.RpcTest::make_http_client(
    group,
    handlers,
    path="/upload",
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let s2 : @Stream.Stream[Int32, Unit] = @Stream.Stream::from_view(
    [10, 20, 30][:],
  )
  assert_eq(http_client.call_client_stream(upload, s2), Success(60))
}

///|
test "RpcSerialization ndjson decodes multibyte UTF-8 split across byte chunks and enforces maxBufferSize" {
  let nd = @Rpc.RpcSerialization::ndjson()
  assert_eq(nd.content_type, "application/x-ndjson")
  let parser = nd.make_parser()
  // "こんにちは" (3-byte UTF-8 chars) inside a JSON string with newline
  let full_bytes = @utf8.encode("{\"msg\":\"こんにちは\"}\n")
  // Split right in the middle of the first 3-byte Hiragana character
  let part1_arr : Array[Byte] = []
  let part2_arr : Array[Byte] = []
  for i in 0..<full_bytes.length() {
    if i < 10 {
      part1_arr.push(full_bytes[i])
    } else {
      part2_arr.push(full_bytes[i])
    }
  }
  let out1 = parser.decode_bytes(Bytes::from_array(part1_arr))
  assert_eq(out1.length(), 0)
  let out2 = parser.decode_bytes(Bytes::from_array(part2_arr))
  assert_eq(out2.length(), 1)
  assert_eq(
    out2[0],
    Json::object(Map([("msg", Json::string("こんにちは"))])),
  )

  // Unbounded incomplete frame allowed when max_buffer_size <= 0
  let unbounded = @Rpc.RpcSerialization::make_ndjson(max_buffer_size=0).make_parser()
  assert_eq(unbounded.decode("{\"a\":"), [])
  assert_eq(unbounded.decode("1}\n"), [
    Json::object(Map([("a", Json::number(1.0))])),
  ])

  // nd_json_rpc forwards max_buffer_size
  let tiny_rpc = @Rpc.RpcSerialization::nd_json_rpc(max_buffer_size=4).make_parser()
  let mut hit_limit = false
  let _ = tiny_rpc.decode("{\"jsonrpc\":\"2.0\"") catch {
    MaxBufferSizeExceeded(max_buffer_size=4) => {
      hit_limit = true
      []
    }
    _ => []
  }
  assert_true(hit_limit)
}

///|
test "RpcSerialization json_rpc preserves id 0, empty string id, notifications, and skips non-objects in batch" {
  let jrpc = @Rpc.RpcSerialization::json_rpc().make_parser()

  // Preserve numeric id 0
  let req_zero = @Rpc.FromClient::Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_int64(0L),
      tag="Zero",
      payload=Json::null(),
    ),
  )
  let wire_zero = jrpc.encode_from_client(req_zero).unwrap()
  assert_eq(jrpc.decode_from_client(wire_zero), [req_zero])

  // Preserve empty string id ""
  let req_empty_id = @Rpc.FromClient::Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_string(""),
      tag="EmptyId",
      payload=Json::string("v"),
    ),
  )
  let wire_empty_id = jrpc.encode_from_client(req_empty_id).unwrap()
  assert_eq(jrpc.decode_from_client(wire_empty_id), [req_empty_id])

  // Notification encodes without id and decodes with is_notification=true
  let notif = @Rpc.FromClient::Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_int64(0L),
      tag="Notify",
      payload=Json::number(1.0),
      is_notification=true,
    ),
  )
  let wire_notif = jrpc.encode_from_client(notif).unwrap()
  assert_false(wire_notif.contains("\"id\""))
  // Like Effect, a decoded notification has the id "".
  let decoded_notif = @Rpc.FromClient::Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_string(""),
      tag="Notify",
      payload=Json::number(1.0),
      is_notification=true,
    ),
  )
  assert_eq(jrpc.decode_from_client(wire_notif), [decoded_notif])

  // Batch skips non-objects without losing valid requests
  let batch_raw = "[123, \"bad\", {\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"Ok\",\"params\":42}]"
  let decoded_batch = jrpc.decode_from_client(batch_raw)
  assert_eq(decoded_batch.length(), 1)
  assert_eq(
    decoded_batch[0],
    Request(
      @Rpc.RpcRequestEnvelope::make(
        id=@Rpc.RequestId::from_int64(7L),
        tag="Ok",
        payload=Json::number(42.0),
      ),
    ),
  )
}
