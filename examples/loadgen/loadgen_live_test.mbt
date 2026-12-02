// Native live tests: the benchmark targets on 127.0.0.1:0 and the keep-alive
// transport against them.

///|
async test "keep_alive_client reuses one connection against the plain server" {
  let out = @Http.HttpServer::with_live(@loadgen.plain_router().to_http_app(), addr => {
    let url = addr.url()
    let client = @loadgen.keep_alive_client(url)
    for i in 0..<50 {
      match client.get("\{url}/") {
        Success(resp) => {
          assert_eq(resp.status, 200)
          assert_true(resp.text() is Success("ok"))
        }
        _ => fail("GET \{i} failed")
      }
      match
        client.post(
          "\{url}/echo",
          body=@Http.HttpBody::text("ping \{i}", content_type="text/plain"),
        ) {
        Success(resp) =>
          assert_true(resp.text() is Success(s) && s == "ping \{i}")
        _ => fail("POST \{i} failed")
      }
    }
    // a URL on another origin is refused, not sent
    assert_true(
      client.get("http://127.0.0.1:1/") is Failure(TransportError(..)),
    )
    // the connection survives that refusal (it was dropped and reopened)
    assert_true(client.get("\{url}/") is Success(_))
    Success(())
  })
  assert_true(out is Success(_))
}

///|
async test "run_load drives the plain server through the keep-alive client" {
  let out = @Http.HttpServer::with_live(@loadgen.plain_router().to_http_app(), addr => {
    let url = addr.url()
    let clients = Array::makei(4, _ => @loadgen.keep_alive_client(url))
    let r = @loadgen.run_load("plain", 4, Requests(200), w => {
      clients[w].get("\{url}/") is Success(resp) && resp.status == 200
    })
    assert_eq((r.requests, r.errors), (200, 0))
    assert_true(r.p50_us > 0.0 && r.max_us >= r.p99_us)
    Success(())
  })
  assert_true(out is Success(_))
}

///|
async test "serve_rpc answers unary calls from connect_rpc clients" {
  let listening : @Async.Deferred[String, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      ignore(@loadgen.serve_rpc(on_listening=a => ignore(listening.succeed(a))))
    })
    guard listening.wait() is ExitSuccess(addr) else { fail("no address") }
    guard addr.rev_find(":") is Some(i) else { fail("bad address") }
    let port = addr[i + 1:].fold(init=0, (n, c) => {
      n * 10 + (c.to_int() - '0'.to_int())
    })
    let (_out, _cleanup) = @Async.with_async_scope(Sequential, 2000, scope => {
      guard @loadgen.connect_rpc("127.0.0.1", port, group, scope)
        is Some(client) else {
        fail("connect failed")
      }
      let r = @loadgen.run_load("rpc", 1, Requests(20), _ => {
        client.call(@loadgen.increment_rpc(), 41) is Success(42)
      })
      assert_eq((r.requests, r.errors), (20, 0))
      client.close()
      (Success(()) : @Concurrent.Outcome[Unit, Unit])
    })
    group.return_immediately()
  })
}

///|
/// Read from `socket` until the peer closes it (`true`) or `ms` pass.
async fn read_until_eof(socket : @Net.Socket, ms : Int32) -> (String, Bool) {
  let buf = StringBuilder()
  let closed = @async.with_timeout_opt(ms, () => {
    while socket.read() is Success(Some(chunk)) {
      buf.write_string(@utf8.decode_lossy(chunk))
    }
  })
  (buf.to_string(), closed is Some(_))
}

///|
async test "HTTP/1.0: the server closes unless keep-alive is requested, and confirms it" {
  let out = @Http.HttpServer::with_live(@loadgen.plain_router().to_http_app(), addr => {
    let port = addr.port
    // plain HTTP/1.0: one response, then the server closes (ab without -k)
    let s1 = match @Net.Socket::connect("127.0.0.1", port) {
      Success(s) => s
      _ => fail("connect")
    }
    ignore(s1.write(@utf8.encode("GET / HTTP/1.0\r\nHost: x\r\n\r\n")))
    let (text1, closed1) = read_until_eof(s1, 5000)
    s1.close()
    assert_true(closed1)
    assert_true(text1.contains("connection: close"))
    assert_true(text1.has_suffix("\r\n\r\nok"))
    // HTTP/1.0 keep-alive: announced, and the connection serves a second request
    let s2 = match @Net.Socket::connect("127.0.0.1", port) {
      Success(s) => s
      _ => fail("connect")
    }
    let req = "GET / HTTP/1.0\r\nHost: x\r\nConnection: keep-alive\r\n\r\n"
    ignore(
      s2.write(@utf8.encode(req + req.replace(old="keep-alive", new="close"))),
    )
    let (text2, closed2) = read_until_eof(s2, 5000)
    s2.close()
    assert_true(closed2)
    assert_true(text2.contains("connection: keep-alive"))
    assert_eq(text2.split("HTTP/1.1 200 OK").count(), 3)
    Success(())
  })
  assert_true(out is Success(_))
}
