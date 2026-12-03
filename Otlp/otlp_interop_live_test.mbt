// Native interop with Effect itself: Effect's OtlpTracer, OtlpMetrics and
// OtlpLogger run in Node (the sibling mbt-effect checkout, or EFFECT_DIR
// pointing at its node_modules/effect) on fixed inputs (fixed clock, fixed
// span ids) and print the OTLP/JSON request bodies they send; ours export the
// same inputs and must send the same bytes. When node or Effect is not
// available the test prints a note and passes without running.

///|
/// Effect side: capture the body of each export request through a custom
/// HttpClient, with a clock frozen at 1700000000000 ms.
let effect_otlp_js : String =
  #|import { Cause, Clock, Context, Effect, Exit, Layer, Logger, Metric, Option } from "effect"
  #|import { HttpClient, HttpClientResponse } from "effect/http"
  #|import { OtlpExporter, OtlpLogger, OtlpMetrics, OtlpSerialization, OtlpTracer } from "effect/observability"
  #|const out = (v) => process.stdout.write(JSON.stringify(v) + "\n")
  #|setTimeout(() => { out({ timeout: true }); process.exit(3) }, 30000).unref()
  #|const T0 = 1700000000000
  #|let nowMs = T0
  #|const live = Clock.Clock.defaultValue ? Clock.Clock.defaultValue() : undefined
  #|const fixedClock = {
  #|  currentTimeMillisUnsafe: () => nowMs,
  #|  currentTimeMillis: Effect.sync(() => nowMs),
  #|  currentTimeNanosUnsafe: () => BigInt(nowMs) * 1000000n,
  #|  currentTimeNanos: Effect.sync(() => BigInt(nowMs) * 1000000n),
  #|  monotonicTimeNanosUnsafe: () => BigInt(nowMs) * 1000000n,
  #|  monotonicTimeNanos: Effect.sync(() => BigInt(nowMs) * 1000000n),
  #|  sleep: (d) => live.sleep(d)
  #|}
  #|const bodies = {}
  #|const client = HttpClient.make((request) => Effect.sync(() => {
  #|  const path = new URL(request.url).pathname
  #|  bodies[path] = new TextDecoder().decode(request.body.body)
  #|  return HttpClientResponse.fromWeb(request, new Response("{}", { status: 200 }))
  #|}))
  #|const resource = { serviceName: "interop-svc", serviceVersion: "1.2.3", attributes: { "deployment.environment": "test" } }
  #|const program = Effect.gen(function*() {
  #|  // traces: spans driven directly with fixed ids and times
  #|  const tracer = yield* OtlpTracer.make({ url: "http://collector/v1/traces", resource, exportInterval: "1 hour" })
  #|  const root = tracer.span({ name: "root", parent: Option.none(), annotations: Context.empty(), links: [], startTime: 1700000000000000000n, kind: "server", sampled: true })
  #|  root._traceId = "0af7651916cd43dd8448eb211c80319c"
  #|  root._spanId = "b7ad6b7169203331"
  #|  root.attribute("http.method", "GET")
  #|  root.event("cache.miss", 1700000000500000000n, { key: "user:1" })
  #|  const child = tracer.span({ name: "child", parent: Option.some(root), annotations: Context.empty(), links: [], startTime: 1700000000100000000n, kind: "client", sampled: true })
  #|  child._spanId = "00f067aa0ba902b7"
  #|  child.attribute("peer", "db")
  #|  child.end(1700000000200000000n, Exit.fail("boom"))
  #|  const internal = tracer.span({ name: "interrupted", parent: Option.none(), annotations: Context.empty(), links: [], startTime: 1700000000300000000n, kind: "internal", sampled: true })
  #|  internal._traceId = "4bf92f3577b34da6a3ce929d0e0e4736"
  #|  internal._spanId = "53995c3f42cd8ad8"
  #|  internal.end(1700000000400000000n, Exit.interrupt(1))
  #|  root.end(1700000001000000000n, Exit.void)
  #|  // metrics: one of each kind
  #|  yield* OtlpMetrics.make({ url: "http://collector/v1/metrics", resource, exportInterval: "1 hour" })
  #|  yield* Metric.update(Metric.counter("requests_total", { description: "requests" }), 3)
  #|  yield* Metric.update(Metric.gauge("queue_depth", { description: "depth" }), 7)
  #|  yield* Metric.update(Metric.histogram("latency_ms", { description: "latency", boundaries: [10, 100] }), 42)
  #|  yield* Metric.update(Metric.counter("http_requests", { attributes: { route: "/a" } }), 1)
  #|  yield* Metric.update(Metric.counter("http_requests", { attributes: { route: "/b" } }), 2)
  #|  yield* Metric.value(Metric.histogram("rpc_duration", { boundaries: [1], attributes: { unit: "milliseconds" } }))
  #|  const codes = Metric.frequency("status_codes", { description: "codes" })
  #|  yield* Metric.update(codes, "200")
  #|  yield* Metric.update(codes, "500")
  #|  yield* Metric.update(codes, "200")
  #|  // logs
  #|  const logger = yield* OtlpLogger.make({ url: "http://collector/v1/logs", resource, exportInterval: "1 hour" })
  #|  yield* Effect.logInfo("hello otlp").pipe(Effect.annotateLogs({ user: "alice" }), Effect.provide(Logger.layer([logger])))
  #|  yield* Effect.logWarning("careful").pipe(Effect.provide(Logger.layer([logger])))
  #|  yield* Effect.logError("failed", Cause.fail("db down")).pipe(Effect.withLogSpan("op"), Effect.provide(Logger.layer([logger])))
  #|})
  #|await Effect.runPromise(program.pipe(
  #|  Effect.scoped,
  #|  Effect.provideService(Clock.Clock, fixedClock),
  #|  Effect.provideService(HttpClient.HttpClient, client),
  #|  Effect.provide(OtlpSerialization.layerJson),
  #|  Effect.provide(OtlpExporter.layerFlusher)
  #|))
  #|out({ traces: bodies["/v1/traces"] ?? null, metrics: bodies["/v1/metrics"] ?? null, logs: bodies["/v1/logs"] ?? null })
  #|process.exit(0)

///|
fn otlp_interop_capture_client(
  bodies : Map[String, String],
) -> @Http.HttpClient {
  @Http.HttpClient::make(async fn(req, _scope) {
    let body = match req.body.to_bytes() {
      Success(b) => @utf8.decode_lossy(b[:])
      _ => ""
    }
    let path = match req.url.rev_find("/v1/") {
      Some(i) => req.url.unsafe_substring(start=i, end=req.url.length())
      None => req.url
    }
    bodies[path] = body
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
  })
}

///|
/// Our side of the same scenario: the bodies our exporters send.
async fn otlp_interop_our_bodies() -> Map[String, String] {
  let bodies : Map[String, String] = Map([])
  let client = otlp_interop_capture_client(bodies)
  let tc = @Concurrent.TestClock::new(start_ms=1700000000000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let resource = @Otlp.OtlpResource::make(
    service_name="interop-svc",
    service_version="1.2.3",
    attributes=[("deployment.environment", StringValue("test"))],
  )
  @async.with_task_group(g => {
    // traces: the spans Effect ends, in the same order
    let tracer = @Otlp.OtlpTracer::make(
      url="http://collector/v1/traces",
      client~,
      resource~,
      export_interval=@Concurrent.Duration::hours(1L),
      clock~,
      group=g,
    )
    let exporter = tracer.exporter()
    exporter.push({
      trace_id: "0af7651916cd43dd8448eb211c80319c",
      span_id: "00f067aa0ba902b7",
      parent_span_id: Some("b7ad6b7169203331"),
      name: "child",
      kind: Client,
      sampled: true,
      start_ms: 1700000000100L,
      end_ms: Some(1700000000200L),
      duration_ms: Some(100L),
      attributes: [("peer", "db")],
      events: [],
      links: [],
      status: Some(Failed("boom")),
    })
    exporter.push({
      trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
      span_id: "53995c3f42cd8ad8",
      parent_span_id: None,
      name: "interrupted",
      kind: Internal,
      sampled: true,
      start_ms: 1700000000300L,
      end_ms: Some(1700000000400L),
      duration_ms: Some(100L),
      attributes: [],
      events: [],
      links: [],
      status: Some(Interrupted(UserRequested("interrupted"))),
    })
    exporter.push({
      trace_id: "0af7651916cd43dd8448eb211c80319c",
      span_id: "b7ad6b7169203331",
      parent_span_id: None,
      name: "root",
      kind: Server,
      sampled: true,
      start_ms: 1700000000000L,
      end_ms: Some(1700000001000L),
      duration_ms: Some(1000L),
      attributes: [("http.method", "GET")],
      events: [
        {
          name: "cache.miss",
          timestamp_ms: 1700000000500L,
          attributes: [("key", "user:1")],
        },
      ],
      links: [],
      status: Some(Succeeded),
    })
    tracer.flush()
    // metrics: one of each kind
    let registry = @Observe.MetricRegistry::new()
    let metrics = @Otlp.OtlpMetrics::make(
      url="http://collector/v1/metrics",
      client~,
      registry~,
      resource~,
      export_interval=@Concurrent.Duration::hours(1L),
      clock~,
      group=g,
    )
    registry.counter("requests_total", description="requests").inc(delta=3.0)
    registry.gauge("queue_depth", description="depth").set(7.0)
    registry
    .histogram("latency_ms", [10.0, 100.0], description="latency")
    .observe(42.0)
    // two series of one metric share its entry
    registry.counter("http_requests", labels=[("route", "/a")]).inc(delta=1.0)
    registry.counter("http_requests", labels=[("route", "/b")]).inc(delta=2.0)
    // an empty histogram, its unit taken from the unit label
    ignore(
      registry.histogram("rpc_duration", [1.0], labels=[
        ("unit", "milliseconds"),
      ]),
    )
    let codes = registry.frequency("status_codes", description="codes")
    codes.update("200")
    codes.update("500")
    codes.update("200")
    metrics.flush()
    // logs
    let logger = @Otlp.OtlpLogger::make(
      url="http://collector/v1/logs",
      client~,
      resource~,
      export_interval=@Concurrent.Duration::hours(1L),
      clock~,
      group=g,
    )
    // Effect's main fiber has id 1
    let log = logger.logger().with_fiber_id(1)
    log.info("hello otlp", annotations=[("user", "alice")])
    log.warn("careful")
    log
    .with_log_span("op", start_ms=1700000000000L)
    .error("failed", cause="db down")
    logger.flush()
    tracer.shutdown()
    metrics.shutdown()
    logger.shutdown()
  })
  bodies
}

///|
/// Our body with the instrumentation identity Effect writes in its place
/// (`telemetry.sdk.*` resource attributes and the span/log scope): those
/// name the producing SDK and legitimately differ; everything else must be
/// byte-identical.
fn otlp_interop_as_effect_identity(body : String) -> String {
  let version = @Concurrent.version()
  body
  .replace(
    old="{\"key\":\"telemetry.sdk.name\",\"value\":{\"stringValue\":\"opraying/concurrent\"}},{\"key\":\"telemetry.sdk.language\",\"value\":{\"stringValue\":\"moonbit\"}},{\"key\":\"telemetry.sdk.version\",\"value\":{\"stringValue\":\"\{version}\"}}",
    new="{\"key\":\"telemetry.sdk.name\",\"value\":{\"stringValue\":\"effect\"}},{\"key\":\"telemetry.sdk.language\",\"value\":{\"stringValue\":\"nodejs\"}},{\"key\":\"telemetry.sdk.version\",\"value\":{\"stringValue\":\"4.2.0\"}}",
  )
  .replace(
    old="\"scope\":{\"name\":\"opraying/concurrent\",\"version\":\"\{version}\"}",
    new="\"scope\":{\"name\":\"effect\",\"version\":\"4.2.0\"}",
  )
}

///|
async test "interop: OTLP JSON export bodies match Effect's OtlpTracer/OtlpMetrics/OtlpLogger" {
  let ours = otlp_interop_our_bodies()
  @async.with_task_group(g => {
    let lines = interop_spawn_node(g, effect_otlp_js)
    guard interop_next_json(lines) is Some(first) else {
      fail("node produced no output")
    }
    if interop_skip_reason(first) is Some(why) {
      println("skipped Otlp interop with Effect: \{why}")
      return
    }
    guard first
      is Object(
        {
          "traces": String(traces),
          "metrics": String(metrics),
          "logs": String(logs),
          ..
        },
      ) else {
      fail("unexpected line \{first.stringify()}")
    }
    for
      signal in [
        ("/v1/traces", traces),
        ("/v1/metrics", metrics),
        ("/v1/logs", logs),
      ] {
      let (path, effect_body) = signal
      guard ours.get(path) is Some(our_body) else {
        fail("we exported nothing to \{path}")
      }
      assert_eq(otlp_interop_as_effect_identity(our_body), effect_body)
    }
  })
}
