// Codec, exit-mapping and metric-conversion unit tests (complementing the
// Effect oracle in devtools_oracle_test.mbt), plus the DevTools layers.

///|
test "exit status mapping round-trips through the wire form" {
  let defect : @Concurrent.ExitStatus = Defected({
    message: "boom",
    location: "a.mbt:1",
  })
  assert_eq(
    @DevTools.SpanExit::from_exit_status(defect),
    ExitFailure([
      Die(
        Json::object({
          "name": Json::string("Error"),
          "message": Json::string("boom"),
          "stack": Json::string("a.mbt:1"),
        }),
      ),
    ]),
  )
  assert_eq(
    @DevTools.SpanExit::from_exit_status(defect).to_exit_status(),
    defect,
  )
  assert_eq(
    @DevTools.SpanExit::from_exit_status(Failed("bad")).to_exit_status(),
    Failed("bad"),
  )
  assert_eq(
    @DevTools.SpanExit::from_exit_status(Succeeded).to_exit_status(),
    Succeeded,
  )
  guard @DevTools.SpanExit::from_exit_status(Interrupted(UserRequested("x")))
    is ExitFailure([Interrupt(fiber_id=None)]) else {
    fail("interrupt mapping")
  }
  // Non-string failures and defects keep their JSON text.
  assert_eq(
    @DevTools.SpanExit::ExitFailure([Fail(Json::number(404.0))]).to_exit_status(),
    Failed("404"),
  )
  assert_eq(
    @DevTools.SpanExit::ExitFailure([Die(Json::string("str"))]).to_exit_status(),
    Defected({ message: "str", location: "", }),
  )
}

///|
test "encoding keeps U+2028/U+2029 raw like JSON.stringify" {
  let event = @DevTools.Request::SpanEvent({
    trace_id: "t",
    span_id: "s",
    name: "\u{2028}\u{2029}",
    start_time: -1L,
    attributes: Some([("k", Json::string("\u{0}"))]),
  })
  let line = event.encode()
  assert_eq(
    line, "{\"_tag\":\"SpanEvent\",\"traceId\":\"t\",\"spanId\":\"s\",\"name\":\"\u{2028}\u{2029}\",\"startTime\":\"-1\",\"attributes\":{\"k\":\"\\u0000\"}}",
  )
  assert_eq(@DevTools.Request::decode(line), event)
}

///|
test "decode errors carry the JSON path" {
  let err = try {
    ignore(
      @DevTools.Request::decode(
        "{\"_tag\":\"SpanEvent\",\"traceId\":\"t\",\"spanId\":\"s\",\"name\":\"e\",\"startTime\":5,\"attributes\":null}",
      ),
    )
    None
  } catch {
    e => Some(e)
  }
  guard err is Some(@DevTools.DevToolsSchemaError(path~, ..)) else {
    fail("expected a schema error")
  }
  assert_eq(path, "$.startTime")
  let bad_json = try {
    ignore(@DevTools.Response::decode("{"))
    None
  } catch {
    e => Some(e)
  }
  guard bad_json is Some(@DevTools.DevToolsSchemaError(path="$", ..)) else {
    fail("expected invalid JSON at $")
  }
  // timestamps beyond Int64 are rejected rather than wrapped
  let too_big = try {
    ignore(
      @DevTools.Request::decode(
        "{\"_tag\":\"SpanEvent\",\"traceId\":\"t\",\"spanId\":\"s\",\"name\":\"e\",\"startTime\":\"99999999999999999999\",\"attributes\":null}",
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(too_big)
}

///|
test "metric conversion follows Effect's snapshot shape" {
  let registry = @Observe.MetricRegistry::new()
  let h = registry.histogram("h", [1.0, 2.0, 5.0], description="latency")
  for v in [0.5, 1.5, 3.0, 10.0] {
    h.observe(v)
  }
  let empty = registry.histogram("h_empty", [1.0])
  let s = registry.summary("s", quantiles=[0.5])
  let f = registry.frequency("f")
  f.record("a")
  f.record("b")
  f.record("a")
  assert_eq(
    @DevTools.Metric::from_snapshot(h.value()),
    Histogram(
      id="h",
      description=Some("latency"),
      attributes=None,
      buckets=[(1.0, 1L), (2.0, 2L), (5.0, 3L)],
      count=4L,
      min=0.5,
      max=10.0,
      sum=15.0,
    ),
  )
  // Empty: Effect reports +/- Number.MAX_VALUE as min/max.
  assert_eq(
    @DevTools.Metric::from_snapshot(empty.value()).to_json().stringify(),
    "{\"id\":\"h_empty\",\"type\":\"Histogram\",\"description\":null,\"attributes\":null,\"state\":{\"buckets\":[[1,0]],\"count\":0,\"min\":1.7976931348623157e+308,\"max\":-1.7976931348623157e+308,\"sum\":0}}",
  )
  guard @DevTools.Metric::from_snapshot(s.value())
    is Summary(count=0L, quantiles=[(0.5, None)], ..) else {
    fail("empty summary")
  }
  assert_eq(
    @DevTools.Metric::from_snapshot(f.value()),
    Frequency(id="f", description=None, attributes=None, occurrences=[
      ("a", 2L),
      ("b", 1L),
    ]),
  )
  assert_eq(@DevTools.Metric::from_snapshot(f.value()).id(), "f")
}

///|
async test "DevTools::layer_socket mirrors the context tracer used by Layer::span" {
  let tc = @Concurrent.TestClock::new()
  let (client_end, server_end) = @Net.WebSocketConn::pair()
  let server = @DevTools.DevToolsServer::make()
  let seen : Array[String] = []
  @async.with_task_group(g => {
    g.spawn_bg(() => server.serve(server_end))
    let devtools : @Layer.Layer[String] = @DevTools.DevTools::layer_socket(
      g,
      () => Success(client_end),
      options=@DevTools.DevToolsClientOptions::new(
        clock=@Async.AsyncClock::from_test_clock(tc),
      ),
    )
    let app : @Layer.Layer[String] = @Layer.Layer::span("startup").provide_merge(
      devtools,
    )
    let (out, _) = @Layer.with_layer(app, ctx => {
      assert_true(ctx.get(@Layer.tracer_tag) is Some(_))
      assert_true(ctx.get(@DevTools.DevToolsClient::tag()) is Some(_))
      Success(())
    })
    guard out is Success(_) else { fail(@debug.to_string(out)) }
    // The layer scope closed: the span ended and the client drained.
    let remote = server.accept().unwrap()
    for ;; {
      match remote.take() {
        Some(Span(s)) =>
          seen.push(
            s.name + (if s.status is Ended(..) { ":ended" } else { ":started" }),
          )
        Some(_) => ()
        None => break
      }
    }
    server.shutdown()
  })
  assert_eq(seen, ["startup:started", "startup:ended"])
}
