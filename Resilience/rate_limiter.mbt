/// - **Overlay**: raii-async — Token-bucket and sliding-window `RateLimiter` plus bounded-memory `KeyedRateLimiter[K]`.

///|
/// Rate-limiting algorithm configuration.
/// - `TokenBucket`: continuous refill up to `capacity` tokens at `refill_per_sec`.
/// - `SlidingWindow`: allows at most `max_requests` permits within any rolling `window_ms`.
#derive(Eq, @debug.Debug)
pub(all) enum RateLimitPolicy {
  TokenBucket(capacity~ : Int32, refill_per_sec~ : Double)
  SlidingWindow(max_requests~ : Int32, window_ms~ : Int64)
}

///|
pub impl Show for RateLimitPolicy with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend RateLimitPolicy with Show::{output}

///|
/// Construct a `RateLimitPolicy::SlidingWindow` using a duration value for `window`.
pub fn[D : @Concurrent.ToDuration] RateLimitPolicy::sliding_window(
  max_requests~ : Int32,
  window~ : D,
) -> RateLimitPolicy {
  SlidingWindow(max_requests~, window_ms=to_duration_ms(window))
}

///|
/// Construct a `RateLimitPolicy::TokenBucket` with `capacity` and `refill_per_sec`.
pub fn RateLimitPolicy::token_bucket(
  capacity~ : Int32,
  refill_per_sec~ : Double,
) -> RateLimitPolicy {
  TokenBucket(capacity~, refill_per_sec~)
}

///|
/// Algorithm mode for Effect-v4-style `RateLimiter::consume` and `RateLimiterMemoryStore`.
#derive(Eq, @debug.Debug)
pub(all) enum RateLimitAlgorithm {
  FixedWindow
  TokenBucket
}

///|
pub impl Show for RateLimitAlgorithm with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend RateLimitAlgorithm with Show::{output}

///|
/// Exceeded-limit handling policy for `RateLimiter::consume`.
/// - `Delay`: succeed with a `RateLimitConsumeResult` carrying the required `delay`.
/// - `Fail`: reject immediately with `RateLimitExceededError`.
#derive(Eq, @debug.Debug)
pub(all) enum RateLimitOnExceeded {
  Delay
  Fail
}

///|
pub impl Show for RateLimitOnExceeded with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend RateLimitOnExceeded with Show::{output}

///|
/// Metadata returned by `RateLimiter::consume` and `RateLimiterMemoryStore::consume`.
#derive(Eq, @debug.Debug)
pub(all) struct RateLimitConsumeResult {
  delay : @Concurrent.Duration
  limit : Int32
  remaining : Int32
  reset_after : @Concurrent.Duration
}

///|
pub impl Show for RateLimitConsumeResult with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend RateLimitConsumeResult with Show::{output}

///|
/// Error returned when a rate-limit check fails in `RateLimitOnExceeded::Fail` mode.
#derive(Eq, @debug.Debug)
pub(all) struct RateLimitExceededError {
  key : String
  retry_after : @Concurrent.Duration
  limit : Int32
  remaining : Int32
}

///|
pub impl Show for RateLimitExceededError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend RateLimitExceededError with Show::{output}

///|
/// Single-key rate limiter supporting Token Bucket, O(1)-amortized `@deque.Deque`
/// Sliding Window, and Fixed Window policies.
pub struct RateLimiter {
  priv policy : RateLimitPolicy
  priv clock : @Concurrent.Clock
  priv async_clock : @Async.AsyncClock?
  priv mut tokens : Double
  priv mut last_refill_ms : Int64
  priv timestamps : @deque.Deque[Int64]
  priv rejection_listeners : Array[(Int32, Int64) -> Unit]
  priv fixed_window_cfg : (Int32, Int64)?
  priv mut fixed_window_start_ms : Int64
  priv mut fixed_window_count : Int32
  priv mut fixed_window_reset_at_ms : Int64
}

///|
/// Construct a new `RateLimiter` enforcing `policy`.
/// Optionally accepts a deterministic `clock` and/or `async_clock`; when `async_clock` is
/// supplied without `clock`, its underlying `@Concurrent.Clock` is used automatically.
#alias(make)
pub fn RateLimiter::new(
  policy : RateLimitPolicy,
  clock? : @Concurrent.Clock,
  async_clock? : @Async.AsyncClock,
) -> RateLimiter {
  let clk = match clock {
    Some(c) => c
    None =>
      match async_clock {
        Some(ac) => ac.as_clock()
        None => default_clock()
      }
  }
  let now = clk.now_ms()
  let initial_tokens = match policy {
    TokenBucket(capacity~, ..) =>
      if capacity < 0 {
        0.0
      } else {
        capacity.to_double()
      }
    SlidingWindow(..) => 0.0
  }
  {
    policy,
    clock: clk,
    async_clock,
    tokens: initial_tokens,
    last_refill_ms: now,
    timestamps: @deque.Deque([]),
    rejection_listeners: [],
    fixed_window_cfg: None,
    fixed_window_start_ms: now,
    fixed_window_count: 0,
    fixed_window_reset_at_ms: now,
  }
}

///|
/// Construct a fixed-window `RateLimiter` permitting at most `limit` permits
/// per aligned `window` duration.
pub fn[D : @Concurrent.ToDuration] RateLimiter::fixed_window(
  limit~ : Int32,
  window~ : D,
  clock? : @Concurrent.Clock,
  async_clock? : @Async.AsyncClock,
) -> RateLimiter {
  let clk = match clock {
    Some(c) => c
    None =>
      match async_clock {
        Some(ac) => ac.as_clock()
        None => default_clock()
      }
  }
  let now = clk.now_ms()
  let lim = if limit < 0 { 0 } else { limit }
  let raw_win = to_duration_ms(window)
  let win_ms = if raw_win < 1L { 1L } else { raw_win }
  {
    policy: SlidingWindow(max_requests=lim, window_ms=win_ms),
    clock: clk,
    async_clock,
    tokens: 0.0,
    last_refill_ms: now,
    timestamps: @deque.Deque([]),
    rejection_listeners: [],
    fixed_window_cfg: Some((lim, win_ms)),
    fixed_window_start_ms: now,
    fixed_window_count: 0,
    fixed_window_reset_at_ms: now,
  }
}

///|
/// Register a listener invoked synchronously with `(permits, retry_after_ms)`
/// whenever a permit acquisition is rejected.
pub fn RateLimiter::on_rejected(
  self : RateLimiter,
  listener : (Int32, Int64) -> Unit,
) -> Unit {
  self.rejection_listeners.push(listener)
}

///|
fn RateLimiter::notify_rejected(
  self : RateLimiter,
  permits : Int32,
  retry_after_ms : Int64,
) -> Unit {
  if self.rejection_listeners.is_empty() {
    return
  }
  let snapshot = self.rejection_listeners.copy()
  for listener in snapshot {
    listener(permits, retry_after_ms)
  }
}

///|
fn RateLimiter::refill_or_prune(self : RateLimiter, now : Int64) -> Unit {
  match self.fixed_window_cfg {
    Some((lim, win_ms)) => {
      if now >= self.fixed_window_start_ms + win_ms {
        let elapsed = now - self.fixed_window_start_ms
        let steps = elapsed / win_ms
        let drained = steps * lim.to_int64()
        let rem_count = self.fixed_window_count.to_int64() - drained
        if rem_count <= 0L {
          self.fixed_window_start_ms = now
          self.fixed_window_count = 0
          self.fixed_window_reset_at_ms = now
        } else {
          self.fixed_window_start_ms = self.fixed_window_start_ms +
            steps * win_ms
          self.fixed_window_count = rem_count.to_int()
        }
      }
      return
    }
    None => ()
  }
  match self.policy {
    TokenBucket(capacity~, refill_per_sec~) => {
      let cap = if capacity < 0 { 0.0 } else { capacity.to_double() }
      let rate = if refill_per_sec < 0.0 { 0.0 } else { refill_per_sec }
      if now > self.last_refill_ms {
        let elapsed_ms = (now - self.last_refill_ms).to_double()
        let added = elapsed_ms * rate / 1000.0
        self.tokens = self.tokens + added
        if self.tokens > cap {
          self.tokens = cap
        }
        self.last_refill_ms = now
      }
    }
    SlidingWindow(window_ms~, ..) => {
      let win = if window_ms < 0L { 0L } else { window_ms }
      let cutoff = now - win
      while self.timestamps.front() is Some(ts) && ts <= cutoff {
        ignore(self.timestamps.pop_front())
      }
    }
  }
}

///|
fn RateLimiter::max_permits(self : RateLimiter) -> Int32 {
  match self.fixed_window_cfg {
    Some((lim, _)) => lim
    None =>
      match self.policy {
        TokenBucket(capacity~, ..) => if capacity < 0 { 0 } else { capacity }
        SlidingWindow(max_requests~, ..) =>
          if max_requests < 0 {
            0
          } else {
            max_requests
          }
      }
  }
}

///|
fn RateLimiter::retry_after_ms_at(
  self : RateLimiter,
  now : Int64,
  permits : Int32,
) -> Int64 {
  if permits <= 0 {
    return 0L
  }
  if permits > self.max_permits() {
    return -1L
  }
  match self.fixed_window_cfg {
    Some((lim, win_ms)) =>
      if self.fixed_window_count + permits <= lim {
        return 0L
      } else {
        let diff = self.fixed_window_start_ms + win_ms - now
        return if diff < 1L { 1L } else { diff }
      }
    None => ()
  }
  match self.policy {
    TokenBucket(refill_per_sec~, ..) => {
      let need = permits.to_double()
      if self.tokens >= need {
        0L
      } else if refill_per_sec <= 0.0 {
        -1L
      } else {
        let deficit = need - self.tokens
        let wait_ms = (deficit * 1000.0 / refill_per_sec).ceil().to_int64()
        if wait_ms < 1L {
          1L
        } else {
          wait_ms
        }
      }
    }
    SlidingWindow(max_requests~, window_ms~) => {
      let cur_len = self.timestamps.length()
      if cur_len + permits <= max_requests {
        0L
      } else {
        let evict_needed = cur_len + permits - max_requests
        let idx = evict_needed - 1
        match self.timestamps.get(idx) {
          Some(ts) => {
            let win = if window_ms < 0L { 0L } else { window_ms }
            let wake_at = ts + win
            let diff = wake_at - now
            if diff < 1L {
              1L
            } else {
              diff
            }
          }
          None => -1L
        }
      }
    }
  }
}

///|
/// Return the estimated milliseconds until `permits` can be acquired (`0L` if available now).
/// Returns `-1L` if `permits` exceeds the policy's maximum capacity or refill rate is zero.
pub fn RateLimiter::retry_after_ms(
  self : RateLimiter,
  permits~ : Int32 = 1,
) -> Int64 {
  if permits <= 0 {
    return 0L
  }
  if permits > self.max_permits() {
    return -1L
  }
  let now = self.clock.now_ms()
  self.refill_or_prune(now)
  self.retry_after_ms_at(now, permits)
}

///|
/// Attempt to acquire `permits` immediately without suspending.
/// Returns `true` if granted, `false` if rate-limited.
pub fn RateLimiter::try_acquire(
  self : RateLimiter,
  permits~ : Int32 = 1,
) -> Bool {
  if permits <= 0 {
    return true
  }
  let now = self.clock.now_ms()
  self.refill_or_prune(now)
  let granted = match self.fixed_window_cfg {
    Some((lim, _win_ms)) =>
      if self.fixed_window_count + permits <= lim {
        self.fixed_window_count = self.fixed_window_count + permits
        true
      } else {
        false
      }
    None =>
      match self.policy {
        TokenBucket(..) => {
          let need = permits.to_double()
          if self.tokens >= need {
            self.tokens = self.tokens - need
            true
          } else {
            false
          }
        }
        SlidingWindow(max_requests~, ..) =>
          if self.timestamps.length() + permits <= max_requests {
            for _ in 0..<permits {
              self.timestamps.push_back(now)
            }
            true
          } else {
            false
          }
      }
  }
  if !granted {
    self.notify_rejected(permits, self.retry_after_ms_at(now, permits))
  }
  granted
}

///|
/// Suspend cancellably until `permits` can be acquired, using `async_clock` (or the
/// limiter's configured `async_clock`, falling back to `@async.sleep`) for waiting.
/// Returns `true` once acquired, or `false` if cancelled or impossible (`permits > capacity`).
pub async fn RateLimiter::acquire_async(
  self : RateLimiter,
  permits~ : Int32 = 1,
  async_clock? : @Async.AsyncClock,
) -> Bool noraise {
  if permits <= 0 {
    return true
  }
  if permits > self.max_permits() {
    self.notify_rejected(permits, -1L)
    return false
  }
  let eff_aclk : @Async.AsyncClock? = match async_clock {
    Some(c) => Some(c)
    None => self.async_clock
  }
  for ;; {
    if self.try_acquire(permits~) {
      return true
    }
    if @async.is_being_cancelled() {
      return false
    }
    let wait_ms = self.retry_after_ms(permits~)
    if wait_ms < 0L {
      return false
    }
    let slept = match eff_aclk {
      Some(ac) => ac.sleep_ms(if wait_ms <= 0L { 1L } else { wait_ms })
      None => {
        let sleep_ms = if wait_ms <= 0L {
          1
        } else if wait_ms > 1000L {
          1000
        } else {
          wait_ms.to_int()
        }
        (@async.handle_cancellation(() => @async.sleep(sleep_ms)) catch {
          _ => None
        })
        is Some(_)
      }
    }
    if !slept {
      return false
    }
  }
}

///|
/// Acquire `permits` cancellably and then execute `body`.
/// Returns `Interrupted` if cancelled while waiting or executing, or `Defect` if
/// `permits` exceeds the policy's capacity.
pub async fn[A, E] RateLimiter::with_limit(
  self : RateLimiter,
  body : async () -> @Concurrent.Outcome[A, E],
  permits~ : Int32 = 1,
) -> @Concurrent.Outcome[A, E] noraise {
  if permits > self.max_permits() {
    self.notify_rejected(permits, -1L)
    return @Concurrent.Outcome::Defect({
      message: "requested permits (\{permits}) exceed rate limiter capacity (\{self.max_permits()})",
      location: "RateLimiter::with_limit",
    })
  }
  let ok = self.acquire_async(permits~)
  if !ok {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("rate limiter acquire cancelled"),
    )
  }
  match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "rate limiter body raised: \{@debug.to_string(err)}",
            location: "RateLimiter::with_limit",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("rate limiter body cancelled"),
      )
  }
}

///|
/// Wrap an `@Async.Task[A, E]` with rate-limit protection acquiring `permits` before execution.
pub fn[A, E] RateLimiter::protect_task(
  self : RateLimiter,
  task : @Async.Task[A, E],
  permits~ : Int32 = 1,
) -> @Async.Task[A, E] {
  @Async.Task::make(() => {
    if permits > self.max_permits() {
      self.notify_rejected(permits, -1L)
      return @Concurrent.Exit::die({
        message: "requested permits (\{permits}) exceed rate limiter capacity (\{self.max_permits()})",
        location: "RateLimiter::protect_task",
      })
    }
    let ok = self.acquire_async(permits~)
    if !ok {
      return @Concurrent.Exit::interrupt(
        UserRequested("rate limiter acquire cancelled"),
      )
    }
    task.run()
  })
}

///|
fn RateLimiter::remaining_permits_now(self : RateLimiter) -> Int32 {
  match self.fixed_window_cfg {
    Some((lim, _)) => {
      let rem = lim - self.fixed_window_count
      if rem < 0 {
        0
      } else {
        rem
      }
    }
    None =>
      match self.policy {
        TokenBucket(..) => {
          let rem = self.tokens.floor().to_int()
          if rem < 0 {
            0
          } else {
            rem
          }
        }
        SlidingWindow(max_requests~, ..) => {
          let rem = max_requests - self.timestamps.length()
          if rem < 0 {
            0
          } else {
            rem
          }
        }
      }
  }
}

///|
fn RateLimiter::reset_after_ms_at(self : RateLimiter, now : Int64) -> Int64 {
  match self.fixed_window_cfg {
    Some((_lim, win_ms)) => {
      let diff = self.fixed_window_start_ms + win_ms - now
      if diff < 0L {
        0L
      } else {
        diff
      }
    }
    None =>
      match self.policy {
        TokenBucket(capacity~, refill_per_sec~) => {
          let cap = if capacity < 0 { 0.0 } else { capacity.to_double() }
          let deficit = cap - self.tokens
          if deficit <= 0.0 {
            0L
          } else if refill_per_sec <= 0.0 {
            -1L
          } else {
            (deficit * 1000.0 / refill_per_sec).ceil().to_int64()
          }
        }
        SlidingWindow(window_ms~, ..) =>
          match self.timestamps.front() {
            Some(ts) => {
              let win = if window_ms < 0L { 0L } else { window_ms }
              let diff = ts + win - now
              if diff < 0L {
                0L
              } else {
                diff
              }
            }
            None => 0L
          }
      }
  }
}

///|
/// Effect-v4-style permit consumption returning rich `RateLimitConsumeResult` metadata
/// (`delay`, `limit`, `remaining`, `reset_after`) or `RateLimitExceededError` in `Fail` mode.
/// In `Delay` mode, reserves quota upfront (allowing `remaining` to go negative and
/// scheduling oversized requests cleanly behind already-queued reservations).
pub fn RateLimiter::consume(
  self : RateLimiter,
  permits~ : Int32 = 1,
  on_exceeded~ : RateLimitOnExceeded = Fail,
) -> Result[RateLimitConsumeResult, RateLimitExceededError] {
  let lim = self.max_permits()
  let now = self.clock.now_ms()
  self.refill_or_prune(now)
  if permits <= 0 {
    let reset_ms = self.reset_after_ms_at(now)
    let reset_after = if reset_ms < 0L {
      @Concurrent.Duration::Infinity
    } else {
      @Concurrent.Duration::millis(reset_ms)
    }
    return Ok({
      delay: @Concurrent.Duration::zero(),
      limit: lim,
      remaining: self.remaining_permits_now(),
      reset_after,
    })
  }
  // FixedWindow upfront reservation & Fail/Delay semantics
  if self.fixed_window_cfg is Some((fw_lim, win_ms)) {
    if fw_lim <= 0 {
      return match on_exceeded {
        Fail =>
          Err({
            key: "",
            retry_after: @Concurrent.Duration::Infinity,
            limit: fw_lim,
            remaining: 0,
          })
        Delay =>
          Ok({
            delay: @Concurrent.Duration::Infinity,
            limit: fw_lim,
            remaining: -permits,
            reset_after: @Concurrent.Duration::Infinity,
          })
      }
    }
    match on_exceeded {
      Fail => {
        if permits > fw_lim {
          self.notify_rejected(permits, win_ms)
          return Err({
            key: "",
            retry_after: @Concurrent.Duration::millis(win_ms),
            limit: fw_lim,
            remaining: 0,
          })
        }
        if self.fixed_window_count + permits <= fw_lim {
          if self.fixed_window_count == 0 {
            self.fixed_window_start_ms = now
          }
          self.fixed_window_count = self.fixed_window_count + permits
          let token_ms = permits.to_int64() * win_ms / fw_lim.to_int64()
          let base = if self.fixed_window_reset_at_ms > now {
            self.fixed_window_reset_at_ms
          } else {
            now
          }
          self.fixed_window_reset_at_ms = base + token_ms
          let rem_reset = self.fixed_window_reset_at_ms - now
          return Ok({
            delay: @Concurrent.Duration::zero(),
            limit: fw_lim,
            remaining: fw_lim - self.fixed_window_count,
            reset_after: @Concurrent.Duration::millis(
              if rem_reset < 0L {
                0L
              } else {
                rem_reset
              },
            ),
          })
        } else {
          let wait_ms = {
            let diff = self.fixed_window_start_ms + win_ms - now
            if diff < 1L {
              1L
            } else {
              diff
            }
          }
          self.notify_rejected(permits, wait_ms)
          return Err({
            key: "",
            retry_after: @Concurrent.Duration::millis(wait_ms),
            limit: fw_lim,
            remaining: 0,
          })
        }
      }
      Delay => {
        if self.fixed_window_count == 0 {
          self.fixed_window_start_ms = now
        }
        self.fixed_window_count = self.fixed_window_count + permits
        let token_ms = permits.to_int64() * win_ms / fw_lim.to_int64()
        let base = if self.fixed_window_reset_at_ms > now {
          self.fixed_window_reset_at_ms
        } else {
          now
        }
        self.fixed_window_reset_at_ms = base + token_ms
        let reset_ms = self.fixed_window_reset_at_ms - now
        let delay_ms : Int64 = if self.fixed_window_count <= fw_lim {
          0L
        } else {
          let overflow = (self.fixed_window_count - fw_lim).to_int64()
          let lim64 = fw_lim.to_int64()
          let windows_needed = (overflow + lim64 - 1L) / lim64
          let target = self.fixed_window_start_ms + windows_needed * win_ms
          let d = target - now
          if d < 0L {
            0L
          } else {
            d
          }
        }
        return Ok({
          delay: @Concurrent.Duration::millis(delay_ms),
          limit: fw_lim,
          remaining: fw_lim - self.fixed_window_count,
          reset_after: @Concurrent.Duration::millis(
            if reset_ms < 0L {
              0L
            } else {
              reset_ms
            },
          ),
        })
      }
    }
  }
  // TokenBucket upfront reservation & Fail/Delay semantics
  if self.policy is TokenBucket(capacity~, refill_per_sec~) {
    let cap_i = if capacity < 0 { 0 } else { capacity }
    let cap = cap_i.to_double()
    let rate_per_ms = if refill_per_sec <= 0.0 {
      0.0
    } else {
      refill_per_sec / 1000.0
    }
    match on_exceeded {
      Fail => {
        if permits > cap_i ||
          (self.tokens < permits.to_double() && rate_per_ms <= 0.0) {
          let retry_after = if cap_i <= 0 || rate_per_ms <= 0.0 {
            @Concurrent.Duration::Infinity
          } else {
            @Concurrent.Duration::millis((cap / rate_per_ms).ceil().to_int64())
          }
          return Err({ key: "", retry_after, limit: cap_i, remaining: 0, })
        }
        let need = permits.to_double()
        if self.tokens >= need {
          self.tokens = self.tokens - need
          let reset_ms = if rate_per_ms <= 0.0 {
            0L
          } else {
            ((cap - self.tokens) / rate_per_ms).ceil().to_int64()
          }
          return Ok({
            delay: @Concurrent.Duration::zero(),
            limit: cap_i,
            remaining: self.tokens.floor().to_int(),
            reset_after: @Concurrent.Duration::millis(
              if reset_ms < 0L {
                0L
              } else {
                reset_ms
              },
            ),
          })
        } else {
          let deficit = need - self.tokens
          let wait_ms = {
            let w = (deficit / rate_per_ms).ceil().to_int64()
            if w < 1L {
              1L
            } else {
              w
            }
          }
          self.notify_rejected(permits, wait_ms)
          return Err({
            key: "",
            retry_after: @Concurrent.Duration::millis(wait_ms),
            limit: cap_i,
            remaining: 0,
          })
        }
      }
      Delay => {
        if cap_i <= 0 || rate_per_ms <= 0.0 {
          if self.tokens >= permits.to_double() {
            self.tokens = self.tokens - permits.to_double()
            return Ok({
              delay: @Concurrent.Duration::zero(),
              limit: cap_i,
              remaining: self.tokens.floor().to_int(),
              reset_after: @Concurrent.Duration::Infinity,
            })
          }
          return Ok({
            delay: @Concurrent.Duration::Infinity,
            limit: cap_i,
            remaining: (self.tokens - permits.to_double()).floor().to_int(),
            reset_after: @Concurrent.Duration::Infinity,
          })
        }
        self.tokens = self.tokens - permits.to_double()
        let delay_ms = if self.tokens >= 0.0 {
          0L
        } else {
          let d = (-self.tokens / rate_per_ms).ceil().to_int64()
          if d < 0L {
            0L
          } else {
            d
          }
        }
        let reset_ms = ((cap - self.tokens) / rate_per_ms).ceil().to_int64()
        return Ok({
          delay: @Concurrent.Duration::millis(delay_ms),
          limit: cap_i,
          remaining: self.tokens.floor().to_int(),
          reset_after: @Concurrent.Duration::millis(
            if reset_ms < 0L {
              0L
            } else {
              reset_ms
            },
          ),
        })
      }
    }
  }
  // SlidingWindow fallback
  if self.try_acquire(permits~) {
    let reset_ms = self.reset_after_ms_at(now)
    let reset_after = if reset_ms < 0L {
      @Concurrent.Duration::Infinity
    } else {
      @Concurrent.Duration::millis(reset_ms)
    }
    return Ok({
      delay: @Concurrent.Duration::zero(),
      limit: lim,
      remaining: self.remaining_permits_now(),
      reset_after,
    })
  }
  let wait_ms = self.retry_after_ms_at(now, permits)
  let retry_after = if wait_ms < 0L {
    @Concurrent.Duration::Infinity
  } else {
    @Concurrent.Duration::millis(wait_ms)
  }
  let reset_ms = self.reset_after_ms_at(now)
  let reset_after = if reset_ms < 0L {
    @Concurrent.Duration::Infinity
  } else {
    @Concurrent.Duration::millis(reset_ms)
  }
  match on_exceeded {
    Fail => Err({ key: "", retry_after, limit: lim, remaining: 0, })
    Delay => Ok({ delay: retry_after, limit: lim, remaining: 0, reset_after, })
  }
}

///|
/// Reserve and consume `permits` upfront, suspending cancellably on `async_clock` (or the
/// limiter's configured `async_clock`) for the reserved delay when exceeded.
/// Compatible with `@Async.AsyncClock::from_test_clock` for zero-wall-clock deterministic tests.
pub async fn RateLimiter::sleep(
  self : RateLimiter,
  permits~ : Int32 = 1,
  async_clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[RateLimitConsumeResult, RateLimitExceededError] noraise {
  let clk = match async_clock {
    Some(c) => c
    None => self.async_clock.unwrap_or(@Async.AsyncClock::live())
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("RateLimiter::sleep cancelled"),
    )
  }
  match self.consume(permits~, on_exceeded=Delay) {
    Err(err) => @Concurrent.Outcome::Failure(err)
    Ok(res) =>
      if res.delay.is_zero() {
        @Concurrent.Outcome::Success(res)
      } else if res.delay is Infinity {
        @Concurrent.Outcome::Failure({
          key: "",
          retry_after: @Concurrent.Duration::Infinity,
          limit: res.limit,
          remaining: 0,
        })
      } else {
        let slept = clk.sleep(res.delay)
        if !slept {
          @Concurrent.Outcome::Interrupted(
            UserRequested("RateLimiter::sleep cancelled"),
          )
        } else {
          @Concurrent.Outcome::Success({
            ..res,
            delay: @Concurrent.Duration::zero(),
          })
        }
      }
  }
}

///|
/// Return a higher-order rate-limiting decorator closure that applies this `RateLimiter`
/// (with `on_exceeded` delay or fail behavior) to any async `@Concurrent.Outcome[A, E]` action.
pub fn[A, E] RateLimiter::make_with_rate_limiter(
  self : RateLimiter,
  permits~ : Int32 = 1,
  on_exceeded~ : RateLimitOnExceeded = Delay,
  on_rejected~ : (RateLimitExceededError) -> E,
  async_clock? : @Async.AsyncClock,
) -> (async () -> @Concurrent.Outcome[A, E]) -> async () -> @Concurrent.Outcome[
  A,
  E,
] noraise {
  body => {
    async fn() -> @Concurrent.Outcome[A, E] noraise {
      match on_exceeded {
        Fail =>
          match self.consume(permits~, on_exceeded=Fail) {
            Err(err) => return @Concurrent.Outcome::Failure(on_rejected(err))
            Ok(_) => ()
          }
        Delay =>
          match self.sleep(permits~, async_clock?) {
            Success(_) => ()
            Failure(err) =>
              return @Concurrent.Outcome::Failure(on_rejected(err))
            FailureWithCleanup(err, cfs) =>
              return @Concurrent.Outcome::FailureWithCleanup(
                on_rejected(err),
                cfs,
              )
            Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
            InterruptedWithCleanup(r, cfs) =>
              return @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
            Defect(d) => return @Concurrent.Outcome::Defect(d)
          }
      }
      match
        (@async.handle_cancellation(() => body()) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "RateLimiter::make_with_rate_limiter body raised: \{@debug.to_string(err)}",
                location: "RateLimiter::make_with_rate_limiter",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("RateLimiter::make_with_rate_limiter body cancelled"),
          )
      }
    }
  }
}

///|
let rate_limiter_service_tag : @Layer.ServiceTag[RateLimiter] = @Layer.ServiceTag::new(
  "opraying/concurrent/Resilience/RateLimiter",
)

///|
/// Return the canonical `@Layer.ServiceTag[RateLimiter]` for layer injection.
pub fn RateLimiter::tag() -> @Layer.ServiceTag[RateLimiter] {
  rate_limiter_service_tag
}

///|
/// Construct a `@Layer.Layer[E]` providing a fresh `RateLimiter` for `policy`.
pub fn[E] RateLimiter::layer(
  policy : RateLimitPolicy,
  clock? : @Concurrent.Clock,
  tag? : @Layer.ServiceTag[RateLimiter],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(rate_limiter_service_tag)
  @Layer.Layer::sync(resolved, () => RateLimiter::new(policy, clock?))
}

///|
priv struct MemFixedState {
  mut window_start_ms : Int64
  mut count : Int32
  mut window_ms : Int64
  mut reset_at_ms : Int64
}

///|
priv struct MemTokenState {
  mut tokens : Double
  mut last_refill_ms : Int64
}

///|
/// In-memory Effect-v4-style keyed rate-limiter store supporting per-call
/// `FixedWindow` and `TokenBucket` modes with upfront `Delay`-mode reservation
/// (including negative `remaining` and oversized requests), `Fail` mode, and
/// injectable deterministic `@Concurrent.Clock` / `@Async.AsyncClock`.
pub struct RateLimiterMemoryStore {
  priv clock : @Concurrent.Clock
  priv async_clock : @Async.AsyncClock?
  priv fixed_states : Map[String, MemFixedState]
  priv token_states : Map[String, MemTokenState]
}

///|
let rate_limiter_store_tag : @Layer.ServiceTag[RateLimiterMemoryStore] = @Layer.ServiceTag::new(
  "opraying/concurrent/Resilience/RateLimiterMemoryStore",
)

///|
/// Return the canonical `@Layer.ServiceTag[RateLimiterMemoryStore]` for layer injection.
pub fn RateLimiterMemoryStore::tag() -> @Layer.ServiceTag[
  RateLimiterMemoryStore,
] {
  rate_limiter_store_tag
}

///|
/// Create an in-memory `RateLimiterMemoryStore` with an optional deterministic `clock`
/// and/or `async_clock`.
pub fn RateLimiter::make_memory_store(
  clock? : @Concurrent.Clock,
  async_clock? : @Async.AsyncClock,
) -> RateLimiterMemoryStore {
  let clk = match clock {
    Some(c) => c
    None =>
      match async_clock {
        Some(ac) => ac.as_clock()
        None => default_clock()
      }
  }
  { clock: clk, async_clock, fixed_states: Map([]), token_states: Map([]), }
}

///|
/// Build a `@Layer.Layer[E]` providing a fresh in-memory `RateLimiterMemoryStore`.
pub fn[E] RateLimiter::layer_store_memory(
  clock? : @Concurrent.Clock,
  async_clock? : @Async.AsyncClock,
  tag? : @Layer.ServiceTag[RateLimiterMemoryStore],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(rate_limiter_store_tag)
  @Layer.Layer::sync(resolved, () => {
    RateLimiter::make_memory_store(clock?, async_clock?)
  })
}

///|
/// Clear all tracked key states in this `RateLimiterMemoryStore`.
pub fn RateLimiterMemoryStore::clear(self : RateLimiterMemoryStore) -> Unit {
  self.fixed_states.clear()
  self.token_states.clear()
}

///|
/// Return the total number of tracked keys across fixed-window and token-bucket tables.
pub fn RateLimiterMemoryStore::key_count(
  self : RateLimiterMemoryStore,
) -> Int32 {
  self.fixed_states.length() + self.token_states.length()
}

///|
/// Consume `tokens` for `key` under `limit` per `window` using either `FixedWindow`
/// or `TokenBucket` mode and `Fail` or `Delay` on-exceeded semantics.
/// In `Delay` mode, reserves quota upfront (including negative `remaining` and oversized
/// requests queued behind prior reservations) matching Effect v4 `RateLimiter` semantics.
pub fn[D : @Concurrent.ToDuration] RateLimiterMemoryStore::consume(
  self : RateLimiterMemoryStore,
  key~ : String,
  limit~ : Int32,
  window~ : D,
  tokens~ : Int32 = 1,
  algorithm~ : RateLimitAlgorithm = FixedWindow,
  on_exceeded~ : RateLimitOnExceeded = Fail,
) -> Result[RateLimitConsumeResult, RateLimitExceededError] {
  let raw_win = to_duration_ms(window)
  let win_ms = if raw_win < 1L { 1L } else { raw_win }
  let win_dur = @Concurrent.Duration::millis(win_ms)
  if tokens <= 0 {
    return Ok({
      delay: @Concurrent.Duration::zero(),
      limit,
      remaining: if limit < 0 {
        0
      } else {
        limit
      },
      reset_after: @Concurrent.Duration::zero(),
    })
  }
  if limit <= 0 {
    return match on_exceeded {
      Fail =>
        Err({
          key,
          retry_after: @Concurrent.Duration::Infinity,
          limit,
          remaining: 0,
        })
      Delay =>
        Ok({
          delay: @Concurrent.Duration::Infinity,
          limit,
          remaining: limit - tokens,
          reset_after: @Concurrent.Duration::Infinity,
        })
    }
  }
  if tokens > limit && on_exceeded is Fail {
    return Err({ key, retry_after: win_dur, limit, remaining: 0, })
  }
  let now = self.clock.now_ms()
  match algorithm {
    FixedWindow => {
      let state = match self.fixed_states.get(key) {
        Some(st) => {
          if st.window_ms != win_ms {
            st.window_start_ms = now
            st.count = 0
            st.window_ms = win_ms
            st.reset_at_ms = now
          } else if now >= st.window_start_ms + st.window_ms {
            let steps = (now - st.window_start_ms) / st.window_ms
            let drained = steps * limit.to_int64()
            let rem = st.count.to_int64() - drained
            if rem <= 0L {
              st.window_start_ms = now
              st.count = 0
              st.reset_at_ms = now
            } else {
              st.window_start_ms = st.window_start_ms + steps * st.window_ms
              st.count = rem.to_int()
            }
          }
          st
        }
        None => {
          let st : MemFixedState = {
            window_start_ms: now,
            count: 0,
            window_ms: win_ms,
            reset_at_ms: now,
          }
          self.fixed_states[key] = st
          st
        }
      }
      match on_exceeded {
        Fail =>
          if state.count + tokens <= limit {
            if state.count == 0 {
              state.window_start_ms = now
            }
            state.count = state.count + tokens
            let token_ms = tokens.to_int64() * win_ms / limit.to_int64()
            let base = if state.reset_at_ms > now {
              state.reset_at_ms
            } else {
              now
            }
            state.reset_at_ms = base + token_ms
            let reset_ms = state.reset_at_ms - now
            Ok({
              delay: @Concurrent.Duration::zero(),
              limit,
              remaining: limit - state.count,
              reset_after: @Concurrent.Duration::millis(
                if reset_ms < 0L {
                  0L
                } else {
                  reset_ms
                },
              ),
            })
          } else {
            let wait_ms = {
              let diff = state.window_start_ms + win_ms - now
              if diff < 1L {
                1L
              } else {
                diff
              }
            }
            Err({
              key,
              retry_after: @Concurrent.Duration::millis(wait_ms),
              limit,
              remaining: 0,
            })
          }
        Delay => {
          if state.count == 0 {
            state.window_start_ms = now
          }
          state.count = state.count + tokens
          let token_ms = tokens.to_int64() * win_ms / limit.to_int64()
          let base = if state.reset_at_ms > now {
            state.reset_at_ms
          } else {
            now
          }
          state.reset_at_ms = base + token_ms
          let reset_ms = state.reset_at_ms - now
          let delay_ms : Int64 = if state.count <= limit {
            0L
          } else {
            let overflow = (state.count - limit).to_int64()
            let lim64 = limit.to_int64()
            let windows_needed = (overflow + lim64 - 1L) / lim64
            let target = state.window_start_ms + windows_needed * win_ms
            let d = target - now
            if d < 0L {
              0L
            } else {
              d
            }
          }
          Ok({
            delay: @Concurrent.Duration::millis(delay_ms),
            limit,
            remaining: limit - state.count,
            reset_after: @Concurrent.Duration::millis(
              if reset_ms < 0L {
                0L
              } else {
                reset_ms
              },
            ),
          })
        }
      }
    }
    TokenBucket => {
      let cap = limit.to_double()
      let rate_per_ms = cap / win_ms.to_double()
      let state = match self.token_states.get(key) {
        Some(st) => {
          if now > st.last_refill_ms {
            let added = (now - st.last_refill_ms).to_double() * rate_per_ms
            st.tokens = st.tokens + added
            if st.tokens > cap {
              st.tokens = cap
            }
            st.last_refill_ms = now
          }
          st
        }
        None => {
          let st : MemTokenState = { tokens: cap, last_refill_ms: now, }
          self.token_states[key] = st
          st
        }
      }
      let need = tokens.to_double()
      match on_exceeded {
        Fail =>
          if state.tokens >= need {
            state.tokens = state.tokens - need
            let deficit = cap - state.tokens
            let reset_ms = if deficit <= 0.0 {
              0L
            } else {
              (deficit / rate_per_ms).ceil().to_int64()
            }
            Ok({
              delay: @Concurrent.Duration::zero(),
              limit,
              remaining: state.tokens.floor().to_int(),
              reset_after: @Concurrent.Duration::millis(reset_ms),
            })
          } else {
            let deficit = need - state.tokens
            let wait_ms = {
              let w = (deficit / rate_per_ms).ceil().to_int64()
              if w < 1L {
                1L
              } else {
                w
              }
            }
            Err({
              key,
              retry_after: @Concurrent.Duration::millis(wait_ms),
              limit,
              remaining: 0,
            })
          }
        Delay => {
          state.tokens = state.tokens - need
          let delay_ms = if state.tokens >= 0.0 {
            0L
          } else {
            let d = (-state.tokens / rate_per_ms).ceil().to_int64()
            if d < 0L {
              0L
            } else {
              d
            }
          }
          let full_deficit = cap - state.tokens
          let reset_ms = if full_deficit <= 0.0 {
            0L
          } else {
            (full_deficit / rate_per_ms).ceil().to_int64()
          }
          Ok({
            delay: @Concurrent.Duration::millis(delay_ms),
            limit,
            remaining: state.tokens.floor().to_int(),
            reset_after: @Concurrent.Duration::millis(reset_ms),
          })
        }
      }
    }
  }
}

///|
/// Reserve and consume `tokens` for `key` upfront, sleeping cancellably on `async_clock`
/// (or the store's configured `async_clock`) for the reserved delay when exceeded.
pub async fn[D : @Concurrent.ToDuration] RateLimiterMemoryStore::sleep(
  self : RateLimiterMemoryStore,
  key~ : String,
  limit~ : Int32,
  window~ : D,
  tokens~ : Int32 = 1,
  algorithm~ : RateLimitAlgorithm = FixedWindow,
  async_clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[RateLimitConsumeResult, RateLimitExceededError] noraise {
  let clk = match async_clock {
    Some(c) => c
    None => self.async_clock.unwrap_or(@Async.AsyncClock::live())
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("RateLimiterMemoryStore::sleep cancelled"),
    )
  }
  match
    self.consume(key~, limit~, window~, tokens~, algorithm~, on_exceeded=Delay) {
    Err(err) => @Concurrent.Outcome::Failure(err)
    Ok(res) =>
      if res.delay.is_zero() {
        @Concurrent.Outcome::Success(res)
      } else if res.delay is Infinity {
        @Concurrent.Outcome::Failure({
          key,
          retry_after: @Concurrent.Duration::Infinity,
          limit,
          remaining: 0,
        })
      } else {
        let slept = clk.sleep(res.delay)
        if !slept {
          @Concurrent.Outcome::Interrupted(
            UserRequested("RateLimiterMemoryStore::sleep cancelled"),
          )
        } else {
          @Concurrent.Outcome::Success({
            ..res,
            delay: @Concurrent.Duration::zero(),
          })
        }
      }
  }
}

///|
priv struct KeyedBucket {
  limiter : RateLimiter
  mut last_used_ms : Int64
  mut access_seq : UInt64
}

///|
/// Per-key rate limiter with idle TTL eviction and strict `max_keys` LRU bound
/// so high-cardinality callers leak zero memory.
pub struct KeyedRateLimiter[K] {
  priv policy : RateLimitPolicy
  priv clock : @Concurrent.Clock
  priv max_keys : Int32
  priv idle_ttl_ms : Int64
  priv entries : Map[K, KeyedBucket]
  priv lru : @deque.Deque[(K, UInt64)]
  priv mut next_seq : UInt64
}

///|
/// Create a new `KeyedRateLimiter[K]` with bounded `max_keys` and idle eviction TTL.
#alias(make)
pub fn[K : Eq + Hash] KeyedRateLimiter::new(
  policy : RateLimitPolicy,
  max_keys~ : Int32 = 1024,
  idle_ttl_ms~ : Int64 = 60000L,
  clock? : @Concurrent.Clock,
) -> KeyedRateLimiter[K] {
  let clk = match clock {
    Some(c) => c
    None => default_clock()
  }
  let cap = if max_keys < 1 { 1 } else { max_keys }
  let ttl = if idle_ttl_ms < 0L { 0L } else { idle_ttl_ms }
  {
    policy,
    clock: clk,
    max_keys: cap,
    idle_ttl_ms: ttl,
    entries: Map([]),
    lru: @deque.Deque([]),
    next_seq: 1UL,
  }
}

///|
fn[K : Eq + Hash] KeyedRateLimiter::compact_lru(
  self : KeyedRateLimiter[K],
) -> Unit {
  let limit = self.max_keys * 4
  if self.lru.length() <= limit {
    return
  }
  let fresh : @deque.Deque[(K, UInt64)] = @deque.Deque([])
  while self.lru.pop_front() is Some(item) {
    let (k, seq) = item
    match self.entries.get(k) {
      Some(b) => if b.access_seq == seq { fresh.push_back(item) }
      None => ()
    }
  }
  while fresh.pop_front() is Some(item) {
    self.lru.push_back(item)
  }
}

///|
fn[K : Eq + Hash] KeyedRateLimiter::evict_one_lru(
  self : KeyedRateLimiter[K],
) -> Bool {
  while self.lru.pop_front() is Some(item) {
    let (k, seq) = item
    match self.entries.get(k) {
      Some(b) =>
        if b.access_seq == seq {
          self.entries.remove(k)
          return true
        }
      None => ()
    }
  }
  false
}

///|
fn[K : Eq + Hash] KeyedRateLimiter::get_or_create(
  self : KeyedRateLimiter[K],
  key : K,
) -> RateLimiter {
  let now = self.clock.now_ms()
  match self.entries.get(key) {
    Some(bucket) => {
      let seq = self.next_seq
      self.next_seq = seq + 1UL
      bucket.last_used_ms = now
      bucket.access_seq = seq
      self.lru.push_back((key, seq))
      self.compact_lru()
      bucket.limiter
    }
    None => {
      if self.entries.length() >= self.max_keys {
        ignore(self.evict_idle())
      }
      while self.entries.length() >= self.max_keys {
        if !self.evict_one_lru() {
          break
        }
      }
      let seq = self.next_seq
      self.next_seq = seq + 1UL
      let limiter = RateLimiter::new(self.policy, clock=self.clock)
      self.entries[key] = { limiter, last_used_ms: now, access_seq: seq, }
      self.lru.push_back((key, seq))
      self.compact_lru()
      limiter
    }
  }
}

///|
/// Evict all keys whose idle duration is at least `max_idle_ms` (defaults to configured `idle_ttl_ms`).
/// Returns the number of evicted keys.
pub fn[K : Eq + Hash] KeyedRateLimiter::evict_idle(
  self : KeyedRateLimiter[K],
  max_idle_ms? : Int64,
) -> Int32 {
  let ttl = match max_idle_ms {
    Some(t) => if t < 0L { 0L } else { t }
    None => self.idle_ttl_ms
  }
  let now = self.clock.now_ms()
  let to_remove : Array[K] = []
  self.entries.each((k, bucket) => {
    if now - bucket.last_used_ms >= ttl {
      to_remove.push(k)
    }
  })
  for k in to_remove {
    self.entries.remove(k)
  }
  self.compact_lru()
  to_remove.length()
}

///|
/// Return the number of keys currently tracked in this `KeyedRateLimiter`.
pub fn[K] KeyedRateLimiter::key_count(self : KeyedRateLimiter[K]) -> Int32 {
  self.entries.length()
}

///|
/// Explicitly remove `key` from the limiter table. Returns `true` if present.
pub fn[K : Eq + Hash] KeyedRateLimiter::remove(
  self : KeyedRateLimiter[K],
  key : K,
) -> Bool {
  if self.entries.contains(key) {
    self.entries.remove(key)
    true
  } else {
    false
  }
}

///|
/// Attempt to acquire `permits` immediately for `key`.
pub fn[K : Eq + Hash] KeyedRateLimiter::try_acquire(
  self : KeyedRateLimiter[K],
  key : K,
  permits~ : Int32 = 1,
) -> Bool {
  let limiter = self.get_or_create(key)
  limiter.try_acquire(permits~)
}

///|
/// Suspend cancellably until `permits` can be acquired for `key`.
pub async fn[K : Eq + Hash] KeyedRateLimiter::acquire_async(
  self : KeyedRateLimiter[K],
  key : K,
  permits~ : Int32 = 1,
) -> Bool noraise {
  let limiter = self.get_or_create(key)
  limiter.acquire_async(permits~)
}

///|
/// Acquire `permits` for `key` and execute `body` under rate-limit protection.
pub async fn[K : Eq + Hash, A, E] KeyedRateLimiter::with_limit(
  self : KeyedRateLimiter[K],
  key : K,
  body : async () -> @Concurrent.Outcome[A, E],
  permits~ : Int32 = 1,
) -> @Concurrent.Outcome[A, E] noraise {
  let limiter = self.get_or_create(key)
  limiter.with_limit(body, permits~)
}

///|
/// Wrap an `@Async.Task[A, E]` with per-key rate-limit protection acquiring `permits`
/// for `key` before execution.
pub fn[K : Eq + Hash, A, E] KeyedRateLimiter::protect_task(
  self : KeyedRateLimiter[K],
  key : K,
  task : @Async.Task[A, E],
  permits~ : Int32 = 1,
) -> @Async.Task[A, E] {
  @Async.Task::make(() => {
    let limiter = self.get_or_create(key)
    limiter.protect_task(task, permits~).run()
  })
}

///|
/// Effect-v4-style consume check for `key`, returning `RateLimitConsumeResult` or `RateLimitExceededError`.
pub fn[K : Eq + Hash] KeyedRateLimiter::consume(
  self : KeyedRateLimiter[K],
  key : K,
  permits~ : Int32 = 1,
  on_exceeded~ : RateLimitOnExceeded = Fail,
) -> Result[RateLimitConsumeResult, RateLimitExceededError] {
  let limiter = self.get_or_create(key)
  limiter.consume(permits~, on_exceeded~)
}

///|
/// Consume `permits` for `key`, sleeping cancellably on `async_clock` until available.
pub async fn[K : Eq + Hash] KeyedRateLimiter::sleep(
  self : KeyedRateLimiter[K],
  key : K,
  permits~ : Int32 = 1,
  async_clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[RateLimitConsumeResult, RateLimitExceededError] noraise {
  let limiter = self.get_or_create(key)
  limiter.sleep(permits~, async_clock?)
}
