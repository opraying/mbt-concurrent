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
/// Single-key rate limiter supporting both Token Bucket and O(1)-amortized
/// `@deque.Deque` Sliding Window policies.
pub struct RateLimiter {
  priv policy : RateLimitPolicy
  priv clock : @Concurrent.Clock
  priv mut tokens : Double
  priv mut last_refill_ms : Int64
  priv timestamps : @deque.Deque[Int64]
  priv rejection_listeners : Array[(Int32, Int64) -> Unit]
}

///|
/// Construct a new `RateLimiter` enforcing `policy`.
/// Optionally accepts a deterministic `clock`; defaults to `@async.now()`.
#alias(make)
pub fn RateLimiter::new(
  policy : RateLimitPolicy,
  clock? : @Concurrent.Clock,
) -> RateLimiter {
  let clk = match clock {
    Some(c) => c
    None => default_clock()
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
    tokens: initial_tokens,
    last_refill_ms: now,
    timestamps: @deque.Deque([]),
    rejection_listeners: [],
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
  let granted = match self.policy {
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
  if !granted {
    self.notify_rejected(permits, self.retry_after_ms_at(now, permits))
  }
  granted
}

///|
/// Suspend cancellably until `permits` can be acquired.
/// Returns `true` once acquired, or `false` if cancelled or impossible (`permits > capacity`).
pub async fn RateLimiter::acquire_async(
  self : RateLimiter,
  permits~ : Int32 = 1,
) -> Bool noraise {
  if permits <= 0 {
    return true
  }
  if permits > self.max_permits() {
    self.notify_rejected(permits, -1L)
    return false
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
    let sleep_ms = if wait_ms <= 0L {
      1
    } else if wait_ms > 1000L {
      1000
    } else {
      wait_ms.to_int()
    }
    let slept = @async.handle_cancellation(() => @async.sleep(sleep_ms)) catch {
      _ => None
    }
    if slept is None {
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
