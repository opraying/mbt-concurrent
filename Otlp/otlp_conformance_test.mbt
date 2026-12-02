///|
async fn conf_body_ints(body : @Http.HttpBody) -> Array[Int32] {
  guard body.to_bytes() is Success(b) else { fail("body not materialized") }
  let out : Array[Int32] = []
  for x in b {
    out.push(x.to_int())
  }
  out
}

///|
fn conf_contains(hay : Array[Int32], needle : Array[Int32]) -> Bool {
  if needle.length() > hay.length() {
    return false
  }
  for i in 0..<=(hay.length() - needle.length()) {
    let mut ok = true
    for j in 0..<needle.length() {
      if hay[i + j] != needle[j] {
        ok = false
        break
      }
    }
    if ok {
      return true
    }
  }
  false
}

///|
async test "OTLP protobuf: log record encodes byte-exact" {
  let payload = @json.parse(
    (
      #|{"resourceLogs":[{"scopeLogs":[{"logRecords":[
      #|{"timeUnixNano":"1","severityNumber":9,"body":{"stringValue":"hi"}}]}]}]}
    ),
  )
  let got = conf_body_ints(@Otlp.OtlpSerialization::protobuf().logs(payload))
  assert_eq(got, [
    0x0A, 0x15, 0x12, 0x13, 0x12, 0x11, 0x09, 0x01, 0, 0, 0, 0, 0, 0, 0, 0x10, 0x09,
    0x2A, 0x04, 0x0A, 0x02, 0x68, 0x69,
  ])
}

///|
async test "OTLP protobuf: varints, negative ints, 64-bit strings and ids" {
  let payload = @json.parse(
    (
      #|{"resourceLogs":[{"scopeLogs":[{"logRecords":[
      #|{"timeUnixNano":"18446744073709551615","severityNumber":300,
      #| "body":{"intValue":"-1"},
      #| "traceId":"0102030405060708090a0b0c0d0e0f10","spanId":"a1a2a3a4a5a6a7a8"}]}]}]}
    ),
  )
  let got = conf_body_ints(@Otlp.OtlpSerialization::protobuf().logs(payload))
  // fixed64 max (UInt64 string, not truncated through Double)
  assert_true(
    conf_contains(got, [0x09, 255, 255, 255, 255, 255, 255, 255, 255]),
  )
  // severityNumber 300 as a two-byte varint
  assert_true(conf_contains(got, [0x10, 0xAC, 0x02]))
  // int64 -1 as a ten-byte two's complement varint inside AnyValue
  assert_true(
    conf_contains(got, [
      0x2A, 0x0B, 0x18, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0x01,
    ]),
  )
  // trace and span ids as raw bytes (fields 9 and 10)
  assert_true(
    conf_contains(got, [
      0x4A, 0x10, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
    ]),
  )
  assert_true(
    conf_contains(got, [
      0x52, 0x08, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8,
    ]),
  )
}

///|
async test "OTLP protobuf: decimal-string doubles keep their fraction (regression)" {
  // asDouble given as the string "1.5" used to be encoded as 15.0.
  let payload = @json.parse(
    (
      #|{"resourceMetrics":[{"scopeMetrics":[{"metrics":[{"name":"g",
      #|"gauge":{"dataPoints":[{"timeUnixNano":"0","asDouble":"1.5"}]}}]}]}]}
    ),
  )
  let got = conf_body_ints(@Otlp.OtlpSerialization::protobuf().metrics(payload))
  assert_eq(got, [
    0x0A, 0x1D, 0x12, 0x1B, 0x12, 0x19, 0x0A, 0x01, 0x67, 0x2A, 0x14, 0x0A, 0x12,
    0x19, 0, 0, 0, 0, 0, 0, 0, 0, 0x21, 0, 0, 0, 0, 0, 0, 0xF8, 0x3F,
  ])
  let exp = @json.parse(
    (
      #|{"resourceMetrics":[{"scopeMetrics":[{"metrics":[{"name":"g",
      #|"gauge":{"dataPoints":[{"timeUnixNano":"0","asDouble":"-2.5e-1"}]}}]}]}]}
    ),
  )
  let got2 = conf_body_ints(@Otlp.OtlpSerialization::protobuf().metrics(exp))
  // -0.25 = 0xBFD0000000000000
  assert_true(conf_contains(got2, [0x21, 0, 0, 0, 0, 0, 0, 0xD0, 0xBF]))
}

///|
async test "OTLP protobuf: empty and non-object payloads encode to empty messages" {
  let pb = @Otlp.OtlpSerialization::protobuf()
  assert_eq(conf_body_ints(pb.traces(@json.Json::null())), [])
  assert_eq(conf_body_ints(pb.metrics(@json.parse("{}"))), [])
  assert_eq(conf_body_ints(pb.logs(@json.parse("{\"resourceLogs\":[]}"))), [])
}

///|
priv struct ConfReq {
  body : @json.Json
}

///|
fn conf_json_client(
  captured : Array[ConfReq],
  gate? : @Async.Deferred[Unit, Unit],
) -> @Http.HttpClient {
  @Http.HttpClient::make(async fn(req, _scope) {
    let txt = match req.body.to_bytes() {
      Success(b) => @utf8.decode(b)
      _ => "null"
    }
    let j = @json.parse(txt) catch { _ => @json.Json::null() }
    captured.push({ body: j, })
    if gate is Some(g) {
      ignore(g.wait())
    }
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
  })
}

///|
/// Collect (metric name, first attribute value or "", sum data point value).
fn conf_sum_points(
  payload : @json.Json,
) -> Array[(String, String, Double, Bool)] {
  let out : Array[(String, String, Double, Bool)] = []
  guard payload is Object(root) &&
    root.get("resourceMetrics") is Some(Array(rms)) else {
    return out
  }
  for rm in rms {
    guard rm is Object(rmo) && rmo.get("scopeMetrics") is Some(Array(sms)) else {
      continue
    }
    for sm in sms {
      guard sm is Object(smo) && smo.get("metrics") is Some(Array(ms)) else {
        continue
      }
      for m in ms {
        guard m is Object(mo) &&
          mo.get("name") is Some(String(name)) &&
          mo.get("sum") is Some(Object(so)) &&
          so.get("dataPoints") is Some(Array(dps)) else {
          continue
        }
        let mono = so.get("isMonotonic") is Some(True)
        for dp in dps {
          guard dp is Object(dpo) && dpo.get("asDouble") is Some(Number(v, ..)) else {
            continue
          }
          let mut attr = ""
          if dpo.get("attributes") is Some(Array(attrs)) {
            let parts : Array[String] = []
            for a in attrs {
              if a is Object(ao) &&
                ao.get("key") is Some(String(k)) &&
                ao.get("value") is Some(Object(vo)) &&
                vo.get("stringValue") is Some(String(s)) {
                parts.push("\{k}=\{s}")
              }
            }
            parts.sort()
            attr = parts.join("&")
          }
          out.push((name, attr, v, mono))
        }
      }
    }
  }
  out
}

///|
async test "OtlpMetrics: non-incremental counters are non-monotonic and keep negative deltas" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ConfReq] = []
  let registry = @Observe.MetricRegistry::new()
  let up_down = registry.counter("updown", incremental=false)
  let mono = registry.counter("mono", incremental=true)
  let metrics = @Otlp.OtlpMetrics::make(
    url="http://localhost:4318/v1/metrics",
    client=conf_json_client(captured),
    registry~,
    service_name="conf",
    temporality=Delta,
    export_interval=@Concurrent.Duration::hours(1L),
    clock~,
  )
  up_down.inc(delta=10.0)
  mono.inc(delta=3.0)
  metrics.flush()
  up_down.inc(delta=-4.0)
  metrics.flush()
  assert_eq(captured.length(), 2)
  let first = conf_sum_points(captured[0].body)
  let second = conf_sum_points(captured[1].body)
  assert_true(first.contains(("updown", "", 10.0, false)))
  assert_true(first.contains(("mono", "", 3.0, true)))
  // A decrease of a non-incremental counter is reported as a negative delta,
  // not as a counter reset.
  assert_true(second.contains(("updown", "", -4.0, false)))
  assert_true(second.contains(("mono", "", 0.0, true)))
  metrics.shutdown()
}

///|
async test "OtlpMetrics: delta state keys do not collide on label text (regression)" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ConfReq] = []
  let registry = @Observe.MetricRegistry::new()
  // Both series used to share the delta key "c{a=x,b=y}".
  let c1 = registry.counter_with_labels("c", [("a", "x,b=y")], incremental=true)
  let c2 = registry.counter_with_labels(
    "c",
    [("a", "x"), ("b", "y")],
    incremental=true,
  )
  let metrics = @Otlp.OtlpMetrics::make(
    url="http://localhost:4318/v1/metrics",
    client=conf_json_client(captured),
    registry~,
    service_name="conf",
    temporality=Delta,
    export_interval=@Concurrent.Duration::hours(1L),
    clock~,
  )
  c1.inc(delta=5.0)
  c2.inc(delta=7.0)
  metrics.flush()
  c1.inc(delta=1.0)
  metrics.flush()
  let second = conf_sum_points(captured[1].body)
  assert_true(second.contains(("c", "a=x,b=y", 1.0, true)))
  assert_true(second.contains(("c", "a=x&b=y", 0.0, true)))
  metrics.shutdown()
}

///|
async test "OtlpMetrics: overlapping delta flushes do not double count (regression)" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[ConfReq] = []
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let registry = @Observe.MetricRegistry::new()
  let ctr = registry.counter("reqs", incremental=true)
  let metrics = @Otlp.OtlpMetrics::make(
    url="http://localhost:4318/v1/metrics",
    client=conf_json_client(captured, gate~),
    registry~,
    service_name="conf",
    temporality=Delta,
    export_interval=@Concurrent.Duration::hours(1L),
    clock~,
  )
  ctr.inc(delta=5.0)
  @async.with_task_group(tg => {
    let f1 : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      metrics.flush()
      @Concurrent.Exit::succeed(())
    })
    let f2 : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      metrics.flush()
      @Concurrent.Exit::succeed(())
    })
    let mut spins = 0
    while captured.length() < 1 && spins < 10_000 {
      @async.pause()
      spins += 1
    }
    for _ in 0..<20 {
      @async.pause()
    }
    // The second snapshot waits for the first export to commit its baseline.
    assert_eq(captured.length(), 1)
    ignore(gate.succeed(()))
    ignore(f1.join())
    ignore(f2.join())
  })
  assert_eq(captured.length(), 2)
  let mut total = 0.0
  for r in captured {
    for p in conf_sum_points(r.body) {
      if p.0 == "reqs" {
        total += p.2
      }
    }
  }
  assert_eq(total, 5.0)
  metrics.shutdown()
}

///|
async test "OtlpExporter: a queue smaller than the batch size still triggers an export" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let calls : Ref[Int32] = { val: 0, }
  let client = @Http.HttpClient::make(fn(req, _scope) {
    calls.val += 1
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
  })
  @async.with_task_group(tg => {
    let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
      url="http://localhost:4318/v1/logs",
      label="SmallQueue",
      client~,
      export_interval=@Concurrent.Duration::hours(1L),
      max_batch_size=10,
      max_queue_size=3,
      clock~,
      group=tg,
      body=_ => (@Http.HttpBody::empty(), () => ()),
    )
    for i in 0..<3 {
      exporter.push(i)
    }
    let mut spins = 0
    while exporter.exported_items() < 3L && spins < 10_000 {
      @async.pause()
      spins += 1
    }
    // No clock advance was needed: the full queue woke the loop.
    assert_eq(exporter.exported_items(), 3L)
    assert_eq(exporter.dropped_count(), 0L)
    assert_eq(calls.val, 1)
    exporter.shutdown()
  })
}

///|
async test "OtlpExporter: a cancelled flush puts its items back (regression)" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let started : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let never : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let calls : Ref[Int32] = { val: 0, }
  let client = @Http.HttpClient::make(async fn(req, _scope) {
    calls.val += 1
    if calls.val == 1 {
      ignore(started.succeed(()))
      if never.wait() is ExitFailure(_) {
        return @Concurrent.Outcome::Interrupted(UserRequested("cancelled"))
      }
    }
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 200))
  })
  let exporter : @Otlp.OtlpExporter[Int32] = @Otlp.OtlpExporter::make(
    url="http://localhost:4318/v1/logs",
    label="CancelFlush",
    client~,
    export_interval=@Concurrent.Duration::hours(1L),
    max_batch_size=2,
    concurrency=1,
    clock~,
    body=_ => (@Http.HttpBody::empty(), () => ()),
  )
  for i in 0..<5 {
    exporter.push(i)
  }
  @async.with_task_group(tg => {
    let f : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork(tg, async fn() {
      exporter.flush()
      @Concurrent.Exit::succeed(())
    })
    ignore(started.wait())
    assert_eq(exporter.pending_count(), 0)
    ignore(f.interrupt())
  })
  // The in-flight batch and the two batches that never started are back.
  assert_eq(exporter.exported_items(), 0L)
  assert_eq(exporter.pending_count(), 5)
  assert_eq(exporter.exported_items(), 0L)
  exporter.flush()
  assert_eq(exporter.exported_items(), 5L)
  assert_eq(exporter.pending_count(), 0)
  exporter.shutdown()
}

///|
async test "OtlpExporter: cooldown after failure waits on the clock instead of spinning" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let calls : Ref[Int32] = { val: 0, }
  let client = @Http.HttpClient::make(fn(req, _scope) {
    calls.val += 1
    @Concurrent.Outcome::Success(@Http.HttpClientResponse::make(req, 400))
  })
  @async.with_task_group(tg => {
    let exporter : @Otlp.OtlpExporter[Unit] = @Otlp.OtlpExporter::make(
      url="http://localhost:4318/v1/metrics",
      label="Cooldown",
      client~,
      export_interval=@Concurrent.Duration::zero(),
      max_batch_size=0,
      export_empty=true,
      retry_times=0,
      clock~,
      group=tg,
      body=_ => (@Http.HttpBody::empty(), () => ()),
    )
    let mut spins = 0
    while exporter.failed_batches() < 1L && spins < 10_000 {
      @async.pause()
      spins += 1
    }
    assert_eq(exporter.failed_batches(), 1L)
    for _ in 0..<50 {
      @async.pause()
    }
    assert_eq(calls.val, 1)
    // The loop is parked on a cooldown timer.
    assert_true(tc.pending_count() >= 1)
    ignore(tc.adjust(60_000L))
    spins = 0
    while calls.val < 2 && spins < 10_000 {
      @async.pause()
      spins += 1
    }
    assert_true(calls.val >= 2)
    exporter.shutdown()
  })
}
