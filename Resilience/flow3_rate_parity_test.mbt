///|
fn flow3_delays(
  algorithm : @Resilience.RateLimitAlgorithm,
  n : Int32,
) -> Array[Int64] {
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let store = @Resilience.RateLimiter::make_memory_store(clock=tc.as_clock())
  let out : Array[Int64] = []
  for _ in 0..<n {
    match
      store.consume(
        key="k",
        limit=2,
        window=100L,
        algorithm~,
        on_exceeded=Delay,
      ) {
      Ok(r) => out.push(r.delay.to_millis().unwrap_or(-2L))
      Err(_) => out.push(-1L)
    }
  }
  out
}

///|
test "RateLimiterMemoryStore delay-mode delays match Effect (limit 2 / 100ms)" {
  // Effect: token bucket refills one token per 50ms; overflow queues behind it.
  assert_eq(flow3_delays(TokenBucket, 4), [0L, 0L, 50L, 100L])
  // Effect: fixed window admits `limit` per window and pushes overflow into the
  // next windows.
  assert_eq(flow3_delays(FixedWindow, 5), [0L, 0L, 100L, 100L, 200L])
}
