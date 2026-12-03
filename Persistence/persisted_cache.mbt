/// - **Overlay**: raii-async — Two-tier L1 LRU + L2 KeyValueStore PersistedCache with singleflight deduplication and stale-while-revalidate.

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
priv struct PersistedL1Node[K, V, E] {
  key : K
  mut exit : @Concurrent.Exit[V, E]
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
priv enum DecodedCacheEnvelope {
  SuccessEnv(Int64, Int64, String)
  FailureEnv(Int64, Int64, String)
  DefectEnv(Int64, Int64, String, String)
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
fn encode_failure_envelope(
  fresh_until_ms : Int64,
  stale_until_ms : Int64,
  payload : String,
) -> String {
  "E|\{fresh_until_ms}|\{stale_until_ms}|\{payload}"
}

///|
fn encode_defect_envelope(
  fresh_until_ms : Int64,
  stale_until_ms : Int64,
  location : String,
  message : String,
) -> String {
  "D|\{fresh_until_ms}|\{stale_until_ms}|\{location.length()}|\{location}|\{message}"
}

///|
fn decode_cache_envelope(raw : String) -> DecodedCacheEnvelope? {
  let len = raw.length()
  if raw.has_prefix("E|") {
    let p1 = find_pipe_from(raw, 2)
    if p1 <= 2 {
      return None
    }
    let p2 = find_pipe_from(raw, p1 + 1)
    if p2 <= p1 + 1 {
      return None
    }
    match (parse_int64_view(raw[2:p1]), parse_int64_view(raw[p1 + 1:p2])) {
      (Some(fresh_ms), Some(stale_ms)) =>
        Some(FailureEnv(fresh_ms, stale_ms, raw[p2 + 1:len].to_owned()))
      _ => None
    }
  } else if raw.has_prefix("D|") {
    let p1 = find_pipe_from(raw, 2)
    if p1 <= 2 {
      return None
    }
    let p2 = find_pipe_from(raw, p1 + 1)
    if p2 <= p1 + 1 {
      return None
    }
    let p3 = find_pipe_from(raw, p2 + 1)
    if p3 <= p2 + 1 {
      return None
    }
    match
      (
        parse_int64_view(raw[2:p1]),
        parse_int64_view(raw[p1 + 1:p2]),
        parse_int64_view(raw[p2 + 1:p3]),
      ) {
      (Some(fresh_ms), Some(stale_ms), Some(loc_len64)) => {
        let loc_len = loc_len64.to_int()
        let loc_start = p3 + 1
        let loc_end = loc_start + loc_len
        if loc_len < 0 || loc_end >= len || raw.code_unit_at(loc_end) != '|' {
          return None
        }
        let loc = raw[loc_start:loc_end].to_owned()
        let msg = raw[loc_end + 1:len].to_owned()
        Some(DefectEnv(fresh_ms, stale_ms, loc, msg))
      }
      _ => None
    }
  } else {
    let first_sep = find_pipe_from(raw, 0)
    if first_sep <= 0 {
      return None
    }
    let second_sep = find_pipe_from(raw, first_sep + 1)
    if second_sep <= first_sep + 1 {
      return None
    }
    match
      (
        parse_int64_view(raw[0:first_sep]),
        parse_int64_view(raw[first_sep + 1:second_sep]),
      ) {
      (Some(fresh_ms), Some(stale_ms)) =>
        Some(SuccessEnv(fresh_ms, stale_ms, raw[second_sep + 1:len].to_owned()))
      _ => None
    }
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
///
/// ## Sharing one store between instances or processes
///
/// Several caches (in one process or many) may share an L2 store and prefix: every L2
/// entry is one self-contained envelope written with a single `set`, so readers never
/// observe a torn entry, and every reader re-checks the envelope's expiry. What is
/// **not** coordinated across instances:
///
/// - Singleflight deduplication and the L1 tier are per instance, so concurrent misses
///   in different instances each run `lookup`.
/// - L2 writes are last-writer-wins: a slow `lookup` that finishes after another
///   instance's `invalidate` or newer write can store its older result again.
/// - `invalidate` / `invalidate_all` clear the L2 entry and this instance's L1 only;
///   other instances keep serving their L1 copy until its TTL expires.
///
/// Staleness is therefore bounded by `ttl` (+ `stale_while_revalidate`). A
/// compare-and-set would not help without per-entry versions, so none is used; size
/// the TTL to the staleness you can accept.
pub struct PersistedCache[K, V, E] {
  priv store : KeyValueStore
  priv capacity : Int32
  priv key_to_string : (K) -> String
  priv encode : (V) -> String
  priv decode : (String) -> Result[V, String]
  priv encode_error : ((E) -> String)?
  priv decode_error : ((String) -> Result[E, String])?
  priv time_to_live : ((@Concurrent.Exit[V, E], K) -> @Concurrent.Duration)?
  priv cache_failures : Bool
  priv lookup : async (K) -> @Concurrent.Outcome[V, E]
  priv ttl : @Concurrent.Duration
  priv stale_while_revalidate : @Concurrent.Duration?
  priv clock : @Concurrent.Clock?
  priv index_by_key : Map[K, Int32]
  priv slots : Array[PersistedL1Node[K, V, E]?]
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
  priv effect_backend : PersistedEffectBackend[K, V, E]?
}

///|
/// The Effect `PersistedCache.make` design: an in-memory `@State.Cache` in front of
/// a `ResultPersistenceStore` (see `PersistedCache::from_persistence`).
priv struct PersistedEffectBackend[K, V, E] {
  store : ResultPersistenceStore[K, V, E]
  memory : @State.Cache[K, V, E]
}

///|
/// Create a new two-tier `PersistedCache[K, V, E]` backed by an L1 in-memory LRU
/// cache of size `capacity` and an L2 `KeyValueStore` (`store`), with fresh window
/// `ttl` and optional `stale_while_revalidate` grace window.
/// Pass optional `encode_error`/`decode_error`, `time_to_live`, or `cache_failures=true`
/// to enable L1+L2 `Exit` failure and defect caching.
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
  encode_error? : (E) -> String,
  decode_error? : (String) -> Result[E, String],
  time_to_live? : (@Concurrent.Exit[V, E], K) -> @Concurrent.Duration,
  cache_failures~ : Bool = false,
) -> PersistedCache[K, V, E] {
  let cap = if capacity < 1 { 1 } else { capacity }
  let normalized = normalize_key_prefix(prefix)
  let scoped_store = store.prefix_view(normalized)
  let enable_fail_cache = cache_failures ||
    time_to_live is Some(_) ||
    (encode_error is Some(_) && decode_error is Some(_))
  {
    store: scoped_store,
    capacity: cap,
    key_to_string,
    encode,
    decode,
    encode_error,
    decode_error,
    time_to_live,
    cache_failures: enable_fail_cache,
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
    effect_backend: None,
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
fn[K, V, E] PersistedCache::compute_exit_deadlines(
  self : PersistedCache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
  now : Int64,
) -> (Int64, Int64)? {
  if exit.has_interrupts() {
    return None
  }
  let effective_ttl : @Concurrent.Duration = match self.time_to_live {
    Some(ttl_fn) => ttl_fn(exit, key)
    None =>
      if exit.is_success() {
        self.ttl
      } else if self.cache_failures {
        self.ttl
      } else {
        return None
      }
  }
  match duration_to_ms_opt(effective_ttl) {
    None => Some((INFINITE_DEADLINE_MS, INFINITE_DEADLINE_MS))
    Some(ttl_ms) =>
      if ttl_ms <= 0L {
        None
      } else {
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
        Some((fresh_until, stale_until))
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
  node : PersistedL1Node[K, V, E],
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
fn[K : Eq + Hash, V, E] PersistedCache::put_l1_exit(
  self : PersistedCache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
  fresh_until_ms : Int64,
  stale_until_ms : Int64,
) -> Unit {
  match self.index_by_key.get(key) {
    Some(idx) => {
      if self.slots[idx] is Some(node) {
        node.exit = exit
        node.fresh_until_ms = fresh_until_ms
        node.stale_until_ms = stale_until_ms
      }
      self.move_to_head(idx)
    }
    None => {
      while self.index_by_key.length() >= self.capacity && self.tail >= 0 {
        self.remove_slot(self.tail)
      }
      let node : PersistedL1Node[K, V, E] = {
        key,
        exit,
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
async fn[K : Eq + Hash, V, E] PersistedCache::write_exit_both_tiers(
  self : PersistedCache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
) -> Unit noraise {
  let (fresh_until_ms, stale_until_ms) = match
    self.compute_exit_deadlines(key, exit, self.now_ms()) {
    Some(ds) => ds
    None => return
  }
  self.put_l1_exit(key, exit, fresh_until_ms, stale_until_ms)
  let env_opt : String? = match exit {
    ExitSuccess(value) =>
      Some(
        encode_cache_envelope(
          fresh_until_ms,
          stale_until_ms,
          (self.encode)(value),
        ),
      )
    ExitFailure(cause) =>
      match cause.find_fail() {
        Some(err) =>
          match self.encode_error {
            Some(enc_e) =>
              Some(
                encode_failure_envelope(
                  fresh_until_ms,
                  stale_until_ms,
                  enc_e(err),
                ),
              )
            None => None
          }
        None =>
          match cause.find_die() {
            Some(d) =>
              Some(
                encode_defect_envelope(
                  fresh_until_ms,
                  stale_until_ms,
                  d.location,
                  d.message,
                ),
              )
            None => None
          }
      }
  }
  if env_opt is Some(env) {
    let l2_key = (self.key_to_string)(key)
    let res = @async.protect_from_cancel(() => self.store.set(l2_key, env)) catch {
      _ => @Concurrent.Outcome::Failure(StoreError::BackendError("set raised"))
    }
    if res.is_success() {
      self.l2_writes = self.l2_writes + 1L
    }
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
    let exit = @Concurrent.Exit::from_outcome(res)
    if !flight.invalidated && self.invalidation_epoch == start_epoch {
      self.write_exit_both_tiers(key, exit)
    }
    settled = true
    ignore(flight.deferred.complete(exit))
  })
}

///|
fn[K, V, E] PersistedCache::decode_l2_entry(
  self : PersistedCache[K, V, E],
  raw : String,
) -> (Int64, Int64, @Concurrent.Exit[V, E])? {
  match decode_cache_envelope(raw) {
    Some(SuccessEnv(fresh_until, stale_until, payload)) =>
      match (self.decode)(payload) {
        Ok(val) =>
          Some((fresh_until, stale_until, @Concurrent.Exit::succeed(val)))
        Err(_) => None
      }
    Some(FailureEnv(fresh_until, stale_until, payload)) =>
      match self.decode_error {
        Some(dec_e) =>
          match dec_e(payload) {
            Ok(err) =>
              Some((fresh_until, stale_until, @Concurrent.Exit::fail(err)))
            Err(_) => None
          }
        None => None
      }
    Some(DefectEnv(fresh_until, stale_until, location, message)) =>
      Some(
        (
          fresh_until,
          stale_until,
          @Concurrent.Exit::die({ message, location, }),
        ),
      )
    None => None
  }
}

///|
/// Look up `key` across L1 LRU -> L2 `KeyValueStore` -> singleflight `lookup`.
/// User `lookup` runs interruptibly so cancelling the caller aborts the lookup cleanly.
/// If the entry is within its `stale_while_revalidate` window (`fresh_until <= now < stale_until`),
/// returns the cached stale exit immediately and, when `refresh_group` is `Some(tg)`,
/// spawns a deduplicated singleflight background refresh on `tg`.
pub async fn[K : Eq + Hash, V, E] PersistedCache::get(
  self : PersistedCache[K, V, E],
  key : K,
  refresh_group? : @async.TaskGroup,
) -> @Concurrent.Outcome[V, E] noraise {
  if self.effect_backend is Some(b) {
    return b.memory.get(key)
  }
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
            return node.exit.to_outcome()
          } else if now < node.stale_until_ms {
            self.move_to_head(idx)
            self.stale_hits = self.stale_hits + 1L
            if refresh_group is Some(tg) {
              self.trigger_background_refresh(key, tg)
            }
            return node.exit.to_outcome()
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
      if self.decode_l2_entry(raw) is Some((fresh_until, stale_until, exit)) {
        let now2 = self.now_ms()
        if now2 < stale_until {
          self.put_l1_exit(key, exit, fresh_until, stale_until)
          if now2 < fresh_until {
            self.l2_hits = self.l2_hits + 1L
          } else {
            self.stale_hits = self.stale_hits + 1L
            if refresh_group is Some(tg) {
              self.trigger_background_refresh(key, tg)
            }
          }
          return exit.to_outcome()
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
  // 4. Become singleflight leader for `key` (interruptible user lookup)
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
  let res : @Concurrent.Outcome[V, E] = match
    (@async.handle_cancellation(() => (self.lookup)(key)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "persisted cache lookup raised: \{@debug.to_string(err)}",
            location: "PersistedCache::get",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("persisted cache lookup cancelled"),
      )
  }
  self.remove_in_flight_if_match(key, flight_id)
  let exit = @Concurrent.Exit::from_outcome(res)
  if !flight.invalidated && self.invalidation_epoch == start_epoch {
    self.write_exit_both_tiers(key, exit)
  }
  settled = true
  ignore(flight.deferred.complete(exit))
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted cache get cancelled"),
    )
  }
  res
}

///|
/// Force a fresh interruptible lookup for `key` and update both L1 LRU and L2
/// `KeyValueStore` unless invalidated while in-flight.
pub async fn[K : Eq + Hash, V, E] PersistedCache::refresh(
  self : PersistedCache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V, E] noraise {
  if self.effect_backend is Some(b) {
    ignore(b.store.remove(key))
    return b.memory.refresh(key)
  }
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
  let res : @Concurrent.Outcome[V, E] = match
    (@async.handle_cancellation(() => (self.lookup)(key)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "persisted cache refresh raised: \{@debug.to_string(err)}",
            location: "PersistedCache::refresh",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("persisted cache refresh cancelled"),
      )
  }
  if !token.invalidated && self.invalidation_epoch == start_epoch {
    self.write_exit_both_tiers(key, @Concurrent.Exit::from_outcome(res))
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
  self.set_exit(key, @Concurrent.Exit::succeed(value))
}

///|
/// Directly write an `@Concurrent.Exit[V, E]` (success, typed failure, or defect) under `key`
/// into L1 and L2 respecting this cache's TTL and failure-caching policy.
pub async fn[K : Eq + Hash, V, E] PersistedCache::set_exit(
  self : PersistedCache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
) -> Unit noraise {
  if self.effect_backend is Some(b) {
    ignore(b.store.set(key, exit))
    b.memory.set_exit(key, exit, cache_failures=true)
    return
  }
  self.write_exit_both_tiers(key, exit)
}

///|
/// Invalidate `key` from L1, L2, and any active in-flight lookups or refreshes.
/// Returns `true` if an entry existed in either L1 or L2.
pub async fn[K : Eq + Hash, V, E] PersistedCache::invalidate(
  self : PersistedCache[K, V, E],
  key : K,
) -> Bool noraise {
  if self.effect_backend is Some(b) {
    let removed = b.store.remove(key) is Success(true)
    return b.memory.invalidate(key) || removed
  }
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
  if self.effect_backend is Some(b) {
    ignore(b.store.clear())
    b.memory.invalidate_all()
    return
  }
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

///|
/// Return the current number of entries resident in the L1 in-memory LRU cache.
pub fn[K, V, E] PersistedCache::size(self : PersistedCache[K, V, E]) -> Int32 {
  match self.effect_backend {
    Some(b) => b.memory.size()
    None => self.index_by_key.length()
  }
}

///|
/// Return `true` if `key` currently has a fresh entry in L1 or L2 without invoking `lookup`.
pub async fn[K : Eq + Hash, V, E] PersistedCache::contains(
  self : PersistedCache[K, V, E],
  key : K,
) -> Bool noraise {
  if self.effect_backend is Some(b) {
    return b.memory.contains(key) || b.store.get(key) is Success(Some(_))
  }
  let now = self.now_ms()
  match self.index_by_key.get(key) {
    Some(idx) =>
      match self.slots[idx] {
        Some(node) if now < node.fresh_until_ms => return true
        _ => ()
      }
    None => ()
  }
  let l2_key = (self.key_to_string)(key)
  match self.store.get(l2_key) {
    Success(Some(raw)) =>
      match self.decode_l2_entry(raw) {
        Some((fresh_until, _stale_until, _exit)) => now < fresh_until
        None => false
      }
    _ => false
  }
}

///|
/// Create a `PersistedCache` with Effect's `PersistedCache.make` design and storage:
/// an in-memory `@State.Cache` (`in_memory_capacity` entries, each kept for
/// `in_memory_ttl`, 10 seconds by default) in front of the `ResultPersistence`
/// store `store_id`. A miss reads the persisted exit for the key; when there is
/// none (or it no longer decodes) `lookup` runs and its exit, success or failure,
/// is persisted for `time_to_live(exit, key)`. The stored entries are byte for
/// byte those of Effect (`"<storeId>:<primaryKey>"` holding
/// `[encodedExit, expiresAt | null]`), so a store is shared with Effect programs.
/// Stale-while-revalidate and the L2 counters of `stats` belong to `make` only.
pub fn[K : Eq + Hash, V, E] PersistedCache::from_persistence(
  persistence~ : ResultPersistence,
  store_id~ : String,
  persistable~ : Persistable[K, V, E],
  lookup~ : async (K) -> @Concurrent.Outcome[V, E],
  time_to_live~ : (@Concurrent.Exit[V, E], K) -> @Concurrent.Duration,
  in_memory_capacity~ : Int32 = 1024,
  in_memory_ttl? : (@Concurrent.Exit[V, E], K) -> @Concurrent.Duration,
) -> PersistedCache[K, V, E] {
  let store = persistence.make_store(store_id~, persistable~, time_to_live~)
  let memory_ttl = match in_memory_ttl {
    Some(f) => f
    None => (_, _) => @Concurrent.Duration::seconds(10L)
  }
  let memory : @State.Cache[K, V, E] = @State.Cache::make_with(
    capacity=in_memory_capacity,
    lookup=key => {
      match store.get(key) {
        Success(Some(exit)) => return exit.to_outcome()
        Success(None) | Failure(CodecError(_)) => ()
        Failure(e) | FailureWithCleanup(e, _) =>
          return Defect({
            message: "PersistedCache: store read failed: \{@debug.to_string(e)}",
            location: "PersistedCache::from_persistence",
          })
        Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
        Defect(d) => return Defect(d)
      }
      let res = lookup(key)
      if !res.is_interrupted() {
        ignore(store.set(key, @Concurrent.Exit::from_outcome(res)))
      }
      res
    },
    time_to_live=memory_ttl,
    clock=persistence.clock,
  )
  {
    store: persistence.store,
    capacity: if in_memory_capacity < 1 {
      1
    } else {
      in_memory_capacity
    },
    key_to_string: k => persistable.primary_key(k),
    encode: _ => "",
    decode: _ => Err("PersistedCache::from_persistence has no L2 codec"),
    encode_error: None,
    decode_error: None,
    time_to_live: Some(time_to_live),
    cache_failures: true,
    lookup,
    ttl: @Concurrent.Duration::infinity(),
    stale_while_revalidate: None,
    clock: persistence.clock,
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
    effect_backend: Some({ store, memory, }),
  }
}
