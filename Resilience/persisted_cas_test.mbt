///|
/// A store over `base` whose operations yield first, so limiter / breaker instances
/// interleave between reading the shared state and writing it back. Compare-and-set
/// delegates to `base`'s atomic one.
fn pcs_yielding(
  base : @Persistence.KeyValueStore,
) -> @Persistence.KeyValueStore {
  @Persistence.KeyValueStore::custom(
    get=async fn(k) {
      @async.pause()
      base.get_bytes(k)
    },
    set=async fn(k, v) {
      @async.pause()
      base.set_bytes(k, v)
    },
    remove=async fn(k) {
      @async.pause()
      base.remove(k)
    },
    keys=async fn() { base.keys() },
    clear=async fn() { base.clear() },
    compare_and_set=async fn(k, e, n) {
      @async.pause()
      base.compare_and_set_bytes(k, expected=e, new_value=n)
    },
  )
}

///|
async fn pcs_hammer(
  limiters : Array[@Resilience.PersistedRateLimiter],
  fibers_per_limiter : Int32,
  attempts : Int32,
) -> Int32 {
  let granted = Ref(0)
  @async.with_task_group(g => {
    for rl in limiters {
      for _ in 0..<fibers_per_limiter {
        g.spawn_bg(() => {
          for _ in 0..<attempts {
            match rl.try_acquire() {
              Success(true) => granted.val += 1
              Success(false) => ()
              other => fail("try_acquire: \{other}")
            }
          }
        })
      }
    }
  })
  granted.val
}

///|
async test "PersistedRateLimiter: two instances sharing a key never exceed the token bucket" {
  let base = @Persistence.KeyValueStore::memory()
  let store = pcs_yielding(base)
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let policy = @Resilience.RateLimitPolicy::TokenBucket(
    capacity=50,
    refill_per_sec=0.0,
  )
  let a = @Resilience.PersistedRateLimiter::make(
    store~,
    key="rl:shared",
    policy~,
    clock=tc.as_clock(),
  )
  let b = @Resilience.PersistedRateLimiter::make(
    store~,
    key="rl:shared",
    policy~,
    clock=tc.as_clock(),
  )
  // 2 instances x 4 fibers x 20 attempts = 160 attempts for 50 tokens.
  assert_eq(pcs_hammer([a, b], 4, 20), 50)
  assert_eq(a.retry_after_ms(), Success(-1L))
  match base.get("rl:shared") {
    Success(Some(raw)) => assert_true(raw.contains("\"tokens\":0"), msg=raw)
    other => fail("state: \{other}")
  }
}

///|
async test "PersistedRateLimiter: two instances sharing a sliding window admit exactly max_requests" {
  let store = pcs_yielding(@Persistence.KeyValueStore::memory())
  let tc = @Concurrent.TestClock::new(start_ms=5000L)
  let policy = @Resilience.RateLimitPolicy::SlidingWindow(
    max_requests=30,
    window_ms=1000L,
  )
  let make = () => {
    @Resilience.PersistedRateLimiter::make(
      store~,
      key="rl:window",
      policy~,
      clock=tc.as_clock(),
    )
  }
  assert_eq(pcs_hammer([make(), make(), make()], 3, 10), 30)
  // the window slides: after it passes, a fresh batch is admitted
  ignore(tc.adjust(1000L))
  assert_eq(pcs_hammer([make(), make()], 2, 10), 30)
}

///|
async test "PersistedRateLimiter: Conflict when the key keeps changing" {
  let base = @Persistence.KeyValueStore::memory()
  // A store whose compare-and-set always loses, as under endless contention.
  let hostile = @Persistence.KeyValueStore::custom(
    get=k => base.get_bytes(k),
    set=(k, v) => base.set_bytes(k, v),
    remove=k => base.remove(k),
    keys=() => base.keys(),
    clear=() => base.clear(),
    compare_and_set=(_k, _e, _n) => Success(false),
  )
  let rl = @Resilience.PersistedRateLimiter::make(
    store=hostile,
    key="rl:hostile",
    policy=TokenBucket(capacity=5, refill_per_sec=1.0),
    clock=@Concurrent.TestClock::new(start_ms=0L).as_clock(),
  )
  assert_true(rl.try_acquire() is Failure(Conflict(_)))
}

///|
async test "PersistedCircuitBreaker: failures from two instances count towards one streak" {
  let base = @Persistence.KeyValueStore::memory()
  let store = pcs_yielding(base)
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let make = () => {
    @Resilience.PersistedCircuitBreaker::make(
      store~,
      key="cb:shared",
      max_failures=10,
      reset_timeout=@Concurrent.Duration::seconds(60L),
      clock=tc.as_clock(),
    )
  }
  let breakers = [make(), make()]
  // 9 concurrent failures (lost updates would leave fewer counted): still closed
  @async.with_task_group(g => {
    for i in 0..<9 {
      let cb = breakers[i % 2]
      g.spawn_bg(() => {
        let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
          () => Failure("down"),
          on_store_error=e => e.to_string(),
        )
        assert_true(r is Failure(Inner(_)), msg="\{r}")
      })
    }
  })
  assert_eq(breakers[0].state(), Success(Closed))
  // the 10th failure, on either instance, trips the shared circuit
  let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breakers[1].protect_async(
    () => Failure("down"),
    on_store_error=e => e.to_string(),
  )
  assert_true(r is Failure(Inner(_)))
  assert_eq(breakers[0].state(), Success(Open(61_000L)))
  let rejected : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = breakers[0].protect_async(
    () => Success(1),
    on_store_error=e => e.to_string(),
  )
  assert_eq(rejected, Failure(CircuitOpen(60_000L)))
}

///|
async test "PersistedCircuitBreaker: exactly one probe across instances, and a stale outcome changes nothing" {
  let store = pcs_yielding(@Persistence.KeyValueStore::memory())
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let make = () => {
    @Resilience.PersistedCircuitBreaker::make(
      store~,
      key="cb:probe",
      max_failures=1,
      reset_timeout=@Concurrent.Duration::millis(100L),
      clock=tc.as_clock(),
    )
  }
  let a = make()
  let b = make()
  guard a.trip() is Success(_) else { fail("trip") }
  ignore(tc.adjust(100L))
  let admitted = Ref(0)
  let rejected = Ref(0)
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(g => {
    for cb in [a, b, a, b] {
      g.spawn_bg(() => {
        let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
          () => {
            admitted.val += 1
            ignore(gate.wait())
            Success(1)
          },
          on_store_error=e => e.to_string(),
        )
        if r is Failure(HalfOpenRejected) {
          rejected.val += 1
        }
      })
    }
    // let every caller reach the breaker, then release the probe
    for _ in 0..<20 {
      @async.pause()
    }
    ignore(gate.succeed(()))
  })
  assert_eq((admitted.val, rejected.val), (1, 3))
  assert_eq(b.state(), Success(Closed))
  // A call admitted while closed whose failure lands after a trip + reset by
  // another instance belongs to an older generation and is not counted.
  let late : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      let _ : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = a.protect_async(
        () => {
          ignore(started.succeed(()))
          ignore(late.wait())
          Failure("late")
        },
        on_store_error=e => e.to_string(),
      )
    })
    ignore(started.wait())
    guard b.trip() is Success(_) else { fail("trip") }
    guard b.reset() is Success(_) else { fail("reset") }
    ignore(late.succeed(()))
  })
  // max_failures=1: had the stale failure counted, the breaker would be open.
  assert_eq(a.state(), Success(Closed))
}

///|
async test "PersistedCircuitBreaker: a crashed probe's slot is reclaimed after probe_lease" {
  let base = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let make = () => {
    @Resilience.PersistedCircuitBreaker::make(
      store=base,
      key="cb:lease",
      max_failures=1,
      reset_timeout=@Concurrent.Duration::millis(100L),
      probe_lease=@Concurrent.Duration::millis(500L),
      clock=tc.as_clock(),
    )
  }
  let a = make()
  let b = make()
  guard a.trip() is Success(_) else { fail("trip") }
  ignore(tc.adjust(100L))
  let hung : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let probing : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(g => {
    // a's probe hangs, like a process that died mid-probe
    g.spawn_bg(() => {
      let _ : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = a.protect_async(
        () => {
          ignore(probing.succeed(()))
          ignore(hung.wait())
          Failure("finally failed")
        },
        on_store_error=e => e.to_string(),
      )
    })
    ignore(probing.wait())
    let blocked : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = b.protect_async(
      () => Success(1),
      on_store_error=e => e.to_string(),
    )
    assert_eq(blocked, Failure(HalfOpenRejected))
    assert_eq(b.state(), Success(HalfOpen(1)))
    // once the lease expires another instance may probe, and its success closes
    ignore(tc.adjust(500L))
    assert_eq(b.state(), Success(HalfOpen(0)))
    let probe : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = b.protect_async(
      () => Success(2),
      on_store_error=e => e.to_string(),
    )
    assert_eq(probe, Success(2))
    assert_eq(b.state(), Success(Closed))
    // the original probe's late failure is from an older generation
    ignore(hung.succeed(()))
  })
  assert_eq(a.state(), Success(Closed))
}

///|
async test "PersistedCircuitBreaker: records written before generations decode, legacy probes expire" {
  let base = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let cb = @Resilience.PersistedCircuitBreaker::make(
    store=base,
    key="cb:legacy",
    max_failures=2,
    reset_timeout=@Concurrent.Duration::millis(100L),
    clock=tc.as_clock(),
  )
  // the pre-generation format, stuck in HalfOpen by a probe that never finished
  guard base.set(
      "cb:legacy", "{\"state\":\"half_open\",\"active_probes\":1,\"consecutive_failures\":0,\"consecutive_openings\":1}",
    )
    is Success(_) else {
    fail("seed")
  }
  assert_eq(cb.state(), Success(HalfOpen(0)))
  let probe : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.protect_async(
    () => Success(7),
    on_store_error=e => e.to_string(),
  )
  assert_eq(probe, Success(7))
  assert_eq(cb.state(), Success(Closed))
}

///|
async test "CircuitBreaker and PersistedCircuitBreaker share the Effect-aligned open-duration defaults" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let cases : Array[(@Concurrent.Duration?, Array[Int64])] = [
    // no max_reset_timeout: the backoff is not capped (Effect openDuration)
    (None, [100L, 200L, 400L, 800L, 1600L]),
    (Some(@Concurrent.Duration::millis(250L)), [100L, 200L, 250L, 250L, 250L]),
    // a cap below reset_timeout is raised to it
    (Some(@Concurrent.Duration::millis(50L)), [100L, 100L, 100L, 100L, 100L]),
  ]
  for case in cases {
    let (max_reset_timeout, expected) = case
    let cb = @Resilience.CircuitBreaker::make(
      reset_timeout=100L,
      backoff_factor=2.0,
      max_reset_timeout?,
      clock=tc.as_clock(),
    )
    let pcb = @Resilience.PersistedCircuitBreaker::make(
      store=@Persistence.KeyValueStore::memory(),
      key="cb",
      reset_timeout=100L,
      backoff_factor=2.0,
      max_reset_timeout?,
      clock=tc.as_clock(),
    )
    let got : Array[Int64] = []
    let got_persisted : Array[Int64] = []
    for _ in 0..<expected.length() {
      cb.trip()
      guard cb.state() is Open(until) else { fail("not open") }
      got.push(until - tc.now_ms())
      guard pcb.trip() is Success(_) else { fail("persisted trip") }
      guard pcb.state() is Success(Open(p_until)) else {
        fail("persisted not open")
      }
      got_persisted.push(p_until - tc.now_ms())
    }
    assert_eq(got, expected)
    assert_eq(got_persisted, expected)
  }
  // backoff_factor 1.0 (the default) keeps every opening at reset_timeout
  let flat = @Resilience.PersistedCircuitBreaker::make(
    store=@Persistence.KeyValueStore::memory(),
    key="flat",
    reset_timeout=100L,
    clock=tc.as_clock(),
  )
  for _ in 0..<3 {
    guard flat.trip() is Success(_) else { fail("trip") }
  }
  assert_eq(flat.state(), Success(Open(tc.now_ms() + 100L)))
  // huge backoff saturates instead of overflowing
  let steep = @Resilience.CircuitBreaker::make(
    reset_timeout=1000L,
    backoff_factor=1.0e6,
    clock=tc.as_clock(),
  )
  for _ in 0..<8 {
    steep.trip()
  }
  guard steep.state() is Open(until) else { fail("not open") }
  assert_eq(until, 9_223_372_036_854_775_807L)
}

///|
async test "CircuitBreaker: a Retry-After hint is capped at one hour without max_reset_timeout" {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let cb = @Resilience.CircuitBreaker::make(
    max_failures=1,
    reset_timeout=100L,
    clock=tc.as_clock(),
  )
  let r : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = cb.execute(
    () => Failure("429"),
    classify=(_out, _probe) => {
      @Resilience.CircuitBreaker::failure(
        retry_after=@Concurrent.Duration::hours(5L),
      )
    },
  )
  assert_true(r is Failure(Inner(_)))
  assert_eq(cb.state(), Open(3_600_000L))
  let capped = @Resilience.CircuitBreaker::make(
    max_failures=1,
    reset_timeout=100L,
    max_reset_timeout=@Concurrent.Duration::seconds(30L),
    clock=tc.as_clock(),
  )
  let r2 : @Concurrent.Outcome[Int32, @Resilience.BreakerError[String]] = capped.execute(
    () => Failure("429"),
    classify=(_out, _probe) => {
      @Resilience.CircuitBreaker::failure(
        retry_after=@Concurrent.Duration::hours(5L),
      )
    },
  )
  assert_true(r2 is Failure(Inner(_)))
  assert_eq(capped.state(), Open(30_000L))
}
