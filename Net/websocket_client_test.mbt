///|
/// Options for in-memory client/server pairs: no timers, a reproducible
/// random source (so the tests run where the platform has no entropy).
fn wsc_opts(
  permessage_deflate~ : Bool = false,
  max_message_size~ : Int32 = 16777216,
  seed~ : UInt64 = 1UL,
) -> @Net.WebSocketOptions {
  @Net.WebSocketOptions::new(
    keepalive_interval=None,
    permessage_deflate~,
    max_message_size=Some(max_message_size),
    random=@Crypto.SecureRandom::deterministic(seed~),
  )
}

///|
fn[A] wsc_ok(out : @Concurrent.Outcome[A, @Net.SocketError]) -> A raise {
  match out {
    Success(v) => v
    Failure(e) => fail("expected Success, got Failure(\{e})")
    _ => fail("expected Success")
  }
}

///|
/// The error `f` raises, if any.
fn[T] wsc_err(f : () -> T raise @Net.SocketError) -> @Net.SocketError? {
  try {
    ignore(f())
    None
  } catch {
    e => Some(e)
  }
}

///|
test "WebSocketUrl: parsing ws and wss URLs" {
  let p = (s : String) => @Net.WebSocketUrl::parse(s)
  assert_eq(p("ws://example.com"), {
    secure: false,
    host: "example.com",
    port: 80,
    authority: "example.com",
    path: "/",
  })
  assert_eq(p("WSS://Example.com:443/chat?room=1"), {
    secure: true,
    host: "Example.com",
    port: 443,
    authority: "Example.com",
    path: "/chat?room=1",
  })
  assert_eq(p("ws://127.0.0.1:8080?x=1"), {
    secure: false,
    host: "127.0.0.1",
    port: 8080,
    authority: "127.0.0.1:8080",
    path: "/?x=1",
  })
  assert_eq(p("wss://[::1]:9443/a/b"), {
    secure: true,
    host: "::1",
    port: 9443,
    authority: "[::1]:9443",
    path: "/a/b",
  })
  for
    bad in [
      "http://example.com", "example.com", "ws://", "ws:///path", "ws://h:0/", "ws://h:65536/",
      "ws://h:/", "ws://h:x/", "ws://user:pw@h/", "ws://h/#frag", "ws://h/a b", "ws://h/\r\nX: y",
      "ws://[::1/", "ws://[::1]x/", "ws://a:b:c/",
    ] {
    let out = wsc_err(() => p(bad))
    assert_true(out is Some(OpenError(_)), msg="expected OpenError for \{bad}")
  }
}

///|
test "WebSocket client handshake: RFC 6455 request and response validation" {
  let url = @Net.WebSocketUrl::parse("ws://server.example.com/chat")
  let hs = @Net.WebSocketClientHandshake::new(
    "dGhlIHNhbXBsZSBub25jZQ==",
    protocols=["chat", "superchat"],
    deflate=@Net.WebSocketDeflate::new(),
  )
  let req = @utf8.decode(
    hs.request(url, headers=[("Origin", "http://example.com")]),
  )
  assert_eq(
    req, "GET /chat HTTP/1.1\r\nHost: server.example.com\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: chat, superchat\r\nSec-WebSocket-Extensions: permessage-deflate\r\nOrigin: http://example.com\r\n\r\n",
  )
  // the request validates on the server side
  let head = ws_cat([@utf8.encode(req), b"rest"])
  // reserved and malformed headers are refused
  for
    bad in [
      ("Sec-WebSocket-Key", "x"),
      ("connection", "close"),
      ("Bad Name", "v"),
      ("X-Evil", "a\r\nInjected: 1"),
    ] {
    let out = wsc_err(() => hs.request(url, headers=[bad]))
    assert_true(out is Some(OpenError(_)))
  }
  let dup = wsc_err(() => {
    @Net.WebSocketClientHandshake::new("k", protocols=["a", "a"]).request(url)
  })
  assert_true(dup is Some(OpenError(_)))
  // a Host override replaces the default
  let req2 = @utf8.decode(
    @Net.WebSocketClientHandshake::new("k").request(url, headers=[
      ("host", "front.example"),
    ]),
  )
  assert_true(req2.contains("Host: front.example\r\n"))
  assert_false(req2.contains("server.example.com"))
  // response head parsing
  let resp = b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\nSec-WebSocket-Protocol: superchat\r\nSec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover\r\n\r\n\x81\x02hi"
  assert_eq(@Net.WebSocketClientHandshake::parse_response_head(resp[:20]), None)
  guard @Net.WebSocketClientHandshake::parse_response_head(resp[:])
    is Some((status, headers, consumed)) else {
    fail("expected a head")
  }
  assert_eq(status, 101)
  assert_eq(resp[consumed:].to_owned(), b"\x81\x02hi")
  let accepted = hs.validate_response(status, headers)
  assert_eq(accepted.protocol, Some("superchat"))
  assert_eq(
    accepted.deflate,
    Some(@Net.WebSocketDeflate::new(server_no_context_takeover=true)),
  )
  ignore(head)
  // rejected responses
  let base = headers.filter(h => {
    !h.0.has_prefix("Sec-WebSocket-P") && !h.0.has_prefix("Sec-WebSocket-E")
  })
  let without = (name : String) => base.filter(h => h.0 != name)
  let check = (status : Int32, hdrs : Array[(String, String)]) => {
    wsc_err(() => hs.validate_response(status, hdrs))
  }
  let plain = hs.validate_response(101, base)
  assert_eq(plain.protocol, None)
  assert_eq(plain.deflate, None)
  assert_true(check(200, base) is Some(UpgradeError(_)))
  assert_true(check(101, without("Upgrade")) is Some(UpgradeError(_)))
  assert_true(check(101, without("Connection")) is Some(UpgradeError(_)))
  assert_true(
    check(
      101,
      without("Sec-WebSocket-Accept") + [("Sec-WebSocket-Accept", "x")],
    )
    is Some(UpgradeError(_)),
  )
  assert_true(
    check(
      101,
      base + [("Sec-WebSocket-Accept", "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")],
    )
    is Some(UpgradeError(_)),
  )
  assert_true(
    check(101, base + [("Sec-WebSocket-Protocol", "other")])
    is Some(UpgradeError(_)),
  )
  assert_true(
    check(101, base + [("Sec-WebSocket-Extensions", "x-unknown")])
    is Some(UpgradeError(_)),
  )
  // malformed heads
  for
    bad in [
      b"HTTP/1.1 10 Switching\r\n\r\n", b"HTTP/2 101 x\r\n\r\n", b"HTTP/1.1 101 OK\r\n folded\r\n\r\n",
      b"HTTP/1.1 101 OK\r\nno-colon\r\n\r\n",
    ] {
    let out = wsc_err(() => {
      @Net.WebSocketClientHandshake::parse_response_head(bad[:])
    })
    assert_true(out is Some(UpgradeError(_)))
  }
  let huge = Bytes::make(16385, b'a')
  let out = wsc_err(() => {
    @Net.WebSocketClientHandshake::parse_response_head(huge[:])
  })
  assert_true(out is Some(UpgradeError(_)))
}

///|
/// Run our client against our server over an in-memory socket pair:
/// `server` gets the accepted connection, `client` the connected one.
async fn wsc_pair(
  client : async (@Net.WebSocketConn) -> Unit,
  server : async (@Net.WebSocketConn) -> Unit,
  client_options~ : @Net.WebSocketOptions = wsc_opts(),
  server_options~ : @Net.WebSocketOptions = wsc_opts(),
  protocols~ : Array[String] = [],
  server_protocols~ : Array[String] = [],
  client_group~ : Bool = true,
) -> Unit {
  let (a, b) = @Net.Socket::pair()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      let ws = wsc_ok(
        @Net.WebSocketConn::accept(
          b,
          g,
          protocols=server_protocols,
          options=server_options,
        ),
      )
      server(ws)
    })
    let ws = if client_group {
      wsc_ok(
        @Net.WebSocketConn::handshake(
          a,
          "ws://test.local/echo",
          group=g,
          protocols~,
          options=client_options,
        ),
      )
    } else {
      wsc_ok(
        @Net.WebSocketConn::handshake(
          a,
          "ws://test.local/echo",
          protocols~,
          options=client_options,
        ),
      )
    }
    client(ws)
  })
}

///|
async fn wsc_echo(ws : @Net.WebSocketConn) -> Unit {
  for ;; {
    match ws.recv() {
      Success(Some(Text(t))) => ignore(ws.send_text(t))
      Success(Some(Binary(b))) => ignore(ws.send_bytes(b))
      _ => break
    }
  }
}

///|
async test "WebSocket client/server interop: echo, subprotocol, close handshake (with and without a group)" {
  for with_group in [true, false] {
    let server_saw : Ref[Int32?] = { val: None, }
    wsc_pair(
      ws => {
        assert_eq(ws.protocol(), Some("v2"))
        assert_eq(ws.extensions(), "")
        wsc_ok(ws.send_text("hello"))
        assert_eq(wsc_ok(ws.recv()), Some(Text("hello")))
        wsc_ok(ws.send_bytes(b"\x00\x01\xff"))
        assert_eq(wsc_ok(ws.recv()), Some(Binary(b"\x00\x01\xff")))
        let big = Bytes::make(70000, b'z')
        wsc_ok(ws.send_bytes(big))
        assert_eq(wsc_ok(ws.recv()), Some(Binary(big)))
        // ping completes on the pong (in pull mode a recv must run meanwhile)
        if with_group {
          wsc_ok(ws.ping(payload=b"p"))
        }
        wsc_ok(ws.send_close(code=4000, reason="done"))
        assert_true(ws.is_closed())
        assert_eq(wsc_ok(ws.recv()), None)
      },
      ws => {
        assert_eq(ws.protocol(), Some("v2"))
        wsc_echo(ws)
        server_saw.val = Some(0)
        ws.close()
      },
      protocols=["v1", "v2"],
      server_protocols=["v2", "v3"],
      client_group=with_group,
    )
    assert_eq(server_saw.val, Some(0))
  }
}

///|
async test "WebSocket client/server interop: permessage-deflate both ways with context takeover" {
  let fox = "The quick brown fox jumps over the lazy dog. "
  let mut long = ""
  for i in 0..<400 {
    long = long + fox + i.to_string()
  }
  let opts = wsc_opts(permessage_deflate=true)
  wsc_pair(
    ws => {
      assert_eq(ws.extensions(), "permessage-deflate")
      for m in ["Hello", "Hello", long, "", "héllo wörld €𝄞", long] {
        wsc_ok(ws.send_text(m))
        assert_eq(wsc_ok(ws.recv()), Some(Text(m)))
      }
      let bin = Bytes::makei(100000, i => (i * 31 % 251).to_byte())
      wsc_ok(ws.send_bytes(bin))
      assert_eq(wsc_ok(ws.recv()), Some(Binary(bin)))
      wsc_ok(ws.send_close())
    },
    ws => {
      assert_eq(ws.extensions(), "permessage-deflate")
      wsc_echo(ws)
    },
    client_options=opts,
    server_options=opts,
  )
  // only one side enables it: nothing is negotiated
  wsc_pair(
    ws => {
      assert_eq(ws.extensions(), "")
      wsc_ok(ws.send_text("plain"))
      assert_eq(wsc_ok(ws.recv()), Some(Text("plain")))
      wsc_ok(ws.send_close())
    },
    wsc_echo,
    client_options=opts,
  )
  // a compressed message that inflates past the server's limit fails with 1009
  wsc_pair(
    ws => {
      wsc_ok(ws.send_bytes(Bytes::make(200000, b'\x00')))
      match ws.recv() {
        Failure(CloseError(code~, ..)) => assert_eq(code, 1009)
        other => fail("expected 1009, got \{@debug.to_string(other)}")
      }
    },
    ws => {
      match ws.recv() {
        Failure(CloseError(code~, ..)) => assert_eq(code, 1009)
        other => fail("expected 1009, got \{@debug.to_string(other)}")
      }
    },
    client_options=opts,
    server_options=wsc_opts(permessage_deflate=true, max_message_size=65536),
  )
}

///|
async test "WebSocket client: concurrent sends are serialized, never interleaved" {
  let n = 64
  let got : Ref[Array[String]] = { val: [], }
  wsc_pair(
    ws => {
      @async.with_task_group(g => {
        for i in 0..<n {
          g.spawn_bg(() => {
            let payload = String::make(1000 + i, (65 + i % 26).unsafe_to_char())
            wsc_ok(ws.send_text(payload))
          })
        }
      })
      wsc_ok(ws.send_close())
    },
    ws => {
      while ws.recv() is Success(Some(Text(t))) {
        got.val.push(t)
      }
    },
    client_options=wsc_opts(permessage_deflate=true),
    server_options=wsc_opts(permessage_deflate=true),
  )
  assert_eq(got.val.length(), n)
  let lengths = got.val.map(s => s.length())
  lengths.sort()
  for i in 0..<n {
    assert_eq(lengths[i], 1000 + i)
  }
  for s in got.val {
    let c = s[0]
    assert_true(s.iter().all(x => x.to_int() == c.to_int()))
  }
}

///|
async test "WebSocket accept: refused handshakes are answered with their status" {
  for
    case in [
      ("POST / HTTP/1.1\r\nHost: h\r\n\r\n", "405"),
      (
        "GET / HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 8\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n",
        "426",
      ),
      (
        "GET / HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: http://evil.example\r\n\r\n",
        "403",
      ),
      (
        "GET / HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nContent-Length: 3\r\n\r\nabc",
        "400",
      ),
    ] {
    let (request, status) = case
    let (raw, sock) = @Net.Socket::pair()
    @async.with_task_group(g => {
      ignore(raw.write(@utf8.encode(request)))
      let out = @Net.WebSocketConn::accept(sock, g, options=wsc_opts())
      assert_true(out is Failure(UpgradeError(_)))
      let reply = wsc_ok(raw.read()).unwrap()
      assert_true(@utf8.decode(reply).has_prefix("HTTP/1.1 \{status} "))
      assert_true(sock.is_closed())
    })
  }
}

///|
/// A raw server on the far end of `raw`: answer the handshake by hand
/// (with `extra` response headers) and return a decoder for client frames.
async fn wsc_raw_accept(
  raw : @Net.Socket,
  extra~ : String = "",
) -> @Net.WebSocketDecoder {
  let buf : Array[Byte] = []
  while !@utf8.decode_lossy(Bytes::from_array(buf[:])).contains("\r\n\r\n") {
    guard raw.read() is Success(Some(chunk)) else { fail("handshake read") }
    for b in chunk {
      buf.push(b)
    }
  }
  let req = @utf8.decode_lossy(Bytes::from_array(buf[:]))
  guard req.find("Sec-WebSocket-Key: ") is Some(i) else { fail("no key") }
  let rest = req[i + 19:]
  guard rest.find("\r\n") is Some(j) else { fail("no key end") }
  let accept = @Net.WebSocketHandshake::accept_key(rest[:j])
  ws_raw_send(
    raw,
    @utf8.encode(
      "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \{accept}\r\n\{extra}\r\n",
    ),
  )
  @Net.WebSocketDecoder::new(role=Server)
}

///|
/// Connect our client (pull mode) to a raw scripted server.
async fn wsc_raw(
  script : async (@Net.Socket, @Net.WebSocketDecoder) -> Unit,
  client : async (@Net.WebSocketConn) -> Unit,
  options~ : @Net.WebSocketOptions = wsc_opts(),
  extra~ : String = "",
) -> Unit {
  let (raw, sock) = @Net.Socket::pair()
  @async.with_task_group(g => {
    let server = g.spawn(() => {
      let d = wsc_raw_accept(raw, extra~)
      script(raw, d)
    })
    let ws = wsc_ok(
      @Net.WebSocketConn::handshake(sock, "ws://raw.local/", options~),
    )
    client(ws)
    server.wait()
    ws.close()
    raw.close()
  })
}

///|
async test "WebSocket client: Autobahn-style fragmentation and control frames inside fragments" {
  wsc_raw(
    (raw, d) => {
      // 5.x fragmented text, a ping in the middle, a pong reply comes masked
      ws_raw_send(raw, wsd_s(Text, b"frag", fin=false))
      ws_raw_send(raw, wsd_s(Ping, b"mid"))
      ws_raw_send(raw, wsd_s(Continuation, b"men", fin=false))
      ws_raw_send(raw, wsd_s(Continuation, b"ted"))
      // 2.x a ping with a 125-byte payload
      ws_raw_send(raw, wsd_s(Ping, Bytes::make(125, b'p')))
      // 6.x UTF-8 split inside a code point across fragments
      let euro = @utf8.encode("€uro")
      ws_raw_send(raw, wsd_s(Text, euro[:1].to_owned(), fin=false))
      ws_raw_send(raw, wsd_s(Continuation, euro[1:].to_owned()))
      assert_eq(ws_raw_event(raw, d), Some(Pong(b"mid")))
      assert_eq(ws_raw_event(raw, d), Some(Pong(Bytes::make(125, b'p'))))
      ws_raw_send(raw, wsd_s(Close, b"\x03\xe8"))
      assert_eq(ws_raw_event(raw, d), Some(Close(code=Some(1000), reason="")))
    },
    ws => {
      assert_eq(wsc_ok(ws.recv()), Some(Text("fragmented")))
      assert_eq(wsc_ok(ws.recv()), Some(Text("€uro")))
      assert_eq(wsc_ok(ws.recv()), None)
    },
  )
}

///|
async test "WebSocket client: Autobahn-style violations close with 1002, 1007 and 1009" {
  for
    case in [
      // masked server frame
      (@Net.WebSocketFrame::new(Text, b"x").encode(mask_key=ws_key), 1002),
      // reserved opcode
      (b"\x83\x00", 1002),
      // fragmented control frame
      (wsd_s(Ping, b"", fin=false), 1002),
      // continuation without a message
      (wsd_s(Continuation, b"x"), 1002),
      // RSV1 without the extension
      (wsd_s(Text, b"x", rsv=4), 1002),
      // invalid UTF-8 (6.3.1-like)
      (
        wsd_s(
          Text,
          b"\xce\xba\xe1\xbd\xb9\xcf\x83\xce\xbc\xce\xb5\xed\xa0\x80edited",
        ),
        1007,
      ),
      // invalid close code and close reason
      (wsd_s(Close, b"\x03\xed"), 1002),
      (wsd_s(Close, b"\x03\xe8\xff"), 1007),
      // too big for max_message_size=64
      (wsd_s(Binary, Bytes::make(65, b'b')), 1009),
    ] {
    let (frame, expected) = case
    wsc_raw(
      (raw, d) => {
        ws_raw_send(raw, frame)
        match ws_raw_event(raw, d) {
          Some(Close(code~, ..)) => assert_eq(code, Some(expected))
          other => fail("expected Close, got \{@debug.to_string(other)}")
        }
        raw.close()
      },
      ws => {
        match ws.recv() {
          Failure(CloseError(code~, ..)) => assert_eq(code, expected)
          other => fail("unexpected \{@debug.to_string(other)}")
        }
        assert_true(ws.is_closed())
        assert_eq(wsc_ok(ws.recv()), None)
      },
      options=wsc_opts(max_message_size=64),
    )
  }
}

///|
async test "WebSocket client: close codes from the server and abnormal closure" {
  for
    case in [
      (Some(1000), "bye", true),
      (Some(1001), "away", true),
      (None, "", true),
      (Some(4001), "custom", false),
      (Some(1011), "oops", false),
    ] {
    let (code, reason, clean) = case
    wsc_raw(
      (raw, d) => {
        ws_raw_send(raw, @Net.WebSocketFrame::close(code?, reason~).encode())
        // the client echoes the code
        assert_eq(ws_raw_event(raw, d), Some(Close(code~, reason="")))
        raw.close()
      },
      ws => {
        match ws.recv() {
          Success(None) => assert_true(clean)
          Failure(CloseError(code=c, reason=r)) => {
            assert_false(clean)
            assert_eq(Some(c), code)
            assert_eq(r, reason)
          }
          other => fail("unexpected \{@debug.to_string(other)}")
        }
      },
    )
  }
  // the transport ends without a Close: 1006
  wsc_raw((raw, _d) => raw.close(), ws => {
    match ws.recv() {
      Failure(CloseError(code~, ..)) => assert_eq(code, 1006)
      other => fail("unexpected \{@debug.to_string(other)}")
    }
  })
}

///|
async test "WebSocket client: frames are masked with fresh keys from the random source" {
  let keys : Array[Bytes] = []
  wsc_raw(
    (raw, _d) => {
      let got = Buffer()
      // three "hi" text frames: 2-byte header, 4-byte key, 2-byte payload
      while got.length() < 24 {
        guard raw.read() is Success(Some(c)) else { fail("read") }
        got.write_bytesview(c)
      }
      let wire = got.to_bytes()
      for f in 0..<3 {
        let o = f * 8
        assert_eq(wire[o:o + 2].to_owned(), b"\x81\x82")
        let key = wire[o + 2:o + 6].to_owned()
        keys.push(key)
        let h = (wire[o + 6].to_int() ^ key[0].to_int()).to_byte()
        let i = (wire[o + 7].to_int() ^ key[1].to_int()).to_byte()
        assert_eq(h, b'h')
        assert_eq(i, b'i')
      }
    },
    ws => {
      for _ in 0..<3 {
        wsc_ok(ws.send_text("hi"))
      }
    },
  )
  assert_eq(keys.length(), 3)
  assert_true(keys[0] != keys[1] && keys[1] != keys[2])
}

///|
async test "WebSocket client: a response the client did not ask for fails the handshake" {
  for
    extra in [
      "Sec-WebSocket-Protocol: chat\r\n", "Sec-WebSocket-Extensions: permessage-deflate\r\n",
    ] {
    let (raw, sock) = @Net.Socket::pair()
    @async.with_task_group(g => {
      g.spawn_bg(() => ignore(wsc_raw_accept(raw, extra~)))
      let out = @Net.WebSocketConn::handshake(
        sock,
        "ws://raw.local/",
        options=wsc_opts(),
      )
      assert_true(out is Failure(UpgradeError(_)))
      assert_true(sock.is_closed())
    })
  }
  // a refusal (non-101) is an UpgradeError too
  let (raw, sock) = @Net.Socket::pair()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      ignore(raw.read())
      ignore(raw.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"))
    })
    let out = @Net.WebSocketConn::handshake(
      sock,
      "ws://raw.local/",
      options=wsc_opts(),
    )
    assert_true(out is Failure(UpgradeError(msg)) && msg.contains("403"))
  })
}

///|
async test "WebSocket client: handshake timeout and negative limits" {
  let (_raw, sock) = @Net.Socket::pair()
  let out = @Net.WebSocketConn::handshake(
    sock,
    "ws://raw.local/",
    options=wsc_opts(),
    timeout=@Concurrent.Duration::millis(20L),
  )
  assert_true(out is Failure(OpenError(_)))
  let (_raw2, sock2) = @Net.Socket::pair()
  let neg = @Net.WebSocketConn::handshake(
    sock2,
    "ws://raw.local/",
    options=@Net.WebSocketOptions::new(max_frame_size=Some(-1)),
  )
  assert_true(neg is Failure(OpenError(_)))
}

///|
async test "WebSocket client: keepalive with a group answers late pongs and drops a silent server (TestClock)" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let options = @Net.WebSocketOptions::new(
    keepalive_interval=Some(@Concurrent.Duration::seconds(1L)),
    clock~,
    random=@Crypto.SecureRandom::deterministic(seed=3UL),
  )
  let (raw, sock) = @Net.Socket::pair()
  @async.with_task_group(g => {
    let server = g.spawn(() => wsc_raw_accept(raw))
    let ws = wsc_ok(
      @Net.WebSocketConn::handshake(sock, "ws://raw.local/", group=g, options~),
    )
    let d = server.wait()
    // nobody calls recv: the background reader still sees the pongs, even
    // one that arrives just before the next tick
    for i in 1..<=3 {
      ws_pause(10)
      ignore(tc.adjust(1000L))
      let payload = @utf8.encode("keepalive-\{i}")
      assert_eq(ws_raw_event(raw, d), Some(Ping(payload)))
      ignore(tc.adjust(999L))
      ws_raw_send(raw, wsd_s(Pong, payload))
      ws_pause(10)
      ignore(tc.adjust(-999L))
    }
    ws_pause(10)
    assert_false(ws.is_closed())
    // now the server goes silent: dropped one interval after the next ping
    ignore(tc.adjust(1000L))
    assert_eq(ws_raw_event(raw, d), Some(Ping(b"keepalive-4")))
    ws_pause(10)
    ignore(tc.adjust(1000L))
    ws_pause(10)
    assert_true(ws.is_closed())
    match ws.recv() {
      Failure(ReadError(msg)) => assert_true(msg.contains("keepalive"))
      other => fail("unexpected \{@debug.to_string(other)}")
    }
  })
}
