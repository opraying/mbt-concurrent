/// - **Overlay**: raii-async — Bounded reusable resource `Pool[A]` and TTL reference-counted `RcMap[K, A]`.

///|
/// Structured error raised by `Pool[A]` acquisition operations.
#derive(Eq, @debug.Debug)
pub(all) suberror PoolError {
  Exhausted(Int32)
  CreationFailed(String)
  Closed
}

///|
pub impl Show for PoolError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PoolError with Show::{output}

///|
/// Bounded reusable resource pool with health-aware release, `raise?`-safe `with_resource`,
/// idle draining, and clean shutdown.
pub struct Pool[A] {
  priv capacity : Int32
  priv idle : Array[A]
  priv active : Array[A]
  priv mut total_created : Int32
  priv mut in_use : Int32
  priv mut closed : Bool
  priv create : () -> Result[A, String]
  priv destroy : (A) -> Unit
}

///|
/// Create a new bounded resource pool with `capacity >= 1`.
#alias(make)
pub fn[A] Pool::new(
  capacity : Int32,
  create : () -> Result[A, String],
  destroy : (A) -> Unit,
) -> Pool[A] {
  let cap = @ConcurrentKernel.pool_capacity(capacity)
  {
    capacity: cap,
    idle: [],
    active: [],
    total_created: 0,
    in_use: 0,
    closed: false,
    create,
    destroy,
  }
}

///|
/// Acquire a resource from the pool, raising `PoolError` if closed, exhausted, or creation fails.
pub fn[A] Pool::acquire(self : Pool[A]) -> A raise PoolError {
  if self.closed {
    raise Closed
  }
  match self.idle.pop() {
    Some(item) => {
      self.active.push(item)
      self.in_use = self.in_use + 1
      item
    }
    None => {
      if self.in_use >= self.capacity {
        raise Exhausted(self.capacity)
      }
      match (self.create)() {
        Ok(item) => {
          self.total_created = self.total_created + 1
          self.active.push(item)
          self.in_use = self.in_use + 1
          item
        }
        Err(msg) => raise CreationFailed(msg)
      }
    }
  }
}

///|
/// Try acquiring a resource without raising, returning `None` if unavailable or creation fails.
pub fn[A] Pool::try_acquire(self : Pool[A]) -> A? {
  Some(self.acquire()) catch {
    _ => None
  }
}

///|
/// Return a previously acquired resource to the pool.
/// Unhealthy resources or resources returned after `close()` are destroyed immediately.
/// Releasing the same resource twice is a no-op for the second call: a resource that is
/// already idle in the pool (by physical identity) is neither re-queued nor destroyed, so
/// two later `acquire` calls can never hand out the same resource.
pub fn[A] Pool::release(
  self : Pool[A],
  item : A,
  healthy~ : Bool = true,
) -> Unit {
  let mut active_idx = -1
  for i in 0..<self.active.length() {
    if physical_equal(self.active[i], item) {
      active_idx = i
      break
    }
  }
  if active_idx < 0 {
    return
  }
  ignore(self.active.remove(active_idx))
  if self.in_use > 0 {
    self.in_use = self.in_use - 1
  }
  if healthy && !self.closed && self.idle.length() < self.capacity {
    self.idle.push(item)
  } else {
    (self.destroy)(item)
  }
}

///|
/// Borrow a resource for the duration of `f`, guaranteeing return to the pool via `errdefer`
/// even if `f` raises. When `f` raises and `invalidate_on_error` is `true`, the resource
/// is destroyed instead of returned to the idle list.
pub fn[A, B] Pool::with_resource(
  self : Pool[A],
  f : (A) -> B raise,
  invalidate_on_error~ : Bool = false,
) -> B raise {
  let item = self.acquire()
  let mut released = false
  errdefer (if !released {
    released = true
    self.release(item, healthy=!invalidate_on_error)
  })
  let res = f(item)
  released = true
  self.release(item, healthy=true)
  res
}

///|
/// Destroy all currently idle resources and return the number destroyed.
pub fn[A] Pool::drain_idle(self : Pool[A]) -> Int32 {
  let mut n = 0
  while self.idle.pop() is Some(item) {
    (self.destroy)(item)
    n = n + 1
  }
  n
}

///|
/// Close the pool and destroy all currently idle resources.
pub fn[A] Pool::close(self : Pool[A]) -> Int32 {
  self.closed = true
  self.drain_idle()
}

///|
/// Return `(in_use, idle_count, total_created)` pool statistics.
pub fn[A] Pool::stats(self : Pool[A]) -> (Int32, Int32, Int32) {
  (self.in_use, self.idle.length(), self.total_created)
}

///|
priv struct RcEntry[A] {
  value : A
  mut refs : Int32
  mut idle_since_ms : Int64?
}

///|
/// Reference-counted shared resource map with clock-driven idle TTL eviction
/// (synchronous counterpart to Effect v4 `RcMap`).
pub struct RcMap[K, A] {
  priv entries : Map[K, RcEntry[A]]
  // Entries invalidated while still referenced: destroyed on their last `release`.
  priv retired : Map[K, Array[RcEntry[A]]]
  priv clock : Clock
  priv idle_ttl_ms : Int64
  priv create : (K) -> Result[A, String]
  priv destroy : (K, A) -> Unit
}

///|
/// Create a new `RcMap[K, A]` using `clock` for idle TTL expiration.
#alias(make)
pub fn[K : Eq + Hash, A] RcMap::new(
  clock : Clock,
  idle_ttl_ms : Int64,
  create : (K) -> Result[A, String],
  destroy : (K, A) -> Unit,
) -> RcMap[K, A] {
  let ttl = if idle_ttl_ms < 0L { 0L } else { idle_ttl_ms }
  {
    entries: Map([]),
    retired: Map([]),
    clock,
    idle_ttl_ms: ttl,
    create,
    destroy,
  }
}

///|
/// Acquire a shared reference to the resource for `key`, creating it lazily on demand
/// and incrementing its active reference count.
#alias(get)
pub fn[K : Eq + Hash, A] RcMap::acquire(
  self : RcMap[K, A],
  key : K,
) -> Result[A, String] {
  ignore(self.evict_expired())
  match self.entries.get(key) {
    Some(entry) => {
      entry.refs = entry.refs + 1
      entry.idle_since_ms = None
      Ok(entry.value)
    }
    None =>
      match (self.create)(key) {
        Ok(value) => {
          self.entries[key] = { value, refs: 1, idle_since_ms: None, }
          Ok(value)
        }
        Err(msg) => Err(msg)
      }
  }
}

///|
/// Release one reference to `key`. When the reference count drops to `0`:
/// - if `idle_ttl_ms == 0`, destroys and removes the resource immediately;
/// - otherwise stamps `idle_since_ms` for subsequent TTL eviction.
///
/// References outstanding on an entry that was `invalidate`d are released first, so the
/// invalidated resource is destroyed on its last release and a fresh entry created after the
/// invalidation is never torn down by a stale holder.
pub fn[K : Eq + Hash, A] RcMap::release(self : RcMap[K, A], key : K) -> Unit {
  if self.retired.get(key) is Some(stale) && !stale.is_empty() {
    let entry = stale[0]
    entry.refs = entry.refs - 1
    if entry.refs <= 0 {
      ignore(stale.remove(0))
      if stale.is_empty() {
        ignore(self.retired.remove(key))
      }
      (self.destroy)(key, entry.value)
    }
    return
  }
  match self.entries.get(key) {
    Some(entry) => {
      if entry.refs > 0 {
        entry.refs = entry.refs - 1
      }
      if entry.refs == 0 {
        if self.idle_ttl_ms == 0L {
          ignore(self.entries.remove(key))
          (self.destroy)(key, entry.value)
        } else {
          entry.idle_since_ms = Some(self.clock.now_ms())
        }
      }
    }
    None => ()
  }
}

///|
/// Evict and destroy all zero-ref entries whose idle duration has reached `idle_ttl_ms`.
/// Returns the number of evicted entries.
pub fn[K : Eq + Hash, A] RcMap::evict_expired(self : RcMap[K, A]) -> Int32 {
  let now = self.clock.now_ms()
  let expired : Array[(K, A)] = []
  self.entries.each((k, entry) => {
    if entry.refs == 0 {
      match entry.idle_since_ms {
        Some(since) =>
          if now - since >= self.idle_ttl_ms {
            expired.push((k, entry.value))
          }
        None => ()
      }
    }
  })
  for pair in expired {
    ignore(self.entries.remove(pair.0))
    (self.destroy)(pair.0, pair.1)
  }
  expired.length()
}

///|
/// Invalidate `key` immediately so the next `acquire` creates a fresh resource, returning
/// `true` if it was cached. Like Effect's `RcMap.invalidate`, an unreferenced resource is
/// destroyed right away, while a resource still referenced is destroyed only when its
/// outstanding references are released (it is never torn down underneath a holder).
pub fn[K : Eq + Hash, A] RcMap::invalidate(self : RcMap[K, A], key : K) -> Bool {
  match self.entries.get(key) {
    Some(entry) => {
      ignore(self.entries.remove(key))
      if entry.refs > 0 {
        match self.retired.get(key) {
          Some(stale) => stale.push(entry)
          None => self.retired[key] = [entry]
        }
      } else {
        (self.destroy)(key, entry.value)
      }
      true
    }
    None => false
  }
}

///|
/// Return the active reference count for `key` (`0` if absent or idle).
pub fn[K : Eq + Hash, A] RcMap::ref_count(self : RcMap[K, A], key : K) -> Int32 {
  match self.entries.get(key) {
    Some(entry) => entry.refs
    None => 0
  }
}

///|
/// Return the number of currently cached entries (active + idle).
pub fn[K, A] RcMap::size(self : RcMap[K, A]) -> Int32 {
  self.entries.length()
}

///|
/// Return `true` when `key` currently has a cached entry (active or idle), without running
/// the lookup function or changing reference counts.
pub fn[K : Eq + Hash, A] RcMap::has(self : RcMap[K, A], key : K) -> Bool {
  self.entries.contains(key)
}

///|
/// Retain and return the resource for `key` only if it is already cached; a missing key
/// returns `None` without invoking the lookup function. A `Some` result must be paired with
/// `release`.
pub fn[K : Eq + Hash, A] RcMap::get_option(self : RcMap[K, A], key : K) -> A? {
  ignore(self.evict_expired())
  match self.entries.get(key) {
    Some(entry) => {
      entry.refs = entry.refs + 1
      entry.idle_since_ms = None
      Some(entry.value)
    }
    None => None
  }
}

///|
/// Return the keys of all currently cached entries (active and idle).
pub fn[K, A] RcMap::keys(self : RcMap[K, A]) -> Array[K] {
  self.entries.keys().collect()
}

///|
/// Reset the idle timer of `key` when it is cached and currently unreferenced, postponing
/// its TTL eviction.
pub fn[K : Eq + Hash, A] RcMap::touch(self : RcMap[K, A], key : K) -> Unit {
  if self.entries.get(key) is Some(entry) && entry.idle_since_ms is Some(_) {
    entry.idle_since_ms = Some(self.clock.now_ms())
  }
}
