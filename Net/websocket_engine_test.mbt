///|
/// Next event the raw peer reads (decoding with a client- or server-role
/// decoder); None when the transport ended first.
async fn ws_raw_event(
  raw : @Net.Socket,
  d : @Net.WebSocketDecoder,
) -> @Net.WebSocketEvent? {
  for ;; {
    if d.next() is Some(e) {
      return Some(e)
    }
    match raw.read() {
      Success(Some(chunk)) => d.feed(chunk[:])
      _ => return None
    }
  }
}

///|
async fn ws_pause(n : Int32) -> Unit {
  for _ in 0..<n {
    @async.pause()
  }
}

///|
fn ws_no_timers() -> @Net.WebSocketOptions {
  @Net.WebSocketOptions::new(keepalive_interval=None)
}

///|
async fn ws_raw_send(raw : @Net.Socket, frame : Bytes) -> Unit {
  guard raw.write(frame) is Success(_) else { fail("raw write failed") }
}

///|
test "WebSocket handshake: RFC 6455 request is accepted with the sample key" {
  let headers = [
    ("Host", "server.example.com"),
    ("Upgrade", "websocket"),
    ("Connection", "keep-alive, Upgrade"),
    ("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="),
    ("Origin", "http://server.example.com"),
    ("Sec-WebSocket-Protocol", "chat, superchat"),
    ("Sec-WebSocket-Version", "13"),
  ]
  let hs = @Net.WebSocketHandshake::validate("GET", headers, protocols=[
    "superchat", "chat",
  ])
  assert_eq(hs.accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
  assert_eq(hs.protocol, Some("superchat"))
  assert_eq(hs.response_headers(), [
    ("Upgrade", "websocket"),
    ("Connection", "Upgrade"),
    ("Sec-WebSocket-Accept", "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="),
    ("Sec-WebSocket-Protocol", "superchat"),
  ])
  // no common protocol: accepted without one; repeated header lines are joined
  let hs2 = @Net.WebSocketHandshake::validate(
    "get",
    [
      ("host", "h"),
      ("upgrade", "WebSocket"),
      ("connection", "Upgrade"),
      ("sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ=="),
      ("sec-websocket-version", "13"),
      ("sec-websocket-protocol", "a"),
      ("sec-websocket-protocol", "b"),
    ],
    protocols=["c"],
  )
  assert_eq(hs2.protocol, None)
  assert_eq(hs2.response_headers().length(), 3)
}

///|
fn ws_reject_status(
  http_method : String,
  headers : Array[(String, String)],
  check_origin? : (String?) -> Bool,
) -> (Int32, Array[(String, String)]) {
  try {
    ignore(
      @Net.WebSocketHandshake::validate(http_method, headers, check_origin?),
    )
    (101, [])
  } catch {
    @Net.WebSocketHandshakeError(status~, headers~, ..) => (status, headers)
  }
}

///|
test "WebSocket handshake: malformed requests are refused with the right status" {
  let base = [
    ("Host", "h:8080"),
    ("Upgrade", "websocket"),
    ("Connection", "Upgrade"),
    ("Sec-WebSocket-Key", "AQIDBAUGBwgJCgsMDQ4PEA=="),
    ("Sec-WebSocket-Version", "13"),
  ]
  let without = (name : String) => base.filter(p => p.0 != name)
  assert_eq(ws_reject_status("GET", base).0, 101)
  assert_eq(ws_reject_status("POST", base), (405, [("Allow", "GET")]))
  assert_eq(ws_reject_status("GET", without("Upgrade")).0, 400)
  assert_eq(ws_reject_status("GET", without("Connection")).0, 400)
  assert_eq(
    ws_reject_status("GET", without("Connection") + [("Connection", "close")]).0,
    400,
  )
  assert_eq(
    ws_reject_status("GET", without("Sec-WebSocket-Version")),
    (426, [("Sec-WebSocket-Version", "13")]),
  )
  assert_eq(
    ws_reject_status(
      "GET",
      without("Sec-WebSocket-Version") + [("Sec-WebSocket-Version", "8")],
    ).0,
    426,
  )
  assert_eq(ws_reject_status("GET", without("Sec-WebSocket-Key")).0, 400)
  assert_eq(
    ws_reject_status(
      "GET",
      base + [("Sec-WebSocket-Key", "AQIDBAUGBwgJCgsMDQ4PEA==")],
    ).0,
    400,
  )
  assert_eq(
    ws_reject_status(
      "GET",
      without("Sec-WebSocket-Key") + [("Sec-WebSocket-Key", "c2hvcnQ=")],
    ).0,
    400,
  )
  assert_eq(
    ws_reject_status(
      "GET",
      without("Sec-WebSocket-Key") + [("Sec-WebSocket-Key", "not base64!!")],
    ).0,
    400,
  )
  assert_eq(ws_reject_status("GET", without("Host")).0, 400)
}

///|
test "WebSocket handshake: same-origin policy by default, custom check_origin hook" {
  let req = (origin : String) => {
    [
      ("Host", "app.example:8080"),
      ("Upgrade", "websocket"),
      ("Connection", "Upgrade"),
      ("Sec-WebSocket-Key", "AQIDBAUGBwgJCgsMDQ4PEA=="),
      ("Sec-WebSocket-Version", "13"),
      ("Origin", origin),
    ]
  }
  assert_eq(ws_reject_status("GET", req("http://app.example:8080")).0, 101)
  assert_eq(ws_reject_status("GET", req("https://APP.example:8080/x")).0, 101)
  assert_eq(ws_reject_status("GET", req("http://evil.example")).0, 403)
  assert_eq(ws_reject_status("GET", req("http://app.example")).0, 403)
  assert_eq(ws_reject_status("GET", req("null")).0, 403)
  let allow = (origin : String?) => origin == Some("http://evil.example")
  assert_eq(
    ws_reject_status("GET", req("http://evil.example"), check_origin=allow).0,
    101,
  )
  assert_eq(
    ws_reject_status("GET", req("http://app.example:8080"), check_origin=allow).0,
    403,
  )
  assert_true(@Net.WebSocketHandshake::same_origin(None, None))
  assert_false(@Net.WebSocketHandshake::same_origin(Some("http://a"), None))
}

///|
async test "WebSocket engine: server role echoes, reassembles fragments and answers pings" {
  let (raw, sock) = @Net.Socket::pair()
  let d = @Net.WebSocketDecoder::new(role=Client)
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(
      sock,
      g,
      options=ws_no_timers(),
      protocol="chat",
    )
    assert_eq(ws.protocol(), Some("chat"))
    ws_raw_send(raw, ws_c(Text, b"hello"))
    assert_eq(expect_ok(ws.recv()), Some(Text("hello")))
    ws_raw_send(raw, ws_c(Binary, b"\x00\xff"))
    assert_eq(expect_ok(ws.recv()), Some(Binary(b"\x00\xff")))
    // fragmented text with a ping in the middle: the pong comes first
    ws_raw_send(raw, ws_c(Text, b"frag", fin=false))
    ws_raw_send(raw, ws_c(Ping, b"are you there"))
    assert_eq(ws_raw_event(raw, d), Some(Pong(b"are you there")))
    ws_raw_send(raw, ws_c(Continuation, b"mented"))
    assert_eq(expect_ok(ws.recv()), Some(Text("fragmented")))
    // server frames are unmasked
    let _ = expect_ok(ws.send_text("hi"))
    match raw.read() {
      Success(Some(chunk)) => assert_eq(chunk, ws_hex("81026869"))
      _ => fail("expected a frame")
    }
    let _ = expect_ok(ws.send_bytes(b"\x01\x02"))
    assert_eq(ws_raw_event(raw, d), Some(Message(Binary(b"\x01\x02"))))
    ws.close()
  })
}

///|
async test "WebSocket engine: peer close codes reach recv and are echoed" {
  for
    case in [
      (Some(1000), "bye", true),
      (Some(1001), "away", true),
      (None, "", true),
      (Some(4000), "custom", false),
      (Some(1011), "oops", false),
    ] {
    let (code, reason, clean) = case
    let (raw, sock) = @Net.Socket::pair()
    let d = @Net.WebSocketDecoder::new(role=Client)
    @async.with_task_group(g => {
      let ws = @Net.WebSocketConn::from_socket(sock, g, options=ws_no_timers())
      ws_raw_send(
        raw,
        @Net.WebSocketFrame::close(code?, reason~).encode(mask_key=ws_key),
      )
      match ws.recv() {
        Success(None) => assert_true(clean)
        Failure(CloseError(code=c, reason=r)) => {
          assert_false(clean)
          assert_eq(Some(c), code)
          assert_eq(r, reason)
        }
        other => fail("unexpected \{@debug.to_string(other)}")
      }
      // the close is echoed with the same code, then the server drops TCP
      assert_eq(ws_raw_event(raw, d), Some(Close(code~, reason="")))
      assert_eq(raw.read(), Success(None))
      assert_true(ws.is_closed())
      assert_true(ws.send_text("late") is Failure(WriteError(_)))
    })
  }
}

///|
async test "WebSocket engine: protocol violations fail with 1002, 1007 and 1009" {
  let small = @Net.WebSocketOptions::new(
    keepalive_interval=None,
    max_message_size=Some(16),
  )
  for
    case in [
      (@Net.WebSocketFrame::new(Text, b"unmasked").encode(), 1002),
      (ws_c(Text, b"\xc3\x28"), 1007),
      (ws_c(Binary, Bytes::make(17, b'x')), 1009),
      (ws_c(Text, b"x", rsv=4), 1002),
      (ws_c(Close, b"\x03\xed"), 1002),
    ] {
    let (frame, expected) = case
    let (raw, sock) = @Net.Socket::pair()
    let d = @Net.WebSocketDecoder::new(role=Client)
    @async.with_task_group(g => {
      let ws = @Net.WebSocketConn::from_socket(sock, g, options=small)
      ws_raw_send(raw, frame)
      match ws_raw_event(raw, d) {
        Some(Close(code~, ..)) => assert_eq(code, Some(expected))
        other => fail("expected Close, got \{@debug.to_string(other)}")
      }
      // the server discards input until the peer closes, then reports
      assert_false(ws.is_closed() && sock.is_closed())
      raw.close()
      match ws.recv() {
        Failure(CloseError(code~, ..)) => assert_eq(code, expected)
        other => fail("unexpected \{@debug.to_string(other)}")
      }
      assert_true(sock.is_closed())
    })
  }
}

///|
async test "WebSocket engine: transport ending without Close is reported as 1006" {
  let (raw, sock) = @Net.Socket::pair()
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(sock, g, options=ws_no_timers())
    ws_raw_send(raw, ws_c(Text, b"last words"))
    raw.close()
    assert_eq(expect_ok(ws.recv()), Some(Text("last words")))
    match ws.recv() {
      Failure(CloseError(code~, ..)) => assert_eq(code, 1006)
      other => fail("unexpected \{@debug.to_string(other)}")
    }
  })
}

///|
async test "WebSocket engine: send_close completes the handshake or gives up after close_timeout" {
  // the peer answers: send_close returns once the echo arrived
  let (raw, sock) = @Net.Socket::pair()
  let d = @Net.WebSocketDecoder::new(role=Client)
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(sock, g, options=ws_no_timers())
    g.spawn_bg(() => {
      assert_eq(
        ws_raw_event(raw, d),
        Some(Close(code=Some(4001), reason="done")),
      )
      ws_raw_send(
        raw,
        @Net.WebSocketFrame::close(code=4001).encode(mask_key=ws_key),
      )
    })
    let _ = expect_ok(ws.send_close(code=4001, reason="done"))
    assert_true(ws.is_closed())
    assert_eq(expect_ok(ws.recv()), None)
  })
  // the peer never answers: the TestClock close timeout closes the transport
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let (raw2, sock2) = @Net.Socket::pair()
  let finished : Ref[Bool] = { val: false, }
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(
      sock2,
      g,
      options=@Net.WebSocketOptions::new(
        keepalive_interval=None,
        close_timeout=@Concurrent.Duration::seconds(3L),
        clock~,
      ),
    )
    g.spawn_bg(() => {
      ignore(ws.send_close())
      finished.val = true
    })
    ws_pause(20)
    assert_false(finished.val)
    ignore(tc.adjust(2999L))
    ws_pause(20)
    assert_false(finished.val)
    ignore(tc.adjust(1L))
    ws_pause(20)
    assert_true(finished.val)
    let d2 = @Net.WebSocketDecoder::new(role=Client)
    assert_eq(ws_raw_event(raw2, d2), Some(Close(code=Some(1000), reason="")))
    assert_eq(raw2.read(), Success(None))
  })
}

///|
async test "WebSocket engine: keepalive pings and drops a silent peer (TestClock)" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let options = @Net.WebSocketOptions::new(
    keepalive_interval=Some(@Concurrent.Duration::seconds(1L)),
    clock~,
  )
  // a peer that answers stays connected
  let (raw, sock) = @Net.Socket::pair()
  let d = @Net.WebSocketDecoder::new(role=Client)
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(sock, g, options~)
    for i in 1..<=3 {
      ws_pause(10)
      ignore(tc.adjust(1000L))
      let payload = @utf8.encode("keepalive-\{i}")
      assert_eq(ws_raw_event(raw, d), Some(Ping(payload)))
      ws_raw_send(raw, ws_c(Pong, payload))
    }
    ws_pause(10)
    ignore(tc.adjust(1000L))
    ws_pause(10)
    assert_false(ws.is_closed())
    ws.close()
  })
  // a silent peer is dropped one interval after the first unanswered ping
  let (raw2, sock2) = @Net.Socket::pair()
  let d2 = @Net.WebSocketDecoder::new(role=Client)
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(sock2, g, options~)
    ws_pause(10)
    ignore(tc.adjust(1000L))
    assert_eq(ws_raw_event(raw2, d2), Some(Ping(b"keepalive-1")))
    ws_pause(10)
    assert_false(ws.is_closed())
    ignore(tc.adjust(1000L))
    ws_pause(10)
    assert_true(ws.is_closed())
    match ws.recv() {
      Failure(ReadError(msg)) => assert_true(msg.contains("keepalive"))
      other => fail("unexpected \{@debug.to_string(other)}")
    }
    assert_eq(raw2.read(), Success(None))
  })
}

///|
async test "WebSocket engine: idle timeout closes with 1001 (TestClock)" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let (raw, sock) = @Net.Socket::pair()
  let d = @Net.WebSocketDecoder::new(role=Client)
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(
      sock,
      g,
      options=@Net.WebSocketOptions::new(
        keepalive_interval=None,
        idle_timeout=Some(@Concurrent.Duration::seconds(5L)),
        clock~,
      ),
    )
    ws_pause(10)
    ignore(tc.adjust(4000L))
    // activity at t=4s pushes the deadline to t=9s
    ws_raw_send(raw, ws_c(Text, b"still here"))
    assert_eq(expect_ok(ws.recv()), Some(Text("still here")))
    ignore(tc.adjust(4000L))
    ws_pause(10)
    assert_false(ws.is_closed())
    ignore(tc.adjust(1000L))
    assert_eq(
      ws_raw_event(raw, d),
      Some(Close(code=Some(1001), reason="idle timeout")),
    )
    ws_raw_send(raw, ws_c(Close, b"\x03\xe9"))
    assert_eq(expect_ok(ws.recv()), None)
  })
}

///|
async test "WebSocket engine: ping waits for the matching pong" {
  let (raw, sock) = @Net.Socket::pair()
  let d = @Net.WebSocketDecoder::new(role=Client)
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(sock, g, options=ws_no_timers())
    let ponged : Ref[Bool] = { val: false, }
    g.spawn_bg(() => {
      let _ = expect_ok(ws.ping(payload=b"p1"))
      ponged.val = true
    })
    assert_eq(ws_raw_event(raw, d), Some(Ping(b"p1")))
    assert_true(ws.ping(payload=b"p1") is Failure(WriteError(_)))
    ws_raw_send(raw, ws_c(Pong, b"other"))
    ws_pause(10)
    assert_false(ponged.val)
    ws_raw_send(raw, ws_c(Pong, b"p1"))
    ws_pause(10)
    assert_true(ponged.val)
    ws.close()
    assert_true(ws.ping() is Failure(_))
  })
}

///|
async test "WebSocket engine: a full receive buffer stops reading (backpressure)" {
  let (raw, sock) = @Net.Socket::pair(buffer_size=1)
  let options = @Net.WebSocketOptions::new(
    keepalive_interval=None,
    max_message_size=Some(8),
  )
  let written : Ref[Int32] = { val: 0, }
  @async.with_task_group(g => {
    let ws = @Net.WebSocketConn::from_socket(sock, g, options~)
    g.spawn_bg(() => {
      for i in 0..<5 {
        ws_raw_send(raw, ws_c(Binary, Bytes::make(8, i.to_byte())))
        written.val = written.val + 1
      }
    })
    ws_pause(50)
    // one message buffered, one held by the reader, one in the transport
    assert_eq(written.val, 3)
    for i in 0..<5 {
      assert_eq(expect_ok(ws.recv()), Some(Binary(Bytes::make(8, i.to_byte()))))
    }
    assert_eq(written.val, 5)
    ws.close()
  })
}

///|
async test "WebSocket engine: client and server roles talk through with_socket" {
  let (a, b) = @Net.Socket::pair()
  let got : Ref[Array[String]] = { val: [], }
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      let out = @Net.WebSocketConn::with_socket(
        b,
        ws => {
          while ws.recv() is Success(Some(Text(t))) {
            got.val.push(t)
            guard ws.send_text("echo:" + t) is Success(_) else { break }
          }
          Success(())
        },
        options=ws_no_timers(),
      )
      assert_true(out is Success(_))
    })
    let out = @Net.WebSocketConn::with_socket(
      a,
      ws => {
        for m in ["one", "two", "three"] {
          guard ws.send_text(m) is Success(_) else { return Success(false) }
          guard ws.recv() is Success(Some(Text(r))) && r == "echo:" + m else {
            return Success(false)
          }
        }
        Success(true)
      },
      role=Client,
      options=ws_no_timers(),
    )
    assert_eq(out, Success(true))
  })
  assert_eq(got.val, ["one", "two", "three"])
}

///|
async test "WebSocketConn::make_channel halts with the open error" {
  let out = @Stream.Channel::never()
    .pipe_to(@Net.WebSocketConn::make_channel("http://not-a-websocket"))
    .run_collect()
  assert_true(out is Failure(OpenError(_)))
}
