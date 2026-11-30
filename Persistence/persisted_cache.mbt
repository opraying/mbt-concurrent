///|
/// Operational statistics snapshot for `PersistedCache[K, V, E]`.
#derive(Eq, @debug.Debug)
pub(all) struct PersistedCacheStats {
  l1_hits : Int64
  l2_hits : Int64
  stale_hits : Int64
  misses : Int64
  background_refreshes : Int64
  l2_writes : Int64
}

///|
pub impl Show for PersistedCacheStats with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PersistedCacheStats with Show::{output}

///|
priv struct PersistedL1Node[K, V] {
  key : K
  mut value : V
  mut fresh_until_ms : Int64
  mut stale_until_ms : Int64
  mut prev : Int32
  mut next : Int32
}

///|
priv struct PersistedInFlight[V, E] {
  id : UInt64
  deferred : @Async.Deferred[V, E]
  mut invalidated : Bool
}

///|
priv struct PersistedRefreshToken {
  id : UInt64
  mut invalidated : Bool
}

///|
let next_pcache_id_counter : Ref[UInt64] = Ref(1UL)

///|
fn next_pcache_id() -> UInt64 {
  let id = next_pcache_id_counter.val
  next_pcache_id_counter.val = id + 1UL
  id
}

///|
const INFINITE_DEADLINE_MS : Int64 = 9223372036854775807L

///|
fn duration_to_ms_opt(dur : @Concurrent.Duration) -> Int64? {
  match dur.to_nanos() {
    None => None
    Some(ns) =>
      if ns <= 0L {
        Some(0L)
      } else {
        Some((ns - 1L) / 1_000_000L + 1L)
      }
  }
}

///|
fn parse_int64_view(view : StringView) -> Int64? {
  let len = view.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  if view.code_unit_at(0) == '-' {
    neg = true
    idx = 1
    if len == 1 {
      return None
    }
  }
  let mut acc = 0L
  while idx < len {
    let cu = view.code_unit_at(idx)
    if cu < '0' || cu > '9' {
      return None
    }
    let digit = (cu - '0').to_int64()
    acc = acc * 10L + digit
    idx = idx + 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn encode_cache_envelope(
  fresh_until_ms : Int64,
  stale_until_ms : Int64,
  payload : String,
) -> String {
  "\{fresh_until_ms}|\{stale_until_ms}|\{payload}"
}

///|
fn decode_cache_envelope(raw : String) -> (Int64, Int64, String)? {
  let len = raw.length()
  let mut first_sep = -1
  let mut second_sep = -1
  let mut i = 0
  while i < len {
    if raw.code_unit_at(i) == '|' {
      if first_sep < 0 {
        first_sep = i
      } else {
        second_sep = i
        break
      }
    }
    i = i + 1
  }
  if first_sep <= 0 || second_sep <= first_sep + 1 {
    return None
  }
  let fresh_view = raw[0:first_sep]
  let stale_view = raw[first_sep + 1:second_sep]
  let payload_view = raw[second_sep + 1:len]
  match (parse_int64_view(fresh_view), parse_int64_view(stale_view)) {
    (Some(fresh_ms), Some(stale_ms)) =>
      Some((fresh_ms, stale_ms, payload_view.to_owned()))
    _ => None
  }
}

///|
fn normalize_key_prefix(key_prefix : String) -> String {
  if key_prefix.is_empty() {
    ""
  } else if key_prefix.has_suffix(":") {
    key_prefix
  } else {
    key_prefix + ":"
  }
}

///|
/// Two-tier L1 (in-memory LRU) + L2 (`KeyValueStore`) persisted async cache with
/// singleflight miss deduplication, TTL expiration, and stale-while-revalidate
/// background refresh.
pub struct PersistedCache[K, V, E] {
  priv store : KeyValueStore
  priv capacity : Int32
  priv key_to_string : (K) -> String
  priv encode : (V) -> String
  priv decode : (String) -> Result[V, String]
  priv lookup : async (K) -> @Concurrent.Outcome[V, E]
  priv ttl : @Concurrent.Duration
  priv stale_while_revalidate : @Concurrent.Duration?
  priv clock : @Concurrent.Clock?
  priv index_by_key : Map[K, Int32]
  priv slots : Array[PersistedL1Node[K, V]?]
  priv free_slots : Array[Int32]
  priv mut head : Int32
  priv mut tail : Int32
  priv in_flight : Map[K, PersistedInFlight[V, E]]
  priv active_refreshes : Map[K, Array[PersistedRefreshToken]]
  priv mut invalidation_epoch : UInt64
  priv mut l1_hits : Int64
  priv mut l2_hits : Int64
  priv mut stale_hits : Int64
  priv mut misses : Int64
  priv mut background_refreshes : Int64
  priv mut l2_writes : Int64
}

///|
/// Create a new two-tier `PersistedCache[K, V, E]` backed by an L1 in-memory LRU
/// cache of size `capacity` and an L2 `KeyValueStore` (`store`), with fresh window
/// `ttl` and optional `stale_while_revalidate` grace window.
#alias(new)
pub fn[K : Eq + Hash, V, E] PersistedCache::make(
  store~ : KeyValueStore,
  capacity~ : Int32,
  key_to_string~ : (K) -> String,
  encode~ : (V) -> String,
  decode~ : (String) -> Result[V, String],
  lookup~ : async (K) -> @Concurrent.Outcome[V, E],
  ttl~ : @Concurrent.Duration,
  stale_while_revalidate? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  prefix~ : String = "cache:",
) -> PersistedCache[K, V, E] {
  let cap = if capacity < 1 { 1 } else { capacity }
  let normalized = normalize_key_prefix(prefix)
  let scoped_store = store.prefix_view(normalized)
  {
    store: scoped_store,
    capacity: cap,
    key_to_string,
    encode,
    decode,
    lookup,
    ttl,
    stale_while_revalidate,
    clock,
    index_by_key: Map([]),
    slots: [],
    free_slots: [],
    head: -1,
    tail: -1,
    in_flight: Map([]),
    active_refreshes: Map([]),
    invalidation_epoch: 0UL,
    l1_hits: 0L,
    l2_hits: 0L,
    stale_hits: 0L,
    misses: 0L,
    background_refreshes: 0L,
    l2_writes: 0L,
  }
}

///|
fn[K, V, E] PersistedCache::now_ms(self : PersistedCache[K, V, E]) -> Int64 {
  match self.clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
fn[K, V, E] PersistedCache::compute_deadlines(
  self : PersistedCache[K, V, E],
  now : Int64,
) -> (Int64, Int64) {
  match duration_to_ms_opt(self.ttl) {
    None => (INFINITE_DEADLINE_MS, INFINITE_DEADLINE_MS)
    Some(ttl_ms) => {
      let fresh_until = now + ttl_ms
      let stale_until = match self.stale_while_revalidate {
        None => fresh_until
        Some(swr) =>
          match duration_to_ms_opt(swr) {
            None => INFINITE_DEADLINE_MS
            Some(swr_ms) =>
              if swr_ms > 0L {
                fresh_until + swr_ms
              } else {
                fresh_until
              }
          }
      }
      (fresh_until, stale_until)
    }
  }
}

///|
fn[K, V, E] PersistedCache::unlink_slot(
  self : PersistedCache[K, V, E],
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
fn[K, V, E] PersistedCache::push_head_slot(
  self : PersistedCache[K, V, E],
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
fn[K, V, E] PersistedCache::move_to_head(
  self : PersistedCache[K, V, E],
  idx : Int32,
) -> Unit {
  if self.head == idx {
    return
  }
  self.unlink_slot(idx)
  self.push_head_slot(idx)
}

///|
fn[K : Eq + Hash, V, E] PersistedCache::remove_slot(
  self : PersistedCache[K, V, E],
  idx : Int32,
) -> Unit {
  match self.slots[idx] {
    None => ()
    Some(node) => {
      let key = node.key
      self.unlink_slot(idx)
      ignore(self.index_by_key.remove(key))
      self.slots[idx] = None
      self.free_slots.push(idx)
    }
  }
}

///|
fn[K, V, E] PersistedCache::alloc_slot(
  self : PersistedCache[K, V, E],
  node : PersistedL1Node[K, V],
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
fn[K : Eq + Hash, V, E] PersistedCache::put_l1(
  self : PersistedCache[K, V, E],
  key : K,
  value : V,
  fresh_until_ms : Int64,
  stale_until_ms : Int64,
) -> Unit {
  match self.index_by_key.get(key) {
    Some(idx) => {
      if self.slots[idx] is Some(node) {
        node.value = value
        node.fresh_until_ms = fresh_until_ms
        node.stale_until_ms = stale_until_ms
      }
      self.move_to_head(idx)
    }
    None => {
      while self.index_by_key.length() >= self.capacity && self.tail >= 0 {
        self.remove_slot(self.tail)
      }
      let node : PersistedL1Node[K, V] = {
        key,
        value,
        fresh_until_ms,
        stale_until_ms,
        prev: -1,
        next: -1,
      }
      let idx = self.alloc_slot(node)
      self.index_by_key[key] = idx
      self.push_head_slot(idx)
    }
  }
}

///|
async fn[K : Eq + Hash, V, E] PersistedCache::write_both_tiers(
  self : PersistedCache[K, V, E],
  key : K,
  value : V,
) -> Unit noraise {
  let (fresh_until_ms, stale_until_ms) = self.compute_deadlines(self.now_ms())
  self.put_l1(key, value, fresh_until_ms, stale_until_ms)
  let l2_key = (self.key_to_string)(key)
  let env = encode_cache_envelope(
    fresh_until_ms,
    stale_until_ms,
    (self.encode)(value),
  )
  let res = @async.protect_from_cancel(() => self.store.set(l2_key, env)) catch {
    _ => @Concurrent.Outcome::Failure(StoreError::BackendError("set raised"))
  }
  if res.is_success() {
    self.l2_writes = self.l2_writes + 1L
  }
}

///|
fn[K : Eq + Hash, V, E] PersistedCache::remove_in_flight_if_match(
  self : PersistedCache[K, V, E],
  key : K,
  flight_id : UInt64,
) -> Unit {
  if self.in_flight.get(key) is Some(entry) && entry.id == flight_id {
    ignore(self.in_flight.remove(key))
  }
}

///|
fn[K : Eq + Hash, V, E] PersistedCache::remove_refresh_token(
  self : PersistedCache[K, V, E],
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
fn[K : Eq + Hash, V, E] PersistedCache::trigger_background_refresh(
  self : PersistedCache[K, V, E],
  key : K,
  tg : @async.TaskGroup,
) -> Unit {
  if self.in_flight.contains(key) {
    return
  }
  let flight_id = next_pcache_id()
  let start_epoch = self.invalidation_epoch
  let flight : PersistedInFlight[V, E] = {
    id: flight_id,
    deferred: @Async.Deferred::new(),
    invalidated: false,
  }
  self.in_flight[key] = flight
  self.background_refreshes = self.background_refreshes + 1L
  tg.spawn_bg(() => {
    let mut settled = false
    defer (if !settled {
      settled = true
      self.remove_in_flight_if_match(key, flight_id)
      ignore(
        flight.deferred.complete(
          ExitFailure(
            @Concurrent.Cause::interrupt(
              UserRequested("persisted cache background refresh cancelled"),
            ),
          ),
        ),
      )
    })
    let res : @Concurrent.Outcome[V, E] = match
      (@async.handle_cancellation(() => (self.lookup)(key)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "persisted cache background refresh raised: \{@debug.to_string(err)}",
              location: "PersistedCache::trigger_background_refresh",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("persisted cache background refresh cancelled"),
        )
    }
    self.remove_in_flight_if_match(key, flight_id)
    if res is Success(v) &&
      !flight.invalidated &&
      self.invalidation_epoch == start_epoch {
      self.write_both_tiers(key, v)
    }
    settled = true
    ignore(flight.deferred.complete(@Concurrent.Exit::from_outcome(res)))
  })
}

///|
/// Look up `key` across L1 LRU -> L2 `KeyValueStore` -> singleflight `lookup`.
/// If the entry is within its `stale_while_revalidate` window (`fresh_until <= now < stale_until`),
/// returns the cached stale value immediately and, when `refresh_group` is `Some(tg)`,
/// spawns a deduplicated singleflight background refresh on `tg`.
pub async fn[K : Eq + Hash, V, E] PersistedCache::get(
  self : PersistedCache[K, V, E],
  key : K,
  refresh_group? : @async.TaskGroup,
) -> @Concurrent.Outcome[V, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted cache get cancelled"),
    )
  }
  let now = self.now_ms()
  // 1. Check L1 LRU
  match self.index_by_key.get(key) {
    Some(idx) =>
      match self.slots[idx] {
        Some(node) =>
          if now < node.fresh_until_ms {
            self.move_to_head(idx)
            self.l1_hits = self.l1_hits + 1L
            return @Concurrent.Outcome::Success(node.value)
          } else if now < node.stale_until_ms {
            self.move_to_head(idx)
            self.stale_hits = self.stale_hits + 1L
            if refresh_group is Some(tg) {
              self.trigger_background_refresh(key, tg)
            }
            return @Concurrent.Outcome::Success(node.value)
          } else {
            self.remove_slot(idx)
          }
        None => ()
      }
    None => ()
  }
  // 2. Check L2 KeyValueStore
  let l2_key = (self.key_to_string)(key)
  match self.store.get(l2_key) {
    Success(Some(raw)) =>
      if decode_cache_envelope(raw) is Some((fresh_until, stale_until, payload)) {
        let now2 = self.now_ms()
        if now2 < stale_until {
          if (self.decode)(payload) is Ok(val) {
            self.put_l1(key, val, fresh_until, stale_until)
            if now2 < fresh_until {
              self.l2_hits = self.l2_hits + 1L
            } else {
              self.stale_hits = self.stale_hits + 1L
              if refresh_group is Some(tg) {
                self.trigger_background_refresh(key, tg)
              }
            }
            return @Concurrent.Outcome::Success(val)
          }
        }
      }
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cfs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
    _ => ()
  }
  // 3. Join an existing in-flight singleflight lookup (or background refresh)
  match self.in_flight.get(key) {
    Some(flight) => {
      self.misses = self.misses + 1L
      let exit = flight.deferred.wait()
      return exit.to_outcome()
    }
    None => ()
  }
  // 4. Become singleflight leader for `key`
  self.misses = self.misses + 1L
  let flight_id = next_pcache_id()
  let start_epoch = self.invalidation_epoch
  let flight : PersistedInFlight[V, E] = {
    id: flight_id,
    deferred: @Async.Deferred::new(),
    invalidated: false,
  }
  self.in_flight[key] = flight
  let mut settled = false
  defer (if !settled {
    settled = true
    self.remove_in_flight_if_match(key, flight_id)
    ignore(
      flight.deferred.complete(
        ExitFailure(
          @Concurrent.Cause::interrupt(
            UserRequested("persisted cache singleflight leader aborted"),
          ),
        ),
      ),
    )
  })
  let res : @Concurrent.Outcome[V, E] = @async.protect_from_cancel(() => {
    (self.lookup)(key)
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "persisted cache lookup raised: \{@debug.to_string(err)}",
        location: "PersistedCache::get",
      })
  }
  self.remove_in_flight_if_match(key, flight_id)
  if res is Success(v) &&
    !flight.invalidated &&
    self.invalidation_epoch == start_epoch {
    self.write_both_tiers(key, v)
  }
  settled = true
  ignore(flight.deferred.complete(@Concurrent.Exit::from_outcome(res)))
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted cache get cancelled"),
    )
  }
  res
}

///|
/// Force a fresh lookup for `key` and, on success, update both L1 LRU and L2 `KeyValueStore`
/// unless invalidated while in-flight.
pub async fn[K : Eq + Hash, V, E] PersistedCache::refresh(
  self : PersistedCache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted cache refresh cancelled"),
    )
  }
  let start_epoch = self.invalidation_epoch
  let token : PersistedRefreshToken = {
    id: next_pcache_id(),
    invalidated: false,
  }
  match self.active_refreshes.get(key) {
    Some(tokens) => tokens.push(token)
    None => self.active_refreshes[key] = [token]
  }
  defer self.remove_refresh_token(key, token.id)
  let res : @Concurrent.Outcome[V, E] = @async.protect_from_cancel(() => {
    (self.lookup)(key)
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "persisted cache refresh raised: \{@debug.to_string(err)}",
        location: "PersistedCache::refresh",
      })
  }
  if res is Success(v) &&
    !token.invalidated &&
    self.invalidation_epoch == start_epoch {
    self.write_both_tiers(key, v)
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted cache refresh cancelled"),
    )
  }
  res
}

///|
/// Directly write `value` under `key` into both L1 LRU and L2 `KeyValueStore`
/// with freshly computed TTL and stale-while-revalidate deadlines.
pub async fn[K : Eq + Hash, V, E] PersistedCache::set(
  self : PersistedCache[K, V, E],
  key : K,
  value : V,
) -> Unit noraise {
  self.write_both_tiers(key, value)
}

///|
/// Invalidate `key` from L1, L2, and any active in-flight lookups or refreshes.
/// Returns `true` if an entry existed in either L1 or L2.
pub async fn[K : Eq + Hash, V, E] PersistedCache::invalidate(
  self : PersistedCache[K, V, E],
  key : K,
) -> Bool noraise {
  if self.in_flight.get(key) is Some(flight) {
    flight.invalidated = true
    ignore(self.in_flight.remove(key))
  }
  if self.active_refreshes.get(key) is Some(tokens) {
    for t in tokens {
      t.invalidated = true
    }
  }
  let removed_l1 = match self.index_by_key.get(key) {
    Some(idx) => {
      self.remove_slot(idx)
      true
    }
    None => false
  }
  let l2_key = (self.key_to_string)(key)
  let removed_l2 = match
    (@async.protect_from_cancel(() => self.store.remove(l2_key)) catch {
      _ => @Concurrent.Outcome::Success(false)
    }) {
    Success(b) => b
    _ => false
  }
  removed_l1 || removed_l2
}

///|
/// Clear all entries in L1 and this cache's L2 namespace, detaching any in-flight
/// lookups or refreshes so stale results will not be written back.
pub async fn[K, V, E] PersistedCache::invalidate_all(
  self : PersistedCache[K, V, E],
) -> Unit noraise {
  self.invalidation_epoch = self.invalidation_epoch + 1UL
  self.in_flight.each((_k, flight) => flight.invalidated = true)
  self.in_flight.clear()
  self.active_refreshes.each((_k, tokens) => {
    for t in tokens {
      t.invalidated = true
    }
  })
  self.index_by_key.clear()
  self.slots.clear()
  self.free_slots.clear()
  self.head = -1
  self.tail = -1
  ignore(
    @async.protect_from_cancel(() => self.store.clear()) catch {
      _ => @Concurrent.Outcome::Success(())
    },
  )
}

///|
/// Return a `PersistedCacheStats` snapshot of L1 hits, L2 hits, stale hits,
/// misses, background refreshes, and L2 writes.
pub fn[K, V, E] PersistedCache::stats(
  self : PersistedCache[K, V, E],
) -> PersistedCacheStats {
  {
    l1_hits: self.l1_hits,
    l2_hits: self.l2_hits,
    stale_hits: self.stale_hits,
    misses: self.misses,
    background_refreshes: self.background_refreshes,
    l2_writes: self.l2_writes,
  }
}
