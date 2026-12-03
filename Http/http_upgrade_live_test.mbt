///|
/// Read exactly `n` bytes from `sock` as UTF-8 text.
async fn up_read_n(sock : @Net.Socket, n : Int32) -> String {
  let acc : Array[Byte] = []
  while acc.length() < n {
    match sock.read() {
      Success(Some(chunk)) =>
        for b in chunk {
          acc.push(b)
        }
      other => fail("upgraded connection ended early: \{other.map(_ => ())}")
    }
  }
  @utf8.decode_lossy(Bytes::from_array(acc[:]))
}

///|
/// Echo every chunk until the peer closes.
async fn up_echo_loop(sock : @Net.Socket) -> Unit {
  for ;; {
    match sock.read() {
      Success(Some(chunk)) => if !(sock.write(chunk) is Success(_)) { break }
      _ => break
    }
  }
}

///|
/// An upgrade route handler: switch (to `protocol`, or the first offered
/// one), optionally greet with the chosen protocol, then echo.
fn up_handler(
  protocol? : String,
  greet~ : Bool = false,
  headers~ : Array[(String, String)] = [],
) -> async (@Http.HttpServerRequest) -> @Concurrent.Outcome[
  @Http.HttpServerResponse,
  @Http.HttpServerError,
] {
  async fn(req) {
    match req.upgrade_socket(protocol?, headers=headers[:]) {
      Success(sock) => {
        if greet {
          let chosen = req.upgrade_protocols()
          ignore(sock.write_string("hello \{chosen[0]}"))
        }
        up_echo_loop(sock)
        Success(@Http.HttpServerResponse::empty())
      }
      Failure(e) => Failure(e)
      _ => Success(@Http.HttpServerResponse::empty(status=500))
    }
  }
}

///|
fn up_router() -> @Http.HttpRouter {
  @Http.HttpRouter::empty()
  .get("/echo", up_handler(protocol="echo/1", headers=[("X-Upgraded", "yes")]))
  .get("/greet", up_handler(greet=true))
  .post("/body", up_handler(protocol="echo/1"))
  .get("/bad-header", up_handler(headers=[("Bad Name", "x")]))
  .get("/plain", _req => Success(@Http.HttpServerResponse::text("plain")))
}

///|
fn up_url(port : Int32, path : String) -> String {
  "http://127.0.0.1:\{port}\{path}"
}

///|
/// Send a raw request on a fresh TCP connection; returns the socket, the
/// response head and the bytes read past it.
async fn up_raw(port : Int32, raw : String) -> (@Net.Socket, String, Bytes) {
  let sock = ws_ok(@Net.Socket::connect("127.0.0.1", port))
  ignore(ws_ok(sock.write(@utf8.encode(raw))))
  let (head, rest) = ws_read_head(sock)
  (sock, head, rest)
}

///|
async test "Http/upgrade live: client and server switch to a custom protocol" {
  ws_live(up_router(), async fn(port) {
    let client = @Http.HttpClient::live()
    let req = @Http.HttpClientRequest::get(up_url(port, "/echo")).upgrade(
      protocol="echo/1",
    )
    let resp = ws_ok(client.execute(req))
    assert_eq(resp.status, 101)
    assert_eq(resp.headers.get("upgrade"), Some("echo/1"))
    assert_eq(resp.headers.get("x-upgraded"), Some("yes"))
    let sock = ws_ok(resp.upgrade())
    defer sock.close()
    // the connection can be taken once
    guard resp.upgrade() is Failure(TransportError(description~, ..)) else {
      fail("second upgrade() should fail")
    }
    assert_true(description.contains("already taken"))
    assert_eq(sock.remote_address().map(a => a.port), Some(port))
    ignore(ws_ok(sock.write_string("ping")))
    assert_eq(up_read_n(sock, 4), "ping")
    ignore(ws_ok(sock.write(@utf8.encode("x".repeat(70000)))))
    assert_eq(up_read_n(sock, 70000), "x".repeat(70000))
  })
}

///|
async test "Http/upgrade live: bytes sent right after the switch come first on both sides" {
  ws_live(up_router(), async fn(port) {
    // the server writes as soon as it switched: the client socket reads it
    // even when it arrived together with the response head
    let client = @Http.HttpClient::live()
    let resp = ws_ok(
      client.execute(
        @Http.HttpClientRequest::get(up_url(port, "/greet")).upgrade(
          protocol="Greet/2, other",
        ),
      ),
    )
    assert_eq(resp.status, 101)
    assert_eq(resp.headers.get("upgrade"), Some("Greet/2"))
    let sock = ws_ok(resp.upgrade())
    assert_eq(up_read_n(sock, 13), "hello Greet/2")
    sock.close()
    // a client that pipelines protocol bytes behind its request head
    let (raw, head, rest) = up_raw(
      port, "GET /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: echo/1\r\nConnection: Upgrade\r\n\r\nearly",
    )
    defer raw.close()
    assert_true(
      head.has_prefix("HTTP/1.1 101 Switching Protocols\r\n"),
      msg=head,
    )
    let echoed = @utf8.decode_lossy(rest) + up_read_n(raw, 5 - rest.length())
    assert_eq(echoed, "early")
  })
}

///|
async test "Http/upgrade live: refused upgrades are answered and never switch" {
  ws_live(up_router(), async fn(port) {
    let client = @Http.HttpClient::live()
    // no Upgrade header at all: 426 announcing the protocol
    let plain = ws_ok(client.get(up_url(port, "/echo")))
    assert_eq(plain.status, 426)
    assert_eq(plain.headers.get("upgrade"), Some("echo/1"))
    guard plain.upgrade() is Failure(StatusCodeError(status=426, ..)) else {
      fail("upgrade() of a 426 should be a StatusCodeError")
    }
    // another protocol offered: 426 as well
    let other = ws_ok(
      client.execute(
        @Http.HttpClientRequest::get(up_url(port, "/echo")).upgrade(
          protocol="other/2",
        ),
      ),
    )
    assert_eq(other.status, 426)
    let other_text = ws_ok(other.text())
    assert_true(other_text.contains("echo/1"), msg=other_text)
    // no protocol to choose from and none requested: 400
    let greet = ws_ok(client.get(up_url(port, "/greet")))
    assert_eq(greet.status, 400)
    // invalid response headers fail without answering: the handler's
    // failure is sent as a normal response
    let bad = ws_ok(
      client.execute(
        @Http.HttpClientRequest::get(up_url(port, "/bad-header")).upgrade(
          protocol="x",
        ),
      ),
    )
    assert_eq(bad.status, 400)
    // Upgrade without the Connection: upgrade token
    let (s1, h1, _) = up_raw(
      port, "GET /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: echo/1\r\nConnection: keep-alive\r\n\r\n",
    )
    s1.close()
    assert_true(h1.has_prefix("HTTP/1.1 400 "), msg=h1)
    // HTTP/1.0 cannot upgrade (RFC 9110 7.8)
    let (s2, h2, _) = up_raw(
      port, "GET /echo HTTP/1.0\r\nHost: 127.0.0.1\r\nUpgrade: echo/1\r\nConnection: Upgrade\r\n\r\n",
    )
    s2.close()
    assert_true(h2.contains(" 426 "), msg=h2)
  })
}

///|
async test "Http/upgrade live: an unread request body is discarded before the switch" {
  ws_live(
    up_router(),
    async fn(port) {
      let client = @Http.HttpClient::live()
      let resp = ws_ok(
        client.execute(
          @Http.HttpClientRequest::post(up_url(port, "/body"))
          .body_text("unread!")
          .upgrade(protocol="echo/1"),
        ),
      )
      assert_eq(resp.status, 101)
      let sock = ws_ok(resp.upgrade())
      defer sock.close()
      ignore(ws_ok(sock.write_string("after")))
      assert_eq(up_read_n(sock, 5), "after")
      // a chunked body past max_body_size is refused with 413
      let (raw, head, _) = up_raw(
        port, "POST /body HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: echo/1\r\nConnection: Upgrade\r\nTransfer-Encoding: chunked\r\n\r\n20\r\n0123456789abcdef0123456789abcdef\r\n0\r\n\r\n",
      )
      raw.close()
      assert_true(head.has_prefix("HTTP/1.1 413 "), msg=head)
    },
    options=@Http.HttpServerOptions::new(max_body_size=Some(16L)),
  )
}

///|
async test "Http/upgrade live: an upgraded connection never returns to the pool" {
  ws_live(up_router(), async fn(port) {
    let pool = @Http.HttpClientPool::new()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(ws_ok(ws_ok(client.get(up_url(port, "/plain"))).text()), "plain")
    assert_eq(pool.stats().idle, 1)
    // the upgrade reuses the idle connection, which then leaves the pool
    let resp = ws_ok(
      client.execute(
        @Http.HttpClientRequest::get(up_url(port, "/echo")).upgrade(
          protocol="echo/1",
        ),
      ),
    )
    assert_eq(resp.status, 101)
    let sock = ws_ok(resp.upgrade())
    defer sock.close()
    let stats = pool.stats()
    assert_eq(stats.reused, 1)
    assert_eq(stats.open, 0)
    assert_eq(stats.idle, 0)
    assert_eq(stats.in_use, 0)
    // the next request opens a new connection
    assert_eq(ws_ok(ws_ok(client.get(up_url(port, "/plain"))).text()), "plain")
    assert_eq(pool.stats().connections_opened, 2)
    // closing the pool leaves the upgraded connection alone
    pool.close()
    ignore(ws_ok(sock.write_string("still open")))
    assert_eq(up_read_n(sock, 10), "still open")
  })
}

///|
async test "Http/upgrade live: a 101 to a request without Upgrade is a transport error" {
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(_conn, _req, _head, tcp) {
      tcp.write(
        b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: x\r\nConnection: Upgrade\r\n\r\n",
      )
      false
    })
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let out = @Http.HttpClient::live(pool~).get(srv.url("/"))
    guard out is Failure(TransportError(description~, ..)) else {
      fail("expected a TransportError, got \{out.map(_ => ())}")
    }
    assert_true(description.contains("without an Upgrade header"))
    assert_eq(pool.stats().open, 0)
    tg.return_immediately()
  })
}

///|
async test "Http/upgrade live: closing the request scope closes the upgraded connection" {
  ws_live(up_router(), async fn(port) {
    let scope = @Async.AsyncScope::new()
    let resp = ws_ok(
      @Http.HttpClient::live().execute(
        @Http.HttpClientRequest::get(up_url(port, "/echo")).upgrade(
          protocol="echo/1",
        ),
        scope~,
      ),
    )
    let sock = ws_ok(resp.upgrade())
    assert_false(sock.is_closed())
    ignore(scope.close_sequential(Succeeded, 5000))
    assert_true(sock.is_closed())
  })
}

///|
async test "Http/upgrade live: a WebSocket runs over a client upgrade" {
  ws_live(ws_echo_router(), async fn(port) {
    let resp = ws_ok(
      @Http.HttpClient::live().execute(
        @Http.HttpClientRequest::get(
          up_url(port, "/echo"),
          headers=@Http.Headers::from_input([
            ("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="),
            ("Sec-WebSocket-Version", "13"),
          ]),
        ).upgrade(),
      ),
    )
    assert_eq(resp.status, 101)
    assert_eq(
      resp.headers.get("sec-websocket-accept"),
      Some("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="),
    )
    @async.with_task_group(group => {
      let ws = @Net.WebSocketConn::from_socket(
        ws_ok(resp.upgrade()),
        group,
        role=Client,
      )
      ignore(ws_ok(ws.send_text("over http")))
      guard ws.recv() is Success(Some(Text(text))) else {
        fail("expected the echoed text")
      }
      assert_eq(text, "over http")
      ignore(ws.send_close(code=1000, reason=""))
      ws.close()
    })
  })
}

///|
/// Wait (bounded) until `ready` holds; the server records its side of a
/// test from the handler, which may still run when the client is done.
async fn up_wait_until(ready : () -> Bool) -> Unit {
  for _ in 0..<1000 {
    if ready() {
      return
    }
    @async.sleep(5)
  }
  fail("timed out waiting for the server side")
}

///|
async test "Http/upgrade live: upgrade_channel switches other protocols to a raw byte channel" {
  let received : Map[String, String] = Map([])
  fn route(
    name : String,
    input : @Stream.Channel[
      Bytes,
      Unit,
      @Http.HttpServerError,
      Unit,
      Unit,
      Unit,
    ],
  ) -> async (@Http.HttpServerRequest) -> @Concurrent.Outcome[
    @Http.HttpServerResponse,
    @Http.HttpServerError,
  ] {
    async fn(req) {
      let channel = match req.upgrade_channel() {
        Success(c) => c
        Failure(e) => return Failure(e)
        _ => return Success(@Http.HttpServerResponse::empty(status=500))
      }
      let out = input.pipe_to(channel).run_collect()
      received[name] = match out {
        Success((chunks, _)) =>
          chunks.fold(init="", (acc, b) => acc + @utf8.decode_lossy(b))
        _ => "failed"
      }
      Success(@Http.HttpServerResponse::empty())
    }
  }
  let router = @Http.HttpRouter::empty()
    .get(
      "/send",
      route("send", @Stream.Channel::from_array([b"hello", b" raw"][:])),
    )
    .get("/recv", route("recv", @Stream.Channel::never()))
  ws_live(router, async fn(port) {
    // a non-WebSocket protocol, with bytes pipelined behind the head; the
    // written chunks arrive as raw bytes (no WebSocket framing), and the end
    // of the channel's input closes the connection
    let (sock, head, rest) = up_raw(
      port, "GET /send HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: raw/1\r\nConnection: Upgrade\r\n\r\nearly",
    )
    defer sock.close()
    assert_true(
      head.has_prefix("HTTP/1.1 101 Switching Protocols\r\n"),
      msg=head,
    )
    let lower = head.to_lower()
    assert_true(lower.contains("upgrade: raw/1\r\n"), msg=head)
    assert_true(lower.contains("connection: upgrade\r\n"), msg=head)
    let got = @utf8.decode_lossy(rest) + up_read_n(sock, 9 - rest.length())
    assert_eq(got, "hello raw")
    assert_true(sock.read() is Success(None))
    // the server's reads end with the connection: the channel completes
    up_wait_until(() => received.contains("send"))
    // bytes from the client flow out of the channel until it closes
    let (sock2, head2, _) = up_raw(
      port, "GET /recv HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: raw/1\r\nConnection: Upgrade\r\n\r\nearly ",
    )
    assert_true(head2.has_prefix("HTTP/1.1 101 "), msg=head2)
    ignore(ws_ok(sock2.write_string("from client")))
    sock2.close()
    up_wait_until(() => received.contains("recv"))
  })
  assert_eq(received.get("send"), Some("early"))
  assert_eq(received.get("recv"), Some("early from client"))
}

///|
async test "Http/upgrade live: upgrade_socket is refused with 503 while the server shuts down" {
  let entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let go : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let refused : Ref[String?] = { val: None, }
  let router = @Http.HttpRouter::empty()
    .get("/plain", _req => Success(@Http.HttpServerResponse::text("plain")))
    .get("/late", async fn(req) {
      ignore(entered.succeed(()))
      ignore(go.wait())
      refused.val = Some(
        match req.upgrade_socket(protocol="echo/1") {
          Failure(RequestParseError(description~, ..)) => description
          other => "unexpected \{other.map(_ => ())}"
        },
      )
      Success(@Http.HttpServerResponse::text("not sent"))
    })
  let server = ws_ok(@Http.HttpServer::live())
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(tg => {
    tg.spawn_bg(() => ignore(server.serve_router(router, scope)))
    // an idle keep-alive connection: the drain closes it, which tells the
    // client that shutdown has started
    let (idle, idle_head, _) = up_raw(
      port, "GET /plain HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n",
    )
    defer idle.close()
    assert_true(idle_head.has_prefix("HTTP/1.1 200 "), msg=idle_head)
    let late = ws_ok(@Net.Socket::connect("127.0.0.1", port))
    defer late.close()
    ignore(
      ws_ok(
        late.write(
          @utf8.encode(
            "GET /late HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: echo/1\r\nConnection: Upgrade\r\n\r\n",
          ),
        ),
      ),
    )
    ignore(entered.wait())
    server.close()
    // drain the idle connection's body bytes ("plain") until the server
    // closes it
    @async.with_timeout(10000, () => {
      while idle.read() is Success(Some(_)) {

      }
    })
    ignore(go.succeed(()))
    let (head, _) = ws_read_head(late)
    assert_true(head.has_prefix("HTTP/1.1 503 "), msg=head)
    // the refusal closes the connection
    @async.with_timeout(10000, () => {
      while late.read() is Success(Some(_)) {

      }
    })
    up_wait_until(() => refused.val is Some(_))
    ignore(scope.close_sequential(Succeeded, 5000))
  })
  assert_eq(refused.val, Some("server is shutting down"))
}

///|
async test "Http/upgrade live: closing the client's upgraded socket wakes its pending read" {
  ws_live(up_router(), async fn(port) {
    let resp = ws_ok(
      @Http.HttpClient::live().execute(
        @Http.HttpClientRequest::get(up_url(port, "/echo")).upgrade(
          protocol="echo/1",
        ),
      ),
    )
    let sock = ws_ok(resp.upgrade())
    @async.with_timeout(10000, () => {
      @async.with_task_group(g => {
        // the server echoes and never writes first: only close ends this read
        let reader = g.spawn(() => sock.read())
        for _ in 0..<8 {
          @async.pause()
        }
        sock.close()
        assert_true(reader.wait() is Success(None))
        assert_true(sock.write_string("late") is Failure(WriteError(_)))
      })
    })
  })
}
