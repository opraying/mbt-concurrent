///|
/// Delivery receipt returned when dequeuing an item from `PersistedQueue[A]`.
#derive(Eq, @debug.Debug)
pub(all) struct QueueReceipt[A] {
  id : String
  payload : A
  attempts : Int32
}

///|
pub impl[A : @debug.Debug] Show for QueueReceipt[A] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend QueueReceipt with Show::{output}

///|
priv struct StoredQueueEntry {
  attempts : Int32
  encoded : String
}

///|
priv struct PersistedQueueWaiter {
  id : UInt64
  cond : @async.Cond
  mut cancelled : Bool
}

///|
let next_pqueue_waiter_counter : Ref[UInt64] = Ref(1UL)

///|
fn next_pqueue_waiter_id() -> UInt64 {
  let id = next_pqueue_waiter_counter.val
  next_pqueue_waiter_counter.val = id + 1UL
  id
}

///|
const PENDING_PREFIX : String = "pending/"

///|
const INFLIGHT_PREFIX : String = "inflight/"

///|
const DEAD_LETTER_PREFIX : String = "dead_letter/"

///|
const META_SEQ_KEY : String = "meta/seq"

///|
fn format_seq_id(seq : Int64) -> String {
  let s = seq.to_string()
  let pad = 20 - s.length()
  if pad <= 0 {
    return s
  }
  let buf = StringBuilder(capacity=20)
  for _ in 0..<pad {
    buf.write_char('0')
  }
  buf.write_string(s)
  buf.to_string()
}

///|
fn parse_seq_id(id : StringView) -> Int64? {
  parse_int64_view(id)
}

///|
fn encode_queue_entry(attempts : Int32, encoded : String) -> String {
  "\{attempts}|\{encoded}"
}

///|
fn decode_queue_entry(raw : String) -> StoredQueueEntry? {
  let len = raw.length()
  let mut sep = -1
  let mut i = 0
  while i < len {
    if raw.code_unit_at(i) == '|' {
      sep = i
      break
    }
    i = i + 1
  }
  if sep <= 0 {
    return None
  }
  let attempts_view = raw[0:sep]
  let payload_view = raw[sep + 1:len]
  match parse_int64_view(attempts_view) {
    Some(n) => Some({ attempts: n.to_int(), encoded: payload_view.to_owned(), })
    None => None
  }
}

///|
fn remove_pqueue_waiter(
  waiters : @deque.Deque[PersistedQueueWaiter],
  target_id : UInt64,
) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  let kept : Array[PersistedQueueWaiter] = []
  while waiters.pop_front() is Some(w) {
    if w.id != target_id && !w.cancelled {
      kept.push(w)
    }
  }
  for w in kept {
    waiters.push_back(w)
  }
}

///|
/// Durable, crash-recoverable asynchronous queue persisted in a `KeyValueStore`
/// with pending, in-flight, and dead-letter states, plus cancellable consumer wakeups.
pub struct PersistedQueue[A] {
  priv store : KeyValueStore
  priv encode : (A) -> String
  priv decode : (String) -> Result[A, String]
  priv max_attempts : Int32
  priv mut next_seq : Int64
  priv pending_ids : @deque.Deque[String]
  priv pending_entries : Map[String, StoredQueueEntry]
  priv inflight_entries : Map[String, StoredQueueEntry]
  priv dead_letter_entries : Map[String, StoredQueueEntry]
  priv takers : @deque.Deque[PersistedQueueWaiter]
  priv mut closed : Bool
}

///|
fn[A] PersistedQueue::wake_takers(self : PersistedQueue[A]) -> Unit {
  while self.takers.front() is Some(w) && w.cancelled {
    ignore(self.takers.pop_front())
  }
  if self.closed {
    self.takers.each(w => if !w.cancelled { w.cond.signal() })
    return
  }
  let avail = self.pending_ids.length()
  if avail <= 0 {
    return
  }
  let mut woke = 0
  self.takers.each(w => {
    if !w.cancelled && woke < avail {
      w.cond.signal()
      woke = woke + 1
    }
  })
}

///|
/// Open (or recover) a durable `PersistedQueue[A]` backed by `store` under `prefix`.
/// Automatically recovers any existing pending, in-flight, and dead-letter records
/// persisted in `store`.
#alias(make)
pub async fn[A] PersistedQueue::open(
  store~ : KeyValueStore,
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, String],
  prefix~ : String = "queue:",
  max_attempts~ : Int32 = 3,
) -> @Concurrent.Outcome[PersistedQueue[A], StoreError] noraise {
  let max_att = if max_attempts < 1 { 1 } else { max_attempts }
  let normalized = normalize_key_prefix(prefix)
  let scoped = store.prefix_view(normalized)
  let keys = match scoped.keys() {
    Success(ks) => ks
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  keys.sort()
  let pending_ids : @deque.Deque[String] = @deque.Deque([])
  let pending_entries : Map[String, StoredQueueEntry] = Map([])
  let inflight_entries : Map[String, StoredQueueEntry] = Map([])
  let dead_letter_entries : Map[String, StoredQueueEntry] = Map([])
  let mut max_seq = 0L
  for k in keys {
    if k == META_SEQ_KEY {
      match scoped.get(k) {
        Success(Some(raw_seq)) =>
          if parse_int64_view(raw_seq) is Some(s) && s > max_seq {
            max_seq = s
          }
        Success(None) => ()
        Failure(e) => return Failure(e)
        FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
        Defect(d) => return Defect(d)
      }
    } else if k.strip_prefix(DEAD_LETTER_PREFIX) is Some(id_view) {
      let id = id_view.to_owned()
      if parse_seq_id(id_view) is Some(s) && s > max_seq {
        max_seq = s
      }
      match scoped.get(k) {
        Success(Some(raw)) =>
          match decode_queue_entry(raw) {
            Some(entry) => dead_letter_entries[id] = entry
            None =>
              return Failure(
                StoreError::CodecError("corrupt dead-letter entry for '\{id}'"),
              )
          }
        Success(None) => ()
        Failure(e) => return Failure(e)
        FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
        Defect(d) => return Defect(d)
      }
    } else if k.strip_prefix(INFLIGHT_PREFIX) is Some(id_view) {
      let id = id_view.to_owned()
      if parse_seq_id(id_view) is Some(s) && s > max_seq {
        max_seq = s
      }
      if !dead_letter_entries.contains(id) {
        match scoped.get(k) {
          Success(Some(raw)) =>
            match decode_queue_entry(raw) {
              Some(entry) => inflight_entries[id] = entry
              None =>
                return Failure(
                  StoreError::CodecError("corrupt inflight entry for '\{id}'"),
                )
            }
          Success(None) => ()
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cfs) =>
            return InterruptedWithCleanup(r, cfs)
          Defect(d) => return Defect(d)
        }
      }
    } else if k.strip_prefix(PENDING_PREFIX) is Some(id_view) {
      let id = id_view.to_owned()
      if parse_seq_id(id_view) is Some(s) && s > max_seq {
        max_seq = s
      }
      if !dead_letter_entries.contains(id) && !inflight_entries.contains(id) {
        match scoped.get(k) {
          Success(Some(raw)) =>
            match decode_queue_entry(raw) {
              Some(entry) => {
                pending_entries[id] = entry
                pending_ids.push_back(id)
              }
              None =>
                return Failure(
                  StoreError::CodecError("corrupt pending entry for '\{id}'"),
                )
            }
          Success(None) => ()
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cfs) =>
            return InterruptedWithCleanup(r, cfs)
          Defect(d) => return Defect(d)
        }
      }
    }
  }
  @Concurrent.Outcome::Success({
    store: scoped,
    encode,
    decode,
    max_attempts: max_att,
    next_seq: max_seq + 1L,
    pending_ids,
    pending_entries,
    inflight_entries,
    dead_letter_entries,
    takers: @deque.Deque([]),
    closed: false,
  })
}

///|
/// Persist `item` into the pending queue, wake a waiting consumer if any,
/// and return the assigned durable message ID.
pub async fn[A] PersistedQueue::offer(
  self : PersistedQueue[A],
  item : A,
) -> @Concurrent.Outcome[String, StoreError] noraise {
  if self.closed {
    return @Concurrent.Outcome::Failure(StoreError::Closed)
  }
  let seq = self.next_seq
  self.next_seq = seq + 1L
  let id = format_seq_id(seq)
  let encoded = (self.encode)(item)
  let entry : StoredQueueEntry = { attempts: 0, encoded, }
  let raw = encode_queue_entry(0, encoded)
  match self.store.set(PENDING_PREFIX + id, raw) {
    Success(_) => ()
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  ignore(self.store.set(META_SEQ_KEY, seq.to_string()))
  self.pending_entries[id] = entry
  self.pending_ids.push_back(id)
  self.wake_takers()
  @Concurrent.Outcome::Success(id)
}

///|
/// Non-blockingly dequeue the next pending item, durably transitioning it to
/// in-flight and returning `Some(receipt)`, or `None` if no pending item exists.
pub async fn[A] PersistedQueue::try_take(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[QueueReceipt[A]?, StoreError] noraise {
  let id = match self.pending_ids.pop_front() {
    Some(id) => id
    None => return @Concurrent.Outcome::Success(None)
  }
  let entry = match self.pending_entries.get(id) {
    Some(e) => e
    None => return @Concurrent.Outcome::Success(None)
  }
  let payload = match (self.decode)(entry.encoded) {
    Ok(v) => v
    Err(msg) => {
      self.pending_ids.push_front(id)
      return @Concurrent.Outcome::Failure(
        StoreError::CodecError("failed to decode message '\{id}': \{msg}"),
      )
    }
  }
  ignore(self.pending_entries.remove(id))
  let next_attempts = entry.attempts + 1
  let next_entry : StoredQueueEntry = {
    attempts: next_attempts,
    encoded: entry.encoded,
  }
  let raw = encode_queue_entry(next_attempts, entry.encoded)
  match self.store.set(INFLIGHT_PREFIX + id, raw) {
    Success(_) => ()
    other => {
      self.pending_entries[id] = entry
      self.pending_ids.push_front(id)
      self.wake_takers()
      return match other {
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
        Defect(d) => Defect(d)
        Success(_) => @Concurrent.Outcome::Success(None)
      }
    }
  }
  self.inflight_entries[id] = next_entry
  ignore(
    @async.protect_from_cancel(() => self.store.remove(PENDING_PREFIX + id)) catch {
      _ => @Concurrent.Outcome::Success(false)
    },
  )
  @Concurrent.Outcome::Success(Some({ id, payload, attempts: next_attempts, }))
}

///|
/// Inspect the next pending item without dequeuing it or moving it to in-flight.
/// Returns `Success(Some(receipt))` with its current attempt count, or `Success(None)`
/// if no pending item exists.
pub async fn[A] PersistedQueue::peek(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[QueueReceipt[A]?, StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted queue peek cancelled"),
    )
  }
  while self.pending_ids.front() is Some(id) {
    if !self.pending_entries.contains(id) {
      ignore(self.pending_ids.pop_front())
      continue
    }
    match self.store.get(PENDING_PREFIX + id) {
      Success(Some(raw)) =>
        return match decode_queue_entry(raw) {
          Some(entry) =>
            match (self.decode)(entry.encoded) {
              Ok(payload) =>
                @Concurrent.Outcome::Success(
                  Some({ id, payload, attempts: entry.attempts, }),
                )
              Err(msg) =>
                @Concurrent.Outcome::Failure(
                  StoreError::CodecError(
                    "failed to decode message '\{id}': \{msg}",
                  ),
                )
            }
          None =>
            @Concurrent.Outcome::Failure(
              StoreError::CodecError("corrupt pending entry for '\{id}'"),
            )
        }
      Success(None) => {
        ignore(self.pending_ids.pop_front())
        ignore(self.pending_entries.remove(id))
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(None)
}

///|
/// Non-blockingly dequeue up to `max_n` currently pending items into in-flight,
/// returning their delivery receipts in FIFO order.
pub async fn[A] PersistedQueue::drain_batch(
  self : PersistedQueue[A],
  max_n : Int32,
) -> @Concurrent.Outcome[Array[QueueReceipt[A]], StoreError] noraise {
  if max_n <= 0 {
    return @Concurrent.Outcome::Success([])
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted queue drain_batch cancelled"),
    )
  }
  let out : Array[QueueReceipt[A]] = []
  while out.length() < max_n {
    match self.try_take() {
      Success(Some(r)) => out.push(r)
      Success(None) => break
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(out)
}

///|
/// Dequeue the next pending item as a `QueueReceipt[A]`, suspending cancellably
/// until an item arrives or the queue is shut down (`Success(None)`).
/// Cleans up the registered waiter on cancellation.
pub async fn[A] PersistedQueue::take_receipt(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[QueueReceipt[A]?, StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted queue take_receipt cancelled"),
    )
  }
  if self.takers.is_empty() {
    match self.try_take() {
      Success(Some(r)) => return @Concurrent.Outcome::Success(Some(r))
      Success(None) => ()
      other => return other
    }
  }
  if self.closed {
    return @Concurrent.Outcome::Success(None)
  }
  let wid = next_pqueue_waiter_id()
  let waiter : PersistedQueueWaiter = {
    id: wid,
    cond: @async.Cond(),
    cancelled: false,
  }
  self.takers.push_back(waiter)
  defer {
    waiter.cancelled = true
    remove_pqueue_waiter(self.takers, wid)
    self.wake_takers()
  }
  for ;; {
    match self.try_take() {
      Success(Some(r)) => return @Concurrent.Outcome::Success(Some(r))
      Success(None) => ()
      other => return other
    }
    if self.closed {
      return @Concurrent.Outcome::Success(None)
    }
    let w = @async.handle_cancellation(() => waiter.cond.wait()) catch {
      _ => None
    }
    if w is None {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("persisted queue take_receipt cancelled"),
      )
    }
  }
}

///|
/// Acknowledge completion of in-flight message `id`, permanently removing it from
/// durable storage. Returns `true` if `id` was in-flight.
pub async fn[A] PersistedQueue::ack(
  self : PersistedQueue[A],
  id : String,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  let entry = match self.inflight_entries.get(id) {
    Some(e) => e
    None => return @Concurrent.Outcome::Success(false)
  }
  ignore(self.inflight_entries.remove(id))
  match self.store.remove(INFLIGHT_PREFIX + id) {
    Success(_) => @Concurrent.Outcome::Success(true)
    Failure(e) => {
      self.inflight_entries[id] = entry
      Failure(e)
    }
    FailureWithCleanup(e, cfs) => {
      self.inflight_entries[id] = entry
      FailureWithCleanup(e, cfs)
    }
    Interrupted(r) => {
      self.inflight_entries[id] = entry
      Interrupted(r)
    }
    InterruptedWithCleanup(r, cfs) => {
      self.inflight_entries[id] = entry
      InterruptedWithCleanup(r, cfs)
    }
    Defect(d) => {
      self.inflight_entries[id] = entry
      Defect(d)
    }
  }
}

///|
/// Negatively acknowledge in-flight message `id`. Requeues it back to pending when
/// `requeue` is `true` and `attempts < max_attempts`; otherwise moves it to the
/// durable dead-letter store. Returns `true` if `id` was in-flight.
pub async fn[A] PersistedQueue::nack(
  self : PersistedQueue[A],
  id : String,
  requeue~ : Bool = true,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  let entry = match self.inflight_entries.get(id) {
    Some(e) => e
    None => return @Concurrent.Outcome::Success(false)
  }
  ignore(self.inflight_entries.remove(id))
  let raw = encode_queue_entry(entry.attempts, entry.encoded)
  let should_requeue = requeue && entry.attempts < self.max_attempts
  let dest_key = if should_requeue {
    PENDING_PREFIX + id
  } else {
    DEAD_LETTER_PREFIX + id
  }
  match self.store.set(dest_key, raw) {
    Success(_) => ()
    Failure(e) => {
      self.inflight_entries[id] = entry
      return Failure(e)
    }
    FailureWithCleanup(e, cfs) => {
      self.inflight_entries[id] = entry
      return FailureWithCleanup(e, cfs)
    }
    Interrupted(r) => {
      self.inflight_entries[id] = entry
      return Interrupted(r)
    }
    InterruptedWithCleanup(r, cfs) => {
      self.inflight_entries[id] = entry
      return InterruptedWithCleanup(r, cfs)
    }
    Defect(d) => {
      self.inflight_entries[id] = entry
      return Defect(d)
    }
  }
  ignore(
    @async.protect_from_cancel(() => self.store.remove(INFLIGHT_PREFIX + id)) catch {
      _ => @Concurrent.Outcome::Success(false)
    },
  )
  if should_requeue {
    self.pending_entries[id] = entry
    self.pending_ids.push_back(id)
    self.wake_takers()
  } else {
    self.dead_letter_entries[id] = entry
  }
  @Concurrent.Outcome::Success(true)
}

///|
/// Move all currently in-flight (unacknowledged) items back to the pending queue
/// for redelivery (essential for crash recovery after `PersistedQueue::open`).
/// Returns the number of requeued items.
pub async fn[A] PersistedQueue::requeue_unacked(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  let ids : Array[String] = []
  self.inflight_entries.each((id, _entry) => ids.push(id))
  ids.sort()
  let mut moved = 0
  for id in ids {
    if self.inflight_entries.get(id) is Some(entry) {
      let raw = encode_queue_entry(entry.attempts, entry.encoded)
      match self.store.set(PENDING_PREFIX + id, raw) {
        Success(_) => ()
        Failure(e) => return Failure(e)
        FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
        Defect(d) => return Defect(d)
      }
      ignore(self.inflight_entries.remove(id))
      ignore(
        @async.protect_from_cancel(() => self.store.remove(INFLIGHT_PREFIX + id)) catch {
          _ => @Concurrent.Outcome::Success(false)
        },
      )
      self.pending_entries[id] = entry
      self.pending_ids.push_back(id)
      moved = moved + 1
    }
  }
  if moved > 0 {
    self.wake_takers()
  }
  @Concurrent.Outcome::Success(moved)
}

///|
/// Decode and return all dead-lettered receipts in deterministic ID order from durable storage.
pub async fn[A] PersistedQueue::dead_letters(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[Array[QueueReceipt[A]], StoreError] noraise {
  let keys = match self.store.keys() {
    Success(ks) => ks
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  keys.sort()
  let out : Array[QueueReceipt[A]] = []
  for k in keys {
    if k.strip_prefix(DEAD_LETTER_PREFIX) is Some(id_view) {
      let id = id_view.to_owned()
      match self.store.get(k) {
        Success(Some(raw)) =>
          match decode_queue_entry(raw) {
            Some(entry) =>
              match (self.decode)(entry.encoded) {
                Ok(payload) =>
                  out.push({ id, payload, attempts: entry.attempts, })
                Err(msg) =>
                  return @Concurrent.Outcome::Failure(
                    StoreError::CodecError(
                      "failed to decode dead-letter '\{id}': \{msg}",
                    ),
                  )
              }
            None =>
              return @Concurrent.Outcome::Failure(
                StoreError::CodecError("corrupt dead-letter entry for '\{id}'"),
              )
          }
        Success(None) => ()
        Failure(e) => return Failure(e)
        FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
        Defect(d) => return Defect(d)
      }
    }
  }
  @Concurrent.Outcome::Success(out)
}

///|
/// Return the number of pending items waiting to be dequeued.
pub fn[A] PersistedQueue::pending_count(self : PersistedQueue[A]) -> Int32 {
  self.pending_entries.length()
}

///|
/// Return the number of in-flight (unacknowledged) items.
pub fn[A] PersistedQueue::in_flight_count(self : PersistedQueue[A]) -> Int32 {
  self.inflight_entries.length()
}

///|
/// Return the number of dead-lettered items.
pub fn[A] PersistedQueue::dead_letter_count(self : PersistedQueue[A]) -> Int32 {
  self.dead_letter_entries.length()
}

///|
/// Clear all pending, in-flight, and dead-letter entries from both in-memory state
/// and durable storage (preserving the monotonic sequence counter).
/// Returns the total number of entries cleared.
pub async fn[A] PersistedQueue::clear(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("persisted queue clear cancelled"),
    )
  }
  let mut cleared = 0
  while self.pending_ids.front() is Some(id) {
    if !self.pending_entries.contains(id) {
      ignore(self.pending_ids.pop_front())
      continue
    }
    match self.store.remove(PENDING_PREFIX + id) {
      Success(_) => {
        ignore(self.pending_ids.pop_front())
        ignore(self.pending_entries.remove(id))
        cleared = cleared + 1
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  let remaining_pending : Array[String] = []
  self.pending_entries.each((id, _entry) => remaining_pending.push(id))
  for id in remaining_pending {
    match self.store.remove(PENDING_PREFIX + id) {
      Success(_) => {
        ignore(self.pending_entries.remove(id))
        cleared = cleared + 1
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  let inflight_keys : Array[String] = []
  self.inflight_entries.each((id, _entry) => inflight_keys.push(id))
  for id in inflight_keys {
    match self.store.remove(INFLIGHT_PREFIX + id) {
      Success(_) => {
        ignore(self.inflight_entries.remove(id))
        cleared = cleared + 1
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  let dl_keys : Array[String] = []
  self.dead_letter_entries.each((id, _entry) => dl_keys.push(id))
  for id in dl_keys {
    match self.store.remove(DEAD_LETTER_PREFIX + id) {
      Success(_) => {
        ignore(self.dead_letter_entries.remove(id))
        cleared = cleared + 1
      }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(cleared)
}

///|
/// Shut down this queue handle, waking any suspended `take_receipt` consumers with `None`
/// and rejecting subsequent `offer` calls with `StoreError::Closed`.
pub fn[A] PersistedQueue::shutdown(self : PersistedQueue[A]) -> Unit {
  if !self.closed {
    self.closed = true
    self.wake_takers()
  }
}

///|
/// Return `true` if `shutdown()` has been called on this queue handle.
pub fn[A] PersistedQueue::is_shutdown(self : PersistedQueue[A]) -> Bool {
  self.closed
}
