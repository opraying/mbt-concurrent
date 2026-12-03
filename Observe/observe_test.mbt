///|
test "Logger bounded in_memory ring buffer, level filter, annotations, json_lines, and combine" {
  let clock = @Concurrent.Clock::fake(start_ms=100L)
  let (mem_log, sink) = @Observe.Logger::in_memory(max_entries=3, clock~)
  let json_lines : Array[String] = []
  let json_log = @Observe.Logger::json_lines(
    line => json_lines.push(line),
    clock~,
  )
  let console_lines : Array[String] = []
  let console_log = @Observe.Logger::console(
    sink=line => console_lines.push(line),
    clock~,
  )

  let combined = mem_log
    .combine(json_log)
    .combine(console_log)
    .filter_min_level(Warn)
    .with_annotations([("service", "payments")][:])

  combined.debug("ignored-debug")
  combined.info("ignored-info")
  for i in 0..<10 {
    clock.advance_ms(5L)
    combined.warn("warn-\{i}", annotations=[("idx", "\{i}")][:])
  }

  // Strictly bounded ring buffer keeps only the newest 3 entries
  assert_eq(sink.max_entries(), 3)
  assert_eq(sink.len(), 3)
  assert_eq(sink.dropped_count(), 7L)
  let kept = sink.entries()
  assert_eq(kept[0].message, "warn-7")
  assert_eq(kept[1].message, "warn-8")
  assert_eq(kept[2].message, "warn-9")
  assert_eq(kept[2].annotations, [("service", "payments"), ("idx", "9")])

  // JSON Lines output is valid JSON with proper escaping
  let escaped_lines : Array[String] = []
  let esc_logger = @Observe.Logger::json_lines(
    line => escaped_lines.push(line),
    clock~,
  )
  esc_logger.error("boom \"quoted\"\nline2")
  assert_eq(escaped_lines.length(), 1)
  assert_true(escaped_lines[0].contains("\\\"quoted\\\""))
  assert_true(escaped_lines[0].contains("\\nline2"))
  assert_true(console_lines.length() == 10)
  assert_true(console_lines[0].contains("WARN: warn-0"))

  // Off level drops everything
  let (off_log, off_sink) = @Observe.Logger::in_memory(max_entries=5, clock~)
  let muted = off_log.filter_min_level(Off)
  muted.fatal("never-logged")
  assert_eq(off_sink.len(), 0)
}

///|
async test "Tracer hierarchical spans record duration, events, attributes, and ExitStatus via defer on cancel" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let tracer = @Observe.Tracer::new(clock~, max_completed=4)
  let ended_names : Array[String] = []
  tracer.on_span_end(snap => ended_names.push(snap.name))

  // Hierarchical root -> child span
  let out : @Concurrent.Outcome[Int32, String] = tracer.with_span_async(
    "http.request",
    attributes=[("method", "POST")][:],
    root => {
      root.add_event("parsed-headers")
      clock.advance_ms(12L)
      let child_out : @Concurrent.Outcome[Int32, String] = tracer.with_span_async(
        "db.query",
        parent=root,
        child => {
          child.set_attribute("sql", "SELECT 1")
          clock.advance_ms(30L)
          @Concurrent.Outcome::Success(7)
        },
      )
      clock.advance_ms(8L)
      child_out
    },
  )
  assert_eq(out, @Concurrent.Outcome::Success(7))
  assert_eq(tracer.active_span_count(), 0)
  let snaps = tracer.completed_spans()
  assert_eq(snaps.length(), 2)
  assert_eq(snaps[0].name, "db.query")
  assert_eq(snaps[1].name, "http.request")
  assert_eq(snaps[0].trace_id, snaps[1].trace_id)
  assert_eq(snaps[0].parent_span_id, Some(snaps[1].span_id))
  assert_eq(snaps[0].duration_ms, Some(30L))
  assert_eq(snaps[1].duration_ms, Some(50L))
  assert_eq(snaps[0].status, Some(@Concurrent.ExitStatus::Succeeded))
  assert_eq(snaps[1].events.length(), 1)
  assert_eq(ended_names, ["db.query", "http.request"])

  // Cancelled async span MUST still record ExitStatus::Interrupted via defer!
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      tracer.with_span_async("slow.rpc", span => {
        span.set_attribute("target", "node-9")
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(())
      })
    })
    @async.sleep(10)
    assert_eq(tracer.active_span_count(), 1)
    clock.advance_ms(15L)
    task.cancel()
    let _ : @Concurrent.Outcome[Unit, String] = task.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
    }
  })
  assert_eq(tracer.active_span_count(), 0)
  let after_cancel = tracer.completed_spans()
  let cancelled_snap = after_cancel[after_cancel.length() - 1]
  assert_eq(cancelled_snap.name, "slow.rpc")
  assert_eq(cancelled_snap.duration_ms, Some(15L))
  match cancelled_snap.status {
    Some(Interrupted(_)) => ()
    other =>
      fail(
        "expected Interrupted status on cancelled span, got: \{@debug.to_string(other)}",
      )
  }

  // Bounded completed ring buffer does not grow past max_completed (4)
  for i in 0..<10 {
    let s = tracer.start_span("bulk-\{i}")
    s.end()
  }
  assert_eq(tracer.completed_spans().length(), 4)
}

///|
test "Tracer::with_span_sync records Succeeded on normal return and Failed on raise" {
  let clock = @Concurrent.Clock::fake(start_ms=500L)
  let tracer = @Observe.Tracer::new(clock~)

  let ok_val = tracer.with_span_sync("sync.ok", span => {
    span.set_attribute("k", "v")
    clock.advance_ms(7L)
    123
  })
  assert_eq(ok_val, 123)
  assert_eq(tracer.active_span_count(), 0)

  let raised_res : Result[Int32, Error] = Ok(
    tracer.with_span_sync("sync.boom", _span => {
      clock.advance_ms(9L)
      fail("sync failure")
    }),
  ) catch {
    err => Err(err)
  }
  assert_true(raised_res is Err(_))
  assert_eq(tracer.active_span_count(), 0)

  let snaps = tracer.completed_spans()
  assert_eq(snaps.length(), 2)
  assert_eq(snaps[0].name, "sync.ok")
  assert_eq(snaps[0].duration_ms, Some(7L))
  assert_eq(snaps[0].status, Some(@Concurrent.ExitStatus::Succeeded))
  assert_eq(snaps[1].name, "sync.boom")
  assert_eq(snaps[1].duration_ms, Some(9L))
  match snaps[1].status {
    Some(Failed(_)) => ()
    other =>
      fail(
        "expected Failed status on raising sync span, got: \{@debug.to_string(other)}",
      )
  }
}

///|
test "MetricRegistry Counter, Gauge, Histogram, bounded Frequency overflow, and Prometheus text" {
  let reg = @Observe.MetricRegistry::new()

  let reqs = reg.counter(
    "http_requests_total",
    description="Total HTTP requests",
    incremental=true,
  )
  reqs.inc()
  reqs.inc(delta=4.0)
  reqs.inc(delta=-10.0) // incremental=true counter ignores negative
  assert_eq(reqs.value(), 5.0)

  let in_flight = reg.gauge("http_in_flight", description="Active requests")
  in_flight.set(3.0)
  in_flight.inc(delta=2.0)
  in_flight.dec()
  assert_eq(in_flight.value(), 4.0)

  // Unsorted + duplicate buckets must be normalized
  let lat = reg.histogram(
    "request_latency_ms",
    [50.0, 10.0, 50.0, 100.0][:],
    description="Request latency",
  )
  assert_eq(lat.boundaries(), [10.0, 50.0, 100.0])
  lat.observe(5.0)
  lat.observe(25.0)
  lat.observe(80.0)
  lat.observe(250.0)
  assert_eq(lat.count(), 4L)
  assert_eq(lat.sum(), 360.0)
  assert_eq(lat.min(), Some(5.0))
  assert_eq(lat.max(), Some(250.0))
  assert_eq(lat.cumulative_buckets(), [(10.0, 1L), (50.0, 2L), (100.0, 3L)])

  // Frequency cardinality cap prevents OOM via "__other__" overflow bucket
  let routes = reg.frequency(
    "route_hits",
    max_distinct_keys=3,
    description="Hits per route",
  )
  routes.record("/health", count=2L)
  routes.record("/login")
  routes.record("/orders")
  for i in 0..<500 {
    routes.record("/user/\{i}")
  }
  assert_eq(routes.distinct_count(), 3)
  assert_eq(routes.count_of("/health"), 2L)
  assert_eq(routes.other_count(), 500L)
  assert_eq(routes.count_of(@Observe.frequency_overflow_bucket), 500L)

  // Snapshot and Prometheus text exposition
  let snaps = reg.snapshot()
  assert_eq(snaps.length(), 4)
  let prom = reg.to_prometheus_text(prefix="svc")
  assert_true(prom.contains("# TYPE svc_http_requests_total counter"))
  assert_true(prom.contains("svc_http_requests_total 5"))
  assert_true(prom.contains("# TYPE svc_http_in_flight gauge"))
  assert_true(prom.contains("svc_http_in_flight 4"))
  assert_true(prom.contains("# TYPE svc_request_latency_ms histogram"))
  assert_true(prom.contains("svc_request_latency_ms_bucket{le=\"10\"} 1"))
  assert_true(prom.contains("svc_request_latency_ms_bucket{le=\"+Inf\"} 4"))
  assert_true(prom.contains("svc_request_latency_ms_sum 360"))
  assert_true(prom.contains("svc_route_hits{value=\"__other__\"} 500"))
}

///|
test "Logger logfmt formatting, dynamic_min_level, and make alias" {
  let clock = @Concurrent.Clock::fake(start_ms=250L)
  let lines : Array[String] = []
  let logfmt_logger = @Observe.Logger::logfmt(line => lines.push(line), clock~)
  let tracer = @Observe.Tracer::make(clock~)
  let span = tracer.start_span("checkout")
  logfmt_logger.info(
    "order \"created\"\nnext",
    annotations=[("user", "alice"), ("note", "has space=1"), ("empty", "")][:],
    span~,
  )
  span.end()
  assert_eq(lines.length(), 1)
  let line = lines[0]
  assert_true(line.contains("timestamp=1970-01-01T00:00:00.250Z"))
  assert_true(line.contains("level=INFO"))
  assert_true(line.contains("message=\"order \\\"created\\\"\\nnext\""))
  assert_true(line.contains("trace_id=\{span.trace_id()}"))
  assert_true(line.contains("span_id=\{span.span_id()}"))
  assert_true(line.contains("user=alice"))
  assert_true(line.contains("note=\"has space=1\""))
  // Like Effect, an empty value is written bare.
  assert_true(line.contains("empty="))

  // dynamic_min_level responds immediately to Ref[LogLevel] changes
  let min_lvl : Ref[@Observe.LogLevel] = { val: Warn, }
  let seen : Array[String] = []
  let dyn_log = @Observe.Logger::make(e => seen.push(e.message), clock~).dynamic_min_level(
    min_lvl,
  )
  dyn_log.info("dropped-1")
  dyn_log.warn("kept-1")
  min_lvl.val = Debug
  dyn_log.debug("kept-2")
  dyn_log.trace("dropped-2")
  min_lvl.val = Off
  dyn_log.fatal("dropped-3")
  assert_eq(seen, ["kept-1", "kept-2"])
}

///|
test "Tracer SpanKind, SpanLink, W3C traceparent round-trip & rejection, and OTLP JSON" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let tracer = @Observe.Tracer::make(clock~)
  let upstream_link : @Observe.SpanLink = {
    trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
    span_id: "00f067aa0ba902b7",
    attributes: [("origin", "queue")],
  }
  let span = tracer.start_span(
    "rpc.handle",
    kind=Server,
    links=[upstream_link][:],
    attributes=[("rpc.system", "grpc")][:],
  )
  assert_eq(span.kind(), @Observe.SpanKind::Server)
  assert_eq(span.links().length(), 1)
  span.add_link({
    trace_id: "11111111111111111111111111111111",
    span_id: "2222222222222222",
    attributes: [],
  })
  assert_eq(span.links().length(), 2)

  // W3C traceparent round-trip from generated Span IDs
  let tp_sampled = span.to_traceparent()
  assert_eq(
    @Observe.parse_traceparent(tp_sampled[:]),
    Some((span.trace_id(), span.span_id(), true)),
  )
  let tp_unsampled = span.to_traceparent(sampled=false)
  assert_eq(
    @Observe.parse_traceparent(tp_unsampled[:]),
    Some((span.trace_id(), span.span_id(), false)),
  )

  // Direct format_traceparent / parse_traceparent round-trip
  let formatted = @Observe.format_traceparent(
    trace_id="4bf92f3577b34da6a3ce929d0e0e4736",
    span_id="00f067aa0ba902b7",
    sampled=true,
  )
  assert_eq(
    formatted, "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  assert_eq(
    @Observe.parse_traceparent(formatted[:]),
    Some(("4bf92f3577b34da6a3ce929d0e0e4736", "00f067aa0ba902b7", true)),
  )

  // Invalid traceparent values MUST be rejected
  assert_eq(@Observe.parse_traceparent(""[:]), None)
  // Version ff is forbidden; future versions such as 01 parse (W3C Trace
  // Context, Effect HttpTraceContext), see observe_audit2_test.mbt.
  assert_eq(
    @Observe.parse_traceparent(
      "ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"[:],
    ),
    None,
  )
  assert_eq(
    @Observe.parse_traceparent(
      "00-00000000000000000000000000000000-00f067aa0ba902b7-01"[:],
    ),
    None,
  )
  assert_eq(
    @Observe.parse_traceparent(
      "00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01"[:],
    ),
    None,
  )
  assert_eq(
    @Observe.parse_traceparent(
      "00-4BF92F3577B34DA6A3CE929D0E0E4736-00f067aa0ba902b7-01"[:],
    ),
    None,
  )
  assert_eq(
    @Observe.parse_traceparent(
      "00-4bf92f3577b34da6a3ce929d0e0e473z-00f067aa0ba902b7-01"[:],
    ),
    None,
  )

  clock.advance_ms(25L)
  span.add_event("done")
  span.end()

  // Sync span with custom kind
  let res = tracer.with_span_sync("db.call", kind=Client, s => {
    assert_eq(s.kind(), @Observe.SpanKind::Client)
    7
  })
  assert_eq(res, 7)

  let otlp = tracer.to_otlp_json(service_name="billing-api")
  let parsed = @json.parse(otlp[:])
  assert_true(parsed is Object(_))
  assert_true(otlp.contains("\"resourceSpans\""))
  assert_true(otlp.contains("\"billing-api\""))
  assert_true(otlp.contains("\"rpc.handle\""))
  assert_true(otlp.contains("4bf92f3577b34da6a3ce929d0e0e4736"))
}

///|
test "MetricRegistry Summary quantiles, multi-dimensional labels, Prometheus escaping, and OTLP JSON" {
  let reg = @Observe.MetricRegistry::make()

  // Summary quantile estimation & bounded ring buffer
  let lat_sum = reg.summary(
    "rpc_duration_ms",
    quantiles=[0.5, 0.9, 0.99][:],
    max_samples=5,
    description="RPC duration summary",
  )
  assert_eq(lat_sum.quantile(0.5), None)
  for v in [50.0, 10.0, 40.0, 20.0, 30.0] {
    lat_sum.observe(v)
  }
  assert_eq(lat_sum.count(), 5L)
  assert_eq(lat_sum.sum(), 150.0)
  assert_eq(lat_sum.min(), Some(10.0))
  assert_eq(lat_sum.max(), Some(50.0))
  assert_eq(lat_sum.quantile(0.0), Some(10.0))
  assert_eq(lat_sum.quantile(0.5), Some(30.0))
  assert_eq(lat_sum.quantile(1.0), Some(50.0))
  // Nearest-rank quantiles (Effect): sorted[ceil(q * n) - 1].
  assert_eq(lat_sum.quantiles_snapshot(), [
    (0.5, Some(30.0)),
    (0.9, Some(50.0)),
    (0.99, Some(50.0)),
  ])

  // Bounded reservoir overwrites oldest samples while keeping exact count/sum/min/max
  let bounded = reg.summary(
    "bounded_summary",
    quantiles=[0.5][:],
    max_samples=3,
  )
  bounded.observe(1.0)
  bounded.observe(2.0)
  bounded.observe(3.0)
  bounded.observe(100.0)
  bounded.observe(200.0)
  bounded.observe(300.0)
  assert_eq(bounded.count(), 6L)
  assert_eq(bounded.sum(), 606.0)
  assert_eq(bounded.min(), Some(1.0))
  assert_eq(bounded.max(), Some(300.0))
  // Reservoir holds newest 3 samples: [100, 200, 300] -> median 200
  assert_eq(bounded.quantile(0.5), Some(200.0))

  // Multi-dimensional labels (canonicalized order) + tagged() on all metric types
  let req_base = reg.counter(
    "api_requests",
    labels=[("service", "edge"), ("env", "prod")][:],
    description="API requests",
  )
  assert_eq(req_base.labels(), [("env", "prod"), ("service", "edge")])
  req_base.inc(delta=2.0)
  let req_get = req_base.tagged([("method", "GET"), ("path", "/a\"b\n\\c")][:])
  req_get.inc(delta=3.0)
  // Idempotent lookup returns the exact same labeled counter
  let req_get_again = req_base.tagged(
    [("path", "/a\"b\n\\c"), ("method", "GET")][:],
  )
  req_get_again.inc(delta=1.0)
  assert_eq(req_get.value(), 4.0)

  let g = reg.gauge("active_conns", labels=[("region", "us")][:])
  g.set(7.0)
  let g_tagged = g.tagged([("pool", "primary")][:])
  g_tagged.set(3.0)
  assert_eq(g_tagged.labels(), [("pool", "primary"), ("region", "us")])

  let h = reg.histogram(
    "payload_bytes",
    [100.0, 500.0][:],
    labels=[("codec", "json")][:],
  )
  h.observe(64.0)
  let h2 = h.tagged([("dir", "in")][:])
  h2.observe(250.0)
  assert_eq(h2.labels(), [("codec", "json"), ("dir", "in")])

  let s_tagged = lat_sum.tagged([("endpoint", "pay")][:])
  s_tagged.observe(12.0)
  assert_eq(s_tagged.labels(), [("endpoint", "pay")])

  let f = reg.frequency("status_codes", labels=[("tier", "web")][:])
  f.record("200", count=5L)
  let f2 = f.tagged([("zone", "a")][:])
  f2.record("500")
  assert_eq(f2.labels(), [("tier", "web"), ("zone", "a")])

  // Prometheus text includes Summary, multi-dimensional labels, and proper escaping
  let prom = reg.to_prometheus_text()
  assert_true(prom.contains("# TYPE rpc_duration_ms summary"))
  assert_true(prom.contains("rpc_duration_ms{quantile=\"0.5\"} 30"))
  assert_true(prom.contains("rpc_duration_ms_sum 150"))
  assert_true(prom.contains("rpc_duration_ms_count 5"))
  assert_true(
    prom.contains("rpc_duration_ms{quantile=\"0.5\",endpoint=\"pay\"} 12"),
  )
  assert_true(
    prom.contains(
      "api_requests{env=\"prod\",method=\"GET\",path=\"/a\\\"b\\n\\\\c\",service=\"edge\"} 4",
    ),
  )
  assert_true(
    prom.contains("payload_bytes_bucket{le=\"100\",codec=\"json\"} 1"),
  )
  assert_true(
    prom.contains("status_codes{value=\"500\",tier=\"web\",zone=\"a\"} 1"),
  )

  // MetricSnapshot carries labels & SummarySnapshot
  let snaps = reg.snapshot()
  let mut saw_summary = false
  for snap in snaps {
    match snap {
      SummarySnapshot(name~, labels~, count~, ..) =>
        if name == "rpc_duration_ms" && labels == [("endpoint", "pay")] {
          assert_eq(count, 1L)
          saw_summary = true
        }
      _ => ()
    }
  }
  assert_true(saw_summary)

  // OTLP JSON output is valid JSON containing all metric types
  let otlp = reg.to_otlp_json(service_name="payments-svc")
  let parsed = @json.parse(otlp[:])
  assert_true(parsed is Object(_))
  assert_true(otlp.contains("\"resourceMetrics\""))
  assert_true(otlp.contains("\"payments-svc\""))
  assert_true(otlp.contains("\"rpc_duration_ms\""))
  assert_true(otlp.contains("\"quantileValues\""))
  assert_true(otlp.contains("\"explicitBounds\""))
}
