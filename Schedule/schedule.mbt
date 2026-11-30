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
/// Instantiate a fresh stateful `StepDriver[Out, In]` for one independent execution.
pub fn[Out, In] StepSchedule::to_driver(
  self : StepSchedule[Out, In],
) -> StepDriver[Out, In] {
  { step_fn: (self.make_driver)(), }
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
      let mut prev_delay_ms = 0L
      (now_ms, input) => {
        let start = match start_ms {
          Some(s) => s
          None => {
            start_ms = Some(now_ms)
            now_ms
          }
        }
        attempt = attempt + 1
        let elapsed_ms = if now_ms >= start { now_ms - start } else { 0L }
        let meta : StepMetadata = {
          attempt,
          elapsed_ms,
          previous_delay_ms: prev_delay_ms,
        }
        let decision = inner(input, meta)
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
/// Recur forever with a fixed `interval_ms` delay after each action completes.
/// Negative intervals clamp to `0ms`.
pub fn[In] StepSchedule::spaced(interval_ms : Int64) -> StepSchedule[Int32, In] {
  let delay = clamp_non_neg_i64(interval_ms)
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => Continue(meta.attempt - 1, delay)
  })
}

///|
/// Recur on a fixed wall-clock cadence of `interval_ms`, subtracting action runtime
/// from the next wait. If an action overruns an entire window, the next step runs
/// immediately (`0ms`) without replaying missed ticks.
pub fn[In] StepSchedule::fixed(interval_ms : Int64) -> StepSchedule[Int32, In] {
  let window = clamp_non_neg_i64(interval_ms)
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
        last_run_ms = now_ms + window
        return Continue(out, window)
      }
      let running_behind = now_ms > last_run_ms + window
      if running_behind {
        last_run_ms = now_ms
        Continue(out, 0L)
      } else {
        let elapsed = if now_ms >= start_ms { now_ms - start_ms } else { 0L }
        let rem = elapsed % window
        let boundary = window - rem
        let delay = if boundary == 0L { window } else { boundary }
        last_run_ms = now_ms + delay
        Continue(out, delay)
      }
    }
  })
}

///|
/// Divide the timeline into `interval_ms`-wide windows starting at the first step
/// and sleep until the next window boundary on every recurrence.
pub fn[In] StepSchedule::windowed(
  interval_ms : Int64,
) -> StepSchedule[Int32, In] {
  let window = clamp_non_neg_i64(interval_ms)
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      let out = meta.attempt - 1
      if window == 0L {
        Continue(out, 0L)
      } else {
        let rem = meta.elapsed_ms % window
        let boundary = window - rem
        let delay = if boundary == 0L { window } else { boundary }
        Continue(out, delay)
      }
    }
  })
}

///|
/// Recur forever with exponential backoff `base_ms * factor^(attempt - 1)`,
/// optionally capped at `max_ms`. Outputs each computed delay in milliseconds.
pub fn[In] StepSchedule::exponential(
  base_ms : Int64,
  factor~ : Double = 2.0,
  max_ms? : Int64,
) -> StepSchedule[Int64, In] {
  let base = clamp_non_neg_i64(base_ms)
  let safe_factor = if factor != factor || factor < 0.0 { 0.0 } else { factor }
  let cap = match max_ms {
    Some(m) => clamp_non_neg_i64(m)
    None => max_safe_double_i64
  }
  let cap_double = cap.to_double()
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      let mut d = base.to_double()
      if d > cap_double {
        d = cap_double
      } else {
        let mut k = 1
        while k < meta.attempt && d < cap_double && d > 0.0 {
          d = d * safe_factor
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
/// Recur forever with Fibonacci backoff starting from `one_ms` (`one, one, 2*one, 3*one, 5*one, ...`),
/// optionally capped at `max_ms`. Outputs each computed delay in milliseconds.
pub fn[In] StepSchedule::fibonacci(
  one_ms : Int64,
  max_ms? : Int64,
) -> StepSchedule[Int64, In] {
  let one = clamp_non_neg_i64(one_ms)
  StepSchedule::from_step(() => {
    let mut a = 0L
    let mut b = one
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
/// Recur forever with linear backoff `base_ms * attempt` (`base, 2*base, 3*base, ...`),
/// optionally capped at `max_ms`. Outputs each computed delay in milliseconds.
pub fn[In] StepSchedule::linear(
  base_ms : Int64,
  max_ms? : Int64,
) -> StepSchedule[Int64, In] {
  let base = clamp_non_neg_i64(base_ms)
  StepSchedule::from_step_with_metadata(() => {
    (_input, meta) => {
      let n = meta.attempt.to_int64()
      let raw = if base == 0L || n <= 0L {
        0L
      } else if n > max_delay_i64 / base {
        max_delay_i64
      } else {
        base * n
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
pub fn[Out, Out2, In] StepSchedule::as_value(
  self : StepSchedule[Out, In],
  value : Out2,
) -> StepSchedule[Out2, In] {
  self.map(_ => value)
}

///|
/// Accumulate continuing outputs of `self` starting from `initial` using `f`.
/// Each execution driver maintains its own isolated accumulator.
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
/// Cap every continuing delay of `self` to at most `cap_ms` milliseconds.
pub fn[Out, In] StepSchedule::max_delay(
  self : StepSchedule[Out, In],
  cap_ms : Int64,
) -> StepSchedule[Out, In] {
  let limit = clamp_non_neg_i64(cap_ms)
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
/// Union two schedules: continue while EITHER continues, waiting for the minimum
/// delay among active branches and outputting `(Out1?, Out2?)`.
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
/// Run `self` until it terminates, then seamlessly fail over to `other` starting
/// at the transition timestamp.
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
/// Stop `self` once elapsed time since the first step exceeds `max_elapsed_ms`.
pub fn[Out, In] StepSchedule::up_to(
  self : StepSchedule[Out, In],
  max_elapsed_ms : Int64,
) -> StepSchedule[Out, In] {
  let limit = clamp_non_neg_i64(max_elapsed_ms)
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
/// is at least `quiet_ms` milliseconds.
pub fn[Out, In] StepSchedule::reset_after(
  self : StepSchedule[Out, In],
  quiet_ms : Int64,
) -> StepSchedule[Out, In] {
  let threshold = clamp_non_neg_i64(quiet_ms)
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
        now = if delay > max_delay_i64 - now {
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
