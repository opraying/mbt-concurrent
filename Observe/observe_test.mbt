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
  assert_true(console_lines[0].contains("WARN warn-0"))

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
        @async.sleep(300)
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
  )
  reqs.inc()
  reqs.inc(delta=4.0)
  reqs.inc(delta=-10.0) // monotonic counter ignores negative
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
