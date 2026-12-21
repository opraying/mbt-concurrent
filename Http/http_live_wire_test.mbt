///|
/// Read everything the server sends until it closes the connection, bounded by
/// a generous timeout so a server bug cannot hang the test run.
async fn wire_read_until_close(conn : @socket.Tcp) -> String {
  let bytes = @async.with_timeout(20000, () => conn.read_all())
  @utf8.decode_lossy(bytes)
}

///|
async fn wire_connect(addr : @Http.ServerAddress) -> @socket.Tcp {
  @socket.Tcp::connect(@socket.Addr::parse("127.0.0.1:\{addr.port}"))
}

///|
/// Send raw bytes on a fresh connection and collect the whole reply up to EOF.
async fn wire_roundtrip(addr : @Http.ServerAddress, payload : String) -> String {
  let conn = wire_connect(addr)
  defer conn.close()
  conn.write(@utf8.encode(payload)[:])
  wire_read_until_close(conn)
}

///|
fn wire_count(haystack : String, needle : String) -> Int32 {
  let mut count = 0
  let mut rest = haystack
  while rest.find(needle) is Some(i) {
    count = count + 1
    rest = rest[i + needle.length():].to_owned()
  }
  count
}

///|
fn wire_field(json : Json, key : String) -> Json? {
  if json is Object(obj) {
    obj.get(key)
  } else {
    None
  }
}

///|
fn wire_echo_router(hits : Ref[Int32]) -> @Http.HttpRouter {
  @Http.HttpRouter::empty()
  .post("/echo", async fn(req) {
    hits.val = hits.val + 1
    match req.text() {
      Success(body) => Success(@Http.HttpServerResponse::text("echo:" + body))
      Failure(err) => Failure(err)
      FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })
  .get("/n/:id", req => {
    hits.val = hits.val + 1
    Success(
      @Http.HttpServerResponse::text("n=" + req.param("id").unwrap_or("")),
    )
  })
  .post("/deny", _req => {
    hits.val = hits.val + 1
    Success(@Http.HttpServerResponse::text("denied", status=401))
  })
}

///|
async test "Http/live wire: chunked request with extensions and trailers, then a pipelined request" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    let reply = wire_roundtrip(
      addr,
      "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n" +
      "5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\nX-Trailer: t\r\n\r\n" +
      "GET /n/2 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
    )
    assert_true(reply.contains("echo:hello world"))
    assert_true(reply.contains("n=2"))
    assert_eq(wire_count(reply, "HTTP/1.1 200"), 2)
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 2)
}

///|
async test "Http/live wire: pipelined keep-alive requests are answered in order and Connection: close is honored" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    let reply = wire_roundtrip(
      addr,
      "GET /n/1 HTTP/1.1\r\nHost: x\r\n\r\n" +
      "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc" +
      "GET /n/3 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n" +
      "GET /n/4 HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    let i1 = reply.find("n=1").unwrap()
    let i2 = reply.find("echo:abc").unwrap()
    let i3 = reply.find("n=3").unwrap()
    assert_true(i1 < i2 && i2 < i3)
    // the request after Connection: close is never served
    assert_false(reply.contains("n=4"))
    assert_true(reply.to_lower().contains("connection: close"))
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 3)
}

///|
async test "Http/live wire: request smuggling defences (CL+TE, conflicting CL, bad CL, unknown TE, bad version)" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    // Content-Length together with Transfer-Encoding: rejected, never routed
    let cl_te = wire_roundtrip(
      addr,
      "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n" +
      "0\r\n\r\nGET /n/9 HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    assert_true(cl_te.has_prefix("HTTP/1.1 400"))
    assert_true(cl_te.to_lower().contains("connection: close"))
    assert_false(cl_te.contains("n=9"))
    // Two different Content-Length values
    let dup_cl = wire_roundtrip(
      addr, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nContent-Length: 5\r\n\r\nabcde",
    )
    assert_true(dup_cl.has_prefix("HTTP/1.1 400"))
    // Non-numeric Content-Length
    let bad_cl = wire_roundtrip(
      addr, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 3x\r\n\r\nabc",
    )
    assert_true(bad_cl.has_prefix("HTTP/1.1 400"))
    // Unsupported transfer coding
    let bad_te = wire_roundtrip(
      addr, "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: gzip\r\n\r\n",
    )
    assert_true(bad_te.has_prefix("HTTP/1.1 501"))
    // Unsupported protocol version
    let bad_ver = wire_roundtrip(addr, "GET /n/1 HTTP/2.0\r\nHost: x\r\n\r\n")
    assert_true(bad_ver.has_prefix("HTTP/1.1 505"))
    // Garbage request line
    let garbage = wire_roundtrip(addr, "NONSENSE\r\n\r\n")
    assert_true(garbage.has_prefix("HTTP/1.1 400"))
    // Malformed header line (no colon)
    let bad_header = wire_roundtrip(addr, "GET /n/1 HTTP/1.1\r\nHost x\r\n\r\n")
    assert_true(bad_header.has_prefix("HTTP/1.1 400"))
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 0)
}

///|
async test "Http/live wire: malformed chunk size fails the body and closes the connection" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    let reply = wire_roundtrip(
      addr,
      "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n" +
      "zz\r\nhello\r\n0\r\n\r\nGET /n/5 HTTP/1.1\r\nHost: x\r\n\r\n",
    )
    // exactly one response (400 from the body parse error), then close
    assert_true(reply.has_prefix("HTTP/1.1 400"))
    assert_eq(wire_count(reply, "HTTP/1.1 "), 1)
    assert_false(reply.contains("n=5"))
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 1)
}

///|
async test "Http/live wire: Expect 100-continue is answered when the handler reads the body" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    let conn = wire_connect(addr)
    defer conn.close()
    conn.write(
      @utf8.encode(
        "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nExpect: 100-continue\r\nConnection: close\r\n\r\n",
      )[:],
    )
    // The client must see the interim response before sending the body.
    let interim = @async.with_timeout(20000, () => {
      conn.read_until(b"\r\n\r\n"[:])
    })
    assert_eq(@utf8.decode_lossy(interim.unwrap()), "HTTP/1.1 100 Continue")
    conn.write(b"ping"[:])
    let rest = wire_read_until_close(conn)
    assert_true(rest.has_prefix("HTTP/1.1 200"))
    assert_true(rest.contains("echo:ping"))
    Success(())
  })
  assert_true(out is Success(_))
}

///|
async test "Http/live wire: Expect 100-continue with an unread body gets the final response and a close" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    // The body is never sent: the server must not wait for it.
    let reply = wire_roundtrip(
      addr, "POST /deny HTTP/1.1\r\nHost: x\r\nContent-Length: 100000\r\nExpect: 100-continue\r\n\r\n",
    )
    assert_true(reply.has_prefix("HTTP/1.1 401"))
    assert_false(reply.contains("100 Continue"))
    assert_true(reply.to_lower().contains("connection: close"))
    assert_true(reply.contains("denied"))
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 1)
}

///|
async test "Http/live wire: response is sent before draining an unread request body" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    let conn = wire_connect(addr)
    defer conn.close()
    // Announce a body but send only a part of it.
    conn.write(
      @utf8.encode(
        "POST /deny HTTP/1.1\r\nHost: x\r\nContent-Length: 10\r\n\r\nabc",
      )[:],
    )
    let head = @async.with_timeout(20000, () => conn.read_until(b"denied"[:]))
    assert_true(@utf8.decode_lossy(head.unwrap()).has_prefix("HTTP/1.1 401"))
    // Finish the body: the connection stays usable for the next request.
    conn.write(
      @utf8.encode(
        "defghij" + "GET /n/7 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
      )[:],
    )
    let rest = wire_read_until_close(conn)
    assert_true(rest.contains("n=7"))
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 2)
}

///|
async test "Http/live wire: idle_timeout closes idle connections and header_read_timeout answers slow heads with 408" {
  let hits : Ref[Int32] = { val: 0, }
  let options = @Http.HttpServerOptions::new(
    idle_timeout=Some(@Concurrent.Duration::millis(150L)),
    header_read_timeout=Some(@Concurrent.Duration::millis(150L)),
  )
  let out = @Http.HttpServer::with_live(
    wire_echo_router(hits).to_http_app(),
    options~,
    async fn(addr) {
      // Completely idle connection: closed by the server without a response.
      let idle = wire_connect(addr)
      defer idle.close()
      assert_eq(wire_read_until_close(idle), "")
      // Slowloris: an incomplete request head is cut off with 408.
      let slow = wire_connect(addr)
      defer slow.close()
      slow.write(b"GET /n/1 HTTP/1.1\r\nHost: x\r\n"[:])
      let slow_reply = wire_read_until_close(slow)
      assert_true(slow_reply.has_prefix("HTTP/1.1 408"))
      assert_true(slow_reply.to_lower().contains("connection: close"))
      // A keep-alive connection serves a request, then times out while idle.
      let ka = wire_connect(addr)
      defer ka.close()
      ka.write(b"GET /n/8 HTTP/1.1\r\nHost: x\r\n\r\n"[:])
      let served = wire_read_until_close(ka)
      assert_true(served.has_prefix("HTTP/1.1 200"))
      assert_true(served.contains("n=8"))
      Success(())
    },
  )
  assert_true(out is Success(_))
  assert_eq(hits.val, 1)
}

///|
async test "Http/live wire: a stream body failing mid-way aborts the connection instead of ending the chunked body" {
  let router = @Http.HttpRouter::empty().get("/broken", _req => {
    let pulled : Ref[Int32] = { val: 0, }
    let s : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_pull((
        _scope,
        _tg,
      ) => {
        @Stream.Pull::new(() => {
          pulled.val = pulled.val + 1
          if pulled.val == 1 {
            Emit([b"first-chunk"])
          } else {
            Halt(@Concurrent.Cause::fail(StreamError("disk on fire")))
          }
        })
      },
    )
    Success(@Http.HttpServerResponse::stream(s, content_type="text/plain"))
  })
  let out = @Http.HttpServer::with_live(router.to_http_app(), async fn(addr) {
    let reply = wire_roundtrip(addr, "GET /broken HTTP/1.1\r\nHost: x\r\n\r\n")
    assert_true(reply.has_prefix("HTTP/1.1 200"))
    assert_true(reply.contains("first-chunk"))
    // No terminating zero-length chunk: the truncation is observable.
    assert_false(reply.has_suffix("0\r\n\r\n"))
    // The live client reports the truncated body as an error, not as success:
    // buffered (no scope) ...
    let client = @Http.HttpClient::live()
    assert_true(
      client.get("\{addr.url()}/broken") is Failure(TransportError(..)),
    )
    // ... and streamed (scoped) responses alike.
    let scope = @Async.AsyncScope::new()
    let resp = expect_ok(
      client.execute(
        @Http.HttpClientRequest::get("\{addr.url()}/broken"),
        scope~,
      ),
    )
    assert_true(resp.bytes() is Failure(_))
    let _ = scope.close_sequential(Succeeded, 5000)
    Success(())
  })
  assert_true(out is Success(_))
}

///|
async test "Http/live wire: early client disconnect fails the handler body read and the server keeps serving" {
  let saw_failure : Ref[Bool] = { val: false, }
  let router = @Http.HttpRouter::empty()
    .post("/upload", async fn(req) {
      match req.bytes() {
        Success(b) =>
          Success(@Http.HttpServerResponse::text("got \{b.length()}"))
        _ => {
          saw_failure.val = true
          Success(@Http.HttpServerResponse::empty(status=400))
        }
      }
    })
    .get("/ok", _req => Success(@Http.HttpServerResponse::text("still-up")))
  let out = @Http.HttpServer::with_live(router.to_http_app(), async fn(addr) {
    let conn = wire_connect(addr)
    conn.write(
      b"POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n\r\nonly-a-few"[:],
    )
    conn.close()
    // Wait (bounded) for the handler to observe the failed body read.
    let mut waited = 0
    while !saw_failure.val && waited < 2000 {
      @async.sleep(10)
      waited = waited + 1
    }
    assert_true(saw_failure.val)
    let ok = expect_ok(@Http.HttpClient::live().get("\{addr.url()}/ok"))
    assert_eq(expect_ok(ok.text()), "still-up")
    Success(())
  })
  assert_true(out is Success(_))
}

///|
async test "Http/live wire: shutdown cancels in-flight handlers, runs their cleanup, and the client fails fast" {
  let started : Ref[Bool] = { val: false, }
  let cleaned : Ref[Bool] = { val: false, }
  let router = @Http.HttpRouter::empty().get("/slow", async fn(_req) {
    started.val = true
    defer {
      cleaned.val = true
    }
    @async.sleep(60000)
    Success(@Http.HttpServerResponse::text("too late"))
  })
  let server = expect_ok(@Http.HttpServer::live())
  let scope = @Async.AsyncScope::new()
  let client_result : Ref[@Concurrent.Outcome[Int32, @Http.HttpClientError]?] = {
    val: None,
  }
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(no_wait=true, allow_failure=true, () => {
        ignore(server.serve_router(router, scope))
      })
      tg.spawn_bg(() => {
        client_result.val = Some(
          server.make_test_client().get("/slow").map(r => r.status),
        )
      })
      let mut waited = 0
      while !started.val && waited < 2000 {
        @async.sleep(10)
        waited = waited + 1
      }
      assert_true(started.val)
      serve_task.cancel()
      let _ = scope.close_sequential(Succeeded, 5000)
    })
  })
  assert_true(cleaned.val)
  assert_true(client_result.val is Some(Failure(TransportError(..))))
}

///|
async test "Http/live wire: HttpClient::live never sends the fragment, encodes the query, and maps userinfo to Basic auth" {
  let router = @Http.HttpRouter::empty().get("/where", req => {
    Success(
      @Http.HttpServerResponse::json({
        "url": Json::string(req.original_url),
        "auth": Json::string(req.headers.get("authorization").unwrap_or("")),
        "injected": Json::boolean(req.headers.has("x-injected")),
        "q": Json::string(req.url_params().get_first("q").unwrap_or("")),
      }),
    )
  })
  let out = @Http.HttpServer::with_live(router.to_http_app(), async fn(addr) {
    let client = @Http.HttpClient::live()
    let r1 = expect_ok(client.get("\{addr.url()}/where?q=a b#frag"))
    assert_eq(expect_ok(r1.json()), {
      "url": "/where?q=a%20b",
      "auth": "",
      "injected": false,
      "q": "a b",
    })
    // CR/LF in the URL cannot inject request headers
    let r2 = expect_ok(client.get("\{addr.url()}/where?q=x\r\nX-Injected: 1"))
    let j2 = expect_ok(r2.json())
    assert_eq(wire_field(j2, "injected"), Some(Json::boolean(false)))
    // userinfo becomes Authorization: Basic base64("user:p@ss")
    let with_creds = "http://user:p%40ss@127.0.0.1:\{addr.port}/where"
    let r3 = expect_ok(client.get(with_creds))
    assert_eq(
      wire_field(expect_ok(r3.json()), "auth"),
      Some(Json::string("Basic dXNlcjpwQHNz")),
    )
    // live with options goes through the same path
    let r4 = expect_ok(
      @Http.HttpClient::live(verify_tls=false).get(with_creds + "#x"),
    )
    assert_eq(expect_ok(r4.json()), {
      "url": "/where",
      "auth": "Basic dXNlcjpwQHNz",
      "injected": false,
      "q": "",
    })
    Success(())
  })
  assert_true(out is Success(_))
}

///|
/// One-shot raw TCP server that answers the first connection with \`reply\`
/// and closes it. Returns its port; \`serve\` must run in a task group.
async fn wire_fake_server(tg : @async.TaskGroup, reply : String) -> Int32 {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port.to_int()
  tg.spawn_bg(no_wait=true, () => {
    defer server.close()
    let conn = server.accept()
    defer conn.close()
    let _ = conn.read_until(b"\r\n\r\n"[:])
    conn.write(@utf8.encode(reply)[:])
  })
  port
}

///|
async test "Http/live wire: HttpClient::live maps transport failures to HttpClientError" {
  let client = @Http.HttpClient::live()
  // unsupported scheme / malformed URL
  assert_true(client.get("ftp://127.0.0.1/x") is Failure(InvalidUrlError(..)))
  assert_true(client.get("not a url") is Failure(InvalidUrlError(..)))
  assert_true(client.get("http://[::1/") is Failure(InvalidUrlError(..)))
  // connection refused: bind then close to obtain a dead port
  let dead = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let dead_port = dead.local_addr().port.to_int()
  dead.close()
  assert_true(
    client.get("http://127.0.0.1:\{dead_port}/") is Failure(TransportError(..)),
  )
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      // garbage status line
      let p1 = wire_fake_server(tg, "SMTP ready\r\n\r\n")
      let r1 = client.get("http://127.0.0.1:\{p1}/")
      assert_true(r1 is Failure(TransportError(..)))
      // body shorter than the announced Content-Length
      let p2 = wire_fake_server(
        tg, "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nshort",
      )
      let r2 = client.get("http://127.0.0.1:\{p2}/")
      assert_true(r2 is Failure(TransportError(..)))
      // connection closed before any response
      let p3 = wire_fake_server(tg, "")
      let r3 = client.get("http://127.0.0.1:\{p3}/")
      assert_true(r3 is Failure(TransportError(..)))
      // status errors are only raised by filter_status_ok
      let p4 = wire_fake_server(
        tg, "HTTP/1.1 503 Busy\r\nContent-Length: 4\r\nRetry-After: 3\r\n\r\nbusy",
      )
      let r4 = client.filter_status_ok().get("http://127.0.0.1:\{p4}/")
      match r4 {
        Failure(StatusCodeError(status~, headers~, ..)) => {
          assert_eq(status, 503)
          assert_eq(headers.get("retry-after"), Some("3"))
        }
        _ => fail("expected StatusCodeError")
      }
    })
  })
}

///|
async test "Http/live wire: HttpClient::timeout fails a hung exchange with TransportError" {
  let router = @Http.HttpRouter::empty().get("/hang", async fn(_req) {
    @async.sleep(60000)
    Success(@Http.HttpServerResponse::empty())
  })
  let out = @Http.HttpServer::with_live(router.to_http_app(), async fn(addr) {
    let client = @Http.HttpClient::live().timeout(
      @Concurrent.Duration::millis(100L),
    )
    match client.get("\{addr.url()}/hang") {
      Failure(TransportError(description~, ..)) =>
        assert_true(description.contains("timed out"))
      _ => fail("expected timeout TransportError")
    }
    Success(())
  })
  assert_true(out is Success(_))
}

///|
async test "Http/live wire: HEAD falls back to the GET route, sends Content-Length without a body, keeps framing" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    let reply = wire_roundtrip(
      addr,
      "HEAD /n/12 HTTP/1.1\r\nHost: x\r\n\r\n" +
      "GET /n/13 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
    )
    let lower = reply.to_lower()
    assert_true(lower.has_prefix("http/1.1 200"))
    assert_true(lower.contains("content-length: 4"))
    assert_false(reply.contains("n=12"))
    assert_true(reply.contains("n=13"))
    assert_eq(wire_count(reply, "HTTP/1.1 200"), 2)
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 2)
}

///|
async test "Http/live wire: HttpClient::live sends the real body length even with a stale Content-Length header" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    let req = @Http.HttpClientRequest::post("\{addr.url()}/echo")
      .body_text("12345")
      .modify(body=@Http.HttpBody::text("abc"))
    assert_eq(req.headers.get("content-length"), Some("5"))
    let resp = expect_ok(@Http.HttpClient::live().execute(req))
    assert_eq(expect_ok(resp.text()), "echo:abc")
    // a streamed body of unknown length goes out chunked
    let chunks : Array[Bytes] = [b"x", b"yz"]
    let streamed = @Http.HttpClientRequest::post("\{addr.url()}/echo").body_stream(
      @Stream.Stream::from_view(chunks[:]),
    )
    let resp2 = expect_ok(@Http.HttpClient::live().execute(streamed))
    assert_eq(expect_ok(resp2.text()), "echo:xyz")
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 2)
}

///|
async test "Http/live wire: max_body_size refuses large declared bodies and caps chunked bodies with 413" {
  let hits : Ref[Int32] = { val: 0, }
  let options = @Http.HttpServerOptions::new(max_body_size=Some(8L))
  let out = @Http.HttpServer::with_live(
    wire_echo_router(hits).to_http_app(),
    options~,
    async fn(addr) {
      // declared too large: refused before the handler runs
      let declared = wire_roundtrip(
        addr, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 9\r\n\r\n123456789",
      )
      assert_true(declared.has_prefix("HTTP/1.1 413"))
      assert_true(declared.to_lower().contains("connection: close"))
      // chunked body growing past the limit: the handler's read fails -> 413
      let chunked = wire_roundtrip(
        addr,
        "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n" +
        "6\r\n123456\r\n6\r\n789012\r\n0\r\n\r\n",
      )
      assert_true(chunked.has_prefix("HTTP/1.1 413"))
      assert_eq(wire_count(chunked, "HTTP/1.1 "), 1)
      // within the limit everything works
      let small = wire_roundtrip(
        addr, "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 8\r\nConnection: close\r\n\r\n12345678",
      )
      assert_true(small.contains("echo:12345678"))
      Success(())
    },
  )
  assert_true(out is Success(_))
  assert_eq(hits.val, 2)
}

///|
async test "Http/live wire: HttpClient::live parses Netscape-style Set-Cookie Expires from real servers" {
  let client = @Http.HttpClient::live()
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let port = wire_fake_server(
        tg, "HTTP/1.1 200 OK\r\nSet-Cookie: sid=a%20b; Path=/; Expires=Wed, 21-Oct-2015 07:28:00 GMT; HttpOnly\r\nContent-Length: 2\r\n\r\nok",
      )
      let resp = expect_ok(client.get("http://127.0.0.1:\{port}/"))
      let cookie = resp.cookies.get("sid").unwrap()
      assert_eq(cookie.value, "a b")
      let opts = cookie.options.unwrap()
      assert_eq(
        opts.expires,
        Some(@Http.Headers::parse_http_date("Wed, 21 Oct 2015 07:28:00 GMT")),
      )
      assert_true(opts.http_only)
      assert_eq(expect_ok(resp.text()), "ok")
    })
  })
}

///|
async test "Http/live wire: with_live propagates the body outcome and always closes the listener" {
  let hits : Ref[Int32] = { val: 0, }
  let addr : Ref[@Http.ServerAddress?] = { val: None, }
  let out : @Concurrent.Outcome[Unit, @Http.HttpServerError] = @Http.HttpServer::with_live(
    wire_echo_router(hits).to_http_app(),
    options=@Http.HttpServerOptions::new(max_connections=Some(2)),
    async fn(a) {
      addr.val = Some(a)
      let r = expect_ok(@Http.HttpClient::live().get("\{a.url()}/n/1"))
      assert_eq(expect_ok(r.text()), "n=1")
      Failure(ServeError("stop here"))
    },
  )
  assert_true(out is Failure(ServeError(_)))
  assert_true(
    @Http.HttpClient::live().get("\{addr.val.unwrap().url()}/n/2")
    is Failure(TransportError(..)),
  )
  assert_eq(hits.val, 1)
}

///|
fn wire_repeat(s : String, n : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<n {
    sb.write_string(s)
  }
  sb.to_string()
}

///|
/// Read from a keep-alive connection until the received text contains
/// `needle` (bounded by a generous timeout).
async fn wire_read_until_contains(
  conn : @socket.Tcp,
  needle : String,
) -> String {
  @async.with_timeout(20000, () => {
    let buf = StringBuilder()
    while true {
      guard conn.read() is Some(chunk) else { break }
      buf.write_string(@utf8.decode_lossy(chunk))
      if buf.to_string().contains(needle) {
        break
      }
    }
    buf.to_string()
  })
}

///|
async test "Http/live wire: request heads over max_header_size or max_header_count are refused with 431 before parsing" {
  let hits : Ref[Int32] = { val: 0, }
  let options = @Http.HttpServerOptions::new(
    max_header_size=1024,
    max_header_count=4,
  )
  let out = @Http.HttpServer::with_live(
    wire_echo_router(hits).to_http_app(),
    options~,
    async fn(addr) {
      // one oversized header value
      let big = wire_roundtrip(
        addr,
        "GET /n/1 HTTP/1.1\r\nHost: x\r\nX-Big: " +
        wire_repeat("a", 2000) +
        "\r\n\r\n",
      )
      assert_true(big.has_prefix("HTTP/1.1 431"))
      assert_true(big.to_lower().contains("connection: close"))
      // a head that never ends is cut off at the limit as well
      let endless = wire_roundtrip(
        addr,
        "GET /n/2 HTTP/1.1\r\n" + wire_repeat("z", 3000),
      )
      assert_true(endless.has_prefix("HTTP/1.1 431"))
      // five header fields where four are allowed
      let many = wire_roundtrip(
        addr, "GET /n/3 HTTP/1.1\r\nHost: x\r\nA: 1\r\nB: 2\r\nC: 3\r\nD: 4\r\n\r\n",
      )
      assert_true(many.has_prefix("HTTP/1.1 431"))
      // exactly four fields, sent in small pieces: served normally
      let conn = wire_connect(addr)
      defer conn.close()
      for
        piece in [
          "GET /n/4 HT", "TP/1.1\r", "\nHost: x\r\nA: 1\r\n", "B: 2\r\nConnection: close\r",
          "\n\r", "\n",
        ] {
        conn.write(@utf8.encode(piece)[:])
        @async.sleep(5)
      }
      let ok = wire_read_until_close(conn)
      assert_true(ok.has_prefix("HTTP/1.1 200"))
      assert_true(ok.contains("n=4"))
      Success(())
    },
  )
  assert_true(out is Success(_))
  assert_eq(hits.val, 1)
}

///|
async test "Http/live wire: default options bound the request head size" {
  let hits : Ref[Int32] = { val: 0, }
  let out = @Http.HttpServer::with_live(wire_echo_router(hits).to_http_app(), async fn(
    addr,
  ) {
    // 17 KiB of headers: over the 16 KiB default
    let big = wire_roundtrip(
      addr,
      "GET /n/1 HTTP/1.1\r\nHost: x\r\nX-Big: " +
      wire_repeat("a", 17 * 1024) +
      "\r\n\r\n",
    )
    assert_true(big.has_prefix("HTTP/1.1 431"))
    // 101 header fields: over the default of 100
    let many = wire_roundtrip(
      addr,
      "GET /n/2 HTTP/1.1\r\nHost: x\r\n" +
      wire_repeat("X-F: v\r\n", 100) +
      "\r\n",
    )
    assert_true(many.has_prefix("HTTP/1.1 431"))
    Success(())
  })
  assert_true(out is Success(_))
  assert_eq(hits.val, 0)
}

///|
async test "Http/live wire: header_read_timeout also bounds the next head on a keep-alive connection" {
  let hits : Ref[Int32] = { val: 0, }
  let options = @Http.HttpServerOptions::new(
    idle_timeout=Some(@Concurrent.Duration::seconds(20L)),
    header_read_timeout=Some(@Concurrent.Duration::millis(200L)),
  )
  let out = @Http.HttpServer::with_live(
    wire_echo_router(hits).to_http_app(),
    options~,
    async fn(addr) {
      let conn = wire_connect(addr)
      defer conn.close()
      conn.write(b"GET /n/1 HTTP/1.1\r\nHost: x\r\n\r\n"[:])
      let first = wire_read_until_contains(conn, "n=1")
      assert_true(first.has_prefix("HTTP/1.1 200"))
      // idle well past the head timeout: the connection stays open (the
      // idle timeout is 20 s), then the next head starts but never ends
      @async.sleep(400)
      conn.write(b"GET /n/2 HTTP/1.1\r\nHost: x\r\n"[:])
      let second = wire_read_until_close(conn)
      assert_true(second.has_prefix("HTTP/1.1 408"))
      Success(())
    },
  )
  assert_true(out is Success(_))
  assert_eq(hits.val, 1)
}

///|
async test "Http/live wire: HttpClient::live max_response_size refuses oversized responses" {
  let client = @Http.HttpClient::live(max_response_size=8L)
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      // declared too large: refused before the body is read
      let p1 = wire_fake_server(
        tg, "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n123456789",
      )
      assert_true(
        client.get("http://127.0.0.1:\{p1}/")
        is Failure(DecodeError(status=200, ..)),
      )
      // chunked body growing past the limit
      let p2 = wire_fake_server(
        tg, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n6\r\n123456\r\n6\r\n789012\r\n0\r\n\r\n",
      )
      assert_true(
        client.get("http://127.0.0.1:\{p2}/") is Failure(DecodeError(..)),
      )
      // within the limit
      let p3 = wire_fake_server(
        tg, "HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n12345678",
      )
      let ok = expect_ok(client.get("http://127.0.0.1:\{p3}/"))
      assert_eq(expect_ok(ok.text()), "12345678")
      // a streamed (scoped) body fails its stream past the limit
      let p4 = wire_fake_server(
        tg, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n6\r\n123456\r\n6\r\n789012\r\n0\r\n\r\n",
      )
      let scope = @Async.AsyncScope::new()
      let streamed = expect_ok(
        client.with_scope(scope).get("http://127.0.0.1:\{p4}/"),
      )
      assert_false(streamed.text() is Success(_))
      ignore(scope.close_sequential(Succeeded, 5000))
    })
  })
}

///|
async test "Http/live wire: HttpClient::live connect_timeout bounds an unreachable connect" {
  // 192.0.2.1 (TEST-NET-1) is never routed: the connect either hangs until
  // the timeout or fails at once without a route; both are TransportError.
  let client = @Http.HttpClient::live(
    connect_timeout=@Concurrent.Duration::millis(200L),
  )
  let t0 = @async.now()
  let out = @async.with_timeout(20000, () => client.get("http://192.0.2.1:9/"))
  assert_true(out is Failure(TransportError(..)))
  assert_true(@async.now() - t0 < 10000L)
}
