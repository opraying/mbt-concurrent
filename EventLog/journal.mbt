/// - **Overlay**: raii-async — Append-only `EventJournal` supporting in-memory and `@Persistence.KeyValueStore` backends with live `@Stream.Stream` change notifications.

///|
/// Immutable event record persisted inside an `EventJournal`.
#derive(Eq, @debug.Debug)
pub(all) struct EventEntry {
  id : Int64
  event : String
  primary_key : String
  payload : @json.Json
  created_at_ms : Int64
}

///|
pub impl Show for EventEntry with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend EventEntry with Show::{output, to_string}

///|
fn parse_i64_str(s : String) -> Int64? {
  let len = s.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  if s[0] == '-' {
    neg = true
    idx = 1
  } else if s[0] == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let mut acc = 0L
  while idx < len {
    let ch = s[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    idx = idx + 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn encode_entry(e : EventEntry) -> @json.Json {
  let obj : Map[String, @json.Json] = Map([])
  obj["id"] = @json.Json::string(e.id.to_string())
  obj["event"] = @json.Json::string(e.event)
  obj["primary_key"] = @json.Json::string(e.primary_key)
  obj["payload"] = e.payload
  obj["created_at_ms"] = @json.Json::string(e.created_at_ms.to_string())
  @json.Json::object(obj)
}

///|
fn decode_entry(j : @json.Json) -> Result[EventEntry, @Persistence.StoreError] {
  match j {
    @json.Json::Object(obj) => {
      let id = match obj.get("id") {
        Some(@json.Json::String(s)) =>
          match parse_i64_str(s) {
            Some(v) => v
            None =>
              return Err(
                @Persistence.StoreError::CodecError("invalid EventEntry id"),
              )
          }
        Some(@json.Json::Number(d, ..)) => d.to_int64()
        _ =>
          return Err(
            @Persistence.StoreError::CodecError("missing EventEntry id"),
          )
      }
      let event = match obj.get("event") {
        Some(@json.Json::String(s)) => s
        _ =>
          return Err(
            @Persistence.StoreError::CodecError("missing EventEntry event"),
          )
      }
      let primary_key = match obj.get("primary_key") {
        Some(@json.Json::String(s)) => s
        _ => ""
      }
      let payload = match obj.get("payload") {
        Some(p) => p
        None => @json.Json::null()
      }
      let created_at_ms = match obj.get("created_at_ms") {
        Some(@json.Json::String(s)) => parse_i64_str(s).unwrap_or(0L)
        Some(@json.Json::Number(d, ..)) => d.to_int64()
        _ => 0L
      }
      Ok({ id, event, primary_key, payload, created_at_ms, })
    }
    _ =>
      Err(
        @Persistence.StoreError::CodecError("expected EventEntry JSON object"),
      )
  }
}

///|
fn encode_journal_blob(seq : Int64, entries : ArrayView[EventEntry]) -> String {
  let arr : Array[@json.Json] = Array(capacity=entries.length())
  for e in entries {
    arr.push(encode_entry(e))
  }
  let obj : Map[String, @json.Json] = Map([])
  obj["seq"] = @json.Json::string(seq.to_string())
  obj["entries"] = @json.Json::array(arr)
  @json.Json::object(obj).stringify()
}

///|
fn decode_journal_blob(
  raw : String,
) -> Result[(Int64, Array[EventEntry]), @Persistence.StoreError] {
  let parsed = @json.parse(raw) catch {
    err =>
      return Err(
        @Persistence.StoreError::CodecError(
          "EventJournal invalid JSON: \{@debug.to_string(err)}",
        ),
      )
  }
  match parsed {
    @json.Json::Object(obj) => {
      let seq = match obj.get("seq") {
        Some(@json.Json::String(s)) => parse_i64_str(s).unwrap_or(0L)
        Some(@json.Json::Number(d, ..)) => d.to_int64()
        _ => 0L
      }
      let out : Array[EventEntry] = []
      match obj.get("entries") {
        Some(@json.Json::Array(arr)) =>
          for item in arr {
            match decode_entry(item) {
              Ok(e) => out.push(e)
              Err(err) => return Err(err)
            }
          }
        _ => ()
      }
      Ok((seq, out))
    }
    _ =>
      Err(
        @Persistence.StoreError::CodecError("EventJournal expected JSON object"),
      )
  }
}

///|
/// Append-only event journal supporting both in-memory and `@Persistence.KeyValueStore`
/// durable persistence, atomic compaction, and live `@Stream.Stream` change subscriptions.
pub struct EventJournal {
  priv store : @Persistence.KeyValueStore?
  priv blob_key : String
  priv mut mem_seq : Int64
  priv mut mem_entries : Array[EventEntry]
  priv pubsub : @State.BackpressurePubSub[EventEntry]
  priv mutex : @async.Mutex
}

///|
/// Construct an in-memory `EventJournal`.
pub fn EventJournal::memory(pubsub_capacity~ : Int32 = 256) -> EventJournal {
  let cap = if pubsub_capacity < 1 { 1 } else { pubsub_capacity }
  {
    store: None,
    blob_key: "",
    mem_seq: 0L,
    mem_entries: [],
    pubsub: @State.BackpressurePubSub::sliding(cap),
    mutex: @async.Mutex(),
  }
}

///|
/// Construct a durable `EventJournal` backed by `store` under `prefix`.
pub fn EventJournal::backed_by_kv(
  store : @Persistence.KeyValueStore,
  prefix~ : String = "event_journal:",
  pubsub_capacity~ : Int32 = 256,
) -> EventJournal {
  let cap = if pubsub_capacity < 1 { 1 } else { pubsub_capacity }
  {
    store: Some(store),
    blob_key: prefix + "blob",
    mem_seq: 0L,
    mem_entries: [],
    pubsub: @State.BackpressurePubSub::sliding(cap),
    mutex: @async.Mutex(),
  }
}

///|
async fn EventJournal::load_all(
  self : EventJournal,
) -> @Concurrent.Outcome[(Int64, Array[EventEntry]), @Persistence.StoreError] noraise {
  match self.store {
    None =>
      @Concurrent.Outcome::Success((self.mem_seq, self.mem_entries.copy()))
    Some(kv) =>
      match kv.get(self.blob_key) {
        Success(None) => @Concurrent.Outcome::Success((0L, []))
        Success(Some(raw)) =>
          match decode_journal_blob(raw) {
            Ok(pair) => @Concurrent.Outcome::Success(pair)
            Err(e) => @Concurrent.Outcome::Failure(e)
          }
        Failure(e) => @Concurrent.Outcome::Failure(e)
        FailureWithCleanup(e, cs) =>
          @Concurrent.Outcome::FailureWithCleanup(e, cs)
        Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
        InterruptedWithCleanup(r, cs) =>
          @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
        Defect(d) => @Concurrent.Outcome::Defect(d)
      }
  }
}

///|
async fn EventJournal::save_all(
  self : EventJournal,
  seq : Int64,
  entries : Array[EventEntry],
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  match self.store {
    None => {
      self.mem_seq = seq
      self.mem_entries = entries
      @Concurrent.Outcome::Success(())
    }
    Some(kv) => kv.set(self.blob_key, encode_journal_blob(seq, entries[:]))
  }
}

///|
/// Append a new event entry to this journal, publishing it to live `changes()` subscribers.
pub async fn EventJournal::write(
  self : EventJournal,
  event~ : String,
  primary_key~ : String,
  payload~ : @json.Json,
  now_ms? : Int64,
) -> @Concurrent.Outcome[EventEntry, @Persistence.StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("EventJournal::write cancelled"),
    )
  }
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("EventJournal::write cancelled"),
    )
  }
  defer self.mutex.release()
  match self.load_all() {
    Success((seq, entries)) => {
      let next_id = seq + 1L
      let ts = now_ms.unwrap_or(@async.now())
      let entry : EventEntry = {
        id: next_id,
        event,
        primary_key,
        payload,
        created_at_ms: ts,
      }
      entries.push(entry)
      match self.save_all(next_id, entries) {
        Success(_) => {
          ignore(self.pubsub.try_publish(entry))
          @Concurrent.Outcome::Success(entry)
        }
        Failure(e) => @Concurrent.Outcome::Failure(e)
        FailureWithCleanup(e, cs) =>
          @Concurrent.Outcome::FailureWithCleanup(e, cs)
        Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
        InterruptedWithCleanup(r, cs) =>
          @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
        Defect(d) => @Concurrent.Outcome::Defect(d)
      }
    }
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, cs) => @Concurrent.Outcome::FailureWithCleanup(e, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Return all entries currently persisted in this journal in ascending sequence order.
pub async fn EventJournal::entries(
  self : EventJournal,
) -> @Concurrent.Outcome[Array[EventEntry], @Persistence.StoreError] noraise {
  self.load_all().map(pair => pair.1)
}

///|
/// Return all entries with `entry.id > after_id` in ascending sequence order.
pub async fn EventJournal::entries_after(
  self : EventJournal,
  after_id : Int64,
) -> @Concurrent.Outcome[Array[EventEntry], @Persistence.StoreError] noraise {
  self
  .load_all()
  .map(pair => {
    let out : Array[EventEntry] = []
    for e in pair.1 {
      if e.id > after_id {
        out.push(e)
      }
    }
    out
  })
}

///|
/// Return the number of entries currently persisted in this journal.
pub async fn EventJournal::size(
  self : EventJournal,
) -> @Concurrent.Outcome[Int32, @Persistence.StoreError] noraise {
  self.load_all().map(pair => pair.1.length())
}

///|
/// Atomically compact the journal using `compactor`, preserving the monotonic sequence counter
/// and returning the number of entries removed (`before - after`).
pub async fn EventJournal::compact(
  self : EventJournal,
  compactor : (ArrayView[EventEntry]) -> Array[EventEntry],
) -> @Concurrent.Outcome[Int32, @Persistence.StoreError] noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("EventJournal::compact cancelled"),
    )
  }
  defer self.mutex.release()
  match self.load_all() {
    Success((seq, entries)) => {
      let before = entries.length()
      let compacted = compactor(entries[:])
      let removed = before - compacted.length()
      self
      .save_all(seq, compacted)
      .map(_ => if removed < 0 { 0 } else { removed })
    }
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, cs) => @Concurrent.Outcome::FailureWithCleanup(e, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Return a live scoped `@Stream.Stream` of all newly appended `EventEntry` records.
pub fn EventJournal::changes(
  self : EventJournal,
) -> @Stream.Stream[EventEntry, Unit] {
  @Stream.Stream::from_backpressure_pubsub(self.pubsub)
}

///|
/// Return the number of active live `changes()` subscribers attached to this journal.
pub fn EventJournal::subscriber_count(self : EventJournal) -> Int32 {
  self.pubsub.subscriber_count()
}

///|
/// Clear all entries from this journal and reset its sequence counter to `0L`.
pub async fn EventJournal::clear(
  self : EventJournal,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("EventJournal::clear cancelled"),
    )
  }
  defer self.mutex.release()
  self.save_all(0L, [])
}
