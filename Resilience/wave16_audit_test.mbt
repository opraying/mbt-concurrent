///|
async test "wave16 PersistedRateLimiter::with_limit propagates Interrupted and Defect from retry_after_ms" {
  let base = @Persistence.KeyValueStore::memory()
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let rl = @Resilience.PersistedRateLimiter::new(
    store=base,
    key="rl:wave16",
    policy=SlidingWindow(max_requests=1, window_ms=1000L),
    clock=tc.as_clock(),
  )
  // Consume the single permit.
  assert_eq(rl.try_acquire(), @Concurrent.Outcome::Success(true))
  // Next call: try_acquire reads once (returns false), then retry_after_ms reads again.
  // Inject Interrupted on the second get_bytes (inside retry_after_ms).
  let mut try_reads = 0
  let store_int = @Persistence.KeyValueStore::custom(
    get=async fn(k) {
      try_reads = try_reads + 1
      if try_reads == 2 {
        @Concurrent.Outcome::Interrupted(
          UserRequested("retry_after_ms interrupted"),
        )
      } else {
        base.get_bytes(k)
      }
    },
    set=async fn(k, v) { base.set_bytes(k, v) },
    remove=async fn(k) { base.remove(k) },
    keys=async fn() { base.keys() },
    clear=async fn() { base.clear() },
    compare_and_set=async fn(k, e, n) {
      base.compare_and_set_bytes(k, expected=e, new_value=n)
    },
  )
  let rl_int = @Resilience.PersistedRateLimiter::new(
    store=store_int,
    key="rl:wave16",
    policy=SlidingWindow(max_requests=1, window_ms=1000L),
    clock=tc.as_clock(),
  )
  let out_int : @Concurrent.Outcome[Int32, String] = rl_int.with_limit(
    on_rejected=ms => "rejected:\{ms}",
    on_store_error=se => "store:\{se}",
    () => @Concurrent.Outcome::Success(42),
  )
  assert_true(out_int is Interrupted(_))

  let mut defect_reads = 0
  let store_def = @Persistence.KeyValueStore::custom(
    get=async fn(k) {
      defect_reads = defect_reads + 1
      if defect_reads == 2 {
        @Concurrent.Outcome::Defect({
          message: "retry_after_ms defect",
          location: "wave16_test",
        })
      } else {
        base.get_bytes(k)
      }
    },
    set=async fn(k, v) { base.set_bytes(k, v) },
    remove=async fn(k) { base.remove(k) },
    keys=async fn() { base.keys() },
    clear=async fn() { base.clear() },
    compare_and_set=async fn(k, e, n) {
      base.compare_and_set_bytes(k, expected=e, new_value=n)
    },
  )
  let rl_def = @Resilience.PersistedRateLimiter::new(
    store=store_def,
    key="rl:wave16",
    policy=SlidingWindow(max_requests=1, window_ms=1000L),
    clock=tc.as_clock(),
  )
  let out_def : @Concurrent.Outcome[Int32, String] = rl_def.with_limit(
    on_rejected=ms => "rejected:\{ms}",
    on_store_error=se => "store:\{se}",
    () => @Concurrent.Outcome::Success(42),
  )
  assert_true(out_def is Defect(_))
}

///|
async test "wave16 RequestResolver: follower takes over without hanging when driver is cancelled during coalescing window" {
  let rr : @Resilience.RequestResolver[Int32, Int32, String] = @Resilience.RequestResolver::make_batched(
    entries => {
      for e in entries {
        ignore(e.succeed(e.key() * 10))
      }
    },
    max_batch_size=8,
    batch_window_ms=20,
  )
  let follower_res : Ref[@Concurrent.Exit[Int32, String]?] = { val: None, }
  @async.with_task_group(g => {
    let driver = g.spawn(allow_failure=true, () => rr.request(1))
    let follower = g.spawn(allow_failure=true, () => {
      let ex = rr.request(2)
      follower_res.val = Some(ex)
    })
    // Let driver start batch window and follower enter await_or_takeover.
    @async.pause()
    // Cancel driver during coalescing window; follower must take over and finish.
    driver.cancel()
    ignore(driver.wait() catch { _ => @Concurrent.Exit::succeed(0) })
    follower.wait()
  })
  assert_eq(follower_res.val, Some(@Concurrent.Exit::succeed(20)))
  assert_eq(rr.in_flight_count(), 0)
}
