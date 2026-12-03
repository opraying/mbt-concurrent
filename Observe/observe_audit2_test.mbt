// Second audit pass over Observe: OTLP span status parity with Effect, W3C
// traceparent versioning, logfmt key sanitizing, and untested Logger, Span,
// Tracer and MetricRegistry surface.

///|
fn audit2_span_json(
  tracer : @Observe.Tracer,
  name : String,
) -> Map[String, Json] {
  let parsed = @json.parse(tracer.to_otlp_json()) catch {
    _ => abort("bad json")
  }
  guard parsed
    is Object(
      {
        "resourceSpans": Array(
          [
            Object(
              {
                "scopeSpans": Array([Object({ "spans": Array(spans), .. })]),
                ..
              },
            ),
          ],
        ),
        ..
      },
    ) else {
    abort("unexpected OTLP shape")
  }
  for s in spans {
    if s is Object(m) && m.get("name") == Some(Json::string(name)) {
      return m
    }
  }
  abort("span \{name} not found")
}

///|
fn audit2_has_attr(
  span : Map[String, Json],
  key : String,
  value : Json,
) -> Bool {
  guard span.get("attributes") is Some(Array(attrs)) else { return false }
  attrs
  .iter()
  .any(a => {
    a is Object(m) &&
    m.get("key") == Some(Json::string(key)) &&
    m.get("value") == Some(value)
  })
}

///|
test "Tracer.to_otlp_json: span status matches Effect's OTLP tracer" {
  let clock = @Concurrent.TestClock::new(start_ms=1000L).as_clock()
  let tracer = @Observe.Tracer::new(rng=@Concurrent.Random::seeded(1UL), clock~)
  tracer.start_span("ok", attributes=[("k", "v")]).end()
  tracer.start_span("failed").end(status=Failed("boom"))
  tracer
  .start_span("defect")
  .end(status=Defected({ message: "kaput", location: "here", }))
  tracer
  .start_span("interrupted")
  .end(status=Interrupted(UserRequested("stop")))
  let ok = audit2_span_json(tracer, "ok")
  assert_eq(ok.get("status"), Some({ "code": 0 }))
  assert_true(audit2_has_attr(ok, "k", { "stringValue": "v" }))
  assert_eq(ok.get("events"), Some(Json::array([])))
  let failed = audit2_span_json(tracer, "failed")
  assert_eq(failed.get("status"), Some({ "code": 2, "message": "boom" }))
  guard failed.get("events") is Some(Array([Object(ev)])) else {
    fail("expected one exception event")
  }
  assert_eq(ev.get("name"), Some(Json::string("exception")))
  assert_eq(ev.get("timeUnixNano"), Some(Json::string("1000000000")))
  assert_true(
    audit2_has_attr(ev, "exception.type", { "stringValue": "Failure" }),
  )
  assert_true(
    audit2_has_attr(ev, "exception.message", { "stringValue": "boom" }),
  )
  let defect = audit2_span_json(tracer, "defect")
  assert_eq(defect.get("status"), Some({ "code": 2, "message": "kaput" }))
  // Interruption is Unset plus the effect.fiber.interrupted attribute, not Error.
  let interrupted = audit2_span_json(tracer, "interrupted")
  assert_eq(interrupted.get("status"), Some({ "code": 0 }))
  assert_true(
    audit2_has_attr(interrupted, "effect.fiber.interrupted", {
      "boolValue": true,
    }),
  )
  assert_eq(interrupted.get("events"), Some(Json::array([])))
}

///|
async test "Tracer.to_otlp_json: a cancelled with_span_async span exports as interrupted" {
  let tracer = @Observe.Tracer::new()
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      let _ : @Concurrent.Outcome[Unit, String] = tracer.with_span_async(
        "slow",
        _span => {
          @async.sleep(60000)
          @Concurrent.Outcome::Success(())
        },
      )
    })
    @async.pause()
    task.cancel()
  })
  let span = audit2_span_json(tracer, "slow")
  assert_eq(span.get("status"), Some({ "code": 0 }))
  assert_true(
    audit2_has_attr(span, "effect.fiber.interrupted", { "boolValue": true }),
  )
  assert_eq(tracer.active_span_count(), 0)
}

///|
test "parse_traceparent: future versions parse per W3C Trace Context" {
  let tid = "4bf92f3577b34da6a3ce929d0e0e4736"
  let sid = "00f067aa0ba902b7"
  assert_eq(
    @Observe.parse_traceparent("01-\{tid}-\{sid}-01"),
    Some((tid, sid, true)),
  )
  assert_eq(
    @Observe.parse_traceparent("cc-\{tid}-\{sid}-00"),
    Some((tid, sid, false)),
  )
  // Future versions may append fields after a '-'.
  assert_eq(
    @Observe.parse_traceparent(
      "cc-\{tid}-\{sid}-01-what-the-future-will-be-like",
    ),
    Some((tid, sid, true)),
  )
  assert_eq(
    @Observe.ExternalSpan::from_traceparent("02-\{tid}-\{sid}-01-x"),
    Some(
      @Observe.Tracer::external_span(trace_id=tid, span_id=sid, sampled=true),
    ),
  )
  // Version 00 must be exactly 55 characters.
  assert_eq(@Observe.parse_traceparent("00-\{tid}-\{sid}-01-extra"), None)
  // ff is invalid, versions are lowercase hex, and extra fields need a '-'.
  for
    bad in [
      "ff-\{tid}-\{sid}-01",
      "FF-\{tid}-\{sid}-01",
      "0A-\{tid}-\{sid}-01",
      "zz-\{tid}-\{sid}-01",
      "01-\{tid}-\{sid}-01x",
      "01-\{tid}-\{sid}-0",
      "01-\{tid}-\{sid}",
      "01-00000000000000000000000000000000-\{sid}-01",
      "01-\{tid}-0000000000000000-01",
      "01-\{tid}-\{sid}-0g",
    ] {
    assert_eq(@Observe.parse_traceparent(bad), None, msg=bad)
  }
}

///|
test "LogEntry logfmt and simple lines: keys cannot split or forge lines" {
  let entry : @Observe.LogEntry = {
    timestamp_ms: 5L,
    level: Info,
    message: "hi\u{1b}[31m",
    annotations: [
      ("user id=\"x\"\nlevel", "a b"),
      ("ok", "plain"),
      ("ctl", "a\u{0}b"),
    ],
    span_id: None,
    trace_id: None,
    fiber_id: None,
    log_spans: [],
    cause: None,
  }
  let logfmt = entry.to_logfmt_line()
  // Effect's logfmt only quotes values with white space, `"` or `=`.
  assert_eq(
    logfmt, "timestamp=1970-01-01T00:00:00.005Z level=INFO message=hi\u{1b}[31m user_id__x__level=\"a b\" ok=plain ctl=a\u{0}b",
  )
  assert_false(logfmt.contains("\n"))
  let simple = entry.to_simple_line()
  assert_eq(simple, logfmt)
  let multiline : @Observe.LogEntry = {
    ..entry,
    message: "a\nb",
    annotations: [],
  }
  assert_eq(
    multiline.to_logfmt_line(),
    "timestamp=1970-01-01T00:00:00.005Z level=INFO message=\"a\\nb\"",
  )
  assert_eq(
    multiline.to_simple_line(),
    "timestamp=1970-01-01T00:00:00.005Z level=INFO message=\"a\nb\"",
  )
  // Unicode white space in values is quoted, like JavaScript's \s.
  let nbsp : @Observe.LogEntry = {
    ..entry,
    message: "a\u{a0}b",
    annotations: [],
  }
  assert_eq(
    nbsp.to_logfmt_line(),
    "timestamp=1970-01-01T00:00:00.005Z level=INFO message=\"a\u{a0}b\"",
  )
  assert_eq(@Observe.Logger::format_logfmt(entry), logfmt)
  assert_eq(@Observe.Logger::format_simple(entry), simple)
}

///|
test "LogEntry console, structured and level names" {
  let entry : @Observe.LogEntry = {
    timestamp_ms: 7L,
    level: Warn,
    message: "disk",
    annotations: [("pct", "93")],
    span_id: Some("s1"),
    trace_id: Some("t1"),
    fiber_id: None,
    log_spans: [],
    cause: None,
  }
  assert_eq(
    entry.to_console_line(),
    "[00:00:00.007] WARN: disk { pct: '93' } trace_id=t1 span_id=s1",
  )
  assert_eq(entry.to_structured(), {
    "message": "disk",
    "level": "WARN",
    "timestamp": "1970-01-01T00:00:00.007Z",
    "annotations": { "pct": "93" },
    "spans": {},
    "trace_id": "t1",
    "span_id": "s1",
  })
  let bare : @Observe.LogEntry = {
    ..entry,
    annotations: [],
    span_id: None,
    trace_id: None,
  }
  assert_eq(bare.to_structured(), {
    "message": "disk",
    "level": "WARN",
    "timestamp": "1970-01-01T00:00:00.007Z",
    "annotations": {},
    "spans": {},
  })
  assert_eq(@Observe.LogLevel::values().map(l => l.as_str()), [
    "TRACE", "DEBUG", "INFO", "WARN", "ERROR", "FATAL", "OFF",
  ])
  for l in @Observe.LogLevel::values() {
    if l != Off {
      assert_eq(@Observe.LogLevel::from_string(l.as_str()), Some(l))
    }
  }
}

///|
test "Logger.console_logfmt and console_pretty_tty write through their sink" {
  let clock = @Concurrent.TestClock::new(start_ms=42L).as_clock()
  let lines : Array[String] = []
  let lf = @Observe.Logger::console_logfmt(sink=l => lines.push(l), clock~)
  lf.info("started", annotations=[("port", "8080")])
  let tty = @Observe.Logger::console_pretty_tty(sink=l => lines.push(l), clock~)
  tty.error("failed")
  let plain = @Observe.Logger::console_pretty_tty(
    sink=l => lines.push(l),
    colors=false,
    clock~,
  )
  plain.debug("quiet")
  assert_eq(lines, [
    "timestamp=1970-01-01T00:00:00.042Z level=INFO message=started port=8080", "\u{1b}[37m[00:00:00.042]\u{1b}[0m \u{1b}[31mERROR\u{1b}[0m: \u{1b}[1m\u{1b}[36mfailed\u{1b}[0m",
    "[00:00:00.042] DEBUG: quiet",
  ])
  // Off is never emitted, whatever the logger.
  lf.log(Off, "never")
  assert_eq(lines.length(), 3)
}

///|
test "InMemoryLogSink: clear keeps the capacity and the dropped count" {
  let (logger, sink) = @Observe.Logger::in_memory(max_entries=2)
  logger.info("a")
  logger.info("b")
  logger.info("c")
  assert_eq(sink.len(), 2)
  assert_eq(sink.dropped_count(), 1L)
  assert_eq(sink.entries().map(e => e.message), ["b", "c"])
  sink.clear()
  assert_eq(sink.len(), 0)
  assert_eq(sink.entries(), [])
  assert_eq(sink.max_entries(), 2)
  assert_eq(sink.dropped_count(), 1L)
  logger.info("d")
  assert_eq(sink.entries().map(e => e.message), ["d"])
  // A zero-capacity sink drops everything.
  let (zero_logger, zero) = @Observe.Logger::in_memory(max_entries=0)
  zero_logger.info("x")
  assert_eq((zero.len(), zero.dropped_count()), (0, 1L))
}

///|
test "MetricRegistry.register_unsafe: a stale handle cannot remove a newer registration" {
  let reg = @Observe.MetricRegistry::new()
  let snap = fn(v : Double) -> @Observe.MetricSnapshot {
    CounterSnapshot(name="custom", description="", labels=[], value=v)
  }
  let first = reg.register_unsafe("custom", () => snap(1.0))
  let second = reg.register_unsafe("custom", () => snap(2.0))
  assert_eq(reg.snapshot(), [snap(2.0)])
  // The replaced handle no longer owns the key.
  assert_false(first.unregister())
  assert_eq(reg.snapshot(), [snap(2.0)])
  assert_true(second.unregister())
  assert_eq(reg.snapshot(), [])
  assert_false(second.unregister())
  // A regular counter with the same name and labels is a separate series (Effect
  // keys series by kind): unregistering the custom producer never removes it.
  let third = reg.register_unsafe("x", () => snap(3.0), labels=[("a", "1")])
  ignore(reg.counter("x", labels=[("a", "1")][:]))
  assert_true(third.unregister())
  assert_eq(reg.counter_is_incremental("x", labels=[("a", "1")]), Some(false))
}

///|
test "MetricRegistry: counter_is_incremental, boundaries_from_array and labeled summary" {
  let reg = @Observe.MetricRegistry::new()
  ignore(reg.counter("mono", incremental=true))
  ignore(reg.counter("free"))
  ignore(reg.gauge("g"))
  assert_eq(reg.counter_is_incremental("mono"), Some(true))
  assert_eq(reg.counter_is_incremental("free"), Some(false))
  assert_eq(reg.counter_is_incremental("g"), None)
  assert_eq(reg.counter_is_incremental("missing"), None)
  // Like Effect's boundariesFromIterable: the distinct positive values in
  // their original order, then +Infinity.
  assert_eq(
    @Observe.MetricRegistry::boundaries_from_array([
      5.0,
      1.0,
      5.0,
      -1.0,
      0.0,
      1.0 / 0.0,
      2.5,
    ]),
    [5.0, 1.0, 1.0 / 0.0, 2.5, 1.0 / 0.0],
  )
  let s1 = reg.summary(
    "lat",
    labels=[("b", "2"), ("a", "1")][:],
    description="latency",
  )
  let s2 = reg.summary("lat", labels=[("a", "1"), ("b", "2")][:])
  // Label order is canonicalized, so both calls return the same summary.
  s1.observe(10.0)
  s2.observe(20.0)
  assert_eq(s1.description(), "latency")
  match s2.value() {
    SummarySnapshot(count~, sum~, labels~, ..) => {
      assert_eq(count, 2L)
      assert_eq(sum, 30.0)
      assert_eq(labels, [("a", "1"), ("b", "2")])
    }
    other => fail("unexpected snapshot \{other}")
  }
}

///|
test "Span and Tracer: is_ended, start_ms, clear and ended-span immutability" {
  let tc = @Concurrent.TestClock::new(start_ms=100L)
  let tracer = @Observe.Tracer::new(
    rng=@Concurrent.Random::seeded(2UL),
    clock=tc.as_clock(),
  )
  let span = tracer.start_span("op")
  assert_eq(span.start_ms(), 100L)
  assert_false(span.is_ended())
  assert_eq(span.duration_ms(), None)
  ignore(tc.adjust(5L))
  span.end()
  assert_true(span.is_ended())
  assert_eq(span.duration_ms(), Some(5L))
  // Mutations after end are ignored and a second end is a no-op.
  span.set_attribute("late", "x")
  span.add_event("late")
  span.end(status=Failed("late"))
  let snap = span.snapshot()
  assert_eq(snap.attributes, [])
  assert_eq(snap.events, [])
  assert_eq(snap.status, Some(Succeeded))
  assert_eq(tracer.completed_spans().length(), 1)
  tracer.clear()
  assert_eq(tracer.completed_spans(), [])
  assert_true(tracer.to_otlp_json().contains("\"spans\":[]"))
}
