/// - **Overlay**: higher-order — Deterministic `Clock`, priority-queued `TestClock`, `Schedule` algebra, and `SimRng`.

///|
/// Explicit injectable clock interface avoiding process-global wall-clock coupling.
pub(all) struct Clock {
  now_ms : () -> Int64
  advance_ms : (Int64) -> Unit
}

///|
/// Create a simple mutable fake `Clock` starting at `start_ms`.
pub fn Clock::fake(start_ms~ : Int64 = 0L) -> Clock {
  let cur : Ref[Int64] = { val: start_ms, }
  {
    now_ms: () => cur.val,
    advance_ms: delta => {
      if delta > 0L {
        cur.val = clock_saturating_add_i64(cur.val, delta)
      }
    },
  }
}

///|
/// Read the current timestamp in milliseconds from this clock.
#alias(current_time_millis)
pub fn Clock::now_ms(self : Clock) -> Int64 {
  (self.now_ms)()
}

///|
/// Advance this clock by `delta_ms` milliseconds.
pub fn Clock::advance_ms(self : Clock, delta_ms : Int64) -> Unit {
  (self.advance_ms)(delta_ms)
}

///|
/// Scheduled callback entry inside a deterministic `TestClock`.
pub struct ScheduledWaiter {
  waiter_id : UInt64
  wake_at_ms : Int64
  callback : () -> Unit
}

///|
let clock_i64_max : Int64 = 9223372036854775807L

///|
fn clock_saturating_add_i64(a : Int64, b : Int64) -> Int64 {
  if b > 0L && a > clock_i64_max - b {
    clock_i64_max
  } else {
    a + b
  }
}

///|
fn clock_saturating_sub_nonneg_i64(hi : Int64, lo : Int64) -> Int64 {
  if hi <= lo {
    0L
  } else if lo < 0L && hi > clock_i64_max + lo {
    clock_i64_max
  } else {
    hi - lo
  }
}

///|
/// Deterministic virtual clock with separated wall-clock and monotonic time,
/// plus priority-ordered waiters ordered by `(wake_at_ms, waiter_id)`.
/// Advancing time via `adjust` or `set_time` fires due callbacks at their exact virtual timestamps.
pub struct TestClock {
  priv mut current_ms : Int64
  priv mut monotonic_ms : Int64
  priv mut next_waiter_id : UInt64
  priv waiters : Array[ScheduledWaiter]
}

///|
/// Create a new `TestClock` initialized at wall-clock `start_ms` and monotonic `0ms`.
#alias(make)
pub fn TestClock::new(start_ms~ : Int64 = 0L) -> TestClock {
  { current_ms: start_ms, monotonic_ms: 0L, next_waiter_id: 1UL, waiters: [], }
}

///|
/// Return the current virtual wall-clock timestamp in milliseconds.
pub fn TestClock::now_ms(self : TestClock) -> Int64 {
  self.current_ms
}

///|
/// Return the strictly non-decreasing monotonic elapsed time in milliseconds.
pub fn TestClock::monotonic_ms(self : TestClock) -> Int64 {
  self.monotonic_ms
}

///|
/// Return the strictly non-decreasing monotonic elapsed time in nanoseconds (saturating at `Int64::MAX`).
pub fn TestClock::monotonic_nanos(self : TestClock) -> Int64 {
  if self.monotonic_ms > clock_i64_max / 1_000_000L {
    clock_i64_max
  } else {
    self.monotonic_ms * 1_000_000L
  }
}

///|
/// Schedule a callback to fire once virtual time reaches `now_ms() + delay_ms` (saturating at `Int64::MAX`).
/// Returns a deterministic `waiter_id` that can be cancelled via `cancel_waiter`.
pub fn TestClock::schedule_after(
  self : TestClock,
  delay_ms : Int64,
  callback : () -> Unit,
) -> UInt64 {
  let id = self.next_waiter_id
  self.next_waiter_id = self.next_waiter_id + 1UL
  let effective_delay = if delay_ms < 0L { 0L } else { delay_ms }
  let wake_at = clock_saturating_add_i64(self.current_ms, effective_delay)
  self.waiters.push({ waiter_id: id, wake_at_ms: wake_at, callback, })
  id
}

///|
/// Cancel a scheduled waiter by `waiter_id`. Returns `true` if found and removed.
pub fn TestClock::cancel_waiter(self : TestClock, waiter_id : UInt64) -> Bool {
  let mut idx = -1
  for i in 0..<self.waiters.length() {
    if self.waiters[i].waiter_id == waiter_id {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.waiters.remove(idx))
    true
  } else {
    false
  }
}

///|
/// Advance virtual wall and monotonic time by `delta_ms` (guarded against `Int64` overflow),
/// firing every due waiter in strict `(wake_at_ms, waiter_id)` order. Returns the number of callbacks fired.
pub fn TestClock::adjust(self : TestClock, delta_ms : Int64) -> Int32 {
  if delta_ms <= 0L {
    return self.drain_due_until(self.current_ms)
  }
  let target = clock_saturating_add_i64(self.current_ms, delta_ms)
  let fired = self.drain_due_until(target)
  if target > self.current_ms {
    let step = clock_saturating_sub_nonneg_i64(target, self.current_ms)
    self.monotonic_ms = clock_saturating_add_i64(self.monotonic_ms, step)
    self.current_ms = target
  }
  fired
}

///|
/// Set virtual wall-clock time to `target_ms`. Moving forward advances monotonic time
/// and fires every due waiter up to `target_ms`. Moving backward updates wall-clock time
/// without rewinding monotonic time.
pub fn TestClock::set_time(self : TestClock, target_ms : Int64) -> Int32 {
  if target_ms < self.current_ms {
    self.current_ms = target_ms
    return 0
  }
  let fired = self.drain_due_until(target_ms)
  if target_ms > self.current_ms {
    let step = clock_saturating_sub_nonneg_i64(target_ms, self.current_ms)
    self.monotonic_ms = clock_saturating_add_i64(self.monotonic_ms, step)
    self.current_ms = target_ms
  }
  fired
}

///|
/// Pop and fire the single earliest waiter whose `wake_at_ms <= target_ms`
/// (ordered by `(wake_at_ms, waiter_id)`), advancing virtual wall and monotonic
/// time to that waiter's exact `wake_at_ms` before invoking its callback.
/// Returns `true` if a waiter fired, or `false` when no waiter is due.
pub fn TestClock::step_next_due(self : TestClock, target_ms : Int64) -> Bool {
  let mut best_idx = -1
  for i in 0..<self.waiters.length() {
    let w = self.waiters[i]
    if w.wake_at_ms <= target_ms {
      if best_idx < 0 {
        best_idx = i
      } else {
        let best = self.waiters[best_idx]
        if w.wake_at_ms < best.wake_at_ms ||
          (w.wake_at_ms == best.wake_at_ms && w.waiter_id < best.waiter_id) {
          best_idx = i
        }
      }
    }
  }
  if best_idx < 0 {
    return false
  }
  let w = self.waiters.remove(best_idx)
  if w.wake_at_ms > self.current_ms {
    let step = clock_saturating_sub_nonneg_i64(w.wake_at_ms, self.current_ms)
    self.monotonic_ms = clock_saturating_add_i64(self.monotonic_ms, step)
    self.current_ms = w.wake_at_ms
  }
  (w.callback)()
  true
}

///|
/// Update virtual wall-clock time to `target_ms` without firing waiters.
/// Moving forward advances monotonic time; moving backward leaves monotonic time unchanged.
pub fn TestClock::set_time_only(self : TestClock, target_ms : Int64) -> Unit {
  if target_ms > self.current_ms {
    let step = clock_saturating_sub_nonneg_i64(target_ms, self.current_ms)
    self.monotonic_ms = clock_saturating_add_i64(self.monotonic_ms, step)
  }
  self.current_ms = target_ms
}

///|
fn TestClock::drain_due_until(self : TestClock, target_ms : Int64) -> Int32 {
  let mut fired = 0
  while self.step_next_due(target_ms) {
    fired = fired + 1
  }
  fired
}

///|
/// Return the number of pending un-fired waiters registered on this `TestClock`.
pub fn TestClock::pending_count(self : TestClock) -> Int32 {
  self.waiters.length()
}

///|
/// Expose this `TestClock` as a `Clock` value whose `advance_ms` calls `adjust`.
pub fn TestClock::as_clock(self : TestClock) -> Clock {
  {
    now_ms: () => self.now_ms(),
    advance_ms: delta => ignore(self.adjust(delta)),
  }
}

///|
/// Pure composable retry/backoff schedule algebra inspired by Effect v4 `Schedule`.
#derive(Eq, @debug.Debug)
pub(all) enum Schedule {
  Recurs(Int32)
  Spaced(Int64)
  Exponential(Int64, Double, Int64)
  Jittered(Schedule, Double)
  Union(Schedule, Schedule)
  Intersect(Schedule, Schedule)
  AndThen(Schedule, Schedule)
}

///|
pub impl Show for Schedule with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Schedule with Show::{output}

///|
/// Retry up to `max_attempts` times with `0ms` delay.
pub fn Schedule::recurs(max_attempts : Int32) -> Schedule {
  Recurs(if max_attempts < 0 { 0 } else { max_attempts })
}

///|
/// Repeat forever with a fixed `interval_ms` delay between attempts.
pub fn Schedule::spaced(interval_ms : Int64) -> Schedule {
  Spaced(if interval_ms < 0L { 0L } else { interval_ms })
}

///|
/// Repeat forever with exponential backoff `base_ms * factor^attempt`, capped at `max_ms`.
pub fn Schedule::exponential(
  base_ms : Int64,
  factor : Double,
  max_ms : Int64,
) -> Schedule {
  let b = if base_ms < 0L { 0L } else { base_ms }
  // `!(x >= 1.0)` also maps `NaN` to the neutral factor `1.0`.
  let f = if !(factor >= 1.0) { 1.0 } else { factor }
  let m = if max_ms < b { b } else { max_ms }
  Exponential(b, f, m)
}

///|
/// Apply deterministic jitter scaled by `ratio` in `[0.0, 1.0]` around `self`'s delay.
pub fn Schedule::jittered(self : Schedule, ratio : Double) -> Schedule {
  let clamped = if !(ratio >= 0.0) {
    0.0
  } else if ratio > 1.0 {
    1.0
  } else {
    ratio
  }
  Jittered(self, clamped)
}

///|
/// Continue while either schedule continues, picking the shorter delay when both continue.
pub fn Schedule::union(self : Schedule, other : Schedule) -> Schedule {
  Union(self, other)
}

///|
/// Continue while both schedules continue, picking the longer delay.
pub fn Schedule::intersect(self : Schedule, other : Schedule) -> Schedule {
  Intersect(self, other)
}

///|
/// Run `self` until exhausted, then continue with `other`.
pub fn Schedule::and_then(self : Schedule, other : Schedule) -> Schedule {
  AndThen(self, other)
}

///|
fn Schedule::finite_length(self : Schedule) -> Int32? {
  match self {
    Recurs(n) => Some(n)
    Spaced(_) | Exponential(_, _, _) => None
    Jittered(inner, _) => inner.finite_length()
    Union(a, b) =>
      match (a.finite_length(), b.finite_length()) {
        (Some(na), Some(nb)) => Some(if na >= nb { na } else { nb })
        _ => None
      }
    Intersect(a, b) =>
      match (a.finite_length(), b.finite_length()) {
        (Some(na), Some(nb)) => Some(if na <= nb { na } else { nb })
        (Some(na), None) => Some(na)
        (None, Some(nb)) => Some(nb)
        (None, None) => None
      }
    AndThen(a, b) =>
      match (a.finite_length(), b.finite_length()) {
        (Some(na), Some(nb)) =>
          Some(if na > 2147483647 - nb { 2147483647 } else { na + nb })
        _ => None
      }
  }
}

///|
/// Compute the delay in milliseconds for zero-based `attempt`, or `None` if exhausted.
/// `rng_unit` in `[0.0, 1.0]` supplies deterministic entropy for `Jittered`.
pub fn Schedule::delay_for(
  self : Schedule,
  attempt : Int32,
  rng_unit~ : Double = 0.5,
) -> Int64? {
  if attempt < 0 {
    return None
  }
  match self {
    Recurs(n) => if attempt < n { Some(0L) } else { None }
    Spaced(ms) => Some(ms)
    Exponential(base_ms, factor, max_ms) => {
      let mut d = base_ms.to_double()
      let max_d = max_ms.to_double()
      let mut k = 0
      while k < attempt && d < max_d {
        let next = d * factor
        // A zero base or a unit factor never grows: stop instead of spinning
        // `attempt` times (which is up to `Int32::MAX` iterations).
        if !(next > d) {
          break
        }
        d = next
        k = k + 1
      }
      if d > max_d {
        Some(max_ms)
      } else {
        Some(d.to_int64())
      }
    }
    Jittered(inner, ratio) =>
      match inner.delay_for(attempt, rng_unit~) {
        None => None
        Some(base) => {
          let u = if !(rng_unit >= 0.0) {
            0.0
          } else if rng_unit > 1.0 {
            1.0
          } else {
            rng_unit
          }
          // Scale in [1 - ratio, 1 + ratio] centered at u = 0.5
          let mult = 1.0 + (u * 2.0 - 1.0) * ratio
          let adjusted = (base.to_double() * mult).to_int64()
          Some(if adjusted < 0L { 0L } else { adjusted })
        }
      }
    Union(a, b) =>
      match (a.delay_for(attempt, rng_unit~), b.delay_for(attempt, rng_unit~)) {
        (Some(da), Some(db)) => Some(if da <= db { da } else { db })
        (Some(da), None) => Some(da)
        (None, Some(db)) => Some(db)
        (None, None) => None
      }
    Intersect(a, b) =>
      match (a.delay_for(attempt, rng_unit~), b.delay_for(attempt, rng_unit~)) {
        (Some(da), Some(db)) => Some(if da >= db { da } else { db })
        _ => None
      }
    AndThen(a, b) =>
      match a.delay_for(attempt, rng_unit~) {
        Some(da) => Some(da)
        None =>
          match a.finite_length() {
            Some(na) => b.delay_for(attempt - na, rng_unit~)
            None => None
          }
      }
  }
}

///|
/// Deterministic SplitMix64 PRNG for seeded concurrency simulation testing (DST).
pub struct SimRng {
  priv mut state : UInt64
}

///|
/// Create a new `SimRng` from an explicit 64-bit seed.
#alias(make)
pub fn SimRng::new(seed : UInt64) -> SimRng {
  { state: seed, }
}

///|
/// Generate the next deterministic `UInt64`.
pub fn SimRng::next_u64(self : SimRng) -> UInt64 {
  self.state = self.state + 0x9E3779B97F4A7C15UL
  let mut z = self.state
  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL
  z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL
  z ^ (z >> 31)
}

///|
/// Generate a deterministic integer in `[0, bound)`. Returns `0` when `bound <= 1`.
pub fn SimRng::next_int(self : SimRng, bound : Int32) -> Int32 {
  if bound <= 1 {
    return 0
  }
  (self.next_u64() % bound.to_uint64()).to_int()
}

///|
/// Generate a deterministic `Double` in `[0.0, 1.0)`.
pub fn SimRng::next_double(self : SimRng) -> Double {
  let top = self.next_u64() >> 11
  top.to_double() / 9007199254740992.0
}

///|
/// Return `true` with probability `bps / 10000` (basis points).
pub fn SimRng::chance_bps(self : SimRng, bps : Int32) -> Bool {
  if bps <= 0 {
    return false
  }
  if bps >= 10000 {
    return true
  }
  self.next_int(10000) < bps
}

///|
/// Return the current clock time in nanoseconds since the clock's epoch. This `Clock` has a
/// single millisecond time source, so the wall-clock and monotonic readings coincide and the
/// value is always a multiple of `1_000_000`.
#alias(monotonic_time_nanos)
pub fn Clock::current_time_nanos(self : Clock) -> Int64 {
  let ms = (self.now_ms)()
  // Saturate instead of wrapping for timestamps beyond ~292 years of nanoseconds.
  if ms > clock_i64_max / 1_000_000L {
    clock_i64_max
  } else if ms < -(clock_i64_max / 1_000_000L) {
    -clock_i64_max
  } else {
    ms * 1_000_000L
  }
}
