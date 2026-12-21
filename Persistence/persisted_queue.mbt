/// - **Overlay**: raii-async — Durable crash-recoverable PersistedQueue over KeyValueStore with ack/nack, dead-lettering, and cancellable consumers.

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
  available_at_ms : Int64
  lease_until_ms : Int64
  completed_at_ms : Int64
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
const COMPLETED_PREFIX : String = "completed/"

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
fn encode_queue_entry(entry : StoredQueueEntry) -> String {
  "v2|\{entry.attempts}|\{entry.available_at_ms}|\{entry.lease_until_ms}|\{entry.completed_at_ms}|\{entry.encoded}"
}

///|
fn find_pipe_from(raw : String, start : Int32) -> Int32 {
  let len = raw.length()
  let mut i = start
  while i < len {
    if raw.code_unit_at(i) == '|' {
      return i
    }
    i = i + 1
  }
  -1
}

///|
fn decode_queue_entry(raw : String) -> StoredQueueEntry? {
  let len = raw.length()
  if raw.has_prefix("v2|") {
    let p1 = find_pipe_from(raw, 3)
    if p1 <= 3 {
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
    let p4 = find_pipe_from(raw, p3 + 1)
    if p4 <= p3 + 1 {
      return None
    }
    match
      (
        parse_int64_view(raw[3:p1]),
        parse_int64_view(raw[p1 + 1:p2]),
        parse_int64_view(raw[p2 + 1:p3]),
        parse_int64_view(raw[p3 + 1:p4]),
      ) {
      (Some(att), Some(avail), Some(lease), Some(done_at)) =>
        Some({
          attempts: att.to_int(),
          available_at_ms: avail,
          lease_until_ms: lease,
          completed_at_ms: done_at,
          encoded: raw[p4 + 1:len].to_owned(),
        })
      _ => None
    }
  } else {
    let sep = find_pipe_from(raw, 0)
    if sep <= 0 {
      return None
    }
    match parse_int64_view(raw[0:sep]) {
      Some(n) =>
        Some({
          attempts: n.to_int(),
          available_at_ms: 0L,
          lease_until_ms: 0L,
          completed_at_ms: 0L,
          encoded: raw[sep + 1:len].to_owned(),
        })
      None => None
    }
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
/// with pending, in-flight, completed, and dead-letter states, visibility lease timeouts,
/// idempotent custom IDs, delayed delivery, TTL cleanup, and cancellable consumer wakeups.
///
/// ## Single-owner assumption
///
/// A `PersistedQueue` loads its store prefix into an in-memory index when it is
/// opened and from then on treats that index as the truth: the store is its
/// write-ahead durability log, not a coordination point. Exactly **one** open
/// instance (in one process) may own a store prefix at a time. Two instances on the
/// same prefix, in one process or across processes, do not see each other's offers,
/// both deliver the same pending messages, and can allocate the same sequence IDs
/// (each overwriting the other's records). Give every instance its own `prefix` (or
/// store), and open a prefix again only after its previous owner is gone, which is how
/// crash recovery works. Coordinating several consumers would need claim records and
/// a shared ID sequence on top of `compare_and_set`; that is not provided.
pub struct PersistedQueue[A] {
  priv store : KeyValueStore
  priv encode : (A) -> String
  priv decode : (String) -> Result[A, String]
  priv max_attempts : Int32
  priv visibility_timeout_ms : Int64
  priv clock : @Concurrent.Clock?
  priv async_clock : @Async.AsyncClock?
  priv mut next_seq : Int64
  priv pending_ids : @deque.Deque[String]
  priv pending_entries : Map[String, StoredQueueEntry]
  priv inflight_entries : Map[String, StoredQueueEntry]
  priv active_handlers : Map[String, Bool]
  priv dead_letter_entries : Map[String, StoredQueueEntry]
  priv completed_entries : Map[String, Int64]
  priv takers : @deque.Deque[PersistedQueueWaiter]
  priv mut closed : Bool
  priv remote : RemotePersistedQueue?
}

///|
fn[A] PersistedQueue::now_ms(self : PersistedQueue[A]) -> Int64 {
  match self.clock {
    Some(c) => c.now_ms()
    None =>
      match self.async_clock {
        Some(ac) => ac.now_ms()
        None => @async.now()
      }
  }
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
fn[A] PersistedQueue::has_known_id(
  self : PersistedQueue[A],
  id : String,
) -> Bool {
  self.pending_entries.contains(id) ||
  self.inflight_entries.contains(id) ||
  self.dead_letter_entries.contains(id) ||
  self.completed_entries.contains(id)
}

///|
fn[A] PersistedQueue::next_ready_delay_ms(self : PersistedQueue[A]) -> Int64? {
  if self.remote is Some(remote) {
    return duration_to_ms_opt(remote.store.poll_interval()).map(ms => {
      if ms < 1L {
        1L
      } else {
        ms
      }
    })
  }
  let now = self.now_ms()
  let mut earliest : Int64? = None
  self.pending_entries.each((_id, entry) => {
    if entry.available_at_ms > now {
      let rem = entry.available_at_ms - now
      match earliest {
        None => earliest = Some(rem)
        Some(cur) => if rem < cur { earliest = Some(rem) }
      }
    }
  })
  earliest
}

///|
/// Open (or recover) a durable `PersistedQueue[A]` backed by `store` under `prefix`.
/// Automatically recovers any existing pending, in-flight, completed, and dead-letter records
/// persisted in `store`. Optional `visibility_timeout` protects in-flight items from early
/// redelivery; optional `clock` / `async_clock` enable deterministic virtual-time tests.
#alias(make)
pub async fn[A] PersistedQueue::open(
  store~ : KeyValueStore,
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, String],
  prefix~ : String = "queue:",
  max_attempts~ : Int32 = 3,
  visibility_timeout? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  async_clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[PersistedQueue[A], StoreError] noraise {
  let max_att = if max_attempts < 1 { 1 } else { max_attempts }
  let vis_ms : Int64 = match visibility_timeout {
    None => 0L
    Some(d) =>
      match duration_to_ms_opt(d) {
        None => INFINITE_DEADLINE_MS
        Some(ms) => if ms < 0L { 0L } else { ms }
      }
  }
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
  // `String` ordering is not lexicographic across different key lengths, so
  // visit the state groups explicitly in precedence order (completed, then
  // dead-letter, then in-flight, then pending) so the duplicate checks below
  // see every higher-precedence record first.
  let ordered_keys : Array[String] = []
  for group in [COMPLETED_PREFIX, DEAD_LETTER_PREFIX, INFLIGHT_PREFIX] {
    for k in keys {
      if k.has_prefix(group) {
        ordered_keys.push(k)
      }
    }
  }
  for k in keys {
    if !k.has_prefix(COMPLETED_PREFIX) &&
      !k.has_prefix(DEAD_LETTER_PREFIX) &&
      !k.has_prefix(INFLIGHT_PREFIX) {
      ordered_keys.push(k)
    }
  }
  let pending_ids : @deque.Deque[String] = @deque.Deque([])
  let pending_entries : Map[String, StoredQueueEntry] = Map([])
  let inflight_entries : Map[String, StoredQueueEntry] = Map([])
  let dead_letter_entries : Map[String, StoredQueueEntry] = Map([])
  let completed_entries : Map[String, Int64] = Map([])
  // Keys left behind by a crash between the two store writes of a state
  // transition (e.g. `pending/X` still present after `inflight/X` was written,
  // or after X was acknowledged); they are skipped and removed best-effort so an
  // acknowledged message is never resurrected on a later restart.
  let stale_keys : Array[String] = []
  let mut max_seq = 0L
  for k in ordered_keys {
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
    } else if k.strip_prefix(COMPLETED_PREFIX) is Some(id_view) {
      let id = id_view.to_owned()
      if parse_seq_id(id_view) is Some(s) && s > max_seq {
        max_seq = s
      }
      match scoped.get(k) {
        Success(Some(raw)) =>
          completed_entries[id] = match parse_int64_view(raw) {
            Some(ts) => ts
            None => 0L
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
      if dead_letter_entries.contains(id) || completed_entries.contains(id) {
        stale_keys.push(k)
      } else {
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
      if dead_letter_entries.contains(id) ||
        inflight_entries.contains(id) ||
        completed_entries.contains(id) {
        stale_keys.push(k)
      } else {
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
  for k in stale_keys {
    ignore(scoped.remove(k))
  }
  @Concurrent.Outcome::Success({
    store: scoped,
    encode,
    decode,
    max_attempts: max_att,
    visibility_timeout_ms: vis_ms,
    clock,
    async_clock,
    next_seq: max_seq + 1L,
    pending_ids,
    pending_entries,
    inflight_entries,
    active_handlers: Map([]),
    dead_letter_entries,
    completed_entries,
    takers: @deque.Deque([]),
    closed: false,
    remote: None,
  })
}

///|
/// Persist `item` into the pending queue, wake a waiting consumer if any,
/// and return the assigned durable message ID.
/// - Optional `id`: enables idempotent deduplication across pending, in-flight,
///   completed (within TTL), and dead-lettered records. Duplicate offers return
///   `Success(id)` without re-enqueuing or altering an existing entry's delay.
/// - Optional `delay`: defers first delivery until `now + delay` without consuming
///   an attempt. Zero/negative delays deliver immediately; `Duration::infinity()`
///   writes nothing and returns an ID without creating a dedupe record.
/// - `deduplicate` (Effect `offer({ deduplicate })`): with `UntilRemoved` (default) a
///   custom ID stays reserved until `cleanup` prunes its completed or dead-letter record;
///   with `UntilExecuted` an offer of a completed or dead-lettered ID drops that record
///   and enqueues a new element.
pub async fn[A] PersistedQueue::offer(
  self : PersistedQueue[A],
  item : A,
  id? : String,
  delay? : @Concurrent.Duration,
  deduplicate~ : PersistedQueueDeduplicate = UntilRemoved,
) -> @Concurrent.Outcome[String, StoreError] noraise {
  if self.remote is Some(remote) {
    return remote_offer(self, remote, item, id, delay, deduplicate)
  }
  if self.closed {
    return @Concurrent.Outcome::Failure(StoreError::Closed)
  }
  let mut available_at_ms = 0L
  if delay is Some(d) {
    match duration_to_ms_opt(d) {
      None => {
        // Infinite delay writes nothing (no pending entry, no dedupe record).
        let msg_id = match id {
          Some(custom) => custom
          None => {
            let seq = self.next_seq
            self.next_seq = seq + 1L
            format_seq_id(seq)
          }
        }
        return @Concurrent.Outcome::Success(msg_id)
      }
      Some(ms) => if ms > 0L { available_at_ms = self.now_ms() + ms }
    }
  }
  let (msg_id, seq_opt) : (String, Int64?) = match id {
    Some(custom) => {
      if deduplicate is UntilExecuted &&
        (
          self.completed_entries.contains(custom) ||
          self.dead_letter_entries.contains(custom)
        ) {
        let prefix = if self.completed_entries.contains(custom) {
          COMPLETED_PREFIX
        } else {
          DEAD_LETTER_PREFIX
        }
        match self.store.remove(prefix + custom) {
          Success(_) => {
            ignore(self.completed_entries.remove(custom))
            ignore(self.dead_letter_entries.remove(custom))
          }
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cfs) =>
            return InterruptedWithCleanup(r, cfs)
          Defect(d) => return Defect(d)
        }
      }
      if self.has_known_id(custom) {
        return @Concurrent.Outcome::Success(custom)
      }
      (custom, None)
    }
    None => {
      let seq = self.next_seq
      self.next_seq = seq + 1L
      (format_seq_id(seq), Some(seq))
    }
  }
  let encoded = (self.encode)(item)
  let entry : StoredQueueEntry = {
    attempts: 0,
    available_at_ms,
    lease_until_ms: 0L,
    completed_at_ms: 0L,
    encoded,
  }
  let raw = encode_queue_entry(entry)
  // Reserve the ID before the (possibly suspending) store write so a concurrent
  // offer of the same custom ID dedupes instead of enqueueing a second copy. The
  // reservation is invisible to takers until it is pushed onto `pending_ids`.
  self.pending_entries[msg_id] = entry
  let written = self.store.set(PENDING_PREFIX + msg_id, raw)
  if !(written is Success(_)) {
    ignore(self.pending_entries.remove(msg_id))
    return match written {
      Failure(e) => Failure(e)
      FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
      Defect(d) => Defect(d)
      Success(_) => Success(msg_id)
    }
  }
  if seq_opt is Some(seq) {
    ignore(self.store.set(META_SEQ_KEY, seq.to_string()))
  }
  self.pending_ids.push_back(msg_id)
  self.wake_takers()
  @Concurrent.Outcome::Success(msg_id)
}

///|
/// Non-blockingly dequeue the next ready pending item, durably transitioning it to
/// in-flight with its visibility lease deadline and returning `Some(receipt)`, or
/// `None` if no ready pending item exists.
/// Items that fail to decode are automatically moved to the durable dead-letter store
/// and skipped so healthy subsequent items are never blocked by a poison message.
pub async fn[A] PersistedQueue::try_take(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[QueueReceipt[A]?, StoreError] noraise {
  if self.remote is Some(remote) {
    return remote_try_take(self, remote)
  }
  let deferred_ids : Array[String] = []
  let now = self.now_ms()
  let mut result : @Concurrent.Outcome[QueueReceipt[A]?, StoreError] = @Concurrent.Outcome::Success(
    None,
  )
  while self.pending_ids.pop_front() is Some(id) {
    let entry = match self.pending_entries.get(id) {
      Some(e) => e
      None => continue
    }
    if entry.available_at_ms > now {
      deferred_ids.push(id)
      continue
    }
    let payload = match (self.decode)(entry.encoded) {
      Ok(v) => v
      Err(_) => {
        // Dead-letter poison-decode entry and continue to next healthy item.
        ignore(self.pending_entries.remove(id))
        let dl_entry : StoredQueueEntry = {
          attempts: entry.attempts + 1,
          available_at_ms: entry.available_at_ms,
          lease_until_ms: 0L,
          completed_at_ms: now,
          encoded: entry.encoded,
        }
        ignore(
          @async.protect_from_cancel(() => {
            self.store.set(
              DEAD_LETTER_PREFIX + id,
              encode_queue_entry(dl_entry),
            )
          }) catch {
            _ => @Concurrent.Outcome::Success(())
          },
        )
        ignore(
          @async.protect_from_cancel(() => {
            self.store.remove(PENDING_PREFIX + id)
          }) catch {
            _ => @Concurrent.Outcome::Success(false)
          },
        )
        self.dead_letter_entries[id] = dl_entry
        continue
      }
    }
    ignore(self.pending_entries.remove(id))
    let next_attempts = entry.attempts + 1
    let lease_until_ms : Int64 = if self.visibility_timeout_ms <= 0L {
      0L
    } else if self.visibility_timeout_ms >= INFINITE_DEADLINE_MS - now {
      INFINITE_DEADLINE_MS
    } else {
      now + self.visibility_timeout_ms
    }
    let next_entry : StoredQueueEntry = {
      attempts: next_attempts,
      available_at_ms: 0L,
      lease_until_ms,
      completed_at_ms: 0L,
      encoded: entry.encoded,
    }
    let raw = encode_queue_entry(next_entry)
    match self.store.set(INFLIGHT_PREFIX + id, raw) {
      Success(_) => ()
      other => {
        self.pending_entries[id] = entry
        deferred_ids.push(id)
        result = match other {
          Failure(e) => Failure(e)
          FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
          Defect(d) => Defect(d)
          Success(_) => @Concurrent.Outcome::Success(None)
        }
        break
      }
    }
    self.inflight_entries[id] = next_entry
    ignore(
      @async.protect_from_cancel(() => self.store.remove(PENDING_PREFIX + id)) catch {
        _ => @Concurrent.Outcome::Success(false)
      },
    )
    result = @Concurrent.Outcome::Success(
      Some({ id, payload, attempts: next_attempts, }),
    )
    break
  }
  let mut idx = deferred_ids.length() - 1
  while idx >= 0 {
    self.pending_ids.push_front(deferred_ids[idx])
    idx = idx - 1
  }
  result
}

///|
/// Inspect the next pending item without dequeuing it or moving it to in-flight.
/// Returns `Success(Some(receipt))` with its current attempt count, or `Success(None)`
/// if no pending item exists.
pub async fn[A] PersistedQueue::peek(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[QueueReceipt[A]?, StoreError] noraise {
  if self.remote is Some(_) {
    return remote_unsupported("peek")
  }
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
    let delay_ms = self.next_ready_delay_ms()
    let sleeper = match self.async_clock {
      Some(ac) => ac
      None => @Async.AsyncClock::live()
    }
    let w : Unit? = match delay_ms {
      Some(ms) => {
        let outcome : Ref[Unit?] = { val: Some(()), }
        let res = @async.handle_cancellation(() => {
          @async.with_task_group(group => {
            let wait_task = group.spawn(allow_failure=true, () => {
              waiter.cond.wait()
            })
            let sleep_task = group.spawn(allow_failure=true, () => {
              ignore(sleeper.sleep_ms(ms))
            })
            let done_cond = @async.Cond()
            let finished : Ref[Bool] = { val: false, }
            group.spawn_bg(() => {
              ignore(wait_task.wait() catch { _ => () })
              if !finished.val {
                finished.val = true
                sleep_task.cancel()
                done_cond.signal()
              }
            })
            group.spawn_bg(() => {
              ignore(sleep_task.wait() catch { _ => () })
              if !finished.val {
                finished.val = true
                wait_task.cancel()
                done_cond.signal()
              }
            })
            if !finished.val {
              done_cond.wait()
            }
          })
        }) catch {
          _ => None
        }
        outcome.val = res
        outcome.val
      }
      None =>
        @async.handle_cancellation(() => waiter.cond.wait()) catch {
          _ => None
        }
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
/// active storage and recording a completion timestamp for custom-ID deduplication
/// until `cleanup` prunes it. Returns `true` if `id` was in-flight.
pub async fn[A] PersistedQueue::ack(
  self : PersistedQueue[A],
  id : String,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  if self.remote is Some(remote) {
    return remote_settle(remote, id, Completed)
  }
  let entry = match self.inflight_entries.get(id) {
    Some(e) => e
    None => return @Concurrent.Outcome::Success(false)
  }
  ignore(self.inflight_entries.remove(id))
  // Crash consistency: make the completion record durable *before* dropping the
  // in-flight record. A crash in between leaves both keys, which `open` resolves
  // in favour of the completion; the reverse order could lose the dedupe record
  // and let a re-offer of the same custom ID run the message twice.
  let now = self.now_ms()
  match self.store.set(COMPLETED_PREFIX + id, now.to_string()) {
    Success(_) => ()
    other => {
      self.inflight_entries[id] = entry
      return match other {
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
        Defect(d) => Defect(d)
        Success(_) => Success(false)
      }
    }
  }
  self.completed_entries[id] = now
  ignore(
    @async.protect_from_cancel(() => self.store.remove(INFLIGHT_PREFIX + id)) catch {
      _ => @Concurrent.Outcome::Success(false)
    },
  )
  @Concurrent.Outcome::Success(true)
}

///|
/// Release in-flight message `id` whose `take` handler was interrupted: put it back
/// at the end of the pending queue immediately, without counting the interrupted
/// delivery as an attempt (Effect `PersistedQueue` memory store: an exit whose
/// cause is interrupts only does `entry.attempts -= 1` and re-adds the entry to
/// `pending`). Returns `true` if `id` was in-flight.
async fn[A] PersistedQueue::release_interrupted(
  self : PersistedQueue[A],
  id : String,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  let entry = match self.inflight_entries.get(id) {
    Some(e) => e
    None => return @Concurrent.Outcome::Success(false)
  }
  ignore(self.inflight_entries.remove(id))
  let updated_entry : StoredQueueEntry = {
    attempts: if entry.attempts > 0 {
      entry.attempts - 1
    } else {
      0
    },
    available_at_ms: 0L,
    lease_until_ms: 0L,
    completed_at_ms: 0L,
    encoded: entry.encoded,
  }
  match self.store.set(PENDING_PREFIX + id, encode_queue_entry(updated_entry)) {
    Success(_) => ()
    other => {
      self.inflight_entries[id] = entry
      return match other {
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
        Defect(d) => Defect(d)
        Success(_) => Success(false)
      }
    }
  }
  ignore(
    @async.protect_from_cancel(() => self.store.remove(INFLIGHT_PREFIX + id)) catch {
      _ => @Concurrent.Outcome::Success(false)
    },
  )
  self.pending_entries[id] = updated_entry
  self.pending_ids.push_back(id)
  self.wake_takers()
  @Concurrent.Outcome::Success(true)
}

///|
/// Negatively acknowledge in-flight message `id`. Requeues it back to pending when
/// `requeue` is `true` and `attempts < max_attempts` (with optional retry `delay`);
/// otherwise moves it to the durable dead-letter store. Returns `true` if `id` was in-flight.
pub async fn[A] PersistedQueue::nack(
  self : PersistedQueue[A],
  id : String,
  requeue~ : Bool = true,
  delay? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  if self.remote is Some(remote) {
    return remote_settle(
      remote,
      id,
      if requeue {
        Failed("Error: PersistedQueue::nack", delay~)
      } else {
        DeadLettered("Error: PersistedQueue::nack")
      },
    )
  }
  let entry = match self.inflight_entries.get(id) {
    Some(e) => e
    None => return @Concurrent.Outcome::Success(false)
  }
  ignore(self.inflight_entries.remove(id))
  let now = self.now_ms()
  let should_requeue = requeue && entry.attempts < self.max_attempts
  let next_avail : Int64 = match delay {
    Some(d) =>
      match duration_to_ms_opt(d) {
        Some(ms) if ms > 0L => now + ms
        _ => 0L
      }
    None => 0L
  }
  let updated_entry : StoredQueueEntry = {
    attempts: entry.attempts,
    available_at_ms: if should_requeue {
      next_avail
    } else {
      0L
    },
    lease_until_ms: 0L,
    completed_at_ms: if should_requeue {
      0L
    } else {
      now
    },
    encoded: entry.encoded,
  }
  let raw = encode_queue_entry(updated_entry)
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
    self.pending_entries[id] = updated_entry
    self.pending_ids.push_back(id)
    self.wake_takers()
  } else {
    self.dead_letter_entries[id] = updated_entry
  }
  @Concurrent.Outcome::Success(true)
}

///|
/// Requeue expired in-flight (unacknowledged) items back to pending, or move them to
/// dead-letter if they have already reached `max_attempts` (preventing infinite crash loops).
/// Live actively-executing `take` items and items whose `visibility_timeout` lease has not
/// expired are skipped unless `force=true`. Returns the number of items moved.
pub async fn[A] PersistedQueue::requeue_unacked(
  self : PersistedQueue[A],
  force~ : Bool = false,
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  if self.remote is Some(_) {
    // The store recovers claims whose lock expired by itself.
    return Success(0)
  }
  let now = self.now_ms()
  let ids : Array[String] = []
  self.inflight_entries.each((id, _entry) => ids.push(id))
  ids.sort()
  let mut moved = 0
  let mut requeued_any = false
  for id in ids {
    if !force && self.active_handlers.contains(id) {
      continue
    }
    if self.inflight_entries.get(id) is Some(entry) {
      if !force && entry.lease_until_ms > now {
        continue
      }
      let exhausted = entry.attempts >= self.max_attempts
      let next_entry : StoredQueueEntry = {
        attempts: entry.attempts,
        available_at_ms: 0L,
        lease_until_ms: 0L,
        completed_at_ms: if exhausted {
          now
        } else {
          0L
        },
        encoded: entry.encoded,
      }
      let dest_key = if exhausted {
        DEAD_LETTER_PREFIX + id
      } else {
        PENDING_PREFIX + id
      }
      let raw = encode_queue_entry(next_entry)
      match self.store.set(dest_key, raw) {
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
      if exhausted {
        self.dead_letter_entries[id] = next_entry
      } else {
        self.pending_entries[id] = next_entry
        self.pending_ids.push_back(id)
        requeued_any = true
      }
      moved = moved + 1
    }
  }
  if requeued_any {
    self.wake_takers()
  }
  @Concurrent.Outcome::Success(moved)
}

///|
/// Run maintenance cleanup on this `PersistedQueue[A]`:
/// 1. Requeues expired unacknowledged in-flight items (dead-lettering any at `max_attempts`,
///    while never disturbing live active `take` items or unexpired visibility leases).
/// 2. When `time_to_live` is provided, prunes completed dedupe records older than `time_to_live`
///    (releasing their custom IDs for reuse) without touching unprocessed pending/in-flight items.
/// 3. When `failed_time_to_live` is provided, prunes dead-letter records older than
///    `failed_time_to_live` (releasing their custom IDs for reuse).
/// Returns the total number of records requeued or pruned.
pub async fn[A] PersistedQueue::cleanup(
  self : PersistedQueue[A],
  time_to_live? : @Concurrent.Duration,
  failed_time_to_live? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Int32, StoreError] noraise {
  if self.remote is Some(remote) {
    if time_to_live is None && failed_time_to_live is None {
      return Success(0)
    }
    return remote.store.cleanup(time_to_live?, failed_time_to_live?)
  }
  let mut total = match self.requeue_unacked() {
    Success(n) => n
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  let now = self.now_ms()
  if time_to_live is Some(ttl) {
    if duration_to_ms_opt(ttl) is Some(ttl_ms) {
      let expired_done : Array[String] = []
      self.completed_entries.each((id, done_at) => {
        if now - done_at >= ttl_ms {
          expired_done.push(id)
        }
      })
      for id in expired_done {
        match self.store.remove(COMPLETED_PREFIX + id) {
          Success(_) => {
            ignore(self.completed_entries.remove(id))
            total = total + 1
          }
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
  if failed_time_to_live is Some(fttl) {
    if duration_to_ms_opt(fttl) is Some(fttl_ms) {
      let expired_dl : Array[String] = []
      self.dead_letter_entries.each((id, entry) => {
        if now - entry.completed_at_ms >= fttl_ms {
          expired_dl.push(id)
        }
      })
      for id in expired_dl {
        match self.store.remove(DEAD_LETTER_PREFIX + id) {
          Success(_) => {
            ignore(self.dead_letter_entries.remove(id))
            total = total + 1
          }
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
  @Concurrent.Outcome::Success(total)
}

///|
/// Decode and return all dead-lettered receipts in deterministic ID order from durable storage.
pub async fn[A] PersistedQueue::dead_letters(
  self : PersistedQueue[A],
) -> @Concurrent.Outcome[Array[QueueReceipt[A]], StoreError] noraise {
  if self.remote is Some(_) {
    return remote_unsupported("dead_letters")
  }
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
  match self.remote {
    Some(remote) => remote.claims.length()
    None => self.inflight_entries.length()
  }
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
  if self.remote is Some(_) {
    return remote_unsupported("clear")
  }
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
  let comp_keys : Array[String] = []
  self.completed_entries.each((id, _ts) => comp_keys.push(id))
  for id in comp_keys {
    match self.store.remove(COMPLETED_PREFIX + id) {
      Success(_) => ignore(self.completed_entries.remove(id))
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

///|
/// Open a fresh in-memory `PersistedQueue[A]` backed by `KeyValueStore::memory()`.
pub async fn[A] PersistedQueue::memory(
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, String],
  prefix~ : String = "queue:",
  max_attempts~ : Int32 = 3,
  visibility_timeout? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  async_clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[PersistedQueue[A], StoreError] noraise {
  PersistedQueue::open(
    store=KeyValueStore::memory(),
    encode~,
    decode~,
    prefix~,
    max_attempts~,
    visibility_timeout?,
    clock~,
    async_clock?,
  )
}

///|
/// Return the total number of active (pending + in-flight) items in the queue.
pub fn[A] PersistedQueue::size(self : PersistedQueue[A]) -> Int32 {
  self.pending_entries.length() + self.in_flight_count()
}

///|
/// Return `true` when no pending or in-flight items exist in the queue.
pub fn[A] PersistedQueue::is_empty(self : PersistedQueue[A]) -> Bool {
  self.pending_entries.is_empty() && self.in_flight_count() == 0
}

///|
/// Enqueue every item in `values` sequentially, returning their durable message IDs in order.
pub async fn[A] PersistedQueue::offer_all(
  self : PersistedQueue[A],
  values : ArrayView[A],
) -> @Concurrent.Outcome[Array[String], StoreError] noraise {
  let ids : Array[String] = Array(capacity=values.length())
  for v in values {
    match self.offer(v) {
      Success(id) => ids.push(id)
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(ids)
}

///|
/// Dequeue the next item, execute `handler(payload, receipt)`, and automatically
/// acknowledge on `Success` or negatively acknowledge (requeueing up to `max_attempts`,
/// then dead-lettering) on `Failure`, `Defect`, or cancellation.
/// Returns `Success(None)` if the queue is shut down before an item arrives.
pub async fn[A, B, E] PersistedQueue::take(
  self : PersistedQueue[A],
  handler : async (A, QueueReceipt[A]) -> @Concurrent.Outcome[B, E],
  on_store_error~ : (StoreError) -> E,
) -> @Concurrent.Outcome[B?, E] noraise {
  let receipt = match self.take_receipt() {
    Success(Some(r)) => r
    Success(None) => return @Concurrent.Outcome::Success(None)
    Failure(e) => return @Concurrent.Outcome::Failure(on_store_error(e))
    FailureWithCleanup(e, cfs) =>
      return @Concurrent.Outcome::FailureWithCleanup(on_store_error(e), cfs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cfs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  self.active_handlers[receipt.id] = true
  defer ignore(self.active_handlers.remove(receipt.id))
  // Effect retries a failed handler after the queue's retry schedule delay
  // (default `min(exponential(1 second), spaced(5 minutes))`).
  let retry_delay = persisted_queue_default_retry_delay(receipt.attempts)
  let remote = self.remote
  let res : @Concurrent.Outcome[B, E] = match
    (@async.handle_cancellation(() => handler(receipt.payload, receipt)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "PersistedQueue::take handler raised: \{@debug.to_string(err)}",
            location: "PersistedQueue::take",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("PersistedQueue::take handler cancelled"),
      )
  }
  if remote is Some(r) {
    return remote_finish_take(r, receipt, res, on_store_error)
  }
  // An uninterruptible handler can finish after its `take` was interrupted. Effect
  // closes the take scope with that interrupt, so a successful handler still
  // releases the element (without counting the attempt) and the take is interrupted.
  let res = match res {
    Success(_) if @async.is_being_cancelled() =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("PersistedQueue::take interrupted"),
      )
    other => other
  }
  match res {
    Success(v) => {
      let ack_out = @async.protect_from_cancel(() => self.ack(receipt.id)) catch {
        _ => @Concurrent.Outcome::Success(true)
      }
      match ack_out {
        Success(_) => @Concurrent.Outcome::Success(Some(v))
        Failure(e) => @Concurrent.Outcome::Failure(on_store_error(e))
        FailureWithCleanup(e, cfs) =>
          @Concurrent.Outcome::FailureWithCleanup(on_store_error(e), cfs)
        Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
        InterruptedWithCleanup(r, cfs) =>
          @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
        Defect(d) => @Concurrent.Outcome::Defect(d)
      }
    }
    Failure(e) => {
      ignore(
        @async.protect_from_cancel(() => {
          self.nack(receipt.id, requeue=true, delay=retry_delay)
        }) catch {
          _ => @Concurrent.Outcome::Success(true)
        },
      )
      if @async.is_being_cancelled() {
        @Concurrent.Outcome::Interrupted(
          UserRequested("PersistedQueue::take interrupted"),
        )
      } else {
        @Concurrent.Outcome::Failure(e)
      }
    }
    FailureWithCleanup(e, cfs) => {
      ignore(
        @async.protect_from_cancel(() => {
          self.nack(receipt.id, requeue=true, delay=retry_delay)
        }) catch {
          _ => @Concurrent.Outcome::Success(true)
        },
      )
      if @async.is_being_cancelled() {
        @Concurrent.Outcome::Interrupted(
          UserRequested("PersistedQueue::take interrupted"),
        )
      } else {
        @Concurrent.Outcome::FailureWithCleanup(e, cfs)
      }
    }
    Interrupted(r) => {
      ignore(
        @async.protect_from_cancel(() => self.release_interrupted(receipt.id)) catch {
          _ => @Concurrent.Outcome::Success(true)
        },
      )
      @Concurrent.Outcome::Interrupted(r)
    }
    InterruptedWithCleanup(r, cfs) => {
      ignore(
        @async.protect_from_cancel(() => self.release_interrupted(receipt.id)) catch {
          _ => @Concurrent.Outcome::Success(true)
        },
      )
      @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
    }
    Defect(d) => {
      let is_dl = d.location == "PersistedQueue::dead_letter" ||
        d.message.has_prefix("PersistedQueue::DeadLetter")
      ignore(
        @async.protect_from_cancel(() => {
          self.nack(receipt.id, requeue=!is_dl, delay=retry_delay)
        }) catch {
          _ => @Concurrent.Outcome::Success(true)
        },
      )
      if @async.is_being_cancelled() {
        @Concurrent.Outcome::Interrupted(
          UserRequested("PersistedQueue::take interrupted"),
        )
      } else {
        @Concurrent.Outcome::Defect(d)
      }
    }
  }
}

///|
/// Build a scoped `@Layer.Layer[StoreError]` that opens a `PersistedQueue[A]`
/// backed by `store` and shuts it down cleanly on scope exit.
pub fn[A] PersistedQueue::layer(
  tag~ : @Layer.ServiceTag[PersistedQueue[A]],
  store~ : KeyValueStore,
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, String],
  prefix~ : String = "queue:",
  max_attempts~ : Int32 = 3,
) -> @Layer.Layer[StoreError] {
  @Layer.Layer::scoped(
    tag,
    async fn(_ctx) {
      PersistedQueue::open(store~, encode~, decode~, prefix~, max_attempts~)
    },
    (q, _status) => {
      q.shutdown()
      Ok(())
    },
  )
}

///|
/// Construct a `@Concurrent.Cause[E]` carrying the canonical `PersistedQueue` dead-letter
/// signal recognized by `PersistedQueue::is_dead_letter_cause` and `PersistedQueue::take`.
pub fn[E] PersistedQueue::dead_letter_cause(
  reason~ : String = "dead-letter",
) -> @Concurrent.Cause[E] {
  @Concurrent.Cause::die({
    message: "PersistedQueue::DeadLetter: \{reason}",
    location: "PersistedQueue::dead_letter",
  })
}

///|
/// Return `true` when `cause` carries a `PersistedQueue` dead-letter signal
/// (Effect `PersistedQueue.isDeadLetterCause` parity).
pub fn[E] PersistedQueue::is_dead_letter_cause(
  cause : @Concurrent.Cause[E],
) -> Bool {
  for defect in cause.all_defects() {
    if defect.location == "PersistedQueue::dead_letter" ||
      defect.message.has_prefix("PersistedQueue::DeadLetter") {
      return true
    }
  }
  false
}

///|
/// Reusable factory bound to a `KeyValueStore` for opening named `PersistedQueue[A]`
/// instances sharing the same backing store (Effect `PersistedQueue.makeFactory` parity).
pub struct PersistedQueueFactory {
  priv store : KeyValueStore
  priv queue_store : PersistedQueueStore?
}

///|
let persisted_queue_factory_service_tag : @Layer.ServiceTag[
  PersistedQueueFactory,
] = @Layer.ServiceTag::new(
  "opraying/concurrent/Persistence/PersistedQueueFactory",
)

///|
/// Return the canonical `@Layer.ServiceTag[PersistedQueueFactory]` used by
/// `PersistedQueue::layer_store_memory`.
pub fn PersistedQueueFactory::tag() -> @Layer.ServiceTag[PersistedQueueFactory] {
  persisted_queue_factory_service_tag
}

///|
/// Build a `@Layer.Layer[E]` providing an in-memory `PersistedQueueFactory`
/// backed by a fresh `KeyValueStore::memory()` (Effect `PersistedQueue.layerStoreMemory` parity).
pub fn[E] PersistedQueue::layer_store_memory(
  tag? : @Layer.ServiceTag[PersistedQueueFactory],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(persisted_queue_factory_service_tag)
  @Layer.Layer::sync(resolved, () => {
    PersistedQueue::make_factory(KeyValueStore::memory())
  })
}

///|
/// Create a `PersistedQueueFactory` backed by `store` (Effect `PersistedQueue.makeFactory` parity).
pub fn PersistedQueue::make_factory(
  store : KeyValueStore,
) -> PersistedQueueFactory {
  { store, queue_store: None, }
}

///|
/// Open a named `PersistedQueue[A]` using this factory's `KeyValueStore`, or, for a
/// factory from `PersistedQueue::make_factory_from_store`, a handle on its shared
/// `PersistedQueueStore` (see `PersistedQueue::from_store`; `retry_delay` applies
/// only there, and defaults to `persisted_queue_default_retry_delay`).
pub async fn[A] PersistedQueueFactory::open(
  self : PersistedQueueFactory,
  name~ : String,
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, String],
  max_attempts~ : Int32 = 3,
  visibility_timeout? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
  async_clock? : @Async.AsyncClock,
  retry_delay? : (Int32) -> @Concurrent.Duration,
) -> @Concurrent.Outcome[PersistedQueue[A], StoreError] noraise {
  if self.queue_store is Some(queue_store) {
    return Success(
      PersistedQueue::from_store(
        queue_store,
        name~,
        encode~,
        decode~,
        max_attempts~,
        retry_delay=retry_delay.unwrap_or(persisted_queue_default_retry_delay),
        clock~,
        async_clock?,
      ),
    )
  }
  PersistedQueue::open(
    store=self.store,
    encode~,
    decode~,
    prefix="queue:\{name}:",
    max_attempts~,
    visibility_timeout?,
    clock~,
    async_clock?,
  )
}

///|
/// Build a `@Layer.Layer[StoreError]` that performs `PersistedQueue` cleanup
/// (`cleanup(time_to_live?, failed_time_to_live?)` — requeuing expired unacked items
/// without disturbing live active `take` handlers, and pruning expired completed/dead-letter
/// records) on startup (when `run_immediately` is `true`), periodically every `interval`
/// on `clock` when a background `group` is provided, and once more on scope shutdown
/// (Effect `PersistedQueue.layerCleanup` parity).
pub fn[A] PersistedQueue::layer_cleanup(
  queue : PersistedQueue[A],
  interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(60L),
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
  group? : @async.TaskGroup,
  run_immediately~ : Bool = true,
  time_to_live? : @Concurrent.Duration,
  failed_time_to_live? : @Concurrent.Duration,
) -> @Layer.Layer[StoreError] {
  @Layer.Layer::effect_discard(async fn(_ctx, scope) {
    if run_immediately {
      match queue.cleanup(time_to_live?, failed_time_to_live?) {
        Success(_) => ()
        Failure(e) => return @Concurrent.Outcome::Failure(e)
        FailureWithCleanup(e, cs) =>
          return @Concurrent.Outcome::FailureWithCleanup(e, cs)
        Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
        InterruptedWithCleanup(r, cs) =>
          return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
        Defect(d) => return @Concurrent.Outcome::Defect(d)
      }
    }
    if group is Some(g) {
      let stopped : Ref[Bool] = { val: false, }
      ignore(
        @Async.Fiber::fork_in(g, scope, async fn() -> @Concurrent.Exit[
          Unit,
          StoreError,
        ] {
          for ;; {
            if stopped.val || queue.is_shutdown() {
              return @Concurrent.Exit::succeed(())
            }
            if !clock.sleep(interval) {
              return @Concurrent.Exit::succeed(())
            }
            if stopped.val || queue.is_shutdown() {
              return @Concurrent.Exit::succeed(())
            }
            ignore(queue.cleanup(time_to_live?, failed_time_to_live?))
          }
        }),
      )
      ignore(
        scope.add_finalizer("PersistedQueue::layer_cleanup", fn(_status) {
          stopped.val = true
          Ok(())
        }),
      )
    } else {
      ignore(
        scope.add_finalizer("PersistedQueue::layer_cleanup", async fn(_status) {
          ignore(queue.cleanup(time_to_live?, failed_time_to_live?))
          Ok(())
        }),
      )
    }
    @Concurrent.Outcome::Success(())
  })
}
