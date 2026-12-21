/// - **Overlay**: raii-async — Effect-v4-named additions for `Ref`, `SubscriptionRef`, `Queue`, `PubSub`, `ScopedCache` and `PartitionedSemaphore`.

// =============================================================================
// Ref
// =============================================================================

///|
/// Store `value` and return it.
pub fn[A] Ref::set_and_get(self : Ref[A], value : A) -> A {
  self.value = value
  value
}

///|
/// Store `f(current)` when it returns `Some(next)`; leave the value untouched on `None`.
pub fn[A] Ref::update_some(self : Ref[A], f : (A) -> A? raise?) -> Unit raise? {
  if f(self.value) is Some(next) {
    self.value = next
  }
}

///|
/// Like `update_some`, returning the value held before the (possible) update.
pub fn[A] Ref::get_and_update_some(
  self : Ref[A],
  f : (A) -> A? raise?,
) -> A raise? {
  let prev = self.value
  if f(prev) is Some(next) {
    self.value = next
  }
  prev
}

///|
/// Like `update_some`, returning the value held after the (possible) update.
pub fn[A] Ref::update_some_and_get(
  self : Ref[A],
  f : (A) -> A? raise?,
) -> A raise? {
  if f(self.value) is Some(next) {
    self.value = next
  }
  self.value
}

///|
/// Compute `(result, maybe_next)` from the current value; store `next` only when it is
/// `Some`, and return `result` either way.
pub fn[A, B] Ref::modify_some(
  self : Ref[A],
  f : (A) -> (B, A?) raise?,
) -> B raise? {
  let (ret, next) = f(self.value)
  if next is Some(value) {
    self.value = value
  }
  ret
}

// =============================================================================
// SubscriptionRef (pure update functions; serialized with the async variants)
// =============================================================================

///|
/// Serialized read-modify-write with a pure function: waits for the internal lock
/// (cancellable), stores and broadcasts `next` only when `f` returns `Some(next)`, and
/// returns the computed result. Cancellation while waiting for the lock propagates and
/// leaves the value untouched.
pub async fn[A, B] SubscriptionRef::modify_some(
  self : SubscriptionRef[A],
  f : (A) -> (B, A?),
) -> B {
  self.mutex.acquire()
  defer self.mutex.release()
  let (ret, next) = f(self.value)
  if next is Some(value) {
    self.value = value
    ignore(self.pubsub.try_publish(value))
  }
  ret
}

///|
/// Serialized read-modify-write: store and broadcast `next` from `f(current) = (result, next)`
/// and return `result`.
pub async fn[A, B] SubscriptionRef::modify(
  self : SubscriptionRef[A],
  f : (A) -> (B, A),
) -> B {
  self.modify_some(cur => {
    let (ret, next) = f(cur)
    (ret, Some(next))
  })
}

///|
/// Store and broadcast `f(current)`.
pub async fn[A] SubscriptionRef::update(
  self : SubscriptionRef[A],
  f : (A) -> A,
) -> Unit {
  self.modify_some(cur => ((), Some(f(cur))))
}

///|
/// Store and broadcast `f(current)`, returning the new value.
pub async fn[A] SubscriptionRef::update_and_get(
  self : SubscriptionRef[A],
  f : (A) -> A,
) -> A {
  self.modify_some(cur => {
    let next = f(cur)
    (next, Some(next))
  })
}

///|
/// Store and broadcast `f(current)`, returning the previous value.
pub async fn[A] SubscriptionRef::get_and_update(
  self : SubscriptionRef[A],
  f : (A) -> A,
) -> A {
  self.modify_some(cur => (cur, Some(f(cur))))
}

///|
/// Store and broadcast `value`, returning the previous value.
pub async fn[A] SubscriptionRef::get_and_set(
  self : SubscriptionRef[A],
  value : A,
) -> A {
  self.modify_some(cur => (cur, Some(value)))
}

///|
/// Store and broadcast `value`, returning it.
pub async fn[A] SubscriptionRef::set_and_get(
  self : SubscriptionRef[A],
  value : A,
) -> A {
  self.modify_some(_cur => (value, Some(value)))
}

///|
/// Store and broadcast `next` when `f(current)` returns `Some(next)`; a `None` leaves the
/// value untouched and publishes nothing.
pub async fn[A] SubscriptionRef::update_some(
  self : SubscriptionRef[A],
  f : (A) -> A?,
) -> Unit {
  self.modify_some(cur => ((), f(cur)))
}

///|
/// Like `update_some`, returning the value held before the (possible) update.
pub async fn[A] SubscriptionRef::get_and_update_some(
  self : SubscriptionRef[A],
  f : (A) -> A?,
) -> A {
  self.modify_some(cur => (cur, f(cur)))
}

///|
/// Like `update_some`, returning the value held after the (possible) update.
pub async fn[A] SubscriptionRef::update_some_and_get(
  self : SubscriptionRef[A],
  f : (A) -> A?,
) -> A {
  self.modify_some(cur => {
    match f(cur) {
      Some(next) => (next, Some(next))
      None => (cur, None)
    }
  })
}

///|
/// Serialized async conditional update: `f(current)` runs under the internal lock; a
/// `Success(Some(next))` is stored and broadcast, a `Success(None)` changes nothing.
/// Failures, interruptions and defects of `f` are returned without touching the value.
pub async fn[A, E] SubscriptionRef::update_some_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[A?, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.modify_some_async(cur => f(cur).map(next => ((), next)))
}

///|
/// Like `update_some_async`, returning the value held before the (possible) update.
pub async fn[A, E] SubscriptionRef::get_and_update_some_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[A?, E],
) -> @Concurrent.Outcome[A, E] noraise {
  let seen : Array[A] = []
  let out = self.modify_some_async(cur => {
    seen.push(cur)
    f(cur).map(next => ((), next))
  })
  out.map(_unit => seen[0])
}

///|
/// Like `update_some_async`, returning the value held after the (possible) update.
pub async fn[A, E] SubscriptionRef::update_some_and_get_async(
  self : SubscriptionRef[A],
  f : async (A) -> @Concurrent.Outcome[A?, E],
) -> @Concurrent.Outcome[A, E] noraise {
  let result : Array[A] = []
  let out = self.modify_some_async(cur => {
    f(cur).map(next => {
      result.push(next.unwrap_or(cur))
      ((), next)
    })
  })
  out.map(_unit => result[0])
}

// =============================================================================
// Queue
// =============================================================================

///|
/// Create a queue from options, as Effect's `Queue.make`: without `capacity` the queue is
/// unbounded; with a capacity, `strategy` selects back-pressure (`Bounded`, the default),
/// `Dropping` or `Sliding`.
pub fn[A, E] Queue::make(
  capacity? : Int32,
  strategy~ : QueueStrategy = Bounded,
) -> Queue[A, E] {
  match (capacity, strategy) {
    (None, _) | (_, Unbounded) => Queue::unbounded()
    (Some(c), Bounded) => Queue::bounded(c)
    (Some(c), Dropping) => Queue::dropping(c)
    (Some(c), Sliding) => Queue::sliding(c)
  }
}

///|
/// Gracefully complete the queue with an interruption: buffered items still drain, after
/// which takers observe `Failed(cause)` holding `Interrupt(reason)`. Returns `false` when
/// the queue was already completed.
pub fn[A, E] Queue::interrupt(
  self : Queue[A, E],
  reason~ : @Concurrent.CancelReason = UserRequested("queue interrupted"),
) -> Bool {
  self.fail_cause(@Concurrent.Cause::interrupt(reason))
}

///|
/// Gracefully complete the queue with an interruption (see `Queue::interrupt`).
pub fn[A, E] Enqueue::interrupt(
  self : Enqueue[A, E],
  reason~ : @Concurrent.CancelReason = UserRequested("queue interrupted"),
) -> Bool {
  self.fail_cause(@Concurrent.Cause::interrupt(reason))
}

///|
async fn[A, E] collect_with(
  take : async () -> QueueItem[A, E] noraise,
) -> QueueItem[Array[A], E] noraise {
  let out : Array[A] = []
  for ;; {
    match take() {
      Value(item) => out.push(item)
      Done => return Value(out)
      Failed(cause) => return Failed(cause)
      Interrupted(reason) => return Interrupted(reason)
    }
  }
}

///|
/// Take every message until the queue completes: `Value(items)` once it is ended and
/// drained, `Failed(cause)` if it was failed, or `Interrupted(reason)` when the queue is
/// shut down or the caller is cancelled (items taken so far are then discarded).
pub async fn[A, E] Queue::collect(
  self : Queue[A, E],
) -> QueueItem[Array[A], E] noraise {
  collect_with(() => self.take())
}

///|
/// Take every message until the queue completes (see `Queue::collect`).
pub async fn[A, E] Dequeue::collect(
  self : Dequeue[A, E],
) -> QueueItem[Array[A], E] noraise {
  collect_with(() => self.take())
}

///|
/// Run `body` and signal its outcome into the queue: success ends the queue gracefully,
/// a failure, defect or interruption (including cancellation of the caller) fails it with
/// the corresponding cause. Returns `true` when this call completed the queue.
pub async fn[A, B, E] Queue::into(
  self : Queue[A, E],
  body : async () -> @Concurrent.Outcome[B, E],
) -> Bool noraise {
  let outcome : @Concurrent.Outcome[B, E] = match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "Queue::into body raised: \{@debug.to_string(err)}",
            location: "Queue::into",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(UserRequested("Queue::into cancelled"))
  }
  match outcome {
    Success(_) => self.end()
    other => self.fail_cause(other.to_cause())
  }
}

// =============================================================================
// PubSub
// =============================================================================

///|
/// Per-subscriber buffer capacity, or `None` for an unbounded hub.
pub fn[A] BackpressurePubSub::capacity(self : BackpressurePubSub[A]) -> Int32? {
  if self.strategy is Unbounded {
    None
  } else {
    Some(self.capacity)
  }
}

///|
/// Number of live messages waiting in the fullest subscriber buffer (`0` without
/// subscribers). This hub keeps one buffer per subscriber, so this is the slowest
/// subscriber's lag; replayed messages are not counted.
pub fn[A] BackpressurePubSub::size(self : BackpressurePubSub[A]) -> Int32 {
  let mut max = 0
  self.subscribers.each((_id, sub) => {
    if sub.buffer.length() > max {
      max = sub.buffer.length()
    }
  })
  max
}

///|
/// Return `true` when no subscriber has a live message pending.
pub fn[A] BackpressurePubSub::is_empty(self : BackpressurePubSub[A]) -> Bool {
  self.size() == 0
}

///|
/// Return `true` when some subscriber buffer has reached the hub capacity
/// (always `false` for unbounded hubs).
pub fn[A] BackpressurePubSub::is_full(self : BackpressurePubSub[A]) -> Bool {
  !(self.strategy is Unbounded) && self.size() >= self.capacity
}

// =============================================================================
// ScopedCache / PartitionedSemaphore
// =============================================================================

///|
/// Return all non-expired successfully cached `(key, value)` pairs (MRU-to-LRU order).
pub fn[K : Eq + Hash, V, E] ScopedCache::entries(
  self : ScopedCache[K, V, E],
) -> Array[(K, V)] {
  let out : Array[(K, V)] = []
  if self.closed {
    return out
  }
  let now = self.now_ms()
  let expired : Array[Int32] = []
  let mut cur = self.head
  while cur >= 0 {
    match self.slots[cur] {
      Some(node) => {
        let next = node.next
        match node.state {
          Pending(_) => ()
          Ready(exit) =>
            if self.is_expired(node.expires_at, now) {
              expired.push(cur)
            } else if exit is ExitSuccess(v) {
              out.push((node.key, v))
            }
        }
        cur = next
      }
      None => break
    }
  }
  for i = expired.length() - 1; i >= 0; i = i - 1 {
    if self.remove_slot(expired[i]) is Some(handle) {
      handle.release_requested = true
      self.pending_close.push(handle)
    }
  }
  out
}

///|
/// Return all non-expired successfully cached values (MRU-to-LRU order).
pub fn[K : Eq + Hash, V, E] ScopedCache::values(
  self : ScopedCache[K, V, E],
) -> Array[V] {
  self.entries().map(entry => entry.1)
}

///|
/// Number of permits each key can hold at once.
pub fn[K] PartitionedSemaphore::capacity(
  self : PartitionedSemaphore[K],
) -> Int32 {
  self.capacity_
}
