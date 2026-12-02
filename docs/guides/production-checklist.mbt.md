# Production checklist

What to check before an opraying/concurrent service takes traffic. Each item
names the default, the knob, and where the reference service
(`examples/todo`) does it.

## Process

- [ ] **Run under `@Platform.Runtime::run_main`.** It turns SIGINT/SIGTERM into
  cancellation of the main fiber, runs finalizers, reports failures and sets
  the exit code (0 success, 1 or `error_exit_code` failure, 130 interrupt).
  Supervisors that treat non-zero as a crash need `130` declared as a clean
  stop (systemd `SuccessExitStatus=130`). A program that handles the signal
  itself and returns success still ends with 128+signal (143 for SIGTERM):
  the runtime only calls `exit` for non-zero codes.
- [ ] **Bound the shutdown.** Everything that runs after cancellation is
  protected and must be bounded: the HTTP drain
  (`graceful_shutdown_timeout`), scope finalizers (`with_async_scope` cleanup
  budget), exporters. Keep the sum under the orchestrator's grace period
  (Kubernetes: 30 s by default). Todo: `TODO_SHUTDOWN_TIMEOUT` (10 s).
- [ ] **Readiness flips first.** Return 503 from the readiness probe as soon
  as draining starts, before the listener closes (`ServingState` in
  `api.mbt`).
- [ ] **Logs reach the collector promptly.** `println` is block-buffered
  when stdout is a pipe or a file: lines arrive in 4 KiB bursts or at exit.
  Write logs through an async, unbuffered writer (`LogWriter` in
  `telemetry.mbt`) and drain it on shutdown.

## HTTP server limits

`HttpServerOptions::new()` defaults are bounded; tighten them per service:

```moonbit check
///|
test "bounded server options" {
  let options = @Http.HttpServerOptions::new(
    max_connections=Some(1024),
    idle_timeout=Some(@Concurrent.Duration::seconds(60L)),
    header_read_timeout=Some(@Concurrent.Duration::seconds(10L)),
    max_header_size=16384,
    max_header_count=100,
    max_body_size=Some(64L * 1024L),
    graceful_shutdown_timeout=@Concurrent.Duration::seconds(10L),
  )
  assert_eq(options.max_body_size, Some(65536L))
  assert_eq(options.max_connections, Some(1024))
}
```

- [ ] **Body size.** Default 16 MiB; a JSON API rarely needs more than
  64 KiB. A declared `Content-Length` over the limit gets `413` before the body
  is read. A chunked body is cut at the limit; behind `HttpApi` the failed read
  currently surfaces as `400` (not `413`).
- [ ] **Slow clients.** `header_read_timeout` bounds how long a client may take
  to send its request head (slowloris); `idle_timeout` closes idle keep-alive
  connections.
- [ ] **Connection cap.** `max_connections` bounds file descriptors and
  memory; size it with `ulimit -n`.
- [ ] **Bind address.** Default to `127.0.0.1` and opt in to `0.0.0.0`
  (`TODO_HOST`) behind a proxy or in a container.
- [ ] **TLS** terminates in front of the service (ingress, proxy); the live
  server speaks plain HTTP/1.1.

## Clients

- [ ] **Timeouts on every outbound call** (`HttpClient::timeout`,
  `@Async.timeout`) and `connect_timeout` on `HttpClient::live`.
- [ ] **Connection reuse.** `HttpClient::live()` has no connection pool: every
  request opens a TCP connection. Under load this costs about half the
  throughput of keep-alive and can exhaust ephemeral ports (TIME_WAIT);
  see [PERFORMANCE.md](../PERFORMANCE.md). For high-rate calls to one origin,
  keep a connection per worker (`examples/loadgen/transport.mbt`).
- [ ] **Retries** only for idempotent requests, with a bounded `Schedule`
  (`exponential` + `recurs` + `jittered`).

## Storage

- [ ] **Migrations are explicit and idempotent** (`todo migrate`; the server
  refuses readiness until the store is current).
- [ ] **Hot keys on the file-system `KeyValueStore`.** Writers of one key take
  a lock file that waiters poll with backoff; many concurrent writers of the
  same key (a counter, an id sequence) starve each other (p99 200 ms, max
  0.7 s at 16 writers). Serialise them in-process first (`TodoStore::next_id`
  uses a FIFO `@async.Mutex`; 2x throughput, p99 20 ms). The lock file
  still protects against other processes.

## Observability

- [ ] **Structured logs** with a level from config (`TODO_LOG_LEVEL`) and
  service annotations; probes excluded from the access log.
- [ ] **RED metrics** with low-cardinality labels (route templates, not raw
  paths: `route_label` in `telemetry.mbt`) at `/metrics`.
- [ ] **Tracing** with W3C `traceparent` propagation; OTLP export is optional
  (`OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_PROTOCOL`) and flushes on
  shutdown.

## Configuration

- [ ] **Validate at startup.** Load the whole config before binding and fail
  with every problem listed (`AppConfig::load`). Durations use the
  `Config::duration` format (`10s`, `500ms`, `1m`), sizes `Config::byte_size`
  (`64KiB`).
- [ ] **Secrets** via `Config::redacted` so they never reach logs.

## Before release

- [ ] `./scripts/ci.sh` is green (includes `scripts/e2e-todo.sh`).
- [ ] Load test the release build (`scripts/bench-http.sh`) and compare with
  [PERFORMANCE.md](../PERFORMANCE.md).
