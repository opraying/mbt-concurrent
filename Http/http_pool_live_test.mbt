///|
/// Scripted keep-alive HTTP/1.1 server on raw TCP that counts connections.
/// `reply(conn, req, head)` writes the response for request `req` (0-based)
/// on connection `conn` (0-based) and returns false to close the connection.
priv struct PoolServer {
  port : Int32
  accepted : Ref[Int32]
  /// connections the client closed (EOF while waiting for a request)
  client_closed : Ref[Int32]
  requests : Ref[Int32]
  /// connections currently open on the server side
  open : Ref[Int32]
  max_open : Ref[Int32]
}

///|
fn PoolServer::url(self : PoolServer, path : String) -> String {
  "http://127.0.0.1:\{self.port}\{path}"
}

///|
fn pool_ok(conn : Int32, req : Int32) -> String {
  let body = "c\{conn}r\{req}"
  "HTTP/1.1 200 OK\r\nContent-Length: \{body.length()}\r\n\r\n\{body}"
}

///|
async fn pool_server(
  tg : @async.TaskGroup,
  reply : async (Int32, Int32, String, @socket.Tcp) -> Bool,
) -> PoolServer {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let s : PoolServer = {
    port: server.local_addr().port.to_int(),
    accepted: { val: 0, },
    client_closed: { val: 0, },
    requests: { val: 0, },
    open: { val: 0, },
    max_open: { val: 0, },
  }
  tg.spawn_bg(no_wait=true, () => {
    defer server.close()
    for ;; {
      let conn = server.accept()
      let idx = s.accepted.val
      s.accepted.val += 1
      s.open.val += 1
      if s.open.val > s.max_open.val {
        s.max_open.val = s.open.val
      }
      tg.spawn_bg(no_wait=true, allow_failure=true, () => {
        defer {
          conn.close()
          s.open.val -= 1
        }
        for req = 0; ; req = req + 1 {
          guard conn.read_until(b"\r\n\r\n"[:]) is Some(raw) else {
            s.client_closed.val += 1
            return
          }
          let head = @utf8.decode_lossy(raw)
          let lower = head.to_lower()
          if lower.find("content-length: ") is Some(i) {
            let rest = lower[i + 16:]
            let digits = match rest.find("\r") {
              Some(j) => rest[:j].to_owned()
              None => rest.to_owned()
            }
            let mut n = 0
            for ch in digits {
              if ch >= '0' && ch <= '9' {
                n = n * 10 + (ch.to_int() - '0'.to_int())
              }
            }
            if n > 0 {
              ignore(conn.read_exactly(n))
            }
          }
          s.requests.val += 1
          if !reply(idx, req, head, conn) {
            return
          }
        }
      })
    }
  })
  s
}

///|
async fn pool_reply_ok(
  conn : Int32,
  req : Int32,
  _head : String,
  tcp : @socket.Tcp,
) -> Bool {
  tcp.write(@utf8.encode(pool_ok(conn, req))[:])
  true
}

///|
async fn pool_text(out : @Http.HttpClientOutcome) -> String {
  guard out is Success(resp) else {
    fail("request failed: \{out.map(_ => ())}")
  }
  guard resp.text() is Success(text) else { fail("body failed") }
  text
}

///|
async test "Http/pool live: sequential requests reuse one connection" {
  @async.with_task_group(tg => {
    let srv = pool_server(tg, pool_reply_ok)
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    for i in 0..<20 {
      let out = if i % 2 == 0 {
        client.get(srv.url("/a"))
      } else {
        client.execute(
          @Http.HttpClientRequest::post(srv.url("/b")).body_text("payload"),
        )
      }
      assert_eq(pool_text(out), "c0r\{i}")
    }
    assert_eq(srv.accepted.val, 1)
    let stats = pool.stats()
    assert_eq(stats.connections_opened, 1)
    assert_eq(stats.reused, 19)
    assert_eq(stats.idle, 1)
    assert_eq(stats.in_use, 0)
    // without a pool every request opens its own connection
    let unpooled = @Http.HttpClient::live()
    assert_eq(pool_text(unpooled.get(srv.url("/"))), "c1r0")
    assert_eq(pool_text(unpooled.get(srv.url("/"))), "c2r0")
    assert_eq(srv.accepted.val, 3)
  })
}

///|
async test "Http/pool live: a connection the server closed while idle is not reused" {
  let closed : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(conn, req, head, tcp) {
      ignore(pool_reply_ok(conn, req, head, tcp))
      if conn == 0 {
        // close right after the first response, as an idle timeout would
        ignore(closed.succeed(()))
        return false
      }
      true
    })
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    ignore(closed.wait())
    while srv.open.val > 0 {
      @async.pause()
    }
    // the idle probe is a zero-timeout peek, so give the FIN time to reach
    // the client socket (under load it can lag the server-side close)
    @async.sleep(50)
    // a POST is never retried, so this only succeeds because the idle
    // probe noticed the close before sending
    let out = client.execute(
      @Http.HttpClientRequest::post(srv.url("/")).body_text("x"),
    )
    assert_eq(pool_text(out), "c1r0")
    assert_eq(srv.accepted.val, 2)
    assert_eq(pool.stats().connections_opened, 2)
  })
}

///|
async test "Http/pool live: an idempotent request is retried once when a reused connection dies under it" {
  @async.with_task_group(tg => {
    // connection 0 answers once, then reads the next request and closes
    // without a response (a keep-alive race); others answer normally
    let srv = pool_server(tg, async fn(conn, req, head, tcp) {
      if conn == 0 && req == 1 {
        return false
      }
      pool_reply_ok(conn, req, head, tcp)
    })
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    assert_eq(pool_text(client.get(srv.url("/"))), "c1r0")
    assert_eq(srv.accepted.val, 2)
    assert_eq(srv.requests.val, 3)
  })
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(conn, req, head, tcp) {
      if conn == 0 && req == 1 {
        return false
      }
      pool_reply_ok(conn, req, head, tcp)
    })
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    // a POST may have been processed: it fails instead of being replayed
    let out = client.execute(
      @Http.HttpClientRequest::post(srv.url("/")).body_text("x"),
    )
    assert_true(out is Failure(TransportError(..)))
    assert_eq(srv.accepted.val, 1)
    // the broken connection was dropped; the next request opens a new one
    assert_eq(pool_text(client.get(srv.url("/"))), "c1r0")
  })
}

///|
async test "Http/pool live: Connection: close, HTTP/1.0 and close-delimited responses are not reused" {
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(conn, req, _head, tcp) {
      let reply = match conn {
        0 =>
          "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 1\r\n\r\na"
        1 => "HTTP/1.0 200 OK\r\nContent-Length: 1\r\n\r\nb"
        2 => "HTTP/1.1 200 OK\r\n\r\nc"
        _ => pool_ok(conn, req)
      }
      tcp.write(@utf8.encode(reply)[:])
      conn >= 3
    })
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "a")
    assert_eq(pool_text(client.get(srv.url("/"))), "b")
    assert_eq(pool_text(client.get(srv.url("/"))), "c")
    // a POST cannot be retried, so each previous connection must have been
    // dropped (Connection: close / closed by the server / close-delimited)
    let out = client.execute(
      @Http.HttpClientRequest::post(srv.url("/")).body_text("x"),
    )
    assert_eq(pool_text(out), "c3r0")
    assert_eq(srv.accepted.val, 4)
    // a request asking for Connection: close is honoured and not pooled
    let out = client.execute(
      @Http.HttpClientRequest::get(srv.url("/")).set_header(
        "connection", "close",
      ),
    )
    assert_eq(pool_text(out), "c3r1")
    assert_eq(pool.stats().idle, 0)
  })
}

///|
async test "Http/pool live: max_connections_per_host bounds connections and queues requests" {
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(conn, req, head, tcp) {
      ignore(gate.wait())
      pool_reply_ok(conn, req, head, tcp)
    })
    let pool = @Http.HttpClientPool::new(
      options=@Http.HttpClientPoolOptions::new(max_connections_per_host=Some(2)),
    )
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    let results : Array[String] = []
    @async.with_task_group(g => {
      for i in 0..<6 {
        g.spawn_bg(() => results.push(pool_text(client.get(srv.url("/\{i}")))))
      }
      while srv.requests.val < 2 || pool.stats().waiting < 4 {
        @async.pause()
      }
      assert_eq(pool.stats().waiting, 4)
      assert_eq(pool.stats().in_use, 2)
      assert_eq(srv.accepted.val, 2)
      ignore(gate.succeed(()))
    })
    assert_eq(results.length(), 6)
    assert_eq(srv.accepted.val, 2)
    assert_eq(srv.max_open.val, 2)
    assert_eq(pool.stats().idle, 2)
  })
}

///|
async test "Http/pool live: cancellation mid-response does not poison the pool" {
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let never : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(conn, req, head, tcp) {
      if conn == 0 && req == 1 {
        // head and half of the body, then stall
        tcp.write(b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhalf"[:])
        ignore(started.succeed(()))
        ignore(never.wait())
        return false
      }
      pool_reply_ok(conn, req, head, tcp)
    })
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    @async.with_task_group(g => {
      let task = g.spawn(() => client.get(srv.url("/slow")))
      ignore(started.wait())
      task.cancel()
    }) catch {
      _ => ()
    }
    // the half-read connection was closed, not returned to the pool
    assert_eq(pool.stats(), {
      open: 0,
      idle: 0,
      in_use: 0,
      waiting: 0,
      connections_opened: 1,
      reused: 1,
    })
    assert_eq(pool_text(client.get(srv.url("/"))), "c1r0")
    assert_eq(srv.accepted.val, 2)
  })
}

///|
async test "Http/pool live: a streamed body is reused only when read to the end" {
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(conn, req, _head, tcp) {
      let body = "c\{conn}r\{req}"
      tcp.write(
        @utf8.encode(
          "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n\{body}\r\n5\r\n-more\r\n0\r\n\r\n",
        )[:],
      )
      true
    })
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    // fully read: back in the pool as soon as the stream ends
    let scope = @Async.AsyncScope::new()
    guard client.execute(@Http.HttpClientRequest::get(srv.url("/")), scope~)
      is Success(resp) else {
      fail("request failed")
    }
    guard resp.stream().run_collect() is Success(chunks) else {
      fail("stream failed")
    }
    assert_eq(chunks.length() > 0, true)
    assert_eq(pool.stats().idle, 1)
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_eq(pool.stats().idle, 1)
    // partly read: the scope closes the connection
    let scope = @Async.AsyncScope::new()
    guard client.execute(@Http.HttpClientRequest::get(srv.url("/")), scope~)
      is Success(resp) else {
      fail("request failed")
    }
    assert_eq(srv.accepted.val, 1)
    assert_eq(pool.stats().in_use, 1)
    ignore(scope.close_sequential(Succeeded, 1000))
    ignore(resp)
    assert_eq(pool.stats().open, 0)
    let scope = @Async.AsyncScope::new()
    guard client.execute(@Http.HttpClientRequest::get(srv.url("/")), scope~)
      is Success(resp) else {
      fail("request failed")
    }
    guard resp.stream().run_collect() is Success(_) else {
      fail("stream failed")
    }
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_eq(srv.accepted.val, 2)
  })
}

///|
async test "Http/pool live: idle eviction and max_lifetime follow the injected clock" {
  let clock = @Concurrent.TestClock::new(start_ms=0L)
  @async.with_task_group(tg => {
    let srv = pool_server(tg, pool_reply_ok)
    let pool = @Http.HttpClientPool::new(
      options=@Http.HttpClientPoolOptions::new(
        idle_timeout=@Concurrent.Duration::seconds(4L),
        max_lifetime=Some(@Concurrent.Duration::seconds(30L)),
      ),
      clock=@Async.AsyncClock::from_test_clock(clock),
    )
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    ignore(clock.adjust(3999L))
    assert_eq(pool.stats().idle, 1)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r1")
    ignore(clock.adjust(4000L))
    // expired: the next pool operation closes it and the server sees EOF
    assert_eq(pool.stats().idle, 0)
    while srv.client_closed.val < 1 {
      @async.pause()
    }
    assert_eq(pool_text(client.get(srv.url("/"))), "c1r0")
    // keep using connection 1 until it is 30 s old
    for i in 1..<10 {
      ignore(clock.adjust(3000L))
      assert_eq(pool_text(client.get(srv.url("/"))), "c1r\{i}")
    }
    ignore(clock.adjust(3000L))
    assert_eq(pool_text(client.get(srv.url("/"))), "c2r0")
    assert_eq(srv.accepted.val, 3)
  })
}

///|
async test "Http/pool live: a server Keep-Alive timeout hint shortens the idle timeout" {
  let clock = @Concurrent.TestClock::new(start_ms=0L)
  @async.with_task_group(tg => {
    let srv = pool_server(tg, async fn(conn, req, _head, tcp) {
      let body = "c\{conn}r\{req}"
      tcp.write(
        @utf8.encode(
          "HTTP/1.1 200 OK\r\nKeep-Alive: timeout=3\r\nContent-Length: \{body.length()}\r\n\r\n\{body}",
        )[:],
      )
      true
    })
    let pool = @Http.HttpClientPool::new(
      clock=@Async.AsyncClock::from_test_clock(clock),
    )
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    // 3 s hint - 2 s threshold = 1 s
    ignore(clock.adjust(999L))
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r1")
    ignore(clock.adjust(1000L))
    assert_eq(pool_text(client.get(srv.url("/"))), "c1r0")
  })
}

///|
async test "Http/pool live: closing the scope closes pooled connections" {
  @async.with_task_group(tg => {
    let srv = pool_server(tg, pool_reply_ok)
    let scope = @Async.AsyncScope::new()
    let pool = @Http.HttpClientPool::scoped(scope)
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    assert_eq(pool.stats().idle, 1)
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_true(pool.is_closed())
    while srv.client_closed.val < 1 {
      @async.pause()
    }
    assert_eq(srv.open.val, 0)
    assert_true(client.get(srv.url("/")) is Failure(TransportError(..)))
    // the layer owns its pool the same way
    let layer_scope = @Async.AsyncScope::new()
    let layer : @Layer.Layer[Unit] = @Http.HttpClient::layer_live()
    guard layer.build_scoped(layer_scope) is ExitSuccess(ctx) else {
      fail("layer failed")
    }
    let layered = ctx.get(@Http.HttpClient::tag()).unwrap()
    assert_eq(pool_text(layered.get(srv.url("/"))), "c1r0")
    assert_eq(pool_text(layered.get(srv.url("/"))), "c1r1")
    ignore(layer_scope.close_sequential(Succeeded, 1000))
    while srv.client_closed.val < 2 {
      @async.pause()
    }
    assert_eq(srv.accepted.val, 2)
  })
}

///|
async test "Http/pool live: 10k requests over 8 workers keep the connection count bounded" {
  @async.with_task_group(tg => {
    let srv = pool_server(tg, pool_reply_ok)
    let pool = @Http.HttpClientPool::new()
    defer pool.close()
    let client = @Http.HttpClient::live(pool~)
    let failures : Ref[Int32] = { val: 0, }
    @async.with_task_group(g => {
      for w in 0..<8 {
        g.spawn_bg(() => {
          for _ in 0..<1250 {
            guard client.get(srv.url("/w\{w}")) is Success(resp) else {
              failures.val += 1
              continue
            }
            ignore(resp.text())
          }
        })
      }
    })
    assert_eq(failures.val, 0)
    assert_eq(srv.requests.val, 10000)
    assert_true(srv.accepted.val <= 8)
    assert_true(srv.max_open.val <= 8)
    let stats = pool.stats()
    assert_eq(stats.connections_opened, srv.accepted.val)
    assert_eq(stats.reused, 10000 - srv.accepted.val)
    assert_eq(stats.in_use, 0)
  })
}

///|
async test "Http/pool live: the background evictor closes an idle connection without further requests" {
  let clock = @Concurrent.TestClock::new(start_ms=0L)
  @async.with_task_group(tg => {
    let srv = pool_server(tg, pool_reply_ok)
    let scope = @Async.AsyncScope::new()
    let pool = @Http.HttpClientPool::scoped(
      scope,
      options=@Http.HttpClientPoolOptions::new(
        idle_timeout=@Concurrent.Duration::seconds(4L),
      ),
      clock=@Async.AsyncClock::from_test_clock(clock),
      group=tg,
    )
    let client = @Http.HttpClient::live(pool~)
    assert_eq(pool_text(client.get(srv.url("/"))), "c0r0")
    // the evictor parks on the clock until the idle deadline
    while clock.pending_count() == 0 {
      @async.pause()
    }
    ignore(clock.adjust(4000L))
    // no request, no stats(): the evictor alone closes it and the server sees EOF
    while srv.client_closed.val < 1 {
      @async.pause()
    }
    assert_eq(srv.open.val, 0)
    assert_eq(pool_text(client.get(srv.url("/"))), "c1r0")
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_true(pool.is_closed())
    while srv.client_closed.val < 2 {
      @async.pause()
    }
    assert_eq(srv.accepted.val, 2)
  })
}
