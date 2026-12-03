///|
fn[A, E] expect_success(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
struct CapturedRequest {
  path : String
  headers : @Http.Headers
  body_text : String
}

///|
fn make_collector_router(
  captured : Array[CapturedRequest],
  fail_first_n~ : Int32 = 0,
  fail_status~ : Int32 = 503,
  fail_headers? : @Http.Headers,
) -> @Http.HttpRouter {
  let attempts : Ref[Int32] = { val: 0, }
  let handle : @Http.HttpApp = async fn(req) {
    let body_text = match req.text() {
      Success(s) => s
      _ => ""
    }
    attempts.val = attempts.val + 1
    if attempts.val <= fail_first_n {
      return Success(
        @Http.HttpServerResponse::text(
          "transient error",
          status=fail_status,
          headers?=fail_headers,
        ),
      )
    }
    captured.push({ path: req.path(), headers: req.headers, body_text, })
    Success(@Http.HttpServerResponse::text("{}", status=200))
  }
  @Http.HttpRouter::empty()
  .post("/v1/logs", handle)
  .post("/v1/metrics", handle)
  .post("/v1/traces", handle)
  .post("/v1/custom", handle)
}

///|
test "OtlpResource make, precedence, config parsing, and attribute encoding" {
  let res = @Otlp.OtlpResource::make(
    service_name="billing-svc",
    service_version="1.2.3",
    attributes=[
        (
          "deployment.environment",
          @Otlp.OtlpAttributeValue::StringValue("prod"),
        ),
        (
          "telemetry.sdk.name",
          @Otlp.OtlpAttributeValue::StringValue("custom-sdk"),
        ),
        ("replicas", @Otlp.OtlpAttributeValue::IntValue(3L)),
        ("enabled", @Otlp.OtlpAttributeValue::BoolValue(true)),
        ("ratio", @Otlp.OtlpAttributeValue::DoubleValue(0.75)),
        ("raw", @Otlp.OtlpAttributeValue::BytesValue(b"hi")),
      ][:],
  )
  assert_eq(res.service_name(), Some("billing-svc"))
  assert_eq(res.service_name_unsafe(), "billing-svc")
  let json_str = res.to_otlp_json().stringify()
  assert_true(json_str.contains("\"service.name\""))
  assert_true(json_str.contains("\"billing-svc\""))
  assert_true(json_str.contains("\"service.version\""))
  assert_true(json_str.contains("\"1.2.3\""))
  assert_true(json_str.contains("\"custom-sdk\""))
  // a safe integer is a JSON number, as Effect writes a JS number
  assert_true(json_str.contains("\"intValue\":3"))
  assert_true(json_str.contains("\"boolValue\":true"))
  assert_true(json_str.contains("\"bytesValue\":\"aGk=\""))

  // unknown_to_attribute_value & entries_to_attributes
  let dyn_attrs = @Otlp.OtlpResource::entries_to_attributes(
    [
      ("s", @json.Json::string("abc")),
      ("i", @json.Json::number(42.0)),
      ("d", @json.Json::number(3.5)),
      ("b", @json.Json::boolean(false)),
      (
        "arr",
        @json.Json::array([@json.Json::string("x"), @json.Json::number(7.0)]),
      ),
    ][:],
  )
  assert_eq(dyn_attrs.length(), 5)
  assert_eq(dyn_attrs[0].value, StringValue("abc"))
  assert_eq(dyn_attrs[1].value, IntValue(42L))
  assert_eq(dyn_attrs[2].value, DoubleValue(3.5))
  assert_eq(dyn_attrs[3].value, BoolValue(false))
  assert_eq(dyn_attrs[4].value, ArrayValue([StringValue("x"), IntValue(7L)]))

  // from_config: OTEL_SERVICE_NAME & OTEL_RESOURCE_ATTRIBUTES percent-decoding & precedence
  let provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_SERVICE_NAME", "env-svc"),
      ("OTEL_SERVICE_VERSION", "2.0.0"),
      (
        "OTEL_RESOURCE_ATTRIBUTES", "service.name=ignored-by-otel-service-name, team=core%20platform, dup=first, dup=second, empty=, badentry",
      ),
    ][:],
  )
  let from_cfg = match @Otlp.OtlpResource::from_config(provider~) {
    Ok(r) => r
    Err(e) => fail("expected Ok resource, got: \{e.pretty()}")
  }
  assert_eq(from_cfg.service_name_unsafe(), "env-svc")
  let cfg_json = from_cfg.to_otlp_json().stringify()
  assert_true(cfg_json.contains("\"core platform\""))
  assert_true(cfg_json.contains("\"second\""))
  assert_false(cfg_json.contains("\"first\""))
  assert_true(cfg_json.contains("\"2.0.0\""))

  // Explicit service_name overrides env
  let overridden = match
    @Otlp.OtlpResource::from_config(service_name="explicit-svc", provider~) {
    Ok(r) => r
    Err(e) => fail("expected Ok resource, got: \{e.pretty()}")
  }
  assert_eq(overridden.service_name_unsafe(), "explicit-svc")

  // Missing service name returns Err(Missing)
  let empty_provider = @Config.ConfigProvider::from_entries([][:])
  let missing = @Otlp.OtlpResource::from_config(provider=empty_provider)
  assert_true(missing is Err(@Config.ConfigError::Missing(_, _)))

  // Malformed percent-encoding returns Err(InvalidData)
  let bad_provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_SERVICE_NAME", "svc"),
      ("OTEL_RESOURCE_ATTRIBUTES", "k=bad%ZZvalue"),
    ][:],
  )
  let invalid = @Otlp.OtlpResource::from_config(provider=bad_provider)
  assert_true(invalid is Err(@Config.ConfigError::InvalidData(_, _)))
}

///|
async test "OtlpSerialization JSON encoding and layer_json" {
  let ser = @Otlp.OtlpSerialization::json()
  assert_eq(ser.content_type(), "application/json")
  let body = ser.traces(
    @json.Json::object(Map([("resourceSpans", @json.Json::array([]))])),
  )
  assert_eq(body.content_type(), Some("application/json"))
  assert_eq(expect_success(body.to_bytes()), b"{\"resourceSpans\":[]}")

  let layer : @Layer.Layer[String] = @Otlp.OtlpSerialization::layer_json()
  let (out, _cause) = @Layer.with_layer(layer, ctx => {
    match ctx.get(@Otlp.OtlpSerialization::tag()) {
      Some(s) => Success(s.content_type())
      None => Failure("missing serialization")
    }
  })
  assert_eq(expect_success(out), "application/json")
}

///|
async test "OtlpExporter FIFO batching, overflow drops, headers, and TestClock periodic flush" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let client = make_collector_router(captured).to_client()
  let dropped : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  @async.with_task_group(group => {
    let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
      url="http://collector.local/v1/custom",
      label="TestBatcher",
      client~,
      headers=@Http.Headers::from_input([("X-Api-Key", "secret-123")][:]),
      export_interval=@Concurrent.Duration::seconds(5L),
      max_batch_size=3,
      max_queue_size=4,
      on_drop=n => dropped.val = dropped.val + n,
      clock~,
      scope~,
      group~,
      body=items => {
        let arr : Array[@json.Json] = []
        for x in items {
          arr.push(@json.Json::number(x.to_double()))
        }
        (@Http.HttpBody::json(@json.Json::array(arr)), () => ())
      },
    )

    // Push 2 items (below max_batch_size=3): should wait for 5s export_interval
    exporter.push(1)
    exporter.push(2)
    while tc.pending_count() == 0 {
      ignore(@Async.yield_now())
    }
    assert_eq(captured.length(), 0)
    assert_eq(exporter.pending_count(), 2)

    // Advance virtual clock by 5s -> periodic loop flushes deterministically
    ignore(tc.adjust(5000L))
    for _ in 0..<20 {
      if captured.length() >= 1 {
        break
      }
      ignore(@Async.yield_now())
    }
    assert_eq(captured.length(), 1)
    assert_eq(captured[0].body_text, "[1,2]")
    assert_eq(captured[0].headers.get("x-api-key"), Some("secret-123"))
    assert_true(
      captured[0].headers
      .get("user-agent")
      .unwrap_or("")
      .contains("OTel-OTLP-Exporter-MoonBit-TestBatcher/"),
    )

    // Push 5 items with max_queue_size=4 before yielding -> 5th item is dropped
    exporter.push(10)
    exporter.push(20)
    exporter.push(30)
    exporter.push(40)
    exporter.push(50)
    assert_eq(dropped.val, 1)
    assert_eq(exporter.dropped_count(), 1L)

    // Reaching max_batch_size=3 wakes loop immediately without advancing clock
    for _ in 0..<20 {
      if captured.length() >= 2 {
        break
      }
      ignore(@Async.yield_now())
    }
    // Flush any remaining item (< max_batch_size)
    exporter.flush()
    assert_eq(captured.length(), 3)
    assert_eq(captured[1].body_text, "[10,20,30]")
    assert_eq(captured[2].body_text, "[40]")

    // Scope close flushes remaining buffered item automatically
    exporter.push(99)
    assert_eq(exporter.pending_count(), 1)
    ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    assert_true(exporter.is_closed())
    assert_eq(captured.length(), 4)
    assert_eq(captured[3].body_text, "[99]")
  })
}

///|
async test "OtlpExporter retries transient 503 and enters 60s cooldown on permanent failure" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  // Fail first 2 attempts with 503, succeed on 3rd attempt
  let client = make_collector_router(captured, fail_first_n=2, fail_status=503).to_client()
  let exporter : @Otlp.OtlpExporter[String] = @Otlp.OtlpExporter::make(
    url="http://collector.local/v1/custom",
    label="RetryTest",
    client~,
    retry_schedule=@Schedule.StepSchedule::spaced(
      @Concurrent.Duration::millis(500L),
    ),
    retry_times=3,
    clock~,
    body=items => {
      let arr : Array[@json.Json] = []
      for s in items {
        arr.push(@json.Json::string(s))
      }
      (@Http.HttpBody::json(@json.Json::array(arr)), () => ())
    },
  )
  exporter.push("retry-me")
  @async.with_task_group(group => {
    let flush_task = group.spawn(() => exporter.flush())
    // Advance clock past two 500ms retry backoffs (zero wall-clock sleep)
    for _ in 0..<20 {
      if captured.length() >= 1 {
        break
      }
      if tc.pending_count() > 0 {
        ignore(tc.adjust(500L))
      }
      ignore(@Async.yield_now())
    }
    flush_task.wait()
  })
  assert_eq(captured.length(), 1)
  assert_eq(captured[0].body_text, "[\"retry-me\"]")
  assert_eq(exporter.exported_batches(), 1L)
  assert_eq(exporter.failed_batches(), 0L)

  // Permanent failure (400 is non-transient) enters 60s cooldown, recovers after 60s
  let captured2 : Array[CapturedRequest] = []
  let bad_then_ok = make_collector_router(
    captured2,
    fail_first_n=1,
    fail_status=400,
  ).to_client()
  let exporter2 : @Otlp.OtlpExporter[String] = @Otlp.OtlpExporter::make(
    url="http://collector.local/v1/custom",
    label="CooldownTest",
    client=bad_then_ok,
    clock~,
    body=items => {
      let arr : Array[@json.Json] = []
      for s in items {
        arr.push(@json.Json::string(s))
      }
      (@Http.HttpBody::json(@json.Json::array(arr)), () => ())
    },
  )
  exporter2.push("will-fail")
  exporter2.flush()
  assert_eq(exporter2.failed_batches(), 1L)
  assert_eq(captured2.length(), 0)
  // During 60s cooldown, pushes are ignored
  exporter2.push("dropped-during-cooldown")
  assert_eq(exporter2.pending_count(), 0)
  // After advancing 60s, exporter recovers
  ignore(tc.adjust(60_000L))
  exporter2.push("after-cooldown")
  exporter2.flush()
  assert_eq(captured2.length(), 1)
  assert_eq(captured2[0].body_text, "[\"after-cooldown\"]")
}

///|
async test "OtlpExporter cancellation-safe finalizer flushes buffered telemetry on scope cancel" {
  let tc = @Concurrent.TestClock::new(start_ms=5_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let client = make_collector_router(captured).to_client()
  let started = @Async.Latch::new(initial_open=false)
  @async.with_task_group(group => {
    let worker = group.spawn(allow_failure=true, () => {
      let (out, _cause) : (
        @Concurrent.Outcome[Unit, Unit],
        @Concurrent.Cause[Unit],
      ) = @Async.with_async_scope(
        @Concurrent.FinalizerStrategy::Sequential,
        2000,
        scope => {
          let exporter : @Otlp.OtlpExporter[String] = @Otlp.OtlpExporter::make(
            url="http://collector.local/v1/custom",
            label="CancelFlush",
            client~,
            clock~,
            scope~,
            body=items => {
              let arr : Array[@json.Json] = []
              for s in items {
                arr.push(@json.Json::string(s))
              }
              (@Http.HttpBody::json(@json.Json::array(arr)), () => ())
            },
          )
          exporter.push("must-flush-on-cancel")
          ignore(started.open())
          // Park until cancelled by parent
          ignore(clock.sleep(@Concurrent.Duration::seconds(60L)))
          @Concurrent.Outcome::Success(())
        },
      )
      ignore(out)
    })
    ignore(started.when_open())
    ignore(@Async.yield_now())
    assert_eq(captured.length(), 0)
    // Cancel the running scoped task; protected finalizer must flush buffered item
    worker.cancel()
    ignore(worker.wait() catch { _ => () })
  })
  assert_eq(captured.length(), 1)
  assert_eq(captured[0].body_text, "[\"must-flush-on-cancel\"]")
}

///|
async test "OtlpLogger, OtlpTracer, and OtlpMetrics (Cumulative + Delta) export OTLP JSON" {
  let tc = @Concurrent.TestClock::new(start_ms=1_700_000_000_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let client = make_collector_router(captured).to_client()
  let resource = @Otlp.OtlpResource::make(
    service_name="checkout-api",
    service_version="0.9.0",
  )

  // OtlpTracer + OtlpLogger correlation
  let otlp_tracer = @Otlp.OtlpTracer::make(
    url="http://collector.local/v1/traces",
    client~,
    resource~,
    clock~,
  )
  let otlp_logger = @Otlp.OtlpLogger::make(
    url="http://collector.local/v1/logs",
    client~,
    resource~,
    exclude_log_spans=true,
    clock~,
  )
  let tracer = otlp_tracer.tracer()
  let root = tracer.start_span(
    "http.request",
    kind=Server,
    attributes=[("http.method", "POST")][:],
  )
  let child = tracer.start_child_span(root, "db.query", kind=Client)
  child.add_event("query.sent", attributes=[("rows", "12")][:])
  ignore(tc.adjust(25L))
  otlp_logger
  .logger()
  .info(
    "order created",
    annotations=[("order.id", "ord-42"), ("effect.log_span.req", "25")][:],
    span=child,
  )
  child.end(status=@Concurrent.ExitStatus::Failed("deadlock"))
  root.end()
  otlp_tracer.flush()
  otlp_logger.flush()
  assert_eq(captured.length(), 2)
  assert_eq(captured[0].path, "/v1/traces")
  assert_true(captured[0].body_text.contains("\"resourceSpans\""))
  assert_true(captured[0].body_text.contains("\"checkout-api\""))
  assert_true(captured[0].body_text.contains("\"db.query\""))
  assert_true(captured[0].body_text.contains("\"http.request\""))
  assert_true(captured[0].body_text.contains("\"deadlock\""))
  assert_eq(captured[1].path, "/v1/logs")
  assert_true(captured[1].body_text.contains("\"resourceLogs\""))
  assert_true(captured[1].body_text.contains("\"order created\""))
  assert_true(captured[1].body_text.contains("\"severityNumber\":9"))
  assert_true(captured[1].body_text.contains("\"order.id\""))
  assert_false(captured[1].body_text.contains("effect.log_span.req"))
  assert_true(captured[1].body_text.contains(child.span_id()))

  // OtlpMetrics Delta temporality: only advances baseline on HTTP 2xx
  let delta_captured : Array[CapturedRequest] = []
  let delta_client = make_collector_router(delta_captured).to_client()
  let reg = @Observe.MetricRegistry::new()
  let counter = reg.counter("orders_total", description="Total orders")
  let gauge = reg.gauge("queue_depth", description="Pending queue")
  let hist = reg.histogram("latency_ms", [10.0, 50.0][:], description="Latency")
  let freq = reg.frequency("status_codes", description="HTTP statuses")
  let otlp_metrics = @Otlp.OtlpMetrics::make(
    url="http://collector.local/v1/metrics",
    client=delta_client,
    registry=reg,
    resource~,
    temporality=Delta,
    clock~,
  )
  counter.inc(delta=5.0)
  gauge.set(3.0)
  hist.observe(12.0)
  freq.record("200", count=2L)
  otlp_metrics.flush()
  assert_eq(delta_captured.length(), 1)
  assert_true(delta_captured[0].body_text.contains("\"resourceMetrics\""))
  assert_true(
    delta_captured[0].body_text.contains("\"aggregationTemporality\":1"),
  )
  assert_true(delta_captured[0].body_text.contains("\"asDouble\":5"))

  // Increment by 2 more -> delta export reports 2 (not 7!)
  ignore(tc.adjust(1000L))
  counter.inc(delta=2.0)
  otlp_metrics.flush()
  assert_eq(delta_captured.length(), 2)
  assert_true(delta_captured[1].body_text.contains("\"asDouble\":2"))
}

///|
async test "Otlp::layer_json unified layer shares one OtlpFlusher across logs, metrics, and traces" {
  let tc = @Concurrent.TestClock::new(start_ms=20_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let client = make_collector_router(captured).to_client()
  let unified : @Layer.Layer[String] = @Otlp.Otlp::layer_json(
    base_url="http://collector.local",
    service_name="unified-svc",
    clock~,
  ).provide(client.layer())
  let (out, _cause) = @Layer.with_layer(unified, ctx => {
    let logger = match ctx.get(@Otlp.OtlpLogger::tag()) {
      Some(l) => l
      None => return Failure("missing logger")
    }
    let tracer = match ctx.get(@Otlp.OtlpTracer::tag()) {
      Some(t) => t
      None => return Failure("missing tracer")
    }
    let reg = match ctx.get(@Otlp.OtlpMetrics::tag()) {
      Some(r) => r
      None => return Failure("missing registry")
    }
    let flusher = match ctx.get(@Otlp.OtlpFlusher::tag()) {
      Some(f) => f
      None => return Failure("missing flusher")
    }
    assert_eq(flusher.size(), 3)
    logger.info("hello unified")
    let span = tracer.start_span("unified.op")
    span.end()
    reg.counter("unified_hits").inc()
    flusher.flush()
    Success(())
  })
  expect_success(out)
  // At least 3 requests from explicit flush (plus final metrics snapshot on scope close)
  let mut saw_logs = false
  let mut saw_metrics = false
  let mut saw_traces = false
  for req in captured {
    if req.path == "/v1/logs" && req.body_text.contains("hello unified") {
      saw_logs = true
    }
    if req.path == "/v1/metrics" && req.body_text.contains("unified_hits") {
      saw_metrics = true
    }
    if req.path == "/v1/traces" && req.body_text.contains("unified.op") {
      saw_traces = true
    }
  }
  assert_true(saw_logs)
  assert_true(saw_metrics)
  assert_true(saw_traces)
}

///|
async test "Otlp::layer_from_config configures from ConfigProvider and respects OTEL_SDK_DISABLED" {
  let tc = @Concurrent.TestClock::new(start_ms=30_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let client = make_collector_router(captured).to_client()
  let provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_SERVICE_NAME", "cfg-svc"),
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector.local"),
      ("OTEL_EXPORTER_OTLP_HEADERS", "x-tenant=acme%20corp"),
      ("OTEL_LOGS_EXPORTER", "otlp"),
      ("OTEL_METRICS_EXPORTER", "otlp"),
      ("OTEL_TRACES_EXPORTER", "otlp"),
      ("OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE", "delta"),
    ][:],
  )
  let cfg_layer : @Layer.Layer[String] = @Otlp.Otlp::layer_from_config(
      provider~,
      clock~,
    )
    .provide(client.layer())
    .provide(@Otlp.OtlpSerialization::layer_json())
  let (out, _) = @Layer.with_layer(cfg_layer, ctx => {
    let flusher = ctx.get(@Otlp.OtlpFlusher::tag()).unwrap()
    assert_eq(flusher.size(), 3)
    ctx.get(@Otlp.OtlpLogger::tag()).unwrap().warn("from-config-log")
    let s = ctx.get(@Otlp.OtlpTracer::tag()).unwrap().start_span("cfg.span")
    s.end()
    ctx.get(@Otlp.OtlpMetrics::tag()).unwrap().counter("cfg_counter").inc()
    flusher.flush()
    Success(())
  })
  expect_success(out)
  assert_true(captured.length() >= 3)
  assert_eq(captured[0].headers.get("x-tenant"), Some("acme corp"))

  // Disabled via OTEL_SDK_DISABLED=true -> provides empty OtlpFlusher (0 exporters)
  let disabled_provider = @Config.ConfigProvider::from_entries(
    [
      ("OTEL_SDK_DISABLED", "true"),
      ("OTEL_SERVICE_NAME", "disabled-svc"),
      ("OTEL_EXPORTER_OTLP_ENDPOINT", "http://collector.local"),
      ("OTEL_LOGS_EXPORTER", "otlp"),
      ("OTEL_METRICS_EXPORTER", "otlp"),
      ("OTEL_TRACES_EXPORTER", "otlp"),
    ][:],
  )
  let disabled_layer : @Layer.Layer[String] = @Otlp.Otlp::layer_from_config(
      provider=disabled_provider,
      clock~,
    )
    .provide(client.layer())
    .provide(@Otlp.OtlpSerialization::layer_json())
  let (out2, _) = @Layer.with_layer(disabled_layer, ctx => {
    let flusher = ctx.get(@Otlp.OtlpFlusher::tag()).unwrap()
    assert_eq(flusher.size(), 0)
    flusher.flush()
    Success(())
  })
  expect_success(out2)
}

///|
async test "PrometheusMetrics format, format_unsafe, to_router, and layer_http" {
  let reg = @Observe.MetricRegistry::new()
  let reqs = reg.counter(
    "httpRequests",
    labels=[("method", "GET")][:],
    description="HTTP requests",
  )
  reqs.inc(delta=4.0)
  let mem = reg.gauge("memory_bytes", description="Heap bytes")
  mem.set(1024.0)

  // format_unsafe without mapper
  let plain = @Otlp.PrometheusMetrics::format_unsafe(reg, prefix="app")
  assert_true(plain.contains("# HELP app_httpRequests HTTP requests"))
  assert_true(plain.contains("# TYPE app_httpRequests counter"))
  assert_true(plain.contains("app_httpRequests{method=\"GET\"} 4"))
  assert_true(plain.contains("app_memory_bytes 1024"))

  // format_unsafe with custom metric_name_mapper
  let mapped = @Otlp.PrometheusMetrics::format_unsafe(reg, prefix="svc", metric_name_mapper=name => {
    name.to_lower()
  })
  assert_true(mapped.contains("# TYPE svc_httprequests counter"))
  assert_true(mapped.contains("svc_httprequests{method=\"GET\"} 4"))

  // format from Layer Context
  let ctx = @Layer.Context::make(@Otlp.OtlpMetrics::tag(), reg)
  let from_ctx = @Otlp.PrometheusMetrics::format(ctx, prefix="ctx")
  assert_true(from_ctx.contains("ctx_memory_bytes 1024"))
  assert_eq(@Otlp.PrometheusMetrics::format(@Layer.Context::empty()), "")

  // to_router serves /metrics with Prometheus 0.0.4 Content-Type
  let router = @Otlp.PrometheusMetrics::to_router(reg, prefix="web")
  let client = router.to_client()
  let resp = expect_success(client.get("http://service.local/metrics"))
  assert_eq(resp.status, 200)
  assert_eq(
    resp.headers.get("content-type"),
    Some("text/plain; version=0.0.4; charset=utf-8"),
  )
  let body = expect_success(resp.text())
  assert_true(body.contains("web_memory_bytes 1024"))

  // layer_http composes cleanly on top of an existing HttpRouter
  let base_router = @Http.HttpRouter::empty().get("/health", _ => {
    Success(@Http.HttpServerResponse::text("ok"))
  })
  let http_layer : @Layer.Layer[String] = @Otlp.PrometheusMetrics::layer_http(
    registry=reg,
    path="/prom/metrics",
    prefix="layered",
  ).provide(base_router.layer())
  let (out, _) = @Layer.with_layer(http_layer, layer_ctx => {
    let merged = match layer_ctx.get(@Http.HttpRouter::tag()) {
      Some(r) => r
      None => return Failure("missing HttpRouter")
    }
    let c = merged.to_client()
    let health = match c.get("http://service.local/health") {
      Success(r) => r
      _ => return Failure("health failed")
    }
    let prom = match c.get("http://service.local/prom/metrics") {
      Success(r) => r
      _ => return Failure("metrics failed")
    }
    let prom_text = match prom.text() {
      Success(s) => s
      _ => return Failure("metrics text failed")
    }
    Success(
      (health.status, prom.status, prom.headers.get("content-type"), prom_text),
    )
  })
  let (h_status, p_status, ct, p_text) = expect_success(out)
  assert_eq(h_status, 200)
  assert_eq(p_status, 200)
  assert_eq(ct, Some("text/plain; version=0.0.4; charset=utf-8"))
  assert_true(p_text.contains("layered_memory_bytes 1024"))
}

///|
async test "OtlpExporter honors HTTP 429 Retry-After and OtlpFlusher unregisters on scope close" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let retry_headers = @Http.Headers::from_input([("Retry-After", "2")][:])
  let client = make_collector_router(
    captured,
    fail_first_n=1,
    fail_status=429,
    fail_headers=retry_headers,
  ).to_client()
  let flusher = @Otlp.OtlpFlusher::new()
  let child_scope = @Async.AsyncScope::new()
  let exporter : @Otlp.OtlpExporter[String] = @Otlp.OtlpExporter::make(
    url="http://collector.local/v1/custom",
    label="RetryAfter429",
    client~,
    // Only the Retry-After backoff may be pending on the TestClock.
    request_timeout=@Concurrent.Duration::infinity(),
    retry_schedule=@Schedule.StepSchedule::spaced(
      @Concurrent.Duration::millis(100L),
    ),
    retry_times=2,
    clock~,
    scope=child_scope,
    flusher~,
    body=items => {
      let arr : Array[@json.Json] = []
      for s in items {
        arr.push(@json.Json::string(s))
      }
      (@Http.HttpBody::json(@json.Json::array(arr)), () => ())
    },
  )
  assert_eq(flusher.size(), 1)
  exporter.push("rate-limited")
  @async.with_task_group(group => {
    let flush_task = group.spawn(() => flusher.flush())
    while tc.pending_count() == 0 {
      ignore(@Async.yield_now())
    }
    // 100ms is NOT enough because Retry-After: 2 requires 2000ms
    ignore(tc.adjust(1000L))
    ignore(@Async.yield_now())
    assert_eq(captured.length(), 0)
    // Advancing another 1000ms reaches 2000ms and succeeds
    ignore(tc.adjust(1000L))
    flush_task.wait()
  })
  assert_eq(captured.length(), 1)
  assert_eq(captured[0].body_text, "[\"rate-limited\"]")
  // Closing scope unregisters exporter from flusher
  ignore(child_scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
  assert_eq(flusher.size(), 0)
}

///|
async test "OtlpLogger::layer merges with existing logger and OtlpTracer encodes interrupted spans" {
  let tc = @Concurrent.TestClock::new(start_ms=50_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let client = make_collector_router(captured).to_client()
  let (mem_logger, mem_sink) = @Observe.Logger::in_memory(
    clock=clock.as_clock(),
  )
  let base_logger_layer : @Layer.Layer[String] = @Layer.Layer::succeed(
    @Otlp.OtlpLogger::tag(),
    mem_logger,
  )
  let log_layer : @Layer.Layer[String] = @Otlp.OtlpLogger::layer(
      url="http://collector.local/v1/logs",
      service_name="merge-svc",
      merge_with_existing=true,
      clock~,
    )
    .provide(client.layer())
    .provide(@Otlp.OtlpSerialization::layer_json())
    .provide(base_logger_layer)
  let (out, _) = @Layer.with_layer(log_layer, ctx => {
    ctx.get(@Otlp.OtlpLogger::tag()).unwrap().error("both sinks see this")
    ctx.get(@Otlp.OtlpFlusher::tag()).unwrap().flush()
    Success(())
  })
  expect_success(out)
  assert_eq(mem_sink.len(), 1)
  assert_eq(captured.length(), 1)
  assert_true(captured[0].body_text.contains("both sinks see this"))
  assert_true(captured[0].body_text.contains("\"severityNumber\":17"))

  // Interrupted span encodes effect.fiber.interrupted=true and Unset status code 0
  let trace_captured : Array[CapturedRequest] = []
  let trace_client = make_collector_router(trace_captured).to_client()
  let otlp_tracer = @Otlp.OtlpTracer::make(
    url="http://collector.local/v1/traces",
    client=trace_client,
    service_name="trace-svc",
    clock~,
  )
  let sp = otlp_tracer.tracer().start_span("cancelled.work", kind=Internal)
  sp.end(
    status=@Concurrent.ExitStatus::Interrupted(
      @Concurrent.CancelReason::UserRequested("stop"),
    ),
  )
  otlp_tracer.flush()
  assert_eq(trace_captured.length(), 1)
  assert_true(
    trace_captured[0].body_text.contains("\"effect.fiber.interrupted\""),
  )
  assert_true(trace_captured[0].body_text.contains("\"boolValue\":true"))
}

///|
async test "OtlpMetrics failed delta export preserves baseline until next HTTP 2xx" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  // First flush fails with 400 (non-transient -> immediate failure + 60s cooldown)
  let client = make_collector_router(captured, fail_first_n=1, fail_status=400).to_client()
  let reg = @Observe.MetricRegistry::new()
  let counter = reg.counter("jobs_done", description="Completed jobs")
  let otlp_metrics = @Otlp.OtlpMetrics::make(
    url="http://collector.local/v1/metrics",
    client~,
    registry=reg,
    service_name="worker-svc",
    temporality=Delta,
    clock~,
  )
  counter.inc(delta=10.0)
  // Failed export must NOT advance delta baseline
  otlp_metrics.flush()
  assert_eq(captured.length(), 0)
  assert_eq(otlp_metrics.exporter().failed_batches(), 1L)
  // After cooldown expires, add 5 more -> next export reports full 15 (10 + 5), not just 5
  ignore(tc.adjust(60_000L))
  counter.inc(delta=5.0)
  otlp_metrics.flush()
  assert_eq(captured.length(), 1)
  assert_true(captured[0].body_text.contains("\"asDouble\":15"))
}
