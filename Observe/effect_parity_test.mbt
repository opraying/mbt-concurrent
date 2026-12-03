///|
test "LogLevel ordering, ordinal alias, values/all_levels, and from_string/parse" {
  let levels = @Observe.LogLevel::values()
  assert_eq(levels, @Observe.LogLevel::all_levels())
  assert_eq(levels, [
    @Observe.LogLevel::All,
    Trace,
    Debug,
    Info,
    Warn,
    Error,
    Fatal,
    Off,
  ])

  for i in 0..<levels.length() {
    let a = levels[i]
    assert_eq(a.get_ordinal(), a.ordinal())
    assert_eq(a.get_ordinal(), i)
    for j in 0..<levels.length() {
      let b = levels[j]
      assert_eq(a.is_greater_than(b), i > j)
      assert_eq(a.is_greater_than_or_equal_to(b), i >= j)
      assert_eq(a.is_less_than(b), i < j)
      assert_eq(a.is_less_than_or_equal_to(b), i <= j)
    }
  }

  assert_true(@Observe.LogLevel::Error.is_enabled(@Observe.LogLevel::Info))
  assert_false(@Observe.LogLevel::Debug.is_enabled(@Observe.LogLevel::Info))
  assert_false(@Observe.LogLevel::Off.is_enabled(@Observe.LogLevel::Trace))
  assert_false(@Observe.LogLevel::Fatal.is_enabled(@Observe.LogLevel::Off))

  // from_string / parse decode exactly Effect's literals.
  for
    pair in [
      ("All", @Observe.LogLevel::All),
      ("Trace", Trace),
      ("Debug", Debug),
      ("Info", Info),
      ("Warn", Warn),
      ("Error", Error),
      ("Fatal", Fatal),
      ("None", Off),
    ] {
    assert_eq(@Observe.LogLevel::from_string(pair.0), Some(pair.1))
    assert_eq(@Observe.LogLevel::parse(pair.0), Some(pair.1))
  }
  assert_eq(@Observe.LogLevel::from_string("trace"), None)
  assert_eq(@Observe.LogLevel::from_string(" Info"), None)
  // from_string_lenient takes user input.
  assert_eq(
    @Observe.LogLevel::from_string_lenient("  ALL \t"),
    Some(@Observe.LogLevel::All),
  )
  assert_eq(
    @Observe.LogLevel::from_string_lenient("warning"),
    Some(@Observe.LogLevel::Warn),
  )
  assert_eq(
    @Observe.LogLevel::from_string_lenient("off"),
    Some(@Observe.LogLevel::Off),
  )
  assert_eq(@Observe.LogLevel::from_string_lenient("verbose"), None)
  assert_eq(@Observe.LogLevel::parse(""), None)
}

///|
test "Logger formatters, from_sink, map/map_input, filter_log_level, zip, and console hooks" {
  let clock = @Concurrent.Clock::fake(start_ms=500L)
  let entry : @Observe.LogEntry = {
    timestamp_ms: 500L,
    level: Warn,
    message: "slow query",
    annotations: [("db", "primary")],
    span_id: Some("0000000000000002"),
    trace_id: Some("00000000000000000000000000000001"),
    fiber_id: None,
    log_spans: [],
    cause: None,
  }

  let json_line = @Observe.Logger::format_json(entry)
  assert_true(json_line.contains("\"level\":\"WARN\""))
  assert_true(json_line.contains("\"message\":\"slow query\""))
  assert_eq(json_line, @Observe.Logger::format_structured(entry).stringify())

  let logfmt_line = @Observe.Logger::format_logfmt(entry)
  assert_eq(logfmt_line, @Observe.Logger::format_log_fmt(entry))
  assert_true(logfmt_line.contains("message=\"slow query\""))
  assert_true(logfmt_line.contains("db=primary"))

  let simple_line = @Observe.Logger::format_simple(entry)
  assert_true(simple_line.contains("timestamp=1970-01-01T00:00:00.500Z"))
  assert_true(simple_line.contains("level=WARN"))
  assert_true(simple_line.contains("message=\"slow query\""))

  let pretty_plain = @Observe.Logger::format_pretty(entry)
  assert_true(pretty_plain.contains("[00:00:00.500] WARN: slow query"))
  assert_true(pretty_plain.contains("\n  db: primary"))
  let pretty_color = @Observe.Logger::format_pretty(entry, colors=true)
  assert_true(pretty_color.contains("\u001b[33mWARN\u001b[0m"))

  // Pluggable sink hook + map + map_input + filter_log_level + zip
  let sink_a : Array[String] = []
  let sink_b : Array[String] = []
  let logger_a = @Observe.Logger::from_sink(
    line => sink_a.push(line),
    format=@Observe.Logger::format_simple,
    clock~,
  )
  let logger_b = @Observe.Logger::console_pretty(
    sink=line => sink_b.push(line),
    clock~,
  )
  let pipeline = logger_a
    .zip(logger_b)
    .filter_log_level(Info)
    .map_input(msg => "[svc] " + msg)
    .map(e => { ..e, annotations: [..e.annotations, ("mapped", "yes")], })

  pipeline.debug("dropped")
  pipeline.info("ready")
  assert_eq(sink_a.length(), 1)
  assert_eq(sink_b.length(), 1)
  assert_true(sink_a[0].contains("message=\"[svc] ready\""))
  assert_true(sink_a[0].contains("mapped=yes"))
  assert_true(sink_b[0].contains("INFO: [svc] ready"))

  // Console logfmt, json, structured, default_logger with pluggable sinks
  let out_default : Array[String] = []
  let out_logfmt : Array[String] = []
  let out_json : Array[String] = []
  let out_struct : Array[String] = []
  @Observe.Logger::default_logger(sink=s => out_default.push(s), clock~).info(
    "d",
  )
  @Observe.Logger::console_log_fmt(sink=s => out_logfmt.push(s), clock~).info(
    "l",
  )
  @Observe.Logger::console_json(sink=s => out_json.push(s), clock~).info("j")
  @Observe.Logger::console_structured(sink=s => out_struct.push(s), clock~).info(
    "s",
  )
  assert_eq(out_default.length(), 1)
  assert_eq(out_logfmt.length(), 1)
  assert_eq(out_json.length(), 1)
  assert_eq(out_struct.length(), 1)
  assert_true(out_logfmt[0].contains("message=l"))
  assert_true(out_json[0].contains("\"message\":\"j\""))
  assert_true(out_struct[0].contains("\"message\":\"s\""))

  // with_console_log, with_console_error, with_leveled_console via TestConsole
  let tc = @Concurrent.TestConsole::make()
  let console = tc.as_console()
  let log_c = @Observe.Logger::with_console_log(
    @Observe.Logger::format_simple,
    console~,
    clock~,
  )
  log_c.warn("as-info")
  let err_c = @Observe.Logger::with_console_error(
    @Observe.Logger::format_simple,
    console~,
    clock~,
  )
  err_c.info("as-error")
  let leveled = @Observe.Logger::with_leveled_console(
    @Observe.Logger::format_simple,
    console~,
    clock~,
  )
  leveled.trace("t")
  leveled.debug("d")
  leveled.info("i")
  leveled.warn("w")
  leveled.error("e")
  leveled.fatal("f")
  let entries = tc.entries()
  assert_eq(entries.length(), 8)
  assert_eq(entries[0].0, @Concurrent.ConsoleLevel::Info)
  assert_eq(entries[1].0, @Concurrent.ConsoleLevel::Error)
  assert_eq(entries[2].0, @Concurrent.ConsoleLevel::Trace)
  assert_eq(entries[3].0, @Concurrent.ConsoleLevel::Debug)
  assert_eq(entries[4].0, @Concurrent.ConsoleLevel::Info)
  assert_eq(entries[5].0, @Concurrent.ConsoleLevel::Warn)
  assert_eq(entries[6].0, @Concurrent.ConsoleLevel::Error)
  assert_eq(entries[7].0, @Concurrent.ConsoleLevel::Error)
}

///|
test "Logger::batched deterministic batch size, clock interval flush, and tracer_logger" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let batches : Array[Array[String]] = []
  let (batched, flush_now) = @Observe.Logger::with_batched(
    entries => {
      let msgs : Array[String] = []
      for e in entries {
        msgs.push(e.message)
      }
      batches.push(msgs)
    },
    max_batch_size=3,
    flush_interval_ms=100L,
    clock~,
  )

  // Empty flush is a no-op
  flush_now()
  assert_eq(batches.length(), 0)

  // Batch size trigger at 3 entries
  batched.info("m1")
  batched.info("m2")
  assert_eq(batches.length(), 0)
  batched.info("m3")
  assert_eq(batches, [["m1", "m2", "m3"]])

  // Time window trigger: advance >= 100ms before next entry flushes previous partial batch
  batched.info("m4")
  assert_eq(batches.length(), 1)
  clock.advance_ms(120L)
  batched.info("m5")
  assert_eq(batches, [["m1", "m2", "m3"], ["m4"]])

  // Manual flush drains remainder
  flush_now()
  assert_eq(batches, [["m1", "m2", "m3"], ["m4"], ["m5"]])

  // tracer_logger records SpanEvent on active span and ignores ended/None spans
  let tracer = @Observe.Tracer::native_tracer(clock~)
  let current : Ref[@Observe.Span?] = { val: None, }
  let tlog = @Observe.Logger::tracer_logger(() => current.val, clock~)
  tlog.info("no-span-yet")
  let span = tracer.start_span("work")
  current.val = Some(span)
  clock.advance_ms(15L)
  tlog.warn("cache-miss", annotations=[("key", "u42")][:])
  span.end()
  tlog.error("after-end")
  let snap = span.snapshot()
  assert_eq(snap.events.length(), 1)
  assert_eq(snap.events[0].name, "cache-miss")
  assert_eq(snap.events[0].attributes, [
    ("key", "u42"),
    ("effect.logLevel", "WARN"),
  ])
}

///|
async test "Tracer external_span, child/link helpers, and cancellation hygiene" {
  let clock = @Concurrent.Clock::fake(start_ms=2000L)
  let tracer = @Observe.Tracer::make(clock~)

  let ext = @Observe.Tracer::external_span(
    trace_id="4bf92f3577b34da6a3ce929d0e0e4736",
    span_id="00f067aa0ba902b7",
  )
  assert_true(ext.sampled)
  let tp = ext.to_traceparent()
  assert_eq(tp, "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
  assert_eq(@Observe.ExternalSpan::from_traceparent(tp[:]), Some(ext))
  assert_eq(@Observe.ExternalSpan::from_traceparent("invalid"[:]), None)

  let root = tracer.start_span_with_external_parent(
    "edge.ingress",
    ext,
    kind=Server,
    links=[ext.to_link(attributes=[("rel", "remote")][:])][:],
  )
  clock.advance_ms(10L)
  let child = tracer.start_child_span(
    root,
    "service.call",
    kind=Client,
    links=[root.to_link(attributes=[("rel", "caller")][:])][:],
  )
  clock.advance_ms(25L)
  child.end()
  root.end()

  let snaps = tracer.completed_spans()
  assert_eq(snaps.length(), 2)
  assert_eq(snaps[0].name, "service.call")
  assert_eq(snaps[0].trace_id, ext.trace_id)
  assert_eq(snaps[0].parent_span_id, Some(root.span_id()))
  assert_eq(snaps[0].duration_ms, Some(25L))
  assert_eq(snaps[0].links[0].span_id, root.span_id())
  assert_eq(snaps[1].name, "edge.ingress")
  assert_eq(snaps[1].trace_id, ext.trace_id)
  assert_eq(snaps[1].parent_span_id, Some(ext.span_id))
  assert_eq(snaps[1].duration_ms, Some(35L))
  assert_eq(snaps[1].links[0].span_id, ext.span_id)

  // Cancellation during with_span_async records Interrupted via defer
  let parent = tracer.start_span("cancel-parent")
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      tracer.with_span_async("cancel-child", parent~, _s => {
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(())
      })
    })
    @async.pause()
    clock.advance_ms(12L)
    task.cancel()
    let _ : @Concurrent.Outcome[Unit, String] = task.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
    }
  })
  parent.end()
  assert_eq(tracer.active_span_count(), 0)
  let all = tracer.completed_spans()
  let cancelled = all[all.length() - 2]
  assert_eq(cancelled.name, "cancel-child")
  assert_eq(cancelled.parent_span_id, Some(parent.span_id()))
  assert_eq(cancelled.duration_ms, Some(12L))
  assert_true(cancelled.status is Some(@Concurrent.ExitStatus::Interrupted(_)))
}

///|
async test "Metric boundaries, timers, update/modify/value, map_input, constant_input, windowed summary, remove/dump" {
  // MetricBoundaries constructors + MetricRegistry helpers
  let from_arr = @Observe.MetricBoundaries::from_array(
    [-5.0, 0.0, 10.0, 10.0, 25.0, 50.0][:],
  )
  assert_eq(from_arr.values(), [10.0, 25.0, 50.0])
  assert_eq(
    @Observe.MetricRegistry::boundaries_from_iterable([-1.0, 5.0, 2.0, 5.0][:]),
    [5.0, 2.0, 1.0 / 0.0],
  )
  let lin = @Observe.MetricBoundaries::linear(start=10.0, width=20.0, count=5)
  assert_eq(lin.values(), [10.0, 30.0, 50.0, 70.0])
  assert_eq(
    @Observe.MetricRegistry::linear_boundaries(start=10.0, width=20.0, count=5),
    [10.0, 30.0, 50.0, 70.0, 1.0 / 0.0],
  )
  let exp = @Observe.MetricBoundaries::exponential(
    start=1.0,
    factor=2.0,
    count=5,
  )
  assert_eq(exp.values(), [1.0, 2.0, 4.0, 8.0])
  assert_eq(
    @Observe.MetricRegistry::exponential_boundaries(
      start=1.0,
      factor=2.0,
      count=5,
    ),
    [1.0, 2.0, 4.0, 8.0, 1.0 / 0.0],
  )
  assert_eq(
    @Observe.MetricBoundaries::linear(start=1.0, width=1.0, count=1).values(),
    [],
  )

  let reg = @Observe.MetricRegistry::make()
  let clock = @Concurrent.Clock::fake(start_ms=100L)

  // Counter: tagged_with_labels, with_attributes, update, modify, map_input, with_constant_input
  let c = reg.counter("jobs_total").tagged_with_labels([("env", "prod")][:])
  let c_same = reg.counter("jobs_total").with_attributes([("env", "prod")][:])
  c.update(2.0)
  c_same.modify(3.0)
  let c_str = c.map_input((s : String) => s.length().to_double())
  c_str.record("abcd")
  let c_const = c.with_constant_input(1.0)
  c_const()
  assert_eq(c.value(), 10.0)

  // Gauge: update sets, modify adds signed delta
  let g = reg.gauge("temp_c").with_attributes([("zone", "a")][:])
  g.update(20.0)
  g.modify(5.0)
  g.modify(-3.0)
  assert_eq(g.value(), 22.0)
  let g_rec = g
    .map_input((n : Int32) => n.to_double())
    .map_input((s : String) => s.length())
  g_rec.update("hello")
  assert_eq(g.value(), 5.0)
  let g_reset = g.with_constant_input(0.0)
  g_reset()
  assert_eq(g.value(), 0.0)

  // Timer (default and custom boundaries) + observe_duration + time_sync + time_async (with cancellation)
  let t_default = reg.timer("rpc_latency", labels=[("svc", "auth")][:])
  assert_eq(t_default.labels(), [("svc", "auth"), ("time_unit", "milliseconds")])
  t_default.observe_duration(@Concurrent.Duration::millis(120L))
  assert_eq(t_default.count(), 1L)
  assert_eq(t_default.sum(), 120.0)

  let t_custom = reg.timer("db_latency", boundaries=[10.0, 50.0, 100.0][:])
  let sync_res = t_custom.time_sync(clock, () => {
    clock.advance_ms(35L)
    42
  })
  assert_eq(sync_res, 42)
  assert_eq(t_custom.count(), 1L)
  assert_eq(t_custom.sum(), 35.0)

  // Cancelled time_async still records elapsed time via defer
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      t_custom.time_async(clock, () => {
        clock.advance_ms(20L)
        @async.sleep(60_000)
        @Concurrent.Outcome::Success(())
      })
    })
    @async.pause()
    clock.advance_ms(5L)
    task.cancel()
    let _ : @Concurrent.Outcome[Unit, String] = task.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
    }
  })
  assert_eq(t_custom.count(), 2L)
  assert_eq(t_custom.sum(), 60.0)
  assert_true(
    t_custom.value() is @Observe.MetricSnapshot::HistogramSnapshot(count=2L, ..),
  )

  // Frequency: update, modify, value, map_input, with_constant_input
  let freq = reg.frequency("http_status").tagged_with_labels([("api", "v1")][:])
  freq.update("200")
  freq.modify("200")
  let freq_int = freq.map_input((code : Int32) => code.to_string())
  freq_int.record(404)
  let mark_500 = freq.with_constant_input("500")
  mark_500()
  assert_eq(freq.count_of("200"), 2L)
  assert_eq(freq.count_of("404"), 1L)
  assert_eq(freq.count_of("500"), 1L)
  assert_true(freq.value() is @Observe.MetricSnapshot::FrequencySnapshot(..))

  // Summary with sliding timestamp window
  let sw = reg.summary(
    "window_latency",
    max_age_ms=100L,
    quantiles=[0.5][:],
    clock~,
  )
  sw.observe_at(10.0, clock.now_ms())
  clock.advance_ms(60L)
  sw.observe(20.0)
  // Nearest-rank median of [10, 20] (Effect: sorted[ceil(0.5 * 2) - 1]).
  assert_eq(sw.quantile(0.5), Some(10.0))
  // Advance past 100ms from first observation (now elapsed=120ms for first, 60ms for second)
  clock.advance_ms(60L)
  assert_eq(sw.quantile(0.5), Some(20.0))
  assert_true(
    // Count, sum, min and max cover the summary's lifetime, like Effect.
    sw.value() is @Observe.MetricSnapshot::SummarySnapshot(count=2L, ..),
  )

  // dump & remove
  let text = reg.dump()
  assert_true(text.contains("name=jobs_total"))
  assert_true(text.contains("attributes=[env: prod]"))
  assert_true(text.contains("window_latency"))
  assert_true(reg.remove("jobs_total", labels=[("env", "prod")][:]))
  assert_false(reg.remove("jobs_total", labels=[("env", "prod")][:]))
  let after_labeled_remove = reg.dump()
  assert_false(after_labeled_remove.contains("attributes=[env: prod]"))
  assert_true(reg.remove("jobs_total"))
  let after_all_remove = reg.dump()
  assert_false(after_all_remove.contains("jobs_total"))
}
