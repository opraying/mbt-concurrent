// Native end-to-end tests: the real server on 127.0.0.1:0, driven over TCP by
// the live HttpClient. Shutdown is triggered by cancelling the serving task,
// which is exactly what SIGTERM/SIGINT do under @Platform.Runtime::run_main
// (scripts/e2e-todo.sh checks the real-signal path on the built binary).

///|
fn e2e_config(data_dir? : String) -> @todo.AppConfig {
  {
    ..@todo.AppConfig::defaults(),
    port: 0,
    data_dir: data_dir.unwrap_or("unused"),
    shutdown_timeout: @Concurrent.Duration::seconds(30L),
  }
}

///|
/// A started server plus the bookkeeping needed to stop it.
struct Running {
  handle : @todo.TodoServer
  finished : @Async.Deferred[@Concurrent.Outcome[Unit, @todo.AppError], Unit]
  /// Completed when the server task ends, also when it unwinds after a
  /// cancellation (where `finished` is never set).
  stopped : @Async.Deferred[Unit, Unit]
  task : @async.Task[Unit]
}

///|
/// Start `run_server` in `group` and wait until it listens.
async fn start(
  group : @async.TaskGroup,
  config : @todo.AppConfig,
  kv? : @Persistence.KeyValueStore,
  logs? : Array[String],
) -> Running {
  let listening : @Async.Deferred[@todo.TodoServer, Unit] = @Async.Deferred::new()
  let finished : @Async.Deferred[
    @Concurrent.Outcome[Unit, @todo.AppError],
    Unit,
  ] = @Async.Deferred::new()
  let stopped : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let lines = logs.unwrap_or([])
  let task = group.spawn(allow_failure=true, () => {
    defer ignore(stopped.succeed(()))
    let out = @todo.run_server(config, kv?, log_sink=line => lines.push(line), on_listening=h => {
      ignore(listening.succeed(h))
    })
    ignore(finished.succeed(out))
  })
  match listening.wait() {
    ExitSuccess(h) => { handle: h, finished, stopped, task, }
    ExitFailure(_) => fail("server never listened")
  }
}

///|
async fn Running::wait_finished(
  self : Running,
) -> @Concurrent.Outcome[Unit, @todo.AppError] {
  match self.finished.wait() {
    ExitSuccess(out) => out
    ExitFailure(_) => fail("server task did not report an outcome")
  }
}

///|
async test "e2e: CRUD, validation, limits, metrics and RPC on a live server with a file-system store" {
  let fs = @Platform.FileSystem::live()
  let dir = expect_ok(fs.make_temp_directory(prefix="todo-e2e-"))
  defer ignore(@async.protect_from_cancel(() => fs.remove(dir, recursive=true)))
  let logs : Array[String] = []
  @async.with_task_group(group => {
    let server = start(group, e2e_config(data_dir=dir), logs~)
    let url = server.handle.url()
    assert_true(url.has_prefix("http://127.0.0.1:"))
    let http = @Http.HttpClient::live()
    let api = @todo.TodoApi::make()
    let typed = @HttpApi.HttpApiClient::make(api.api, http, base_url=url)
    // serve migrated the empty store, so it is ready at once
    assert_eq(expect_ok(typed.call_empty(api.ready)).status, "ready")
    // create / read / update / list / delete
    let a = expect_ok(
      typed.call_with_payload(api.create_todo, { title: "alpha", }),
    )
    let b = expect_ok(
      typed.call_with_payload(api.create_todo, { title: "beta", }),
    )
    assert_eq((a.id, b.id), (1, 2))
    assert_eq(expect_ok(typed.call_with_path(api.get_todo, 2)), b)
    let b2 = expect_ok(
      typed.call(api.update_todo, path=2, url_params=(), headers=(), payload={
        title: None,
        done: Some(true),
      }),
    )
    assert_true(b2.done)
    let all = expect_ok(
      typed.call(
        api.list_todos,
        path=(),
        url_params={ done: None, limit: None, },
        headers=(),
        payload=(),
      ),
    )
    assert_eq(all, [a, b2])
    expect_ok(typed.call_with_path(api.delete_todo, 1))
    assert_true(
      expect_err(typed.call_with_path(api.get_todo, 1))
      is ApiError(status=404, ..),
    )
    // raw wire checks: content type, validation, body limit
    let raw = expect_ok(http.get("\{url}/todos/2"))
    assert_eq(raw.status, 200)
    assert_true(
      raw.headers
      .get("content-type")
      .unwrap_or("")
      .has_prefix("application/json"),
    )
    let invalid = expect_ok(
      http.post("\{url}/todos", body=@Http.HttpBody::json({ "title": "" })),
    )
    assert_eq(invalid.status, 400)
    let huge = "x".repeat(70 * 1024)
    let too_large = expect_ok(
      http.post(
        "\{url}/todos",
        body=@Http.HttpBody::text(
          "{\"title\":\"\{huge}\"}",
          content_type="application/json",
        ),
      ),
    )
    assert_eq(too_large.status, 413)
    // same limit for a chunked body without Content-Length: the server stops
    // reading at the limit and the response still arrives (no reset). Known
    // gap: HttpApi turns the failed body read into a 400 decode error instead
    // of the 413 the plain HttpServer answers (docs/PRODUCTION.md).
    let chunk = @utf8.encode("x".repeat(8 * 1024))
    let chunked = expect_ok(
      http.execute(
        @Http.HttpClientRequest::post("\{url}/todos").body_stream(
          @Stream.Stream::from_array(Array::make(10, chunk)[:]),
          content_type="application/json",
        ),
      ),
    )
    assert_true(chunked.status == 413 || chunked.status == 400)
    assert_eq(expect_ok(typed.call_with_path(api.get_todo, 2)), b2)
    // RPC over the same listener and store
    let rpcs = @todo.TodoRpcs::make()
    let rpc = @Rpc.RpcClient::make(
      @Rpc.RpcClient::make_protocol_http(
        url="\{url}/rpc",
        http_client=http,
        serialization=@Rpc.RpcSerialization::ndjson(),
      ),
    )
    let c = expect_ok(rpc.call(rpcs.create_todo, { title: "gamma", }))
    assert_eq(c.id, 3)
    assert_eq(expect_ok(typed.call_with_path(api.get_todo, 3)), c)
    rpc.close()
    // Prometheus scrape
    let metrics = expect_ok(expect_ok(http.get("\{url}/metrics")).text())
    assert_true(
      metrics.contains(
        "http_requests_total{method=\"POST\",route=\"/todos\",status=\"201\"} 2",
      ),
    )
    assert_true(metrics.contains("status=\"400\""))
    // a body refused from its Content-Length never reaches the app (or its
    // metrics middleware): the server answers 413 itself
    assert_false(metrics.contains("status=\"413\""))
    // graceful stop with nothing in flight
    server.handle.shutdown()
    expect_ok(server.wait_finished())
    // the listener is gone
    assert_true(http.get("\{url}/healthz") is Failure(TransportError(..)))
  })
  // data survived the restart: reopen the same directory
  let reopened = expect_ok(
    @todo.with_store(e2e_config(data_dir=dir), log_sink=_ => (), (store, _t) => {
      store.list().map_error(e => @todo.AppError::StoreFailed(e))
    }),
  )
  assert_eq(reopened.map(t => t.title), ["beta", "gamma"])
  // structured JSON logs: startup, access log, shutdown
  assert_true(logs.iter().any(l => l.contains("\"listening\"")))
  assert_true(logs.iter().any(l => l.contains("todo created")))
  assert_true(logs.iter().any(l => l.contains("shutdown complete")))
  for line in logs {
    assert_true(@json.parse(line) is Object(_))
  }
}

///|
/// Memory store whose `todo.*` writes block on `gate` once armed, signalling
/// `entered` first: a deterministic "request in flight" for shutdown tests.
fn gated_store(
  entered : @Async.Deferred[Unit, Unit],
  gate : @Async.Deferred[Unit, Unit],
) -> @Persistence.KeyValueStore {
  let inner = @Persistence.KeyValueStore::memory()
  @Persistence.KeyValueStore::custom(
    get=k => inner.get_bytes(k),
    set=(k, v) => {
      if k.has_prefix("todo.") {
        ignore(entered.succeed(()))
        ignore(gate.wait())
      }
      inner.set_bytes(k, v)
    },
    remove=k => inner.remove(k),
    keys=() => inner.keys(),
    clear=() => inner.clear(),
    compare_and_set=(k, expected, new_value) => {
      inner.compare_and_set_bytes(k, expected~, new_value~)
    },
  )
}

///|
async test "e2e: cancellation (SIGTERM path) drains an in-flight request, refuses new connections" {
  let entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let logs : Array[String] = []
  @async.with_task_group(group => {
    let server = start(
      group,
      e2e_config(),
      kv=gated_store(entered, gate),
      logs~,
    )
    let url = server.handle.url()
    let http = @Http.HttpClient::live()
    assert_eq(expect_ok(http.get("\{url}/readyz")).status, 200)
    // 1. a POST that will be inside the handler when shutdown starts
    let in_flight : @Async.Deferred[@Http.HttpClientResponse, Unit] = @Async.Deferred::new()
    group.spawn_bg(() => {
      let resp = expect_ok(
        http.post(
          "\{url}/todos",
          body=@Http.HttpBody::json({ "title": "in flight" }),
        ),
      )
      ignore(in_flight.succeed(resp))
    })
    ignore(entered.wait())
    // 2. cancel the serving task, as the SIGTERM handler does
    server.task.cancel()
    server.handle.wait_draining()
    assert_true(server.handle.is_draining())
    // 3. the listener is closed: new connections are refused
    assert_true(http.get("\{url}/healthz") is Failure(TransportError(..)))
    assert_false(in_flight.is_done())
    // 4. let the in-flight request finish: it completes normally
    ignore(gate.succeed(()))
    let resp = match in_flight.wait() {
      ExitSuccess(r) => r
      ExitFailure(_) => fail("in-flight request failed")
    }
    assert_eq(resp.status, 201)
    assert_eq(resp.headers.get("connection"), Some("close"))
    let body = expect_ok(resp.json())
    assert_true(body is Object(_))
    // 5. the cancelled server task unwound after the drain and teardown
    ignore(server.stopped.wait())
    assert_false(server.finished.is_done())
  })
  let draining_at = logs.search_by(l => l.contains("shutdown: draining"))
  let complete_at = logs.search_by(l => l.contains("shutdown complete"))
  let created_at = logs.search_by(l => l.contains("todo created"))
  assert_true(draining_at is Some(_) && complete_at is Some(_))
  assert_true(created_at.unwrap() > draining_at.unwrap())
  assert_true(created_at.unwrap() < complete_at.unwrap())
}

///|
async test "e2e: OTLP traces are exported to the collector and flushed on shutdown" {
  let received : Array[String] = []
  let collector = @Http.HttpRouter::empty().post("/v1/traces", req => {
    match req.text() {
      Success(body) => {
        received.push(body)
        Success(@Http.HttpServerResponse::json({}, status=200))
      }
      _ => Success(@Http.HttpServerResponse::empty(status=400))
    }
  })
  let out = @Http.HttpServer::with_live(
    collector.to_http_app(),
    host="127.0.0.1",
    port=0,
    addr => {
      let config = {
        ..e2e_config(),
        otlp_endpoint: Some(addr.url()),
        otlp_protocol: "http/json",
        service_name: "todo-e2e",
      }
      @async.with_task_group(group => {
        let server = start(
          group,
          config,
          kv=@Persistence.KeyValueStore::memory(),
        )
        let http = @Http.HttpClient::live()
        let url = server.handle.url()
        let created = expect_ok(
          http.post(
            "\{url}/todos",
            body=@Http.HttpBody::json({ "title": "traced" }),
            headers=@Http.Headers::from_input([
              (
                "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
              ),
            ]),
          ),
        )
        assert_eq(created.status, 201)
        server.handle.shutdown()
        expect_ok(server.wait_finished())
      }) catch {
        e => return Failure(@Http.HttpServerError::ServeError(e.to_string()))
      }
      Success(())
    },
  )
  expect_ok(out)
  assert_true(received.length() >= 1)
  let all = received.join("\n")
  assert_true(all.contains("todo-e2e"))
  // the server span continues the caller's trace
  assert_true(all.contains("4bf92f3577b34da6a3ce929d0e0e4736"))
}
