/// - **Overlay**: persistence — `TodoStore`: todo CRUD, id allocation, schema migrations and seeding over a `KeyValueStore`.

///|
/// Schema version written by `TodoStore::migrate`. `serve` reports not-ready
/// (`/readyz` 503) until the store is at this version.
pub let current_schema_version : Int32 = 2

///|
let todo_prefix : String = "todo."

///|
let meta_schema_version : String = "meta.schema_version"

///|
let meta_next_id : String = "meta.next_id"

///|
/// Todo repository over any `@Persistence.KeyValueStore` (file system in
/// production, memory in tests). Records are JSON documents encoded with
/// `Todo::schema()` under `todo.<id>`; ids come from an atomic counter.
pub struct TodoStore {
  priv kv : @Persistence.KeyValueStore
  priv todos : @Persistence.TypedKeyValueStore[Todo]
  priv clock : @Async.AsyncClock
  /// Serialises id allocation inside this process (see `next_id`).
  priv id_lock : @async.Mutex
}

///|
/// Wrap `kv` as a todo store. `clock` stamps `created_at_ms` (live by default).
pub fn TodoStore::make(
  kv : @Persistence.KeyValueStore,
  clock? : @Async.AsyncClock,
) -> TodoStore {
  {
    kv,
    todos: kv.prefix_view(todo_prefix).to_schema_store(Todo::schema()),
    clock: clock.unwrap_or(@Async.AsyncClock::live()),
    id_lock: @async.Mutex(),
  }
}

///|
/// Service tag of the store in the application `@Layer.Context`.
pub fn TodoStore::tag() -> @Layer.ServiceTag[TodoStore] {
  todo_store_tag
}

///|
let todo_store_tag : @Layer.ServiceTag[TodoStore] = @Layer.ServiceTag::new(
  "examples/todo/TodoStore",
)

///|
fn store_error(op : String, e : @Persistence.StoreError) -> TodoError {
  Unavailable("\{op}: \{e}")
}

///|
/// Lift a store outcome into a `TodoError` outcome.
fn[A] lift(
  op : String,
  out : @Concurrent.Outcome[A, @Persistence.StoreError],
) -> @Concurrent.Outcome[A, TodoError] {
  out.map_error(e => store_error(op, e))
}

///|
/// Re-type a non-success outcome (failure, interruption or defect) so it can be
/// returned from a function with another success type. Must not be called on
/// `Success`.
fn[A, B, E] forward(o : @Concurrent.Outcome[A, E]) -> @Concurrent.Outcome[B, E] {
  match o {
    Success(_) => abort("forward: called on Success")
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
fn parse_int_or(s : String, default : Int32) -> Int32 {
  if s.is_empty() || s.length() > 9 {
    return default
  }
  let mut n = 0
  for c in s {
    guard c >= '0' && c <= '9' else { return default }
    n = n * 10 + (c.to_int() - '0'.to_int())
  }
  n
}

///|
/// Stored schema version (`0` for a store that was never migrated).
pub async fn TodoStore::schema_version(
  self : TodoStore,
) -> @Concurrent.Outcome[Int32, TodoError] noraise {
  lift("schema_version", self.kv.get(meta_schema_version)).map(v => {
    match v {
      Some(s) => parse_int_or(s, 0)
      None => 0
    }
  })
}

///|
/// Cheap liveness probe of the backing store (one read).
pub async fn TodoStore::ping(
  self : TodoStore,
) -> @Concurrent.Outcome[Unit, TodoError] noraise {
  lift("ping", self.kv.has(meta_schema_version)).map(_ => ())
}

///|
/// Parse a todo id out of a `todo.<id>` key suffix.
fn key_id(key : String) -> Int32? {
  let id = parse_int_or(key, -1)
  if id > 0 {
    Some(id)
  } else {
    None
  }
}

///|
/// Bring the store to `current_schema_version` and return the versions that
/// were applied (empty when already current). Each step is idempotent, so an
/// interrupted migration is simply run again.
///
/// - v1: initialise `meta.next_id` above the largest existing id.
/// - v2: backfill `created_at_ms = 0` on legacy records written without it.
pub async fn TodoStore::migrate(
  self : TodoStore,
) -> @Concurrent.Outcome[Array[Int32], TodoError] noraise {
  let from = match self.schema_version() {
    Success(v) => v
    other => return forward(other)
  }
  let applied : Array[Int32] = []
  let raw = self.kv.prefix_view(todo_prefix)
  let keys = match lift("migrate.keys", raw.keys()) {
    Success(ks) => ks
    other => return forward(other)
  }
  if from < 1 {
    let mut max_id = 0
    for k in keys {
      if key_id(k) is Some(id) && id > max_id {
        max_id = id
      }
    }
    match
      lift(
        "migrate.v1",
        self.kv.modify_atomic(meta_next_id, cur => {
          let n = match cur {
            Some(s) => parse_int_or(s, 0)
            None => 0
          }
          Some((if n > max_id { n } else { max_id }).to_string())
        }),
      ) {
      Success(_) => ()
      other => return forward(other)
    }
    applied.push(1)
  }
  if from < 2 {
    for k in keys {
      let fixed = raw.modify_atomic(k, cur => {
        guard cur is Some(text) else { return None }
        let parsed = @json.parse(text) catch { _ => return cur }
        guard parsed is Object(obj) else { return cur }
        if obj.contains("created_at_ms") {
          return cur
        }
        obj["created_at_ms"] = Json::number(0)
        Some(Json::object(obj).stringify())
      })
      match lift("migrate.v2", fixed) {
        Success(_) => ()
        other => return forward(other)
      }
    }
    applied.push(2)
  }
  if applied.is_empty() {
    return Success(applied)
  }
  lift(
    "migrate.version",
    self.kv.set(meta_schema_version, current_schema_version.to_string()),
  ).map(_ => applied)
}

///|
/// Allocate the next todo id (atomic across fibers and processes).
///
/// Every create updates the same `meta.next_id` key. The file-system store
/// guards a key with a lock file that waiters poll with backoff, so N
/// concurrent creates in one process would poll each other's lock, and the
/// unlucky ones wait for hundreds of milliseconds (docs/PERFORMANCE.md). A
/// FIFO in-process mutex queues them instead; the lock file still guards
/// against other processes (`todo seed` next to a running server).
async fn TodoStore::next_id(
  self : TodoStore,
) -> @Concurrent.Outcome[Int32, TodoError] noraise {
  self.id_lock.acquire()
  defer self.id_lock.release()
  lift(
    "next_id",
    self.kv.modify_atomic(meta_next_id, cur => {
      let n = match cur {
        Some(s) => parse_int_or(s, 0)
        None => 0
      }
      Some((n + 1).to_string())
    }),
  ).map(v => parse_int_or(v.unwrap_or("0"), 0))
}

///|
/// All todos ordered by id, filtered by `query.done` and truncated to
/// `query.limit` when set.
pub async fn TodoStore::list(
  self : TodoStore,
  query~ : TodoQuery = { done: None, limit: None, },
) -> @Concurrent.Outcome[Array[Todo], TodoError] noraise {
  let keys = match lift("list.keys", self.todos.keys()) {
    Success(ks) => ks
    other => return forward(other)
  }
  let ids : Array[Int32] = []
  for k in keys {
    if key_id(k) is Some(id) {
      ids.push(id)
    }
  }
  ids.sort()
  let out : Array[Todo] = []
  for id in ids {
    if query.limit is Some(limit) && out.length() >= limit {
      break
    }
    match lift("list.get", self.todos.get(id.to_string())) {
      Success(Some(todo)) =>
        if query.done is Some(want) && todo.done != want {
          continue
        } else {
          out.push(todo)
        }
      // removed concurrently between keys() and get()
      Success(None) => ()
      other => return forward(other)
    }
  }
  Success(out)
}

///|
/// The todo with `id`, or `NotFound(id)`.
pub async fn TodoStore::get(
  self : TodoStore,
  id : Int32,
) -> @Concurrent.Outcome[Todo, TodoError] noraise {
  match lift("get", self.todos.get(id.to_string())) {
    Success(Some(todo)) => Success(todo)
    Success(None) => Failure(NotFound(id))
    other => forward(other)
  }
}

///|
/// Create a todo from a validated payload.
pub async fn TodoStore::create(
  self : TodoStore,
  input : NewTodo,
) -> @Concurrent.Outcome[Todo, TodoError] noraise {
  let id = match self.next_id() {
    Success(id) => id
    other => return forward(other)
  }
  let todo : Todo = {
    id,
    title: input.title,
    done: false,
    created_at_ms: self.clock.now_ms(),
  }
  lift("create", self.todos.set(id.to_string(), todo)).map(_ => todo)
}

///|
/// Apply `patch` to the todo with `id` atomically (compare-and-set), or fail
/// with `NotFound(id)`.
pub async fn TodoStore::update(
  self : TodoStore,
  id : Int32,
  patch : TodoPatch,
) -> @Concurrent.Outcome[Todo, TodoError] noraise {
  let out = self.todos.modify_atomic(id.to_string(), cur => {
    match cur {
      None => None
      Some(t) =>
        Some({
          ..t,
          title: patch.title.unwrap_or(t.title),
          done: patch.done.unwrap_or(t.done),
        })
    }
  })
  match lift("update", out) {
    Success(Some(todo)) => Success(todo)
    Success(None) => Failure(NotFound(id))
    other => forward(other)
  }
}

///|
/// Delete the todo with `id`, or fail with `NotFound(id)`.
pub async fn TodoStore::delete(
  self : TodoStore,
  id : Int32,
) -> @Concurrent.Outcome[Unit, TodoError] noraise {
  match lift("delete", self.todos.remove(id.to_string())) {
    Success(true) => Success(())
    Success(false) => Failure(NotFound(id))
    other => forward(other)
  }
}

///|
/// Sample titles used by `seed`.
let seed_titles : Array[String] = [
  "Read the getting-started guide", "Write a Layer for the database", "Add a /readyz check",
  "Wire OTLP tracing", "Load test with scripts/bench-http.sh", "Ship it",
]

///|
/// Insert `count` sample todos and return them.
pub async fn TodoStore::seed(
  self : TodoStore,
  count : Int32,
) -> @Concurrent.Outcome[Array[Todo], TodoError] noraise {
  let out : Array[Todo] = []
  for i in 0..<count {
    let title = seed_titles[i % seed_titles.length()]
    match self.create({ title, }) {
      Success(t) => out.push(t)
      other => return forward(other)
    }
  }
  Success(out)
}
