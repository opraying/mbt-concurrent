/// - **Overlay**: raii-async — Effect-v4 `PersistedQueueStore`: the backing-store contract (offer, claim, settle, cleanup) that a shared, multi-worker store such as the SQL queue table implements.

///|
/// De-duplication mode of an offer with a custom id (Effect `PersistedQueue`
/// `offer({ deduplicate })`).
#derive(Eq, @debug.Debug)
pub(all) enum PersistedQueueDeduplicate {
  /// The id stays reserved until `cleanup` removes the completed or failed element
  /// (the default: the id is an idempotency key).
  UntilRemoved
  /// The id is reserved until the element completes or fails its final attempt; a
  /// later offer enqueues a new element.
  UntilExecuted
}

///|
/// How processing of a claimed element ended: the exit of Effect's take scope, as a
/// `PersistedQueueStore` sees it.
#derive(Eq, @debug.Debug)
pub(all) enum PersistedQueueSettlement {
  /// The handler succeeded: mark the element completed.
  Completed
  /// The handler failed with the given pretty-printed cause: retry the element after
  /// `delay` (or the queue's retry delay) while attempts remain, else mark it failed.
  Failed(String, delay~ : @Concurrent.Duration?)
  /// The element can never be processed (its payload does not decode): mark it failed
  /// now, whatever attempts remain (Effect `isDeadLetterCause`).
  DeadLettered(String)
  /// The handler was interrupted: release the claim without counting the attempt.
  Released
}

///|
/// One element offered to a `PersistedQueueStore` (Effect `PersistedQueueStore.offer`
/// options). `element` is the encoded payload; `delay` is `None` or finite and
/// positive.
#derive(@debug.Debug)
pub(all) struct PersistedQueueOffer {
  name : String
  id : String
  element : String
  is_custom_id : Bool
  delay : @Concurrent.Duration?
  deduplicate : PersistedQueueDeduplicate
}

///|
/// An element claimed from a `PersistedQueueStore`: its id, its 1-based attempt count
/// (the claim counted the attempt) and its encoded payload. Settle it exactly once.
pub struct PersistedQueueClaim {
  id : String
  attempts : Int32
  element : String
  priv settle_fn : async (PersistedQueueSettlement) -> @Concurrent.Outcome[
    Unit,
    StoreError,
  ] noraise
  priv mut settled : Bool
}

///|
/// Build a claim whose `settle` runs `settle` (for `PersistedQueueStore` implementations).
pub fn PersistedQueueClaim::new(
  id~ : String,
  attempts~ : Int32,
  element~ : String,
  settle~ : async (PersistedQueueSettlement) -> @Concurrent.Outcome[
    Unit,
    StoreError,
  ] noraise,
) -> PersistedQueueClaim {
  { id, attempts, element, settle_fn: settle, settled: false, }
}

///|
/// Settle this claim (Effect: the take scope's finalizer). Only the first call reaches
/// the store; later calls succeed without doing anything.
pub async fn PersistedQueueClaim::settle(
  self : PersistedQueueClaim,
  settlement : PersistedQueueSettlement,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  if self.settled {
    return Success(())
  }
  let out = (self.settle_fn)(settlement)
  if out is Success(_) {
    self.settled = true
  }
  out
}

///|
/// Backing store of store-backed `PersistedQueue`s (Effect `PersistedQueueStore`),
/// shared by any number of workers and processes: `offer` stores an element, `poll`
/// claims the next visible element of a named queue without waiting (or returns
/// `None`), and `cleanup` removes completed elements older than a time to live (and
/// failed ones when `failed_time_to_live` is given), returning how many it removed.
///
/// Unlike Effect's store, whose `take` waits, `poll` never blocks: the queue polls
/// again every `poll_interval` and right after a local offer.
pub struct PersistedQueueStore {
  priv offer_fn : async (PersistedQueueOffer) -> @Concurrent.Outcome[
    Unit,
    StoreError,
  ] noraise
  priv poll_fn : async (String, Int32, (Int32) -> @Concurrent.Duration) -> @Concurrent.Outcome[
    PersistedQueueClaim?,
    StoreError,
  ] noraise
  priv cleanup_fn : async (@Concurrent.Duration?, @Concurrent.Duration?) -> @Concurrent.Outcome[
    Int32,
    StoreError,
  ] noraise
  priv poll_interval : @Concurrent.Duration
}

///|
/// Build a `PersistedQueueStore` from its operations. `poll(name, max_attempts,
/// retry_delay)` claims the next visible element of queue `name` with fewer than
/// `max_attempts` attempts; its claim's settlement uses `retry_delay(attempts)` for a
/// retry without an explicit delay. `poll_interval` (default 1 second) is how long a
/// waiting taker sleeps between polls.
pub fn PersistedQueueStore::new(
  offer~ : async (PersistedQueueOffer) -> @Concurrent.Outcome[Unit, StoreError] noraise,
  poll~ : async (String, Int32, (Int32) -> @Concurrent.Duration) -> @Concurrent.Outcome[
    PersistedQueueClaim?,
    StoreError,
  ] noraise,
  cleanup~ : async (@Concurrent.Duration?, @Concurrent.Duration?) -> @Concurrent.Outcome[
    Int32,
    StoreError,
  ] noraise,
  poll_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(1L),
) -> PersistedQueueStore {
  { offer_fn: offer, poll_fn: poll, cleanup_fn: cleanup, poll_interval, }
}

///|
/// Store one element (Effect `PersistedQueueStore.offer`).
pub async fn PersistedQueueStore::offer(
  self : PersistedQueueStore,
  offer : PersistedQueueOffer,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  (self.offer_fn)(offer)
}

///|
/// Claim the next visible element of queue `name` without waiting (see
/// `PersistedQueueStore::new`).
pub async fn PersistedQueueStore::poll(
  self : PersistedQueueStore,
  name : String,
  max_attempts~ : Int32,
  retry_delay~ : (Int32) -> @Concurrent.Duration = persisted_queue_default_retry_delay,
) -> @Concurrent.Outcome[PersistedQueueClaim?, StoreError] noraise {
  (self.poll_fn)(name, max_attempts, retry_delay)
}

///|
/// Remove completed elements older than `time_to_live` (when given) and failed ones
/// older than `failed_time_to_live` (when given); returns how many were removed
/// (Effect `PersistedQueueStore.cleanup`).
pub async fn PersistedQueueStore::cleanup(
  self : PersistedQueueStore,
  time_to_live? : @Concurrent.Duration,
  failed_time_to_live? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  (self.cleanup_fn)(time_to_live, failed_time_to_live)
}

///|
/// How long a waiting taker sleeps between polls.
pub fn PersistedQueueStore::poll_interval(
  self : PersistedQueueStore,
) -> @Concurrent.Duration {
  self.poll_interval
}

///|
/// Effect's default retry delay for a failed element with `attempts` attempts so far:
/// `min(exponential(1 second), spaced(5 minutes))`, that is 1s, 2s, 4s, ... capped at
/// 5 minutes.
pub fn persisted_queue_default_retry_delay(
  attempts : Int32,
) -> @Concurrent.Duration {
  let mut secs = 1L
  let mut i = 1
  while i < attempts && secs < 300L {
    secs = secs * 2L
    i = i + 1
  }
  @Concurrent.Duration::seconds(if secs > 300L { 300L } else { secs })
}

///|
/// State of a `PersistedQueue` opened on a `PersistedQueueStore`.
priv struct RemotePersistedQueue {
  store : PersistedQueueStore
  name : String
  retry_delay : (Int32) -> @Concurrent.Duration
  claims : Map[String, PersistedQueueClaim]
  next_id : () -> String
}

///|
fn persisted_queue_id_generator() -> () -> String {
  match @Crypto.SecureRandom::system() {
    Success(r) => () => r.uuid_v4()
    _ => {
      let r = @Concurrent.Random::make()
      () => r.uuid_v4()
    }
  }
}

///|
fn[A, E] pq_forward_failure(
  out : @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[Unit, E] {
  match out {
    Success(_) => Success(())
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
/// Open a named `PersistedQueue[A]` on a shared `PersistedQueueStore` (what
/// `PersistedQueueFactory::open` does for a factory built with
/// `PersistedQueue::make_factory_from_store`).
///
/// The queue is a handle on the store: `offer`, `take`, `take_receipt`, `try_take`,
/// `drain_batch`, `ack`, `nack` and `cleanup` go to the store, and other workers on the
/// same store share its elements. Ids that `offer` generates are random UUIDs. A failed
/// handler retries after `retry_delay(attempts)` (default
/// `persisted_queue_default_retry_delay`) until `max_attempts`; an interrupted handler
/// releases its claim without counting the attempt; a payload that does not decode is
/// marked failed at once. `peek`, `dead_letters` and `clear` fail with `BackendError`
/// (the store has no such query), `requeue_unacked` returns 0 (the store recovers
/// expired claims itself), and the counters only see the claims this handle holds.
pub fn[A] PersistedQueue::from_store(
  store : PersistedQueueStore,
  name~ : String,
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, String],
  max_attempts~ : Int32 = 3,
  retry_delay~ : (Int32) -> @Concurrent.Duration = persisted_queue_default_retry_delay,
  clock~ : @Concurrent.Clock? = None,
  async_clock? : @Async.AsyncClock,
) -> PersistedQueue[A] {
  {
    store: KeyValueStore::memory(),
    encode,
    decode,
    max_attempts: if max_attempts < 1 {
      1
    } else {
      max_attempts
    },
    visibility_timeout_ms: 0L,
    clock,
    async_clock,
    next_seq: 1L,
    pending_ids: @deque.Deque([]),
    pending_entries: Map([]),
    inflight_entries: Map([]),
    active_handlers: Map([]),
    dead_letter_entries: Map([]),
    completed_entries: Map([]),
    takers: @deque.Deque([]),
    closed: false,
    remote: Some({
      store,
      name,
      retry_delay,
      claims: Map([]),
      next_id: persisted_queue_id_generator(),
    }),
  }
}

///|
async fn[A] remote_offer(
  queue : PersistedQueue[A],
  remote : RemotePersistedQueue,
  item : A,
  id : String?,
  delay : @Concurrent.Duration?,
  deduplicate : PersistedQueueDeduplicate,
) -> @Concurrent.Outcome[String, StoreError] noraise {
  if queue.closed {
    return Failure(StoreError::Closed)
  }
  let msg_id = match id {
    Some(custom) => custom
    None => (remote.next_id)()
  }
  let delay = match delay {
    Some(d) =>
      match duration_to_ms_opt(d) {
        // An infinite delay stores nothing (Effect: no element, no dedupe record).
        None => return Success(msg_id)
        Some(ms) => if ms > 0L { Some(d) } else { None }
      }
    None => None
  }
  let element = (queue.encode)(item)
  match
    remote.store.offer({
      name: remote.name,
      id: msg_id,
      element,
      is_custom_id: id is Some(_),
      delay,
      deduplicate,
    }) {
    Success(_) => {
      queue.wake_remote_takers()
      Success(msg_id)
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
fn[A] PersistedQueue::wake_remote_takers(self : PersistedQueue[A]) -> Unit {
  self.takers.each(w => if !w.cancelled { w.cond.signal() })
}

///|
async fn[A] remote_try_take(
  queue : PersistedQueue[A],
  remote : RemotePersistedQueue,
) -> @Concurrent.Outcome[QueueReceipt[A]?, StoreError] noraise {
  for ;; {
    let claim = match
      remote.store.poll(
        remote.name,
        max_attempts=queue.max_attempts,
        retry_delay=remote.retry_delay,
      ) {
      Success(Some(c)) => c
      Success(None) => return Success(None)
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
    match (queue.decode)(claim.element) {
      Ok(payload) => {
        remote.claims[claim.id] = claim
        return Success(
          Some({ id: claim.id, payload, attempts: claim.attempts, }),
        )
      }
      Err(msg) =>
        // A payload that never decodes is dead-lettered and the next element taken.
        match
          (@async.protect_from_cancel(() => {
            claim.settle(DeadLettered("Error: " + msg))
          }) catch {
            _ => Success(())
          }) {
          Success(_) => continue
          other => return pq_forward_failure(other).map(_ => None)
        }
    }
  }
}

///|
async fn remote_settle(
  remote : RemotePersistedQueue,
  id : String,
  settlement : PersistedQueueSettlement,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  guard remote.claims.get(id) is Some(claim) else { return Success(false) }
  let out = @async.protect_from_cancel(() => claim.settle(settlement)) catch {
    _ =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("PersistedQueue remote_settle cancelled"),
      )
  }
  match out {
    Success(_) => {
      ignore(remote.claims.remove(id))
      Success(true)
    }
    other => pq_forward_failure(other).map(_ => true)
  }
}

///|
async fn[A, B, E] remote_finish_take(
  remote : RemotePersistedQueue,
  receipt : QueueReceipt[A],
  res : @Concurrent.Outcome[B, E],
  on_store_error : (StoreError) -> E,
) -> @Concurrent.Outcome[B?, E] noraise {
  let settlement : PersistedQueueSettlement = match res {
    Success(_) => Completed
    Failure(_) | FailureWithCleanup(_, _) =>
      Failed("Error: PersistedQueue::take handler failed", delay=None)
    Defect(d) =>
      if d.location == "PersistedQueue::dead_letter" ||
        d.message.has_prefix("PersistedQueue::DeadLetter") {
        DeadLettered("Error: " + d.message)
      } else {
        Failed("Error: " + d.message, delay=None)
      }
    Interrupted(_) | InterruptedWithCleanup(_, _) => Released
  }
  let settled = remote_settle(remote, receipt.id, settlement)
  match res {
    Success(v) =>
      match settled {
        Success(_) => Success(Some(v))
        Failure(e) => Failure(on_store_error(e))
        FailureWithCleanup(e, cs) => FailureWithCleanup(on_store_error(e), cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
fn[A] remote_unsupported(what : String) -> @Concurrent.Outcome[A, StoreError] {
  Failure(
    StoreError::BackendError(
      "PersistedQueue::\{what} is not supported on a PersistedQueueStore-backed queue",
    ),
  )
}

///|
/// Build a `PersistedQueueFactory` whose queues share `store` (Effect
/// `PersistedQueue.makeFactory` over a `PersistedQueueStore`, as the SQL store does).
/// See `PersistedQueue::from_store`.
pub fn PersistedQueue::make_factory_from_store(
  store : PersistedQueueStore,
) -> PersistedQueueFactory {
  { store: KeyValueStore::memory(), queue_store: Some(store), }
}
