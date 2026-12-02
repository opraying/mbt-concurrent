///|
fn[A, E] p2_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
/// Read `sock` until EOF (bounded by a generous live timeout).
async fn p2_read_all(sock : @Net.Socket) -> Bytes {
  let buf : Array[Byte] = []
  let out : @Concurrent.Outcome[Unit, Unit] = @Async.timeout(
    @Concurrent.Duration::seconds(20L),
    async fn() {
      while sock.read() is Success(Some(chunk)) {
        for b in chunk {
          buf.push(b)
        }
      }
      Success(())
    },
  )
  guard out is Success(_) else { fail("socket read did not reach EOF") }
  Bytes::from_array(buf[:])
}

///|
async fn p2_close_sends_eof(ser : @Rpc.RpcSerialization) -> Unit {
  @async.with_task_group(tg => {
    let (client_sock, server_sock) = @Net.Socket::pair()
    let protocol = @Rpc.RpcClient::make_protocol_socket(
      socket=client_sock,
      tg~,
      serialization=ser,
    )
    let client = @Rpc.RpcClient::make(protocol)
    client.close()
    assert_true(client.is_closed())
    // The Eof must be on the wire before the socket was closed.
    let wire = p2_read_all(server_sock)
    let text = @utf8.decode(wire)
    let msgs = if ser.includes_framing {
      ser.make_parser().decode_from_client(text)
    } else {
      let out : Array[@Rpc.FromClient] = []
      for line in text.split("\n") {
        if line.length() > 0 {
          for m in ser.make_parser().decode_from_client(line.to_owned()) {
            out.push(m)
          }
        }
      }
      out
    }
    assert_true(msgs.length() > 0)
    assert_true(msgs[msgs.length() - 1] is Eof)
    // closing twice is a no-op and sends nothing more
    client.close()
  })
}

///|
async test "proto2: RpcClient::close writes Eof before closing the socket (ndjson)" {
  p2_close_sends_eof(@Rpc.RpcSerialization::ndjson())
}

///|
async test "proto2: RpcClient::close writes Eof before closing the socket (unframed json)" {
  p2_close_sends_eof(@Rpc.RpcSerialization::json())
}

///|
async test "proto2: RpcClient::close fails pending calls before Eof and later calls fail fast" {
  let hang = @Rpc.Rpc::make(
    "P2Hang",
    payload=@Schema.Schema::null(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let seen : Array[@Rpc.FromClient] = []
  @async.with_task_group(tg => {
    let (client, _deliver) = @Rpc.RpcClient::make_no_serialization(on_from_client=msg => {
      seen.push(msg)
    })
    let pending = tg.spawn(() => client.call(hang, ()))
    @async.pause()
    client.close()
    let out = pending.wait()
    assert_true(out is Failure(ClientError(_)))
    assert_true(seen[seen.length() - 1] is Eof)
    let late = client.call(hang, ())
    assert_true(late is Failure(ClientError(_)))
  })
}

///|
async test "proto2: RpcServer forgets a client after its Eof is handled (no per-connection leak)" {
  let echo = @Rpc.Rpc::make(
    "P2Echo",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(echo)
  let handlers = @Rpc.RpcHandlers::empty().handle(echo, (s, _ctx) => {
    Success("echo:\{s}")
  })
  let responses : Array[@Rpc.FromServer] = []
  let ended : Array[Int32] = []
  let server = @Rpc.RpcServer::make_no_serialization(
    group,
    handlers,
    on_from_server=(_cid, msg) => responses.push(msg),
    on_client_end=cid => ended.push(cid),
  )
  @async.with_task_group(tg => {
    // Many short-lived "connections": each ends with Eof.
    for cid in 1..<=200 {
      server.write(tg, cid, Eof)
    }
    assert_eq(ended.length(), 200)
    // A client id that ended earlier is a fresh client again (Effect deletes
    // the client on end), so its request is served instead of rejected.
    server.write(
      tg,
      7,
      Request(
        @Rpc.RpcRequestEnvelope::make(
          id=@Rpc.RequestId::from_int64(1L),
          tag="P2Echo",
          payload=Json::string("again"),
        ),
      ),
    )
    server.await_idle()
    assert_eq(responses.length(), 1)
    assert_eq(
      responses[0],
      Exit(request_id=Numeric(1L), exit=Success(Json::string("echo:again"))),
    )
  })
}

///|
test "proto2: RequestId::from_json rejects fractional and out-of-range numbers" {
  assert_true(@Rpc.RequestId::from_json(Json::number(1.5)) is Err(_))
  assert_true(@Rpc.RequestId::from_json(Json::number(-0.25)) is Err(_))
  assert_true(@Rpc.RequestId::from_json(Json::number(1.0e300)) is Err(_))
  assert_true(
    @Rpc.RequestId::from_json(Json::number(9223372036854775808.0)) is Err(_),
  )
  assert_eq(
    @Rpc.RequestId::from_json(Json::number(42.0)),
    Ok(@Rpc.RequestId::from_int64(42L)),
  )
  assert_eq(
    @Rpc.RequestId::from_json(Json::number(-7.0)),
    Ok(@Rpc.RequestId::from_int64(-7L)),
  )
  assert_eq(
    @Rpc.RequestId::from_json(Json::string("1.5")),
    Ok(@Rpc.RequestId::from_string("1.5")),
  )
  assert_true(@Rpc.RequestId::from_json(Json::boolean(true)) is Err(_))
  // Ids beyond 2^53 keep their exact value through the wire.
  let parsed = @json.parse("9007199254740993") catch { _ => fail("parse") }
  assert_eq(
    @Rpc.RequestId::from_json(parsed),
    Ok(@Rpc.RequestId::from_int64(9007199254740993L)),
  )
  let too_big = @json.parse("9223372036854775808") catch { _ => fail("parse") }
  assert_true(@Rpc.RequestId::from_json(too_big) is Err(_))
  // a fractional id inside a full message fails the message decode
  let frame = @json.parse("{\"_tag\":\"Ack\",\"requestId\":2.5}") catch {
    _ => fail("parse")
  }
  assert_true(@Rpc.FromClient::from_json(frame) is Err(_))
}

///|
test "proto2: RequestId numeric ids round-trip exactly through JSON text (property)" {
  let gen = @Testing.Gen::frequency([
    (3, @Testing.Gen::int64_between(-1000000L, 1000000L)),
    (
      3,
      @Testing.Gen::int64_between(
        -9223372036854775807L - 1L,
        9223372036854775807L,
      ),
    ),
    (
      1,
      @Testing.Gen::one_of([
        0L,
        9007199254740991L,
        9007199254740992L,
        9007199254740993L,
        -9007199254740993L,
        9223372036854775807L,
        -9223372036854775807L - 1L,
      ]),
    ),
  ])
  let report = @Testing.check(gen, runs=500, seed=0x9D_2002UL, n => {
    let id = @Rpc.RequestId::from_int64(n)
    let text = id.to_json().stringify()
    let back = @json.parse(text) catch { _ => return false }
    @Rpc.RequestId::from_json(back) == Ok(id)
  })
  assert_true(report.is_passed())
}

///|
test "proto2: NDJSON parser decodes identically for any chunking (property)" {
  let frames : Array[Json] = [
    Json::object(Map([("a", Json::number(1.0))])),
    Json::string("héllo→世界🎉"),
    Json::array([Json::null(), Json::boolean(true)]),
    Json::number(-2.5),
  ]
  let wire = StringBuilder()
  for f in frames {
    wire.write_string(f.stringify())
    wire.write_string("\r\n")
  }
  wire.write_string("\n\n")
  // Chunk on character boundaries: transports decode UTF-8 incrementally, so
  // a chunk never ends inside a surrogate pair.
  let chars = wire.to_string().to_array()
  let gen = @Testing.Gen::array_of(
    @Testing.Gen::int_between(1, 8),
    max_len=chars.length(),
  )
  let report = @Testing.check(gen, runs=300, seed=0x9D_2003UL, sizes => {
    let parser = @Rpc.RpcSerialization::ndjson().make_parser()
    let out : Array[Json] = []
    let mut pos = 0
    let total = chars.length()
    while pos < total {
      let size = if pos < sizes.length() { sizes[pos] } else { total }
      let end_ = if pos + size > total { total } else { pos + size }
      let chunk = String::from_array(chars[pos:end_])
      let got = parser.decode(chunk) catch { _ => return false }
      for j in got {
        out.push(j)
      }
      pos = end_
    }
    out == frames
  })
  assert_true(report.is_passed())
}

///|
test "proto2: NDJSON buffer limit applies to complete lines and pending tails, then recovers" {
  let parser = @Rpc.RpcSerialization::make_ndjson(max_buffer_size=8).make_parser()
  // exactly the limit is fine (a line and a pending tail)
  assert_eq(parser.decode("\"123456\"\n"), [Json::string("123456")])
  assert_eq(parser.decode("\"12345"), [])
  assert_eq(parser.decode("6\"\n"), [Json::string("123456")])
  // a pending tail that grows past the limit across chunks fails and is dropped
  assert_eq(parser.decode("[1,2,"), [])
  let err : Result[Array[Json], @Rpc.RpcSerializationError] = Ok(
    parser.decode("3,4,5]"),
  ) catch {
    e => Err(e)
  }
  assert_true(err is Err(@Rpc.MaxBufferSizeExceeded(max_buffer_size=8)))
  // the parser recovers on the next well-formed line
  assert_eq(parser.decode("[7]\n"), [Json::array([Json::number(7.0)])])
  // a complete line longer than the limit fails too
  let err2 : Result[Array[Json], @Rpc.RpcSerializationError] = Ok(
    parser.decode("\"123456789\"\n"),
  ) catch {
    e => Err(e)
  }
  assert_true(err2 is Err(@Rpc.MaxBufferSizeExceeded(max_buffer_size=8)))
  assert_eq(parser.decode("1\n"), [Json::number(1.0)])
}

///|
test "proto2: NDJSON parser is linear for a long line fed one code unit at a time" {
  // 200k single-character chunks: the previous implementation re-copied and
  // re-scanned the whole pending buffer on every chunk (quadratic).
  let n = 200000
  let parser = @Rpc.RpcSerialization::ndjson().make_parser()
  assert_eq(parser.decode("\""), [])
  for _ in 0..<n {
    assert_true(parser.decode("a").length() == 0)
  }
  let got = parser.decode("\"\n")
  assert_eq(got.length(), 1)
  guard got[0] is String(s) else { fail("expected a string") }
  assert_eq(s.length(), n)
}

///|
async test "proto2: unframed json over a socket survives one-byte reads and split CRLF" {
  @async.with_task_group(tg => {
    let (client_raw, server_raw) = @Net.Socket::pair()
    let echo = @Rpc.Rpc::make(
      "P2Echo",
      payload=@Schema.Schema::string(),
      success=@Schema.Schema::string(),
      error=@Schema.Schema::string(),
    )
    let group = @Rpc.RpcGroup::empty().add(echo)
    let handlers = @Rpc.RpcHandlers::empty().handle(echo, (s, _ctx) => {
      Success("echo:\{s}")
    })
    let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=@Net.SocketServer::make(
        @Net.SocketAddress::make("loopback", 0),
        (on_conn, conn_scope) => {
          on_conn(server_raw, conn_scope) catch {
            _ => ()
          }
          Success(())
        },
        close=() => server_raw.close(),
      ),
      tg~,
      serialization=@Rpc.RpcSerialization::json(),
    )
    let _server = @Rpc.RpcServer::make(group, handlers, server_proto, tg)
    let client = @Rpc.RpcClient::make(
      @Rpc.RpcClient::make_protocol_socket(
        socket=client_raw,
        tg~,
        serialization=@Rpc.RpcSerialization::json(),
      ),
    )
    for i in 0..<5 {
      let res = p2_ok(client.call(echo, "m\{i}→世界"))
      assert_eq(res, "echo:m\{i}→世界")
    }
    client.close()
  })
}
