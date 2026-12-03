///|
fn[A, E] p2h_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
/// One raw keep-alive GET (no `Connection: close`); the reply is read until the
/// server closes the connection.
async fn p2h_get_raw(port : Int32, path : String) -> String {
  let conn = @socket.Tcp::connect(@socket.Addr::parse("127.0.0.1:\{port}"))
  defer conn.close()
  conn.write(@utf8.encode("GET \{path} HTTP/1.1\r\nHost: x\r\n\r\n")[:])
  let bytes = @async.with_timeout(20000, () => conn.read_all())
  @utf8.decode_lossy(bytes)
}

///|
fn p2h_slow_app(
  started : @Async.Deferred[Unit, Unit],
  gate : @Async.Deferred[Unit, Unit],
  cleaned : Ref[Bool],
) -> @Http.HttpApp {
  @Http.HttpRouter::empty()
  .get("/slow", async fn(_req) {
    defer {
      cleaned.val = true
    }
    ignore(started.succeed(()))
    ignore(gate.wait())
    Success(@Http.HttpServerResponse::text("done"))
  })
  .get("/fast", _req => Success(@Http.HttpServerResponse::text("fast")))
  .to_http_app()
}

///|
async test "proto2 live: graceful live lets an in-flight request finish after close" {
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cleaned : Ref[Bool] = { val: false, }
  let server = p2h_ok(
    @Http.HttpServer::live(
      options=@Http.HttpServerOptions::new(
        graceful_shutdown_timeout=@Concurrent.Duration::seconds(20L),
      ),
    ),
  )
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(() => {
        server.serve(p2h_slow_app(started, gate, cleaned), scope)
      })
      let reply_task = tg.spawn(() => p2h_get_raw(port, "/slow"))
      ignore(started.wait())
      server.close()
      // the listener is gone: new clients are refused
      let refused = try {
        let c = @socket.Tcp::connect(@socket.Addr::parse("127.0.0.1:\{port}"))
        c.close()
        false
      } catch {
        _ => true
      }
      assert_true(refused)
      @async.sleep(50)
      assert_false(cleaned.val)
      ignore(gate.succeed(()))
      let reply = reply_task.wait()
      assert_true(reply.has_prefix("HTTP/1.1 200"))
      assert_true(reply.contains("done"))
      // a draining server does not keep the connection alive
      assert_true(reply.to_lower().contains("connection: close"))
      assert_true(serve_task.wait() is Success(_))
      assert_true(cleaned.val)
    })
  })
}

///|
async test "proto2 live: graceful live cancels requests still running when the timeout expires" {
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cleaned : Ref[Bool] = { val: false, }
  let server = p2h_ok(
    @Http.HttpServer::live(
      options=@Http.HttpServerOptions::new(
        graceful_shutdown_timeout=@Concurrent.Duration::millis(200L),
      ),
    ),
  )
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(() => {
        server.serve(p2h_slow_app(started, gate, cleaned), scope)
      })
      tg.spawn_bg(allow_failure=true, () => ignore(p2h_get_raw(port, "/slow")))
      ignore(started.wait())
      server.close()
      // the gate is never opened: the drain gives up and cancels the handler
      assert_true(serve_task.wait() is Success(_))
      assert_true(cleaned.val)
    })
  })
}

///|
async test "proto2 live: cancelling serve on a graceful server drains in-flight requests" {
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cleaned : Ref[Bool] = { val: false, }
  let server = p2h_ok(
    @Http.HttpServer::live(
      options=@Http.HttpServerOptions::new(
        graceful_shutdown_timeout=@Concurrent.Duration::seconds(20L),
      ),
    ),
  )
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(allow_failure=true, () => {
        ignore(server.serve(p2h_slow_app(started, gate, cleaned), scope))
      })
      let reply_task = tg.spawn(() => p2h_get_raw(port, "/slow"))
      ignore(started.wait())
      serve_task.cancel()
      tg.spawn_bg(() => {
        @async.sleep(50)
        ignore(gate.succeed(()))
      })
      let reply = reply_task.wait()
      assert_true(reply.contains("done"))
    })
  })
  assert_true(cleaned.val)
}

///|
async test "proto2 live: a graceful shutdown closes idle keep-alive connections at once" {
  let server = p2h_ok(
    @Http.HttpServer::live(
      options=@Http.HttpServerOptions::new(
        graceful_shutdown_timeout=@Concurrent.Duration::seconds(60L),
      ),
    ),
  )
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  let never : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let app = p2h_slow_app(never, never, { val: false, })
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(() => server.serve(app, scope))
      // one connection that already finished a request and idles, and one
      // that never sends anything
      let idle = @socket.Tcp::connect(@socket.Addr::parse("127.0.0.1:\{port}"))
      defer idle.close()
      idle.write(@utf8.encode("GET /fast HTTP/1.1\r\nHost: x\r\n\r\n")[:])
      let first = idle.read()
      assert_true(first is Some(_))
      let silent = @socket.Tcp::connect(
        @socket.Addr::parse("127.0.0.1:\{port}"),
      )
      defer silent.close()
      @async.sleep(20)
      let t0 = @async.now()
      server.close()
      // well under the 60 s drain budget
      assert_true(serve_task.wait() is Success(_))
      assert_true(@async.now() - t0 < 15000L)
      // both clients observe EOF
      assert_eq(@async.with_timeout(10000, () => silent.read_all()).length(), 0)
    })
  })
}

///|
async test "proto2 live: HttpServer::close alone stops serve (listener close does not wake accept)" {
  let server = p2h_ok(@Http.HttpServer::live())
  let scope = @Async.AsyncScope::new()
  let app = @Http.HttpRouter::empty()
    .get("/", _req => Success(@Http.HttpServerResponse::text("ok")))
    .to_http_app()
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(() => server.serve(app, scope))
      let port = server.address().port
      let reply = p2h_get_raw_close(port, "/")
      assert_true(reply.contains("ok"))
      // before the fix serve stayed blocked in accept forever
      server.close()
      assert_true(serve_task.wait() is Success(_))
    })
  })
}

///|
async test "proto2 live: closing the serve scope stops a live server" {
  let server = p2h_ok(@Http.HttpServer::live())
  let scope = @Async.AsyncScope::new()
  let app = @Http.HttpRouter::empty().to_http_app()
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let serve_task = tg.spawn(() => server.serve(app, scope))
      @async.sleep(20)
      ignore(scope.close_sequential(Succeeded, 5000))
      assert_true(serve_task.wait() is Success(_))
    })
  })
}

///|
async fn p2h_get_raw_close(port : Int32, path : String) -> String {
  let conn = @socket.Tcp::connect(@socket.Addr::parse("127.0.0.1:\{port}"))
  defer conn.close()
  conn.write(
    @utf8.encode("GET \{path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")[:],
  )
  @utf8.decode_lossy(@async.with_timeout(20000, () => conn.read_all()))
}

///|
async test "proto2 live HttpClient: closing the request scope wakes a pending body read in another task" {
  guard @Net.SocketServer::listen(host="127.0.0.1", port=0) is Success(server) else {
    fail("listen failed")
  }
  let port = server.address().port
  let server_scope = @Async.AsyncScope::new()
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        ignore(
          server.run(
            async fn(sock, _scope) {
              ignore(sock.read())
              // a head and part of the body, then nothing more
              ignore(
                sock.write_string(
                  "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nabc",
                ),
              )
              while sock.read() is Success(Some(_)) {

              }
            },
            server_scope,
          ),
        )
      })
      let scope = @Async.AsyncScope::new()
      let resp = p2h_ok(
        @Http.HttpClient::live().execute(
          @Http.HttpClientRequest::get("http://127.0.0.1:\{port}/partial"),
          scope~,
        ),
      )
      let reader = tg.spawn(() => resp.stream().run_collect())
      for _ in 0..<8 {
        @async.pause()
      }
      ignore(scope.close_sequential(Succeeded, 5000))
      assert_true(reader.wait() is Failure(_))
      server.close()
    })
  })
}
