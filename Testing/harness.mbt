/// - **Overlay**: raii-async — Deterministic `TestHarness` bundling `TestClock`, `AsyncClock`, `TestConsole`, `InMemoryLogSink`, `Tracer`, `MetricRegistry`, `Random`, and `Env`.

///|
/// Built-in `@Layer.ServiceTag[@Concurrent.TestClock]` for providing a virtual `TestClock` through a `Layer`.
pub let test_clock_tag : @Layer.ServiceTag[@Concurrent.TestClock] = @Layer.ServiceTag::new(
  "effect/testing/TestClock",
)

///|
/// Built-in `@Layer.ServiceTag[@Concurrent.TestConsole]` for providing a captured `TestConsole` through a `Layer`.
pub let test_console_tag : @Layer.ServiceTag[@Concurrent.TestConsole] = @Layer.ServiceTag::new(
  "effect/testing/TestConsole",
)

///|
/// All-in-one deterministic test harness for concurrency, virtual time, logs, spans, and metrics.
pub struct TestHarness {
  priv test_clock_ : @Concurrent.TestClock
  priv env_ : @Async.Env
  priv log_sink_ : @Observe.InMemoryLogSink
  priv test_console_ : @Concurrent.TestConsole
  priv metrics_ : @Observe.MetricRegistry
}

///|
/// Create a deterministic `TestHarness` starting at `start_ms` with PRNG `seed`.
#alias(new)
pub fn TestHarness::make(
  start_ms~ : Int64 = 0L,
  seed~ : UInt64 = 1UL,
) -> TestHarness {
  let tc = @Concurrent.TestClock::make(start_ms~)
  let (env, log_sink, test_console) = @Async.Env::test_env(tc, seed~)
  let metrics = @Observe.MetricRegistry::make()
  {
    test_clock_: tc,
    env_: env,
    log_sink_: log_sink,
    test_console_: test_console,
    metrics_: metrics,
  }
}

///|
/// Run `body` against a freshly created deterministic `TestHarness`.
pub async fn[A] TestHarness::run(
  body : async (TestHarness) -> A,
  start_ms~ : Int64 = 0L,
  seed~ : UInt64 = 1UL,
) -> A {
  let h = TestHarness::make(start_ms~, seed~)
  body(h)
}

///|
/// Return the bundled immutable `@Async.Env`.
pub fn TestHarness::env(self : TestHarness) -> @Async.Env {
  self.env_
}

///|
/// Return the virtual `@Async.AsyncClock` backed by this harness's `TestClock`.
pub fn TestHarness::clock(self : TestHarness) -> @Async.AsyncClock {
  self.env_.clock()
}

///|
/// Return the underlying `@Concurrent.TestClock`.
pub fn TestHarness::test_clock(self : TestHarness) -> @Concurrent.TestClock {
  self.test_clock_
}

///|
/// Return the captured `@Concurrent.TestConsole`.
pub fn TestHarness::console(self : TestHarness) -> @Concurrent.TestConsole {
  self.test_console_
}

///|
/// Return the captured `@Observe.InMemoryLogSink`.
pub fn TestHarness::logs(self : TestHarness) -> @Observe.InMemoryLogSink {
  self.log_sink_
}

///|
/// Return the `@Observe.Tracer` wired into `env`.
pub fn TestHarness::tracer(self : TestHarness) -> @Observe.Tracer {
  self.env_.tracer()
}

///|
/// Return the isolated `@Observe.MetricRegistry`.
pub fn TestHarness::metrics(self : TestHarness) -> @Observe.MetricRegistry {
  self.metrics_
}

///|
/// Return the seeded deterministic `@Concurrent.Random`.
pub fn TestHarness::random(self : TestHarness) -> @Concurrent.Random {
  self.env_.random()
}

///|
/// Return the current virtual clock timestamp in milliseconds.
pub fn TestHarness::now_ms(self : TestHarness) -> Int64 {
  self.test_clock_.now_ms()
}

///|
/// Advance virtual time by `duration` synchronously, returning the number of fired waiters.
#alias(adjust)
pub fn[D : @Concurrent.ToDuration] TestHarness::advance(
  self : TestHarness,
  duration : D,
) -> Int32 {
  let dur = duration.to_duration()
  let ms = match dur {
    Infinity => 9_223_372_036_854_775_807L
    Finite(_) => dur.to_millis().unwrap_or(0L)
  }
  self.test_clock_.adjust(ms)
}

///|
/// Jump virtual time forward to `target_ms`, firing all due waiters and returning the fired count.
pub fn TestHarness::set_time(self : TestHarness, target_ms : Int64) -> Int32 {
  self.test_clock_.set_time(target_ms)
}

///|
/// Asynchronously advance virtual time by `duration`, waking due sleepers step-by-step
/// at their exact deadlines and yielding between wakes (Effect `TestClock.adjust` parity).
pub async fn[D : @Concurrent.ToDuration] TestHarness::adjust_async(
  self : TestHarness,
  duration : D,
) -> Int32 noraise {
  self.clock().adjust(duration)
}

///|
/// Asynchronously set virtual wall-clock time to `target_ms`, waking due sleepers
/// step-by-step at their exact deadlines (Effect `TestClock.setTime` parity).
pub async fn TestHarness::set_time_async(
  self : TestHarness,
  target_ms : Int64,
) -> Int32 noraise {
  self.clock().set_time(target_ms)
}

///|
/// Deterministically drive virtual time forward in increments of `step` while background tasks
/// have pending clock waiters, yielding cleanly via `@async.pause()` between steps so tasks
/// settle without wall-clock sleeps or race conditions.
/// Returns the total number of fired clock waiters.
pub async fn[D : @Concurrent.ToDuration] TestHarness::advance_until_idle(
  self : TestHarness,
  step : D,
  max_steps~ : Int32 = 256,
) -> Int32 noraise {
  let dur = step.to_duration()
  let step_ms = match dur {
    Infinity => 9_223_372_036_854_775_807L
    Finite(_) => dur.to_millis().unwrap_or(1L)
  }
  let delta = if step_ms <= 0L { 1L } else { step_ms }
  let limit = if max_steps <= 0 { 1 } else { max_steps }
  let mut total_fired = 0
  // Initial yield so newly spawned background tasks register their first waiter.
  @async.pause()
  @async.pause()
  for _ in 0..<limit {
    if self.test_clock_.pending_count() == 0 {
      @async.pause()
      if self.test_clock_.pending_count() == 0 {
        break
      }
    }
    total_fired = total_fired + self.test_clock_.adjust(delta)
    @async.pause()
    @async.pause()
  }
  total_fired
}

///|
/// Construct a `@Layer.Layer[E]` providing a fresh `@Concurrent.TestClock` (`test_clock_tag`)
/// and `@Concurrent.TestConsole` (`test_console_tag`) initialized with `start_ms` and `seed`
/// (Effect `TestClock.layer` parity).
pub fn[E] TestHarness::layer(
  start_ms~ : Int64 = 0L,
  seed~ : UInt64 = 1UL,
) -> @Layer.Layer[E] {
  @Layer.Layer::sync_context(() => {
    let h = TestHarness::make(start_ms~, seed~)
    @Layer.Context::make(test_clock_tag, h.test_clock_).add(
      test_console_tag,
      h.test_console_,
    )
  })
}

///|
/// Run `f` with this harness's underlying `@Concurrent.TestClock`
/// (Effect `TestClock.testClockWith` parity).
pub async fn[A] TestHarness::test_clock_with(
  self : TestHarness,
  f : async (@Concurrent.TestClock) -> A,
) -> A {
  f(self.test_clock_)
}

///|
/// Execute `f` against the live wall-clock `@Async.AsyncClock::live()`, bypassing this
/// harness's virtual `TestClock` (Effect `TestClock.withLive` parity).
pub async fn[A] TestHarness::with_live(
  self : TestHarness,
  f : async (@Async.AsyncClock) -> A,
) -> A {
  ignore(self)
  f(@Async.AsyncClock::live())
}

///|
/// Namespace providing `Layer` and helper combinators for `@Concurrent.TestConsole`
/// (Effect `TestConsole` layer/helper parity).
pub(all) struct TestConsoleLayer {}

///|
/// Construct a `@Layer.Layer[E]` providing a fresh `@Concurrent.TestConsole` under
/// `test_console_tag` (Effect `TestConsole.layer` parity).
pub fn[E] TestConsoleLayer::layer(max_lines? : Int32) -> @Layer.Layer[E] {
  @Layer.Layer::sync(test_console_tag, () => {
    @Concurrent.TestConsole::make(max_lines?)
  })
}

///|
/// Run `f` with `harness`'s `@Concurrent.TestConsole`
/// (Effect `TestConsole.testConsoleWith` parity).
pub async fn[A] TestConsoleLayer::test_console_with(
  harness : TestHarness,
  f : async (@Concurrent.TestConsole) -> A,
) -> A {
  f(harness.test_console_)
}
