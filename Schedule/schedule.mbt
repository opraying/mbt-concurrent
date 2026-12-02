/// - **Overlay**: higher-order — Immutable, concurrent-fiber-safe Effect-v4-style `StepSchedule[Out, In]` algebra and combinators.

///|
let max_delay_i64 : Int64 = 9_223_372_036_854_775_807L

///|
let max_safe_double_i64 : Int64 = 4_611_686_018_427_387_903L

///|
let next_jitter_seed : Ref[UInt64] = { val: 0x517cc1b727220a95UL, }

///|
fn clamp_non_neg_i64(value : Int64) -> Int64 {
  if value < 0L {
    0L
  } else {
    value
  }
}

///|
fn[D : @Concurrent.ToDuration] to_delay_ms(duration : D) -> Int64 {
  match duration.to_duration().to_millis() {
    Some(ms) => clamp_non_neg_i64(ms)
    None => max_delay_i64
  }
}

///|
fn saturating_add_i64(a : Int64, b : Int64) -> Int64 {
  let aa = clamp_non_neg_i64(a)
  let bb = clamp_non_neg_i64(b)
  if bb > max_delay_i64 - aa {
    max_delay_i64
  } else {
    aa + bb
  }
}

///|
fn cap_optional_i64(value : Int64, cap : Int64?) -> Int64 {
  let non_neg = clamp_non_neg_i64(value)
  match cap {
    Some(limit) => {
      let c = clamp_non_neg_i64(limit)
      if non_neg > c {
        c
      } else {
        non_neg
      }
    }
    None => non_neg
  }
}

///|
fn next_driver_rng(explicit : @Concurrent.SimRng?) -> @Concurrent.SimRng {
  match explicit {
    Some(r) => r
    None => {
      let seq = next_jitter_seed.val
      next_jitter_seed.val = seq + 0x9E3779B97F4A7C15UL
      let time_mix = @async.now().reinterpret_as_uint64()
      @Concurrent.SimRng::new(seq ^ (time_mix * 0xBF58476D1CE4E5B9UL))
    }
  }
}

///|
/// Per-step timing and attempt metadata passed to schedule step drivers.
#derive(Eq, @debug.Debug)
pub(all) struct StepMetadata {
  attempt : Int32
  elapsed_ms : Int64
  previous_delay_ms : Int64
  start_ms : Int64
  now_ms : Int64
  elapsed_since_previous_ms : Int64
  delay_ms : Int64
}

///|
pub impl Show for StepMetadata with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend StepMetadata with Show::{output}

///|
/// Decision returned by a single schedule step: either `Continue(output, delay_ms)`
/// to wait `delay_ms` milliseconds before the next recurrence, or `Done(output)`
/// to stop the schedule.
#derive(Eq, @debug.Debug)
pub(all) enum StepDecision[Out] {
  Continue(Out, Int64)
  Done(Out)
}

///|
pub impl[Out : @debug.Debug] Show for StepDecision[Out] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend StepDecision with Show::{output}

///|
/// Extract the output value from a `StepDecision[Out]`.
pub fn[Out] StepDecision::value(self : StepDecision[Out]) -> Out {
  match self {
    Continue(out, _) => out
    Done(out) => out
  }
}

///|
/// Return the scheduled delay in milliseconds if continuing, or `None` if done.
pub fn[Out] StepDecision::delay_ms(self : StepDecision[Out]) -> Int64? {
  match self {
    Continue(_, delay) => Some(delay)
    Done(_) => None
  }
}

///|
/// Return `true` if this decision requests another recurrence.
pub fn[Out] StepDecision::is_continue(self : StepDecision[Out]) -> Bool {
  self is Continue(_, _)
}

///|
/// Return `true` if this decision terminates the schedule.
pub fn[Out] StepDecision::is_done(self : StepDecision[Out]) -> Bool {
  self is Done(_)
}

///|
/// Isolated single-execution stateful driver instantiated from a `StepSchedule[Out, In]`.
pub struct StepDriver[Out, In] {
  priv step_fn : (Int64, In) -> StepDecision[Out]
}

///|
/// Advance this driver by one step at timestamp `now_ms` with `input`.
pub fn[Out, In] StepDriver::step(
  self : StepDriver[Out, In],
  now_ms : Int64,
  input : In,
) -> StepDecision[Out] {
  (self.step_fn)(now_ms, input)
}

///|
/// Immutable, reusable, concurrent-fiber-safe schedule policy producing outputs `Out`
/// from inputs `In`. Every execution instantiates an isolated `StepDriver[Out, In]`.
pub struct StepSchedule[Out, In] {
  priv make_driver : () -> (Int64, In) -> StepDecision[Out]
}

///|
/// Canonical Effect-v4 alias for `StepSchedule[Out, In]`.
pub type Schedule[Out, In] = StepSchedule[Out, In]

///|
/// Instantiate a fresh stateful `StepDriver[Out, In]` for one independent execution.
pub fn[Out, In] StepSchedule::to_driver(
  self : StepSchedule[Out, In],
) -> StepDriver[Out, In] {
  { step_fn: (self.make_driver)(), }
}

///|
/// Instantiate a fresh stateful step function `(now_ms, input) -> StepDecision[Out]`
/// for manual schedule stepping (Effect `Schedule.toStep` counterpart).
pub fn[Out, In] StepSchedule::to_step(
  self : StepSchedule[Out, In],
) -> (Int64, In) -> StepDecision[Out] {
  (self.make_driver)()
}

///|
/// Instantiate a fresh metadata-tracking step function `(input) -> (StepDecision[Out], StepMetadata)`
/// reading timestamps from `clock` (defaults to `@async.now()`). Matches Effect `Schedule.toStepWithMetadata`.
pub fn[Out, In] StepSchedule::to_step_with_metadata(
  self : StepSchedule[Out, In],
  clock? : @Concurrent.Clock,
) -> (In) -> (StepDecision[Out], StepMetadata) {
  let driver = self.to_driver()
  let now_fn = match clock {
    Some(c) => () => c.now_ms()
    None => @async.now
  }
  let mut attempt = 0
  let mut start_ms : Int64? = None
  let mut prev_now_ms : Int64? = None
  let mut prev_delay_ms = 0L
  input => {
    let now = now_fn()
    let start = match start_ms {
      Some(s) => s
      None => {
        start_ms = Some(now)
        now
      }
    }
    let elapsed_since_previous_ms = match prev_now_ms {
      Some(p) => if now >= p { now - p } else { 0L }
      None => 0L
    }
    attempt = attempt + 1
    let elapsed_ms = if now >= start { now - start } else { 0L }
    let decision = driver.step(now, input)
    let step_delay = match decision {
      Continue(_, delay) => clamp_non_neg_i64(delay)
      Done(_) => 0L
    }
    let meta : StepMetadata = {
      attempt,
      elapsed_ms,
      previous_delay_ms: prev_delay_ms,
      start_ms: start,
      now_ms: now,
      elapsed_since_previous_ms,
      delay_ms: step_delay,
    }
    prev_delay_ms = step_delay
    prev_now_ms = Some(now)
    (decision, meta)
  }
}

///|
/// Construct a `StepSchedule[Out, In]` from a factory returning a fresh per-execution
/// step closure `(now_ms, input) -> StepDecision[Out]`.
pub fn[Out, In] StepSchedule::from_step(
  make : () -> (Int64, In) -> StepDecision[Out],
) -> StepSchedule[Out, In] {
  { make_driver: make, }
}

///|
/// Construct a `StepSchedule[Out, In]` from a factory returning a fresh per-execution
/// metadata-aware step closure `(input, metadata) -> StepDecision[Out]`.
pub fn[Out, In] StepSchedule::from_step_with_metadata(
  make : () -> (In, StepMetadata) -> StepDecision[Out],
) -> StepSchedule[Out, In] {
  {
    make_driver: () => {
      let inner = make()
      let mut attempt = 0
      let mut start_ms : Int64? = None
      let mut prev_now_ms : Int64? = None
      let mut prev_delay_ms = 0L
      (now_ms, input) => {
        let start = match start_ms {
          Some(s) => s
          None => {
            start_ms = Some(now_ms)
            now_ms
          }
        }
        let elapsed_since_previous_ms = match prev_now_ms {
          Some(p) => if now_ms >= p { now_ms - p } else { 0L }
          None => 0L
        }
        attempt = attempt + 1
        let elapsed_ms = if now_ms >= start { now_ms - start } else { 0L }
        let meta : StepMetadata = {
          attempt,
          elapsed_ms,
          previous_delay_ms: prev_delay_ms,
          start_ms: start,
          now_ms,
          elapsed_since_previous_ms,
          delay_ms: 0L,
        }
        let decision = inner(input, meta)
        prev_now_ms = Some(now_ms)
        match decision {
          Continue(out, delay) => {
            let safe_delay = clamp_non_neg_i64(delay)
            prev_delay_ms = safe_delay
            Continue(out, safe_delay)
          }
          Done(out) => {
            prev_delay_ms = 0L
            Done(out)
          }
        }
      }
    },
  }
}

///|
/// Recur forever with `0ms` delay, outputting the zero-based recurrence index `0, 1, 2, ...`.
pub fn[In] StepSchedule::forever() -> StepSchedule[Int32, In] {
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => Continue(meta.attempt - 1, 0L)
  })
}

///|
/// Recur immediately once with `0ms` delay, then complete with `()`.
pub fn[In] StepSchedule::once() -> StepSchedule[Unit, In] {
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      if meta.attempt == 1 {
        Continue((), 0L)
      } else {
        Done(())
      }
    }
  })
}

///|
/// Recur once after `delay` (outputting `delay.to_duration()`), then complete with
/// `Duration::zero()` (Effect `Schedule.duration` counterpart).
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::duration(
  delay : D,
) -> StepSchedule[@Concurrent.Duration, In] {
  let dur = delay.to_duration()
  let ms = to_delay_ms(dur)
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      if meta.attempt == 1 {
        Continue(dur, ms)
      } else {
        Done(@Concurrent.Duration::zero())
      }
    }
  })
}

///|
/// Recur forever with `0ms` delay, unfolding state `initial`, `f(initial)`, `f(f(initial))`, ...
/// Each execution driver maintains its own isolated state.
pub fn[S, In] StepSchedule::unfold(
  initial : S,
  f : (S) -> S,
) -> StepSchedule[S, In] {
  StepSchedule::from_step(() => {
    let mut state = initial
    (_now_ms, _input) => {
      let current = state
      state = f(state)
      Continue(current, 0L)
    }
  })
}

///|
/// Terminate immediately on the first step with `()` without recurring.
pub fn[In] StepSchedule::stop() -> StepSchedule[Unit, In] {
  StepSchedule::from_step(() => (_now_ms, _input) => Done(()))
}

///|
/// Recur forever with `0ms` delay, always outputting `value`.
pub fn[Out, In] StepSchedule::succeed(value : Out) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => (_now_ms, _input) => Continue(value, 0L))
}

///|
/// Recur up to `max_recurrences` times with `0ms` delay, outputting the recurrence count.
/// Negative counts clamp to `0`.
pub fn[In] StepSchedule::recurs(
  max_recurrences : Int32,
) -> StepSchedule[Int32, In] {
  let limit = if max_recurrences < 0 { 0 } else { max_recurrences }
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      let out = meta.attempt - 1
      if meta.attempt <= limit {
        Continue(out, 0L)
      } else {
        Done(out)
      }
    }
  })
}

///|
/// Recur forever with a fixed `interval` delay after each action completes.
/// Accepts any `@Concurrent.ToDuration` (`Duration`, `Int32`/`Int64`/`Double` milliseconds).
/// Negative intervals clamp to `0ms`.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::spaced(
  interval : D,
) -> StepSchedule[Int32, In] {
  let delay = to_delay_ms(interval)
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => Continue(meta.attempt - 1, delay)
  })
}

///|
/// Recur on a fixed wall-clock cadence of `interval`, subtracting action runtime
/// from the next wait. If an action overruns an entire window, the next step runs
/// immediately (`0ms`) without replaying missed ticks.
///
/// Divergence from Effect v4 `Schedule.fixed` at the exact boundary: a step taken
/// exactly one full window after its scheduled run (`now == last_run + interval`) counts
/// as running behind here and recurs after `0ms`; Effect only treats strictly later
/// steps as behind and waits a whole extra `interval` instead. Every other step matches.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::fixed(
  interval : D,
) -> StepSchedule[Int32, In] {
  let window = to_delay_ms(interval)
  StepSchedule::from_step(() => {
    let mut attempt = 0
    let mut start_ms = 0L
    let mut last_run_ms = 0L
    (now_ms, _input) => {
      attempt = attempt + 1
      let out = attempt - 1
      if window == 0L {
        return Continue(out, 0L)
      }
      if attempt == 1 {
        start_ms = now_ms
        last_run_ms = saturating_add_i64(now_ms, window)
        return Continue(out, window)
      }
      // `>=` (Effect uses `>`): see the exact-boundary divergence in the doc comment.
      let running_behind = now_ms >= saturating_add_i64(last_run_ms, window)
      if running_behind {
        last_run_ms = now_ms
        Continue(out, 0L)
      } else {
        let elapsed = if now_ms >= start_ms { now_ms - start_ms } else { 0L }
        let rem = elapsed % window
        let boundary = window - rem
        let delay = if boundary == 0L { window } else { boundary }
        last_run_ms = saturating_add_i64(now_ms, delay)
        Continue(out, delay)
      }
    }
  })
}

///|
/// Divide the timeline into `interval`-wide windows starting at the first step
/// and sleep until the next window boundary on every recurrence.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::windowed(
  interval : D,
) -> StepSchedule[Int32, In] {
  let window = to_delay_ms(interval)
  StepSchedule::from_step(() => {
    let mut attempt = 0
    let mut start_ms = 0L
    (now_ms, _input) => {
      attempt = attempt + 1
      let out = attempt - 1
      if window == 0L {
        Continue(out, 0L)
      } else {
        if attempt == 1 {
          start_ms = now_ms
        }
        let elapsed = if now_ms >= start_ms { now_ms - start_ms } else { 0L }
        let rem = elapsed % window
        let delay = window - rem
        Continue(out, delay)
      }
    }
  })
}

///|
/// `factor^exp` by binary exponentiation for `factor > 1.0`, `exp >= 0`; returns early with
/// `Infinity` once the partial power exceeds `limit` (callers clamp to their cap).
fn capped_pow(factor : Double, exp : Int32, limit : Double) -> Double {
  let mut result = 1.0
  let mut b = factor
  let mut e = exp
  while e > 0 {
    if (e & 1) == 1 {
      result = result * b
      if !(result <= limit) {
        return 1.0 / 0.0
      }
    }
    e = e >> 1
    if e > 0 {
      b = b * b
      if !(b <= limit) {
        // Any further set bit would multiply by at least `b`.
        return 1.0 / 0.0
      }
    }
  }
  result
}

///|
/// Recur forever with exponential backoff `base * factor^(attempt - 1)`,
/// optionally capped at `max_ms`. Outputs each computed delay in milliseconds.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::exponential(
  base : D,
  factor~ : Double = 2.0,
  max_ms? : Int64,
) -> StepSchedule[Int64, In] {
  let base_ms = to_delay_ms(base)
  let safe_factor = if factor != factor || factor < 0.0 { 0.0 } else { factor }
  let cap = match max_ms {
    Some(m) => clamp_non_neg_i64(m)
    None => max_safe_double_i64
  }
  let cap_double = cap.to_double()
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      let mut d = base_ms.to_double()
      if d > cap_double {
        d = cap_double
      } else if meta.attempt > 64 && safe_factor > 1.0 && d > 0.0 {
        // Large attempt counts: O(log attempt) exponentiation instead of one multiply per
        // attempt (a slow factor such as 1.0001 would otherwise cost O(attempt) per step
        // and make a long-running `repeat` quadratic).
        d = d * capped_pow(safe_factor, meta.attempt - 1, cap_double / d)
      } else {
        let mut k = 1
        while k < meta.attempt && d < cap_double && d > 0.0 {
          let next = d * safe_factor
          if next == d {
            // `factor == 1.0` (or underflow): the delay no longer changes.
            break
          }
          d = next
          k = k + 1
        }
      }
      let delay = if d != d || d >= cap_double {
        cap
      } else if d <= 0.0 {
        0L
      } else {
        let raw = d.to_int64()
        if raw > cap {
          cap
        } else {
          raw
        }
      }
      Continue(delay, delay)
    }
  })
}

///|
/// Recur forever with Fibonacci backoff starting from `one` (`one, one, 2*one, 3*one, 5*one, ...`),
/// optionally capped at `max_ms`. Outputs each computed delay in milliseconds.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::fibonacci(
  one : D,
  max_ms? : Int64,
) -> StepSchedule[Int64, In] {
  let one_ms = to_delay_ms(one)
  StepSchedule::from_step(() => {
    let mut a = 0L
    let mut b = one_ms
    (_now_ms, _input) => {
      let delay = cap_optional_i64(b, max_ms)
      let next = saturating_add_i64(a, b)
      a = b
      b = next
      Continue(delay, delay)
    }
  })
}

///|
/// Recur forever with linear backoff `base * attempt` (`base, 2*base, 3*base, ...`),
/// optionally capped at `max_ms`. Outputs each computed delay in milliseconds.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::linear(
  base : D,
  max_ms? : Int64,
) -> StepSchedule[Int64, In] {
  let base_ms = to_delay_ms(base)
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      let n = meta.attempt.to_int64()
      let raw = if base_ms == 0L || n <= 0L {
        0L
      } else if n > max_delay_i64 / base_ms {
        max_delay_i64
      } else {
        base_ms * n
      }
      let delay = cap_optional_i64(raw, max_ms)
      Continue(delay, delay)
    }
  })
}

///|
/// Recur through an explicit immutable sequence of millisecond delays, then stop with `0L`.
/// Copies the input view at construction time so external mutations never affect the schedule.
pub fn[In] StepSchedule::from_delays(
  delays : ArrayView[Int64],
) -> StepSchedule[Int64, In] {
  let copied : Array[Int64] = []
  for d in delays {
    copied.push(clamp_non_neg_i64(d))
  }
  StepSchedule::from_step(() => {
    let mut idx = 0
    (_now_ms, _input) => {
      if idx < copied.length() {
        let d = copied[idx]
        idx = idx + 1
        Continue(d, d)
      } else {
        Done(0L)
      }
    }
  })
}

///|
/// Recur through an explicit immutable sequence of durations (accepting any `@Concurrent.ToDuration`),
/// outputting each `@Concurrent.Duration`, then stop with `Duration::zero()`.
/// Copies the input view at construction time so external mutations never affect the schedule.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::from_durations(
  durations : ArrayView[D],
) -> StepSchedule[@Concurrent.Duration, In] {
  let copied : Array[(@Concurrent.Duration, Int64)] = []
  for d in durations {
    let dur = d.to_duration()
    copied.push((dur, to_delay_ms(dur)))
  }
  StepSchedule::from_step(() => {
    let mut idx = 0
    (_now_ms, _input) => {
      if idx < copied.length() {
        let (dur, delay_ms) = copied[idx]
        idx = idx + 1
        Continue(dur, delay_ms)
      } else {
        Done(@Concurrent.Duration::zero())
      }
    }
  })
}

///|
/// Recur forever with `0ms` delay, outputting the zero-based step count `0, 1, 2, ...`.
pub fn[In] StepSchedule::count() -> StepSchedule[Int32, In] {
  StepSchedule::forever()
}

///|
/// Recur forever with `0ms` delay, outputting elapsed milliseconds since the first step.
pub fn[In] StepSchedule::elapsed() -> StepSchedule[Int64, In] {
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => Continue(meta.elapsed_ms, 0L)
  })
}

///|
/// Recur forever with `0ms` delay, echoing each input value directly as the output.
#alias(identity)
pub fn[In] StepSchedule::passthrough() -> StepSchedule[In, In] {
  StepSchedule::from_step(() => (_now_ms, input) => Continue(input, 0L))
}

///|
/// Preserve `self`'s recurrence decisions and delays while outputting each input value.
pub fn[Out, In] StepSchedule::passthrough_of(
  self : StepSchedule[Out, In],
) -> StepSchedule[In, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(_, delay) => Continue(input, delay)
        Done(_) => Done(input)
      }
    }
  })
}

///|
/// Transform every output produced by `self` using `f`, preserving all delays and termination.
pub fn[Out, Out2, In] StepSchedule::map(
  self : StepSchedule[Out, In],
  f : (Out) -> Out2,
) -> StepSchedule[Out2, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) => Continue(f(out), delay)
        Done(out) => Done(f(out))
      }
    }
  })
}

///|
/// Replace every output produced by `self` with constant `value`.
#alias(as_)
pub fn[Out, Out2, In] StepSchedule::as_value(
  self : StepSchedule[Out, In],
  value : Out2,
) -> StepSchedule[Out2, In] {
  self.map(_ => value)
}

///|
/// Accumulate continuing outputs of `self` starting from `initial` using `f`.
/// Each execution driver maintains its own isolated accumulator.
#alias(reduce)
pub fn[Out, Acc, In] StepSchedule::fold(
  self : StepSchedule[Out, In],
  initial : Acc,
  f : (Acc, Out) -> Acc,
) -> StepSchedule[Acc, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    let mut acc = initial
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) => {
          acc = f(acc, out)
          Continue(acc, delay)
        }
        Done(_) => Done(acc)
      }
    }
  })
}

///|
/// Accumulate every continuing step's output into an `Array[Out]`.
/// Each execution driver maintains its own isolated array and emits snapshot copies.
pub fn[Out, In] StepSchedule::collect_all(
  self : StepSchedule[Out, In],
) -> StepSchedule[Array[Out], In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    let collected : Array[Out] = []
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) => {
          collected.push(out)
          Continue(collected.copy(), delay)
        }
        Done(_) => Done(collected.copy())
      }
    }
  })
}

///|
/// Accumulate continuing outputs into an `Array[Out]` while `predicate(output)` returns `true`,
/// stopping with the collected snapshot when `predicate(output)` returns `false` or `self` ends.
pub fn[Out, In] StepSchedule::collect_while(
  self : StepSchedule[Out, In],
  predicate : (Out) -> Bool,
) -> StepSchedule[Array[Out], In] {
  self.while_output(predicate).collect_all()
}

///|
/// Accumulate continuing outputs into an `Array[Out]` until `predicate(output)` returns `true`,
/// stopping with the collected snapshot when `predicate(output)` becomes `true` or `self` ends.
pub fn[Out, In] StepSchedule::collect_until(
  self : StepSchedule[Out, In],
  predicate : (Out) -> Bool,
) -> StepSchedule[Array[Out], In] {
  self.until_output(predicate).collect_all()
}

///|
/// Recur with `0ms` delay while `predicate(input)` holds, outputting each input value.
/// Shortcut for `StepSchedule::passthrough().while_input(predicate)`.
pub fn[In] StepSchedule::recur_while(
  predicate : (In) -> Bool,
) -> StepSchedule[In, In] {
  StepSchedule::passthrough().while_input(predicate)
}

///|
/// Recur with `0ms` delay until `predicate(input)` holds, outputting each input value.
/// Shortcut for `StepSchedule::passthrough().until_input(predicate)`.
pub fn[In] StepSchedule::recur_until(
  predicate : (In) -> Bool,
) -> StepSchedule[In, In] {
  StepSchedule::passthrough().until_input(predicate)
}

///|
/// Continue recurring while `predicate(input)` returns `true`, stopping otherwise.
pub fn[Out, In] StepSchedule::while_input(
  self : StepSchedule[Out, In],
  predicate : (In) -> Bool,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) =>
          if predicate(input) {
            Continue(out, delay)
          } else {
            Done(out)
          }
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Continue recurring while `predicate(output)` returns `true`, stopping otherwise.
pub fn[Out, In] StepSchedule::while_output(
  self : StepSchedule[Out, In],
  predicate : (Out) -> Bool,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) =>
          if predicate(out) {
            Continue(out, delay)
          } else {
            Done(out)
          }
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Continue recurring until `predicate(input)` returns `true`.
pub fn[Out, In] StepSchedule::until_input(
  self : StepSchedule[Out, In],
  predicate : (In) -> Bool,
) -> StepSchedule[Out, In] {
  self.while_input(input => !predicate(input))
}

///|
/// Continue recurring until `predicate(output)` returns `true`.
pub fn[Out, In] StepSchedule::until_output(
  self : StepSchedule[Out, In],
  predicate : (Out) -> Bool,
) -> StepSchedule[Out, In] {
  self.while_output(output => !predicate(output))
}

///|
/// Continue recurring while metadata-aware `predicate(input, output, metadata)` returns `true`,
/// stopping with `Done(output)` when `false` (Effect `Schedule.while` counterpart).
pub fn[Out, In] StepSchedule::while_(
  self : StepSchedule[Out, In],
  predicate : (In, Out, StepMetadata) -> Bool,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    let mut attempt = 0
    let mut start_ms : Int64? = None
    let mut prev_now_ms : Int64? = None
    let mut prev_delay_ms = 0L
    (now_ms, input) => {
      let start = match start_ms {
        Some(s) => s
        None => {
          start_ms = Some(now_ms)
          now_ms
        }
      }
      let elapsed_since_previous_ms = match prev_now_ms {
        Some(p) => if now_ms >= p { now_ms - p } else { 0L }
        None => 0L
      }
      attempt = attempt + 1
      let elapsed_ms = if now_ms >= start { now_ms - start } else { 0L }
      let decision = driver.step(now_ms, input)
      prev_now_ms = Some(now_ms)
      match decision {
        Continue(out, delay) => {
          let safe_delay = clamp_non_neg_i64(delay)
          let meta : StepMetadata = {
            attempt,
            elapsed_ms,
            previous_delay_ms: prev_delay_ms,
            start_ms: start,
            now_ms,
            elapsed_since_previous_ms,
            delay_ms: safe_delay,
          }
          if predicate(input, out, meta) {
            prev_delay_ms = safe_delay
            Continue(out, safe_delay)
          } else {
            prev_delay_ms = 0L
            Done(out)
          }
        }
        Done(out) => {
          prev_delay_ms = 0L
          Done(out)
        }
      }
    }
  })
}

///|
/// Add an extra non-negative delay computed from each continuing output via `f`.
pub fn[Out, In] StepSchedule::add_delay(
  self : StepSchedule[Out, In],
  f : (Out) -> Int64,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) => Continue(out, saturating_add_i64(delay, f(out)))
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Add an extra non-negative delay computed as a `@Concurrent.ToDuration` from each
/// continuing output via `f`.
pub fn[Out, In, D : @Concurrent.ToDuration] StepSchedule::add_duration(
  self : StepSchedule[Out, In],
  f : (Out) -> D,
) -> StepSchedule[Out, In] {
  self.add_delay(out => to_delay_ms(f(out)))
}

///|
/// Replace each continuing delay with `f(output, delay_ms)`, clamped to `>= 0ms`.
pub fn[Out, In] StepSchedule::modify_delay(
  self : StepSchedule[Out, In],
  f : (Out, Int64) -> Int64,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) => Continue(out, clamp_non_neg_i64(f(out, delay)))
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Cap every continuing delay of `self` to at most `cap`.
pub fn[Out, In, D : @Concurrent.ToDuration] StepSchedule::max_delay(
  self : StepSchedule[Out, In],
  cap : D,
) -> StepSchedule[Out, In] {
  let limit = to_delay_ms(cap)
  self.modify_delay((_, delay) => if delay > limit { limit } else { delay })
}

///|
/// Apply multiplicative jitter in `[min_ratio, max_ratio]` (default `[0.8, 1.2]`)
/// to each continuing delay. Uses `rng` when supplied for deterministic simulation,
/// or a fresh per-driver `@Concurrent.SimRng` when omitted.
pub fn[Out, In] StepSchedule::jittered(
  self : StepSchedule[Out, In],
  min_ratio~ : Double = 0.8,
  max_ratio~ : Double = 1.2,
  rng? : @Concurrent.SimRng,
) -> StepSchedule[Out, In] {
  let lo = if min_ratio != min_ratio || min_ratio < 0.0 {
    0.0
  } else {
    min_ratio
  }
  let hi = if max_ratio != max_ratio || max_ratio < lo { lo } else { max_ratio }
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    let local_rng = next_driver_rng(rng)
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(out, delay) => {
          let u = local_rng.next_double()
          let factor = lo + (hi - lo) * u
          let scaled = (delay.to_double() * factor).to_int64()
          Continue(out, clamp_non_neg_i64(scaled))
        }
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Intersect two schedules: continue only while BOTH continue, waiting for the
/// maximum of the two delays and outputting `(Out1, Out2)`.
#alias(intersect)
pub fn[Out1, Out2, In] StepSchedule::both(
  self : StepSchedule[Out1, In],
  other : StepSchedule[Out2, In],
) -> StepSchedule[(Out1, Out2), In] {
  StepSchedule::from_step(() => {
    let left = self.to_driver()
    let right = other.to_driver()
    (now_ms, input) => {
      match (left.step(now_ms, input), right.step(now_ms, input)) {
        (Continue(o1, d1), Continue(o2, d2)) =>
          Continue((o1, o2), if d1 >= d2 { d1 } else { d2 })
        (Continue(o1, _), Done(o2))
        | (Done(o1), Continue(o2, _))
        | (Done(o1), Done(o2)) => Done((o1, o2))
      }
    }
  })
}

///|
/// Intersect two schedules and merge their outputs using `combine`.
pub fn[Out1, Out2, Out3, In] StepSchedule::intersect_with(
  self : StepSchedule[Out1, In],
  other : StepSchedule[Out2, In],
  combine : (Out1, Out2) -> Out3,
) -> StepSchedule[Out3, In] {
  self.both(other).map(pair => combine(pair.0, pair.1))
}

///|
/// Union two schedules: continue while EITHER continues, waiting for the minimum
/// delay among active branches and outputting `(Out1?, Out2?)`.
#alias(union)
pub fn[Out1, Out2, In] StepSchedule::either(
  self : StepSchedule[Out1, In],
  other : StepSchedule[Out2, In],
) -> StepSchedule[(Out1?, Out2?), In] {
  StepSchedule::from_step(() => {
    let left = self.to_driver()
    let right = other.to_driver()
    let mut left_done = false
    let mut right_done = false
    (now_ms, input) => {
      if left_done && right_done {
        return Done((None, None))
      }
      if left_done {
        return match right.step(now_ms, input) {
          Continue(o2, d2) => Continue((None, Some(o2)), d2)
          Done(o2) => {
            right_done = true
            Done((None, Some(o2)))
          }
        }
      }
      if right_done {
        return match left.step(now_ms, input) {
          Continue(o1, d1) => Continue((Some(o1), None), d1)
          Done(o1) => {
            left_done = true
            Done((Some(o1), None))
          }
        }
      }
      match (left.step(now_ms, input), right.step(now_ms, input)) {
        (Continue(o1, d1), Continue(o2, d2)) =>
          Continue((Some(o1), Some(o2)), if d1 <= d2 { d1 } else { d2 })
        (Continue(o1, d1), Done(_)) => {
          right_done = true
          Continue((Some(o1), None), d1)
        }
        (Done(_), Continue(o2, d2)) => {
          left_done = true
          Continue((None, Some(o2)), d2)
        }
        (Done(o1), Done(o2)) => {
          left_done = true
          right_done = true
          Done((Some(o1), Some(o2)))
        }
      }
    }
  })
}

///|
/// Union two schedules and merge their optional outputs using `combine`.
pub fn[Out1, Out2, Out3, In] StepSchedule::union_with(
  self : StepSchedule[Out1, In],
  other : StepSchedule[Out2, In],
  combine : (Out1?, Out2?) -> Out3,
) -> StepSchedule[Out3, In] {
  self.either(other).map(pair => combine(pair.0, pair.1))
}

///|
/// Run `self` until it terminates, then seamlessly fail over to `other` starting
/// at the transition timestamp.
#alias(concat)
pub fn[Out, In] StepSchedule::and_then(
  self : StepSchedule[Out, In],
  other : StepSchedule[Out, In],
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let first = self.to_driver()
    let mut second : StepDriver[Out, In]? = None
    (now_ms, input) => {
      match second {
        Some(driver) => driver.step(now_ms, input)
        None =>
          match first.step(now_ms, input) {
            Continue(out, delay) => Continue(out, delay)
            Done(_) => {
              let driver = other.to_driver()
              second = Some(driver)
              driver.step(now_ms, input)
            }
          }
      }
    }
  })
}

///|
/// Observe every decision of `self` with `(input, output, metadata)` via side-effecting
/// callback `f` without altering outputs or delays (Effect `Schedule.tap` counterpart).
pub fn[Out, In] StepSchedule::tap(
  self : StepSchedule[Out, In],
  f : (In, Out, StepMetadata) -> Unit,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    let mut attempt = 0
    let mut start_ms : Int64? = None
    let mut prev_now_ms : Int64? = None
    let mut prev_delay_ms = 0L
    (now_ms, input) => {
      let start = match start_ms {
        Some(s) => s
        None => {
          start_ms = Some(now_ms)
          now_ms
        }
      }
      let elapsed_since_previous_ms = match prev_now_ms {
        Some(p) => if now_ms >= p { now_ms - p } else { 0L }
        None => 0L
      }
      attempt = attempt + 1
      let elapsed_ms = if now_ms >= start { now_ms - start } else { 0L }
      let decision = driver.step(now_ms, input)
      prev_now_ms = Some(now_ms)
      match decision {
        Continue(out, delay) => {
          let safe_delay = clamp_non_neg_i64(delay)
          let meta : StepMetadata = {
            attempt,
            elapsed_ms,
            previous_delay_ms: prev_delay_ms,
            start_ms: start,
            now_ms,
            elapsed_since_previous_ms,
            delay_ms: safe_delay,
          }
          f(input, out, meta)
          prev_delay_ms = safe_delay
          Continue(out, delay)
        }
        Done(out) => {
          let meta : StepMetadata = {
            attempt,
            elapsed_ms,
            previous_delay_ms: prev_delay_ms,
            start_ms: start,
            now_ms,
            elapsed_since_previous_ms,
            delay_ms: 0L,
          }
          f(input, out, meta)
          prev_delay_ms = 0L
          Done(out)
        }
      }
    }
  })
}

///|
/// Transform each continuing delay using full step metadata `(input, output, metadata)`
/// (Effect `Schedule.modifyDelay` full-metadata counterpart). Negative results clamp to `0ms`.
pub fn[Out, In] StepSchedule::modify_delay_with_metadata(
  self : StepSchedule[Out, In],
  f : (In, Out, StepMetadata) -> Int64,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    let mut attempt = 0
    let mut start_ms : Int64? = None
    let mut prev_now_ms : Int64? = None
    let mut prev_delay_ms = 0L
    (now_ms, input) => {
      let start = match start_ms {
        Some(s) => s
        None => {
          start_ms = Some(now_ms)
          now_ms
        }
      }
      let elapsed_since_previous_ms = match prev_now_ms {
        Some(p) => if now_ms >= p { now_ms - p } else { 0L }
        None => 0L
      }
      attempt = attempt + 1
      let elapsed_ms = if now_ms >= start { now_ms - start } else { 0L }
      let decision = driver.step(now_ms, input)
      prev_now_ms = Some(now_ms)
      match decision {
        Continue(out, delay) => {
          let safe_delay = clamp_non_neg_i64(delay)
          let meta : StepMetadata = {
            attempt,
            elapsed_ms,
            previous_delay_ms: prev_delay_ms,
            start_ms: start,
            now_ms,
            elapsed_since_previous_ms,
            delay_ms: safe_delay,
          }
          let modified = clamp_non_neg_i64(f(input, out, meta))
          prev_delay_ms = modified
          Continue(out, modified)
        }
        Done(out) => {
          prev_delay_ms = 0L
          Done(out)
        }
      }
    }
  })
}

///|
/// Observe every input supplied to `self` via side-effecting callback `f` without
/// altering decisions or delays.
pub fn[Out, In] StepSchedule::tap_input(
  self : StepSchedule[Out, In],
  f : (In) -> Unit,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      f(input)
      driver.step(now_ms, input)
    }
  })
}

///|
/// Observe every continuing output produced by `self` via side-effecting callback `f`
/// without altering decisions or delays.
pub fn[Out, In] StepSchedule::tap_output(
  self : StepSchedule[Out, In],
  f : (Out) -> Unit,
) -> StepSchedule[Out, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      let decision = driver.step(now_ms, input)
      if decision is Continue(out, _) {
        f(out)
      }
      decision
    }
  })
}

///|
/// Stop `self` once elapsed time since the first step exceeds `max_elapsed`.
pub fn[Out, In, D : @Concurrent.ToDuration] StepSchedule::up_to(
  self : StepSchedule[Out, In],
  max_elapsed : D,
) -> StepSchedule[Out, In] {
  let limit = to_delay_ms(max_elapsed)
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    let mut start_ms : Int64? = None
    (now_ms, input) => {
      let start = match start_ms {
        Some(s) => s
        None => {
          start_ms = Some(now_ms)
          now_ms
        }
      }
      let elapsed = if now_ms >= start { now_ms - start } else { 0L }
      match driver.step(now_ms, input) {
        Continue(out, delay) =>
          if elapsed <= limit {
            Continue(out, delay)
          } else {
            Done(out)
          }
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Reset `self` to a fresh driver whenever the elapsed gap since the previous step
/// is at least `quiet`.
pub fn[Out, In, D : @Concurrent.ToDuration] StepSchedule::reset_after(
  self : StepSchedule[Out, In],
  quiet : D,
) -> StepSchedule[Out, In] {
  let threshold = to_delay_ms(quiet)
  StepSchedule::from_step(() => {
    let mut inner = self.to_driver()
    let mut last_step_ms : Int64? = None
    (now_ms, input) => {
      match last_step_ms {
        Some(prev) =>
          if now_ms >= prev && now_ms - prev >= threshold {
            inner = self.to_driver()
          }
        None => ()
      }
      last_step_ms = Some(now_ms)
      inner.step(now_ms, input)
    }
  })
}

///|
/// Continue recurring with `0ms` delay while elapsed time since the first step is
/// strictly less than `duration`, outputting the elapsed `@Concurrent.Duration`.
///
/// Divergence from Effect v4 `Schedule.during` at the exact boundary: Effect stops only
/// once elapsed time is strictly greater than `duration` (so `during(zero)` still recurs
/// once at elapsed `0`); here the step at exactly `duration` is already `Done`.
pub fn[In, D : @Concurrent.ToDuration] StepSchedule::during(
  duration : D,
) -> StepSchedule[@Concurrent.Duration, In] {
  let limit = duration.to_duration()
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      let elapsed = @Concurrent.Duration::millis(meta.elapsed_ms)
      if elapsed < limit {
        Continue(elapsed, 0L)
      } else {
        Done(elapsed)
      }
    }
  })
}

///|
/// Transform `self` so that each continuing output is replaced with that step's
/// scheduled `@Concurrent.Duration` delay (and `Duration::zero()` when done).
pub fn[Out, In] StepSchedule::delays(
  self : StepSchedule[Out, In],
) -> StepSchedule[@Concurrent.Duration, In] {
  StepSchedule::from_step(() => {
    let driver = self.to_driver()
    (now_ms, input) => {
      match driver.step(now_ms, input) {
        Continue(_, delay) =>
          Continue(@Concurrent.Duration::millis(delay), delay)
        Done(_) => Done(@Concurrent.Duration::zero())
      }
    }
  })
}

///|
/// Intersect multiple schedules: continue only while ALL schedules continue,
/// waiting for the maximum delay among them and outputting that `@Concurrent.Duration`.
/// Returns a stopped schedule outputting `Duration::zero()` when `schedules` is empty.
pub fn[Out, In] StepSchedule::max(
  schedules : ArrayView[StepSchedule[Out, In]],
) -> StepSchedule[@Concurrent.Duration, In] {
  let copied : Array[StepSchedule[Out, In]] = []
  for s in schedules {
    copied.push(s)
  }
  if copied.is_empty() {
    return StepSchedule::stop().as_value(@Concurrent.Duration::zero())
  }
  StepSchedule::from_step(() => {
    let drivers : Array[StepDriver[Out, In]] = []
    for s in copied {
      drivers.push(s.to_driver())
    }
    (now_ms, input) => {
      let mut all_continue = true
      let mut max_d = 0L
      for i in 0..<drivers.length() {
        match drivers[i].step(now_ms, input) {
          Continue(_, d) => if i == 0 || d > max_d { max_d = d }
          Done(_) => all_continue = false
        }
      }
      if all_continue {
        Continue(@Concurrent.Duration::millis(max_d), max_d)
      } else {
        Done(@Concurrent.Duration::zero())
      }
    }
  })
}

///|
/// Union multiple schedules: continue while ANY schedule remains active,
/// waiting for the minimum delay among active branches and outputting that
/// `@Concurrent.Duration`. Never re-steps already-exhausted branches.
/// Returns a stopped schedule outputting `Duration::zero()` when `schedules` is empty.
pub fn[Out, In] StepSchedule::min(
  schedules : ArrayView[StepSchedule[Out, In]],
) -> StepSchedule[@Concurrent.Duration, In] {
  let copied : Array[StepSchedule[Out, In]] = []
  for s in schedules {
    copied.push(s)
  }
  if copied.is_empty() {
    return StepSchedule::stop().as_value(@Concurrent.Duration::zero())
  }
  StepSchedule::from_step(() => {
    let drivers : Array[StepDriver[Out, In]] = []
    let done : Array[Bool] = []
    for s in copied {
      drivers.push(s.to_driver())
      done.push(false)
    }
    (now_ms, input) => {
      let mut has_continue = false
      let mut min_d = 0L
      for i in 0..<drivers.length() {
        if !done[i] {
          match drivers[i].step(now_ms, input) {
            Continue(_, d) => {
              if !has_continue || d < min_d {
                min_d = d
              }
              has_continue = true
            }
            Done(_) => done[i] = true
          }
        }
      }
      if has_continue {
        Continue(@Concurrent.Duration::millis(min_d), min_d)
      } else {
        Done(@Concurrent.Duration::zero())
      }
    }
  })
}

///|
/// Sequentially compose `self` and `other` with distinct output types: runs `self`
/// outputting `Err(out1)` until it stops, then seamlessly switches to `other`
/// outputting `Ok(out2)` starting at the transition timestamp.
pub fn[Out1, Out2, In] StepSchedule::concat_result(
  self : StepSchedule[Out1, In],
  other : StepSchedule[Out2, In],
) -> StepSchedule[Result[Out2, Out1], In] {
  StepSchedule::from_step(() => {
    let first = self.to_driver()
    let mut second : StepDriver[Out2, In]? = None
    (now_ms, input) => {
      match second {
        Some(driver) =>
          match driver.step(now_ms, input) {
            Continue(out2, delay) => Continue(Ok(out2), delay)
            Done(out2) => Done(Ok(out2))
          }
        None =>
          match first.step(now_ms, input) {
            Continue(out1, delay) => Continue(Err(out1), delay)
            Done(_) => {
              let driver = other.to_driver()
              second = Some(driver)
              match driver.step(now_ms, input) {
                Continue(out2, delay) => Continue(Ok(out2), delay)
                Done(out2) => Done(Ok(out2))
              }
            }
          }
      }
    }
  })
}

///|
/// Simulate running `self` over `inputs` (up to `max_steps` steps) starting at `start_ms`,
/// advancing virtual time by each returned delay and returning the collected delay sequence.
pub fn[Out, In] StepSchedule::delays_preview(
  self : StepSchedule[Out, In],
  inputs : ArrayView[In],
  max_steps~ : Int32 = 64,
  start_ms~ : Int64 = 0L,
) -> Array[Int64] {
  let driver = self.to_driver()
  let out : Array[Int64] = []
  let cap = if max_steps < 0 { 0 } else { max_steps }
  let limit = if cap < inputs.length() { cap } else { inputs.length() }
  let mut now = start_ms
  for i in 0..<limit {
    match driver.step(now, inputs[i]) {
      Continue(_, delay) => {
        out.push(delay)
        // Guard `now > 0`: for a negative `start_ms`, `max - now` itself would overflow.
        now = if now > 0L && delay > max_delay_i64 - now {
          max_delay_i64
        } else {
          now + delay
        }
      }
      Done(_) => break
    }
  }
  out
}

///|
/// Isolated single-execution stateful async driver instantiated from an `AsyncSchedule[Out, In]`.
pub struct AsyncStepDriver[Out, In] {
  priv step_fn : async (Int64, In) -> StepDecision[Out] noraise
}

///|
/// Advance this async driver by one step at timestamp `now_ms` with `input`.
pub async fn[Out, In] AsyncStepDriver::step(
  self : AsyncStepDriver[Out, In],
  now_ms : Int64,
  input : In,
) -> StepDecision[Out] noraise {
  (self.step_fn)(now_ms, input)
}

///|
/// Immutable, reusable, concurrent-fiber-safe async-effectful schedule policy producing
/// outputs `Out` from inputs `In` with async hooks (`tap_*_async`, `while_*_async`,
/// `modify_delay_async`).
pub struct AsyncSchedule[Out, In] {
  priv make_driver : () -> async (Int64, In) -> StepDecision[Out] noraise
}

///|
/// Construct an `AsyncSchedule[Out, In]` from a factory returning a fresh per-execution
/// async step closure.
pub fn[Out, In] AsyncSchedule::from_step(
  make : () -> async (Int64, In) -> StepDecision[Out] noraise,
) -> AsyncSchedule[Out, In] {
  { make_driver: make, }
}

///|
/// Lift a pure `StepSchedule[Out, In]` into an `AsyncSchedule[Out, In]`.
pub fn[Out, In] AsyncSchedule::from_schedule(
  schedule : StepSchedule[Out, In],
) -> AsyncSchedule[Out, In] {
  AsyncSchedule::from_step(() => {
    let driver = schedule.to_driver()
    (now_ms, input) => driver.step(now_ms, input)
  })
}

///|
/// Lift this pure `StepSchedule[Out, In]` into an `AsyncSchedule[Out, In]`.
pub fn[Out, In] StepSchedule::to_async(
  self : StepSchedule[Out, In],
) -> AsyncSchedule[Out, In] {
  AsyncSchedule::from_schedule(self)
}

///|
/// Instantiate a fresh stateful `AsyncStepDriver[Out, In]` for one independent execution.
pub fn[Out, In] AsyncSchedule::to_driver(
  self : AsyncSchedule[Out, In],
) -> AsyncStepDriver[Out, In] {
  { step_fn: (self.make_driver)(), }
}

///|
/// Instantiate a fresh stateful async step closure `(now_ms, input) -> StepDecision[Out]`
/// for manual stepping (Effect `Schedule.toStep` counterpart).
pub fn[Out, In] AsyncSchedule::to_step(
  self : AsyncSchedule[Out, In],
) -> async (Int64, In) -> StepDecision[Out] noraise {
  (self.make_driver)()
}

///|
/// Observe every input supplied to `self` via async effectful callback `f` without
/// altering decisions or delays. External cancellation or raised errors in `f` are
/// safely contained so the driver remains `noraise`.
pub fn[Out, In] AsyncSchedule::tap_input_async(
  self : AsyncSchedule[Out, In],
  f : async (In) -> Unit,
) -> AsyncSchedule[Out, In] {
  AsyncSchedule::from_step(() => {
    let driver = self.to_driver()
    async fn(now_ms : Int64, input : In) -> StepDecision[Out] noraise {
      if !@async.is_being_cancelled() {
        let _ = @async.handle_cancellation(() => f(input)) catch { _ => None }
      }
      driver.step(now_ms, input)
    }
  })
}

///|
/// Observe every continuing output produced by `self` via async effectful callback `f`
/// without altering decisions or delays.
pub fn[Out, In] AsyncSchedule::tap_output_async(
  self : AsyncSchedule[Out, In],
  f : async (Out) -> Unit,
) -> AsyncSchedule[Out, In] {
  AsyncSchedule::from_step(() => {
    let driver = self.to_driver()
    async fn(now_ms : Int64, input : In) -> StepDecision[Out] noraise {
      let decision = driver.step(now_ms, input)
      if decision is Continue(out, _) && !@async.is_being_cancelled() {
        let _ = @async.handle_cancellation(() => f(out)) catch { _ => None }
      }
      decision
    }
  })
}

///|
/// Continue recurring while async `predicate(input)` returns `true`, stopping otherwise
/// (including on cancellation or raised predicate errors).
pub fn[Out, In] AsyncSchedule::while_input_async(
  self : AsyncSchedule[Out, In],
  predicate : async (In) -> Bool,
) -> AsyncSchedule[Out, In] {
  AsyncSchedule::from_step(() => {
    let driver = self.to_driver()
    async fn(now_ms : Int64, input : In) -> StepDecision[Out] noraise {
      match driver.step(now_ms, input) {
        Continue(out, delay) =>
          if @async.is_being_cancelled() {
            Done(out)
          } else {
            let keep = match
              (@async.handle_cancellation(() => predicate(input)) catch {
                _ => None
              }) {
              Some(true) => !@async.is_being_cancelled()
              _ => false
            }
            if keep {
              Continue(out, delay)
            } else {
              Done(out)
            }
          }
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Continue recurring while async `predicate(output)` returns `true`, stopping otherwise
/// (including on cancellation or raised predicate errors).
pub fn[Out, In] AsyncSchedule::while_output_async(
  self : AsyncSchedule[Out, In],
  predicate : async (Out) -> Bool,
) -> AsyncSchedule[Out, In] {
  AsyncSchedule::from_step(() => {
    let driver = self.to_driver()
    async fn(now_ms : Int64, input : In) -> StepDecision[Out] noraise {
      match driver.step(now_ms, input) {
        Continue(out, delay) =>
          if @async.is_being_cancelled() {
            Done(out)
          } else {
            let keep = match
              (@async.handle_cancellation(() => predicate(out)) catch {
                _ => None
              }) {
              Some(true) => !@async.is_being_cancelled()
              _ => false
            }
            if keep {
              Continue(out, delay)
            } else {
              Done(out)
            }
          }
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Replace each continuing delay using async callback `f(output, delay_ms)`, clamped to `>= 0ms`.
/// Stops the schedule cleanly if `f` is cancelled or raises an error.
pub fn[Out, In] AsyncSchedule::modify_delay_async(
  self : AsyncSchedule[Out, In],
  f : async (Out, Int64) -> Int64,
) -> AsyncSchedule[Out, In] {
  AsyncSchedule::from_step(() => {
    let driver = self.to_driver()
    async fn(now_ms : Int64, input : In) -> StepDecision[Out] noraise {
      match driver.step(now_ms, input) {
        Continue(out, delay) =>
          if @async.is_being_cancelled() {
            Done(out)
          } else {
            match
              (@async.handle_cancellation(() => f(out, delay)) catch {
                _ => None
              }) {
              Some(next_delay) =>
                if @async.is_being_cancelled() {
                  Done(out)
                } else {
                  Continue(out, clamp_non_neg_i64(next_delay))
                }
              None => Done(out)
            }
          }
        Done(out) => Done(out)
      }
    }
  })
}

///|
/// Lift `self` to an `AsyncSchedule` and observe every input via async callback `f`.
pub fn[Out, In] StepSchedule::tap_input_async(
  self : StepSchedule[Out, In],
  f : async (In) -> Unit,
) -> AsyncSchedule[Out, In] {
  self.to_async().tap_input_async(f)
}

///|
/// Lift `self` to an `AsyncSchedule` and observe every continuing output via async callback `f`.
pub fn[Out, In] StepSchedule::tap_output_async(
  self : StepSchedule[Out, In],
  f : async (Out) -> Unit,
) -> AsyncSchedule[Out, In] {
  self.to_async().tap_output_async(f)
}

///|
/// Lift `self` to an `AsyncSchedule` that continues while async `predicate(input)` holds.
pub fn[Out, In] StepSchedule::while_input_async(
  self : StepSchedule[Out, In],
  predicate : async (In) -> Bool,
) -> AsyncSchedule[Out, In] {
  self.to_async().while_input_async(predicate)
}

///|
/// Lift `self` to an `AsyncSchedule` that continues while async `predicate(output)` holds.
pub fn[Out, In] StepSchedule::while_output_async(
  self : StepSchedule[Out, In],
  predicate : async (Out) -> Bool,
) -> AsyncSchedule[Out, In] {
  self.to_async().while_output_async(predicate)
}

///|
/// Lift `self` to an `AsyncSchedule` modifying each continuing delay via async callback `f`.
pub fn[Out, In] StepSchedule::modify_delay_async(
  self : StepSchedule[Out, In],
  f : async (Out, Int64) -> Int64,
) -> AsyncSchedule[Out, In] {
  self.to_async().modify_delay_async(f)
}
