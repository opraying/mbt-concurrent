///|
fn[A, E : Show] expect_ok(o : @Concurrent.Outcome[A, E]) -> A raise {
  match o {
    Success(a) => a
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("expected Success, got Failure(\{e})")
    Interrupted(r) | InterruptedWithCleanup(r, _) =>
      fail("expected Success, got Interrupted(\{r})")
    Defect(d) => fail("expected Success, got Defect(\{d.message})")
  }
}

///|
fn[A, E] expect_err(o : @Concurrent.Outcome[A, E]) -> E raise {
  match o {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure")
  }
}

///|
/// In-memory harness: the real router + middleware over a memory store, a
/// deterministic clock and an in-memory log sink.
struct Harness {
  kv : @Persistence.KeyValueStore
  store : @todo.TodoStore
  logs : @Observe.InMemoryLogSink
  state : @todo.ServingState
  client : @Http.HttpClient
  typed : @HttpApi.HttpApiClient
  api : @todo.TodoApi
}

///|
let base_url : String = "http://localhost"

///|
fn Harness::new() -> Harness {
  let kv = @Persistence.KeyValueStore::memory()
  let clock = @Async.AsyncClock::from_test_clock(
    @Concurrent.TestClock::new(start_ms=1700000000000L),
  )
  let store = @todo.TodoStore::make(kv, clock~)
  let (logger, logs) = @Observe.Logger::in_memory()
  let telemetry = @todo.Telemetry::make(logger, clock~)
  let state = @todo.ServingState::new()
  let client = @todo.http_router(store, telemetry, state)
    .use_middleware(telemetry.http_middleware())
    .to_client()
  let api = @todo.TodoApi::make()
  let typed = @HttpApi.HttpApiClient::make(api.api, client, base_url~)
  { kv, store, logs, state, client, typed, api, }
}

///|
test "config: defaults are loopback-only with bounded limits" {
  let c = @todo.AppConfig::defaults()
  assert_eq(c.host, "127.0.0.1")
  assert_eq(c.port, 8080)
  assert_eq(c.data_dir, ".todo-data")
  assert_eq(c.log_level, @Observe.LogLevel::Info)
  assert_eq(c.log_format, @todo.LogFormat::Json)
  assert_eq(c.max_body_size, 65536L)
  assert_eq(c.max_connections, 1024)
  assert_eq(c.shutdown_timeout, @Concurrent.Duration::seconds(10L))
  assert_eq(c.otlp_endpoint, None)
  assert_eq(c.otlp_protocol, "http/protobuf")
  assert_true(c.auto_migrate)
  let opts = c.server_options()
  assert_eq(opts.max_body_size, Some(65536L))
  assert_eq(opts.max_connections, Some(1024))
}

///|
test "config: environment overrides and validation" {
  let provider = @Config.ConfigProvider::from_entries([
    ("TODO_HOST", "0.0.0.0"),
    ("TODO_PORT", "9090"),
    ("TODO_LOG_LEVEL", "debug"),
    ("TODO_LOG_FORMAT", "logfmt"),
    ("TODO_MAX_BODY_SIZE", "1MiB"),
    ("TODO_SHUTDOWN_TIMEOUT", "3 seconds"),
    ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector:4318"),
    ("TODO_AUTO_MIGRATE", "false"),
  ])
  let c = match @todo.AppConfig::load(provider) {
    Ok(c) => c
    Err(e) => fail(e.pretty())
  }
  assert_eq(c.host, "0.0.0.0")
  assert_eq(c.port, 9090)
  assert_eq(c.log_level, @Observe.LogLevel::Debug)
  assert_eq(c.log_format, @todo.LogFormat::Logfmt)
  assert_eq(c.max_body_size, 1048576L)
  assert_eq(c.shutdown_timeout, @Concurrent.Duration::seconds(3L))
  assert_eq(c.otlp_endpoint, Some("http://collector:4318"))
  assert_false(c.auto_migrate)
  let bad_port = @todo.AppConfig::load(
    @Config.ConfigProvider::from_entries([("TODO_PORT", "70000")]),
  )
  assert_true(bad_port is Err(_))
  let bad_level = @todo.AppConfig::load(
    @Config.ConfigProvider::from_entries([("TODO_LOG_LEVEL", "loud")]),
  )
  assert_true(bad_level is Err(_))
  let bad_format = @todo.AppConfig::load(
    @Config.ConfigProvider::from_entries([("TODO_LOG_FORMAT", "xml")]),
  )
  assert_true(bad_format is Err(_))
}

///|
test "domain: schemas round-trip and validate titles" {
  let t : @todo.Todo = {
    id: 7,
    title: "write docs",
    done: true,
    created_at_ms: 1700000000000L,
  }
  let json = @todo.Todo::schema().encode(t)
  assert_eq(@todo.Todo::schema().decode(json), t)
  assert_true(@todo.NewTodo::schema().decode_result({ "title": "" }) is Err(_))
  let long = "x".repeat(@todo.max_title_length + 1)
  assert_true(
    @todo.NewTodo::schema().decode_result({ "title": Json::string(long) })
    is Err(_),
  )
  assert_true(@todo.NewTodo::schema().decode_result({ "title": 3 }) is Err(_))
  let e = @todo.TodoError::NotFound(4)
  let ej = @todo.TodoError::schema().encode(e)
  assert_eq(@todo.TodoError::schema().decode(ej), e)
  assert_eq(@todo.route_label("/todos/12"), "/todos/:id")
  assert_eq(@todo.route_label("/todos/12/x"), "other")
  assert_eq(@todo.route_label("/../etc/passwd"), "other")
}

///|
async test "store: CRUD, ordering, filters and not-found" {
  let h = Harness::new()
  assert_eq(expect_ok(h.store.migrate()), [1, 2])
  let a = expect_ok(h.store.create({ title: "a", }))
  let b = expect_ok(h.store.create({ title: "b", }))
  assert_eq(a.id, 1)
  assert_eq(b.id, 2)
  assert_eq(a.created_at_ms, 1700000000000L)
  let b2 = expect_ok(h.store.update(2, { title: None, done: Some(true), }))
  assert_eq(b2, { ..b, done: true, })
  assert_eq(expect_ok(h.store.list(query={ done: Some(true), limit: None, })), [
    b2,
  ])
  assert_eq(expect_ok(h.store.list(query={ done: None, limit: Some(1), })), [a])
  expect_ok(h.store.delete(1))
  assert_eq(expect_err(h.store.get(1)), @todo.TodoError::NotFound(1))
  assert_eq(expect_err(h.store.delete(1)), @todo.TodoError::NotFound(1))
  assert_eq(
    expect_err(h.store.update(1, { title: Some("x"), done: None, })),
    @todo.TodoError::NotFound(1),
  )
  // ids are never reused
  assert_eq(expect_ok(h.store.create({ title: "c", })).id, 3)
}

///|
async test "store: migrate upgrades legacy records and is idempotent" {
  let h = Harness::new()
  expect_ok(h.kv.set("todo.5", "{\"id\":5,\"title\":\"legacy\",\"done\":true}"))
  assert_eq(expect_ok(h.store.schema_version()), 0)
  // legacy records do not decode before the migration
  assert_true(expect_err(h.store.get(5)) is Unavailable(_))
  assert_eq(expect_ok(h.store.migrate()), [1, 2])
  assert_eq(expect_ok(h.store.schema_version()), @todo.current_schema_version)
  assert_eq(expect_ok(h.store.get(5)), {
    id: 5,
    title: "legacy",
    done: true,
    created_at_ms: 0L,
  })
  // v1 moved the id counter past the legacy id
  assert_eq(expect_ok(h.store.create({ title: "new", })).id, 6)
  assert_eq(expect_ok(h.store.migrate()), [])
}

///|
async test "http: typed CRUD through the HttpApi client" {
  let h = Harness::new()
  ignore(expect_ok(h.store.migrate()))
  let created = expect_ok(
    h.typed.call_with_payload(h.api.create_todo, { title: "buy milk", }),
  )
  assert_eq(created.id, 1)
  assert_eq(created.done, false)
  let fetched = expect_ok(h.typed.call_with_path(h.api.get_todo, 1))
  assert_eq(fetched, created)
  let updated = expect_ok(
    h.typed.call(h.api.update_todo, path=1, url_params=(), headers=(), payload={
      title: Some("buy oat milk"),
      done: Some(true),
    }),
  )
  assert_eq(updated.title, "buy oat milk")
  assert_true(updated.done)
  let listed = expect_ok(
    h.typed.call(
      h.api.list_todos,
      path=(),
      url_params={ done: Some(true), limit: None, },
      headers=(),
      payload=(),
    ),
  )
  assert_eq(listed, [updated])
  expect_ok(h.typed.call_with_path(h.api.delete_todo, 1))
  let missing = expect_err(h.typed.call_with_path(h.api.get_todo, 1))
  assert_true(missing is ApiError(status=404, error=NotFound(_)))
}

///|
async test "http: validation errors are 400 with a decode error body" {
  let h = Harness::new()
  ignore(expect_ok(h.store.migrate()))
  let empty = expect_ok(
    h.client.post(
      "\{base_url}/todos",
      body=@Http.HttpBody::json({ "title": "" }),
    ),
  )
  assert_eq(empty.status, 400)
  let wrong_type = expect_ok(
    h.client.post(
      "\{base_url}/todos",
      body=@Http.HttpBody::json({ "title": 1 }),
    ),
  )
  assert_eq(wrong_type.status, 400)
  let not_json = expect_ok(
    h.client.post(
      "\{base_url}/todos",
      body=@Http.HttpBody::text("{nope", content_type="application/json"),
    ),
  )
  assert_eq(not_json.status, 400)
  let bad_id = expect_ok(h.client.get("\{base_url}/todos/abc"))
  assert_eq(bad_id.status, 400)
  let bad_limit = expect_ok(h.client.get("\{base_url}/todos?limit=0"))
  assert_eq(bad_limit.status, 400)
  let unknown = expect_ok(h.client.get("\{base_url}/nope"))
  assert_eq(unknown.status, 404)
  // nothing was written
  assert_eq(expect_ok(h.store.list()), [])
}

///|
async test "http: health, readiness and drain" {
  let h = Harness::new()
  let health = expect_ok(h.typed.call_empty(h.api.health))
  assert_eq(health.status, "ok")
  // not migrated yet: not ready
  let before = expect_err(h.typed.call_empty(h.api.ready))
  assert_true(before is ApiError(status=503, ..))
  ignore(expect_ok(h.store.migrate()))
  let ready = expect_ok(h.typed.call_empty(h.api.ready))
  assert_eq(ready.status, "ready")
  assert_eq(ready.checks.get("store"), Some("ok"))
  h.state.start_draining()
  let draining = expect_err(h.typed.call_empty(h.api.ready))
  assert_true(draining is ApiError(status=503, ..))
  // liveness stays up while draining
  assert_eq(expect_ok(h.typed.call_empty(h.api.health)).status, "ok")
}

///|
async test "http: prometheus metrics and structured access log" {
  let h = Harness::new()
  ignore(expect_ok(h.store.migrate()))
  ignore(
    expect_ok(h.typed.call_with_payload(h.api.create_todo, { title: "m", })),
  )
  ignore(h.typed.call_with_path(h.api.get_todo, 1))
  ignore(h.typed.call_with_path(h.api.get_todo, 99))
  let resp = expect_ok(h.client.get("\{base_url}/metrics"))
  assert_eq(resp.status, 200)
  let text = expect_ok(resp.text())
  assert_true(text.contains("http_requests_total"))
  assert_true(text.contains("http_request_duration_seconds_bucket"))
  assert_true(text.contains("route=\"/todos/:id\""))
  assert_true(text.contains("status=\"404\""))
  assert_true(text.contains("status=\"201\""))
  // the access log has one entry per API request, none for /metrics
  let messages = h.logs.entries().map(e => e.message)
  assert_true(messages.contains("todo created"))
  let access = h.logs
    .entries()
    .filter(e => e.annotations.iter().any(kv => kv.0 == "http.status"))
  assert_true(access.length() >= 3)
  let openapi = expect_ok(h.client.get("\{base_url}/openapi.json"))
  assert_eq(openapi.status, 200)
  assert_true(expect_ok(openapi.text()).contains("createTodo"))
}

///|
async test "rpc: the same operations over POST /rpc" {
  let h = Harness::new()
  ignore(expect_ok(h.store.migrate()))
  let rpcs = @todo.TodoRpcs::make()
  let client = @Rpc.RpcClient::make(
    @Rpc.RpcClient::make_protocol_http(
      url="\{base_url}/rpc",
      http_client=h.client,
      serialization=@Rpc.RpcSerialization::ndjson(),
    ),
  )
  let created = expect_ok(client.call(rpcs.create_todo, { title: "via rpc", }))
  assert_eq(created.id, 1)
  let updated = expect_ok(
    client.call(rpcs.update_todo, {
      id: 1,
      patch: { title: None, done: Some(true), },
    }),
  )
  assert_true(updated.done)
  assert_eq(
    expect_ok(client.call(rpcs.list_todos, { done: None, limit: None, })),
    [updated],
  )
  // shared store: visible over HTTP too
  assert_eq(expect_ok(h.typed.call_with_path(h.api.get_todo, 1)), updated)
  let missing = expect_err(client.call(rpcs.get_todo, 42))
  assert_eq(missing.as_rpc_error(), Some(@todo.TodoError::NotFound(42)))
  expect_ok(client.call(rpcs.delete_todo, 1))
  assert_eq(expect_ok(h.store.list()), [])
  client.close()
}

///|
async test "cli: migrate, seed and argument validation" {
  let kv = @Persistence.KeyValueStore::memory()
  let lines : Array[String] = []
  let cmd = @todo.cli(
    provider=@Config.ConfigProvider::from_entries([]),
    out=line => lines.push(line),
    kv~,
    log_sink=_ => (),
  )
  expect_ok(cmd.run_with_args(["migrate"], version="test"))
  expect_ok(cmd.run_with_args(["migrate"], version="test"))
  expect_ok(cmd.run_with_args(["seed", "--count", "2"], version="test"))
  assert_eq(lines, [
    "applied migrations: v1, v2", "store already at schema v2", "seeded 2 todos (ids 1,2)",
  ])
  let bad = cmd.run_with_args(["seed", "--count", "0"], version="test")
  assert_true(bad is Failure(_))
  let unknown = cmd.run_with_args(["frobnicate"], version="test")
  assert_true(unknown is Failure(_))
  let store = @todo.TodoStore::make(kv)
  assert_eq(expect_ok(store.list()).length(), 2)
}
