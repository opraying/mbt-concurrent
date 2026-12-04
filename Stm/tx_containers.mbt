/// - **Overlay**: raii-async — Transactional STM containers (`TxDeferred`, `TxHashMap`, `TxHashSet`, `TxChunk`, `TxPriorityQueue`, `TxPubSub`, `TxSubscription`, `TxReentrantLock`, `TxSubscriptionRef`).

///|
let next_tx_sub_id : Ref[UInt64] = { val: 1UL, }

// =============================================================================
// 1. TxDeferred[A, E]
// =============================================================================

///|
/// Write-once transactional promise/deferred holding an optional `Result[A, E]`.
/// Readers calling `await_tx` trigger `tx.retry_tx()` until settled; only the
/// first completion (`succeed`, `fail`, or `complete`) commits and returns `true`.
pub struct TxDeferred[A, E] {
  priv state : TxRef[Result[A, E]?]
}

///|
/// Create a new unsettled `TxDeferred[A, E]`.
#alias(make)
pub fn[A, E] TxDeferred::new() -> TxDeferred[A, E] {
  { state: TxRef::new(None), }
}

///|
/// Non-blocking transactional inspection of `self`, returning `None` if unsettled.
pub fn[A, E] TxDeferred::poll(
  self : TxDeferred[A, E],
  tx : TxJournal,
) -> Result[A, E]? {
  tx.get(self.state)
}

///|
/// Wait transactionally for `self` to settle: triggers `tx.retry_tx()` and returns
/// `None` while unsettled, or returns `Some(result)` once settled.
pub fn[A, E] TxDeferred::await_tx(
  self : TxDeferred[A, E],
  tx : TxJournal,
) -> Result[A, E]? {
  match tx.get(self.state) {
    Some(res) => Some(res)
    None => {
      tx.retry_tx()
      None
    }
  }
}

///|
/// Complete `self` with `result` if not already settled; returns `true` on first
/// completion and `false` if already completed.
#alias(done)
pub fn[A, E] TxDeferred::complete(
  self : TxDeferred[A, E],
  tx : TxJournal,
  result : Result[A, E],
) -> Bool {
  match tx.get(self.state) {
    Some(_) => false
    None => {
      tx.set(self.state, Some(result))
      true
    }
  }
}

///|
/// Complete `self` with `Ok(value)` if unsettled; returns `true` on first completion.
pub fn[A, E] TxDeferred::succeed(
  self : TxDeferred[A, E],
  tx : TxJournal,
  value : A,
) -> Bool {
  self.complete(tx, Ok(value))
}

///|
/// Complete `self` with `Err(err)` if unsettled; returns `true` on first completion.
pub fn[A, E] TxDeferred::fail(
  self : TxDeferred[A, E],
  tx : TxJournal,
  err : E,
) -> Bool {
  self.complete(tx, Err(err))
}

///|
/// Return `true` if `self` has already been settled inside `tx`.
pub fn[A, E] TxDeferred::is_done(
  self : TxDeferred[A, E],
  tx : TxJournal,
) -> Bool {
  tx.get(self.state) is Some(_)
}

// =============================================================================
// 2. TxHashMap[K, V]
// =============================================================================

///|
/// Transactional key-value map backed by `TxRef[Map[K, V]]` with copy-on-write
/// staging so aborted or retried transactions never mutate committed state.
pub struct TxHashMap[K, V] {
  priv entries : TxRef[Map[K, V]]
}

///|
/// Create an empty `TxHashMap[K, V]`.
#alias(make)
#alias(empty)
pub fn[K : Eq + Hash, V] TxHashMap::new() -> TxHashMap[K, V] {
  { entries: TxRef::new(Map([])), }
}

///|
/// Create a `TxHashMap[K, V]` populated from `entries`.
#alias(from_iterable)
pub fn[K : Eq + Hash, V] TxHashMap::from_entries(
  entries : ArrayView[(K, V)],
) -> TxHashMap[K, V] {
  let m : Map[K, V] = Map([])
  for entry in entries {
    m[entry.0] = entry.1
  }
  { entries: TxRef::new(m), }
}

///|
/// Look up `key` inside `tx`.
pub fn[K : Eq + Hash, V] TxHashMap::get(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
) -> V? {
  tx.get(self.entries).get(key)
}

///|
/// Insert or overwrite `key` with `value` transactionally.
pub fn[K : Eq + Hash, V] TxHashMap::set(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
  value : V,
) -> Unit {
  let next = tx.get(self.entries).copy()
  next[key] = value
  tx.set(self.entries, next)
}

///|
/// Remove `key` transactionally; returns `true` if `key` was present.
pub fn[K : Eq + Hash, V] TxHashMap::remove(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
) -> Bool {
  let cur = tx.get(self.entries)
  if cur.get(key) is None {
    return false
  }
  let next = cur.copy()
  ignore(next.remove(key))
  tx.set(self.entries, next)
  true
}

///|
/// Return `true` if `key` exists in `self` within `tx`.
#alias(has)
pub fn[K : Eq + Hash, V] TxHashMap::contains(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
) -> Bool {
  tx.get(self.entries).get(key) is Some(_)
}

///|
/// Replace the value at `key` with `f(value)` when `key` is present and return
/// the previous value (Effect `TxHashMap.modify`); an absent key is left absent
/// and gives `None`.
pub fn[K : Eq + Hash, V] TxHashMap::modify(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
  f : (V) -> V,
) -> V? {
  let cur = tx.get(self.entries)
  guard cur.get(key) is Some(prev) else { return None }
  let next = cur.copy()
  next[key] = f(prev)
  tx.set(self.entries, next)
  Some(prev)
}

///|
/// Transform the entry at `key` with `f` (Effect `TxHashMap.modifyAt`):
/// `f` receives the current value or `None`; returning `Some(v)` sets `key` to
/// `v` and returning `None` removes it.
pub fn[K : Eq + Hash, V] TxHashMap::modify_at(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
  f : (V?) -> V?,
) -> Unit {
  let cur = tx.get(self.entries)
  let prev = cur.get(key)
  match f(prev) {
    Some(v) => {
      let next = cur.copy()
      next[key] = v
      tx.set(self.entries, next)
    }
    None =>
      if prev is Some(_) {
        let next = cur.copy()
        ignore(next.remove(key))
        tx.set(self.entries, next)
      }
  }
}

///|
/// Update the value at `key` using `f` if present; returns `Some(new_value)` or
/// `None` if `key` is absent.
pub fn[K : Eq + Hash, V] TxHashMap::update(
  self : TxHashMap[K, V],
  tx : TxJournal,
  key : K,
  f : (V) -> V,
) -> V? {
  let cur = tx.get(self.entries)
  match cur.get(key) {
    Some(v) => {
      let next_v = f(v)
      let next = cur.copy()
      next[key] = next_v
      tx.set(self.entries, next)
      Some(next_v)
    }
    None => None
  }
}

///|
/// Remove all entries from `self` transactionally.
pub fn[K : Eq + Hash, V] TxHashMap::clear(
  self : TxHashMap[K, V],
  tx : TxJournal,
) -> Unit {
  if !tx.get(self.entries).is_empty() {
    tx.set(self.entries, Map([]))
  }
}

///|
/// Return the number of entries in `self` within `tx`.
pub fn[K, V] TxHashMap::size(self : TxHashMap[K, V], tx : TxJournal) -> Int32 {
  tx.get(self.entries).length()
}

///|
/// Return `true` when `self` has no entries in `tx`.
pub fn[K, V] TxHashMap::is_empty(
  self : TxHashMap[K, V],
  tx : TxJournal,
) -> Bool {
  tx.get(self.entries).is_empty()
}

///|
/// Return an array snapshot of all keys currently in `self`.
pub fn[K, V] TxHashMap::keys(
  self : TxHashMap[K, V],
  tx : TxJournal,
) -> Array[K] {
  let out : Array[K] = []
  tx.get(self.entries).each((k, _v) => out.push(k))
  out
}

///|
/// Return an array snapshot of all values currently in `self`.
#alias(to_values)
pub fn[K, V] TxHashMap::values(
  self : TxHashMap[K, V],
  tx : TxJournal,
) -> Array[V] {
  let out : Array[V] = []
  tx.get(self.entries).each((_k, v) => out.push(v))
  out
}

///|
/// Return an array snapshot of all `(key, value)` pairs currently in `self`.
#alias(entries)
#alias(to_entries)
pub fn[K, V] TxHashMap::to_array(
  self : TxHashMap[K, V],
  tx : TxJournal,
) -> Array[(K, V)] {
  let out : Array[(K, V)] = []
  tx.get(self.entries).each((k, v) => out.push((k, v)))
  out
}

// =============================================================================
// 3. TxHashSet[V]
// =============================================================================

///|
/// Transactional hash set backed by `TxRef[Map[V, Unit]]`.
pub struct TxHashSet[V] {
  priv entries : TxRef[Map[V, Unit]]
}

///|
/// Create an empty `TxHashSet[V]`.
#alias(make)
#alias(empty)
pub fn[V : Eq + Hash] TxHashSet::new() -> TxHashSet[V] {
  { entries: TxRef::new(Map([])), }
}

///|
/// Create a `TxHashSet[V]` populated from `items`.
#alias(from_iterable)
pub fn[V : Eq + Hash] TxHashSet::from_view(
  items : ArrayView[V],
) -> TxHashSet[V] {
  let m : Map[V, Unit] = Map([])
  for item in items {
    m[item] = ()
  }
  { entries: TxRef::new(m), }
}

///|
/// Add `value` to `self` transactionally; returns `true` if newly inserted or
/// `false` if already present.
pub fn[V : Eq + Hash] TxHashSet::add(
  self : TxHashSet[V],
  tx : TxJournal,
  value : V,
) -> Bool {
  let cur = tx.get(self.entries)
  if cur.get(value) is Some(_) {
    return false
  }
  let next = cur.copy()
  next[value] = ()
  tx.set(self.entries, next)
  true
}

///|
/// Remove `value` from `self` transactionally; returns `true` if `value` was present.
pub fn[V : Eq + Hash] TxHashSet::remove(
  self : TxHashSet[V],
  tx : TxJournal,
  value : V,
) -> Bool {
  let cur = tx.get(self.entries)
  if cur.get(value) is None {
    return false
  }
  let next = cur.copy()
  ignore(next.remove(value))
  tx.set(self.entries, next)
  true
}

///|
/// Return `true` if `value` is a member of `self` within `tx`.
#alias(has)
pub fn[V : Eq + Hash] TxHashSet::contains(
  self : TxHashSet[V],
  tx : TxJournal,
  value : V,
) -> Bool {
  tx.get(self.entries).get(value) is Some(_)
}

///|
/// Return a new `TxHashSet[V]` containing the union of `self` and `other` observed in `tx`.
pub fn[V : Eq + Hash] TxHashSet::union(
  self : TxHashSet[V],
  tx : TxJournal,
  other : TxHashSet[V],
) -> TxHashSet[V] {
  let combined = tx.get(self.entries).copy()
  tx.get(other.entries).each((k, _v) => combined[k] = ())
  { entries: TxRef::new(combined), }
}

///|
/// Return a new `TxHashSet[V]` containing the intersection of `self` and `other` observed in `tx`.
#alias(intersection)
pub fn[V : Eq + Hash] TxHashSet::inter(
  self : TxHashSet[V],
  tx : TxJournal,
  other : TxHashSet[V],
) -> TxHashSet[V] {
  let a = tx.get(self.entries)
  let b = tx.get(other.entries)
  let common : Map[V, Unit] = Map([])
  a.each((k, _v) => if b.get(k) is Some(_) { common[k] = () })
  { entries: TxRef::new(common), }
}

///|
/// Return a new `TxHashSet[V]` containing elements in `self` that are not in `other`.
#alias(difference)
pub fn[V : Eq + Hash] TxHashSet::diff(
  self : TxHashSet[V],
  tx : TxJournal,
  other : TxHashSet[V],
) -> TxHashSet[V] {
  let a = tx.get(self.entries)
  let b = tx.get(other.entries)
  let res : Map[V, Unit] = Map([])
  a.each((k, _v) => if b.get(k) is None { res[k] = () })
  { entries: TxRef::new(res), }
}

///|
/// Return the number of elements in `self` within `tx`.
pub fn[V] TxHashSet::size(self : TxHashSet[V], tx : TxJournal) -> Int32 {
  tx.get(self.entries).length()
}

///|
/// Return `true` when `self` has no elements in `tx`.
pub fn[V] TxHashSet::is_empty(self : TxHashSet[V], tx : TxJournal) -> Bool {
  tx.get(self.entries).is_empty()
}

///|
/// Return an array snapshot of all elements currently in `self`.
pub fn[V] TxHashSet::to_array(self : TxHashSet[V], tx : TxJournal) -> Array[V] {
  let out : Array[V] = []
  tx.get(self.entries).each((k, _v) => out.push(k))
  out
}

// =============================================================================
// 4. TxChunk[A]
// =============================================================================

///|
/// Transactional indexed sequence backed by `TxRef[@deque.Deque[A]]` supporting
/// efficient prepend/append, indexed access, slicing, mapping, filtering, and folding.
pub struct TxChunk[A] {
  priv items : TxRef[@deque.Deque[A]]
}

///|
/// Create an empty `TxChunk[A]`.
pub fn[A] TxChunk::empty() -> TxChunk[A] {
  { items: TxRef::new(@deque.Deque([])), }
}

///|
/// Create a `TxChunk[A]` initialized with elements from `items`.
#alias(make)
#alias(from_iterable)
pub fn[A] TxChunk::from_view(items : ArrayView[A]) -> TxChunk[A] {
  { items: TxRef::new(@deque.Deque(items)), }
}

///|
/// Read the element at `index` inside `tx`, returning `None` if out of bounds.
pub fn[A] TxChunk::get(self : TxChunk[A], tx : TxJournal, index : Int32) -> A? {
  tx.get(self.items).get(index)
}

///|
/// Replace the element at `index` with `value` transactionally; returns `true`
/// if `index` is within bounds and `false` otherwise.
pub fn[A] TxChunk::set(
  self : TxChunk[A],
  tx : TxJournal,
  index : Int32,
  value : A,
) -> Bool {
  let cur = tx.get(self.items)
  if index < 0 || index >= cur.length() {
    return false
  }
  let next = cur.copy()
  next[index] = value
  tx.set(self.items, next)
  true
}

///|
/// Append `item` to the back of `self` transactionally.
pub fn[A] TxChunk::append(self : TxChunk[A], tx : TxJournal, item : A) -> Unit {
  let next = tx.get(self.items).copy()
  next.push_back(item)
  tx.set(self.items, next)
}

///|
/// Prepend `item` to the front of `self` transactionally.
pub fn[A] TxChunk::prepend(self : TxChunk[A], tx : TxJournal, item : A) -> Unit {
  let next = tx.get(self.items).copy()
  next.push_front(item)
  tx.set(self.items, next)
}

///|
/// Append all elements from `other` into `self` transactionally.
pub fn[A] TxChunk::concat(
  self : TxChunk[A],
  tx : TxJournal,
  other : TxChunk[A],
) -> Unit {
  let rhs = tx.get(other.items)
  if rhs.is_empty() {
    return
  }
  let next = tx.get(self.items).copy()
  rhs.each(v => next.push_back(v))
  tx.set(self.items, next)
}

///|
/// Retain only the elements in `[start, end)` (clamped to bounds) in `self`
/// transactionally.
pub fn[A] TxChunk::slice(
  self : TxChunk[A],
  tx : TxJournal,
  start : Int32,
  end : Int32,
) -> Unit {
  let cur = tx.get(self.items)
  let len = cur.length()
  let s = if start < 0 { 0 } else if start > len { len } else { start }
  let e = if end < s { s } else if end > len { len } else { end }
  let next : @deque.Deque[A] = @deque.Deque([], capacity=e - s)
  for i in s..<e {
    next.push_back(cur[i])
  }
  tx.set(self.items, next)
}

///|
/// Transform every element of `self` in place with `f` transactionally.
pub fn[A] TxChunk::map(self : TxChunk[A], tx : TxJournal, f : (A) -> A) -> Unit {
  let cur = tx.get(self.items)
  let next = cur.map(f)
  tx.set(self.items, next)
}

///|
/// Retain only elements satisfying `pred` in `self` transactionally.
pub fn[A] TxChunk::filter(
  self : TxChunk[A],
  tx : TxJournal,
  pred : (A) -> Bool,
) -> Unit {
  let cur = tx.get(self.items)
  let next = cur.filter(pred)
  tx.set(self.items, next)
}

///|
/// Left-fold all elements of `self` in `tx` starting from `init`.
pub fn[A, B] TxChunk::fold(
  self : TxChunk[A],
  tx : TxJournal,
  init : B,
  f : (B, A) -> B,
) -> B {
  let mut acc = init
  tx.get(self.items).each(v => acc = f(acc, v))
  acc
}

///|
/// Return the number of elements in `self` within `tx`.
#alias(size)
pub fn[A] TxChunk::len(self : TxChunk[A], tx : TxJournal) -> Int32 {
  tx.get(self.items).length()
}

///|
/// Return `true` when `self` has no elements in `tx`.
pub fn[A] TxChunk::is_empty(self : TxChunk[A], tx : TxJournal) -> Bool {
  tx.get(self.items).is_empty()
}

///|
/// Return an array snapshot of all elements currently in `self`.
pub fn[A] TxChunk::to_array(self : TxChunk[A], tx : TxJournal) -> Array[A] {
  tx.get(self.items).to_array()
}

// =============================================================================
// 5. TxPriorityQueue[A]
// =============================================================================

///|
fn[A] heap_sift_up(
  heap : Array[A],
  start_idx : Int32,
  cmp : (A, A) -> Int32,
) -> Unit {
  let mut idx = start_idx
  for ;; {
    if idx <= 0 {
      break
    }
    let parent = (idx - 1) / 2
    if cmp(heap[idx], heap[parent]) < 0 {
      let tmp = heap[idx]
      heap[idx] = heap[parent]
      heap[parent] = tmp
      idx = parent
    } else {
      break
    }
  }
}

///|
fn[A] heap_sift_down(
  heap : Array[A],
  start_idx : Int32,
  cmp : (A, A) -> Int32,
) -> Unit {
  let n = heap.length()
  let mut idx = start_idx
  for ;; {
    let left = idx * 2 + 1
    if left >= n {
      break
    }
    let right = left + 1
    let smallest = if right < n && cmp(heap[right], heap[left]) < 0 {
      right
    } else {
      left
    }
    if cmp(heap[smallest], heap[idx]) < 0 {
      let tmp = heap[idx]
      heap[idx] = heap[smallest]
      heap[smallest] = tmp
      idx = smallest
    } else {
      break
    }
  }
}

///|
fn[A] heap_pop_min(heap : Array[A], cmp : (A, A) -> Int32) -> A? {
  let n = heap.length()
  if n == 0 {
    return None
  }
  let top = heap[0]
  if n == 1 {
    ignore(heap.pop())
    return Some(top)
  }
  match heap.pop() {
    Some(last) => {
      heap[0] = last
      heap_sift_down(heap, 0, cmp)
    }
    None => ()
  }
  Some(top)
}

///|
/// Transactional binary min-heap priority queue ordered by `compare`
/// (`compare(a, b) < 0` means `a` is dequeued before `b`).
pub struct TxPriorityQueue[A] {
  priv compare : (A, A) -> Int32
  priv heap : TxRef[Array[A]]
}

///|
/// Create an empty `TxPriorityQueue[A]` ordered by `compare`.
#alias(make)
#alias(empty)
pub fn[A] TxPriorityQueue::new(compare : (A, A) -> Int32) -> TxPriorityQueue[A] {
  { compare, heap: TxRef::new([]), }
}

///|
/// Insert `item` into the priority queue in O(log N) heap comparisons.
pub fn[A] TxPriorityQueue::offer(
  self : TxPriorityQueue[A],
  tx : TxJournal,
  item : A,
) -> Unit {
  let next = tx.get(self.heap).copy()
  next.push(item)
  heap_sift_up(next, next.length() - 1, self.compare)
  tx.set(self.heap, next)
}

///|
/// Atomically insert all elements from `items` into the priority queue.
pub fn[A] TxPriorityQueue::offer_all(
  self : TxPriorityQueue[A],
  tx : TxJournal,
  items : ArrayView[A],
) -> Unit {
  if items.is_empty() {
    return
  }
  let next = tx.get(self.heap).copy()
  for item in items {
    next.push(item)
    heap_sift_up(next, next.length() - 1, self.compare)
  }
  tx.set(self.heap, next)
}

///|
/// Peek the highest-priority (smallest) element in O(1) without removing it.
#alias(peek_option)
pub fn[A] TxPriorityQueue::peek(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> A? {
  let cur = tx.get(self.heap)
  if cur.is_empty() {
    None
  } else {
    Some(cur[0])
  }
}

///|
/// Remove and return the highest-priority element; calls `tx.retry_tx()` and
/// returns `None` when the queue is empty.
pub fn[A] TxPriorityQueue::take(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> A? {
  let cur = tx.get(self.heap)
  if cur.is_empty() {
    tx.retry_tx()
    return None
  }
  let next = cur.copy()
  let res = heap_pop_min(next, self.compare)
  tx.set(self.heap, next)
  res
}

///|
/// Non-retrying take: removes and returns the highest-priority element, or
/// `None` without retrying if the queue is empty.
pub fn[A] TxPriorityQueue::take_option(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> A? {
  let cur = tx.get(self.heap)
  if cur.is_empty() {
    return None
  }
  let next = cur.copy()
  let res = heap_pop_min(next, self.compare)
  tx.set(self.heap, next)
  res
}

///|
/// Drain all queued elements in ascending priority order without retrying when empty.
pub fn[A] TxPriorityQueue::take_all(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> Array[A] {
  let cur = tx.get(self.heap)
  if cur.is_empty() {
    return []
  }
  let scratch = cur.copy()
  let out : Array[A] = []
  for ;; {
    match heap_pop_min(scratch, self.compare) {
      Some(v) => out.push(v)
      None => break
    }
  }
  tx.set(self.heap, [])
  out
}

///|
/// Drain up to `max` elements in ascending priority order without retrying.
pub fn[A] TxPriorityQueue::take_up_to(
  self : TxPriorityQueue[A],
  tx : TxJournal,
  max : Int32,
) -> Array[A] {
  if max <= 0 {
    return []
  }
  let cur = tx.get(self.heap)
  if cur.is_empty() {
    return []
  }
  let next = cur.copy()
  let limit = if max < next.length() { max } else { next.length() }
  let out : Array[A] = []
  for _ in 0..<limit {
    match heap_pop_min(next, self.compare) {
      Some(v) => out.push(v)
      None => break
    }
  }
  tx.set(self.heap, next)
  out
}

///|
/// Return the number of elements in `self` within `tx`.
#alias(size)
pub fn[A] TxPriorityQueue::len(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> Int32 {
  tx.get(self.heap).length()
}

///|
/// Return `true` when `self` has no elements in `tx`.
pub fn[A] TxPriorityQueue::is_empty(
  self : TxPriorityQueue[A],
  tx : TxJournal,
) -> Bool {
  tx.get(self.heap).is_empty()
}

// =============================================================================
// 6. TxPubSub[A] & TxSubscription[A]
// =============================================================================

///|
/// Transactional publish/subscribe broadcast hub delivering each published item
/// atomically to every active subscriber's `TxQueue[A]`.
pub struct TxPubSub[A] {
  priv capacity : Int32?
  priv strategy : TxQueueStrategy
  priv subscribers : TxRef[Map[UInt64, TxQueue[A]]]
  priv shutdown_ref : TxRef[Bool]
}

///|
/// Handle to a single subscriber's queue on a `TxPubSub[A]`.
pub struct TxSubscription[A] {
  id : UInt64
  priv pubsub : TxPubSub[A]
  priv queue : TxQueue[A]
}

///|
/// Create a new `TxPubSub[A]`: unbounded without `capacity`, otherwise the same as
/// `TxPubSub::bounded(capacity)` (subscribers get bounded queues and `publish`
/// retries atomically while any subscriber queue is full).
#alias(make)
pub fn[A] TxPubSub::new(capacity? : Int32) -> TxPubSub[A] {
  match capacity {
    None =>
      {
        capacity: None,
        strategy: Unbounded,
        subscribers: TxRef::new(Map([])),
        shutdown_ref: TxRef::new(false),
      }
    Some(cap) => TxPubSub::bounded(cap)
  }
}

///|
/// Shut `self` down transactionally (Effect `TxPubSub.shutdown`): every current
/// subscriber queue is shut down (their takes then return `None`) and later
/// publishes return `false`. Subscribers stay registered, and a subscriber added
/// afterwards gets an open queue that receives nothing, as in Effect. A no-op when
/// already shut down.
pub fn[A] TxPubSub::shutdown(self : TxPubSub[A], tx : TxJournal) -> Unit {
  if tx.get(self.shutdown_ref) {
    return
  }
  tx.set(self.shutdown_ref, true)
  tx.get(self.subscribers).each((_id, q) => ignore(q.shutdown(tx)))
}

///|
/// Return `true` when `self` has been shut down in `tx`.
pub fn[A] TxPubSub::is_shutdown(self : TxPubSub[A], tx : TxJournal) -> Bool {
  tx.get(self.shutdown_ref)
}

///|
/// Register a new subscriber transactionally (Effect `TxPubSub.acquireSubscriber`)
/// with a queue of the hub's strategy and capacity; if the enclosing transaction
/// aborts or retries, the subscription is rolled back. Release it with
/// `TxSubscription::unsubscribe` (Effect `releaseSubscriber`).
#alias(acquire_subscriber)
pub fn[A] TxPubSub::subscribe(
  self : TxPubSub[A],
  tx : TxJournal,
) -> TxSubscription[A] {
  let sub_id = next_tx_sub_id.val
  next_tx_sub_id.val = sub_id + 1UL
  let cap = self.capacity.unwrap_or(2147483647)
  let q : TxQueue[A] = match self.strategy {
    Unbounded => TxQueue::unbounded()
    Bounded => TxQueue::new(cap)
    Dropping => TxQueue::dropping(cap)
    Sliding => TxQueue::sliding(cap)
  }
  let next = tx.get(self.subscribers).copy()
  next[sub_id] = q
  tx.set(self.subscribers, next)
  { id: sub_id, pubsub: self, queue: q, }
}

///|
/// Atomically broadcast `item` to every active subscriber.
/// On bounded hubs, triggers `tx.retry_tx()` and rolls back all deliveries if any
/// subscriber queue is full. Returns `true` when delivered to all subscribers.
pub fn[A] TxPubSub::publish(
  self : TxPubSub[A],
  tx : TxJournal,
  item : A,
) -> Bool {
  if tx.get(self.shutdown_ref) {
    return false
  }
  let subs = tx.get(self.subscribers)
  let mut all_ok = true
  subs.each((_id, q) => {
    if !tx.retry_requested {
      if !q.offer(tx, item) {
        all_ok = false
      }
    }
  })
  if tx.retry_requested {
    false
  } else {
    all_ok
  }
}

///|
/// Atomically broadcast all items in `items` to every active subscriber.
/// On bounded hubs, rolls back cleanly via `tx.retry_tx()` if any subscriber
/// cannot fit the batch.
pub fn[A] TxPubSub::publish_all(
  self : TxPubSub[A],
  tx : TxJournal,
  items : ArrayView[A],
) -> Bool {
  if tx.get(self.shutdown_ref) {
    return false
  }
  let mut all_ok = true
  for item in items {
    if !self.publish(tx, item) {
      all_ok = false
      if tx.retry_requested {
        return false
      }
    }
  }
  all_ok
}

///|
/// Return the number of active subscribers currently attached to `self` in `tx`.
pub fn[A] TxPubSub::subscriber_count(
  self : TxPubSub[A],
  tx : TxJournal,
) -> Int32 {
  tx.get(self.subscribers).length()
}

///|
/// Receive the next published item from `self` (Effect `TxQueue.take` on the
/// subscriber queue); triggers `tx.retry_tx()` and returns `None` while empty, or
/// returns `None` without retrying once the queue is shut down (`unsubscribe` or
/// `TxPubSub::shutdown`).
pub fn[A] TxSubscription::recv(self : TxSubscription[A], tx : TxJournal) -> A? {
  self.queue.take(tx)
}

///|
/// Non-retrying receive: returns `Some(item)` if buffered or `None` without
/// calling `tx.retry_tx()` if empty.
pub fn[A] TxSubscription::try_recv(
  self : TxSubscription[A],
  tx : TxJournal,
) -> A? {
  if self.queue.is_empty(tx) {
    None
  } else {
    self.queue.take(tx)
  }
}

///|
/// The subscriber's own queue, for the rest of the `TxQueue` API (`len`,
/// `take_all`, `take_exit`, ...); Effect's `acquireSubscriber` returns this queue.
pub fn[A] TxSubscription::queue(self : TxSubscription[A]) -> TxQueue[A] {
  self.queue
}

///|
/// Unsubscribe `self` from its `TxPubSub[A]` (Effect `releaseSubscriber`) and shut
/// down its queue so buffered items are released and future `recv` calls do not
/// retry.
#alias(release)
pub fn[A] TxSubscription::unsubscribe(
  self : TxSubscription[A],
  tx : TxJournal,
) -> Unit {
  let cur = tx.get(self.pubsub.subscribers)
  if cur.get(self.id) is Some(_) {
    let next = cur.copy()
    ignore(next.remove(self.id))
    tx.set(self.pubsub.subscribers, next)
  }
  ignore(self.queue.shutdown(tx))
}

// =============================================================================
// 7. TxReentrantLock
// =============================================================================

///|
/// Holders of a `TxReentrantLock` (Effect's `LockState`): read counts per owner and the
/// writer with its count. Anonymous holders (no `owner_id`) are counted apart and
/// are never reentrant.
priv struct LockState {
  anon_readers : Int32
  readers : Map[UInt64, Int32]
  anon_writer : Int32
  writer : (UInt64, Int32)?
}

///|
fn LockState::empty() -> LockState {
  { anon_readers: 0, readers: Map([]), anon_writer: 0, writer: None, }
}

///|
fn LockState::total_readers(self : LockState) -> Int32 {
  let mut total = self.anon_readers
  self.readers.each((_id, count) => total = total + count)
  total
}

///|
fn LockState::is_write_locked(self : LockState) -> Bool {
  self.anon_writer > 0 || self.writer is Some(_)
}

///|
/// Whether a writer other than `owner` (`None`: anonymous) holds the lock.
fn LockState::other_writer(self : LockState, owner : UInt64?) -> Bool {
  if self.anon_writer > 0 {
    return true
  }
  match (self.writer, owner) {
    (Some((wid, _)), Some(id)) => wid != id
    (Some(_), None) => true
    (None, _) => false
  }
}

///|
/// Whether a reader other than `owner` (`None`: anonymous) holds the lock.
fn LockState::other_readers(self : LockState, owner : UInt64?) -> Bool {
  if self.anon_readers > 0 {
    return true
  }
  let mut other = false
  self.readers.each((id, count) => {
    if count > 0 && owner != Some(id) {
      other = true
    }
  })
  other
}

///|
/// Transactional reentrant read/write lock (Effect `TxReentrantLock`): any number of
/// readers, or one writer. Effect keys holders by fiber; here the holder is the
/// `owner_id` argument. The same owner may re-enter read and write locks, take a
/// read lock while it writes, and upgrade to a write lock when it is the only
/// reader. A waiting writer does not hold back new readers (as in Effect). Calls
/// without `owner_id` are anonymous: they share no identity, so they never re-enter.
pub struct TxReentrantLock {
  priv state : TxRef[LockState]
}

///|
/// Create a new unlocked `TxReentrantLock`.
#alias(make)
pub fn TxReentrantLock::new() -> TxReentrantLock {
  { state: TxRef::new(LockState::empty()), }
}

///|
/// Grant a read lock, returning the owner's new read count, or `0` if another owner
/// holds the write lock.
fn TxReentrantLock::grant_read(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id : UInt64?,
) -> Int32 {
  let cur = tx.get(self.state)
  if cur.other_writer(owner_id) {
    return 0
  }
  match owner_id {
    None => {
      tx.set(self.state, { ..cur, anon_readers: cur.anon_readers + 1, })
      cur.anon_readers + 1
    }
    Some(id) => {
      let count = cur.readers.get(id).unwrap_or(0) + 1
      let readers = cur.readers.copy()
      readers[id] = count
      tx.set(self.state, { ..cur, readers, })
      count
    }
  }
}

///|
/// Grant the write lock, returning the owner's new write count, or `0` if another
/// owner holds a read or write lock.
fn TxReentrantLock::grant_write(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id : UInt64?,
) -> Int32 {
  let cur = tx.get(self.state)
  if cur.other_writer(owner_id) || cur.other_readers(owner_id) {
    return 0
  }
  match owner_id {
    None => {
      tx.set(self.state, { ..cur, anon_writer: 1, })
      1
    }
    Some(id) => {
      let count = match cur.writer {
        Some((_, n)) => n + 1
        None => 1
      }
      tx.set(self.state, { ..cur, writer: Some((id, count)), })
      count
    }
  }
}

///|
/// Acquire a read lock (Effect `acquireRead`) and return the owner's read count.
/// Calls `tx.retry_tx()` and returns `0` while another owner holds the write lock.
pub fn TxReentrantLock::acquire_read(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id? : UInt64,
) -> Int32 {
  let count = self.grant_read(tx, owner_id)
  if count == 0 {
    tx.retry_tx()
  }
  count
}

///|
/// Acquire the write lock (Effect `acquireWrite`) and return the owner's write count.
/// Calls `tx.retry_tx()` and returns `0` while another owner holds a read or write
/// lock.
pub fn TxReentrantLock::acquire_write(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id? : UInt64,
) -> Int32 {
  let count = self.grant_write(tx, owner_id)
  if count == 0 {
    tx.retry_tx()
  }
  count
}

///|
/// Non-retrying read lock acquisition: returns `true` if acquired or `false`
/// without calling `tx.retry_tx()`.
pub fn TxReentrantLock::try_acquire_read(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id? : UInt64,
) -> Bool {
  self.grant_read(tx, owner_id) > 0
}

///|
/// Non-retrying write lock acquisition: returns `true` if acquired or `false`
/// without calling `tx.retry_tx()`.
pub fn TxReentrantLock::try_acquire_write(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id? : UInt64,
) -> Bool {
  self.grant_write(tx, owner_id) > 0
}

///|
/// Release one read lock of the owner (Effect `releaseRead`) and return its
/// remaining read count; `0` (and no change) when it holds none.
pub fn TxReentrantLock::release_read(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id? : UInt64,
) -> Int32 {
  let cur = tx.get(self.state)
  match owner_id {
    None => {
      if cur.anon_readers <= 0 {
        return 0
      }
      tx.set(self.state, { ..cur, anon_readers: cur.anon_readers - 1, })
      cur.anon_readers - 1
    }
    Some(id) => {
      let count = cur.readers.get(id).unwrap_or(0)
      if count <= 0 {
        return 0
      }
      let readers = cur.readers.copy()
      if count == 1 {
        readers.remove(id)
      } else {
        readers[id] = count - 1
      }
      tx.set(self.state, { ..cur, readers, })
      count - 1
    }
  }
}

///|
/// Release one write lock of the owner (Effect `releaseWrite`) and return its
/// remaining write count; `0` (and no change) when it is not the writer.
pub fn TxReentrantLock::release_write(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id? : UInt64,
) -> Int32 {
  let cur = tx.get(self.state)
  match owner_id {
    None => {
      if cur.anon_writer <= 0 {
        return 0
      }
      tx.set(self.state, { ..cur, anon_writer: 0, })
      0
    }
    Some(id) =>
      match cur.writer {
        Some((wid, count)) if wid == id => {
          let writer = if count <= 1 { None } else { Some((id, count - 1)) }
          tx.set(self.state, { ..cur, writer, })
          count - 1
        }
        _ => 0
      }
  }
}

///|
/// Return the number of read locks currently held by `owner_id` in `tx`.
pub fn TxReentrantLock::read_locks_for(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id : UInt64,
) -> Int32 {
  tx.get(self.state).readers.get(owner_id).unwrap_or(0)
}

///|
/// Return the number of write locks currently held by `owner_id` in `tx`.
pub fn TxReentrantLock::write_locks_for(
  self : TxReentrantLock,
  tx : TxJournal,
  owner_id : UInt64,
) -> Int32 {
  match tx.get(self.state).writer {
    Some((wid, count)) => if wid == owner_id { count } else { 0 }
    None => 0
  }
}

///|
/// Return the total number of read locks held, over all owners (Effect `readLocks`).
pub fn TxReentrantLock::read_locks(
  self : TxReentrantLock,
  tx : TxJournal,
) -> Int32 {
  tx.get(self.state).total_readers()
}

///|
/// Return `true` when a write lock is held (Effect `writeLocked`).
pub fn TxReentrantLock::write_locked(
  self : TxReentrantLock,
  tx : TxJournal,
) -> Bool {
  tx.get(self.state).is_write_locked()
}

///|
/// Return `true` when any read or write lock is held (Effect `locked`).
pub fn TxReentrantLock::locked(self : TxReentrantLock, tx : TxJournal) -> Bool {
  let cur = tx.get(self.state)
  cur.is_write_locked() || cur.total_readers() > 0
}

///|
/// Acquire a read lock within `tx`, run `body` and release the lock even if `body`
/// raises. Returns `None` (after `tx.retry_tx()`) if the lock is not available.
pub fn[A] TxReentrantLock::with_read_lock(
  self : TxReentrantLock,
  tx : TxJournal,
  body : () -> A raise?,
  owner_id? : UInt64,
) -> A? raise? {
  if self.acquire_read(tx, owner_id?) == 0 {
    return None
  }
  defer ignore(self.release_read(tx, owner_id?))
  Some(body())
}

///|
/// Acquire the write lock within `tx`, run `body` and release the lock even if
/// `body` raises. Returns `None` (after `tx.retry_tx()`) if the lock is not
/// available.
#alias(with_lock)
pub fn[A] TxReentrantLock::with_write_lock(
  self : TxReentrantLock,
  tx : TxJournal,
  body : () -> A raise?,
  owner_id? : UInt64,
) -> A? raise? {
  if self.acquire_write(tx, owner_id?) == 0 {
    return None
  }
  defer ignore(self.release_write(tx, owner_id?))
  Some(body())
}

// =============================================================================
// 8. TxSubscriptionRef[A]
// =============================================================================

///|
/// Transactional reference paired with a `TxPubSub[A]`: subscribers atomically
/// receive the current value upon `subscribe` followed by every subsequent
/// committed `set` or `update`.
pub struct TxSubscriptionRef[A] {
  priv ref_ : TxRef[A]
  priv pubsub : TxPubSub[A]
}

///|
/// Create a new `TxSubscriptionRef[A]` initialized with `initial`.
#alias(make)
pub fn[A] TxSubscriptionRef::new(initial : A) -> TxSubscriptionRef[A] {
  { ref_: TxRef::new(initial), pubsub: TxPubSub::new(), }
}

///|
/// Read the current value inside `tx`.
pub fn[A] TxSubscriptionRef::get(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
) -> A {
  tx.get(self.ref_)
}

///|
/// Atomically update the stored value to `value` and broadcast it to all active
/// subscribers.
pub fn[A] TxSubscriptionRef::set(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
  value : A,
) -> Unit {
  tx.set(self.ref_, value)
  ignore(self.pubsub.publish(tx, value))
}

///|
/// Atomically transform the stored value with `f` and publish the new value to all
/// active subscribers (Effect `TxSubscriptionRef.update`).
pub fn[A] TxSubscriptionRef::update(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
  f : (A) -> A,
) -> Unit {
  self.set(tx, f(tx.get(self.ref_)))
}

///|
/// Like `update`, returning the new value (Effect `TxSubscriptionRef.updateAndGet`).
pub fn[A] TxSubscriptionRef::update_and_get(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
  f : (A) -> A,
) -> A {
  let next = f(tx.get(self.ref_))
  self.set(tx, next)
  next
}

///|
/// Subscribe to changes of `self`: atomically enqueues the current value into
/// the new `TxSubscription[A]` followed by all future committed updates.
#alias(changes)
pub fn[A] TxSubscriptionRef::subscribe(
  self : TxSubscriptionRef[A],
  tx : TxJournal,
) -> TxSubscription[A] {
  let cur = tx.get(self.ref_)
  let sub = self.pubsub.subscribe(tx)
  ignore(sub.queue.offer(tx, cur))
  sub
}
