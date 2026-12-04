/// - **Overlay**: unit — Live tests against a real Redis (native only). They run when
/// `MBT_REDIS_URL` is set, e.g. `MBT_REDIS_URL=redis://127.0.0.1:6379/15`.
/// Default `moon test` skips them.

///|
fn live_url() -> String? {
  @env.get_env_vars().get("MBT_REDIS_URL")
}

///|
fn[A] live_ok(o : @Concurrent.Outcome[A, @Redis.RedisError]) -> A raise {
  match o {
    Success(v) => v
    Failure(e) => fail(e.message())
    FailureWithCleanup(e, _) => fail(e.message())
    Interrupted(_) => fail("interrupted")
    InterruptedWithCleanup(_) => fail("interrupted")
    Defect(d) => fail(d.message)
  }
}

///|
fn[A] live_store(o : @Concurrent.Outcome[A, @Persistence.StoreError]) -> A raise {
  match o {
    Success(v) => v
    Failure(e) => fail(@debug.to_string(e))
    FailureWithCleanup(e, _) => fail(@debug.to_string(e))
    Interrupted(_) => fail("interrupted")
    InterruptedWithCleanup(_) => fail("interrupted")
    Defect(d) => fail(d.message)
  }
}

///|
fn live_prefix() -> String {
  "mbt-redis-live:"
}

///|
async fn live_client(scope : @Async.AsyncScope) -> @Redis.Redis? raise {
  guard live_url() is Some(url) else { return None }
  let config = try @Redis.RedisConfig::from_url(url) catch {
    e => fail(e.message())
  }
  Some(live_ok(@Redis.Redis::scoped(scope, config)))
}

///|
async test "live: PING, SET, GET, DEL, and EVAL" {
  guard live_url() is Some(_) else { return }
  let scope = @Async.AsyncScope::new()
  guard live_client(scope) is Some(redis) else { return }
  assert_eq(live_ok(redis.send("PING")), @Redis.RedisValue::Simple("PONG"))
  let key = live_prefix() + "k"
  assert_eq(live_ok(redis.send("SET", args=[key, "hello"])), @Redis.RedisValue::Simple("OK"))
  assert_eq(
    live_ok(redis.send("GET", args=[key])),
    @Redis.RedisValue::Bulk(@utf8.encode("hello")),
  )
  assert_eq(live_ok(redis.send("DEL", args=[key])), @Redis.RedisValue::Integer(1L))
  let script = @Redis.Redis::script("return ARGV[1]", number_of_keys=0)
  let got = live_ok(redis.eval(script, args=["xyz"]))
  assert_eq(got.as_string(), Some("xyz"))
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
}

///|
async test "live: KeyValueStore get/set/cas/clear" {
  guard live_url() is Some(_) else { return }
  let scope = @Async.AsyncScope::new()
  guard live_client(scope) is Some(redis) else { return }
  let kv = redis.key_value_store(prefix=live_prefix() + "kv:")
  live_store(kv.set("a", "1"))
  assert_eq(live_store(kv.get("a")), Some("1"))
  assert_eq(
    live_store(kv.compare_and_set("a", expected=Some("1"), new_value=Some("2"))),
    true,
  )
  assert_eq(live_store(kv.get("a")), Some("2"))
  live_store(kv.clear())
  assert_eq(live_store(kv.get("a")), None)
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
}

///|
async test "live: rate limiter fixed window and token bucket" {
  guard live_url() is Some(_) else { return }
  let scope = @Async.AsyncScope::new()
  guard live_client(scope) is Some(redis) else { return }
  let store = @Redis.RateLimiterRedis::make_store_redis(
    redis,
    prefix=live_prefix() + "rl:",
  )
  let (count, _ttl) = live_ok(
    store.fixed_window(
      key="fw",
      tokens=1.0,
      refill_rate=@Concurrent.Duration::millis(1000L),
      limit=5.0,
    ),
  )
  assert_eq(count, 1.0)
  let (remaining, elapsed) = live_ok(
    store.token_bucket(
      key="tb",
      tokens=1.0,
      limit=10.0,
      refill_rate=@Concurrent.Duration::millis(100L),
      allow_overflow=false,
    ),
  )
  assert_eq(remaining, 9.0)
  assert_true(elapsed >= 0.0)
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
}

///|
async test "live: circuit breaker admit, record, and state" {
  guard live_url() is Some(_) else { return }
  let scope = @Async.AsyncScope::new()
  guard live_client(scope) is Some(redis) else { return }
  let store = @Redis.CircuitBreakerRedis::make_store_redis(
    redis,
    prefix=live_prefix() + "cb:",
  )
  let key = "brk"
  let admitted = live_ok(store.admit(key))
  assert_eq(admitted.probe, false)
  let trans = live_ok(
    store.record(
      key~,
      generation=admitted.generation,
      outcome=@Resilience.BreakerOutcome::RecordSuccess,
      trip_policy=@Resilience.CircuitBreaker::consecutive(3),
      open_for=@Concurrent.Duration::seconds(1L),
    ),
  )
  assert_eq(trans, @Redis.CircuitBreakerStoreTransition::None)
  match live_ok(store.state(key)) {
    @Redis.CircuitBreakerStoreState::Closed => ()
    other => fail("expected Closed, got \{@debug.to_string(other)}")
  }
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
}

///|
async test "live: persisted queue offer, poll, complete, and cleanup" {
  guard live_url() is Some(_) else { return }
  let scope = @Async.AsyncScope::new()
  guard live_client(scope) is Some(redis) else { return }
  let store = @Redis.PersistedQueueRedis::make_store_redis(
    redis,
    prefix=live_prefix() + "q:",
    scope~,
  )
  let name = "jobs"
  live_store(
    store.offer(
      {
        name,
        id: "e1",
        element: "payload",
        is_custom_id: true,
        delay: None,
        deduplicate: @Persistence.PersistedQueueDeduplicate::UntilRemoved,
      },
    ),
  )
  match live_store(store.poll(name, max_attempts=3)) {
    Some(claim) => {
      assert_eq(claim.id, "e1")
      assert_eq(claim.element, "payload")
      live_store(claim.settle(@Persistence.PersistedQueueSettlement::Completed))
    }
    None => fail("expected a claim")
  }
  let n = live_store(
    store.cleanup(time_to_live=@Concurrent.Duration::seconds(0L)),
  )
  assert_true(n >= 0)
  ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
}
