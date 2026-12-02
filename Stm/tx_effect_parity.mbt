/// - **Overlay**: raii-async — Effect-v4-named additions for the transactional containers (`Tx*`).

// =============================================================================
// TxChunk
// =============================================================================

///|
/// Return `true` when `self` holds at least one element inside `tx`.
pub fn[A] TxChunk::is_non_empty(self : TxChunk[A], tx : TxJournal) -> Bool {
  !tx.get(self.items).is_empty()
}

///|
/// Keep only the first `n` elements of `self` transactionally (`n <= 0` empties it).
pub fn[A] TxChunk::take(self : TxChunk[A], tx : TxJournal, n : Int32) -> Unit {
  self.slice(tx, 0, if n < 0 { 0 } else { n })
}

///|
/// Remove the first `n` elements of `self` transactionally (`n <= 0` is a no-op).
pub fn[A] TxChunk::drop(self : TxChunk[A], tx : TxJournal, n : Int32) -> Unit {
  if n > 0 {
    self.slice(tx, n, tx.get(self.items).length())
  }
}

///|
/// Append every element of `items`, in order, to the end of `self` transactionally.
pub fn[A] TxChunk::append_all(
  self : TxChunk[A],
  tx : TxJournal,
  items : ArrayView[A],
) -> Unit {
  if items.is_empty() {
    return
  }
  let next = tx.get(self.items).copy()
  for item in items {
    next.push_back(item)
  }
  tx.set(self.items, next)
}

///|
/// Insert every element of `items` before the current contents of `self` transactionally,
/// preserving the order of `items`.
pub fn[A] TxChunk::prepend_all(
  self : TxChunk[A],
  tx : TxJournal,
  items : ArrayView[A],
) -> Unit {
  if items.is_empty() {
    return
  }
  let next : @deque.Deque[A] = @deque.Deque(items)
  tx.get(self.items).each(v => next.push_back(v))
  tx.set(self.items, next)
}

///|
/// Replace the whole contents of `self` with `f(current)` transactionally.
pub fn[A] TxChunk::update(
  self : TxChunk[A],
  tx : TxJournal,
  f : (Array[A]) -> Array[A],
) -> Unit {
  tx.set(self.items, @deque.Deque(f(tx.get(self.items).to_array())))
}

///|
/// Compute `(result, next_contents)` from the current contents, store `next_contents`
/// transactionally and return `result`.
pub fn[A, B] TxChunk::modify(
  self : TxChunk[A],
  tx : TxJournal,
  f : (Array[A]) -> (B, Array[A]),
) -> B {
  let (result, next) = f(tx.get(self.items).to_array())
  tx.set(self.items, @deque.Deque(next))
  result
}

// =============================================================================
// TxHashMap
// =============================================================================

///|
/// Return `true` when `self` holds at least one entry inside `tx`.
pub fn[K, V] TxHashMap::is_non_empty(
  self : TxHashMap[K, V],
  tx : TxJournal,
) -> Bool {
  !tx.get(self.entries).is_empty()
}

///|
/// Return an immutable-by-copy snapshot of the map as seen by `tx`; later transactional
/// writes do not affect the returned `Map`.
pub fn[K, V] TxHashMap::snapshot(
  self : TxHashMap[K, V],
  tx : TxJournal,
) -> Map[K, V] {
  tx.get(self.entries).copy()
}

///|
/// Remove every key of `keys` transactionally; returns how many were present.
pub fn[K : Eq + Hash, V] TxHashMap::remove_many(
  self : TxHashMap[K, V],
  tx : TxJournal,
  keys : ArrayView[K],
) -> Int32 {
  let cur = tx.get(self.entries)
  let mut next : Map[K, V]? = None
  let mut removed = 0
  for key in keys {
    let m = next.unwrap_or(cur)
    if m.contains(key) {
      let target = match next {
        Some(n) => n
        None => {
          let n = cur.copy()
          next = Some(n)
          n
        }
      }
      target.remove(key)
      removed = removed + 1
    }
  }
  if next is Some(n) {
    tx.set(self.entries, n)
  }
  removed
}

///|
/// Insert or overwrite every `(key, value)` pair of `entries` in one transactional write.
pub fn[K : Eq + Hash, V] TxHashMap::set_many(
  self : TxHashMap[K, V],
  tx : TxJournal,
  entries : ArrayView[(K, V)],
) -> Unit {
  if entries.is_empty() {
    return
  }
  let next = tx.get(self.entries).copy()
  for entry in entries {
    next[entry.0] = entry.1
  }
  tx.set(self.entries, next)
}

///|
/// Merge every entry of `other` into `self` transactionally; on key collisions the value
/// from `other` wins.
pub fn[K : Eq + Hash, V] TxHashMap::union(
  self : TxHashMap[K, V],
  tx : TxJournal,
  other : TxHashMap[K, V],
) -> Unit {
  let rhs = tx.get(other.entries)
  if rhs.is_empty() {
    return
  }
  let next = tx.get(self.entries).copy()
  rhs.each((k, v) => next[k] = v)
  tx.set(self.entries, next)
}

///|
/// Fold all entries of `self` (insertion order) into a single value with `f(acc, value, key)`.
pub fn[K, V, B] TxHashMap::reduce(
  self : TxHashMap[K, V],
  tx : TxJournal,
  init : B,
  f : (B, V, K) -> B,
) -> B {
  let mut acc = init
  tx.get(self.entries).each((k, v) => acc = f(acc, v, k))
  acc
}

///|
/// Run `f(value, key)` for every entry visible in `tx` (insertion order).
pub fn[K, V] TxHashMap::each(
  self : TxHashMap[K, V],
  tx : TxJournal,
  f : (V, K) -> Unit,
) -> Unit {
  tx.get(self.entries).each((k, v) => f(v, k))
}

///|
/// Return `true` when at least one entry satisfies `pred(value, key)`.
#alias(has_by)
pub fn[K, V] TxHashMap::some(
  self : TxHashMap[K, V],
  tx : TxJournal,
  pred : (V, K) -> Bool,
) -> Bool {
  self.find_first(tx, pred) is Some(_)
}

///|
/// Return `true` when every entry satisfies `pred(value, key)` (vacuously `true` when empty).
pub fn[K, V] TxHashMap::every(
  self : TxHashMap[K, V],
  tx : TxJournal,
  pred : (V, K) -> Bool,
) -> Bool {
  self.find_first(tx, (v, k) => !pred(v, k)) is None
}

///|
/// Return the first `(key, value)` entry (insertion order) satisfying `pred(value, key)`.
pub fn[K, V] TxHashMap::find_first(
  self : TxHashMap[K, V],
  tx : TxJournal,
  pred : (V, K) -> Bool,
) -> (K, V)? {
  for k, v in tx.get(self.entries) {
    if pred(v, k) {
      return Some((k, v))
    }
  }
  None
}

///|
/// Build a new, independent `TxHashMap` whose values are `f(value, key)`.
pub fn[K : Eq + Hash, V, W] TxHashMap::map(
  self : TxHashMap[K, V],
  tx : TxJournal,
  f : (V, K) -> W,
) -> TxHashMap[K, W] {
  let out : Map[K, W] = Map([])
  tx.get(self.entries).each((k, v) => out[k] = f(v, k))
  { entries: TxRef::new(out), }
}

///|
/// Build a new, independent `TxHashMap` holding only the entries satisfying `pred(value, key)`.
pub fn[K : Eq + Hash, V] TxHashMap::filter(
  self : TxHashMap[K, V],
  tx : TxJournal,
  pred : (V, K) -> Bool,
) -> TxHashMap[K, V] {
  self.filter_map(tx, (v, k) => if pred(v, k) { Some(v) } else { None })
}

///|
/// Build a new, independent `TxHashMap` from the entries for which `f(value, key)` returns
/// `Some(mapped)`.
pub fn[K : Eq + Hash, V, W] TxHashMap::filter_map(
  self : TxHashMap[K, V],
  tx : TxJournal,
  f : (V, K) -> W?,
) -> TxHashMap[K, W] {
  let out : Map[K, W] = Map([])
  tx.get(self.entries).each((k, v) => if f(v, k) is Some(w) { out[k] = w })
  { entries: TxRef::new(out), }
}

///|
/// Build a new, independent `TxHashMap` by merging the maps returned by `f(value, key)` for
/// every entry; later entries win on key collisions.
pub fn[K, V, K2 : Eq + Hash, W] TxHashMap::flat_map(
  self : TxHashMap[K, V],
  tx : TxJournal,
  f : (V, K) -> TxHashMap[K2, W],
) -> TxHashMap[K2, W] {
  let out : Map[K2, W] = Map([])
  tx
  .get(self.entries)
  .each((k, v) => tx.get(f(v, k).entries).each((k2, w) => out[k2] = w))
  { entries: TxRef::new(out), }
}

///|
/// Build a new, independent `TxHashMap` dropping the `None` values of an optional-valued map.
pub fn[K : Eq + Hash, V] TxHashMap::compact(
  self : TxHashMap[K, V?],
  tx : TxJournal,
) -> TxHashMap[K, V] {
  self.filter_map(tx, (v, _k) => v)
}

///|
/// Look up the value for `key` inside `tx` using a caller-supplied precomputed `hash`
/// (Effect `TxHashMap.getHash` parity). Returns `None` when `hash != Hash::hash(key)`.
pub fn[K : Eq + Hash, V] TxHashMap::get_hash(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
  hash : Int32,
) -> V? {
  if Hash::hash(key) != hash {
    return None
  }
  tx.get(self.entries).get(key)
}

///|
/// Return `true` when `key` has an entry inside `tx` matching the caller-supplied `hash`
/// (Effect `TxHashMap.hasHash` parity). Returns `false` when `hash != Hash::hash(key)`.
pub fn[K : Eq + Hash, V] TxHashMap::has_hash(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
  hash : Int32,
) -> Bool {
  self.get_hash(tx, key, hash) is Some(_)
}

// =============================================================================
// TxHashSet
// =============================================================================

///|
/// Create a `TxHashSet[V]` holding the elements of a core `HashSet`.
pub fn[V : Eq + Hash] TxHashSet::from_hash_set(
  set : @hashset.HashSet[V],
) -> TxHashSet[V] {
  let m : Map[V, Unit] = Map([])
  set.each(v => m[v] = ())
  { entries: TxRef::new(m), }
}

///|
/// Copy the elements visible in `tx` into a core `HashSet`.
pub fn[V : Eq + Hash] TxHashSet::to_hash_set(
  self : TxHashSet[V],
  tx : TxJournal,
) -> @hashset.HashSet[V] {
  let out : @hashset.HashSet[V] = @hashset.HashSet([])
  tx.get(self.entries).each((k, _v) => out.add(k))
  out
}

///|
/// Return `true` when `self` holds at least one element inside `tx`.
pub fn[V] TxHashSet::is_non_empty(self : TxHashSet[V], tx : TxJournal) -> Bool {
  !tx.get(self.entries).is_empty()
}

///|
/// Remove every element of `self` transactionally.
pub fn[V : Eq + Hash] TxHashSet::clear(
  self : TxHashSet[V],
  tx : TxJournal,
) -> Unit {
  if !tx.get(self.entries).is_empty() {
    tx.set(self.entries, Map([]))
  }
}

///|
/// Return `true` when every element of `self` is also in `other` (inside `tx`).
pub fn[V : Eq + Hash] TxHashSet::is_subset(
  self : TxHashSet[V],
  tx : TxJournal,
  other : TxHashSet[V],
) -> Bool {
  let b = tx.get(other.entries)
  for k, _ in tx.get(self.entries) {
    if !b.contains(k) {
      return false
    }
  }
  true
}

///|
/// Return `true` when at least one element satisfies `pred`.
pub fn[V] TxHashSet::some(
  self : TxHashSet[V],
  tx : TxJournal,
  pred : (V) -> Bool,
) -> Bool {
  for k, _ in tx.get(self.entries) {
    if pred(k) {
      return true
    }
  }
  false
}

///|
/// Return `true` when every element satisfies `pred` (vacuously `true` when empty).
pub fn[V] TxHashSet::every(
  self : TxHashSet[V],
  tx : TxJournal,
  pred : (V) -> Bool,
) -> Bool {
  !self.some(tx, v => !pred(v))
}

///|
/// Fold all elements of `self` (insertion order) into a single value.
pub fn[V, B] TxHashSet::reduce(
  self : TxHashSet[V],
  tx : TxJournal,
  init : B,
  f : (B, V) -> B,
) -> B {
  let mut acc = init
  tx.get(self.entries).each((k, _v) => acc = f(acc, k))
  acc
}

///|
/// Build a new, independent `TxHashSet` from `f` applied to every element.
pub fn[V, W : Eq + Hash] TxHashSet::map(
  self : TxHashSet[V],
  tx : TxJournal,
  f : (V) -> W,
) -> TxHashSet[W] {
  let out : Map[W, Unit] = Map([])
  tx.get(self.entries).each((k, _v) => out[f(k)] = ())
  { entries: TxRef::new(out), }
}

///|
/// Build a new, independent `TxHashSet` holding only the elements satisfying `pred`.
pub fn[V : Eq + Hash] TxHashSet::filter(
  self : TxHashSet[V],
  tx : TxJournal,
  pred : (V) -> Bool,
) -> TxHashSet[V] {
  let out : Map[V, Unit] = Map([])
  tx.get(self.entries).each((k, _v) => if pred(k) { out[k] = () })
  { entries: TxRef::new(out), }
}

// =============================================================================
// TxPriorityQueue
// =============================================================================

///|
/// Create a `TxPriorityQueue[A]` ordered by `compare` and pre-filled with `items`.
pub fn[A] TxPriorityQueue::from_iterable(
  compare : (A, A) -> Int32,
  items : ArrayView[A],
) -> TxPriorityQueue[A] {
  let heap : Array[A] = []
  for item in items {
    heap.push(item)
    heap_sift_up(heap, heap.length() - 1, compare)
  }
  { compare, heap: TxRef::new(heap), }
}

///|
/// Return `true` when `self` holds at least one element inside `tx`.
pub fn[A] TxPriorityQueue::is_non_empty(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> Bool {
  !tx.get(self.heap).is_empty()
}

///|
/// Return every queued element in priority order without removing anything.
pub fn[A] TxPriorityQueue::to_array(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> Array[A] {
  let work = tx.get(self.heap).copy()
  let out : Array[A] = []
  while heap_pop_min(work, self.compare) is Some(item) {
    out.push(item)
  }
  out
}

///|
/// Keep only the elements satisfying `pred` transactionally; returns how many were removed.
pub fn[A] TxPriorityQueue::retain_if(
  self : TxPriorityQueue[A],
  tx : TxJournal,
  pred : (A) -> Bool,
) -> Int32 {
  let cur = tx.get(self.heap)
  let next : Array[A] = []
  for item in cur {
    if pred(item) {
      next.push(item)
      heap_sift_up(next, next.length() - 1, self.compare)
    }
  }
  let removed = cur.length() - next.length()
  if removed > 0 {
    tx.set(self.heap, next)
  }
  removed
}

///|
/// Remove every element satisfying `pred` transactionally; returns how many were removed.
pub fn[A] TxPriorityQueue::remove_if(
  self : TxPriorityQueue[A],
  tx : TxJournal,
  pred : (A) -> Bool,
) -> Int32 {
  self.retain_if(tx, item => !pred(item))
}

// =============================================================================
// TxPubSub
// =============================================================================

///|
fn[A] TxPubSub::with_strategy(
  capacity : Int32,
  strategy : TxQueueStrategy,
) -> TxPubSub[A] {
  {
    capacity: Some(if capacity <= 0 { 1 } else { capacity }),
    strategy,
    subscribers: TxRef::new(Map([])),
    shutdown_ref: TxRef::new(false),
  }
}

///|
/// Create a bounded hub: `publish` retries the transaction while any subscriber backlog
/// is at `capacity` (back-pressure).
pub fn[A] TxPubSub::bounded(capacity : Int32) -> TxPubSub[A] {
  TxPubSub::with_strategy(capacity, Bounded)
}

///|
/// Create a dropping hub: a subscriber whose backlog is at `capacity` misses new messages
/// (`publish` then returns `false`) instead of blocking the publisher.
pub fn[A] TxPubSub::dropping(capacity : Int32) -> TxPubSub[A] {
  TxPubSub::with_strategy(capacity, Dropping)
}

///|
/// Create a sliding hub: a subscriber whose backlog is at `capacity` loses its oldest
/// message to make room for the new one.
pub fn[A] TxPubSub::sliding(capacity : Int32) -> TxPubSub[A] {
  TxPubSub::with_strategy(capacity, Sliding)
}

///|
/// Create an unbounded hub (same as `TxPubSub::new()` without a capacity).
pub fn[A] TxPubSub::unbounded() -> TxPubSub[A] {
  TxPubSub::new()
}

///|
/// Per-subscriber backlog capacity (`2147483647` for unbounded hubs).
pub fn[A] TxPubSub::capacity(self : TxPubSub[A]) -> Int32 {
  self.capacity.unwrap_or(2147483647)
}

///|
/// Number of messages still waiting in the fullest subscriber backlog (`0` without
/// subscribers). This hub keeps one queue per subscriber, so this is the slowest
/// subscriber's lag.
pub fn[A] TxPubSub::size(self : TxPubSub[A], tx : TxJournal) -> Int32 {
  let mut max = 0
  tx
  .get(self.subscribers)
  .each((_id, q) => {
    let n = q.len(tx)
    if n > max {
      max = n
    }
  })
  max
}

///|
/// Return `true` when no subscriber has a pending message.
pub fn[A] TxPubSub::is_empty(self : TxPubSub[A], tx : TxJournal) -> Bool {
  self.size(tx) == 0
}

///|
/// Return `true` when at least one subscriber has a pending message.
pub fn[A] TxPubSub::is_non_empty(self : TxPubSub[A], tx : TxJournal) -> Bool {
  self.size(tx) > 0
}

///|
/// Return `true` when some subscriber backlog has reached the hub capacity
/// (always `false` for unbounded hubs).
pub fn[A] TxPubSub::is_full(self : TxPubSub[A], tx : TxJournal) -> Bool {
  match self.capacity {
    None => false
    Some(cap) => self.size(tx) >= cap
  }
}

///|
/// Wait transactionally for the hub to shut down: returns `true` once shut down, otherwise
/// calls `tx.retry_tx()` and returns `false`.
pub fn[A] TxPubSub::await_shutdown(self : TxPubSub[A], tx : TxJournal) -> Bool {
  if tx.get(self.shutdown_ref) {
    true
  } else {
    tx.retry_tx()
    false
  }
}

// =============================================================================
// TxQueue
// =============================================================================

///|
/// Return `true` when `self` holds at least one item inside `tx`.
pub fn[A] TxQueue::is_non_empty(self : TxQueue[A], tx : TxJournal) -> Bool {
  tx.get(self.items).size > 0
}

///|
/// Return `true` while the queue still accepts offers (neither ended nor shut down).
pub fn[A] TxQueue::is_open(self : TxQueue[A], tx : TxJournal) -> Bool {
  !tx.get(self.ended_ref) && !tx.get(self.shutdown_ref)
}

///|
/// Return `true` when the queue was ended gracefully but still holds items to drain.
pub fn[A] TxQueue::is_closing(self : TxQueue[A], tx : TxJournal) -> Bool {
  !tx.get(self.shutdown_ref) &&
  tx.get(self.ended_ref) &&
  tx.get(self.items).size > 0
}

///|
/// Wait transactionally for the queue to complete (shut down, or ended and fully drained):
/// returns `true` once done, otherwise calls `tx.retry_tx()` and returns `false`.
pub fn[A] TxQueue::await_completion(self : TxQueue[A], tx : TxJournal) -> Bool {
  if self.is_done(tx) {
    true
  } else {
    tx.retry_tx()
    false
  }
}

///|
/// Immediately fail `self` with `error`, discarding buffered items and transitioning
/// directly to done (`Cause::fail(error)`). Returns `false` if already closing or done.
pub fn[A] TxQueue::fail(
  self : TxQueue[A],
  tx : TxJournal,
  error : StringView,
) -> Bool {
  if tx.get(self.ended_ref) || tx.get(self.shutdown_ref) {
    return false
  }
  tx.set(self.cause_ref, Some(@Concurrent.Cause::fail(error.to_owned())))
  tx.set(self.shutdown_ref, true)
  tx.set(self.ended_ref, true)
  tx.set(self.items, QueueBuf::empty())
  true
}

///|
/// Complete `self` with `cause`. If the queue is empty, transitions directly to done;
/// if items remain buffered, enters the closing state so buffered items can drain
/// before completion. Returns `false` if already closing or done.
pub fn[A] TxQueue::fail_cause(
  self : TxQueue[A],
  tx : TxJournal,
  cause : @Concurrent.Cause[String],
) -> Bool {
  if tx.get(self.ended_ref) || tx.get(self.shutdown_ref) {
    return false
  }
  tx.set(self.cause_ref, Some(cause))
  tx.set(self.ended_ref, true)
  if tx.get(self.items).size == 0 {
    tx.set(self.shutdown_ref, true)
  }
  true
}

///|
/// Interrupt `self` by completing it with `@Concurrent.Cause::interrupt(reason)`.
/// Returns `false` if already closing or done.
pub fn[A] TxQueue::interrupt(
  self : TxQueue[A],
  tx : TxJournal,
  reason~ : @Concurrent.CancelReason = UserRequested("TxQueue::interrupt"),
) -> Bool {
  self.fail_cause(tx, @Concurrent.Cause::interrupt(reason))
}

///|
/// Return the failure or interrupt cause recorded on `self` within `tx`, if any.
pub fn[A] TxQueue::failure_cause(
  self : TxQueue[A],
  tx : TxJournal,
) -> @Concurrent.Cause[String]? {
  tx.get(self.cause_ref)
}

// =============================================================================
// TxReentrantLock
// =============================================================================

///|
/// Number of write holds currently owned (re-entrant acquisitions count individually).
pub fn TxReentrantLock::write_locks(
  self : TxReentrantLock,
  tx : TxJournal,
) -> Int32 {
  let cur = tx.get(self.state)
  cur.anon_writer +
  (match cur.writer {
    Some((_, n)) => n
    None => 0
  })
}

///|
/// Return `true` when at least one read lock is held.
pub fn TxReentrantLock::read_locked(
  self : TxReentrantLock,
  tx : TxJournal,
) -> Bool {
  tx.get(self.state).total_readers() > 0
}

// =============================================================================
// TxSemaphore
// =============================================================================

///|
/// Run `body` while holding `n` permits. The permits are taken in their own committed
/// transaction before `body` and given back in another one when `body` returns or raises.
/// This synchronous form never blocks: it returns `None` without running `body` when fewer
/// than `n` permits are available (use `Async.atomically` + `acquire` to wait instead).
pub fn[A] TxSemaphore::with_permits(
  self : TxSemaphore,
  n : Int32,
  body : () -> A raise?,
) -> A? raise? {
  guard run_tx(tx => self.try_acquire(tx, n)) is Committed(true) else {
    return None
  }
  defer ignore(run_tx(tx => self.release(tx, n)))
  Some(body())
}

///|
/// Run `body` while holding one permit (see `with_permits`).
pub fn[A] TxSemaphore::with_permit(
  self : TxSemaphore,
  body : () -> A raise?,
) -> A? raise? {
  self.with_permits(1, body)
}

// =============================================================================
// TxSubscriptionRef
// =============================================================================

///|
/// Compute `(result, next)` from the current value, store and broadcast `next`, and return
/// `result`.
pub fn[A, B] TxSubscriptionRef::modify(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
  f : (A) -> (B, A),
) -> B {
  let (result, next) = f(tx.get(self.ref_))
  self.set(tx, next)
  result
}

///|
/// Store and broadcast `value`, returning the previous value.
pub fn[A] TxSubscriptionRef::get_and_set(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
  value : A,
) -> A {
  let prev = tx.get(self.ref_)
  self.set(tx, value)
  prev
}

///|
/// Store and broadcast `f(current)`, returning the previous value.
pub fn[A] TxSubscriptionRef::get_and_update(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
  f : (A) -> A,
) -> A {
  let prev = tx.get(self.ref_)
  self.set(tx, f(prev))
  prev
}
