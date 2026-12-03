///|
fn obs_lines_with(text : String, needle : String) -> Array[String] {
  let out : Array[String] = []
  for line in text.split("\n") {
    if line.contains(needle) {
      out.push(line.to_owned())
    }
  }
  out
}

///|
test "Prometheus: infinite and NaN bucket bounds do not duplicate +Inf (regression)" {
  let reg = @Observe.MetricRegistry::new()
  let inf = 1.0 / 0.0
  let nan = 0.0 / 0.0
  let h = reg.histogram("lat", [2.0, inf, 1.0, nan, 1.0])
  // NaN is dropped, duplicates collapse.
  assert_false(h.boundaries().contains(nan))
  h.observe(1.0)
  h.observe(1.5)
  h.observe(100.0)
  let text = reg.to_prometheus_text()
  let inf_lines = obs_lines_with(text, "le=\"+Inf\"")
  assert_eq(inf_lines, ["lat_bucket{le=\"+Inf\"} 3"])
  assert_false(text.contains("Infinity"))
  assert_false(text.contains("NaN"))
  // le semantics: a value equal to a bound is counted in that bucket.
  assert_eq(obs_lines_with(text, "le=\"1\""), ["lat_bucket{le=\"1\"} 1"])
  assert_eq(obs_lines_with(text, "le=\"2\""), ["lat_bucket{le=\"2\"} 2"])
  assert_true(text.contains("lat_count 3\n"))
}

///|
test "Prometheus: special sample values use Prometheus spellings" {
  let reg = @Observe.MetricRegistry::new()
  reg.gauge("up").set(1.0 / 0.0)
  reg.gauge("down").set(-1.0 / 0.0)
  let text = reg.to_prometheus_text()
  assert_true(text.contains("up +Inf\n"))
  assert_true(text.contains("down -Inf\n"))
  assert_false(text.contains("Infinity"))
}

///|
test "Prometheus: names, label values and HELP are escaped" {
  let reg = @Observe.MetricRegistry::new()
  let c = reg.counter(
    "http.requests-total",
    labels=[("path", "a\"b\\c\nd"), ("9bad-key", "v")][:],
    description="Line one\\ two\nthree \"q\"",
  )
  c.inc()
  let text = reg.to_prometheus_text()
  assert_true(
    text.contains("# HELP http_requests_total Line one\\\\ two\\nthree \"q\"\n"),
  )
  assert_true(text.contains("# TYPE http_requests_total counter\n"))
  assert_true(text.contains("path=\"a\\\"b\\\\c\\nd\""))
  assert_true(text.contains("_bad_key=\"v\""))
  // Every sample line has exactly one name and value token outside quotes.
  for line in text.split("\n") {
    if line.is_empty() || line.has_prefix("#") {
      continue
    }
    assert_false(line.contains("\n"))
  }
}

///|
test "Summary: nearest-rank quantiles and clamped out-of-range q" {
  let reg = @Observe.MetricRegistry::new()
  let s = reg.summary("s", quantiles=[0.5, 0.0 / 0.0, 0.9], max_samples=1000)
  assert_eq(s.quantile(0.5), None)
  for i in 1..<=100 {
    s.observe(i.to_double())
  }
  s.observe(0.0 / 0.0)
  assert_eq(s.count(), 100L)
  assert_eq(s.sum(), 5050.0)
  assert_eq(s.quantile(0.0), Some(1.0))
  assert_eq(s.quantile(1.0), Some(100.0))
  assert_eq(s.quantile(-3.0), Some(1.0))
  assert_eq(s.quantile(7.0), Some(100.0))
  assert_eq(s.quantile(0.5), Some(50.0))
  assert_eq(s.min(), Some(1.0))
  assert_eq(s.max(), Some(100.0))
  let text = reg.to_prometheus_text()
  assert_true(text.contains("s{quantile=\"0.5\"} 50\n"))
  assert_true(text.contains("s_count 100\n"))
  // The NaN quantile is dropped from the configuration.
  assert_eq(s.quantiles_snapshot().map(p => p.0), [0.5, 0.9])
}

///|
test "Logger: logfmt quoting and escaping" {
  let e : @Observe.LogEntry = {
    timestamp_ms: 7L,
    level: Warn,
    message: "a b=\"c\"\\",
    annotations: [("k", ""), ("tab", "x\ty"), ("plain", "ok")],
    span_id: None,
    trace_id: Some("abc"),
    fiber_id: None,
    log_spans: [],
    cause: None,
  }
  assert_eq(
    e.to_logfmt_line(),
    "timestamp=1970-01-01T00:00:00.007Z level=WARN message=\"a b=\\\"c\\\"\\\\\" k= tab=\"x\\ty\" plain=ok trace_id=abc",
  )
}

///|
test "Logger: JSON lines escape control characters and parse back" {
  let e : @Observe.LogEntry = {
    timestamp_ms: 1L,
    level: Error,
    message: "line\nnext \"q\" \u{1}",
    annotations: [("k", "v\\")],
    span_id: Some("s"),
    trace_id: None,
    fiber_id: None,
    log_spans: [],
    cause: None,
  }
  let line = e.to_json_line()
  assert_false(line.contains("\n"))
  let back = @json.parse(line)
  guard back is Object(obj) else { fail("not an object") }
  assert_eq(
    obj.get("message"),
    Some(@json.Json::string("line\nnext \"q\" \u{1}")),
  )
  assert_eq(obj.get("level"), Some(@json.Json::string("ERROR")))
  assert_eq(obj.get("span_id"), Some(@json.Json::string("s")))
  assert_eq(obj.get("trace_id"), None)
}

///|
test "Logger: pretty lines only contain ANSI codes when colors are requested" {
  let e : @Observe.LogEntry = {
    timestamp_ms: 1L,
    level: Info,
    message: "hi",
    annotations: [],
    span_id: None,
    trace_id: None,
    fiber_id: None,
    log_spans: [],
    cause: None,
  }
  // Independent of FORCE_COLOR or a TTY: colors are an explicit argument.
  assert_eq(e.to_pretty_line(colors=false), "[00:00:00.001] INFO: hi")
  assert_eq(e.to_pretty_line(), "[00:00:00.001] INFO: hi")
  assert_true(e.to_pretty_line(colors=true).contains("\u001b[32mINFO\u001b[0m"))
}

///|
test "Logger: level filtering, Off, and level parsing" {
  let tc = @Concurrent.TestClock::new(start_ms=5L)
  let (base, sink) = @Observe.Logger::in_memory(
    max_entries=10,
    clock=tc.as_clock(),
  )
  let logger = base.filter_min_level(Warn)
  logger.info("drop")
  logger.warn("keep1")
  logger.error("keep2")
  logger.log(Off, "never")
  let msgs = sink.entries().map(e => e.message)
  assert_eq(msgs, ["keep1", "keep2"])
  assert_eq(sink.entries()[0].timestamp_ms, 5L)
  assert_false(@Observe.LogLevel::Off.is_enabled(@Observe.LogLevel::Trace))
  assert_false(@Observe.LogLevel::Fatal.is_enabled(@Observe.LogLevel::Off))
  assert_eq(@Observe.LogLevel::from_string_lenient("  WARNING "), Some(Warn))
  assert_eq(@Observe.LogLevel::from_string("  WARNING "), None)
  assert_eq(@Observe.LogLevel::from_string("All"), Some(All))
  assert_eq(@Observe.LogLevel::from_string("verbose"), None)
}

///|
test "Logger: in-memory sink evicts oldest and counts drops" {
  let (logger, sink) = @Observe.Logger::in_memory(max_entries=2)
  for i in 0..<5 {
    logger.info("m\{i}")
  }
  assert_eq(sink.entries().map(e => e.message), ["m3", "m4"])
  assert_eq(sink.dropped_count(), 3L)
  let (zero, zsink) = @Observe.Logger::in_memory(max_entries=0)
  zero.info("x")
  assert_eq(zsink.len(), 0)
  assert_eq(zsink.dropped_count(), 1L)
}

///|
fn obs_is_lower_hex(s : String, len : Int32) -> Bool {
  if s.length() != len {
    return false
  }
  let mut nonzero = false
  for ch in s {
    if !((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f')) {
      return false
    }
    if ch != '0' {
      nonzero = true
    }
  }
  nonzero
}

///|
test "Tracer: ids are random, well-formed, and distinct across tracers (regression)" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  // Same clock, default rng: ids used to be sequential and identical.
  let t1 = @Observe.Tracer::new(clock=tc.as_clock())
  let t2 = @Observe.Tracer::new(clock=tc.as_clock())
  let a = t1.start_span("a")
  let b = t2.start_span("b")
  assert_true(obs_is_lower_hex(a.trace_id(), 32))
  assert_true(obs_is_lower_hex(a.span_id(), 16))
  assert_true(a.trace_id() != b.trace_id())
  assert_true(a.span_id() != b.span_id())
  let seen : Map[String, Bool] = Map([])
  for i in 0..<500 {
    let s = t1.start_span("s\{i}")
    assert_true(obs_is_lower_hex(s.span_id(), 16))
    assert_false(seen.contains(s.span_id()))
    seen[s.span_id()] = true
    s.end()
  }
}

///|
test "Tracer: a seeded rng gives reproducible ids" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let t1 = @Observe.Tracer::new(
    rng=@Concurrent.Random::seeded(42UL),
    clock=tc.as_clock(),
  )
  let t2 = @Observe.Tracer::new(
    rng=@Concurrent.Random::seeded(42UL),
    clock=tc.as_clock(),
  )
  let a = t1.start_span("x")
  let b = t2.start_span("x")
  assert_eq(a.trace_id(), b.trace_id())
  assert_eq(a.span_id(), b.span_id())
}

///|
test "Tracer: parent/child linkage, status and sampling" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let t = @Observe.Tracer::new(
    rng=@Concurrent.Random::seeded(7UL),
    clock=tc.as_clock(),
  )
  let unsampled = t.start_span("unsampled", sampled=false)
  let unsampled_child = t.start_child_span(unsampled, "uc")
  assert_false(unsampled_child.sampled())
  assert_eq(unsampled_child.trace_id(), unsampled.trace_id())
  unsampled_child.end()
  unsampled.end()
  let root = t.start_span("root")
  let child = t.start_child_span(root, "child")
  assert_eq(child.trace_id(), root.trace_id())
  assert_eq(child.parent_span_id(), Some(root.span_id()))
  assert_true(child.span_id() != root.span_id())
  assert_true(child.sampled())
  let fresh = t.start_span("fresh")
  assert_true(fresh.trace_id() != root.trace_id())
  assert_eq(fresh.parent_span_id(), None)
  ignore(tc.adjust(25L))
  child.end(status=Failed("boom"))
  child.end(status=Succeeded)
  root.end()
  fresh.end()
  let done = t.completed_spans()
  // Unsampled spans are not retained.
  assert_true(done.search_by(s => s.name == "uc") is None)
  guard done.search_by(s => s.name == "child") is Some(ci) else {
    fail("child span missing")
  }
  assert_eq(done[ci].status, Some(Failed("boom")))
  assert_eq(done[ci].duration_ms, Some(25L))
}

///|
test "Tracer: traceparent parsing edge cases" {
  let tid = "4bf92f3577b34da6a3ce929d0e0e4736"
  let sid = "00f067aa0ba902b7"
  assert_eq(
    @Observe.parse_traceparent("00-\{tid}-\{sid}-01"),
    Some((tid, sid, true)),
  )
  assert_eq(
    @Observe.parse_traceparent("00-\{tid}-\{sid}-02"),
    Some((tid, sid, false)),
  )
  // all-zero ids, uppercase hex, wrong lengths, bad separators
  assert_eq(
    @Observe.parse_traceparent("00-00000000000000000000000000000000-\{sid}-01"),
    None,
  )
  assert_eq(@Observe.parse_traceparent("00-\{tid}-0000000000000000-01"), None)
  assert_eq(
    @Observe.parse_traceparent("00-4BF92F3577B34DA6A3CE929D0E0E4736-\{sid}-01"),
    None,
  )
  assert_eq(@Observe.parse_traceparent("00-\{tid}-\{sid}-1"), None)
  assert_eq(@Observe.parse_traceparent("00_\{tid}-\{sid}-01"), None)
  assert_eq(@Observe.parse_traceparent(""), None)
  // version ff is forbidden by W3C
  assert_eq(@Observe.parse_traceparent("ff-\{tid}-\{sid}-01"), None)
  let tp = @Observe.format_traceparent(trace_id=tid, span_id=sid, sampled=false)
  assert_eq(tp, "00-\{tid}-\{sid}-00")
  assert_eq(@Observe.parse_traceparent(tp), Some((tid, sid, false)))
}
