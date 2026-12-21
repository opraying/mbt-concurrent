///|
/// A ConnPool over fake connections (Int ids) with a manual clock.
fn pool_fixture(
  options : HttpClientPoolOptions,
) -> (ConnPool[Int32], Ref[Int64], Array[Int32]) {
  let clock : Ref[Int64] = { val: 1000L, }
  let closed : Array[Int32] = []
  let pool : ConnPool[Int32] = ConnPool::new(options, () => clock.val, c => {
    closed.push(c)
  })
  (pool, clock, closed)
}

///|
async fn pool_take(pool : ConnPool[Int32], key : String) -> PoolGrant[Int32] {
  pool.acquire(key).unwrap()
}

///|
async test "ConnPool reuses the most recently released idle connection" {
  let (pool, _clock, closed) = pool_fixture(HttpClientPoolOptions::new())
  assert_true(pool_take(pool, "a") is Slot)
  let e1 = pool.register("a", 1)
  assert_true(pool_take(pool, "a") is Slot)
  let e2 = pool.register("a", 2)
  pool.release(e1, true)
  pool.release(e2, true)
  assert_eq(pool.stats().idle, 2)
  guard pool_take(pool, "a") is Reused(r) else { fail("expected reuse") }
  assert_eq(r.conn, 2)
  // another origin never shares connections
  assert_true(pool_take(pool, "b") is Slot)
  assert_eq(pool.stats(), {
    open: 2,
    idle: 1,
    in_use: 1,
    waiting: 0,
    connections_opened: 2,
    reused: 1,
  })
  pool.release(r, false)
  assert_eq(closed, [2])
  pool.free_slot("b")
  assert_eq(pool.stats().open, 1)
}

///|
async test "ConnPool evicts idle connections after idle_timeout and max_lifetime" {
  let (pool, clock, closed) = pool_fixture(
    HttpClientPoolOptions::new(
      idle_timeout=@Concurrent.Duration::millis(100L),
      max_lifetime=Some(@Concurrent.Duration::millis(1000L)),
    ),
  )
  ignore(pool_take(pool, "a"))
  let e1 = pool.register("a", 1)
  pool.release(e1, true)
  clock.val = clock.val + 99L
  pool.sweep(clock.val)
  assert_eq(pool.stats().idle, 1)
  clock.val = clock.val + 1L
  pool.sweep(clock.val)
  assert_eq(pool.stats().idle, 0)
  assert_eq(closed, [1])
  // the origin entry is forgotten once empty
  assert_eq(pool.hosts.length(), 0)
  // lifetime: a connection older than max_lifetime is closed on release
  ignore(pool_take(pool, "a"))
  let e2 = pool.register("a", 2)
  clock.val = clock.val + 1000L
  pool.release(e2, true)
  assert_eq(closed, [1, 2])
  // and a connection reused past its lifetime is not handed out again
  ignore(pool_take(pool, "a"))
  let e3 = pool.register("a", 3)
  let mut current = e3
  for step = 1; step < 17; step = step + 1 {
    pool.release(current, true)
    clock.val = clock.val + 60L
    guard pool_take(pool, "a") is Reused(e) else { fail("expected reuse") }
    assert_eq(e.conn, 3)
    current = e
  }
  // 16 * 60 = 960 ms old; the next 60 ms cross max_lifetime
  pool.release(current, true)
  clock.val = clock.val + 60L
  assert_true(pool_take(pool, "a") is Slot)
  assert_eq(closed, [1, 2, 3])
}

///|
async test "ConnPool honours a shorter Keep-Alive idle timeout per connection" {
  let (pool, clock, closed) = pool_fixture(
    HttpClientPoolOptions::new(idle_timeout=@Concurrent.Duration::seconds(4L)),
  )
  ignore(pool_take(pool, "a"))
  let e1 = pool.register("a", 1)
  pool.release(e1, true, idle_timeout_ms=500L)
  clock.val = clock.val + 500L
  assert_true(pool_take(pool, "a") is Slot)
  assert_eq(closed, [1])
  // a zero or negative hint means "do not keep"
  let e2 = pool.register("a", 2)
  pool.release(e2, true, idle_timeout_ms=0L)
  assert_eq(closed, [1, 2])
}

///|
async test "ConnPool caps idle connections per host and in total (LRU eviction)" {
  let (pool, clock, closed) = pool_fixture(
    HttpClientPoolOptions::new(max_idle_per_host=2, max_idle_total=3),
  )
  let entries = []
  for i in 0..<3 {
    ignore(pool_take(pool, "a"))
    entries.push(pool.register("a", i))
  }
  for e in entries {
    clock.val = clock.val + 1L
    pool.release(e, true)
  }
  // per host: the oldest idle connection (0) is closed
  assert_eq(closed, [0])
  assert_eq(pool.stats().idle, 2)
  let others = []
  for i in 10..<12 {
    ignore(pool_take(pool, "b"))
    others.push(pool.register("b", i))
  }
  for e in others {
    clock.val = clock.val + 1L
    pool.release(e, true)
  }
  // in total: the globally least recently used one (1) goes
  assert_eq(closed, [0, 1])
  assert_eq(pool.stats().idle, 3)
  assert_eq(pool.stats().open, 3)
}

///|
async test "ConnPool limits connections per host and serves waiters in FIFO order" {
  let (pool, _clock, _closed) = pool_fixture(
    HttpClientPoolOptions::new(max_connections_per_host=Some(1)),
  )
  ignore(pool_take(pool, "a"))
  let e1 = pool.register("a", 1)
  let order : Array[String] = []
  @async.with_task_group(g => {
    for name in ["w1", "w2", "w3"] {
      g.spawn_bg(() => {
        let grant = pool_take(pool, "a")
        guard grant is Reused(e) else { fail("expected a handed-over conn") }
        order.push(name)
        pool.release(e, true)
      })
      @async.pause()
    }
    @async.pause()
    assert_eq(pool.stats().waiting, 3)
    // another origin is not blocked by "a"
    assert_true(pool_take(pool, "b") is Slot)
    pool.free_slot("b")
    // a late request queues behind the waiters instead of jumping ahead
    g.spawn_bg(() => {
      let grant = pool_take(pool, "a")
      guard grant is Reused(e) else { fail("expected a handed-over conn") }
      order.push("late")
      pool.release(e, true)
    })
    @async.pause()
    pool.release(e1, true)
  })
  assert_eq(order, ["w1", "w2", "w3", "late"])
  assert_eq(pool.stats().waiting, 0)
  assert_eq(pool.stats().idle, 1)
  assert_eq(pool.stats().connections_opened, 1)
}

///|
async test "ConnPool passes a freed slot to the next waiter and drops cancelled waiters" {
  let (pool, _clock, closed) = pool_fixture(
    HttpClientPoolOptions::new(max_connections_per_host=Some(1)),
  )
  ignore(pool_take(pool, "a"))
  let e1 = pool.register("a", 1)
  let got : Array[String] = []
  @async.with_task_group(g => {
    let cancelled = g.spawn(() => pool.acquire("a"))
    @async.pause()
    g.spawn_bg(() => {
      let grant = pool_take(pool, "a")
      got.push(if grant is Slot { "slot" } else { "other" })
      pool.free_slot("a")
    })
    @async.pause()
    assert_eq(pool.stats().waiting, 2)
    cancelled.cancel()
    @async.pause()
    assert_eq(pool.stats().waiting, 1)
    // a broken connection frees its slot for the next live waiter
    pool.release(e1, false)
  })
  assert_eq(got, ["slot"])
  assert_eq(closed, [1])
  assert_eq(pool.stats().open, 0)
  assert_eq(pool.hosts.length(), 0)
}

///|
async test "ConnPool fresh acquisitions skip idle connections" {
  let (pool, _clock, _closed) = pool_fixture(HttpClientPoolOptions::new())
  ignore(pool_take(pool, "a"))
  let e1 = pool.register("a", 1)
  pool.release(e1, true)
  assert_true(pool.acquire("a", fresh=true).unwrap() is Slot)
  assert_eq(pool.stats().idle, 1)
}

///|
async test "ConnPool close closes idle and in-use connections and fails waiters" {
  let (pool, _clock, closed) = pool_fixture(
    HttpClientPoolOptions::new(max_connections_per_host=Some(2)),
  )
  ignore(pool_take(pool, "a"))
  let idle = pool.register("a", 1)
  ignore(pool_take(pool, "a"))
  let busy = pool.register("a", 2)
  pool.release(idle, true)
  ignore(pool_take(pool, "a"))
  let busy2 = pool.register("a", 3)
  let waiter_saw : Ref[Bool] = { val: false, }
  @async.with_task_group(g => {
    g.spawn_bg(() => waiter_saw.val = pool_take(pool, "a") is Closed)
    @async.pause()
    pool.close()
  })
  assert_true(waiter_saw.val)
  closed.sort()
  assert_eq(closed, [1, 2, 3])
  // releases after close are harmless and nothing is pooled again
  pool.release(busy, true)
  pool.release(busy2, true)
  assert_eq(closed.length(), 3)
  assert_true(pool_take(pool, "a") is Closed)
  assert_eq(pool.stats().open, 0)
}

///|
test "live_keep_alive_hint_ms applies the threshold and the cap" {
  let head = (v : String) => @http.ResponseHeader::{
    code: 200,
    reason: "OK",
    headers: { "Keep-Alive": v },
    cookies: [],
  }
  assert_eq(
    live_keep_alive_hint_ms(head("timeout=5, max=100"), 2000L, 600000L),
    Some(3000L),
  )
  assert_eq(
    live_keep_alive_hint_ms(head("max=3, Timeout=1"), 2000L, 600000L),
    Some(-1000L),
  )
  assert_eq(
    live_keep_alive_hint_ms(head("timeout=9999"), 2000L, 600000L),
    Some(600000L),
  )
  assert_eq(live_keep_alive_hint_ms(head("max=3"), 2000L, 600000L), None)
}

///|
test "live_response_reusable follows framing and Connection" {
  let head = (code : Int32, headers : Map[@http.CaseInsensitiveString, String]) => @http.ResponseHeader::{
    code,
    reason: "",
    headers,
    cookies: [],
  }
  assert_true(live_response_reusable(Get, head(200, { "Content-Length": "2" })))
  assert_true(
    live_response_reusable(Get, head(200, { "Transfer-Encoding": "chunked" })),
  )
  assert_false(
    live_response_reusable(
      Get,
      head(200, { "Content-Length": "2", "Connection": "Keep-Alive, Close" }),
    ),
  )
  // close-delimited body
  assert_false(live_response_reusable(Get, head(200, {})))
  assert_true(live_response_reusable(Head, head(200, {})))
  assert_true(live_response_reusable(Get, head(204, {})))
  assert_true(live_response_reusable(Get, head(304, {})))
  assert_false(live_response_reusable(Get, head(101, {})))
}

///|
test "live_retryable: idempotent methods with replayable bodies" {
  assert_true(live_retryable(HttpClientRequest::get("http://x/")))
  assert_true(
    live_retryable(HttpClientRequest::put("http://x/").body_text("a")),
  )
  assert_false(
    live_retryable(HttpClientRequest::post("http://x/").body_text("a")),
  )
  assert_false(live_retryable(HttpClientRequest::patch("http://x/")))
}

///|
test "live_pool_key separates transport settings" {
  let url = Url::from_string("http://h:81/p?q") catch { _ => panic() }
  let base : LiveClientTransport = {
    proxy_url: None,
    proxy_username: None,
    proxy_password: None,
    verify_tls: true,
    custom_ca_pem_path: None,
  }
  let k1 = live_pool_key(url, base)
  assert_eq(
    k1,
    live_pool_key(
      Url::from_string("http://h:81/other") catch {
        _ => panic()
      },
      base,
    ),
  )
  assert_true(k1 != live_pool_key(url, { ..base, verify_tls: false, }))
  assert_true(
    k1 != live_pool_key(url, { ..base, proxy_url: Some("http://p"), }),
  )
  assert_true(
    k1 !=
    live_pool_key(
      Url::from_string("https://h:81/p") catch {
        _ => panic()
      },
      base,
    ),
  )
}

///|
/// A ConnPool over fake connections whose `now` is a TestClock.
fn evictor_fixture(
  options : HttpClientPoolOptions,
) -> (ConnPool[Int32], @Concurrent.TestClock, Array[Int32]) {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let closed : Array[Int32] = []
  let pool : ConnPool[Int32] = ConnPool::new(options, () => tc.now_ms(), c => {
    closed.push(c)
  })
  (pool, tc, closed)
}

///|
/// Yield until `cond` holds (the evictor runs between yields); fails after a
/// generous bound instead of hanging.
async fn wait_until(cond : () -> Bool) -> Unit {
  for _ in 0..<10000 {
    if cond() {
      // let the evictor finish parking (registering its clock waiter), then
      // check that the state it parked in still satisfies `cond`
      yield_some()
      if cond() {
        return
      }
    }
    @async.pause()
  }
  fail("condition not reached")
}

///|
/// Give the evictor a chance to run (for checks that nothing happens).
async fn yield_some() -> Unit {
  for _ in 0..<64 {
    @async.pause()
  }
}

///|
async test "ConnPool evictor closes idle connections at their deadline without pool calls" {
  let (pool, tc, closed) = evictor_fixture(
    HttpClientPoolOptions::new(idle_timeout=@Concurrent.Duration::millis(100L)),
  )
  let clock = @Async.AsyncClock::from_test_clock(tc)
  @async.with_task_group(group => {
    let fiber : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork_daemon(group, () => {
      pool.run_evictor(clock)
      ExitSuccess(())
    })
    yield_some()
    // nothing idle: the evictor waits for a release, not for the clock
    assert_eq(tc.pending_count(), 0)
    ignore(pool_take(pool, "a"))
    let e1 = pool.register("a", 1)
    pool.release(e1, true)
    wait_until(() => pool.evictor_target == 1100L && tc.pending_count() == 1)
    ignore(tc.adjust(99L))
    yield_some()
    assert_eq(closed, [])
    ignore(tc.adjust(1L))
    wait_until(() => closed.length() == 1)
    // closed by the background fiber alone: no acquire, release or stats
    assert_eq(closed, [1])
    assert_eq(pool.idle_total, 0)
    // a release with an earlier deadline wakes an evictor sleeping on a later one
    ignore(pool_take(pool, "a"))
    let e2 = pool.register("a", 2)
    pool.release(e2, true)
    wait_until(() => pool.evictor_target == 1200L && tc.pending_count() == 1)
    ignore(pool_take(pool, "b"))
    let e3 = pool.register("b", 3)
    pool.release(e3, true, idle_timeout_ms=10L)
    wait_until(() => pool.evictor_target == 1110L && tc.pending_count() == 1)
    ignore(tc.adjust(10L))
    wait_until(() => closed.length() == 2)
    assert_eq(closed, [1, 3])
    wait_until(() => pool.evictor_target == 1200L && tc.pending_count() == 1)
    ignore(tc.adjust(90L))
    wait_until(() => closed.length() == 3)
    assert_eq(closed, [1, 3, 2])
    // close ends the evictor
    pool.close()
    assert_eq(fiber.join(), ExitSuccess(()))
    assert_eq(pool.evictor_target, pool_never)
    assert_eq(tc.pending_count(), 0)
  })
}

///|
async test "ConnPool evictor stops when cancelled and leaves no clock waiter" {
  let (pool, tc, _closed) = evictor_fixture(HttpClientPoolOptions::new())
  let clock = @Async.AsyncClock::from_test_clock(tc)
  @async.with_task_group(group => {
    let fiber : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork_daemon(group, () => {
      pool.run_evictor(clock)
      ExitSuccess(())
    })
    ignore(pool_take(pool, "a"))
    let e1 = pool.register("a", 1)
    pool.release(e1, true)
    wait_until(() => tc.pending_count() == 1)
    ignore(fiber.interrupt())
    assert_eq(tc.pending_count(), 0)
    assert_false(pool.closed)
    // lazy eviction still works without the evictor
    ignore(tc.adjust(4000L))
    pool.sweep(tc.now_ms())
    assert_eq(pool.idle_total, 0)
  })
}

///|
async test "HttpClientPool::scoped binds its evictor to the scope" {
  @async.with_task_group(group => {
    let scope = @Async.AsyncScope::new()
    let pool = HttpClientPool::scoped(scope, group~)
    guard pool.evictor is Some(fiber) else { fail("expected an evictor") }
    ignore(scope.close_sequential(Succeeded, 1000))
    assert_true(pool.is_closed())
    // the evictor settled before the scope finished closing
    assert_true(fiber.poll() is Some(_))
    // without a group there is no evictor; a closed scope gives a closed pool
    let plain = HttpClientPool::scoped(@Async.AsyncScope::new())
    assert_true(plain.evictor is None)
    let late = HttpClientPool::scoped(scope, group~)
    assert_true(late.is_closed())
    assert_true(late.evictor is None)
    // new(group=...) runs an evictor that close ends
    let owned = HttpClientPool::new(group~)
    guard owned.evictor is Some(f2) else { fail("expected an evictor") }
    owned.close()
    assert_eq(f2.join(), ExitSuccess(()))
  })
}

///|
async test "wave14: ConnPool removes cancelled waiters from host deque immediately" {
  let (pool, _tc, _closed) = evictor_fixture(
    HttpClientPoolOptions::new(max_connections_per_host=Some(1)),
  )
  ignore(pool_take(pool, "busy"))
  @async.with_task_group(group => {
    for _ in 0..<25 {
      let t = group.spawn(no_wait=true, allow_failure=true, () => {
        pool.acquire("busy", fresh=false)
      })
      @async.pause()
      t.cancel()
      let res = t.wait() catch { _ => None }
      assert_true(res is None)
    }
    let h = pool.host("busy")
    assert_eq(h.waiting, 0)
    assert_eq(h.waiters.length(), 0)
    pool.free_slot("busy")
  })
}
