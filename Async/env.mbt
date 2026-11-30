/// - **Overlay**: higher-order — Concurrency-safe immutable runtime context bundle (`Env`) carrying clock, logger, tracer, active span, console, random, error reporter, and default concurrency policy with zero shared mutable globals.

///|
fn async_clock_to_sync_clock(clock : AsyncClock) -> @Concurrent.Clock {
  match clock.kind {
    Live => { now_ms: () => @async.now(), advance_ms: _ => (), }
    Virtual(tc) => tc.as_clock()
  }
}

///|
/// Concurrency-safe immutable runtime context bundle carrying injectable async services
/// (`clock`, `logger`, `tracer`, `current_span`, `console`, `random`, `error_reporter`,
/// and `concurrency`). All `with_*` modifiers return a fresh `Env` copy without mutating
/// shared global state.
pub struct Env {
  priv clock_val : AsyncClock
  priv logger_val : @Observe.Logger
  priv tracer_val : @Observe.Tracer
  priv current_span_val : @Observe.Span?
  priv console_val : @Concurrent.Console
  priv random_val : @Concurrent.Random
  priv error_reporter_val : @Concurrent.ErrorReporter
  priv concurrency_val : Concurrency
}

///|
/// Create a live production `Env` backed by wall-clock time, console logging, a fresh
/// tracer, live console, fresh PRNG, no-op error reporter, and `Unbounded` concurrency.
pub fn Env::live() -> Env {
  let clock = AsyncClock::live()
  let sync_clock = async_clock_to_sync_clock(clock)
  {
    clock_val: clock,
    logger_val: @Observe.Logger::console(clock=sync_clock),
    tracer_val: @Observe.Tracer::new(clock=sync_clock),
    current_span_val: None,
    console_val: @Concurrent.Console::live(),
    random_val: @Concurrent.Random::make(),
    error_reporter_val: @Concurrent.ErrorReporter::noop(),
    concurrency_val: Unbounded,
  }
}

///|
/// Create a deterministic testing `Env` wired to `test_clock`, an in-memory log sink,
/// a deterministic `TestConsole`, a seeded `Random`, and a `Tracer` sharing `test_clock`.
pub fn Env::test_env(
  test_clock : @Concurrent.TestClock,
  seed~ : UInt64 = 0x517CC1B727220A95UL,
) -> (Env, @Observe.InMemoryLogSink, @Concurrent.TestConsole) {
  let sync_clock = test_clock.as_clock()
  let clock = AsyncClock::from_test_clock(test_clock)
  let (logger, log_sink) = @Observe.Logger::in_memory(clock=sync_clock)
  let tracer = @Observe.Tracer::new(clock=sync_clock)
  let test_console = @Concurrent.TestConsole::make()
  let env : Env = {
    clock_val: clock,
    logger_val: logger,
    tracer_val: tracer,
    current_span_val: None,
    console_val: test_console.as_console(),
    random_val: @Concurrent.Random::seeded(seed),
    error_reporter_val: @Concurrent.ErrorReporter::noop(),
    concurrency_val: Unbounded,
  }
  (env, log_sink, test_console)
}

///|
/// Construct a customized `Env`, defaulting any omitted service to its live counterpart
/// (with default `logger` and `tracer` inheriting `clock` when provided).
pub fn Env::make(
  clock? : AsyncClock,
  logger? : @Observe.Logger,
  tracer? : @Observe.Tracer,
  console? : @Concurrent.Console,
  random? : @Concurrent.Random,
  error_reporter? : @Concurrent.ErrorReporter,
  concurrency~ : Concurrency = Unbounded,
) -> Env {
  let clk = match clock {
    Some(c) => c
    None => AsyncClock::live()
  }
  let sync_clock = async_clock_to_sync_clock(clk)
  let log = match logger {
    Some(l) => l
    None => @Observe.Logger::console(clock=sync_clock)
  }
  let tr = match tracer {
    Some(t) => t
    None => @Observe.Tracer::new(clock=sync_clock)
  }
  let con = match console {
    Some(c) => c
    None => @Concurrent.Console::live()
  }
  let rng = match random {
    Some(r) => r
    None => @Concurrent.Random::make()
  }
  let rep = match error_reporter {
    Some(r) => r
    None => @Concurrent.ErrorReporter::noop()
  }
  {
    clock_val: clk,
    logger_val: log,
    tracer_val: tr,
    current_span_val: None,
    console_val: con,
    random_val: rng,
    error_reporter_val: rep,
    concurrency_val: concurrency.resolve(),
  }
}

///|
/// Return a new `Env` with `clock` replaced.
pub fn Env::with_clock(self : Env, clock : AsyncClock) -> Env {
  { ..self, clock_val: clock, }
}

///|
/// Return a new `Env` with `logger` replaced.
pub fn Env::with_logger(self : Env, logger : @Observe.Logger) -> Env {
  { ..self, logger_val: logger, }
}

///|
/// Return a new `Env` with `tracer` replaced.
pub fn Env::with_tracer(self : Env, tracer : @Observe.Tracer) -> Env {
  { ..self, tracer_val: tracer, }
}

///|
/// Return a new `Env` with `current_span` set to `Some(span)`.
pub fn Env::with_span(self : Env, span : @Observe.Span) -> Env {
  { ..self, current_span_val: Some(span), }
}

///|
/// Return a new `Env` with `current_span` cleared to `None`.
pub fn Env::without_span(self : Env) -> Env {
  { ..self, current_span_val: None, }
}

///|
/// Return a new `Env` with `console` replaced.
pub fn Env::with_console(self : Env, console : @Concurrent.Console) -> Env {
  { ..self, console_val: console, }
}

///|
/// Return a new `Env` with `random` replaced.
pub fn Env::with_random(self : Env, random : @Concurrent.Random) -> Env {
  { ..self, random_val: random, }
}

///|
/// Return a new `Env` with `error_reporter` replaced.
pub fn Env::with_error_reporter(
  self : Env,
  error_reporter : @Concurrent.ErrorReporter,
) -> Env {
  { ..self, error_reporter_val: error_reporter, }
}

///|
/// Return a new `Env` with `concurrency` policy replaced.
pub fn Env::with_concurrency(self : Env, concurrency : Concurrency) -> Env {
  { ..self, concurrency_val: concurrency, }
}

///|
/// Return the `AsyncClock` installed in this `Env`.
pub fn Env::clock(self : Env) -> AsyncClock {
  self.clock_val
}

///|
/// Return the structured `@Observe.Logger` installed in this `Env`.
pub fn Env::logger(self : Env) -> @Observe.Logger {
  self.logger_val
}

///|
/// Return the hierarchical `@Observe.Tracer` installed in this `Env`.
pub fn Env::tracer(self : Env) -> @Observe.Tracer {
  self.tracer_val
}

///|
/// Return the currently active `@Observe.Span`, if any.
pub fn Env::current_span(self : Env) -> @Observe.Span? {
  self.current_span_val
}

///|
/// Return the injectable `@Concurrent.Console` installed in this `Env`.
pub fn Env::console(self : Env) -> @Concurrent.Console {
  self.console_val
}

///|
/// Return the injectable `@Concurrent.Random` installed in this `Env`.
pub fn Env::random(self : Env) -> @Concurrent.Random {
  self.random_val
}

///|
/// Return the injectable `@Concurrent.ErrorReporter` installed in this `Env`.
pub fn Env::error_reporter(self : Env) -> @Concurrent.ErrorReporter {
  self.error_reporter_val
}

///|
/// Return the default `Concurrency` policy installed in this `Env`.
pub fn Env::concurrency(self : Env) -> Concurrency {
  self.concurrency_val
}

///|
/// Return the current timestamp in milliseconds from this `Env`'s clock.
pub fn Env::now_ms(self : Env) -> Int64 {
  self.clock_val.now_ms()
}

///|
/// Suspend (cancellably) for `duration` using this `Env`'s clock.
/// Returns `true` when the sleep completes normally, or `false` if cancelled.
pub async fn[D : @Concurrent.ToDuration] Env::sleep(
  self : Env,
  duration : D,
) -> Bool noraise {
  self.clock_val.sleep(duration.to_duration())
}

///|
/// Emit a `Trace`-level structured log entry automatically correlated with `self.current_span()`.
pub fn Env::log_trace(
  self : Env,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.logger_val.trace(message, annotations~, span?=self.current_span_val)
}

///|
/// Emit a `Debug`-level structured log entry automatically correlated with `self.current_span()`.
pub fn Env::log_debug(
  self : Env,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.logger_val.debug(message, annotations~, span?=self.current_span_val)
}

///|
/// Emit an `Info`-level structured log entry automatically correlated with `self.current_span()`.
pub fn Env::log_info(
  self : Env,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.logger_val.info(message, annotations~, span?=self.current_span_val)
}

///|
/// Emit a `Warn`-level structured log entry automatically correlated with `self.current_span()`.
pub fn Env::log_warn(
  self : Env,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.logger_val.warn(message, annotations~, span?=self.current_span_val)
}

///|
/// Emit an `Error`-level structured log entry automatically correlated with `self.current_span()`.
pub fn Env::log_error(
  self : Env,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.logger_val.error(message, annotations~, span?=self.current_span_val)
}

///|
/// Execute an async `Outcome` body inside a child span derived from `self.current_span()`,
/// passing `self.with_span(span)` and `span` into `body`.
pub async fn[A, E] Env::in_span(
  self : Env,
  name : String,
  body : async (Env, @Observe.Span) -> @Concurrent.Outcome[A, E],
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> @Concurrent.Outcome[A, E] noraise {
  self.tracer_val.with_span_async(
    name,
    span => body(self.with_span(span), span),
    parent?=self.current_span_val,
    attributes~,
    kind~,
  )
}

///|
/// Execute an async `Exit` body inside a child span derived from `self.current_span()`,
/// preserving lossless `Cause[E]` while passing `self.with_span(span)` and `span` into `body`.
pub async fn[A, E] Env::in_span_exit(
  self : Env,
  name : String,
  body : async (Env, @Observe.Span) -> @Concurrent.Exit[A, E],
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> @Concurrent.Exit[A, E] noraise {
  let exit_ref : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
  let out : @Concurrent.Outcome[Unit, E] = self.tracer_val.with_span_async(
    name,
    span => {
      let ex = body(self.with_span(span), span)
      exit_ref.val = Some(ex)
      match ex {
        ExitSuccess(_) => @Concurrent.Outcome::Success(())
        ExitFailure(cause) =>
          @Concurrent.Outcome::from_cause(cause, location="Env::in_span_exit")
      }
    },
    parent?=self.current_span_val,
    attributes~,
    kind~,
  )
  match exit_ref.val {
    Some(ex) => ex
    None =>
      match out {
        Success(_) =>
          @Concurrent.Exit::die({
            message: "Env::in_span_exit finished without exit",
            location: "Env::in_span_exit",
          })
        other => @Concurrent.Exit::fail_cause(other.to_cause())
      }
  }
}
