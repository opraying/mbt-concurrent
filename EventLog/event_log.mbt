/// - **Overlay**: raii-async — Typed `EventDef`, `EventGroup`, and `EventLog` with handler dispatch, cursor replay, and per-key compaction.

///|
/// Typed event definition specifying wire name, JSON codec, and primary key extractor.
pub struct EventDef[A] {
  priv name_ : String
  priv encode_ : (A) -> @json.Json
  priv decode_ : (@json.Json) -> Result[A, String]
  priv primary_key_ : (A) -> String
}

///|
/// Construct a typed `EventDef[A]` for an `EventLog`.
#alias(new)
pub fn[A] EventDef::make(
  name~ : String,
  encode~ : (A) -> @json.Json,
  decode~ : (@json.Json) -> Result[A, String],
  primary_key? : (A) -> String,
) -> EventDef[A] {
  let pk = primary_key.unwrap_or(_ => "")
  { name_: name, encode_: encode, decode_: decode, primary_key_: pk, }
}

///|
/// Return the event type name.
pub fn[A] EventDef::name(self : EventDef[A]) -> String {
  self.name_
}

///|
/// Encode a typed payload into `@json.Json`.
pub fn[A] EventDef::encode(self : EventDef[A], value : A) -> @json.Json {
  (self.encode_)(value)
}

///|
/// Decode a `@json.Json` payload into `A`.
pub fn[A] EventDef::decode(
  self : EventDef[A],
  raw : @json.Json,
) -> Result[A, String] {
  (self.decode_)(raw)
}

///|
/// Extract the entity primary key from `value`.
pub fn[A] EventDef::primary_key(self : EventDef[A], value : A) -> String {
  (self.primary_key_)(value)
}

///|
/// Named schema registry grouping related `EventDef` names.
pub struct EventGroup {
  priv group_name : String
  priv event_names : Array[String]
}

///|
/// Construct an empty `EventGroup` with diagnostic `name`.
pub fn EventGroup::empty(name : String) -> EventGroup {
  { group_name: name, event_names: [], }
}

///|
/// Register `def`'s event name into a new `EventGroup` copy.
pub fn[A] EventGroup::add(self : EventGroup, def : EventDef[A]) -> EventGroup {
  let next = self.event_names.copy()
  next.push(def.name_)
  { group_name: self.group_name, event_names: next, }
}

///|
/// Return the group's diagnostic name.
pub fn EventGroup::name(self : EventGroup) -> String {
  self.group_name
}

///|
/// Return the list of registered event names in this `EventGroup`.
pub fn EventGroup::names(self : EventGroup) -> Array[String] {
  self.event_names.copy()
}

///|
/// Typed event sourcing log layered over an `EventJournal`, providing schema-validated
/// event emission, handler fan-out, cursor replay, per-key compaction, and live change streaming.
pub struct EventLog[E] {
  priv journal : EventJournal
  priv on_store_error : (@Persistence.StoreError) -> E
  priv on_decode_error : (String) -> E
  priv clock : @Async.AsyncClock
  priv handlers : Map[
    String,
    Array[async (EventEntry) -> @Concurrent.Outcome[Unit, E]],
  ]
  priv compactors : Map[String, (ArrayView[EventEntry]) -> Array[EventEntry]]
}

///|
/// Construct an `EventLog[E]` over `journal`.
#alias(new)
pub fn[E] EventLog::make(
  journal : EventJournal,
  on_store_error~ : (@Persistence.StoreError) -> E,
  on_decode_error~ : (String) -> E,
  clock? : @Async.AsyncClock,
) -> EventLog[E] {
  {
    journal,
    on_store_error,
    on_decode_error,
    clock: clock.unwrap_or(@Async.AsyncClock::live()),
    handlers: Map([]),
    compactors: Map([]),
  }
}

///|
/// Register a typed async handler invoked whenever an event matching `def` is emitted or replayed.
pub fn[A, E] EventLog::on_event(
  self : EventLog[E],
  def : EventDef[A],
  handler : async (A, EventEntry) -> @Concurrent.Outcome[Unit, E],
) -> EventLog[E] {
  let decode_err_fn = self.on_decode_error
  let wrapped : async (EventEntry) -> @Concurrent.Outcome[Unit, E] = async fn(
    entry,
  ) {
    match (def.decode_)(entry.payload) {
      Err(msg) => @Concurrent.Outcome::Failure(decode_err_fn(msg))
      Ok(val) =>
        match
          (@async.handle_cancellation(() => handler(val, entry)) catch {
            err =>
              Some(
                @Concurrent.Outcome::Defect({
                  message: "EventLog handler raised: \{@debug.to_string(err)}",
                  location: "EventLog::on_event",
                }),
              )
          }) {
          Some(out) => out
          None =>
            @Concurrent.Outcome::Interrupted(
              UserRequested("EventLog handler cancelled"),
            )
        }
    }
  }
  match self.handlers.get(def.name_) {
    Some(list) => list.push(wrapped)
    None => self.handlers[def.name_] = [wrapped]
  }
  self
}

///|
/// Register a per-key compaction function for all entries sharing `event_name` and the same `primary_key`.
pub fn[E] EventLog::register_key_compactor(
  self : EventLog[E],
  event_name : String,
  compactor : (ArrayView[EventEntry]) -> Array[EventEntry],
) -> EventLog[E] {
  self.compactors[event_name] = compactor
  self
}

///|
async fn[E] EventLog::dispatch_entry(
  self : EventLog[E],
  entry : EventEntry,
) -> @Concurrent.Outcome[Unit, E] noraise {
  match self.handlers.get(entry.event) {
    None => @Concurrent.Outcome::Success(())
    Some(list) => {
      for h in list {
        let out = match
          (@async.handle_cancellation(() => h(entry)) catch {
            err =>
              Some(
                @Concurrent.Outcome::Defect({
                  message: "EventLog::dispatch_entry raised: \{@debug.to_string(err)}",
                  location: "EventLog::dispatch_entry",
                }),
              )
          }) {
          Some(o) => o
          None =>
            @Concurrent.Outcome::Interrupted(
              UserRequested("EventLog::dispatch_entry cancelled"),
            )
        }
        if !out.is_success() {
          return out
        }
      }
      @Concurrent.Outcome::Success(())
    }
  }
}

///|
/// Persist a typed event `payload` into the backing journal and invoke all registered handlers.
pub async fn[A, E] EventLog::emit(
  self : EventLog[E],
  def : EventDef[A],
  payload : A,
) -> @Concurrent.Outcome[EventEntry, E] noraise {
  let encoded = (def.encode_)(payload)
  let pk = (def.primary_key_)(payload)
  let now = self.clock.now_ms()
  match
    self.journal.write(
      event=def.name_,
      primary_key=pk,
      payload=encoded,
      now_ms=now,
    ) {
    Success(entry) =>
      match self.dispatch_entry(entry) {
        Success(_) => @Concurrent.Outcome::Success(entry)
        Failure(e) => @Concurrent.Outcome::Failure(e)
        FailureWithCleanup(e, cs) =>
          @Concurrent.Outcome::FailureWithCleanup(e, cs)
        Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
        InterruptedWithCleanup(r, cs) =>
          @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
        Defect(d) => @Concurrent.Outcome::Defect(d)
      }
    Failure(se) => @Concurrent.Outcome::Failure((self.on_store_error)(se))
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup((self.on_store_error)(se), cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Replay all persisted entries with `id > after_id` through registered handlers in order,
/// returning the number of replayed entries.
pub async fn[E] EventLog::replay_from(
  self : EventLog[E],
  after_id~ : Int64 = 0L,
) -> @Concurrent.Outcome[Int32, E] noraise {
  match self.journal.entries_after(after_id) {
    Success(entries) => {
      let mut count = 0
      for e in entries {
        match self.dispatch_entry(e) {
          Success(_) => count = count + 1
          Failure(err) => return @Concurrent.Outcome::Failure(err)
          FailureWithCleanup(err, cs) =>
            return @Concurrent.Outcome::FailureWithCleanup(err, cs)
          Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
          InterruptedWithCleanup(r, cs) =>
            return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
          Defect(d) => return @Concurrent.Outcome::Defect(d)
        }
      }
      @Concurrent.Outcome::Success(count)
    }
    Failure(se) => @Concurrent.Outcome::Failure((self.on_store_error)(se))
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup((self.on_store_error)(se), cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Run all registered per-key compactors over the backing journal, returning the count of removed entries.
pub async fn[E] EventLog::compact_by_key(
  self : EventLog[E],
) -> @Concurrent.Outcome[Int32, E] noraise {
  let compactors = self.compactors
  self.journal
  .compact(all_entries => {
    let groups : Map[String, Array[EventEntry]] = Map([])
    let order : Array[String] = []
    let passthrough : Array[EventEntry] = []
    for e in all_entries {
      if compactors.contains(e.event) {
        let gkey = e.event + "\u{0000}" + e.primary_key
        match groups.get(gkey) {
          Some(arr) => arr.push(e)
          None => {
            groups[gkey] = [e]
            order.push(gkey)
          }
        }
      } else {
        passthrough.push(e)
      }
    }
    let merged : Array[EventEntry] = passthrough
    for gkey in order {
      match groups.get(gkey) {
        Some(arr) if !arr.is_empty() =>
          match compactors.get(arr[0].event) {
            Some(cfn) => {
              let kept = cfn(arr[:])
              for item in kept {
                merged.push(item)
              }
            }
            None =>
              for item in arr {
                merged.push(item)
              }
          }
        _ => ()
      }
    }
    merged.sort_by((a, b) => a.id.compare(b.id))
    merged
  })
  .map_error(self.on_store_error)
}

///|
/// Return all entries currently stored in the backing `EventJournal`.
pub async fn[E] EventLog::entries(
  self : EventLog[E],
) -> @Concurrent.Outcome[Array[EventEntry], E] noraise {
  self.journal.entries().map_error(self.on_store_error)
}

///|
/// Return a live scoped `@Stream.Stream` of all newly appended `EventEntry` records.
pub fn[E] EventLog::changes(
  self : EventLog[E],
) -> @Stream.Stream[EventEntry, Unit] {
  self.journal.changes()
}
