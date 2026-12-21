/// - **Overlay**: raii-async — Effect-v4 `ScopedCache[K, V, E]` managing per-entry child `@Async.AsyncScope` lifecycles with O(1) index-arena LRU, TTL, and cancellation-safe singleflight.

///|
priv struct ScopedEntryHandle {
  scope : @Async.AsyncScope
  mut active_leases : Int32
  mut release_requested : Bool
  mut closed : Bool
}

///|
priv enum ScopedSlotState[V, E] {
  Pending(UInt64)
  Ready(@Concurrent.Exit[V, E])
}

///|
priv struct ScopedCacheNode[K, V, E] {
  key : K
  mut state : ScopedSlotState[V, E]
  mut entry_handle : ScopedEntryHandle?
  mut expires_at : Int64?
  mut prev : Int32
  mut next : Int32
}

///|
priv enum ScopedCacheTtlDecision {
  DoNotCache
  CacheForever
  CacheUntil(Int64)
}

///|
priv struct ScopedInFlightEntry[V, E] {
  id : UInt64
  handle : ScopedEntryHandle
  deferred : @Async.Deferred[V, E]
  mut invalidated : Bool
  /// Set when the flight settles without a usable value for its followers (the
  /// leader abandoned it or it was superseded by an invalidation), so followers
  /// retry instead of surfacing the leader's interruption.
  mut aborted : Bool
  /// Followers currently awaiting `deferred`.
  mut waiters : Int32
  /// Signalled when the lookup settles or a follower stops waiting.
  wake : @cond_var.Cond
}

///|
/// Join `self` as a follower, registering as an awaiter so a cancelled leader keeps
/// the shared lookup alive only while somebody still waits for it.
async fn[V, E] ScopedInFlightEntry::join(
  self : ScopedInFlightEntry[V, E],
) -> @Concurrent.Exit[V, E] noraise {
  self.waiters = self.waiters + 1
  defer {
    self.waiters = self.waiters - 1
    self.wake.broadcast()
  }
  self.deferred.wait()
}

///|
priv struct ScopedRefreshToken {
  id : UInt64
}

///|
async fn close_scoped_entry_protected(
  scope : @Async.AsyncScope,
  exit : @Concurrent.ExitStatus,
  cleanup_timeout_ms : Int32,
) -> Array[@Concurrent.CleanupFailure] noraise {
  @async.protect_from_cancel(() => {
    scope.close_sequential(exit, cleanup_timeout_ms)
  }) catch {
    err =>
      [
        {
          resource: "ScopedCacheEntry",
          message: "scoped cache cleanup raised: \{@debug.to_string(err)}",
          timed_out: false,
        },
      ]
  }
}

///|
/// Capacity-bounded O(1) LRU + TTL scoped resource cache with singleflight deduplication
/// (Effect v4 `ScopedCache[K, V, E]`). Each cached entry owns a dedicated child
/// `@Async.AsyncScope` that is automatically torn down under `@async.protect_from_cancel`
/// upon LRU eviction, TTL expiration, `refresh`, `invalidate`, `invalidate_when`,
/// `invalidate_all`, `close`, or leader failure/cancellation.
pub struct ScopedCache[K, V, E] {
  priv capacity : Int32
  priv ttl_ms : Int64?
  priv time_to_live : ((@Concurrent.Exit[V, E], K) -> @Concurrent.Duration)?
  priv lookup : async (K, @Async.AsyncScope) -> @Concurrent.Outcome[V, E]
  priv clock : @Concurrent.Clock?
  priv cleanup_timeout_ms : Int32
  priv index_by_key : Map[K, Int32]
  priv slots : Array[ScopedCacheNode[K, V, E]?]
  priv free_slots : Array[Int32]
  priv pending_close : Array[ScopedEntryHandle]
  priv mut head : Int32
  priv mut tail : Int32
  priv in_flight : Map[K, ScopedInFlightEntry[V, E]]
  priv active_refreshes : Map[K, Array[ScopedRefreshToken]]
  priv mut invalidation_epoch : UInt64
  priv mut hits : Int64
  priv mut misses : Int64
  priv mut evictions : Int64
  priv mut closed : Bool
}

///|
/// Create a new `ScopedCache[K, V, E]` bounded to `capacity` entries (`>= 1`) with optional
/// `ttl` expiration, injectable `clock`, `cleanup_timeout_ms`, and scoped resource loader `lookup`
/// (Effect `ScopedCache.make`). Every lookup result, success or failure, is cached for
/// `ttl` (until evicted when omitted); a zero `ttl` caches nothing.
#alias(new)
pub fn[K : Eq + Hash, V, E] ScopedCache::make(
  capacity~ : Int32,
  lookup~ : async (K, @Async.AsyncScope) -> @Concurrent.Outcome[V, E],
  ttl? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  cleanup_timeout_ms~ : Int32 = 5000,
) -> ScopedCache[K, V, E] {
  let cap = if capacity < 1 { 1 } else { capacity }
  let ttl = ttl.unwrap_or(@Concurrent.Duration::infinity())
  {
    capacity: cap,
    ttl_ms: None,
    time_to_live: Some((_, _) => ttl),
    lookup,
    clock,
    cleanup_timeout_ms,
    index_by_key: Map([]),
    slots: [],
    free_slots: [],
    pending_close: [],
    head: -1,
    tail: -1,
    in_flight: Map([]),
    active_refreshes: Map([]),
    invalidation_epoch: 0UL,
    hits: 0L,
    misses: 0L,
    evictions: 0L,
    closed: false,
  }
}

///|
/// Create a new `ScopedCache[K, V, E]` with dynamic per-exit, per-key `time_to_live` policy
/// supporting both positive and negative TTL caching (matching `Cache::make_with`).
/// When `time_to_live(exit, key)` returns `Duration::zero()`, the entry is NOT cached and
/// its child `@Async.AsyncScope` is closed immediately under `@async.protect_from_cancel`.
pub fn[K : Eq + Hash, V, E] ScopedCache::make_with(
  capacity~ : Int32,
  lookup~ : async (K, @Async.AsyncScope) -> @Concurrent.Outcome[V, E],
  time_to_live~ : (@Concurrent.Exit[V, E], K) -> @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  cleanup_timeout_ms~ : Int32 = 5000,
) -> ScopedCache[K, V, E] {
  let cap = if capacity < 1 { 1 } else { capacity }
  {
    capacity: cap,
    ttl_ms: None,
    time_to_live: Some(time_to_live),
    lookup,
    clock,
    cleanup_timeout_ms,
    index_by_key: Map([]),
    slots: [],
    free_slots: [],
    pending_close: [],
    head: -1,
    tail: -1,
    in_flight: Map([]),
    active_refreshes: Map([]),
    invalidation_epoch: 0UL,
    hits: 0L,
    misses: 0L,
    evictions: 0L,
    closed: false,
  }
}

///|
fn[K, V, E] ScopedCache::now_ms(self : ScopedCache[K, V, E]) -> Int64 {
  match self.clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
fn[K, V, E] ScopedCache::compute_ttl_decision(
  self : ScopedCache[K, V, E],
  exit : @Concurrent.Exit[V, E],
  key : K,
) -> ScopedCacheTtlDecision {
  if exit.has_interrupts() {
    return DoNotCache
  }
  match self.time_to_live {
    Some(ttl_fn) => {
      let dur = ttl_fn(exit, key)
      match dur.to_nanos() {
        None => CacheForever
        Some(ns) =>
          if ns <= 0L {
            CacheUntil(self.now_ms())
          } else {
            let ms = (ns - 1L) / 1_000_000L + 1L
            CacheUntil(self.now_ms() + ms)
          }
      }
    }
    None =>
      if !exit.is_success() {
        DoNotCache
      } else {
        match self.ttl_ms {
          None => CacheForever
          Some(ms) =>
            if ms <= 0L {
              DoNotCache
            } else {
              CacheUntil(self.now_ms() + ms)
            }
        }
      }
  }
}

///|
fn[K, V, E] ScopedCache::is_expired(
  self : ScopedCache[K, V, E],
  expires_at : Int64?,
  now : Int64,
) -> Bool {
  ignore(self)
  match expires_at {
    Some(exp) => now >= exp
    None => false
  }
}

///|
fn[K, V, E] ScopedCache::unlink_slot(
  self : ScopedCache[K, V, E],
  idx : Int32,
) -> Unit {
  match self.slots[idx] {
    None => ()
    Some(node) => {
      let prev = node.prev
      let next = node.next
      if prev >= 0 {
        if self.slots[prev] is Some(p) {
          p.next = next
        }
      } else {
        self.head = next
      }
      if next >= 0 {
        if self.slots[next] is Some(n) {
          n.prev = prev
        }
      } else {
        self.tail = prev
      }
      node.prev = -1
      node.next = -1
    }
  }
}

///|
fn[K, V, E] ScopedCache::push_head_slot(
  self : ScopedCache[K, V, E],
  idx : Int32,
) -> Unit {
  match self.slots[idx] {
    None => ()
    Some(node) => {
      node.prev = -1
      node.next = self.head
      if self.head >= 0 {
        if self.slots[self.head] is Some(h) {
          h.prev = idx
        }
      } else {
        self.tail = idx
      }
      self.head = idx
    }
  }
}

///|
fn[K, V, E] ScopedCache::move_to_head(
  self : ScopedCache[K, V, E],
  idx : Int32,
) -> Unit {
  if self.head == idx {
    return
  }
  self.unlink_slot(idx)
  self.push_head_slot(idx)
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::remove_slot(
  self : ScopedCache[K, V, E],
  idx : Int32,
) -> ScopedEntryHandle? {
  guard self.slots[idx] is Some(node) else { return None }
  if node.state is Pending(fid) {
    if self.in_flight.get(node.key) is Some(flight) && flight.id == fid {
      flight.invalidated = true
      ignore(self.in_flight.remove(node.key))
    }
  }
  let handle = node.entry_handle
  self.unlink_slot(idx)
  ignore(self.index_by_key.remove(node.key))
  self.slots[idx] = None
  self.free_slots.push(idx)
  handle
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::put_pending_slot_collect_evicted(
  self : ScopedCache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Array[ScopedEntryHandle] {
  let evicted : Array[ScopedEntryHandle] = []
  if self.index_by_key.length() >= self.capacity {
    self.prune_expired_to_pending()
  }
  while self.index_by_key.length() >= self.capacity && self.tail >= 0 {
    if self.remove_slot(self.tail) is Some(old_handle) {
      evicted.push(old_handle)
    }
    self.evictions = self.evictions + 1L
  }
  let node : ScopedCacheNode[K, V, E] = {
    key,
    state: Pending(flight_id),
    entry_handle: None,
    expires_at: None,
    prev: -1,
    next: -1,
  }
  let idx = self.alloc_slot(node)
  self.index_by_key[key] = idx
  self.push_head_slot(idx)
  evicted
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::has_pending_slot(
  self : ScopedCache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Bool {
  self.index_by_key.get(key) is Some(idx) &&
  self.slots[idx] is Some(node) &&
  node.state is Pending(fid) &&
  fid == flight_id
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::remove_pending_slot_if_match(
  self : ScopedCache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Unit {
  if self.index_by_key.get(key) is Some(idx) &&
    self.slots[idx] is Some(node) &&
    node.state is Pending(fid) &&
    fid == flight_id {
    ignore(self.remove_slot(idx))
  }
}

///|
fn[K, V, E] ScopedCache::alloc_slot(
  self : ScopedCache[K, V, E],
  node : ScopedCacheNode[K, V, E],
) -> Int32 {
  match self.free_slots.pop() {
    Some(idx) => {
      self.slots[idx] = Some(node)
      idx
    }
    None => {
      let idx = self.slots.length()
      self.slots.push(Some(node))
      idx
    }
  }
}

///|
async fn[K, V, E] ScopedCache::release_handle(
  self : ScopedCache[K, V, E],
  handle : ScopedEntryHandle,
  exit~ : @Concurrent.ExitStatus = @Concurrent.ExitStatus::Succeeded,
) -> Array[@Concurrent.CleanupFailure] noraise {
  handle.release_requested = true
  if handle.active_leases > 0 || handle.closed {
    return []
  }
  handle.closed = true
  close_scoped_entry_protected(handle.scope, exit, self.cleanup_timeout_ms)
}

///|
fn[K, V, E] ScopedCache::bind_preheld_lease(
  self : ScopedCache[K, V, E],
  handle : ScopedEntryHandle,
  caller_scope : @Async.AsyncScope,
) -> Result[Unit, String] {
  if caller_scope.is_closed() {
    return Err("cannot borrow from scoped cache: caller scope already closed")
  }
  caller_scope.add_finalizer("scoped-cache-lease", _exit => {
    if handle.active_leases > 0 {
      handle.active_leases = handle.active_leases - 1
    }
    if handle.active_leases <= 0 && handle.release_requested && !handle.closed {
      handle.closed = true
      ignore(
        close_scoped_entry_protected(
          handle.scope,
          @Concurrent.ExitStatus::Succeeded,
          self.cleanup_timeout_ms,
        ),
      )
    }
    Ok(())
  })
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::prune_expired_to_pending(
  self : ScopedCache[K, V, E],
) -> Unit {
  if self.ttl_ms is None && self.time_to_live is None {
    return
  }
  let now = self.now_ms()
  let expired_idxs : Array[Int32] = []
  let mut cur = self.tail
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let prev = node.prev
        if self.is_expired(node.expires_at, now) {
          expired_idxs.push(cur)
        }
        cur = prev
      }
      None => break
    }
  }
  for idx in expired_idxs {
    if self.remove_slot(idx) is Some(handle) {
      handle.release_requested = true
      self.pending_close.push(handle)
    }
  }
}

///|
async fn[K, V, E] ScopedCache::drain_pending_closes(
  self : ScopedCache[K, V, E],
) -> Int32 noraise {
  if self.pending_close.is_empty() {
    return 0
  }
  let handles = self.pending_close.copy()
  self.pending_close.clear()
  let mut closed = 0
  for h in handles {
    if !h.closed && h.active_leases <= 0 {
      ignore(self.release_handle(h))
      closed = closed + 1
    } else {
      h.release_requested = true
    }
  }
  closed
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::put_lru_collect_evicted(
  self : ScopedCache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
  entry_handle : ScopedEntryHandle?,
  expires_at : Int64?,
) -> Array[ScopedEntryHandle] {
  let evicted : Array[ScopedEntryHandle] = []
  match self.index_by_key.get(key) {
    Some(idx) =>
      if self.slots[idx] is Some(node) {
        if node.state is Pending(fid) {
          if self.in_flight.get(key) is Some(flight) && flight.id == fid {
            flight.invalidated = true
            ignore(self.in_flight.remove(key))
          }
        }
        if node.entry_handle is Some(old_handle) {
          evicted.push(old_handle)
        }
        node.state = Ready(exit)
        node.entry_handle = entry_handle
        node.expires_at = expires_at
      }
    None => {
      if self.index_by_key.length() >= self.capacity {
        self.prune_expired_to_pending()
      }
      while self.index_by_key.length() >= self.capacity && self.tail >= 0 {
        if self.remove_slot(self.tail) is Some(old_handle) {
          evicted.push(old_handle)
        }
        self.evictions = self.evictions + 1L
      }
      let node : ScopedCacheNode[K, V, E] = {
        key,
        state: Ready(exit),
        entry_handle,
        expires_at,
        prev: -1,
        next: -1,
      }
      let idx = self.alloc_slot(node)
      self.index_by_key[key] = idx
      self.push_head_slot(idx)
    }
  }
  evicted
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::remove_in_flight_if_match(
  self : ScopedCache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Unit {
  if self.in_flight.get(key) is Some(entry) && entry.id == flight_id {
    ignore(self.in_flight.remove(key))
  }
}

///|
fn[K : Eq + Hash, V, E] ScopedCache::remove_refresh_token(
  self : ScopedCache[K, V, E],
  key : K,
  token_id : UInt64,
) -> Unit {
  match self.active_refreshes.get(key) {
    None => ()
    Some(tokens) => {
      for i in 0..<tokens.length() {
        if tokens[i].id == token_id {
          ignore(tokens.remove(i))
          break
        }
      }
      if tokens.is_empty() {
        ignore(self.active_refreshes.remove(key))
      }
    }
  }
}

///|
/// Seed or overwrite `key` with a successful `value` without running the lookup function,
/// closing any replaced or LRU-evicted entry scopes safely under cancellation protection
/// (Effect `ScopedCache.set` parity).
pub async fn[K : Eq + Hash, V, E] ScopedCache::set(
  self : ScopedCache[K, V, E],
  key : K,
  value : V,
) -> Unit noraise {
  if self.closed {
    return
  }
  self.prune_expired_to_pending()
  let exit : @Concurrent.Exit[V, E] = ExitSuccess(value)
  match self.compute_ttl_decision(exit, key) {
    DoNotCache => ()
    CacheForever => {
      let evicted = self.put_lru_collect_evicted(key, exit, None, None)
      for s in evicted {
        self.pending_close.push(s)
      }
    }
    CacheUntil(expires_at) => {
      let evicted = self.put_lru_collect_evicted(
        key,
        exit,
        None,
        Some(expires_at),
      )
      for s in evicted {
        self.pending_close.push(s)
      }
    }
  }
  ignore(self.drain_pending_closes())
}

///|
/// Look up `key` without triggering a lookup (Effect `ScopedCache.getOption`):
/// respects TTL and updates LRU recency. A lookup still in flight for `key` is
/// awaited, as in Effect (this caller then counts as one of its waiters), and its
/// result returned. A cached failure is returned as that failure; a miss or an
/// expired entry gives `Success(None)`, and a closed cache `Interrupted`.
pub async fn[K : Eq + Hash, V, E] ScopedCache::get_option(
  self : ScopedCache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V?, E] noraise {
  if self.closed {
    return Interrupted(Shutdown("scoped cache closed"))
  }
  match self.index_by_key.get(key) {
    Some(idx) if self.slots[idx] is Some(node) =>
      match node.state {
        Pending(_) => ()
        Ready(exit) => {
          if !self.is_expired(node.expires_at, self.now_ms()) {
            self.move_to_head(idx)
            self.hits = self.hits + 1L
            return exit.to_outcome().map(v => Some(v))
          }
          if self.remove_slot(idx) is Some(handle) {
            handle.release_requested = true
            self.pending_close.push(handle)
          }
          ignore(self.drain_pending_closes())
          return Success(None)
        }
      }
    _ => ()
  }
  match self.in_flight.get(key) {
    Some(flight) => {
      let exit = flight.join()
      if flight.aborted && !exit.is_success() {
        // Superseded by an invalidation or abandoned by its leader: no entry.
        Success(None)
      } else {
        exit.to_outcome().map(v => Some(v))
      }
    }
    None => Success(None)
  }
}

///|
/// Non-blocking cache hit check for `key` respecting TTL and updating LRU recency
/// (Effect `ScopedCache.getSuccess`); a cached failure gives `None`.
/// Expired entry scopes are queued for cleanup on the next async cache operation.
pub fn[K : Eq + Hash, V, E] ScopedCache::get_success(
  self : ScopedCache[K, V, E],
  key : K,
) -> V? {
  if self.closed {
    return None
  }
  match self.index_by_key.get(key) {
    None => None
    Some(idx) =>
      match self.slots[idx] {
        None => None
        Some(node) =>
          match node.state {
            Pending(_) => None
            Ready(exit) =>
              if self.is_expired(node.expires_at, self.now_ms()) {
                if self.remove_slot(idx) is Some(handle) {
                  handle.release_requested = true
                  self.pending_close.push(handle)
                }
                None
              } else {
                match exit {
                  ExitSuccess(v) => {
                    self.move_to_head(idx)
                    self.hits = self.hits + 1L
                    Some(v)
                  }
                  ExitFailure(_) => None
                }
              }
          }
      }
  }
}

///|
/// Return all non-expired keys currently in this scoped cache: like Effect, keys
/// whose lookup is still running come first, then cached keys in MRU-to-LRU order.
pub fn[K : Eq + Hash, V, E] ScopedCache::keys(
  self : ScopedCache[K, V, E],
) -> Array[K] {
  if self.closed {
    return []
  }
  let now = self.now_ms()
  let out : Array[K] = []
  let expired : Array[Int32] = []
  let mut cur = self.head
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let next = node.next
        match node.state {
          Pending(_) => out.push(node.key)
          Ready(_) =>
            if self.is_expired(node.expires_at, now) {
              expired.push(cur)
            } else {
              out.push(node.key)
            }
        }
        cur = next
      }
      None => break
    }
  }
  // Release expired scopes oldest-first (tail -> head).
  for i = expired.length() - 1; i >= 0; i = i - 1 {
    if self.remove_slot(expired[i]) is Some(handle) {
      handle.release_requested = true
      self.pending_close.push(handle)
    }
  }
  out
}

///|
/// Return `true` if `key` is cached and not expired, or its lookup is still
/// running (Effect `ScopedCache.has` counts pending entries).
#alias(has)
pub fn[K : Eq + Hash, V, E] ScopedCache::contains(
  self : ScopedCache[K, V, E],
  key : K,
) -> Bool {
  if self.closed {
    return false
  }
  match self.index_by_key.get(key) {
    None => self.in_flight.get(key) is Some(_)
    Some(idx) =>
      match self.slots[idx] {
        None => false
        Some(node) =>
          match node.state {
            Pending(_) => true
            Ready(_) =>
              if self.is_expired(node.expires_at, self.now_ms()) {
                if self.remove_slot(idx) is Some(handle) {
                  handle.release_requested = true
                  self.pending_close.push(handle)
                }
                false
              } else {
                true
              }
          }
      }
  }
}

///|
/// Like Effect, a pending entry for a `key` not yet cached takes its capacity
/// slot before its lookup runs, so the least recently used entries are evicted
/// (and released) first. `extra` counts pending lookups not in `in_flight`.
async fn[K : Eq + Hash, V, E] ScopedCache::evict_for_pending(
  self : ScopedCache[K, V, E],
  key : K,
  extra : Int32,
) -> Unit noraise {
  if self.index_by_key.get(key) is Some(_) {
    return
  }
  let evicted : Array[ScopedEntryHandle] = []
  while self.index_by_key.length() + extra > self.capacity && self.tail >= 0 {
    if self.remove_slot(self.tail) is Some(old_handle) {
      evicted.push(old_handle)
    }
    self.evictions = self.evictions + 1L
  }
  for old_handle in evicted {
    ignore(self.release_handle(old_handle))
  }
}

///|
/// Return the number of entries currently stored in this scoped cache (Effect
/// `ScopedCache.size`): a key whose lookup is still running counts, and an
/// expired entry is counted until an access notices it.
pub fn[K : Eq + Hash, V, E] ScopedCache::size(
  self : ScopedCache[K, V, E],
) -> Int32 {
  let mut n = self.index_by_key.length()
  self.in_flight.each((k, _) => if self.index_by_key.get(k) is None { n += 1 })
  n
}

///|
/// Return a `CacheStats` snapshot of hits, misses, live size, in-flight lookups, and evictions.
pub fn[K, V, E] ScopedCache::stats(self : ScopedCache[K, V, E]) -> CacheStats {
  let mut ready = 0
  for slot in self.slots {
    if slot is Some(node) && node.state is Ready(_) {
      ready = ready + 1
    }
  }
  {
    hits: self.hits,
    misses: self.misses,
    size: ready,
    in_flight: self.in_flight.length(),
    evictions: self.evictions,
  }
}

///|
/// Look up `key`, returning a cached live resource or acquiring a new one in its own
/// dedicated child `@Async.AsyncScope` with singleflight deduplication.
/// When `scope` is supplied, the caller acquires a ref-counted lease on the entry's child
/// scope so invalidation, eviction, refresh, or cache close waits until all active
/// borrowers close their scopes before running the entry's finalizers.
pub async fn[K : Eq + Hash, V, E] ScopedCache::get(
  self : ScopedCache[K, V, E],
  key : K,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[V, E] noraise {
  if self.closed {
    return @Concurrent.Outcome::Interrupted(Shutdown("scoped cache closed"))
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("scoped cache get cancelled"),
    )
  }
  if scope is Some(cs) && cs.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot borrow from scoped cache: caller scope already closed",
      location: "ScopedCache::get",
    })
  }
  // 1. Check LRU cache for a live hit (releasing any expired entry's handle cleanly).
  match self.index_by_key.get(key) {
    Some(idx) =>
      match self.slots[idx] {
        Some(node) =>
          match node.state {
            Pending(_) => ()
            Ready(exit) =>
              if self.is_expired(node.expires_at, self.now_ms()) {
                if self.remove_slot(idx) is Some(expired_handle) {
                  ignore(self.release_handle(expired_handle))
                }
              } else {
                self.move_to_head(idx)
                self.hits = self.hits + 1L
                if scope is Some(cs) &&
                  exit.is_success() &&
                  node.entry_handle is Some(handle) {
                  handle.active_leases = handle.active_leases + 1
                  match self.bind_preheld_lease(handle, cs) {
                    Ok(_) => ()
                    Err(msg) => {
                      if handle.active_leases > 0 {
                        handle.active_leases = handle.active_leases - 1
                      }
                      if handle.active_leases <= 0 &&
                        handle.release_requested &&
                        !handle.closed {
                        ignore(self.release_handle(handle))
                      }
                      return @Concurrent.Outcome::Defect({
                        message: msg,
                        location: "ScopedCache::get",
                      })
                    }
                  }
                }
                ignore(self.drain_pending_closes())
                return exit.to_outcome()
              }
          }
        None => ()
      }
    None => ()
  }
  ignore(self.drain_pending_closes())
  if self.closed {
    return @Concurrent.Outcome::Interrupted(Shutdown("scoped cache closed"))
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("scoped cache get cancelled"),
    )
  }
  // 2. Join an already-running singleflight lookup if present.
  match self.in_flight.get(key) {
    Some(flight) => {
      self.misses = self.misses + 1L
      let mut preheld = false
      if scope is Some(_) {
        flight.handle.active_leases = flight.handle.active_leases + 1
        preheld = true
      }
      defer (if preheld {
        preheld = false
        if flight.handle.active_leases > 0 {
          flight.handle.active_leases = flight.handle.active_leases - 1
        }
        if flight.handle.active_leases <= 0 &&
          flight.handle.release_requested &&
          !flight.handle.closed {
          self.pending_close.push(flight.handle)
        }
      })
      let exit = flight.join()
      if flight.aborted &&
        !exit.is_success() &&
        !self.closed &&
        !@async.is_being_cancelled() {
        // The flight produced nothing usable (its leader was cancelled with no
        // follower attached yet, or an invalidation superseded it): retry, which
        // joins the next flight or makes this caller the new leader.
        if preheld {
          preheld = false
          if flight.handle.active_leases > 0 {
            flight.handle.active_leases = flight.handle.active_leases - 1
          }
          if flight.handle.active_leases <= 0 &&
            flight.handle.release_requested &&
            !flight.handle.closed {
            ignore(self.release_handle(flight.handle))
          }
        }
        return self.get(key, scope?)
      }
      if scope is Some(cs) && exit.is_success() && preheld {
        match self.bind_preheld_lease(flight.handle, cs) {
          Ok(_) => {
            preheld = false
            return exit.to_outcome()
          }
          Err(msg) => {
            preheld = false
            if flight.handle.active_leases > 0 {
              flight.handle.active_leases = flight.handle.active_leases - 1
            }
            if flight.handle.active_leases <= 0 &&
              flight.handle.release_requested &&
              !flight.handle.closed {
              ignore(self.release_handle(flight.handle))
            }
            return @Concurrent.Outcome::Defect({
              message: msg,
              location: "ScopedCache::get",
            })
          }
        }
      }
      if preheld {
        preheld = false
        if flight.handle.active_leases > 0 {
          flight.handle.active_leases = flight.handle.active_leases - 1
        }
        if flight.handle.active_leases <= 0 &&
          flight.handle.release_requested &&
          !flight.handle.closed {
          ignore(self.release_handle(flight.handle))
        }
      }
      return exit.to_outcome()
    }
    None => ()
  }
  // 3. Become the singleflight leader for `key`.
  self.misses = self.misses + 1L
  let flight_id = next_flight_id()
  let entry_scope = @Async.AsyncScope::new()
  let handle : ScopedEntryHandle = {
    scope: entry_scope,
    active_leases: 0,
    release_requested: false,
    closed: false,
  }
  let mut leader_preheld = false
  if scope is Some(_) {
    handle.active_leases = handle.active_leases + 1
    leader_preheld = true
  }
  let flight : ScopedInFlightEntry[V, E] = {
    id: flight_id,
    handle,
    deferred: @Async.Deferred::new(),
    invalidated: false,
    aborted: false,
    waiters: 0,
    wake: @cond_var.Cond(),
  }
  self.in_flight[key] = flight
  let pending_evicted = self.put_pending_slot_collect_evicted(key, flight_id)
  for old_handle in pending_evicted {
    ignore(self.release_handle(old_handle))
  }
  ignore(self.drain_pending_closes())
  let mut settled = false
  let mut scope_owned = true
  defer (if !settled {
    settled = true
    self.remove_in_flight_if_match(key, flight_id)
    self.remove_pending_slot_if_match(key, flight_id)
    if leader_preheld {
      leader_preheld = false
      if handle.active_leases > 0 {
        handle.active_leases = handle.active_leases - 1
      }
    }
    if scope_owned {
      scope_owned = false
      handle.release_requested = true
      self.pending_close.push(handle)
    }
    flight.aborted = true
    ignore(
      flight.deferred.complete(
        ExitFailure(
          @Concurrent.Cause::interrupt(
            UserRequested("scoped cache singleflight leader aborted"),
          ),
        ),
      ),
    )
  })
  // Cancelling the leader while followers await `flight` keeps the lookup running
  // for them (Effect `ScopedCache.get`); cancelling it when nobody else waits
  // interrupts the lookup promptly and finalizes its partial entry scope.
  let res : @Concurrent.Outcome[V, E] = match
    run_shared_lookup(
      flight.wake,
      () => flight.waiters,
      () => (self.lookup)(key, entry_scope),
      "ScopedCache::get",
      () => {
        flight.aborted = true
        self.remove_in_flight_if_match(key, flight_id)
        self.remove_pending_slot_if_match(key, flight_id)
        ignore(
          flight.deferred.complete(
            ExitFailure(
              @Concurrent.Cause::interrupt(
                UserRequested("scoped cache singleflight leader aborted"),
              ),
            ),
          ),
        )
      },
    ) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("scoped cache lookup cancelled"),
      )
  }
  self.remove_in_flight_if_match(key, flight_id)
  match res {
    Success(v) =>
      // Effect keeps the pending get entry in the map from start; refresh/set
      // replace that entry, and get completion only mutates its own entry if it
      // is still mapped. Here pending lives in `in_flight`, so skip publishing
      // when the slot is already filled (e.g. concurrent refresh wrote first).
      if !flight.invalidated &&
        !self.closed &&
        self.has_pending_slot(key, flight_id) {
        // A leader cancelled after the shared lookup completed still publishes
        // the value for its followers and the cache, but takes no lease itself.
        let leader_cancelled = @async.is_being_cancelled()
        let exit = @Concurrent.Exit::succeed(v)
        let mut lease_bind_err : String? = None
        if leader_cancelled && leader_preheld {
          leader_preheld = false
          if handle.active_leases > 0 {
            handle.active_leases = handle.active_leases - 1
          }
        }
        if scope is Some(cs) && leader_preheld {
          match self.bind_preheld_lease(handle, cs) {
            Ok(_) => leader_preheld = false
            Err(msg) => {
              leader_preheld = false
              if handle.active_leases > 0 {
                handle.active_leases = handle.active_leases - 1
              }
              lease_bind_err = Some(msg)
            }
          }
        }
        match self.compute_ttl_decision(exit, key) {
          DoNotCache => {
            self.remove_pending_slot_if_match(key, flight_id)
            scope_owned = false
            let cfs = self.release_handle(handle)
            ignore(self.drain_pending_closes())
            let out = @Concurrent.Outcome::Success(v).attach_cleanup_failures(
              cfs[:],
              location="ScopedCache::get",
            )
            settled = true
            ignore(
              flight.deferred.complete(@Concurrent.Exit::from_outcome(out)),
            )
            if leader_cancelled {
              @Concurrent.Outcome::Interrupted(
                UserRequested("scoped cache get cancelled"),
              )
            } else {
              match lease_bind_err {
                Some(msg) =>
                  @Concurrent.Outcome::Defect({
                    message: msg,
                    location: "ScopedCache::get",
                  })
                None => out
              }
            }
          }
          CacheForever | CacheUntil(_) as dec => {
            let exp = match dec {
              CacheUntil(ts) => Some(ts)
              _ => None
            }
            scope_owned = false
            let evicted = self.put_lru_collect_evicted(
              key,
              exit,
              Some(handle),
              exp,
            )
            for old_handle in evicted {
              ignore(self.release_handle(old_handle))
            }
            ignore(self.drain_pending_closes())
            settled = true
            ignore(flight.deferred.complete(exit))
            if leader_cancelled {
              @Concurrent.Outcome::Interrupted(
                UserRequested("scoped cache get cancelled"),
              )
            } else {
              match lease_bind_err {
                Some(msg) =>
                  @Concurrent.Outcome::Defect({
                    message: msg,
                    location: "ScopedCache::get",
                  })
                None => @Concurrent.Outcome::Success(v)
              }
            }
          }
        }
      } else {
        self.remove_pending_slot_if_match(key, flight_id)
        scope_owned = false
        if leader_preheld {
          leader_preheld = false
          if handle.active_leases > 0 {
            handle.active_leases = handle.active_leases - 1
          }
        }
        if !self.closed && !@async.is_being_cancelled() {
          // Like Effect: invalidated while running, or superseded by refresh/set
          // that already filled the slot — still hand the value to waiters; only
          // the cache forgets this lookup's entry, and its scope is released.
          let cfs = self.release_handle(handle)
          let out = @Concurrent.Outcome::Success(v).attach_cleanup_failures(
            cfs[:],
            location="ScopedCache::get",
          )
          settled = true
          ignore(flight.deferred.complete(@Concurrent.Exit::from_outcome(out)))
          return out
        }
        let reason : @Concurrent.CancelReason = if self.closed {
          Shutdown("scoped cache closed during lookup")
        } else {
          UserRequested("scoped cache lookup cancelled")
        }
        let cfs = self.release_handle(
          handle,
          exit=@Concurrent.ExitStatus::Interrupted(reason),
        )
        let out : @Concurrent.Outcome[V, E] = @Concurrent.Outcome::Interrupted(
          reason,
        ).attach_cleanup_failures(cfs[:], location="ScopedCache::get")
        // Followers of a cancelled leader retry instead of observing its interruption.
        flight.aborted = !self.closed
        settled = true
        ignore(flight.deferred.complete(@Concurrent.Exit::from_outcome(out)))
        out
      }
    other => {
      scope_owned = false
      if leader_preheld {
        leader_preheld = false
        if handle.active_leases > 0 {
          handle.active_leases = handle.active_leases - 1
        }
      }
      let cfs = self.release_handle(handle, exit=other.exit_status())
      let out = other.attach_cleanup_failures(
        cfs[:],
        location="ScopedCache::get",
      )
      let exit = @Concurrent.Exit::from_outcome(out)
      if self.time_to_live is Some(_) &&
        !flight.invalidated &&
        !self.closed &&
        self.has_pending_slot(key, flight_id) &&
        !@async.is_being_cancelled() &&
        !other.is_interrupted() {
        match self.compute_ttl_decision(exit, key) {
          DoNotCache => self.remove_pending_slot_if_match(key, flight_id)
          CacheForever => {
            let evicted = self.put_lru_collect_evicted(key, exit, None, None)
            for old_handle in evicted {
              ignore(self.release_handle(old_handle))
            }
          }
          CacheUntil(ts) => {
            let evicted = self.put_lru_collect_evicted(
              key,
              exit,
              None,
              Some(ts),
            )
            for old_handle in evicted {
              ignore(self.release_handle(old_handle))
            }
          }
        }
      } else {
        self.remove_pending_slot_if_match(key, flight_id)
      }
      settled = true
      ignore(flight.deferred.complete(exit))
      out
    }
  }
}

///|
/// Force a fresh lookup for `key` (Effect `ScopedCache.refresh`).
///
/// - Missing key (not cached and not in-flight): same as `get` — joins
///   singleflight so a concurrent `get` shares the pending entry (Effect
///   falls through to `get` when the map has no key).
/// - Existing key (cached or in-flight): runs an independent lookup in a new
///   child `@Async.AsyncScope` and, on a non-interrupted completion, always
///   writes the result back — even when `invalidate` / `invalidate_all` ran
///   during the refresh (Effect does not re-check the map before `set`).
///   Replaced/LRU-evicted handles are released under cancellation protection;
///   active borrower leases delay finalization until those borrower scopes close.
pub async fn[K : Eq + Hash, V, E] ScopedCache::refresh(
  self : ScopedCache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V, E] noraise {
  if self.closed {
    return @Concurrent.Outcome::Interrupted(Shutdown("scoped cache closed"))
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("scoped cache refresh cancelled"),
    )
  }
  ignore(self.drain_pending_closes())
  // Effect: `if (!MutableHashMap.has(map, key)) return get(...)`. Pending gets
  // live in `in_flight` here the way Effect stores them in the map.
  let existing = self.index_by_key.get(key) is Some(_) ||
    self.in_flight.get(key) is Some(_)
  if !existing {
    return self.get(key)
  }
  let token : ScopedRefreshToken = { id: next_flight_id(), }
  match self.active_refreshes.get(key) {
    Some(tokens) => tokens.push(token)
    None => self.active_refreshes[key] = [token]
  }
  self.evict_for_pending(key, 1)
  let new_scope = @Async.AsyncScope::new()
  let new_handle : ScopedEntryHandle = {
    scope: new_scope,
    active_leases: 0,
    release_requested: false,
    closed: false,
  }
  let mut scope_owned = true
  defer {
    self.remove_refresh_token(key, token.id)
    if scope_owned {
      scope_owned = false
      new_handle.release_requested = true
      self.pending_close.push(new_handle)
    }
  }
  let res : @Concurrent.Outcome[V, E] = match
    (@async.handle_cancellation(() => (self.lookup)(key, new_scope)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "scoped cache refresh raised: \{@debug.to_string(err)}",
            location: "ScopedCache::refresh",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("scoped cache refresh cancelled"),
      )
  }
  match res {
    Success(v) =>
      // Effect only skips the write when the lookup was interrupted or the
      // cache closed; invalidate during refresh must not drop a successful set.
      if self.closed {
        scope_owned = false
        let reason : @Concurrent.CancelReason = Shutdown(
          "scoped cache closed during refresh",
        )
        let cfs = self.release_handle(
          new_handle,
          exit=@Concurrent.ExitStatus::Interrupted(reason),
        )
        @Concurrent.Outcome::Interrupted(reason).attach_cleanup_failures(
          cfs[:],
          location="ScopedCache::refresh",
        )
      } else {
        let exit = @Concurrent.Exit::succeed(v)
        match self.compute_ttl_decision(exit, key) {
          DoNotCache => {
            scope_owned = false
            let cfs = self.release_handle(new_handle)
            ignore(self.drain_pending_closes())
            @Concurrent.Outcome::Success(v).attach_cleanup_failures(
              cfs[:],
              location="ScopedCache::refresh",
            )
          }
          CacheForever | CacheUntil(_) as dec => {
            let exp = match dec {
              CacheUntil(ts) => Some(ts)
              _ => None
            }
            scope_owned = false
            let evicted = self.put_lru_collect_evicted(
              key,
              exit,
              Some(new_handle),
              exp,
            )
            let all_cfs : Array[@Concurrent.CleanupFailure] = []
            for old_handle in evicted {
              let cfs = self.release_handle(old_handle)
              for cf in cfs {
                all_cfs.push(cf)
              }
            }
            ignore(self.drain_pending_closes())
            @Concurrent.Outcome::Success(v).attach_cleanup_failures(
              all_cfs[:],
              location="ScopedCache::refresh",
            )
          }
        }
      }
    other => {
      scope_owned = false
      let cfs = self.release_handle(new_handle, exit=other.exit_status())
      let out = other.attach_cleanup_failures(
        cfs[:],
        location="ScopedCache::refresh",
      )
      // Effect always `set`s a non-interrupted refresh exit, including after
      // invalidate; failure caching still respects TTL / DoNotCache.
      if self.time_to_live is Some(_) && !self.closed && !other.is_interrupted() {
        let exit = @Concurrent.Exit::from_outcome(out)
        match self.compute_ttl_decision(exit, key) {
          DoNotCache => ()
          CacheForever => {
            let evicted = self.put_lru_collect_evicted(key, exit, None, None)
            for old_handle in evicted {
              ignore(self.release_handle(old_handle))
            }
          }
          CacheUntil(ts) => {
            let evicted = self.put_lru_collect_evicted(
              key,
              exit,
              None,
              Some(ts),
            )
            for old_handle in evicted {
              ignore(self.release_handle(old_handle))
            }
          }
        }
      }
      out
    }
  }
}

///|
/// Remove `key` from the cache, detach any in-flight lookup/refresh, and release the removed
/// entry's child handle (closing immediately if unborrowed, or when the last borrower scope
/// closes). Returns `true` if a cached entry was removed.
pub async fn[K : Eq + Hash, V, E] ScopedCache::invalidate(
  self : ScopedCache[K, V, E],
  key : K,
) -> Bool noraise {
  if self.in_flight.get(key) is Some(flight) {
    flight.invalidated = true
    ignore(self.in_flight.remove(key))
  }
  let removed = match self.index_by_key.get(key) {
    Some(idx) => {
      let was_ready = match self.slots[idx] {
        Some(node) => node.state is Ready(_)
        None => false
      }
      if self.remove_slot(idx) is Some(handle) {
        ignore(self.release_handle(handle))
      }
      was_ready
    }
    None => false
  }
  ignore(self.drain_pending_closes())
  removed
}

///|
/// Invalidate the entry for `key` when it holds a successful value satisfying
/// `predicate` (Effect `ScopedCache.invalidateWhen`), releasing its scope.
/// Returns `true` when the entry was removed; a miss, an expired entry, a
/// cached failure or a value failing `predicate` give `false`.
pub async fn[K : Eq + Hash, V, E] ScopedCache::invalidate_when(
  self : ScopedCache[K, V, E],
  key : K,
  predicate : (V) -> Bool,
) -> Bool noraise {
  if self.closed {
    return false
  }
  if self.in_flight.get(key) is Some(flight) {
    ignore(flight.join())
  }
  guard self.index_by_key.get(key) is Some(idx) && self.slots[idx] is Some(node) else {
    return false
  }
  guard node.state is Ready(exit) else { return false }
  if self.is_expired(node.expires_at, self.now_ms()) {
    if self.remove_slot(idx) is Some(handle) {
      handle.release_requested = true
      self.pending_close.push(handle)
    }
    ignore(self.drain_pending_closes())
    return false
  }
  guard exit is ExitSuccess(v) && predicate(v) else { return false }
  self.invalidate(key)
}

///|
/// Remove all cached entries whose key satisfies `predicate`, detach any matching active
/// in-flight lookups/refreshes, and release each removed entry's child handle.
/// Returns the number of matching cached entries removed.
pub async fn[K : Eq + Hash, V, E] ScopedCache::invalidate_keys_when(
  self : ScopedCache[K, V, E],
  predicate : (K) -> Bool,
) -> Int32 noraise {
  let inflight_keys : Array[K] = []
  self.in_flight.each((k, _flight) => if predicate(k) { inflight_keys.push(k) })
  for k in inflight_keys {
    if self.in_flight.get(k) is Some(flight) {
      flight.invalidated = true
      ignore(self.in_flight.remove(k))
    }
  }
  let to_remove : Array[Int32] = []
  let mut ready_removed = 0
  let mut cur = self.head
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let next = node.next
        if predicate(node.key) {
          if node.state is Ready(_) {
            ready_removed = ready_removed + 1
          }
          to_remove.push(cur)
        }
        cur = next
      }
      None => break
    }
  }
  let handles_to_release : Array[ScopedEntryHandle] = []
  for idx in to_remove {
    if self.remove_slot(idx) is Some(handle) {
      handles_to_release.push(handle)
    }
  }
  for handle in handles_to_release {
    ignore(self.release_handle(handle))
  }
  ignore(self.drain_pending_closes())
  ready_removed
}

///|
/// Remove every entry from the cache, detach all in-flight lookups/refreshes, and release
/// every entry's child handle (closing unborrowed scopes immediately; borrowed scopes close
/// once all borrowers finish). Returns the total number of entry scopes closed immediately.
pub async fn[K, V, E] ScopedCache::invalidate_all(
  self : ScopedCache[K, V, E],
) -> Int32 noraise {
  self.invalidation_epoch = self.invalidation_epoch + 1UL
  self.in_flight.each((_k, flight) => flight.invalidated = true)
  self.in_flight.clear()
  // Pending closes (earlier expirations) first, then least recently used first.
  let to_release : Array[ScopedEntryHandle] = []
  for h in self.pending_close {
    to_release.push(h)
  }
  let mut cur = self.tail
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        if node.entry_handle is Some(handle) {
          to_release.push(handle)
        }
        cur = node.prev
      }
      None => break
    }
  }
  self.pending_close.clear()
  self.index_by_key.clear()
  self.slots.clear()
  self.free_slots.clear()
  self.head = -1
  self.tail = -1
  let mut closed = 0
  for h in to_release {
    let was_closed = h.closed
    ignore(self.release_handle(h))
    if !was_closed && h.closed {
      closed = closed + 1
    }
  }
  closed
}

///|
/// Mark this `ScopedCache[K, V, E]` as closed and release every cached entry's child handle
/// inside `@async.protect_from_cancel`. Returns the number of entry scopes closed immediately.
pub async fn[K, V, E] ScopedCache::close(
  self : ScopedCache[K, V, E],
) -> Int32 noraise {
  self.closed = true
  self.invalidate_all()
}
