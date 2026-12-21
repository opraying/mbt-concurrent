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
/// Largest representable millisecond instant; open deadlines saturate here.
const BREAKER_MAX_MS : Int64 = 9_223_372_036_854_775_807L

///|
/// Cap applied to a `Retry-After` hint when no `max_reset_timeout` is configured
/// (one hour, Effect `CircuitBreaker.make`'s `maxOpenDuration` default).
const BREAKER_DEFAULT_MAX_HINT_MS : Int64 = 3_600_000L

///|
/// Default `idle_time_to_live` of `CircuitBreaker` (one hour, Effect's in-memory
/// store `idleTimeToLive` default).
const BREAKER_DEFAULT_IDLE_TTL_MS : Int64 = 3_600_000L

///|
/// Saturating `a + b` for non-negative `b`.
fn breaker_sat_add(a : Int64, b : Int64) -> Int64 {
  if b > 0L && a > BREAKER_MAX_MS - b {
    BREAKER_MAX_MS
  } else {
    a + b
  }
}

///|
/// Resolve the open-timeout configuration shared by `CircuitBreaker` and
/// `PersistedCircuitBreaker`: `reset_timeout` (clamped `>= 0`), `backoff_factor`
/// (clamped `>= 1.0`) and the optional `max_reset_timeout` cap (raised to
/// `reset_timeout` when smaller; `None` = no cap, like Effect's `openDuration`).
fn breaker_open_config(
  reset_timeout_ms : Int64,
  backoff_factor : Double,
  max_reset_timeout : @Concurrent.Duration?,
) -> (Int64, Double, Int64?) {
  let base = if reset_timeout_ms < 0L { 0L } else { reset_timeout_ms }
  let factor = if backoff_factor.is_nan() || backoff_factor < 1.0 {
    1.0
  } else {
    backoff_factor
  }
  let cap = max_reset_timeout.map(d => {
    let m = duration_to_ms(d)
    if m < base {
      base
    } else {
      m
    }
  })
  (base, factor, cap)
}

///|
/// Duration of the `nth` consecutive opening (1-based):
/// `reset_timeout * backoff_factor^(nth - 1)`, saturating, capped at `max_ms` when set.
fn breaker_open_duration_ms(
  base_ms : Int64,
  factor : Double,
  max_ms : Int64?,
  nth : Int32,
) -> Int64 {
  let limit = match max_ms {
    Some(m) => m
    None => BREAKER_MAX_MS
  }
  let limit_d = limit.to_double()
  let mut dur = base_ms.to_double()
  let mut i = 1
  while i < nth && factor > 1.0 {
    dur = dur * factor
    if dur >= limit_d {
      return limit
    }
    i = i + 1
  }
  if dur >= limit_d {
    limit
  } else {
    let ms = dur.to_int64()
    if ms < 0L {
      0L
    } else {
      ms
    }
  }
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
  priv max_reset_timeout_ms : Int64?
  priv max_open_duration_ms : Int64?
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
  priv idle_ttl_ms : Int64
  priv mut last_activity_ms : Int64
  priv mut last_open_for_ms : Int64
  priv mut reset_at_ms : Int64
}

///|
/// Construct a new `CircuitBreaker` starting in `Closed` state.
///
/// - `max_failures`: consecutive failures required to trip open (default `5`, clamped
///   `>= 1`); shorthand for `trip_policy=CircuitBreaker::consecutive(max_failures)`.
/// - `trip_policy`: explicit trip policy (`CircuitBreaker::consecutive` or
///   `CircuitBreaker::rate`); takes precedence over `max_failures` when given.
/// - `reset_timeout`: initial open duration (any `@Concurrent.ToDuration`; integers are
///   ms; clamped `>= 0`).
/// - `backoff_factor`: multiplier applied on consecutive re-openings (default `1.0`,
///   clamped `>= 1.0`): the n-th consecutive opening lasts
///   `reset_timeout * backoff_factor^(n - 1)`.
/// - `max_reset_timeout`: cap on the backed-off open duration and on `Retry-After`
///   hints. Default: no cap on the backoff (Effect `openDuration` is never capped
///   implicitly; set this whenever `backoff_factor > 1.0`) and a one-hour cap on hints
///   (Effect's `maxOpenDuration` default). A value below `reset_timeout` is raised to it.
///   `PersistedCircuitBreaker::make` uses the same defaults.
/// - `max_open_duration`: cap on a `Retry-After` hint only (Effect's `maxOpenDuration`,
///   default one hour). It never caps the backed-off open duration. When unset, the
///   hint cap falls back to `max_reset_timeout` if given, otherwise one hour.
/// - `half_open_max_calls`: successful probes needed to close from `HalfOpen` (default `1`, clamped `>= 1`).
/// - `idle_time_to_live`: a breaker left idle this long forgets its state and is
///   `Closed` again with zeroed counters (default one hour, Effect's in-memory store
///   `idleTimeToLive`). `Closed` and `HalfOpen` (with no probe in flight) count
///   from the last admitted or recorded call, `Open` from the later of that and the
///   end of the open period.
/// - `clock`: optional deterministic clock; defaults to `@async.now()`.
///
/// After a probe closes the circuit, the consecutive-opening count used for
/// backoff is kept until the circuit has stayed closed for as long as it was last
/// open, so a circuit that re-trips right away keeps backing off (Effect 4.2.0).
pub fn[D : @Concurrent.ToDuration] CircuitBreaker::make(
  max_failures~ : Int32 = 5,
  trip_policy? : BreakerTripPolicy,
  reset_timeout~ : D,
  backoff_factor~ : Double = 1.0,
  max_reset_timeout? : @Concurrent.Duration,
  max_open_duration? : @Concurrent.Duration,
  half_open_max_calls~ : Int32 = 1,
  idle_time_to_live? : @Concurrent.Duration,
  clock? : @Concurrent.Clock,
) -> CircuitBreaker {
  let trip_policy = match trip_policy {
    Some(p) => p
    None => CircuitBreaker::consecutive(max_failures)
  }
  let (rt, bf, max_rt) = breaker_open_config(
    to_duration_ms(reset_timeout),
    backoff_factor,
    max_reset_timeout,
  )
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
    max_open_duration_ms: max_open_duration.map(d => duration_to_ms(d)),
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
    idle_ttl_ms: match idle_time_to_live {
      Some(d) => duration_to_ms(d)
      None => BREAKER_DEFAULT_IDLE_TTL_MS
    },
    last_activity_ms: clk.now_ms(),
    last_open_for_ms: 0L,
    reset_at_ms: 0L,
  }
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
  breaker_open_duration_ms(
    self.reset_timeout_ms,
    self.backoff_factor,
    self.max_reset_timeout_ms,
    self.consecutive_openings + 1,
  )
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
      let hint_cap = match
        (self.max_open_duration_ms, self.max_reset_timeout_ms) {
        (Some(m), _) => m
        (None, Some(m)) => m
        (None, None) => BREAKER_DEFAULT_MAX_HINT_MS
      }
      let clamped_hint = if hint < 0L {
        0L
      } else if hint > hint_cap {
        hint_cap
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
  self.last_open_for_ms = dur
  self.half_open_in_flight = 0
  self.half_open_successes = 0
  self.recent_results.clear()
  self.recent_failures = 0
  self.generation = self.generation + 1UL
  self.transition_to(Open(breaker_sat_add(now, dur)))
}

///|
fn CircuitBreaker::trip_internal(self : CircuitBreaker) -> Unit {
  self.trip_internal_with_hint(None)
}

///|
fn CircuitBreaker::record_closed_call(
  self : CircuitBreaker,
  admitted_gen : UInt64,
  is_failure : Bool,
  retry_after_hint_ms : Int64?,
) -> Unit {
  // A call admitted before the circuit last opened or closed belongs to an
  // older generation and is not recorded (Effect's store fences it the same way).
  if !(self.cur_state is Closed) || self.generation != admitted_gen {
    return
  }
  match self.trip_policy {
    Consecutive(max_f) => {
      // Verified accounting step: increment/reset and the trip threshold.
      let step = @ConcurrentKernel.breaker_step(
        self.consecutive_failures,
        max_f,
        is_failure,
      )
      self.consecutive_failures = step.failures
      if step.should_open {
        self.trip_internal_with_hint(retry_after_hint_ms)
      }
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
/// Forget the state of a breaker idle for `idle_time_to_live` (no transition is
/// reported, as in Effect where the stale store entry simply expires).
fn CircuitBreaker::expire_if_idle(self : CircuitBreaker, now : Int64) -> Unit {
  let idle = now - self.last_activity_ms
  let expired = match self.cur_state {
    Closed => idle >= self.idle_ttl_ms
    Open(until) =>
      now -
      (if until > self.last_activity_ms {
        until
      } else {
        self.last_activity_ms
      }) >=
      self.idle_ttl_ms
    HalfOpen(_) => self.half_open_in_flight == 0 && idle >= self.idle_ttl_ms
  }
  if expired {
    self.cur_state = Closed
    self.consecutive_failures = 0
    self.consecutive_openings = 0
    self.half_open_in_flight = 0
    self.half_open_successes = 0
    self.recent_results.clear()
    self.recent_failures = 0
    self.last_open_for_ms = 0L
    self.reset_at_ms = 0L
    self.generation = self.generation + 1UL
    self.last_activity_ms = now
  }
}

///|
/// Admit one call: `Ok((is_probe, generation))`, or the rejection while `Open`
/// or while a `HalfOpen` probe is in flight. HalfOpen admission is serialized:
/// exactly one probe is admitted before any yield.
fn[E] CircuitBreaker::admit(
  self : CircuitBreaker,
) -> Result[(Bool, UInt64), BreakerError[E]] {
  let now = self.clock.now_ms()
  self.expire_if_idle(now)
  match self.cur_state {
    Closed =>
      if self.consecutive_openings > 0 && now >= self.reset_at_ms {
        self.consecutive_openings = 0
      }
    Open(open_until) =>
      if now < open_until {
        return Err(CircuitOpen(open_until - now))
      } else {
        self.generation = self.generation + 1UL
        self.half_open_in_flight = 1
        self.half_open_successes = 0
        self.last_activity_ms = now
        self.transition_to(HalfOpen(1))
        return Ok((true, self.generation))
      }
    HalfOpen(_) =>
      if self.half_open_in_flight > 0 ||
        self.half_open_in_flight + self.half_open_successes >=
        self.half_open_max_calls {
        return Err(HalfOpenRejected)
      } else {
        self.generation = self.generation + 1UL
        self.half_open_in_flight = self.half_open_in_flight + 1
        self.cur_state = HalfOpen(self.half_open_in_flight)
        self.last_activity_ms = now
        return Ok((true, self.generation))
      }
  }
  self.last_activity_ms = now
  Ok((false, self.generation))
}

///|
/// Record activity for a call admitted in generation `gen` that just settled.
fn CircuitBreaker::touch(self : CircuitBreaker, gen : UInt64) -> Unit {
  if self.generation == gen {
    self.last_activity_ms = self.clock.now_ms()
  }
}

///|
/// Close the circuit after enough successful probes. The opening count is kept
/// until the circuit has stayed closed for as long as it was last open.
fn CircuitBreaker::close_after_probes(self : CircuitBreaker) -> Unit {
  self.consecutive_failures = 0
  self.half_open_in_flight = 0
  self.half_open_successes = 0
  self.recent_results.clear()
  self.recent_failures = 0
  self.reset_at_ms = breaker_sat_add(self.clock.now_ms(), self.last_open_for_ms)
  self.generation = self.generation + 1UL
  self.transition_to(Closed)
}

///|
/// Return the current `BreakerState` (a breaker idle for `idle_time_to_live` is
/// `Closed` again).
pub fn CircuitBreaker::state(self : CircuitBreaker) -> BreakerState {
  self.expire_if_idle(self.clock.now_ms())
  self.cur_state
}

///|
/// Return a snapshot of current breaker statistics and state.
pub fn CircuitBreaker::stats(self : CircuitBreaker) -> BreakerStats {
  {
    state: self.state(),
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
/// Execute `body` under circuit-breaker protection, with an optional `ignore_error` predicate.
///
/// HalfOpen admission is strictly serialized (at most one probe in-flight at a time
/// and bounded by `half_open_max_calls`) so concurrent fibers cannot stampede a
/// recovering downstream dependency. Caller cancellation releases any held probe slot
/// via `defer` without counting as a downstream failure.
/// When `body` fails with `Failure(e)` (or `FailureWithCleanup(e, _)`) and `ignore_error(e)`
/// returns `true`, the error is returned as `BreakerError::Inner(e)` without incrementing
/// failure counters, without tripping `Closed -> Open`, and without reopening `HalfOpen -> Open`
/// (releasing any held HalfOpen probe slot cleanly).
pub async fn[A, E] CircuitBreaker::protect_async(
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
  let (is_probe, probe_gen) = match self.admit() {
    Ok(admission) => admission
    Err(rejection) => {
      self.rejected_calls = self.rejected_calls + 1L
      return @Concurrent.Outcome::Failure(rejection)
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
            location: "CircuitBreaker::protect_async",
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
  self.touch(probe_gen)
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
            self.close_after_probes()
          } else if self.cur_state is HalfOpen(_) {
            self.cur_state = HalfOpen(self.half_open_in_flight)
          }
        }
      } else {
        self.record_closed_call(probe_gen, false, None)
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
        self.record_closed_call(probe_gen, true, None)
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
        self.record_closed_call(probe_gen, true, None)
      }
      raw_out.map_error(err => BreakerError::Inner(err))
    }
  }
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
    let out = self.protect_async(() => task.run_outcome(), ignore_error~)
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
/// `retry_after` duration hint that can lengthen opening (capped by `max_open_duration`,
/// else by `max_reset_timeout`, or by one hour when both are unset, Effect's
/// `maxOpenDuration` default).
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
  let (is_probe, probe_gen) = match self.admit() {
    Ok(admission) => admission
    Err(rejection) => {
      self.rejected_calls = self.rejected_calls + 1L
      return @Concurrent.Outcome::Failure(rejection)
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
  self.touch(probe_gen)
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
            self.close_after_probes()
          } else if self.cur_state is HalfOpen(_) {
            self.cur_state = HalfOpen(self.half_open_in_flight)
          }
        }
      } else {
        self.record_closed_call(probe_gen, false, None)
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
        self.record_closed_call(probe_gen, true, retry_after_ms)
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
  self.state() is Closed
}

///|
/// Return `true` if the circuit breaker is currently `Open`.
pub fn CircuitBreaker::is_open(self : CircuitBreaker) -> Bool {
  self.state() is Open(_)
}

///|
/// Return `true` if the circuit breaker is currently `HalfOpen`.
pub fn CircuitBreaker::is_half_open(self : CircuitBreaker) -> Bool {
  self.state() is HalfOpen(_)
}

///|
/// Return the remaining open duration in milliseconds (`0L` if closed, half-open,
/// or past the open deadline).
pub fn CircuitBreaker::retry_after_ms(self : CircuitBreaker) -> Int64 {
  match self.state() {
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
  max_open_duration? : @Concurrent.Duration,
  half_open_max_calls~ : Int32 = 1,
  idle_time_to_live? : @Concurrent.Duration,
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
      max_open_duration?,
      half_open_max_calls~,
      idle_time_to_live?,
      clock?,
    )
  })
}
