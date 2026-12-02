///|
/// Run `body` against a live server for `router` and fail the test with the
/// server's error when it does not succeed.
async fn ws_live(
  router : @Http.HttpRouter,
  body : async (Int32) -> Unit,
  options~ : @Http.HttpServerOptions = @Http.HttpServerOptions::new(),
) -> Unit {
  let failure : Ref[String?] = { val: None, }
  let out = @Http.HttpServer::with_live(
    router.to_http_app(),
    async fn(addr) {
      // watchdog: a hang fails the test instead of stalling the run
      @async.with_timeout(20000, () => body(addr.port)) catch {
        err => failure.val = Some(@debug.to_string(err))
      }
      Success(())
    },
    options~,
  )
  if failure.val is Some(msg) {
    fail(msg)
  }
  guard out is Success(_) else {
    fail("server failed: \{@debug.to_string(out)}")
  }
}

///|
fn[A, E : @debug.Debug] ws_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("expected Success, got Failure(\{@debug.to_string(e)})")
    _ => fail("expected Success, got an interruption or defect")
  }
}

///|
/// An echo route: every message is sent back until the client closes.
fn ws_echo_router(
  options~ : @Net.WebSocketOptions = @Net.WebSocketOptions::new(),
  closes? : Ref[Array[String]],
) -> @Http.HttpRouter {
  @Http.HttpRouter::empty().websocket(
    "/echo",
    async fn(ws, _req) {
      for ;; {
        match ws.recv() {
          Success(Some(Text(t))) => ignore(ws.send_text(t))
          Success(Some(Binary(b))) => ignore(ws.send_bytes(b))
          Success(None) => {
            if closes is Some(c) {
              c.val.push("clean")
            }
            break
          }
          other => {
            if closes is Some(c) {
              c.val.push(@debug.to_string(other))
            }
            break
          }
        }
      }
    },
    options~,
  )
}

///|
/// Raw TCP client that performs the opening handshake by hand; returns the
/// socket, the response head and a client-role decoder primed with any bytes
/// read past the head.
async fn ws_raw_open(
  port : Int32,
  path : String,
  headers~ : Array[(String, String)] = [],
  version~ : String = "13",
) -> (@Net.Socket, String, @Net.WebSocketDecoder) {
  let sock = ws_ok(@Net.Socket::connect("127.0.0.1", port))
  let extra = StringBuilder()
  for h in headers {
    extra.write_string("\{h.0}: \{h.1}\r\n")
  }
  let req = "GET \{path} HTTP/1.1\r\nHost: 127.0.0.1:\{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: \{version}\r\n\{extra}\r\n"
  let _ = ws_ok(sock.write(@utf8.encode(req)))
  let d = @Net.WebSocketDecoder::new(role=Client)
  let (head, rest) = ws_read_head(sock)
  d.feed(rest[:])
  (sock, head, d)
}

///|
/// Read an HTTP response head; returns it and the bytes that followed.
async fn ws_read_head(sock : @Net.Socket) -> (String, Bytes) {
  let acc : Array[Byte] = []
  for ;; {
    let n = acc.length()
    if n >= 4 {
      for i in 0..<(n - 3) {
        if acc[i] == b'\r' &&
          acc[i + 1] == b'\n' &&
          acc[i + 2] == b'\r' &&
          acc[i + 3] == b'\n' {
          let head = @utf8.decode_lossy(Bytes::from_array(acc[0:i + 4]))
          return (head, Bytes::from_array(acc[i + 4:]))
        }
      }
    }
    match sock.read() {
      Success(Some(chunk)) =>
        for b in chunk {
          acc.push(b)
        }
      _ => fail("connection closed before the response head")
    }
  }
}

///|
async fn ws_raw_next(
  sock : @Net.Socket,
  d : @Net.WebSocketDecoder,
) -> @Net.WebSocketEvent? {
  for ;; {
    if d.next() is Some(e) {
      return Some(e)
    }
    match sock.read() {
      Success(Some(chunk)) => d.feed(chunk[:])
      _ => return None
    }
  }
}

///|
fn ws_masked(
  opcode : @Net.WebSocketOpcode,
  payload : Bytes,
  fin~ : Bool = true,
) -> Bytes {
  @Net.WebSocketFrame::{ fin, rsv: 0, opcode, payload, }.encode(
    mask_key=b"\x11\x22\x33\x44",
  )
}

///|
async test "Http/WebSocket live: our client echoes text, binary and a fragmented 1 MiB message" {
  ws_live(ws_echo_router(), async fn(port) {
    let url = "ws://127.0.0.1:\{port}/echo"
    let big = Bytes::makei(1048576, i => (i % 251).to_byte())
    let out = @Net.WebSocketConn::with_connect(url, ws => {
      guard ws.send_text("héllo ✓") is Success(_) else {
        return Success(false)
      }
      guard ws.recv() is Success(Some(Text("héllo ✓"))) else {
        return Success(false)
      }
      guard ws.send_bytes(b"\x00\x01\xff") is Success(_) else {
        return Success(false)
      }
      guard ws.recv() is Success(Some(Binary(b"\x00\x01\xff"))) else {
        return Success(false)
      }
      // the client splits large messages into 4 KiB frames
      guard ws.send_bytes(big) is Success(_) else { return Success(false) }
      guard ws.recv() is Success(Some(Binary(b))) && b == big else {
        return Success(false)
      }
      Success(true)
    })
    assert_eq(out, Success(true))
  })
}

///|
async test "Http/WebSocket live: pings in both directions and server-initiated close codes" {
  let router = @Http.HttpRouter::empty()
    .websocket("/ping", async fn(ws, _req) {
      // a server ping completes when the client's recv answers it
      guard ws.ping(payload=b"from-server") is Success(_) else { return }
      ignore(ws.send_text("pinged"))
      // wait for the client to finish its own ping; returning closes 1000
      ignore(ws.recv())
    })
    .websocket("/close", async fn(ws, _req) {
      ignore(ws.send_close(code=4000, reason="bye"))
    })
  ws_live(router, async fn(port) {
    let ping_out = @Net.WebSocketConn::with_connect(
      "ws://127.0.0.1:\{port}/ping",
      ws => {
        let got : Ref[Bool] = { val: false, }
        @async.with_task_group(tg => {
          // keep receiving until the server closes: a pong is only
          // processed while a recv is running
          tg.spawn_bg(() => {
            for ;; {
              match ws.recv() {
                Success(Some(Text("pinged"))) => got.val = true
                Success(Some(_)) => ()
                _ => break
              }
            }
          })
          // the client's own ping is answered by the server's reader
          guard ws.ping(payload=b"from-client") is Success(_) else {
            fail("client ping failed")
          }
          ignore(ws.send_text("done"))
        })
        Success(got.val)
      },
    )
    assert_eq(ping_out, Success(true))
    let close_out = @Net.WebSocketConn::with_connect(
      "ws://127.0.0.1:\{port}/close",
      ws => Success(ws.recv()),
    )
    match close_out {
      Success(Failure(CloseError(code~, reason~))) => {
        assert_eq(code, 4000)
        assert_eq(reason, "bye")
      }
      other => fail("unexpected \{@debug.to_string(other)}")
    }
  })
}

///|
async test "Http/WebSocket live: client close codes reach the handler" {
  let closes : Ref[Array[String]] = { val: [], }
  ws_live(ws_echo_router(closes~), async fn(port) {
    let url = "ws://127.0.0.1:\{port}/echo"
    let ws = ws_ok(@Net.WebSocketConn::connect(url))
    let _ = ws_ok(ws.send_close(code=4001, reason="custom"))
    let ws2 = ws_ok(@Net.WebSocketConn::connect(url))
    let _ = ws_ok(ws2.send_close())
    for _ in 0..<500 {
      if closes.val.length() == 2 {
        break
      }
      @async.sleep(10)
    }
  })
  assert_eq(closes.val.length(), 2)
  assert_true(closes.val.contains("clean"))
  assert_true(
    closes.val.iter().any(s => s.contains("4001") && s.contains("custom")),
  )
}

///|
async test "Http/WebSocket live: oversized message fails with 1009 on both sides" {
  let closes : Ref[Array[String]] = { val: [], }
  let options = @Net.WebSocketOptions::new(max_message_size=Some(1024))
  ws_live(ws_echo_router(options~, closes~), async fn(port) {
    let out = @Net.WebSocketConn::with_connect("ws://127.0.0.1:\{port}/echo", ws => {
      ignore(ws.send_text("small"))
      guard ws.recv() is Success(Some(Text("small"))) else {
        return Success(-1)
      }
      ignore(ws.send_bytes(Bytes::make(2048, b'x')))
      match ws.recv() {
        Failure(CloseError(code~, ..)) => Success(code)
        _ => Success(-2)
      }
    })
    assert_eq(out, Success(1009))
    for _ in 0..<500 {
      if closes.val.length() == 1 {
        break
      }
      @async.sleep(10)
    }
  })
  assert_eq(closes.val.length(), 1)
  assert_true(closes.val[0].contains("1009"))
}

///|
async test "Http/WebSocket live: raw client frames: invalid UTF-8 -> 1007, unmasked -> 1002, fragments" {
  ws_live(ws_echo_router(), async fn(port) {
    // fragmented text with a ping in between, then a close handshake
    let (sock, head, d) = ws_raw_open(port, "/echo")
    defer sock.close()
    assert_true(head.has_prefix("HTTP/1.1 101"))
    assert_true(head.contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
    let _ = ws_ok(sock.write(ws_masked(Text, b"Hel", fin=false)))
    let _ = ws_ok(sock.write(ws_masked(Ping, b"mid")))
    let _ = ws_ok(sock.write(ws_masked(Continuation, b"lo")))
    assert_eq(ws_raw_next(sock, d), Some(Pong(b"mid")))
    assert_eq(ws_raw_next(sock, d), Some(Message(Text("Hello"))))
    let _ = ws_ok(sock.write(ws_masked(Close, b"\x03\xe8")))
    assert_eq(ws_raw_next(sock, d), Some(Close(code=Some(1000), reason="")))
    assert_eq(ws_raw_next(sock, d), None)
    // invalid UTF-8
    let (sock, _, d) = ws_raw_open(port, "/echo")
    defer sock.close()
    let _ = ws_ok(sock.write(ws_masked(Text, b"ok \xed\xa0\x80")))
    match ws_raw_next(sock, d) {
      Some(Close(code~, ..)) => assert_eq(code, Some(1007))
      other => fail("expected 1007, got \{@debug.to_string(other)}")
    }
    // a failed connection discards input until the peer closes
    let _ = ws_ok(sock.write(ws_masked(Text, b"ignored")))
    sock.close()
    // unmasked frame
    let (sock, _, d) = ws_raw_open(port, "/echo")
    defer sock.close()
    let _ = ws_ok(sock.write(@Net.WebSocketFrame::new(Text, b"plain").encode()))
    match ws_raw_next(sock, d) {
      Some(Close(code~, ..)) => assert_eq(code, Some(1002))
      other => fail("expected 1002, got \{@debug.to_string(other)}")
    }
  })
}

///|
async test "Http/WebSocket live: handshake rejections, subprotocols and keep-alive before upgrade" {
  let router = ws_echo_router().websocket(
    "/proto",
    async fn(ws, _req) { ignore(ws.send_text(ws.protocol().unwrap_or("none"))) },
    protocols=["v1", "v2"],
  )
  ws_live(router, async fn(port) {
    let (s1, h1, _) = ws_raw_open(port, "/echo", version="8")
    s1.close()
    assert_true(h1.has_prefix("HTTP/1.1 426"))
    assert_true(h1.to_lower().contains("sec-websocket-version: 13"))
    let (s2, h2, _) = ws_raw_open(port, "/echo", headers=[
      ("Origin", "http://evil.example"),
    ])
    s2.close()
    assert_true(h2.has_prefix("HTTP/1.1 403"))
    let (s3, h3, _) = ws_raw_open(port, "/echo", headers=[
      ("Origin", "http://127.0.0.1:\{port}"),
    ])
    s3.close()
    assert_true(h3.has_prefix("HTTP/1.1 101"))
    // a plain GET on a WebSocket route
    let plain = ws_ok(
      @Http.HttpClient::live().get("http://127.0.0.1:\{port}/echo"),
    )
    assert_eq(plain.status, 400)
    // subprotocol: server preference among the offered ones
    let (s4, h4, d4) = ws_raw_open(port, "/proto", headers=[
      ("Sec-WebSocket-Protocol", "v2, v1"),
    ])
    defer s4.close()
    assert_true(h4.to_lower().contains("sec-websocket-protocol: v1"))
    assert_eq(ws_raw_next(s4, d4), Some(Message(Text("v1"))))
    // an HTTP request, then an upgrade on the same keep-alive connection
    let sock = ws_ok(@Net.Socket::connect("127.0.0.1", port))
    defer sock.close()
    let get = "GET /missing HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n"
    let _ = ws_ok(sock.write(@utf8.encode(get)))
    let (first, rest) = ws_read_head(sock)
    assert_true(first.has_prefix("HTTP/1.1 404"))
    assert_eq(rest.length(), 0)
    let up = "GET /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: AQIDBAUGBwgJCgsMDQ4PEA==\r\nSec-WebSocket-Version: 13\r\n\r\n"
    let _ = ws_ok(sock.write(@utf8.encode(up)))
    let (second, _) = ws_read_head(sock)
    assert_true(second.has_prefix("HTTP/1.1 101"))
    let d = @Net.WebSocketDecoder::new(role=Client)
    let _ = ws_ok(sock.write(ws_masked(Text, b"after keep-alive")))
    assert_eq(ws_raw_next(sock, d), Some(Message(Text("after keep-alive"))))
  })
}

///|
async test "Http/WebSocket live: upgrade_channel streams bytes both ways" {
  let received : Ref[Array[Bytes]] = { val: [], }
  let router = @Http.HttpRouter::empty().get("/chan", async fn(req) {
    let channel = match req.upgrade_channel() {
      Success(c) => c
      Failure(e) => return Failure(e)
      _ => return Success(@Http.HttpServerResponse::empty(status=500))
    }
    let out = @Stream.Channel::from_array([b"hello"][:])
      .pipe_to(channel)
      .run_collect()
    if out is Success((chunks, _)) {
      received.val = chunks
    }
    Success(@Http.HttpServerResponse::empty())
  })
  ws_live(router, async fn(port) {
    let ws = ws_ok(@Net.WebSocketConn::connect("ws://127.0.0.1:\{port}/chan"))
    defer ws.close()
    let _ = ws_ok(ws.send_text("from client"))
    assert_eq(ws_ok(ws.recv()), Some(Binary(b"hello")))
    assert_eq(ws_ok(ws.recv()), None)
  })
  assert_eq(received.val, [b"from client"])
}

///|
async test "Http/WebSocket live: WebSocketConn::make_channel receives until the server closes" {
  let router = @Http.HttpRouter::empty().websocket("/push", async fn(ws, _req) {
    ignore(ws.send_text("a"))
    ignore(ws.send_bytes(b"b"))
  })
  ws_live(router, async fn(port) {
    let out = @Stream.Channel::never()
      .pipe_to(@Net.WebSocketConn::make_channel("ws://127.0.0.1:\{port}/push"))
      .run_collect()
    match out {
      Success((chunks, _)) => assert_eq(chunks, [b"a", b"b"])
      Failure(e) => fail(e.message())
      _ => fail("make_channel was interrupted")
    }
  })
}

///|
async test "Http/WebSocket live: our engine in client role talks to our server over TCP" {
  ws_live(ws_echo_router(), async fn(port) {
    let (sock, head, d) = ws_raw_open(port, "/echo")
    assert_true(head.has_prefix("HTTP/1.1 101"))
    assert_eq(d.buffered(), 0)
    let out = @Net.WebSocketConn::with_socket(
      sock,
      ws => {
        let big = Bytes::makei(200000, i => (i % 13).to_byte())
        guard ws.send_bytes(big) is Success(_) else { return Success(false) }
        guard ws.recv() is Success(Some(Binary(b))) && b == big else {
          return Success(false)
        }
        guard ws.ping(payload=b"client-ping") is Success(_) else {
          return Success(false)
        }
        guard ws.send_text("bye") is Success(_) else { return Success(false) }
        Success(ws.recv() is Success(Some(Text("bye"))))
      },
      role=Client,
      options=@Net.WebSocketOptions::new(keepalive_interval=None),
    )
    assert_eq(out, Success(true))
    assert_true(sock.is_closed())
  })
}

///|
async test "Http/WebSocket live: 64 concurrent connections echo independently" {
  ws_live(ws_echo_router(), async fn(port) {
    let url = "ws://127.0.0.1:\{port}/echo"
    let ok : Ref[Int32] = { val: 0, }
    @async.with_task_group(tg => {
      for i in 0..<64 {
        tg.spawn_bg(() => {
          let out = @Net.WebSocketConn::with_connect(url, ws => {
            for j in 0..<10 {
              let msg = "c\{i}-m\{j}"
              guard ws.send_text(msg) is Success(_) else {
                return Success(false)
              }
              guard ws.recv() is Success(Some(Text(t))) && t == msg else {
                return Success(false)
              }
            }
            Success(true)
          })
          if out is Success(true) {
            ok.val = ok.val + 1
          }
        })
      }
    })
    assert_eq(ok.val, 64)
  })
}

///|
async test "Http/WebSocket live: upgraded connections hold max_connections slots until closed" {
  let options = @Http.HttpServerOptions::new(max_connections=Some(2))
  ws_live(
    ws_echo_router(),
    async fn(port) {
      let url = "ws://127.0.0.1:\{port}/echo"
      let a = ws_ok(@Net.WebSocketConn::connect(url))
      let b = ws_ok(@Net.WebSocketConn::connect(url))
      ignore(a.send_text("a"))
      assert_eq(ws_ok(a.recv()), Some(Text("a")))
      ignore(b.send_text("b"))
      assert_eq(ws_ok(b.recv()), Some(Text("b")))
      // both slots are taken: a third handshake is not served
      let third = @Net.WebSocketConn::connect(
        url,
        timeout=@Concurrent.Duration::millis(300L),
      )
      assert_true(third is Failure(_))
      ignore(a.send_close())
      a.close()
      let c = ws_ok(
        @Net.WebSocketConn::connect(
          url,
          timeout=@Concurrent.Duration::seconds(10L),
        ),
      )
      ignore(c.send_text("c"))
      assert_eq(ws_ok(c.recv()), Some(Text("c")))
      c.close()
      b.close()
    },
    options~,
  )
}

///|
async test "Http/WebSocket live: server shutdown closes open WebSockets promptly with 1001" {
  let handlers : Ref[Int32] = { val: 0, }
  let router = @Http.HttpRouter::empty().websocket("/hold", async fn(ws, _req) {
    handlers.val = handlers.val + 1
    while ws.recv() is Success(Some(_)) {

    }
    handlers.val = handlers.val - 1
  })
  let results : Ref[Array[String]] = { val: [], }
  let closed_at : Ref[Int64] = { val: 0L, }
  let returned_at : Ref[Int64] = { val: 0L, }
  @async.with_task_group(tg => {
    ws_live(router, async fn(port) {
      for _ in 0..<5 {
        let ws = ws_ok(
          @Net.WebSocketConn::connect("ws://127.0.0.1:\{port}/hold"),
        )
        tg.spawn_bg(() => {
          results.val.push(@debug.to_string(ws.recv()))
          ws.close()
        })
      }
      for _ in 0..<500 {
        if handlers.val == 5 {
          break
        }
        @async.sleep(10)
      }
      assert_eq(handlers.val, 5)
      closed_at.val = @async.now()
    })
    returned_at.val = @async.now()
  })
  assert_eq(handlers.val, 0)
  // the default graceful timeout is 20 s: the WebSockets did not wait for it
  assert_true(returned_at.val - closed_at.val < 5000L)
  assert_eq(results.val.length(), 5)
  for r in results.val {
    // 1001 going away is a clean close for the client
    assert_eq(r, "Success(None)")
  }
}

///|
test "Http/WebSocket: in-process requests are not upgradeable" {
  let req = @Http.HttpServerRequest::make(
    Get,
    "/ws",
    headers=@Http.Headers::from_input([
      ("upgrade", "websocket"),
      ("connection", "Upgrade"),
    ]),
  )
  assert_true(req.is_websocket_upgrade())
  assert_true(req.upgrade_channel() is Failure(RequestParseError(..)))
  let plain = @Http.HttpServerRequest::make(Get, "/ws")
  assert_false(plain.is_websocket_upgrade())
  assert_true(plain.upgrade_channel() is Failure(RequestParseError(..)))
}
