# Building an HTTP service

This guide walks through `examples/todo`, a complete JSON service built only
with this SDK. Run it:

```
moon build --target native examples/todo/main
BIN=_build/native/debug/build/examples/todo/main/main.exe
$BIN migrate && $BIN seed --count 3
TODO_PORT=8080 $BIN serve            # SIGTERM/Ctrl-C drains and exits
curl -s localhost:8080/todos
curl -s -XPOST -H 'content-type: application/json' -d '{"title":"ship it"}' localhost:8080/todos
```

| file | what it shows |
|---|---|
| `domain.mbt` | domain types, `Schema` validation, the domain error and its HTTP mapping |
| `store.mbt` | a typed store over `Persistence.KeyValueStore`, atomic updates, schema migrations |
| `config.mbt` | `Config` from the environment with defaults and validation |
| `telemetry.mbt` | logger, Prometheus metrics, tracing middleware, an unbuffered stdout log writer |
| `api.mbt` | the `HttpApi` definition, handlers, health/readiness, `/openapi.json`, `/metrics` |
| `rpc.mbt` | the same operations as `Rpc` procedures at `POST /rpc` |
| `layers.mbt` | `Layer` wiring: config, store, telemetry, optional OTLP exporter |
| `server.mbt` | serving and graceful shutdown |
| `cli.mbt`, `main/main.mbt` | `Cli` subcommands (`serve`, `migrate`, `seed`) under `Runtime::run_main` |

## 1. Describe the API once

Endpoints are values: path, query, payload and success schemas, and the error
statuses they may answer with. The server handlers, the typed client and the
OpenAPI document are all derived from them, so they cannot disagree.

```moonbit check
///|
#derive(Eq, Debug)
struct Greeting {
  name : String
  message : String
}

///|
fn Greeting::schema() -> @Schema.Schema[Greeting] {
  @Schema.Schema::struct2(
    @Schema.Field::required(
      "name",
      @Schema.Schema::string().check(@Schema.is_non_empty()),
    ),
    @Schema.Field::required("message", @Schema.Schema::string()),
    build=(name, message) => { name, message, },
    deconstruct=g => (g.name, g.message),
  )
}

///|
struct GreetApi {
  api : @HttpApi.HttpApi
  greet : @HttpApi.HttpApiEndpoint[
    String,
    Unit,
    Unit,
    Unit,
    Greeting,
    @HttpApi.HttpApiError,
  ]
}

///|
fn GreetApi::make() -> GreetApi {
  let greet = @HttpApi.HttpApiEndpoint::get("greet", "/greet/:name")
    .set_path(@Schema.Schema::string())
    .add_success(Greeting::schema())
    .add_error_for_status(@HttpApi.HttpApiError::schema(), status=404, status_of=e => {
      e.status()
    })
  let api = @HttpApi.HttpApi::make("GreetApi").add(
    @HttpApi.HttpApiGroup::make("greetings").add(greet),
  )
  { api, greet, }
}
```

## 2. Implement the handlers

`HttpApiBuilder` checks the request against the schemas before your handler
runs (a bad payload is a `400` with the schema errors) and encodes the result.
Handlers return `Outcome[Success, HttpApiError]`.

```moonbit check
///|
fn greet_router(t : GreetApi) -> @Http.HttpRouter {
  @HttpApi.HttpApiBuilder::make(t.api)
  .handle(t.greet, req => {
    if req.path == "nobody" {
      Failure(@HttpApi.HttpApiError::not_found(message="no such person"))
    } else {
      Success({ name: req.path, message: "hello \{req.path}", })
    }
  })
  .to_router()
}
```

## 3. Call it with the typed client

The same endpoint values drive `HttpApiClient`. Here the client talks to the
router in memory (`to_client`); in production pass `HttpClient::live()` and the
server's base URL.

```moonbit check
///|
async test "typed client round trip, typed errors" {
  let t = GreetApi::make()
  let client = @HttpApi.HttpApiClient::make(
    t.api,
    greet_router(t).to_client(),
    base_url="http://localhost",
  )
  assert_eq(
    client.call_with_path(t.greet, "ada"),
    Success({ name: "ada", message: "hello ada", }),
  )
  assert_true(
    client.call_with_path(t.greet, "nobody")
    is Failure(ApiError(status=404, ..)),
  )
}
```

The todo API adds query parameters (`set_url_params(TodoQuery::schema())` with
`bool_from_string`/`int_from_string`), payloads (`set_payload`), `201`
responses and `no_content` deletes; see `api.mbt`.

## 4. Wire dependencies with Layers

`layers.mbt` builds one `Layer` per service and merges them. Each layer may
acquire resources in the scope it is built in; closing the scope releases
them in reverse order (the OTLP exporter flushes, the store closes).

- config: `Layer::succeed(AppConfig::tag(), config)`;
- store: a file-system `KeyValueStore` (`@Platform.layer_kv_file_system(dir)`
  provided with `FileSystem::layer_live()`), or an in-memory store in tests;
- telemetry: logger + metric registry + tracer; with
  `OTEL_EXPORTER_OTLP_ENDPOINT` set, the tracer comes from `OtlpTracer::layer`.

Handlers never see the wiring: `serve` reads `TodoStore` and `Telemetry` from
the built `Context` and passes them to `http_router`.

## 5. Serve, observe, shut down

`server.mbt` (`serve`) is the part to copy into a real service:

1. migrate the store if `TODO_AUTO_MIGRATE` is set;
2. bind with `HttpServer::live(host, port, options)`; `options` comes from
   config and bounds connections, header and idle time, header and body
   size (see the [production checklist](production-checklist.mbt.md));
3. serve the router with the telemetry middleware (access log, tracing
   with W3C `traceparent` propagation, RED metrics) inside
   `protect_from_cancel`, so cancelling the main fiber cannot abort requests;
4. wait for `TodoServer::shutdown` or cancellation (SIGTERM/SIGINT under
   `Runtime::run_main`);
5. drain: flip readiness to 503, close the listener, let in-flight
   requests finish (answered with `Connection: close`) up to
   `TODO_SHUTDOWN_TIMEOUT`, then close the layer scope (OTLP flush).

Probes and metrics:

- `GET /healthz`: the process is up (never touches the store);
- `GET /readyz`: `503` while draining or when the store is not migrated;
- `GET /metrics`: Prometheus text (`http_requests_total`,
  `http_request_duration_seconds`, `http_requests_in_flight`);
- `GET /openapi.json`: generated from the API definition.

## 6. Test it

- `examples/todo/todo_test.mbt` (all targets): the real router and middleware
  over an in-memory store and a TestClock, driven through `to_client`.
- `examples/todo/todo_e2e_test.mbt` (native): the real server on
  `127.0.0.1:0`, CRUD over TCP, body limits, RPC, metrics, persistence across a
  restart, a deterministic in-flight request across shutdown, and OTLP export
  to a fake collector.
- `scripts/e2e-todo.sh` (CI step 4b): the built binary with a real SIGTERM
  during a slow upload.

Load numbers for this service are in [PERFORMANCE.md](../PERFORMANCE.md).