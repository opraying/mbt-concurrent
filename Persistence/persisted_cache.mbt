/// - **Overlay**: raii-async — Effect `PersistedCache`: an in-memory `@State.Cache` in front of a `ResultPersistence` store, storing exits in Effect's format.

///|
/// Effect `PersistedCache`: an in-memory `@State.Cache` in front of a
/// `ResultPersistenceStore`. A miss reads the persisted exit for the key; when
/// there is none (or it no longer decodes) `lookup` runs and its exit, success or
/// failure, is persisted for `time_to_live(exit, key)`.
///
/// The persisted entries are byte for byte those of Effect 4.2.0
/// (`"<storeId>:<primaryKey>"` holding `[encodedExit, expiresAt | null]`, see
/// `ResultPersistence`), so a store is shared with Effect programs and with other
/// caches over the same `KeyValueStore`. What is not coordinated across
/// instances: each one has its own in-memory tier and singleflight, so concurrent
/// misses in different instances each run `lookup`, and `invalidate` clears the
/// store entry and this instance's memory only (other instances keep their copy for
/// up to `in_memory_ttl`).
pub struct PersistedCache[K, V, E] {
  priv store : ResultPersistenceStore[K, V, E]
  priv memory : @State.Cache[K, V, E]
}

///|
/// Create a `PersistedCache` (Effect `PersistedCache.make`): an in-memory
/// `@State.Cache` of `in_memory_capacity` entries (default 1024), each kept for
/// `in_memory_ttl` (10 seconds by default), in front of the `ResultPersistence`
/// store `store_id`, whose entries live for `time_to_live(exit, key)`.
#alias(from_persistence)
pub fn[K : Eq + Hash, V, E] PersistedCache::make(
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
            location: "PersistedCache::make",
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
  { store, memory, }
}

///|
/// Get the value for `key` (Effect `PersistedCache.get`): from memory, else from
/// the store, else by running `lookup` (deduplicated per key) and persisting its
/// exit. A persisted or computed failure is returned as that failure.
pub async fn[K : Eq + Hash, V, E] PersistedCache::get(
  self : PersistedCache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V, E] noraise {
  self.memory.get(key)
}

///|
/// Remove `key` from the store and from memory (Effect `PersistedCache.invalidate`).
/// Returns `true` if either held an entry.
pub async fn[K : Eq + Hash, V, E] PersistedCache::invalidate(
  self : PersistedCache[K, V, E],
  key : K,
) -> Bool noraise {
  let removed = self.store.remove(key) is Success(true)
  self.memory.invalidate(key) || removed
}

///|
/// Drop the persisted entry for `key` and run `lookup` again, persisting and
/// caching its new exit.
pub async fn[K : Eq + Hash, V, E] PersistedCache::refresh(
  self : PersistedCache[K, V, E],
  key : K,
) -> @Concurrent.Outcome[V, E] noraise {
  ignore(self.store.remove(key))
  self.memory.refresh(key)
}

///|
/// Store `value` for `key` in the store and in memory without running `lookup`.
pub async fn[K : Eq + Hash, V, E] PersistedCache::set(
  self : PersistedCache[K, V, E],
  key : K,
  value : V,
) -> Unit noraise {
  self.set_exit(key, @Concurrent.Exit::succeed(value))
}

///|
/// Store `exit` (a success or a failure) for `key` in the store and in memory
/// without running `lookup`.
pub async fn[K : Eq + Hash, V, E] PersistedCache::set_exit(
  self : PersistedCache[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
) -> Unit noraise {
  ignore(self.store.set(key, exit))
  self.memory.set_exit(key, exit, cache_failures=true)
}

///|
/// Clear every entry of this cache's store and its memory.
pub async fn[K, V, E] PersistedCache::invalidate_all(
  self : PersistedCache[K, V, E],
) -> Unit noraise {
  ignore(self.store.clear())
  self.memory.invalidate_all()
}

///|
/// Number of entries currently held in memory.
pub fn[K : Eq + Hash, V, E] PersistedCache::size(
  self : PersistedCache[K, V, E],
) -> Int32 {
  self.memory.size()
}

///|
/// Return `true` if `key` is in memory or has a live persisted entry, without
/// running `lookup`.
pub async fn[K : Eq + Hash, V, E] PersistedCache::contains(
  self : PersistedCache[K, V, E],
  key : K,
) -> Bool noraise {
  self.memory.contains(key) || self.store.get(key) is Success(Some(_))
}

///|
/// The in-memory tier (Effect `PersistedCache.inMemory`), e.g. for its `stats`.
pub fn[K, V, E] PersistedCache::in_memory(
  self : PersistedCache[K, V, E],
) -> @State.Cache[K, V, E] {
  self.memory
}

///|
const INFINITE_DEADLINE_MS : Int64 = 9223372036854775807L

///|
/// Milliseconds of `dur`, rounded up (`None` for an infinite duration).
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
fn normalize_key_prefix(key_prefix : String) -> String {
  if key_prefix.is_empty() {
    ""
  } else if key_prefix.has_suffix(":") {
    key_prefix
  } else {
    key_prefix + ":"
  }
}
