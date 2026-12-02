///|
fn[A, E] w4_expect_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn[A, E] w4_expect_err(out : @Concurrent.Outcome[A, E]) -> E raise {
  match out {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure outcome")
  }
}

///|
priv struct W4EchoReq {
  message : String
  repeat : Int32
}

///|
#derive(Eq, @debug.Debug)
priv struct W4EchoRes {
  output : String
  header_val : String
}

///|
#derive(Eq, @debug.Debug)
priv struct W4RpcErr {
  code : String
  detail : String
}

///|
fn w4_echo_req_schema() -> @Schema.Schema[W4EchoReq] {
  @Schema.Schema::struct2(
    @Schema.Field::required("message", @Schema.Schema::string()),
    @Schema.Field::required("repeat", @Schema.Schema::int()),
    build=(message, repeat) => { message, repeat, },
    deconstruct=r => (r.message, r.repeat),
  )
}

///|
fn w4_echo_res_schema() -> @Schema.Schema[W4EchoRes] {
  @Schema.Schema::struct2(
    @Schema.Field::required("output", @Schema.Schema::string()),
    @Schema.Field::required("headerVal", @Schema.Schema::string()),
    build=(output, header_val) => { output, header_val, },
    deconstruct=r => (r.output, r.header_val),
  )
}

///|
fn w4_rpc_err_schema() -> @Schema.Schema[W4RpcErr] {
  @Schema.Schema::struct2(
    @Schema.Field::required("code", @Schema.Schema::string()),
    @Schema.Field::required("detail", @Schema.Schema::string()),
    build=(code, detail) => { code, detail, },
    deconstruct=e => (e.code, e.detail),
  )
}

///|
fn w4_echo_rpc() -> @Rpc.Rpc[W4EchoReq, W4EchoRes, W4RpcErr] {
  @Rpc.Rpc::make(
    "W4Echo",
    payload=w4_echo_req_schema(),
    success=w4_echo_res_schema(),
    error=w4_rpc_err_schema(),
  )
}

///|
fn w4_count_stream_rpc() -> @Rpc.Rpc[Int32, Int32, W4RpcErr] {
  @Rpc.Rpc::make_stream(
    "W4Count",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=w4_rpc_err_schema(),
  )
}

///|
fn w4_sum_upload_rpc() -> @Rpc.Rpc[Int32, Int32, W4RpcErr] {
  @Rpc.Rpc::make(
    "W4SumUpload",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=w4_rpc_err_schema(),
  )
}

///|
fn w4_make_group() -> @Rpc.RpcGroup {
  @Rpc.RpcGroup::empty()
  .add(w4_echo_rpc())
  .add(w4_count_stream_rpc())
  .add(w4_sum_upload_rpc())
}

///|
fn w4_make_handlers() -> @Rpc.RpcHandlers {
  @Rpc.RpcHandlers::empty()
  .handle(w4_echo_rpc(), fn(req, ctx) {
    if req.repeat < 0 {
      return Failure({ code: "NEG_REPEAT", detail: req.message, })
    }
    let sb = StringBuilder()
    for _ in 0..<req.repeat {
      sb.write_string(req.message)
    }
    Success({
      output: sb.to_string(),
      header_val: ctx.header("x-trace-tag").unwrap_or("none"),
    })
  })
  .handle_stream(w4_count_stream_rpc(), fn(limit, _ctx) {
    if limit < 0 {
      return @Stream.Stream::fail({ code: "NEG_LIMIT", detail: "bad limit", })
    }
    let items : Array[Int32] = []
    for i in 1..<=limit {
      items.push(i)
    }
    @Stream.Stream::from_array(items[:])
  })
  .handle_client_stream(w4_sum_upload_rpc(), async fn(stream, _ctx) {
    let total : Ref[Int32] = { val: 0, }
    match
      stream.run_for_each(fn(n) {
        total.val = total.val + n
        Success(())
      }) {
      Success(_) => Success(total.val)
      Failure(err) | FailureWithCleanup(err, _) =>
        Failure({ code: "CLIENT_STREAM", detail: err.message(), })
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  })
}

///|
fn w4_socket_server_from_single(sock : @Net.Socket) -> @Net.SocketServer {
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
// 1. RpcSerialization::schema_binary byte-level + split-byte incremental framing
test "wave4: RpcSerialization::schema_binary encodes and decodes client and server frames across split byte chunks" {
  let ser = @Rpc.RpcSerialization::schema_binary()
  assert_eq(ser.content_type, "application/vnd.effect.rpc+schema-binary")
  assert_true(ser.includes_framing)
  assert_true(ser.is_binary())

  let enc = ser.make_parser()
  let dec = ser.make_parser()
  let client_frames : Array[@Rpc.FromClient] = [
    @Rpc.FromClient::Request(
      @Rpc.RpcRequestEnvelope::make(
        id=@Rpc.RequestId::from_int64(7L),
        tag="W4Echo",
        payload=Json::object(
          Map([("message", Json::string("hi")), ("repeat", Json::number(2.0))]),
        ),
        headers=[("x-trace-tag", "bin-1")],
      ),
    ),
    @Rpc.FromClient::Ack(request_id=@Rpc.RequestId::from_int64(7L)),
    @Rpc.FromClient::ClientChunk(request_id=@Rpc.RequestId::from_int64(8L), values=[
      Json::number(10.0),
      Json::number(20.0),
    ]),
    @Rpc.FromClient::ClientEnd(request_id=@Rpc.RequestId::from_int64(8L)),
    @Rpc.FromClient::Interrupt(request_id=@Rpc.RequestId::from_int64(9L)),
    @Rpc.FromClient::Ping,
    @Rpc.FromClient::Eof,
  ]
  let wire_bytes = match enc.encode_from_client_batch_bytes(client_frames[:]) {
    Some(b) => b
    None => fail("expected binary encoded batch")
  }
  // Feed 1 byte at a time to verify stateful incremental binary framing.
  let decoded_client : Array[@Rpc.FromClient] = []
  for i in 0..<wire_bytes.length() {
    let single = Bytes::from_array([wire_bytes[i]])
    for m in dec.decode_from_client_bytes(single) {
      decoded_client.push(m)
    }
  }
  assert_eq(decoded_client, client_frames)

  let server_frames : Array[@Rpc.FromServer] = [
    @Rpc.FromServer::Pong,
    @Rpc.FromServer::Chunk(request_id=@Rpc.RequestId::from_int64(7L), values=[
      Json::number(1.0),
      Json::number(2.0),
    ]),
    @Rpc.FromServer::Exit(
      request_id=@Rpc.RequestId::from_int64(7L),
      exit=@Rpc.ExitEncoded::Success(Json::string("ok")),
    ),
    @Rpc.FromServer::Exit(
      request_id=@Rpc.RequestId::from_int64(8L),
      exit=@Rpc.ExitEncoded::Failure([
        @Rpc.CauseEntryEncoded::Fail(Json::string("boom")),
      ]),
    ),
    @Rpc.FromServer::Defect(Json::string("bad frame")),
  ]
  let server_bytes = match
    enc.encode_from_server_batch_bytes(server_frames[:]) {
    Some(b) => b
    None => fail("expected binary encoded server batch")
  }
  let decoded_server = dec.decode_from_server_bytes(server_bytes)
  assert_eq(decoded_server, server_frames)
}

///|
// 2. RpcSerialization::schema_binary string Base64 fallback, dictionary compression, and max_frame_size
test "wave4: RpcSerialization::schema_binary supports string fallback, dictionary compression, and max_frame_size" {
  let ser = @Rpc.RpcSerialization::schema_binary()
  let parser = ser.make_parser()
  let req = @Rpc.FromClient::Request(
    @Rpc.RpcRequestEnvelope::make(
      id=@Rpc.RequestId::from_string("req-b64"),
      tag="W4Echo",
      payload=Json::string("hello"),
    ),
  )
  let wire_str = match parser.encode_from_client(req) {
    Some(s) => s
    None => fail("expected base64 wire string")
  }
  assert_eq(parser.decode_from_client(wire_str), [req])

  // Dictionary mode compresses repeated keys/strings and round-trips losslessly.
  let plain_ser = @Rpc.RpcSerialization::schema_binary(dictionary=false)
  let dict_ser = @Rpc.RpcSerialization::schema_binary(dictionary=true)
  let repeated : Array[@Rpc.FromClient] = []
  for i in 1..<=6 {
    repeated.push(
      @Rpc.FromClient::Request(
        @Rpc.RpcRequestEnvelope::make(
          id=@Rpc.RequestId::from_int64(i.to_int64()),
          tag="VeryLongRepeatedProcedureName",
          payload=Json::object(
            Map([
              ("repeatedFieldNameAlpha", Json::string("repeatedValueContent")),
              ("repeatedFieldNameBeta", Json::string("repeatedValueContent")),
            ]),
          ),
        ),
      ),
    )
  }
  let plain_bytes = plain_ser
    .make_parser()
    .encode_from_client_batch_bytes(repeated[:])
    .unwrap()
  let dict_bytes = dict_ser
    .make_parser()
    .encode_from_client_batch_bytes(repeated[:])
    .unwrap()
  assert_true(dict_bytes.length() < plain_bytes.length())
  assert_eq(
    dict_ser.make_parser().decode_from_client_bytes(dict_bytes),
    repeated,
  )

  // max_frame_size rejects oversized frames with MaxBufferSizeExceeded.
  let capped = @Rpc.RpcSerialization::schema_binary(max_frame_size=16)
  let capped_parser = capped.make_parser()
  let oversized = plain_ser.make_parser().encode_from_client_bytes(req).unwrap()
  let got_err = try {
    ignore(capped_parser.decode_from_client_bytes(oversized))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    got_err,
    Some(@Rpc.RpcSerializationError::MaxBufferSizeExceeded(max_buffer_size=16)),
  )
}

///|
// 3. RpcSerialization::layer_schema_binary resolves in Layer.Context and works over HTTP RPC
async test "wave4: RpcSerialization::layer_schema_binary integrates with Layer and HTTP RPC transport" {
  let layer : @Layer.Layer[String] = @Rpc.RpcSerialization::layer_schema_binary()
  let (out, _) = @Layer.with_layer(layer, async fn(ctx) {
    let ser = match ctx.get(@Rpc.RpcSerialization::tag()) {
      Some(s) => s
      None => return Failure("missing RpcSerialization")
    }
    if ser.content_type != "application/vnd.effect.rpc+schema-binary" {
      return Failure("unexpected content type: \{ser.content_type}")
    }
    let client = @Rpc.RpcTest::make_http_client(
      w4_make_group(),
      w4_make_handlers(),
      serialization=ser,
    )
    let res = match
      client.call(
        w4_echo_rpc(),
        { message: "bin", repeat: 3, },
        headers=@Http.Headers::from_input([("x-trace-tag", "http-bin")]),
      ) {
      Success(v) => v
      _ => return Failure("unary schema_binary HTTP call failed")
    }
    if res != { output: "binbinbin", header_val: "http-bin", } {
      return Failure("unexpected unary result")
    }
    let items = match
      client.call_stream(w4_count_stream_rpc(), 4).run_collect() {
      Success(xs) => xs
      _ => return Failure("stream schema_binary HTTP call failed")
    }
    if items != [1, 2, 3, 4] {
      return Failure("unexpected stream items")
    }
    Success(())
  })
  w4_expect_ok(out)
}

///|
// 4. Socket::pair() RPC client <-> server unary round-trip (NDJSON): success, typed error, headers, ping
async test "wave4: RpcClient::make_protocol_socket + RpcServer::make_protocol_socket_server unary over Socket::pair" {
  @async.with_task_group(tg => {
    let (client_sock, server_sock) = @Net.Socket::pair()
    let sock_server = w4_socket_server_from_single(server_sock)
    let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=sock_server,
      tg~,
    )
    let _server = @Rpc.RpcServer::make(
      w4_make_group(),
      w4_make_handlers(),
      server_proto,
      tg,
    )
    let client_proto = @Rpc.RpcClient::make_protocol_socket(
      socket=client_sock,
      tg~,
    )
    let client = @Rpc.RpcClient::make(client_proto)

    // Ping succeeds
    w4_expect_ok(client.ping())

    // Unary success + header propagation
    let res = w4_expect_ok(
      client.call(
        w4_echo_rpc(),
        { message: "ab", repeat: 3, },
        headers=@Http.Headers::from_input([("x-trace-tag", "sock-1")]),
      ),
    )
    assert_eq(res, { output: "ababab", header_val: "sock-1", })

    // Unary typed RPC error
    let err = w4_expect_err(
      client.call(w4_echo_rpc(), { message: "bad", repeat: -1, }),
    )
    assert_eq(
      err,
      @Rpc.RpcCallError::RpcError({ code: "NEG_REPEAT", detail: "bad", }),
    )

    client.close()
  })
}

///|
// 5. Socket::pair() RPC streaming + early cancellation (take(2) sends Interrupt to cancel server producer)
async test "wave4: Socket::pair streaming RPC propagates Interrupt on early take(2) and stays healthy" {
  let produced : Ref[Int32] = { val: 0, }
  let infinite_rpc = @Rpc.Rpc::make_stream(
    "W4Infinite",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=w4_rpc_err_schema(),
  )
  let group = w4_make_group().add(infinite_rpc)
  let handlers = w4_make_handlers().handle_stream(infinite_rpc, fn(
    start,
    _ctx,
  ) {
    let cur : Ref[Int32] = { val: start, }
    @Stream.Stream::from_pull(fn(_scope, _tg) {
      @Stream.Pull::new(async fn() {
        ignore(@Async.yield_now())
        let v = cur.val
        cur.val = v + 1
        produced.val = produced.val + 1
        if v > start + 200 {
          End
        } else {
          Emit([v])
        }
      })
    })
  })
  @async.with_task_group(tg => {
    let (client_sock, server_sock) = @Net.Socket::pair()
    let sock_server = w4_socket_server_from_single(server_sock)
    let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=sock_server,
      tg~,
    )
    let server = @Rpc.RpcServer::make(group, handlers, server_proto, tg)
    let client_proto = @Rpc.RpcClient::make_protocol_socket(
      socket=client_sock,
      tg~,
    )
    let client = @Rpc.RpcClient::make(client_proto)

    let taken = w4_expect_ok(
      client.call_stream(infinite_rpc, 10).take(2).run_collect(),
    )
    assert_eq(taken, [10, 11])

    // Wait for server fiber cancellation to settle.
    for _ in 0..<20 {
      if server.in_flight_count() == 0 {
        break
      }
      ignore(@Async.yield_now())
    }
    assert_eq(server.in_flight_count(), 0)
    assert_true(produced.val < 20)

    // Socket remains healthy for subsequent unary calls after stream cancel.
    let follow_up = w4_expect_ok(
      client.call(w4_echo_rpc(), { message: "ok", repeat: 1, }),
    )
    assert_eq(follow_up.output, "ok")
    client.close()
  })
}

///|
// 6. Socket::pair() full round-trip over RpcSerialization::schema_binary() (unary + server stream + client stream)
async test "wave4: Socket::pair unary, server-stream, and client-stream over SchemaBinary" {
  let ser = @Rpc.RpcSerialization::schema_binary(dictionary=true)
  @async.with_task_group(tg => {
    let (client_sock, server_sock) = @Net.Socket::pair()
    let sock_server = w4_socket_server_from_single(server_sock)
    let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=sock_server,
      tg~,
      serialization=ser,
    )
    let _server = @Rpc.RpcServer::make(
      w4_make_group(),
      w4_make_handlers(),
      server_proto,
      tg,
    )
    let client_proto = @Rpc.RpcClient::make_protocol_socket(
      socket=client_sock,
      tg~,
      serialization=ser,
    )
    let client = @Rpc.RpcClient::make(client_proto)

    let unary = w4_expect_ok(
      client.call(w4_echo_rpc(), { message: "x", repeat: 4, }),
    )
    assert_eq(unary.output, "xxxx")

    let streamed = w4_expect_ok(
      client.call_stream(w4_count_stream_rpc(), 5).run_collect(),
    )
    assert_eq(streamed, [1, 2, 3, 4, 5])

    let upload : @Stream.Stream[Int32, Unit] = @Stream.Stream::from_array([
      10, 20, 30, 40,
    ])
    let sum = w4_expect_ok(
      client.call_client_stream(w4_sum_upload_rpc(), upload),
    )
    assert_eq(sum, 100)

    client.close()
  })
}

///|
// 7. Socket::pair() with unframed RpcSerialization::json() (automatic newline framing over sockets)
async test "wave4: Socket::pair works with unframed RpcSerialization::json()" {
  let ser = @Rpc.RpcSerialization::json()
  @async.with_task_group(tg => {
    let (client_sock, server_sock) = @Net.Socket::pair()
    let sock_server = w4_socket_server_from_single(server_sock)
    let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=sock_server,
      tg~,
      serialization=ser,
    )
    let _server = @Rpc.RpcServer::make(
      w4_make_group(),
      w4_make_handlers(),
      server_proto,
      tg,
    )
    let client_proto = @Rpc.RpcClient::make_protocol_socket(
      socket=client_sock,
      tg~,
      serialization=ser,
    )
    let client = @Rpc.RpcClient::make(client_proto)

    let res = w4_expect_ok(
      client.call(w4_echo_rpc(), { message: "json", repeat: 2, }),
    )
    assert_eq(res.output, "jsonjson")
    client.close()
  })
}

///|
// 8. Layer composition: layer_protocol_socket + layer_protocol_socket_server + layer_schema_binary
async test "wave4: RpcClient::layer_protocol_socket + RpcServer::layer_protocol_socket_server full Layer stack" {
  @async.with_task_group(tg => {
    let (client_sock, server_sock) = @Net.Socket::pair()
    let sock_server = w4_socket_server_from_single(server_sock)
    let ser_layer : @Layer.Layer[String] = @Rpc.RpcSerialization::layer_schema_binary()
    let server_layer : @Layer.Layer[String] = @Rpc.RpcServer::layer(
      w4_make_group(),
      w4_make_handlers(),
      tg,
    ).provide(
      @Rpc.RpcServer::layer_protocol_socket_server(tg).provide(
        @Net.SocketServer::layer(sock_server).merge(ser_layer),
      ),
    )
    let client_layer : @Layer.Layer[String] = @Rpc.RpcClient::layer().provide(
      @Rpc.RpcClient::layer_protocol_socket(tg).provide(
        @Net.Socket::layer(client_sock).merge(ser_layer),
      ),
    )
    let combined = server_layer.merge(client_layer)
    let (out, _) = @Layer.with_layer(combined, async fn(ctx) {
      let client = match ctx.get(@Rpc.RpcClient::tag()) {
        Some(c) => c
        None => return Failure("missing RpcClient")
      }
      let res = match
        client.call(w4_echo_rpc(), { message: "layer", repeat: 2, }) {
        Success(v) => v
        _ => return Failure("layer socket call failed")
      }
      if res.output != "layerlayer" {
        return Failure("unexpected layer output: \{res.output}")
      }
      let items = match
        client.call_stream(w4_count_stream_rpc(), 3).run_collect() {
        Success(xs) => xs
        _ => return Failure("layer socket stream failed")
      }
      if items != [1, 2, 3] {
        return Failure("unexpected layer stream items")
      }
      Success(())
    })
    w4_expect_ok(out)
  })
}

///|
// 9. Socket peer disconnect fails in-flight RPC call with Disconnected
async test "wave4: RpcClient::make_protocol_socket fails in-flight call on peer close" {
  @async.with_task_group(tg => {
    let (client_sock, server_sock) = @Net.Socket::pair()
    let client_proto = @Rpc.RpcClient::make_protocol_socket(
      socket=client_sock,
      tg~,
    )
    let client = @Rpc.RpcClient::make(client_proto)

    // Spawn a peer task that reads the first request chunk then closes immediately.
    let _ = tg.spawn(no_wait=true, allow_failure=true, async fn() {
      ignore(server_sock.read())
      server_sock.close()
    })

    let err = w4_expect_err(
      client.call(w4_echo_rpc(), { message: "drop", repeat: 1, }),
    )
    match err {
      @Rpc.RpcCallError::ClientError(@Rpc.RpcClientError::Disconnected(..)) =>
        ()
      other => fail("expected Disconnected client error, got \{other}")
    }
  })
}

///|
// 10. RpcServer::make_protocol_stdio over Stdio::memory() (NDJSON: unary, error, stream, ping, malformed frame)
async test "wave4: RpcServer::make_protocol_stdio processes NDJSON requests, streams, pings, and malformed input over Stdio::memory" {
  let ndjson = @Rpc.RpcSerialization::ndjson()
  let enc = ndjson.make_parser()
  let r1 = enc
    .encode_from_client(
      @Rpc.FromClient::Request(
        @Rpc.RpcRequestEnvelope::make(
          id=@Rpc.RequestId::from_int64(1L),
          tag="W4Echo",
          payload=Json::object(
            Map([
              ("message", Json::string("stdio")),
              ("repeat", Json::number(2.0)),
            ]),
          ),
          headers=[("x-trace-tag", "cli")],
        ),
      ),
    )
    .unwrap()
  let r2 = enc
    .encode_from_client(
      @Rpc.FromClient::Request(
        @Rpc.RpcRequestEnvelope::make(
          id=@Rpc.RequestId::from_int64(2L),
          tag="W4Echo",
          payload=Json::object(
            Map([
              ("message", Json::string("oops")),
              ("repeat", Json::number(-1.0)),
            ]),
          ),
        ),
      ),
    )
    .unwrap()
  let r3 = enc
    .encode_from_client(
      @Rpc.FromClient::Request(
        @Rpc.RpcRequestEnvelope::make(
          id=@Rpc.RequestId::from_int64(3L),
          tag="W4Count",
          payload=Json::number(3.0),
        ),
      ),
    )
    .unwrap()
  let ping_line = enc.encode_from_client(@Rpc.FromClient::Ping).unwrap()
  let bad_line = "{not valid json\n"
  let stdin_payload = @utf8.encode(r1 + ping_line + bad_line + r2 + r3)
  let (stdio, mem) = @Platform.Stdio::memory(stdin_chunks=[stdin_payload])

  @async.with_task_group(tg => {
    let proto = @Rpc.RpcServer::make_protocol_stdio(
      stdio~,
      tg~,
      serialization=ndjson,
      supports_ack=false,
    )
    let _server = @Rpc.RpcServer::make(
      w4_make_group(),
      w4_make_handlers(),
      proto,
      tg,
    )
  })

  let out_text = mem.stdout_string()
  let responses = ndjson.make_parser().decode_from_server(out_text)
  let mut saw_pong = false
  let mut saw_defect = false
  let mut saw_r1_ok = false
  let mut saw_r2_err = false
  let mut saw_r3_exit = false
  let stream_vals : Array[Int32] = []
  for msg in responses {
    match msg {
      @Rpc.FromServer::Pong => saw_pong = true
      @Rpc.FromServer::Defect(_) => saw_defect = true
      @Rpc.FromServer::Chunk(request_id~, values~) if request_id ==
        @Rpc.RequestId::from_int64(3L) =>
        for v in values {
          if v is Number(n, ..) {
            stream_vals.push(n.to_int())
          }
        }
      @Rpc.FromServer::Exit(request_id~, exit~) =>
        if request_id == @Rpc.RequestId::from_int64(1L) {
          match exit {
            @Rpc.ExitEncoded::Success(j) =>
              if w4_echo_res_schema().decode_result(j) ==
                Ok({ output: "stdiostdio", header_val: "cli", }) {
                saw_r1_ok = true
              }
            _ => ()
          }
        } else if request_id == @Rpc.RequestId::from_int64(2L) {
          match exit {
            @Rpc.ExitEncoded::Failure([@Rpc.CauseEntryEncoded::Fail(j)]) =>
              if w4_rpc_err_schema().decode_result(j) ==
                Ok({ code: "NEG_REPEAT", detail: "oops", }) {
                saw_r2_err = true
              }
            _ => ()
          }
        } else if request_id == @Rpc.RequestId::from_int64(3L) {
          if exit is @Rpc.ExitEncoded::Success(_) {
            saw_r3_exit = true
          }
        }
      _ => ()
    }
  }
  assert_true(saw_pong)
  assert_true(saw_defect)
  assert_true(saw_r1_ok)
  assert_true(saw_r2_err)
  assert_true(saw_r3_exit)
  assert_eq(stream_vals, [1, 2, 3])
}

///|
// 11. RpcServer::make_protocol_stdio over Stdio::memory() with SchemaBinary split chunks
async test "wave4: RpcServer::make_protocol_stdio round-trips SchemaBinary frames across split stdin chunks" {
  let ser = @Rpc.RpcSerialization::schema_binary()
  let enc = ser.make_parser()
  let req_bytes = enc
    .encode_from_client_batch_bytes(
      [
        @Rpc.FromClient::Ping,
        @Rpc.FromClient::Request(
          @Rpc.RpcRequestEnvelope::make(
            id=@Rpc.RequestId::from_int64(42L),
            tag="W4Echo",
            payload=Json::object(
              Map([
                ("message", Json::string("bin-stdio")),
                ("repeat", Json::number(1.0)),
              ]),
            ),
          ),
        ),
      ][:],
    )
    .unwrap()
  // Split binary payload across two stdin chunks to test incremental binary parsing.
  let mid = req_bytes.length() / 2
  let c1 = req_bytes[:mid].to_owned()
  let c2 = req_bytes[mid:].to_owned()
  let (stdio, mem) = @Platform.Stdio::memory(stdin_chunks=[c1, c2])

  @async.with_task_group(tg => {
    let proto = @Rpc.RpcServer::make_protocol_stdio(
      stdio~,
      tg~,
      serialization=ser,
      supports_ack=false,
    )
    let _server = @Rpc.RpcServer::make(
      w4_make_group(),
      w4_make_handlers(),
      proto,
      tg,
    )
  })

  let decoded = ser.make_parser().decode_from_server_bytes(mem.stdout_bytes())
  let mut saw_pong = false
  let mut saw_echo = false
  for msg in decoded {
    match msg {
      @Rpc.FromServer::Pong => saw_pong = true
      @Rpc.FromServer::Exit(request_id~, exit=@Rpc.ExitEncoded::Success(j)) if request_id ==
        @Rpc.RequestId::from_int64(42L) =>
        if w4_echo_res_schema().decode_result(j) ==
          Ok({ output: "bin-stdio", header_val: "none", }) {
          saw_echo = true
        }
      _ => ()
    }
  }
  assert_true(saw_pong)
  assert_true(saw_echo)
}

///|
// 12. RpcServer::layer_protocol_stdio integrates with @Platform.Stdio::layer and RpcServer::layer
async test "wave4: RpcServer::layer_protocol_stdio resolves Stdio and RpcSerialization from Layer.Context" {
  let ndjson = @Rpc.RpcSerialization::ndjson()
  let done : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let req_line = ndjson
    .make_parser()
    .encode_from_client(
      @Rpc.FromClient::Request(
        @Rpc.RpcRequestEnvelope::make(
          id=@Rpc.RequestId::from_int64(99L),
          tag="W4Echo",
          payload=Json::object(
            Map([
              ("message", Json::string("from-layer")),
              ("repeat", Json::number(1.0)),
            ]),
          ),
        ),
      ),
    )
    .unwrap()
  let (stdio, mem) = @Platform.Stdio::memory(stdin_chunks=[
    @utf8.encode(req_line),
  ])
  let handlers = @Rpc.RpcHandlers::empty().handle(w4_echo_rpc(), fn(req, _ctx) {
    ignore(done.succeed(()))
    Success({ output: req.message, header_val: "layer-stdio", })
  })
  @async.with_task_group(tg => {
    let base : @Layer.Layer[String] = @Platform.Stdio::layer(stdio).merge(
      @Rpc.RpcSerialization::layer_ndjson(),
    )
    let server_layer : @Layer.Layer[String] = @Rpc.RpcServer::layer(
      w4_make_group(),
      handlers,
      tg,
    ).provide(
      @Rpc.RpcServer::layer_protocol_stdio(tg, supports_ack=false).provide(base),
    )
    let (out, _) = @Layer.with_layer(server_layer, async fn(_ctx) {
      ignore(done.wait())
      // Allow stdout writer fiber to flush the Exit frame before scope closes.
      for _ in 0..<20 {
        if mem.stdout_string().contains("from-layer") {
          break
        }
        ignore(@Async.yield_now())
      }
      Success(())
    })
    w4_expect_ok(out)
  })
  let responses = ndjson.make_parser().decode_from_server(mem.stdout_string())
  assert_eq(responses.length(), 1)
  match responses[0] {
    @Rpc.FromServer::Exit(request_id~, exit=@Rpc.ExitEncoded::Success(j)) => {
      assert_eq(request_id, @Rpc.RequestId::from_int64(99L))
      assert_eq(
        w4_echo_res_schema().decode_result(j),
        Ok({ output: "from-layer", header_val: "layer-stdio", }),
      )
    }
    other => fail("expected Exit Success, got \{other}")
  }
}
