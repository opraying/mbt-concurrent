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
/// A waiter parked in one partition of a PartitionedSemaphore.
priv struct PartSemWaiter {
  /// Permits still missing before this waiter can be resumed (Effect's partial grants).
  mut missing : Int32
  /// Permits originally requested, returned on cancellation together with the
  /// portion already granted (requested - missing).
  cond : @cond_var.Cond
  mut granted : Bool
}

///|
/// One partition: the waiters queued under a single key, in arrival order.
priv struct PartSemPartition[K] {
  key : K
  waiters : @deque.Deque[PartSemWaiter]
}

///|
/// Effect v4 PartitionedSemaphore: a semaphore over one shared permit pool whose
/// waiters are grouped by partition key. Released permits are handed out by
/// rotating across partitions (one waiter per partition per step), so a busy key
/// cannot monopolize the pool; a waiter may be granted its permits partially and
/// resumes once its full request has been collected.
pub struct PartitionedSemaphore[K] {
  priv capacity_ : Int32
  priv mut total : Int32
  priv mut waiting : Int32
  priv partitions : Array[PartSemPartition[K]]
  /// Round-robin cursor: index of the partition to serve next.
  priv mut cursor : Int32
  /// Waiter that received a partial grant and is served first on the next release.
  priv mut partial : PartSemWaiter?
  priv mut releasing : Bool
  priv mut pending : Int32
}

///|
/// Create a new PartitionedSemaphore[K] with a shared pool of permits permits
/// (clamped to >= 0).
#alias(make)
pub fn[K] PartitionedSemaphore::new(permits : Int32) -> PartitionedSemaphore[K] {
  let p = if permits < 0 { 0 } else { permits }
  {
    capacity_: p,
    total: p,
    waiting: 0,
    partitions: [],
    cursor: 0,
    partial: None,
    releasing: false,
    pending: 0,
  }
}

///|
/// Return the number of permits currently available in the shared pool. The
/// key is accepted for source compatibility and ignored, as Effect's
/// available reports the shared pool.
#alias(available)
pub fn[K] PartitionedSemaphore::available_permits(
  self : PartitionedSemaphore[K],
  _key : K,
) -> Int32 {
  self.total
}

///|
/// Return the number of partitions (keys) that currently have parked waiters.
pub fn[K] PartitionedSemaphore::active_keys(
  self : PartitionedSemaphore[K],
) -> Int32 {
  self.partitions.length()
}

///|
fn[K] PartitionedSemaphore::release_unsafe(
  self : PartitionedSemaphore[K],
  permits : Int32,
) -> Int32 {
  if permits > 0 {
    self.pending = self.pending + permits
  }
  // Synchronous waiter wake-ups may release again; the active loop allocates.
  if !self.releasing {
    self.releasing = true
    while self.pending > 0 && self.waiting > 0 {
      let waiter = match self.partial {
        Some(w) => w
        None => {
          if self.partitions.is_empty() {
            break
          }
          if self.cursor >= self.partitions.length() {
            self.cursor = 0
          }
          let part = self.partitions[self.cursor]
          self.cursor = self.cursor + 1
          match part.waiters.front() {
            Some(w) => w
            None => continue
          }
        }
      }
      let granted = if waiter.missing < self.pending {
        waiter.missing
      } else {
        self.pending
      }
      waiter.missing = waiter.missing - granted
      self.waiting = self.waiting - granted
      self.pending = self.pending - granted
      if waiter.missing == 0 {
        self.partial = None
        waiter.granted = true
        self.remove_waiter(waiter)
        waiter.cond.signal()
      } else {
        self.partial = Some(waiter)
      }
    }
    self.releasing = false
  }
  if self.waiting == 0 {
    // Saturating: a huge release must not overflow the pool count.
    self.total = if self.pending >= self.capacity_ - self.total {
      self.capacity_
    } else {
      self.total + self.pending
    }
    self.pending = 0
  }
  self.total
}

///|
fn[K : Eq] PartitionedSemaphore::partition_index(
  self : PartitionedSemaphore[K],
  key : K,
) -> Int32 {
  for i, part in self.partitions {
    if part.key == key {
      return i
    }
  }
  -1
}

///|
/// Remove waiter from its partition, dropping the partition when it empties.
fn[K] PartitionedSemaphore::remove_waiter(
  self : PartitionedSemaphore[K],
  waiter : PartSemWaiter,
) -> Unit {
  if self.partial is Some(p) && physical_equal(p, waiter) {
    self.partial = None
  }
  for i, part in self.partitions {
    for j in 0..<part.waiters.length() {
      if physical_equal(part.waiters[j], waiter) {
        ignore(part.waiters.remove(j))
        if part.waiters.is_empty() {
          ignore(self.partitions.remove(i))
          if self.cursor > i {
            self.cursor = self.cursor - 1
          }
        }
        return
      }
    }
  }
}

///|
/// Try acquiring permits from the shared pool immediately without suspending
/// (ours-only helper; Effect exposes no non-blocking take). The key is ignored.
pub fn[K] PartitionedSemaphore::try_acquire(
  self : PartitionedSemaphore[K],
  _key : K,
  permits : Int32,
) -> Bool {
  if permits <= 0 {
    return true
  }
  if self.capacity_ < permits || self.total < permits {
    return false
  }
  self.total = self.total - permits
  true
}

///|
/// Release permits back to the shared pool, waking eligible waiters in
/// round-robin partition order. The key is accepted for source compatibility and
/// ignored, as Effect's release takes only the permit count.
pub fn[K] PartitionedSemaphore::release(
  self : PartitionedSemaphore[K],
  _key : K,
  permits : Int32,
) -> Unit {
  ignore(self.release_unsafe(permits))
}

///|
/// Release permits back to the shared pool (Effect PartitionedSemaphore.release)
/// and return the number of permits available afterwards.
pub fn[K] PartitionedSemaphore::release_permits(
  self : PartitionedSemaphore[K],
  permits : Int32,
) -> Int32 {
  self.release_unsafe(permits)
}

///|
/// Acquire permits for partition key (cancellably while waiting).
/// Returns true once granted. A cancelled waiter leaves the queue and returns the
/// permits it had already collected. A request for more than the capacity can
/// never be granted and waits until cancelled (Effect take is never).
#alias(take)
pub async fn[K : Eq] PartitionedSemaphore::acquire(
  self : PartitionedSemaphore[K],
  key : K,
  permits : Int32,
) -> Bool noraise {
  if permits <= 0 {
    return true
  }
  if self.capacity_ < permits {
    let never : @cond_var.Cond = @cond_var.Cond()
    ignore(@async.handle_cancellation(() => never.wait()) catch { _ => None })
    return false
  }
  if self.total >= permits {
    self.total = self.total - permits
    return true
  }
  let needed = permits - self.total
  if self.total > 0 {
    self.total = 0
  }
  self.waiting = self.waiting + needed
  let waiter : PartSemWaiter = {
    missing: needed,
    cond: @cond_var.Cond(),
    granted: false,
  }
  let idx = self.partition_index(key)
  if idx < 0 {
    self.partitions.push({ key, waiters: @deque.Deque([waiter]), })
  } else {
    self.partitions[idx].waiters.push_back(waiter)
  }
  while !waiter.granted {
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      break
    }
  }
  if waiter.granted {
    return true
  }
  if waiter.granted {
    // Granted concurrently with the cancellation: give the permits back.
    ignore(self.release_unsafe(permits))
    return false
  }
  self.remove_waiter(waiter)
  self.waiting = self.waiting - waiter.missing
  ignore(self.release_unsafe(permits - waiter.missing))
  false
}

///|
/// Execute body while holding permits for partition key, releasing them
/// on success, failure, defect, or cancellation.
pub async fn[K : Eq, A, E] PartitionedSemaphore::with_permits(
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
  defer ignore(self.release_unsafe(permits))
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
/// Execute body while holding 1 permit for partition key.
pub async fn[K : Eq, A, E] PartitionedSemaphore::with_permit(
  self : PartitionedSemaphore[K],
  key : K,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.with_permits(key, 1, body)
}

///|
/// Execute body if permits are immediately available in the shared pool;
/// otherwise return Success(None) without waiting. The key is ignored, as
/// Effect's withPermitsIfAvailable takes only the permit count.
pub async fn[K, A, E] PartitionedSemaphore::with_permits_if_available(
  self : PartitionedSemaphore[K],
  key : K,
  permits : Int32,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A?, E] noraise {
  if !self.try_acquire(key, permits) {
    return @Concurrent.Outcome::Success(None)
  }
  defer ignore(self.release_unsafe(permits))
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
