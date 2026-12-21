///|
/// Limits that never fire, for tests of the accept loop itself.
fn no_limits() -> LiveLimits {
  {
    idle_ms: None,
    header_ms: None,
    max_header_size: 1048576,
    max_header_count: 10000,
    max_body_size: None,
  }
}

///|
async test "live accept loop: transient accept errors are retried and close stops the loop" {
  let raw = @socket.TcpServer(
    @socket.Addr::parse("127.0.0.1:0"),
    reuse_addr=true,
  )
  let port = raw.local_addr().port.to_int()
  let closed : Ref[Bool] = { val: false, }
  let state = LiveServerState::new(closed)
  let signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let failures : Ref[Int32] = { val: 0, }
  let accept = async fn() -> @socket.Tcp {
    if failures.val < 3 {
      failures.val = failures.val + 1
      // EMFILE: out of file descriptors
      raise @os_error.OsError::from_errno(24, context="test accept")
    }
    let tcp = raw.accept()
    tcp
  }
  let app = HttpRouter::empty()
    .get("/", _req => Success(HttpServerResponse::text("ok")))
    .to_http_app()
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let loop_task = tg.spawn(() => {
        run_live_accept_loop(accept, app, None, no_limits(), state, 0, signal)
      })
      let resp = match HttpClient::live().get("http://127.0.0.1:\{port}/") {
        Success(r) => r
        _ => fail("request failed")
      }
      assert_eq(resp.status, 200)
      assert_true(resp.text() is Success("ok"))
      assert_eq(failures.val, 3)
      closed.val = true
      raw.close()
      ignore(signal.succeed(()))
      loop_task.wait()
    })
  })
}

///|
async test "live accept loop: EBADF on the listener is fatal" {
  let closed : Ref[Bool] = { val: false, }
  let state = LiveServerState::new(closed)
  let signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let accept = async fn() -> @socket.Tcp {
    @async.pause()
    raise @os_error.OsError::from_errno(9, context="test accept")
  }
  let app = HttpRouter::empty().to_http_app()
  let raised = try {
    @async.with_timeout(10000, () => {
      run_live_accept_loop(accept, app, None, no_limits(), state, 0, signal)
    })
    false
  } catch {
    @os_error.OsError(_) => true
    _ => false
  }
  assert_true(raised)
}

///|
async test "live accept loop: cancellation stops a loop that keeps backing off" {
  let closed : Ref[Bool] = { val: false, }
  let state = LiveServerState::new(closed)
  let signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let attempts : Ref[Int32] = { val: 0, }
  let accept = async fn() -> @socket.Tcp {
    attempts.val = attempts.val + 1
    @async.pause()
    raise @os_error.OsError::from_errno(23, context="test accept ENFILE")
  }
  let app = HttpRouter::empty().to_http_app()
  @async.with_timeout(10000, () => {
    @async.with_task_group(tg => {
      let loop_task = tg.spawn(allow_failure=true, () => {
        run_live_accept_loop(accept, app, None, no_limits(), state, 0, signal)
      })
      // Wait (bounded) for the first retry so a loaded machine cannot make the
      // window below start before the loop runs at all.
      let mut spins = 0
      while attempts.val < 2 && spins < 5000 {
        @async.sleep(1)
        spins = spins + 1
      }
      @async.sleep(100)
      loop_task.cancel()
    })
  })
  // back-off keeps the retry rate low (5, 10, 20, 40 ms...)
  assert_true(attempts.val >= 2 && attempts.val < 20)
}

///|
test "live accept back-off doubles from 5 ms and caps at 1 s" {
  let mut d = 0
  let seen : Array[Int32] = []
  for _ in 0..<10 {
    d = live_accept_backoff(d)
    seen.push(d)
  }
  assert_eq(seen, [5, 10, 20, 40, 80, 160, 320, 640, 1000, 1000])
  assert_true(
    live_accept_error_is_fatal(@os_error.OsError::from_errno(9, context="x")),
  )
  assert_false(
    live_accept_error_is_fatal(@os_error.OsError::from_errno(24, context="x")),
  )
  assert_false(
    live_accept_error_is_fatal(@os_error.OsError::from_errno(22, context="x")),
  )
}
