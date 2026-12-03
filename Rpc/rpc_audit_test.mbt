///|
fn[A, E] audit_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn[A, E] audit_err(out : @Concurrent.Outcome[A, E]) -> E raise {
  match out {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure outcome")
  }
}

///|
/// Run body under a generous live-clock bound; returns false on timeout.
async fn audit_within(ms : Int64, body : async () -> Unit) -> Bool noraise {
  let out : @Concurrent.Outcome[Unit, Unit] = @Async.timeout(
    @Concurrent.Duration::millis(ms),
    async fn() {
      body()
      Success(())
    },
  )
  out is Success(_)
}

///|
fn audit_echo_rpc() -> @Rpc.Rpc[String, String, String] {
  @Rpc.Rpc::make(
    "AuditEcho",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
}

///|
fn audit_words_rpc() -> @Rpc.Rpc[Int32, String, String] {
  @Rpc.Rpc::make_stream(
    "AuditWords",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
}

///|
fn audit_sum_rpc() -> @Rpc.Rpc[Int32, Int32, String] {
  @Rpc.Rpc::make(
    "AuditSum",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
}

///|
fn audit_group() -> @Rpc.RpcGroup {
  @Rpc.RpcGroup::empty()
  .add(audit_echo_rpc())
  .add(audit_words_rpc())
  .add(audit_sum_rpc())
}

///|
let audit_words : Array[String] = ["héllo", "→世界", "🎉 emoji", "plain"]

///|
fn audit_handlers() -> @Rpc.RpcHandlers {
  @Rpc.RpcHandlers::empty()
  .handle(audit_echo_rpc(), (s, _ctx) => {
    if s == "fail" {
      Failure("bad:\{s}")
    } else if s == "die" {
      Defect({ message: "boom:\{s}", location: "audit", })
    } else {
      Success("\{s}|\{s}")
    }
  })
  .handle_stream(audit_words_rpc(), (n, _ctx) => {
    if n < 0 {
      return @Stream.Stream::fail("negative")
    }
    let out : Array[String] = []
    for i in 0..<n {
      out.push(audit_words[i % audit_words.length()])
    }
    @Stream.Stream::from_array(out[:])
  })
  .handle_client_stream(audit_sum_rpc(), async fn(stream, _ctx) {
    let total : Ref[Int32] = { val: 0, }
    match
      stream.run_for_each(fn(n) {
        total.val = total.val + n
        Success(())
      }) {
      Success(_) => Success(total.val)
      _ => Failure("client stream failed")
    }
  })
}

///|
fn audit_server_from_socket(sock : @Net.Socket) -> @Net.SocketServer {
  @Net.SocketServer::make(
    @Net.SocketAddress::make("loopback", 0),
    (on_conn, conn_scope) => {
      on_conn(sock, conn_scope) catch {
        _ => ()
      }
      Success(())
    },
    close=() => sock.close(),
  )
}

///|
/// Wrap a socket so every read returns at most one byte (worst-case transport
/// fragmentation, splitting multi-byte UTF-8 sequences and binary frames).
fn audit_chop_socket(inner : @Net.Socket) -> @Net.Socket {
  let pending : Ref[Bytes] = { val: b"", }
  let pos : Ref[Int32] = { val: 0, }
  @Net.Socket::make(
    read=() => {
      if pos.val < pending.val.length() {
        let b = pending.val[pos.val]
        pos.val = pos.val + 1
        return Success(Some(Bytes::from_array([b])))
      }
      match inner.read() {
        Success(Some(chunk)) if chunk.length() > 1 => {
          pending.val = chunk
          pos.val = 1
          Success(Some(Bytes::from_array([chunk[0]])))
        }
        other => other
      }
    },
    write=bytes => inner.write(bytes),
    end=() => inner.end(),
    close=() => inner.close(),
    is_closed=() => inner.is_closed(),
  )
}

///|
fn audit_request(
  id : Int64,
  tag : String,
  payload : Json,
  is_notification~ : Bool = false,
) -> @Rpc.FromClient {
  @Rpc.FromClient::Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_int64(id),
      tag~,
      payload~,
      is_notification~,
    ),
  )
}

///|
async test "audit: socket server interrupts in-flight requests when the client disconnects" {
  let inf = @Rpc.Rpc::make_stream(
    "Inf",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let hang = @Rpc.Rpc::make(
    "Hang",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(inf).add(hang)
  let stream_done : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let unary_done : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let handlers = @Rpc.RpcHandlers::empty()
    .handle_stream(inf, (_req, _ctx) => {
      @Stream.Stream::callback(async fn(emitter) {
        defer ignore(stream_done.succeed(()))
        let mut i = 0
        while i < 100 && emitter.emit(i) {
          i += 1
        }
        let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
        ignore(gate.wait())
      })
    })
    .handle(hang, async fn(_req, _ctx) {
      defer ignore(unary_done.succeed(()))
      let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      ignore(gate.wait())
      Success(0)
    })
  let (client_sock, server_sock) = @Net.Socket::pair()
  let done = audit_within(10000L, async fn() {
    @async.with_task_group(tg => {
      let proto = @Rpc.RpcServer::make_protocol_socket_server(
        socket_server=audit_server_from_socket(server_sock),
        tg~,
      )
      let server = @Rpc.RpcServer::make(group, handlers, proto, tg)
      ignore(
        client_sock.write(
          @utf8.encode(
            "{\"_tag\":\"Request\",\"id\":\"1\",\"tag\":\"Inf\",\"payload\":null,\"headers\":[]}\n{\"_tag\":\"Request\",\"id\":\"2\",\"tag\":\"Hang\",\"payload\":null,\"headers\":[]}\n",
          ),
        ),
      )
      // The first chunk proves the stream is running (and now awaits an Ack).
      assert_true(client_sock.read() is Success(Some(_)))
      assert_eq(server.in_flight_count(), 2)
      client_sock.close()
      assert_true(stream_done.wait() is ExitSuccess(_))
      assert_true(unary_done.wait() is ExitSuccess(_))
      server.await_idle()
      assert_eq(server.in_flight_count(), 0)
    }) catch {
      err => fail("socket disconnect test raised: \{err}")
    }
  })
  assert_true(done)
}

///|
async test "audit: RpcServer::await_idle returns when its caller is cancelled" {
  let hang = @Rpc.Rpc::make(
    "Hang",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let handlers = @Rpc.RpcHandlers::empty().handle(hang, async fn(_req, _ctx) {
    let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    ignore(gate.wait())
    Success(0)
  })
  let server = @Rpc.RpcServer::make_no_serialization(
    @Rpc.RpcGroup::empty().add(hang),
    handlers,
    on_from_server=(_cid, _msg) => (),
  )
  @async.with_task_group(tg => {
    server.write(tg, 0, audit_request(1L, "Hang", Json::null()))
    assert_eq(server.in_flight_count(), 1)
    // Previously spun forever: join returned immediately under cancellation.
    let waited : @Concurrent.Outcome[Unit, Unit] = @Async.timeout(
      @Concurrent.Duration::millis(20L),
      async fn() {
        server.await_idle()
        Success(())
      },
    )
    assert_false(waited is Success(_))
    server.disconnect(0)
    server.await_idle()
    assert_eq(server.in_flight_count(), 0)
  })
}

///|
async test "audit: a request interrupted before its fiber starts still settles and answers" {
  let responses : Array[@Rpc.FromServer] = []
  let server = @Rpc.RpcServer::make_no_serialization(
    audit_group(),
    audit_handlers(),
    on_from_server=(_cid, msg) => responses.push(msg),
  )
  let done = audit_within(10000L, async fn() {
    @async.with_task_group(tg => {
      // Request and Interrupt arrive back to back (same transport batch).
      server.write(tg, 0, audit_request(7L, "AuditEcho", Json::string("x")))
      server.write(tg, 0, Interrupt(request_id=@Rpc.RequestId::from_int64(7L)))
      server.write(tg, 0, Eof)
      server.await_idle()
    }) catch {
      _ => ()
    }
  })
  assert_true(done)
  assert_eq(server.in_flight_count(), 0)
  let exits = responses.filter(m => m is Exit(..))
  assert_eq(exits.length(), 1)
  assert_true(
    exits[0]
    is Exit(request_id=Numeric(7L), exit=Failure([Interrupt(_)]) | Success(_)),
  )
}

///|
async test "audit: HTTP batch carrying Request then Interrupt completes" {
  let router = @Rpc.RpcServer::to_http_router(
    audit_group(),
    audit_handlers(),
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let parser = @Rpc.RpcSerialization::ndjson().make_parser()
  let body = parser
    .encode_from_client_batch([
      audit_request(1L, "AuditEcho", Json::string("a")),
      Interrupt(request_id=@Rpc.RequestId::from_int64(1L)),
      audit_request(2L, "AuditEcho", Json::string("b")),
    ])
    .unwrap()
  let text : Ref[String] = { val: "", }
  let done = audit_within(10000L, async fn() {
    let resp = router
      .to_client()
      .post(
        "http://localhost/rpc",
        body=@Http.HttpBody::text(body, content_type="application/x-ndjson"),
      )
    if resp is Success(r) && r.text() is Success(t) {
      text.val = t
    }
  })
  assert_true(done)
  let msgs = @Rpc.RpcSerialization::ndjson()
    .make_parser()
    .decode_from_server(text.val)
  assert_true(
    msgs.contains(
      Exit(
        request_id=@Rpc.RequestId::from_int64(2L),
        exit=Success(Json::string("b|b")),
      ),
    ),
  )
}

///|
async test "audit: concurrent notifications do not collide with each other or with request id 0" {
  let gated = @Rpc.Rpc::make(
    "Gated",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let ran : Array[Int32] = []
  let handlers = @Rpc.RpcHandlers::empty().handle(gated, async fn(n, _ctx) {
    guard gate.wait() is ExitSuccess(_) else {
      Interrupted(UserRequested("gate cancelled"))
    }
    ran.push(n)
    Success(n)
  })
  let responses : Array[@Rpc.FromServer] = []
  let server = @Rpc.RpcServer::make_no_serialization(
    @Rpc.RpcGroup::empty().add(gated),
    handlers,
    on_from_server=(_cid, msg) => responses.push(msg),
  )
  @async.with_task_group(tg => {
    server.write(
      tg,
      0,
      audit_request(0L, "Gated", Json::number(1.0), is_notification=true),
    )
    server.write(
      tg,
      0,
      audit_request(0L, "Gated", Json::number(2.0), is_notification=true),
    )
    server.write(tg, 0, audit_request(0L, "Gated", Json::number(3.0)))
    ignore(@Async.yield_now())
    assert_eq(server.in_flight_count(), 3)
    // Interrupting request id 0 must not touch the notifications.
    server.write(tg, 0, Interrupt(request_id=@Rpc.RequestId::from_int64(0L)))
    for _ in 0..<50 {
      if server.in_flight_count() == 2 {
        break
      }
      ignore(@Async.yield_now())
    }
    assert_eq(server.in_flight_count(), 2)
    ignore(gate.succeed(()))
    server.await_idle()
  })
  assert_eq(server.in_flight_count(), 0)
  ran.sort()
  assert_eq(ran, [1, 2])
  // Only the (interrupted) request is answered; notifications never are.
  assert_eq(responses.length(), 1)
  assert_true(
    responses[0] is Exit(request_id=Numeric(0L), exit=Failure([Interrupt(_)])),
  )
}

///|
async test "audit: socket client fails fast after an undecodable server frame" {
  let (client_sock, server_sock) = @Net.Socket::pair()
  let done = audit_within(10000L, async fn() {
    @async.with_task_group(tg => {
      let client = @Rpc.RpcClient::make(
        @Rpc.RpcClient::make_protocol_socket(socket=client_sock, tg~),
      )
      tg.spawn_bg(async fn() {
        // Fake server: answer the first request with garbage.
        ignore(server_sock.read())
        ignore(server_sock.write(@utf8.encode("this is not json\n")))
      })
      let first = audit_err(client.call(audit_echo_rpc(), "x"))
      assert_true(first is ClientError(DecodeError(..)))
      assert_true(client.is_closed())
      // Previously the reader had exited without marking the protocol closed,
      // so this call registered a pending entry nobody would ever complete.
      let second = audit_err(client.call(audit_echo_rpc(), "y"))
      assert_true(second is ClientError(Disconnected(..)))
      assert_true(client_sock.is_closed())
      server_sock.close()
    }) catch {
      err => fail("decode-failure test raised: \{err}")
    }
  })
  assert_true(done)
}

///|
async test "audit: socket client closes its socket when the peer goes away" {
  let (client_sock, server_sock) = @Net.Socket::pair()
  let done = audit_within(10000L, async fn() {
    @async.with_task_group(tg => {
      let client = @Rpc.RpcClient::make(
        @Rpc.RpcClient::make_protocol_socket(socket=client_sock, tg~),
      )
      tg.spawn_bg(async fn() {
        ignore(server_sock.read())
        server_sock.close()
      })
      let err = audit_err(client.call(audit_echo_rpc(), "x"))
      assert_true(err is ClientError(Disconnected(..)))
      assert_true(client.is_closed())
      assert_true(client_sock.is_closed())
      let again = audit_err(client.call(audit_echo_rpc(), "y"))
      assert_true(again is ClientError(Disconnected(..)))
    }) catch {
      err => fail("peer-close test raised: \{err}")
    }
  })
  assert_true(done)
}

///|
async test "audit: socket transport round-trips every serialization under 1-byte reads" {
  let formats : Array[(String, @Rpc.RpcSerialization)] = [
    ("ndjson", @Rpc.RpcSerialization::ndjson()),
    ("json", @Rpc.RpcSerialization::json()),
    ("json_rpc", @Rpc.RpcSerialization::json_rpc()),
    ("nd_json_rpc", @Rpc.RpcSerialization::nd_json_rpc()),
    ("schema_binary", @Rpc.RpcSerialization::schema_binary()),
  ]
  for entry in formats {
    let (name, ser) = entry
    let (client_raw, server_raw) = @Net.Socket::pair()
    let done = audit_within(20000L, async fn() {
      @async.with_task_group(tg => {
        let proto = @Rpc.RpcServer::make_protocol_socket_server(
          socket_server=audit_server_from_socket(audit_chop_socket(server_raw)),
          tg~,
          serialization=ser,
        )
        let _server = @Rpc.RpcServer::make(
          audit_group(),
          audit_handlers(),
          proto,
          tg,
        )
        let client = @Rpc.RpcClient::make(
          @Rpc.RpcClient::make_protocol_socket(
            socket=audit_chop_socket(client_raw),
            tg~,
            serialization=ser,
          ),
        )
        assert_eq(
          audit_ok(client.call(audit_echo_rpc(), "héllo→世界🎉")),
          "héllo→世界🎉|héllo→世界🎉",
        )
        assert_eq(
          audit_err(client.call(audit_echo_rpc(), "fail")),
          RpcError("bad:fail"),
        )
        assert_eq(
          audit_ok(client.call_stream(audit_words_rpc(), 6).run_collect()),
          ["héllo", "→世界", "🎉 emoji", "plain", "héllo", "→世界"],
        )
        // Client streams are not part of Effect's binary envelope.
        if !ser.is_binary() {
          assert_eq(
            audit_ok(
              client.call_client_stream(
                audit_sum_rpc(),
                (
                  @Stream.Stream::from_array([1, 2, 3, 4][:]) :
                  @Stream.Stream[Int32, String]),
              ),
            ),
            10,
          )
        }
        client.close()
      }) catch {
        err => fail("\{name}: raised \{err}")
      }
    })
    if !done {
      fail("\{name}: socket round trip timed out")
    }
  }
}

///|
fn audit_json(s : String) -> Json raise {
  @json.parse(s)
}

///|
fn audit_obj_field(j : Json, key : String) -> Json? {
  match j {
    Object(o) => o.get(key)
    _ => None
  }
}

///|
fn audit_error_code(j : Json) -> Int32? {
  match audit_obj_field(j, "error") {
    Some(Object(e)) =>
      match e.get("code") {
        Some(Number(n, ..)) => Some(n.to_int())
        _ => None
      }
    _ => None
  }
}

///|
test "audit: JSON-RPC decodes Effect defects, unattributable errors, and plain error objects" {
  let p = @Rpc.RpcSerialization::json_rpc().make_parser()
  // Effect's encoder emits defects with a non-null id (-32603) and _tag Defect.
  assert_eq(
    p.decode_from_server(
      "{\"jsonrpc\":\"2.0\",\"id\":-32603,\"error\":{\"_tag\":\"Defect\",\"code\":1,\"message\":\"A defect occurred\",\"data\":\"boom\"}}",
    ),
    [Defect(Json::string("boom"))],
  )
  // An error that cannot be attributed to a request is, as in Effect, an
  // Exit for request id "" (which no call waits for).
  let parse_err = p.decode_from_server(
    "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}",
  )
  assert_true(
    parse_err is [Exit(request_id=Text(""), exit=Failure([Fail(Object(_))]))],
  )
  // Plain JSON-RPC peers: the whole error object (code included) is kept.
  let plain = p.decode_from_server(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}",
  )
  assert_eq(plain, [
    Exit(
      request_id=@Rpc.RequestId::from_int64(4L),
      exit=Failure([
        Fail(
          Json::object(
            Map([
              ("code", Json::number(-32601.0)),
              ("message", Json::string("Method not found")),
            ]),
          ),
        ),
      ]),
    ),
  ])
  // A null error is not a failure.
  assert_eq(
    p.decode_from_server(
      "{\"jsonrpc\":\"2.0\",\"id\":\"a\",\"result\":3,\"error\":null}",
    ),
    [
      Exit(
        request_id=@Rpc.RequestId::from_string("a"),
        exit=Success(Json::number(3.0)),
      ),
    ],
  )
}

///|
test "audit: JSON-RPC responses follow Effect's error encoding" {
  let p = @Rpc.RpcSerialization::json_rpc().make_parser()
  let enc = fn(m : @Rpc.FromServer) -> Json raise {
    audit_json(p.encode_from_server(m).unwrap())
  }
  // Protocol defects are encoded as Effect does (id -32603, code 1, _tag
  // Defect) and round-trip.
  let defect = enc(Defect(Json::string("socket reset")))
  assert_eq(audit_obj_field(defect, "id"), Some(Json::number(-32603.0)))
  assert_eq(audit_error_code(defect), Some(1))
  assert_eq(p.decode_from_server(defect.stringify()), [
    Defect(Json::string("socket reset")),
  ])
  // Wire decode failures map to Parse error / Invalid Request.
  let parse = enc(
    Defect(
      Json::string(
        @Rpc.RpcSerializationError::JsonDecodeError(message="x").message(),
      ),
    ),
  )
  assert_eq(audit_error_code(parse), Some(-32700))
  let nd_parse = enc(
    Defect(
      Json::string(
        @Rpc.RpcSerializationError::NdjsonDecodeError(message="x").message(),
      ),
    ),
  )
  assert_eq(audit_error_code(nd_parse), Some(-32700))
  // Typed failures follow Effect: code/message of the error object.
  let typed = enc(
    Exit(
      request_id=@Rpc.RequestId::from_int64(1L),
      exit=Failure([
        Fail(
          Json::object(
            Map([
              ("code", Json::number(42.0)),
              ("message", Json::string("nope")),
            ]),
          ),
        ),
      ]),
    ),
  )
  assert_eq(audit_error_code(typed), Some(42))
  assert_eq(audit_obj_field(typed, "id"), Some(Json::number(1.0)))
  let unknown = enc(
    @Rpc.RpcMessage::response_exit_die(
      @Rpc.RequestId::from_int64(2L),
      Json::string("Unknown request tag: Nope"),
    ),
  )
  // Effect: code 0 when the cause has no typed failure with a code.
  assert_eq(audit_error_code(unknown), Some(0))
  let died = enc(
    @Rpc.RpcMessage::response_exit_die(
      @Rpc.RequestId::from_int64(3L),
      Json::string("kaboom"),
    ),
  )
  assert_eq(audit_error_code(died), Some(0))
  // Every failure still round-trips its full cause.
  assert_eq(p.decode_from_server(died.stringify()), [
    Exit(
      request_id=@Rpc.RequestId::from_int64(3L),
      exit=Failure([Die(Json::string("kaboom"))]),
    ),
  ])
}

///|
test "audit: JSON-RPC batch responses are released together (one array, or one line each)" {
  for
    ser in [
      @Rpc.RpcSerialization::json_rpc(),
      @Rpc.RpcSerialization::nd_json_rpc(),
    ] {
    let p = ser.make_parser()
    let batch = "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"A\",\"params\":1},{\"jsonrpc\":\"2.0\",\"method\":\"N\",\"params\":0},{\"jsonrpc\":\"2.0\",\"id\":\"two\",\"method\":\"B\",\"params\":2}]\n"
    let decoded = p.decode_from_client(batch)
    assert_eq(decoded.length(), 3)
    assert_true(decoded[1] is Request({ is_notification: true, .. }))
    // First Exit of the batch is held back ...
    assert_eq(
      p.encode_from_server(
        Exit(
          request_id=@Rpc.RequestId::from_string("two"),
          exit=Success(Json::number(20.0)),
        ),
      ),
      None,
    )
    // ... chunks are not part of the batch bookkeeping ...
    assert_true(
      p.encode_from_server(
        Chunk(request_id=@Rpc.RequestId::from_int64(1L), values=[]),
      )
      is Some(_),
    )
    // ... and the last Exit releases both as a single array.
    let out = p
      .encode_from_server(
        Exit(
          request_id=@Rpc.RequestId::from_int64(1L),
          exit=Success(Json::number(10.0)),
        ),
      )
      .unwrap()
    // nd_json_rpc writes each response of the batch on its own line (Effect).
    let items = if ser.includes_framing {
      let parsed : Array[Json] = []
      for line in out.trim_end(chars="\n").split("\n") {
        parsed.push(audit_json(line.to_owned()))
      }
      parsed
    } else {
      match audit_json(out) {
        Array(items) => items
        other => fail("expected batch array, got \{other.stringify()}")
      }
    }
    assert_eq(items.length(), 2)
    assert_eq(audit_obj_field(items[0], "id"), Some(Json::string("two")))
    assert_eq(audit_obj_field(items[1], "id"), Some(Json::number(1.0)))
    // The client side splits batch arrays back into messages.
    let client = ser.make_parser()
    assert_eq(client.decode_from_server(out).length(), 2)
    // A request outside any batch is answered on its own.
    ignore(
      p.decode_from_client(
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"A\",\"params\":1}\n",
      ),
    )
    let single = p
      .encode_from_server(
        Exit(
          request_id=@Rpc.RequestId::from_int64(9L),
          exit=Success(Json::null()),
        ),
      )
      .unwrap()
    assert_true(audit_json(single) is Object(_))
  }
}

///|
test "audit: JSON-RPC reports malformed batch members via on_decode_error" {
  for
    ser in [
      @Rpc.RpcSerialization::json_rpc(),
      @Rpc.RpcSerialization::nd_json_rpc(),
    ] {
    let errors : Array[@Rpc.RpcSerializationError] = []
    let p = ser.make_parser(on_decode_error=e => errors.push(e))
    let decoded = p.decode_from_client(
      "[1,{\"jsonrpc\":\"2.0\",\"id\":3},{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"Ok\",\"params\":null}]\n",
    )
    assert_eq(decoded.length(), 1)
    assert_true(decoded[0] is Request({ tag: "Ok", .. }))
    assert_eq(errors.length(), 2)
    for e in errors {
      assert_true(e.message().contains("Invalid Request"))
    }
    errors.clear()
    assert_eq(p.decode_from_client("[]\n"), [])
    assert_eq(errors.length(), 1)
    // Without a hook every object decodes (Effect): one without a method is
    // read as a response, which a server rejects as an unknown request tag.
    let strict = ser.make_parser()
    assert_eq(strict.decode_from_client("[1, 2]\n"), [])
    assert_eq(strict.decode_from_client("{\"jsonrpc\":\"2.0\",\"id\":1}\n"), [
      Unexpected({
        "_tag": "Exit",
        "requestId": 1,
        "exit": { "_tag": "Success" },
      }),
    ])
  }
}

///|
async test "audit: JSON-RPC over HTTP answers batches, notifications and malformed input per spec" {
  let router = @Rpc.RpcServer::to_http_router(
    audit_group(),
    audit_handlers(),
    serialization=@Rpc.RpcSerialization::json_rpc(),
  )
  let http = router.to_client()
  let post = async fn(body : String) -> (Int32, String) noraise {
    match
      http.post(
        "http://localhost/rpc",
        body=@Http.HttpBody::text(body, content_type="application/json"),
      ) {
      Success(r) =>
        match r.text() {
          Success(t) => (r.status, t)
          _ => (r.status, "")
        }
      _ => (-1, "")
    }
  }
  // Batch: two requests (one for an unknown method) and a notification.
  let (st, body) = post(
    "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"AuditEcho\",\"params\":\"a\"},{\"jsonrpc\":\"2.0\",\"method\":\"AuditEcho\",\"params\":\"n\"},{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"Nope\",\"params\":null}]",
  )
  assert_eq(st, 200)
  match audit_json(body) {
    Array(items) => {
      assert_eq(items.length(), 2)
      let by_id : Map[String, Json] = Map([])
      for item in items {
        if audit_obj_field(item, "id") is Some(id) {
          by_id[id.stringify()] = item
        }
      }
      assert_eq(
        audit_obj_field(by_id.get("1").unwrap(), "result"),
        Some(Json::string("a|a")),
      )
      assert_eq(audit_error_code(by_id.get("2").unwrap()), Some(0))
    }
    other => fail("expected batch response, got \{other.stringify()}")
  }
  // Only notifications: nothing to answer.
  let (st_n, body_n) = post(
    "[{\"jsonrpc\":\"2.0\",\"method\":\"AuditEcho\",\"params\":\"n\"}]",
  )
  assert_eq(st_n, 200)
  assert_eq(body_n, "")
  // Empty batch: a single Invalid Request error with id null.
  let (_, body_e) = post("[]")
  let empty_err = audit_json(body_e)
  assert_eq(audit_error_code(empty_err), Some(-32600))
  assert_eq(audit_obj_field(empty_err, "id"), Some(Json::null()))
  // Batch of junk: one Invalid Request per member.
  let (_, body_j) = post("[1,2]")
  match audit_json(body_j) {
    Array(items) => {
      assert_eq(items.length(), 2)
      for item in items {
        assert_eq(audit_error_code(item), Some(-32600))
      }
    }
    other => fail("expected error array, got \{other.stringify()}")
  }
  // A valid member is still served next to an invalid one.
  let (_, body_m) = post(
    "[{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"AuditEcho\",\"params\":\"m\"},5]",
  )
  match audit_json(body_m) {
    Array(items) => {
      assert_eq(items.length(), 2)
      assert_true(items.iter().any(i => audit_error_code(i) == Some(-32600)))
      assert_true(
        items
        .iter()
        .any(i => audit_obj_field(i, "result") == Some(Json::string("m|m"))),
      )
    }
    other => fail("expected mixed array, got \{other.stringify()}")
  }
  // Unparseable JSON: Parse error with id null.
  let (st_p, body_p) = post("{\"jsonrpc\":")
  assert_eq(st_p, 400)
  let parse_err = audit_json(body_p)
  assert_eq(audit_error_code(parse_err), Some(-32700))
  assert_eq(audit_obj_field(parse_err, "id"), Some(Json::null()))
}

///|
async test "audit: JSON-RPC HTTP client round trip uses batching transparently" {
  let client = @Rpc.RpcTest::make_http_client(
    audit_group(),
    audit_handlers(),
    serialization=@Rpc.RpcSerialization::json_rpc(),
    batch_max_size=8,
  )
  let both : @Concurrent.Outcome[
    (
      @Concurrent.Outcome[String, @Rpc.RpcCallError[String]],
      @Concurrent.Outcome[String, @Rpc.RpcCallError[String]],
    ),
    Unit,
  ] = @Async.all2(async fn() { Success(client.call(audit_echo_rpc(), "p")) }, async fn() {
    Success(client.call(audit_echo_rpc(), "fail"))
  })
  let (a, b) = audit_ok(both)
  assert_eq(a, Success("p|p"))
  assert_eq(b, Failure(RpcError("bad:fail")))
}

///|
fn audit_text_gen() -> @Testing.Gen[String] {
  @Testing.Gen::string_of(
    @Testing.Gen::frequency([
      (6, @Testing.Gen::char_range(0x20, 0x7E)),
      (
        1,
        @Testing.Gen::one_of(
          ['é', '→', '世', '界', '🎉', '\n', '"', '\\'][:],
        ),
      ),
    ]),
    max_len=24,
  )
}

///|
fn audit_id_gen() -> @Testing.Gen[@Rpc.RequestId] {
  @Testing.Gen::frequency([
    (
      2,
      @Testing.Gen::int_between(0, 100000).map(n => {
        @Rpc.RequestId::from_int64(n.to_int64())
      }),
    ),
    (
      1,
      @Testing.Gen::string_of(@Testing.Gen::char_range(0x61, 0x7A), max_len=6).map(s => {
          @Rpc.RequestId::from_string(s)
        },
      ),
    ),
  ])
}

///|
fn audit_server_frame_gen() -> @Testing.Gen[@Rpc.FromServer] {
  @Testing.Gen::zip3(
    @Testing.Gen::int_between(0, 3),
    audit_id_gen(),
    audit_text_gen(),
  ).map(t => {
    let (kind, id, text) = t
    match kind {
      0 => @Rpc.FromServer::Chunk(request_id=id, values=[Json::string(text)])
      1 => Exit(request_id=id, exit=Success(Json::string(text)))
      2 => Exit(request_id=id, exit=Failure([Fail(Json::string(text))]))
      _ => Pong
    }
  })
}

///|
fn audit_client_frame_gen() -> @Testing.Gen[@Rpc.FromClient] {
  @Testing.Gen::zip3(
    @Testing.Gen::int_between(0, 5),
    audit_id_gen(),
    audit_text_gen(),
  ).map(t => {
    let (kind, id, text) = t
    match kind {
      0 | 1 =>
        @Rpc.FromClient::Request(
          @Rpc.RpcRequestEnvelope::make(
            id~,
            tag="Tag\{kind}",
            payload=Json::object(
              Map([("text", Json::string(text)), ("n", Json::number(7.0))]),
            ),
            headers=[("x-text", text)],
          ),
        )
      2 => Ack(request_id=id)
      3 => Interrupt(request_id=id)
      4 => ClientChunk(request_id=id, values=[Json::string(text)])
      _ => ClientEnd(request_id=id)
    }
  })
}

///|
/// A binary serialization carries schema-dependent holes as SchemaBinary
/// bytes (base64 strings, `ExitEncoded::Hole`); stand-in bytes are enough for
/// the envelope round trips.
fn audit_hole(text : String) -> Json {
  Json::string(@Encoding.Base64::encode(@utf8.encode(text)[:]))
}

///|
fn audit_server_holes(
  ser : @Rpc.RpcSerialization,
  msg : @Rpc.FromServer,
) -> @Rpc.FromServer {
  guard ser.is_binary() else { msg }
  match msg {
    Chunk(request_id~, values~) =>
      Chunk(request_id~, values=[audit_hole(Json::array(values).stringify())])
    Exit(request_id~, exit~) =>
      Exit(request_id~, exit=Hole(@utf8.encode(exit.to_json().stringify())))
    other => other
  }
}

///|
fn audit_client_holes(
  ser : @Rpc.RpcSerialization,
  msg : @Rpc.FromClient,
) -> @Rpc.FromClient {
  guard ser.is_binary() else { msg }
  match msg {
    Request(env) =>
      Request({ ..env, payload: audit_hole(env.payload.stringify()), })
    ClientChunk(..) | ClientEnd(..) => Ping
    other => other
  }
}

///|
/// Split \`bytes\` at the given cut points (taken modulo the length).
fn audit_split(bytes : Bytes, cuts : Array[Int32]) -> Array[Bytes] {
  let n = bytes.length()
  if n == 0 {
    return []
  }
  let points : Array[Int32] = cuts.map(c => c % n)
  points.sort()
  let out : Array[Bytes] = []
  let mut start = 0
  for p in points {
    if p > start {
      out.push(bytes[start:p].to_owned())
      start = p
    }
  }
  out.push(bytes[start:n].to_owned())
  out
}

///|
test "audit: framed parsers reassemble server frames across arbitrary split points" {
  let formats : Array[(String, @Rpc.RpcSerialization)] = [
    ("ndjson", @Rpc.RpcSerialization::ndjson()),
    ("nd_json_rpc", @Rpc.RpcSerialization::nd_json_rpc()),
    ("schema_binary", @Rpc.RpcSerialization::schema_binary()),
  ]
  let gen = @Testing.Gen::zip(
    @Testing.Gen::non_empty_array_of(audit_server_frame_gen(), max_len=6),
    @Testing.Gen::array_of(@Testing.Gen::int_between(0, 4096), max_len=8),
  )
  for entry in formats {
    let (name, ser) = entry
    let report = @Testing.check(gen, runs=120, seed=0xA0D1_7001UL, input => {
      let (raw_frames, cuts) = input
      let frames = raw_frames.map(m => audit_server_holes(ser, m))
      let wire = match
        ser.make_parser().encode_from_server_batch_bytes(frames) {
        Some(b) => b
        None => return false
      }
      let decoder = ser.make_parser()
      let got : Array[@Rpc.FromServer] = []
      for piece in audit_split(wire, cuts) {
        let msgs = decoder.decode_from_server_bytes(piece) catch {
          _ => return false
        }
        for m in msgs {
          got.push(m)
        }
      }
      got == frames
    })
    if !report.is_passed() {
      fail("\{name}: split reassembly failed: \{report}")
    }
  }
}

///|
test "audit: every serialization round-trips client and server frames" {
  let formats : Array[(String, @Rpc.RpcSerialization)] = [
    ("json", @Rpc.RpcSerialization::json()),
    ("ndjson", @Rpc.RpcSerialization::ndjson()),
    ("json_rpc", @Rpc.RpcSerialization::json_rpc()),
    ("nd_json_rpc", @Rpc.RpcSerialization::nd_json_rpc()),
    ("schema_binary", @Rpc.RpcSerialization::schema_binary()),
  ]
  for entry in formats {
    let (name, ser) = entry
    let client_report = @Testing.check(
      audit_client_frame_gen(),
      runs=150,
      seed=0xA0D1_7002UL,
      raw => {
        let msg = audit_client_holes(ser, raw)
        let enc = ser.make_parser()
        let dec = ser.make_parser()
        match enc.encode_from_client_bytes(msg) {
          Some(b) =>
            (dec.decode_from_client_bytes(b) catch { _ => [] }) == [msg]
          None => false
        }
      },
    )
    if !client_report.is_passed() {
      fail("\{name}: client frame round trip failed: \{client_report}")
    }
    let server_report = @Testing.check(
      audit_server_frame_gen(),
      runs=150,
      seed=0xA0D1_7003UL,
      raw => {
        let msg = audit_server_holes(ser, raw)
        let enc = ser.make_parser()
        let dec = ser.make_parser()
        match enc.encode_from_server(msg) {
          Some(s) => (dec.decode_from_server(s) catch { _ => [] }) == [msg]
          None => false
        }
      },
    )
    if !server_report.is_passed() {
      fail("\{name}: server frame round trip failed: \{server_report}")
    }
  }
}

///|
async test "audit: cancelling a blocked streaming call interrupts the server stream" {
  let slow = @Rpc.Rpc::make_stream(
    "Slow",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let transports = ["duplex", "socket"]
  for transport in transports {
    let finalized : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    let handlers = @Rpc.RpcHandlers::empty().handle_stream(slow, (_req, _ctx) => {
      @Stream.Stream::callback(async fn(emitter) {
        defer ignore(finalized.succeed(()))
        ignore(emitter.emit(1))
        let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
        ignore(gate.wait())
      })
    })
    let group = @Rpc.RpcGroup::empty().add(slow)
    let done = audit_within(10000L, async fn() {
      @async.with_task_group(tg => {
        let (client, server) = if transport == "duplex" {
          let responses : Ref[(@Rpc.FromServer) -> Unit] = { val: _ => (), }
          let server = @Rpc.RpcServer::make_no_serialization(group, handlers, on_from_server=(
            _cid,
            msg,
          ) => (responses.val)(msg))
          let (client, write) = @Rpc.RpcClient::make_no_serialization(on_from_client=msg => {
            server.write(tg, 0, msg)
          })
          responses.val = write
          (client, server)
        } else {
          let (client_raw, server_raw) = @Net.Socket::pair()
          let proto = @Rpc.RpcServer::make_protocol_socket_server(
            socket_server=audit_server_from_socket(server_raw),
            tg~,
          )
          let server = @Rpc.RpcServer::make(group, handlers, proto, tg)
          let client = @Rpc.RpcClient::make(
            @Rpc.RpcClient::make_protocol_socket(socket=client_raw, tg~),
          )
          (client, server)
        }
        let seen : Array[Int32] = []
        let first : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
        let call = tg.spawn(() => {
          client
          .call_stream(slow, ())
          .run_for_each(fn(v) {
            seen.push(v)
            ignore(first.succeed(()))
            Success(())
          })
        })
        // cancel only after the first element arrived, so the test does not
        // depend on how fast a loaded machine delivers it
        assert_true(first.wait() is ExitSuccess(_))
        call.cancel()
        let out = call.wait() catch { _ => Success(()) }
        ignore(out)
        assert_eq(seen, [1])
        assert_true(finalized.wait() is ExitSuccess(_))
        server.await_idle()
        assert_eq(server.in_flight_count(), 0)
        client.close()
      }) catch {
        err => fail("\{transport}: raised \{err}")
      }
    })
    if !done {
      fail(
        "\{transport}: client-side stream cancellation did not reach the server",
      )
    }
  }
}

///|
async test "audit: server-side stream failures and defects reach the client after earlier items" {
  let failing = @Rpc.Rpc::make_stream(
    "Failing",
    payload=@Schema.Schema::bool(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let handlers = audit_handlers().handle_stream(failing, (die, _ctx) => {
    @Stream.Stream::callback(async fn(emitter) {
      ignore(emitter.emit(1))
      ignore(emitter.emit(2))
      if die {
        emitter.fail_cause(
          @Concurrent.Cause::die({ message: "stream-boom", location: "audit", }),
        )
      } else {
        emitter.fail("stream-failed")
      }
    })
  })
  let group = audit_group().add(failing)
  @async.with_task_group(tg => {
    let (client_raw, server_raw) = @Net.Socket::pair()
    let proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=audit_server_from_socket(server_raw),
      tg~,
    )
    let _server = @Rpc.RpcServer::make(group, handlers, proto, tg)
    let clients : Array[(String, @Rpc.RpcClient)] = [
      ("duplex", @Rpc.RpcTest::make_client(group, handlers, tg)),
      (
        "socket",
        @Rpc.RpcClient::make(
          @Rpc.RpcClient::make_protocol_socket(socket=client_raw, tg~),
        ),
      ),
      ("http", @Rpc.RpcTest::make_http_client(group, handlers)),
    ]
    for entry in clients {
      let (name, client) = entry
      for die in [false, true] {
        let seen : Array[Int32] = []
        let out = client
          .call_stream(failing, die)
          .run_for_each(fn(v) {
            seen.push(v)
            Success(())
          })
        assert_eq(seen, [1, 2])
        if die {
          match out {
            Defect(d) =>
              if !d.message.contains("stream-boom") {
                fail("\{name}: unexpected defect \{d}")
              }
            _ => fail("\{name}: expected stream defect")
          }
        } else {
          assert_eq(out, Failure(RpcError("stream-failed")))
        }
      }
      // Unary defects propagate with their message too.
      match client.call(audit_echo_rpc(), "die") {
        Defect(d) =>
          if !d.message.contains("boom:die") {
            fail("\{name}: unexpected unary defect \{d}")
          }
        _ => fail("\{name}: expected unary defect")
      }
      client.close()
    }
  }) catch {
    err => fail("defect propagation raised: \{err}")
  }
}
