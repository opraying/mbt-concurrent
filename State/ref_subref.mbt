/// - **Overlay**: raii-async — Mutable `Ref[A]`, serialized reactive `SubscriptionRef[A]`, and auto-evicting `PartitionedSemaphore[K]`.

///|
/// Synchronous mutable state container with atomic-style update and modify combinators
/// (Effect v4 `Ref[A]`).
pub struct Ref[A] {
  priv mut value : A
}

///|
/// Create a new `Ref[A]` initialized with `initial`.
#alias(make)
pub fn[A] Ref::new(initial : A) -> Ref[A] {
  { value: initial, }
}

///|
/// Read the current value stored in this `Ref[A]`.
pub fn[A] Ref::get(self : Ref[A]) -> A {
  self.value
}

///|
/// Replace the current value stored in this `Ref[A]`.
pub fn[A] Ref::set(self : Ref[A], value : A) -> Unit {
  self.value = value
}

///|
/// Replace the stored value with `value` and return the previous value.
pub fn[A] Ref::get_and_set(self : Ref[A], value : A) -> A {
  let prev = self.value
  self.value = value
  prev
}

///|
/// Transform the stored value in place using `f`.
pub fn[A] Ref::update(self : Ref[A], f : (A) -> A raise?) -> Unit raise? {
  self.value = f(self.value)
}

///|
/// Transform the stored value using `f` and return the updated value.
pub fn[A] Ref::update_and_get(self : Ref[A], f : (A) -> A raise?) -> A raise? {
  let next = f(self.value)
  self.value = next
  next
}

///|
/// Transform the stored value using `f` and return the previous value.
pub fn[A] Ref::get_and_update(self : Ref[A], f : (A) -> A raise?) -> A raise? {
  let prev = self.value
  self.value = f(prev)
  prev
}

///|
/// Compute `(result, next_state)` from the current value, store `next_state`, and return `result`.
pub fn[A, B] Ref::modify(self : Ref[A], f : (A) -> (B, A) raise?) -> B raise? {
  let (ret, next) = f(self.value)
  self.value = next
  ret
}

///|
/// Serialized reactive state container emitting the current value upon subscription
/// and every subsequent committed update to active subscribers (Effect v4 `SubscriptionRef[A]`).
pub struct SubscriptionRef[A] {
  priv mut value : A
  priv mutex : @async.Mutex
  priv pubsub : BackpressurePubSub[A]
}

///|
/// Create a new `SubscriptionRef[A]` initialized with `initial`.
/// New subscribers immediately receive the latest committed value (starting with `initial`)
/// followed by every subsequent committed update.
#alias(make)
pub fn[A] SubscriptionRef::new(initial : A) -> SubscriptionRef[A] {
  let pubsub : BackpressurePubSub[A] = BackpressurePubSub::unbounded().with_replay(
    1,
  )
  ignore(pubsub.try_publish(initial))
  { value: initial, mutex: @async.Mutex(), pubsub, }
}

///|
/// Read the current committed value immediately.
pub fn[A] SubscriptionRef::get(self : SubscriptionRef[A]) -> A {
  self.value
}

///|
/// Serialized async write that updates the stored value and emits it to all active subscribers.
/// Returns `true` if committed, or `false` if cancelled while waiting for the internal lock.
#alias(set)
pub async fn[A] SubscriptionRef::set_async(
  self : SubscriptionRef[A],
  value : A,
) -> Bool noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return false
  }
  defer self.mutex.release()
  self.value = value
  ignore(self.pubsub.try_publish(value))
  true
}

///|
/// Serialized async read-modify-write. Holds the internal mutex across `f`, commits and
/// broadcasts `next_val` only when `f` returns `Success((ret, next_val))`, and always
/// releases the mutex via `defer` on error, defect, or cancellation.
pub async fn[A, B, E] SubscriptionRef::modify_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[(B, A), E],
) -> @Concurrent.Outcome[B, E] noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("SubscriptionRef lock cancelled"),
    )
  }
  defer self.mutex.release()
  match
    (@async.handle_cancellation(() => f(self.value)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "SubscriptionRef::modify_async raised: \{@debug.to_string(err)}",
            location: "SubscriptionRef::modify_async",
          }),
        )
    }) {
    Some(Success((ret, next_val))) => {
      self.value = next_val
      ignore(self.pubsub.try_publish(next_val))
      @Concurrent.Outcome::Success(ret)
    }
    Some(Failure(e)) => @Concurrent.Outcome::Failure(e)
    Some(FailureWithCleanup(e, fs)) =>
      @Concurrent.Outcome::FailureWithCleanup(e, fs)
    Some(Interrupted(r)) => @Concurrent.Outcome::Interrupted(r)
    Some(InterruptedWithCleanup(r, fs)) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    Some(Defect(d)) => @Concurrent.Outcome::Defect(d)
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("SubscriptionRef::modify_async cancelled"),
      )
  }
}

///|
/// Serialized async state update returning the newly committed value.
pub async fn[A, E] SubscriptionRef::update_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => f(cur).map(next => (next, next)))
}

///|
/// Serialized async state update returning the previous value on success.
pub async fn[A, E] SubscriptionRef::get_and_update_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => f(cur).map(next => (cur, next)))
}

///|
/// Serialized async state update returning the newly committed value on success.
pub async fn[A, E] SubscriptionRef::update_and_get_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => f(cur).map(next => (next, next)))
}

///|
/// Serialized async conditional read-modify-write (Effect
/// `SubscriptionRef.modifySomeEffect`). Holds the internal mutex across `f`:
/// when `f(cur)` yields `Success((ret, Some(next_val)))`, commits and broadcasts
/// `next_val`; `Success((ret, None))` leaves the state unchanged without
/// broadcasting. Either way `Success(ret)` is returned.
pub async fn[A, B, E] SubscriptionRef::modify_some_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[(B, A?), E],
) -> @Concurrent.Outcome[B, E] noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("SubscriptionRef lock cancelled"),
    )
  }
  defer self.mutex.release()
  match
    (@async.handle_cancellation(() => f(self.value)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "SubscriptionRef::modify_some_async raised: \{@debug.to_string(err)}",
            location: "SubscriptionRef::modify_some_async",
          }),
        )
    }) {
    Some(Success((ret, Some(next_val)))) => {
      self.value = next_val
      ignore(self.pubsub.try_publish(next_val))
      @Concurrent.Outcome::Success(ret)
    }
    Some(Success((ret, None))) => @Concurrent.Outcome::Success(ret)
    Some(Failure(e)) => @Concurrent.Outcome::Failure(e)
    Some(FailureWithCleanup(e, fs)) =>
      @Concurrent.Outcome::FailureWithCleanup(e, fs)
    Some(Interrupted(r)) => @Concurrent.Outcome::Interrupted(r)
    Some(InterruptedWithCleanup(r, fs)) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    Some(Defect(d)) => @Concurrent.Outcome::Defect(d)
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("SubscriptionRef::modify_some_async cancelled"),
      )
  }
}

///|
/// Subscribe to this `SubscriptionRef[A]`. The returned subscription immediately contains
/// the current committed value followed by all future committed updates.
#alias(changes)
pub fn[A] SubscriptionRef::subscribe(
  self : SubscriptionRef[A],
) -> PubSubSubscription[A] {
  self.pubsub.subscribe()
}

///|
/// Subscribe to this `SubscriptionRef[A]` and register an automatic `unsubscribe()` finalizer
/// on `scope`. Fails without leaking a subscription if `scope` is already closed.
pub fn[A] SubscriptionRef::subscribe_scoped(
  self : SubscriptionRef[A],
  scope : @Async.AsyncScope,
) -> Result[PubSubSubscription[A], String] {
  self.pubsub.subscribe_scoped(scope)
}

///|
/// Return the number of currently active subscribers observing this `SubscriptionRef[A]`.
pub fn[A] SubscriptionRef::subscriber_count(self : SubscriptionRef[A]) -> Int32 {
  self.pubsub.subscriber_count()
}

///|
priv struct PartSemWaiter {
  id : UInt64
  permits : Int32
  cond : @cond_var.Cond
  mut cancelled : Bool
}

///|
priv struct PartSemEntry {
  mut available : Int32
  waiters : @deque.Deque[PartSemWaiter]
}

///|
let next_part_sem_waiter_id : Ref[UInt64] = Ref::new(1UL)

///|
/// Per-key multi-permit async semaphore that automatically evicts idle keys once
/// all permits are restored and zero waiters remain, guaranteeing zero memory leaks
/// under unbounded high-cardinality key workloads.
pub struct PartitionedSemaphore[K] {
  priv permits_per_key : Int32
  priv entries : Map[K, PartSemEntry]
}

///|
/// Create a new `PartitionedSemaphore[K]` granting `permits_per_key` permits independently
/// to each distinct key (clamped to `>= 0`).
#alias(make)
pub fn[K : Eq + Hash] PartitionedSemaphore::new(
  permits_per_key : Int32,
) -> PartitionedSemaphore[K] {
  let p = if permits_per_key < 0 { 0 } else { permits_per_key }
  { permits_per_key: p, entries: Map([]), }
}

///|
/// Return the number of permits currently available for `key`.
/// Idle or unseen keys report the full `permits_per_key` without allocating an entry.
#alias(available)
pub fn[K : Eq + Hash] PartitionedSemaphore::available_permits(
  self : PartitionedSemaphore[K],
  key : K,
) -> Int32 {
  match self.entries.get(key) {
    Some(entry) => entry.available
    None => self.permits_per_key
  }
}

///|
/// Return the number of keys currently tracked in memory (keys with outstanding permits
/// or parked waiters). Returns `0` once all keys become idle.
pub fn[K] PartitionedSemaphore::active_keys(
  self : PartitionedSemaphore[K],
) -> Int32 {
  self.entries.length()
}

///|
fn remove_part_waiter(
  waiters : @deque.Deque[PartSemWaiter],
  id : UInt64,
) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  if waiters[0].id == id {
    ignore(waiters.pop_front())
    return
  }
  if waiters[len - 1].id == id {
    ignore(waiters.pop_back())
    return
  }
  for i in 1..<(len - 1) {
    if waiters[i].id == id {
      ignore(waiters.remove(i))
      return
    }
  }
}

///|
fn wake_eligible_part_waiters(entry : PartSemEntry) -> Unit {
  let mut budget = entry.available
  if budget <= 0 {
    return
  }
  for i in 0..<entry.waiters.length() {
    let w = entry.waiters[i]
    if w.cancelled {
      continue
    }
    if w.permits <= budget {
      budget = budget - w.permits
      w.cond.signal()
      if budget <= 0 {
        break
      }
    }
  }
}

///|
/// `true` when `entry` has a parked waiter that could ever be granted (a request for
/// more than `capacity` permits waits forever and must not block other requests).
fn part_entry_has_live_waiters(entry : PartSemEntry, capacity : Int32) -> Bool {
  for i in 0..<entry.waiters.length() {
    let w = entry.waiters[i]
    if !w.cancelled && w.permits <= capacity {
      return true
    }
  }
  false
}

///|
fn[K : Eq + Hash] PartitionedSemaphore::maybe_evict(
  self : PartitionedSemaphore[K],
  key : K,
) -> Unit {
  match self.entries.get(key) {
    Some(entry) =>
      if entry.available >= self.permits_per_key && entry.waiters.is_empty() {
        ignore(self.entries.remove(key))
      }
    None => ()
  }
}

///|
fn[K : Eq + Hash] PartitionedSemaphore::get_or_create_entry(
  self : PartitionedSemaphore[K],
  key : K,
) -> PartSemEntry {
  match self.entries.get(key) {
    Some(entry) => entry
    None => {
      let entry : PartSemEntry = {
        available: self.permits_per_key,
        waiters: @deque.Deque([]),
      }
      self.entries[key] = entry
      entry
    }
  }
}

///|
/// Try acquiring `permits` for `key` immediately without suspending.
/// Returns `true` if acquired, or `false` without retaining an idle key entry.
/// Refuses to barge ahead of parked waiters that can be granted; a parked request for
/// more than `permits_per_key` (which can never be granted) does not block it.
pub fn[K : Eq + Hash] PartitionedSemaphore::try_acquire(
  self : PartitionedSemaphore[K],
  key : K,
  permits : Int32,
) -> Bool {
  if permits <= 0 {
    return true
  }
  match self.entries.get(key) {
    Some(entry) =>
      if !part_entry_has_live_waiters(entry, self.permits_per_key) &&
        entry.available >= permits {
        entry.available = entry.available - permits
        true
      } else {
        false
      }
    None =>
      if self.permits_per_key >= permits {
        let entry : PartSemEntry = {
          available: self.permits_per_key - permits,
          waiters: @deque.Deque([]),
        }
        self.entries[key] = entry
        true
      } else {
        false
      }
  }
}

///|
/// Release `permits` for `key`, waking eligible waiters and evicting `key` from memory
/// if it returns to full capacity with zero waiters.
pub fn[K : Eq + Hash] PartitionedSemaphore::release(
  self : PartitionedSemaphore[K],
  key : K,
  permits : Int32,
) -> Unit {
  if permits <= 0 {
    return
  }
  match self.entries.get(key) {
    Some(entry) => {
      // Saturating: `available + permits` must not wrap negative for huge `permits`.
      entry.available = if permits >= self.permits_per_key - entry.available {
        self.permits_per_key
      } else {
        entry.available + permits
      }
      wake_eligible_part_waiters(entry)
      self.maybe_evict(key)
    }
    None => ()
  }
}

///|
/// Acquire `permits` for `key` (cancellably while waiting).
/// Physically removes cancelled waiters and auto-evicts idle keys in `defer`.
/// A request for more than `permits_per_key` can never be granted and waits until
/// cancelled (Effect `take` returns `never` in that case) without blocking other requests.
#alias(take)
pub async fn[K : Eq + Hash] PartitionedSemaphore::acquire(
  self : PartitionedSemaphore[K],
  key : K,
  permits : Int32,
) -> Bool noraise {
  if permits <= 0 {
    return true
  }
  if self.try_acquire(key, permits) {
    return true
  }
  let entry = self.get_or_create_entry(key)
  let wid = next_part_sem_waiter_id.modify(id => (id, id + 1UL))
  let waiter : PartSemWaiter = {
    id: wid,
    permits,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  entry.waiters.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_part_waiter(entry.waiters, wid)
    wake_eligible_part_waiters(entry)
    self.maybe_evict(key)
  }
  for ;; {
    if entry.available >= permits {
      entry.available = entry.available - permits
      return true
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return false
    }
  }
}

///|
/// Execute `body` while holding `permits` for `key`, guaranteeing permit release and
/// idle key eviction via `defer` on success, failure, defect, or cancellation.
pub async fn[K : Eq + Hash, A, E] PartitionedSemaphore::with_permits(
  self : PartitionedSemaphore[K],
  key : K,
  permits : Int32,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  let got = self.acquire(key, permits)
  if !got {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("partitioned semaphore acquire cancelled"),
    )
  }
  defer self.release(key, permits)
  match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "partitioned semaphore body raised: \{@debug.to_string(err)}",
            location: "PartitionedSemaphore::with_permits",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("partitioned semaphore body cancelled"),
      )
  }
}

///|
/// Execute `body` while holding 1 permit for `key`.
pub async fn[K : Eq + Hash, A, E] PartitionedSemaphore::with_permit(
  self : PartitionedSemaphore[K],
  key : K,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.with_permits(key, 1, body)
}

///|
/// Execute `body` if `permits` are immediately available for `key`; otherwise return
/// `Success(None)` without waiting or retaining an idle key entry.
pub async fn[K : Eq + Hash, A, E] PartitionedSemaphore::with_permits_if_available(
  self : PartitionedSemaphore[K],
  key : K,
  permits : Int32,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A?, E] noraise {
  if !self.try_acquire(key, permits) {
    return @Concurrent.Outcome::Success(None)
  }
  defer self.release(key, permits)
  let out : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "partitioned semaphore body raised: \{@debug.to_string(err)}",
            location: "PartitionedSemaphore::with_permits_if_available",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("partitioned semaphore body cancelled"),
      )
  }
  out.map(v => Some(v))
}
