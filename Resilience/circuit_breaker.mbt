/// - **Overlay**: raii-async — Serialized-probe `CircuitBreaker` with exponential open backoff, transition hooks, and cancellation-safe HalfOpen admission.

///|
fn default_clock() -> @Concurrent.Clock {
  { now_ms: () => @async.now(), advance_ms: _ => (), }
}

///|
fn duration_to_ms(dur : @Concurrent.Duration) -> Int64 {
  match dur.to_millis() {
    Some(ms) => if ms < 0L { 0L } else { ms }
    None => 9_223_372_036_854_775_807L
  }
}

///|
fn[D : @Concurrent.ToDuration] to_duration_ms(duration : D) -> Int64 {
  duration_to_ms(duration.to_duration())
}

///|
/// Current state of a `CircuitBreaker`.
/// - `Closed`: calls pass through normally.
/// - `Open(open_until_ms)`: calls are rejected until `clock.now_ms() >= open_until_ms`.
/// - `HalfOpen(active_probes)`: limited probe calls are admitted to test downstream recovery.
#derive(Eq, @debug.Debug)
pub(all) enum BreakerState {
  Closed
  Open(Int64)
  HalfOpen(Int32)
}

///|
pub impl Show for BreakerState with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BreakerState with Show::{output}

///|
/// Error domain returned by `CircuitBreaker::protect_async`, distinguishing
/// breaker rejections (`Open`, `HalfOpenLimitReached`) from inner domain errors.
#derive(Eq, @debug.Debug)
pub(all) enum BreakerError[E] {
  CircuitOpen(Int64)
  HalfOpenRejected
  Inner(E)
}

///|
pub impl[E : @debug.Debug] Show for BreakerError[E] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BreakerError with Show::{output}

///|
/// Snapshot of `CircuitBreaker` counters and current state.
#derive(Eq, @debug.Debug)
pub(all) struct BreakerStats {
  state : BreakerState
  total_calls : Int64
  succeeded_calls : Int64
  failed_calls : Int64
  rejected_calls : Int64
  consecutive_failures : Int32
  consecutive_openings : Int32
}

///|
pub impl Show for BreakerStats with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BreakerStats with Show::{output}

///|
/// Trip policy governing when a `Closed` circuit breaker opens.
#derive(Eq, @debug.Debug)
pub(all) enum BreakerTripPolicy {
  Consecutive(Int32)
  FailureRate(threshold~ : Double, size~ : Int32, minimum_calls~ : Int32)
}

///|
pub impl Show for BreakerTripPolicy with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BreakerTripPolicy with Show::{output}

///|
/// Outcome classification returned by custom `CircuitBreaker::execute` classifiers.
#derive(Eq, @debug.Debug)
pub(all) enum BreakerOutcome {
  RecordSuccess
  RecordIgnored
  RecordFailure(retry_after_ms~ : Int64?)
}

///|
pub impl Show for BreakerOutcome with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BreakerOutcome with Show::{output}

///|
/// Recorded state transition emitted by `CircuitBreaker`.
#derive(Eq, @debug.Debug)
pub(all) struct BreakerTransition {
  from : BreakerState
  to : BreakerState
  timestamp_ms : Int64
  consecutive_openings : Int32
}

///|
pub impl Show for BreakerTransition with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BreakerTransition with Show::{output}

///|
const MAX_TRANSITION_LOG : Int32 = 128

///|
/// Resilience circuit breaker with exponential open-timeout backoff,
/// serialized HalfOpen probe admission (preventing concurrent stampedes),
/// transition listeners, failure-rate or consecutive trip policies, and
/// cancellation-safe probe slot release.
pub struct CircuitBreaker {
  priv trip_policy : BreakerTripPolicy
  priv reset_timeout_ms : Int64
  priv backoff_factor : Double
  priv max_reset_timeout_ms : Int64
  priv half_open_max_calls : Int32
  priv clock : @Concurrent.Clock
  priv mut cur_state : BreakerState
  priv mut generation : UInt64
  priv mut consecutive_failures : Int32
  priv mut consecutive_openings : Int32
  priv mut half_open_in_flight : Int32
  priv mut half_open_successes : Int32
  priv mut total_calls : Int64
  priv mut succeeded_calls : Int64
  priv mut failed_calls : Int64
  priv mut rejected_calls : Int64
  priv listeners : Array[(BreakerState, BreakerState) -> Unit]
  priv recent_results : @deque.Deque[Bool]
  priv mut recent_failures : Int32
  priv transition_log : @deque.Deque[BreakerTransition]
}

///|
/// Construct a new `CircuitBreaker` starting in `Closed` state.
///
/// - `max_failures`: consecutive failures required to trip open (clamped `>= 1`).
/// - `reset_timeout_ms`: initial open duration in milliseconds (clamped `>= 0`).
/// - `backoff_factor`: multiplier applied on consecutive re-openings (default `1.0`, clamped `>= 1.0`).
/// - `max_reset_timeout_ms`: upper bound for backed-off open timeout (default `reset_timeout_ms`).
/// - `half_open_max_calls`: maximum successful probes needed to close from `HalfOpen` (default `1`, clamped `>= 1`).
/// - `clock`: optional deterministic clock; defaults to `@async.now()`.
pub fn CircuitBreaker::new(
  max_failures~ : Int32,
  reset_timeout_ms~ : Int64,
  backoff_factor~ : Double = 1.0,
  max_reset_timeout_ms? : Int64,
  half_open_max_calls~ : Int32 = 1,
  clock? : @Concurrent.Clock,
) -> CircuitBreaker {
  let mf = if max_failures < 1 { 1 } else { max_failures }
  let rt = if reset_timeout_ms < 0L { 0L } else { reset_timeout_ms }
  let bf = if backoff_factor < 1.0 { 1.0 } else { backoff_factor }
  let max_rt = match max_reset_timeout_ms {
    Some(m) => if m < rt { rt } else { m }
    None => rt
  }
  let homc = if half_open_max_calls < 1 { 1 } else { half_open_max_calls }
  let clk = match clock {
    Some(c) => c
    None => default_clock()
  }
  {
    trip_policy: Consecutive(mf),
    reset_timeout_ms: rt,
    backoff_factor: bf,
    max_reset_timeout_ms: max_rt,
    half_open_max_calls: homc,
    clock: clk,
    cur_state: Closed,
    generation: 1UL,
    consecutive_failures: 0,
    consecutive_openings: 0,
    half_open_in_flight: 0,
    half_open_successes: 0,
    total_calls: 0L,
    succeeded_calls: 0L,
    failed_calls: 0L,
    rejected_calls: 0L,
    listeners: [],
    recent_results: @deque.Deque([]),
    recent_failures: 0,
    transition_log: @deque.Deque([]),
  }
}

///|
/// Construct a new `CircuitBreaker` starting in `Closed` state using duration values
/// for `reset_timeout` and optional `max_reset_timeout`.
pub fn[D : @Concurrent.ToDuration] CircuitBreaker::make(
  max_failures~ : Int32,
  reset_timeout~ : D,
  backoff_factor~ : Double = 1.0,
  max_reset_timeout? : @Concurrent.Duration,
  half_open_max_calls~ : Int32 = 1,
  clock? : @Concurrent.Clock,
) -> CircuitBreaker {
  let reset_timeout_ms = to_duration_ms(reset_timeout)
  let max_reset_timeout_ms = match max_reset_timeout {
    Some(d) => Some(duration_to_ms(d))
    None => None
  }
  CircuitBreaker::new(
    max_failures~,
    reset_timeout_ms~,
    backoff_factor~,
    max_reset_timeout_ms?,
    half_open_max_calls~,
    clock?,
  )
}

///|
fn CircuitBreaker::transition_to(
  self : CircuitBreaker,
  next : BreakerState,
) -> Unit {
  let prev = self.cur_state
  if prev == next {
    return
  }
  self.cur_state = next
  if self.transition_log.length() >= MAX_TRANSITION_LOG {
    ignore(self.transition_log.pop_front())
  }
  self.transition_log.push_back({
    from: prev,
    to: next,
    timestamp_ms: self.clock.now_ms(),
    consecutive_openings: self.consecutive_openings,
  })
  let snapshot = self.listeners.copy()
  for listener in snapshot {
    listener(prev, next)
  }
}

///|
fn CircuitBreaker::compute_open_duration_ms(self : CircuitBreaker) -> Int64 {
  let mut timeout = self.reset_timeout_ms.to_double()
  let mut i = 0
  while i < self.consecutive_openings {
    timeout = timeout * self.backoff_factor
    if timeout >= self.max_reset_timeout_ms.to_double() {
      return self.max_reset_timeout_ms
    }
    i = i + 1
  }
  let computed = timeout.to_int64()
  if computed > self.max_reset_timeout_ms {
    self.max_reset_timeout_ms
  } else if computed < 0L {
    0L
  } else {
    computed
  }
}

///|
fn CircuitBreaker::trip_internal_with_hint(
  self : CircuitBreaker,
  retry_after_hint_ms : Int64?,
) -> Unit {
  let now = self.clock.now_ms()
  let base_dur = self.compute_open_duration_ms()
  let dur = match retry_after_hint_ms {
    None => base_dur
    Some(hint) => {
      let clamped_hint = if hint < 0L {
        0L
      } else if hint > self.max_reset_timeout_ms {
        self.max_reset_timeout_ms
      } else {
        hint
      }
      if clamped_hint > base_dur {
        clamped_hint
      } else {
        base_dur
      }
    }
  }
  self.consecutive_openings = self.consecutive_openings + 1
  self.half_open_in_flight = 0
  self.half_open_successes = 0
  self.recent_results.clear()
  self.recent_failures = 0
  self.generation = self.generation + 1UL
  self.transition_to(Open(now + dur))
}

///|
fn CircuitBreaker::trip_internal(self : CircuitBreaker) -> Unit {
  self.trip_internal_with_hint(None)
}

///|
fn CircuitBreaker::record_closed_call(
  self : CircuitBreaker,
  is_failure : Bool,
  retry_after_hint_ms : Int64?,
) -> Unit {
  if !(self.cur_state is Closed) {
    return
  }
  match self.trip_policy {
    Consecutive(max_f) =>
      if is_failure {
        self.consecutive_failures = self.consecutive_failures + 1
        if self.consecutive_failures >= max_f {
          self.trip_internal_with_hint(retry_after_hint_ms)
        }
      } else {
        self.consecutive_failures = 0
      }
    FailureRate(threshold~, size~, minimum_calls~) => {
      if is_failure {
        self.consecutive_failures = self.consecutive_failures + 1
      } else {
        self.consecutive_failures = 0
      }
      if self.recent_results.length() >= size {
        match self.recent_results.pop_front() {
          Some(true) =>
            if self.recent_failures > 0 {
              self.recent_failures = self.recent_failures - 1
            }
          _ => ()
        }
      }
      self.recent_results.push_back(is_failure)
      if is_failure {
        self.recent_failures = self.recent_failures + 1
      }
      let count = self.recent_results.length()
      if count >= minimum_calls && self.recent_failures > 0 {
        let rate = self.recent_failures.to_double() / count.to_double()
        if rate >= threshold {
          self.trip_internal_with_hint(retry_after_hint_ms)
        }
      }
    }
  }
}

///|
/// Return the current `BreakerState`.
pub fn CircuitBreaker::state(self : CircuitBreaker) -> BreakerState {
  self.cur_state
}

///|
/// Return a snapshot of current breaker statistics and state.
pub fn CircuitBreaker::stats(self : CircuitBreaker) -> BreakerStats {
  {
    state: self.cur_state,
    total_calls: self.total_calls,
    succeeded_calls: self.succeeded_calls,
    failed_calls: self.failed_calls,
    rejected_calls: self.rejected_calls,
    consecutive_failures: self.consecutive_failures,
    consecutive_openings: self.consecutive_openings,
  }
}

///|
/// Register a listener invoked synchronously on every state transition `(from, to)`.
pub fn CircuitBreaker::on_transition(
  self : CircuitBreaker,
  listener : (BreakerState, BreakerState) -> Unit,
) -> Unit {
  self.listeners.push(listener)
}

///|
/// Manually trip the breaker into `Open` state using the configured open timeout and backoff.
pub fn CircuitBreaker::trip(self : CircuitBreaker) -> Unit {
  self.trip_internal()
}

///|
/// Manually reset the breaker to `Closed`, clearing consecutive failure and opening counters.
pub fn CircuitBreaker::reset(self : CircuitBreaker) -> Unit {
  self.consecutive_failures = 0
  self.consecutive_openings = 0
  self.half_open_in_flight = 0
  self.half_open_successes = 0
  self.recent_results.clear()
  self.recent_failures = 0
  self.generation = self.generation + 1UL
  self.transition_to(Closed)
}

///|
/// Execute `body` under circuit-breaker protection with an optional `ignore_error` predicate.
///
/// HalfOpen admission is strictly serialized (at most one probe in-flight at a time
/// and bounded by `half_open_max_calls`) so concurrent fibers cannot stampede a
/// recovering downstream dependency. Caller cancellation releases any held probe slot
/// via `defer` without counting as a downstream failure.
/// When `body` fails with `Failure(e)` (or `FailureWithCleanup(e, _)`) and `ignore_error(e)`
/// returns `true`, the error is returned as `BreakerError::Inner(e)` without incrementing
/// failure counters, without tripping `Closed -> Open`, and without reopening `HalfOpen -> Open`
/// (releasing any held HalfOpen probe slot cleanly).
pub async fn[A, E] CircuitBreaker::protect_async_with(
  self : CircuitBreaker,
  body : async () -> @Concurrent.Outcome[A, E],
  ignore_error~ : (E) -> Bool = _ => false,
) -> @Concurrent.Outcome[A, BreakerError[E]] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("circuit breaker call cancelled before admission"),
    )
  }
  self.total_calls = self.total_calls + 1L
  let now = self.clock.now_ms()
  let mut is_probe = false
  let mut probe_gen = self.generation
  match self.cur_state {
    Closed => ()
    Open(open_until) =>
      if now < open_until {
        self.rejected_calls = self.rejected_calls + 1L
        return @Concurrent.Outcome::Failure(CircuitOpen(open_until - now))
      } else {
        // Atomically admit exactly one serialized probe before any yield.
        self.generation = self.generation + 1UL
        probe_gen = self.generation
        self.half_open_in_flight = 1
        self.half_open_successes = 0
        is_probe = true
        self.transition_to(HalfOpen(1))
      }
    HalfOpen(_) =>
      // Serialize probe admission: reject concurrent callers while a probe is in-flight
      // or once `half_open_max_calls` probes are already accounted for.
      if self.half_open_in_flight > 0 ||
        self.half_open_in_flight + self.half_open_successes >=
        self.half_open_max_calls {
        self.rejected_calls = self.rejected_calls + 1L
        return @Concurrent.Outcome::Failure(HalfOpenRejected)
      } else {
        probe_gen = self.generation
        self.half_open_in_flight = self.half_open_in_flight + 1
        is_probe = true
        self.cur_state = HalfOpen(self.half_open_in_flight)
      }
  }
  let mut settled = false
  defer (if !settled && is_probe && self.generation == probe_gen {
    if self.half_open_in_flight > 0 {
      self.half_open_in_flight = self.half_open_in_flight - 1
    }
    if self.cur_state is HalfOpen(_) {
      self.cur_state = HalfOpen(self.half_open_in_flight)
    }
  })
  let raw_out : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "circuit breaker body raised: \{@debug.to_string(err)}",
            location: "CircuitBreaker::protect_async_with",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("circuit breaker body cancelled"),
      )
  }
  settled = true
  match raw_out {
    Success(v) => {
      self.succeeded_calls = self.succeeded_calls + 1L
      if is_probe {
        if self.generation == probe_gen {
          if self.half_open_in_flight > 0 {
            self.half_open_in_flight = self.half_open_in_flight - 1
          }
          self.half_open_successes = self.half_open_successes + 1
          if self.half_open_successes >= self.half_open_max_calls {
            self.consecutive_failures = 0
            self.consecutive_openings = 0
            self.half_open_in_flight = 0
            self.half_open_successes = 0
            self.generation = self.generation + 1UL
            self.transition_to(Closed)
          } else if self.cur_state is HalfOpen(_) {
            self.cur_state = HalfOpen(self.half_open_in_flight)
          }
        }
      } else {
        self.record_closed_call(false, None)
      }
      @Concurrent.Outcome::Success(v)
    }
    Interrupted(reason) => {
      if is_probe && self.generation == probe_gen {
        if self.half_open_in_flight > 0 {
          self.half_open_in_flight = self.half_open_in_flight - 1
        }
        if self.cur_state is HalfOpen(_) {
          self.cur_state = HalfOpen(self.half_open_in_flight)
        }
      }
      @Concurrent.Outcome::Interrupted(reason)
    }
    InterruptedWithCleanup(reason, cfs) => {
      if is_probe && self.generation == probe_gen {
        if self.half_open_in_flight > 0 {
          self.half_open_in_flight = self.half_open_in_flight - 1
        }
        if self.cur_state is HalfOpen(_) {
          self.cur_state = HalfOpen(self.half_open_in_flight)
        }
      }
      @Concurrent.Outcome::InterruptedWithCleanup(reason, cfs)
    }
    Failure(e) | FailureWithCleanup(e, _) => {
      if ignore_error(e) {
        if is_probe && self.generation == probe_gen {
          if self.half_open_in_flight > 0 {
            self.half_open_in_flight = self.half_open_in_flight - 1
          }
          if self.cur_state is HalfOpen(_) {
            self.cur_state = HalfOpen(self.half_open_in_flight)
          }
        }
        return raw_out.map_error(err => BreakerError::Inner(err))
      }
      self.failed_calls = self.failed_calls + 1L
      if is_probe {
        if self.generation == probe_gen {
          self.trip_internal()
        }
      } else {
        self.record_closed_call(true, None)
      }
      raw_out.map_error(err => BreakerError::Inner(err))
    }
    Defect(_) => {
      self.failed_calls = self.failed_calls + 1L
      if is_probe {
        if self.generation == probe_gen {
          self.trip_internal()
        }
      } else {
        self.record_closed_call(true, None)
      }
      raw_out.map_error(err => BreakerError::Inner(err))
    }
  }
}

///|
/// Execute `body` under circuit-breaker protection.
///
/// HalfOpen admission is strictly serialized (at most one probe in-flight at a time
/// and bounded by `half_open_max_calls`) so concurrent fibers cannot stampede a
/// recovering downstream dependency. Caller cancellation releases any held probe slot
/// via `defer` without counting as a downstream failure.
pub async fn[A, E] CircuitBreaker::protect_async(
  self : CircuitBreaker,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, BreakerError[E]] noraise {
  self.protect_async_with(body)
}

///|
/// Wrap an `@Async.Task[A, E]` with circuit-breaker protection, returning a pipeline-friendly
/// `@Async.Task[A, BreakerError[E]]`.
pub fn[A, E] CircuitBreaker::protect_task(
  self : CircuitBreaker,
  task : @Async.Task[A, E],
  ignore_error~ : (E) -> Bool = _ => false,
) -> @Async.Task[A, BreakerError[E]] {
  @Async.Task::make(() => {
    let out = self.protect_async_with(() => task.run_outcome(), ignore_error~)
    @Concurrent.Exit::from_outcome(out)
  })
}

///|
/// Construct a consecutive-failures `BreakerTripPolicy` (clamped `>= 1`).
pub fn CircuitBreaker::consecutive(failures : Int32) -> BreakerTripPolicy {
  Consecutive(if failures < 1 { 1 } else { failures })
}

///|
/// Construct a sliding failure-rate `BreakerTripPolicy` over the last `size` calls
/// (opening when at least `minimum_calls` have completed and failure ratio `>= threshold`).
pub fn CircuitBreaker::rate(
  threshold~ : Double = 0.5,
  size~ : Int32 = 100,
  minimum_calls? : Int32,
) -> BreakerTripPolicy {
  let th = if threshold < 0.0 {
    0.0
  } else if threshold > 1.0 {
    1.0
  } else {
    threshold
  }
  let sz = if size < 1 { 1 } else { size }
  let min_c = match minimum_calls {
    Some(m) => if m < 1 { 1 } else if m > sz { sz } else { m }
    None => sz
  }
  FailureRate(threshold=th, size=sz, minimum_calls=min_c)
}

///|
/// Return a `BreakerOutcome` classifying a call as healthy (`RecordSuccess`).
pub fn CircuitBreaker::success() -> BreakerOutcome {
  RecordSuccess
}

///|
/// Return a `BreakerOutcome` classifying a call as ignored (`RecordIgnored`).
pub fn CircuitBreaker::ignored() -> BreakerOutcome {
  RecordIgnored
}

///|
/// Return a `BreakerOutcome` classifying a call as a failure with an optional
/// `retry_after` duration hint that can lengthen opening (capped by `max_reset_timeout`).
pub fn CircuitBreaker::failure(
  retry_after? : @Concurrent.Duration,
) -> BreakerOutcome {
  let hint_ms = match retry_after {
    Some(d) => Some(duration_to_ms(d))
    None => None
  }
  RecordFailure(retry_after_ms=hint_ms)
}

///|
/// Construct a `CircuitBreaker` configured with an explicit `BreakerTripPolicy`
/// (`CircuitBreaker::consecutive` or `CircuitBreaker::rate`).
pub fn[D : @Concurrent.ToDuration] CircuitBreaker::make_with_policy(
  trip_policy~ : BreakerTripPolicy,
  reset_timeout~ : D,
  backoff_factor~ : Double = 1.0,
  max_reset_timeout? : @Concurrent.Duration,
  half_open_max_calls~ : Int32 = 1,
  clock? : @Concurrent.Clock,
) -> CircuitBreaker {
  let rt = to_duration_ms(reset_timeout)
  let bf = if backoff_factor < 1.0 { 1.0 } else { backoff_factor }
  let max_rt = match max_reset_timeout {
    Some(d) => {
      let m = duration_to_ms(d)
      if m < rt {
        rt
      } else {
        m
      }
    }
    None => rt
  }
  let homc = if half_open_max_calls < 1 { 1 } else { half_open_max_calls }
  let clk = match clock {
    Some(c) => c
    None => default_clock()
  }
  {
    trip_policy,
    reset_timeout_ms: rt,
    backoff_factor: bf,
    max_reset_timeout_ms: max_rt,
    half_open_max_calls: homc,
    clock: clk,
    cur_state: Closed,
    generation: 1UL,
    consecutive_failures: 0,
    consecutive_openings: 0,
    half_open_in_flight: 0,
    half_open_successes: 0,
    total_calls: 0L,
    succeeded_calls: 0L,
    failed_calls: 0L,
    rejected_calls: 0L,
    listeners: [],
    recent_results: @deque.Deque([]),
    recent_failures: 0,
    transition_log: @deque.Deque([]),
  }
}

///|
/// Execute `body` under circuit-breaker protection using a custom `classify(outcome, is_probe)`
/// function returning `CircuitBreaker::success()`, `CircuitBreaker::ignored()`, or
/// `CircuitBreaker::failure(retry_after?)`.
pub async fn[A, E] CircuitBreaker::execute(
  self : CircuitBreaker,
  body : async () -> @Concurrent.Outcome[A, E],
  classify~ : (@Concurrent.Outcome[A, E], Bool) -> BreakerOutcome,
) -> @Concurrent.Outcome[A, BreakerError[E]] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("circuit breaker call cancelled before admission"),
    )
  }
  self.total_calls = self.total_calls + 1L
  let now = self.clock.now_ms()
  let mut is_probe = false
  let mut probe_gen = self.generation
  match self.cur_state {
    Closed => ()
    Open(open_until) =>
      if now < open_until {
        self.rejected_calls = self.rejected_calls + 1L
        return @Concurrent.Outcome::Failure(CircuitOpen(open_until - now))
      } else {
        self.generation = self.generation + 1UL
        probe_gen = self.generation
        self.half_open_in_flight = 1
        self.half_open_successes = 0
        is_probe = true
        self.transition_to(HalfOpen(1))
      }
    HalfOpen(_) =>
      if self.half_open_in_flight > 0 ||
        self.half_open_in_flight + self.half_open_successes >=
        self.half_open_max_calls {
        self.rejected_calls = self.rejected_calls + 1L
        return @Concurrent.Outcome::Failure(HalfOpenRejected)
      } else {
        probe_gen = self.generation
        self.half_open_in_flight = self.half_open_in_flight + 1
        is_probe = true
        self.cur_state = HalfOpen(self.half_open_in_flight)
      }
  }
  let mut settled = false
  defer (if !settled && is_probe && self.generation == probe_gen {
    if self.half_open_in_flight > 0 {
      self.half_open_in_flight = self.half_open_in_flight - 1
    }
    if self.cur_state is HalfOpen(_) {
      self.cur_state = HalfOpen(self.half_open_in_flight)
    }
  })
  let raw_out : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "circuit breaker body raised: \{@debug.to_string(err)}",
            location: "CircuitBreaker::execute",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("circuit breaker body cancelled"),
      )
  }
  settled = true
  if raw_out is Interrupted(_) || raw_out is InterruptedWithCleanup(_, _) {
    if is_probe && self.generation == probe_gen {
      if self.half_open_in_flight > 0 {
        self.half_open_in_flight = self.half_open_in_flight - 1
      }
      if self.cur_state is HalfOpen(_) {
        self.cur_state = HalfOpen(self.half_open_in_flight)
      }
    }
    return raw_out.map_error(err => BreakerError::Inner(err))
  }
  match classify(raw_out, is_probe) {
    RecordSuccess => {
      self.succeeded_calls = self.succeeded_calls + 1L
      if is_probe {
        if self.generation == probe_gen {
          if self.half_open_in_flight > 0 {
            self.half_open_in_flight = self.half_open_in_flight - 1
          }
          self.half_open_successes = self.half_open_successes + 1
          if self.half_open_successes >= self.half_open_max_calls {
            self.consecutive_failures = 0
            self.consecutive_openings = 0
            self.half_open_in_flight = 0
            self.half_open_successes = 0
            self.recent_results.clear()
            self.recent_failures = 0
            self.generation = self.generation + 1UL
            self.transition_to(Closed)
          } else if self.cur_state is HalfOpen(_) {
            self.cur_state = HalfOpen(self.half_open_in_flight)
          }
        }
      } else {
        self.record_closed_call(false, None)
      }
    }
    RecordIgnored =>
      if is_probe && self.generation == probe_gen {
        if self.half_open_in_flight > 0 {
          self.half_open_in_flight = self.half_open_in_flight - 1
        }
        if self.cur_state is HalfOpen(_) {
          self.cur_state = HalfOpen(self.half_open_in_flight)
        }
      }
    RecordFailure(retry_after_ms~) => {
      self.failed_calls = self.failed_calls + 1L
      if is_probe {
        if self.generation == probe_gen {
          self.trip_internal_with_hint(retry_after_ms)
        }
      } else {
        self.record_closed_call(true, retry_after_ms)
      }
    }
  }
  raw_out.map_error(err => BreakerError::Inner(err))
}

///|
/// Return a snapshot of recent `BreakerTransition` records (bounded to the latest 128).
pub fn CircuitBreaker::transitions(
  self : CircuitBreaker,
) -> Array[BreakerTransition] {
  let out : Array[BreakerTransition] = []
  self.transition_log.each(t => out.push(t))
  out
}

///|
/// Return `true` if the circuit breaker is currently `Closed`.
pub fn CircuitBreaker::is_closed(self : CircuitBreaker) -> Bool {
  self.cur_state is Closed
}

///|
/// Return `true` if the circuit breaker is currently `Open`.
pub fn CircuitBreaker::is_open(self : CircuitBreaker) -> Bool {
  self.cur_state is Open(_)
}

///|
/// Return `true` if the circuit breaker is currently `HalfOpen`.
pub fn CircuitBreaker::is_half_open(self : CircuitBreaker) -> Bool {
  self.cur_state is HalfOpen(_)
}

///|
/// Return the remaining open duration in milliseconds (`0L` if closed, half-open,
/// or past the open deadline).
pub fn CircuitBreaker::retry_after_ms(self : CircuitBreaker) -> Int64 {
  match self.cur_state {
    Open(until_ms) => {
      let rem = until_ms - self.clock.now_ms()
      if rem < 0L {
        0L
      } else {
        rem
      }
    }
    _ => 0L
  }
}

///|
let circuit_breaker_service_tag : @Layer.ServiceTag[CircuitBreaker] = @Layer.ServiceTag::new(
  "opraying/concurrent/Resilience/CircuitBreaker",
)

///|
/// Return the canonical `@Layer.ServiceTag[CircuitBreaker]` for layer injection.
pub fn CircuitBreaker::tag() -> @Layer.ServiceTag[CircuitBreaker] {
  circuit_breaker_service_tag
}

///|
/// Build a `@Layer.Layer[E]` providing a fresh `CircuitBreaker`.
pub fn[E, D : @Concurrent.ToDuration] CircuitBreaker::layer(
  max_failures~ : Int32,
  reset_timeout~ : D,
  backoff_factor~ : Double = 1.0,
  max_reset_timeout? : @Concurrent.Duration,
  half_open_max_calls~ : Int32 = 1,
  clock? : @Concurrent.Clock,
  tag? : @Layer.ServiceTag[CircuitBreaker],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(circuit_breaker_service_tag)
  @Layer.Layer::sync(resolved, () => {
    CircuitBreaker::make(
      max_failures~,
      reset_timeout~,
      backoff_factor~,
      max_reset_timeout?,
      half_open_max_calls~,
      clock?,
    )
  })
}
