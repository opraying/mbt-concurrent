// Hermetic DevToolsClient tests: the server side is the other end of an
// in-memory `@Net.WebSocketConn::pair`, and every delay runs on a TestClock,
// so nothing depends on wall-clock timing or the host network.

///|
/// Read the next NDJSON frame from `peer` and decode its requests.
async fn read_requests(peer : @Net.WebSocketConn) -> Array[@DevTools.Request] {
  match peer.recv() {
    Success(Some(Text(text))) => {
      let out : Array[@DevTools.Request] = []
      for line in text.split("\n") {
        if line.length() > 0 {
          out.push(@DevTools.Request::decode(line))
        }
      }
      out
    }
    other => fail("expected a text frame, got \{@debug.to_string(other)}")
  }
}

///|
/// Read frames until `n` requests have arrived.
async fn read_n(
  peer : @Net.WebSocketConn,
  n : Int32,
) -> Array[@DevTools.Request] {
  let out : Array[@DevTools.Request] = []
  while out.length() < n {
    for r in read_requests(peer) {
      out.push(r)
    }
  }
  out
}

///|
async fn send_response(
  peer : @Net.WebSocketConn,
  r : @DevTools.Response,
) -> Unit {
  guard peer.send_text(r.encode() + "\n") is Success(_) else {
    fail("send failed")
  }
}

///|
/// Let background tasks run until `cond` holds (bounded, no wall clock).
async fn settle(cond : () -> Bool) -> Unit {
  for i = 0; i < 10000 && !cond(); i = i + 1 {
    @async.pause()
  }
  if !cond() {
    fail("condition not reached")
  }
}

///|
fn test_options(
  tc : @Concurrent.TestClock,
  reconnect? : @Schedule.StepSchedule[Int32, @Net.SocketError],
  buffer_capacity? : Int32,
  startup_timeout? : @Concurrent.Duration,
  metrics_interval? : @Concurrent.Duration,
) -> @DevTools.DevToolsClientOptions {
  @DevTools.DevToolsClientOptions::new(
    reconnect?,
    buffer_capacity?,
    startup_timeout?,
    metrics_interval?,
    clock=@Async.AsyncClock::from_test_clock(tc),
  )
}

///|
fn span_of(r : @DevTools.Request) -> @DevTools.Span raise {
  guard r is Span(s) else { fail("expected Span, got \{@debug.to_string(r)}") }
  s
}

///|
async test "client: ping first, mirrors spans with parents, events and exits" {
  let tc = @Concurrent.TestClock::new(start_ms=1700000000000L)
  let (client_end, server_end) = @Net.WebSocketConn::pair()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      // The first frame is the Ping; answering it ends make's startup wait.
      assert_eq(read_requests(server_end), [Ping])
      send_response(server_end, Pong)
    })
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => Success(client_end),
      options=test_options(tc),
    )
    assert_true(client.is_connected())
    let tracer = client.make_tracer(
      tracer=@Observe.Tracer::new(
        clock=tc.as_clock(),
        rng=@Concurrent.Random::seeded(7UL),
      ),
    )
    let root = tracer.start_span("root", attributes=[("user", "u1")])
    tc.adjust(5L) |> ignore
    let child = tracer.start_span("child", parent=root)
    child.add_event("tick", attributes=[("n", "1")])
    child.add_event("bare")
    child.end(status=Failed("nope"))
    root.end()
    let got = read_n(server_end, 6)
    let root_start = span_of(got[0])
    assert_eq(root_start.name, "root")
    assert_eq(root_start.status, Started(start_time=1700000000000000000L))
    assert_eq(root_start.parent, None)
    assert_eq(root_start.attributes, [("user", Json::string("u1"))])
    let child_start = span_of(got[1])
    assert_eq(child_start.trace_id, root_start.trace_id)
    // The active parent is sent as its full payload.
    assert_eq(child_start.parent, Some(Local(root_start)))
    guard got[2] is SpanEvent(tick) else { fail("expected SpanEvent") }
    assert_eq(tick.name, "tick")
    assert_eq(tick.span_id, child_start.span_id)
    assert_eq(tick.start_time, 1700000000005000000L)
    assert_eq(tick.attributes, Some([("n", Json::string("1"))]))
    guard got[3] is SpanEvent(bare) else { fail("expected SpanEvent") }
    assert_eq(bare.attributes, None)
    let child_end = span_of(got[4])
    assert_eq(
      child_end.status,
      Ended(
        start_time=1700000000005000000L,
        end_time=1700000000005000000L,
        exit=ExitFailure([Fail(Json::string("nope"))]),
      ),
    )
    let root_end = span_of(got[5])
    guard root_end.status is Ended(exit=ExitSuccess, ..) else {
      fail("root should end successfully")
    }
    // Spans started after their parent ended reference it as external.
    let late = tracer.start_span("late", parent=root)
    let late_start = span_of(read_n(server_end, 1)[0])
    assert_eq(
      late_start.parent,
      Some(
        External({
          span_id: root.span_id(),
          trace_id: root.trace_id(),
          sampled: true,
        }),
      ),
    )
    late.end()
    ignore(read_n(server_end, 1))
    assert_eq(client.dropped_count(), 0L)
    client.shutdown()
  })
}

///|
async test "client: answers MetricsRequest from the registry and drains on shutdown" {
  let tc = @Concurrent.TestClock::new()
  let (client_end, server_end) = @Net.WebSocketConn::pair()
  let registry = @Observe.MetricRegistry::new()
  registry
  .counter("requests", description="all requests", labels=[("route", "/a")])
  .inc(delta=2.0)
  registry.counter("hits", incremental=true).inc()
  registry.gauge("load").set(0.5)
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      ignore(read_requests(server_end))
      send_response(server_end, Pong)
    })
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => Success(client_end),
      registry~,
      options=test_options(tc),
    )
    send_response(server_end, MetricsRequest)
    let snapshot = read_n(server_end, 1)
    assert_eq(snapshot, [
      MetricsSnapshot([
        Counter(
          id="requests",
          description=Some("all requests"),
          attributes=Some([("route", "/a")]),
          count=Number(2.0),
          incremental=false,
        ),
        Counter(
          id="hits",
          description=None,
          attributes=None,
          count=Number(1.0),
          incremental=true,
        ),
        Gauge(id="load", description=None, attributes=None, value=Number(0.5)),
      ]),
    ])
    // Buffered messages and a final snapshot are written before the close.
    client.send_unsafe(Ping)
    let closed : Ref[Bool] = { val: false, }
    g.spawn_bg(() => {
      client.shutdown()
      closed.val = true
    })
    let tail = read_n(server_end, 2)
    assert_eq(tail[0], Ping)
    guard tail[1] is MetricsSnapshot(_) else { fail("expected final snapshot") }
    assert_eq(server_end.recv(), Success(None))
    settle(() => closed.val)
    assert_false(client.is_connected())
    // After shutdown everything is dropped, never buffered.
    client.send_unsafe(Ping)
    assert_eq(client.buffered(), 0)
    assert_eq(client.dropped_count(), 1L)
  })
}

///|
async test "client: absent server costs nothing and the buffer is bounded" {
  let tc = @Concurrent.TestClock::new()
  let attempts : Ref[Int32] = { val: 0, }
  @async.with_task_group(g => {
    // startup_timeout is 1 s on a TestClock that never advances here: make
    // returns because the first attempt failed, not because time passed.
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => {
        attempts.val = attempts.val + 1
        Failure(OpenError("connection refused"))
      },
      options=test_options(tc, buffer_capacity=3),
    )
    assert_eq(attempts.val, 1)
    assert_false(client.is_connected())
    let tracer = client.make_tracer(
      tracer=@Observe.Tracer::new(clock=tc.as_clock()),
    )
    for i in 0..<5 {
      tracer.with_span_sync("work-\{i}", _ => ())
    }
    // 10 messages (start + end per span) into a buffer of 3.
    assert_eq(client.buffered(), 3)
    assert_eq(client.dropped_count(), 7L)
    client.shutdown()
  })
}

///|
async test "client: reconnects on the schedule and delivers the buffer" {
  let tc = @Concurrent.TestClock::new()
  let (client_end, server_end) = @Net.WebSocketConn::pair()
  let attempts : Ref[Int32] = { val: 0, }
  @async.with_task_group(g => {
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => {
        attempts.val = attempts.val + 1
        if attempts.val < 3 {
          Failure(OpenError("refused"))
        } else {
          Success(client_end)
        }
      },
      options=test_options(tc),
    )
    client.send_unsafe(MetricsSnapshot([]))
    assert_eq(attempts.val, 1)
    // spaced(1 s): each retry waits for the clock.
    settle(() => tc.pending_count() > 0)
    ignore(tc.adjust(999L))
    for _ in 0..<50 {
      @async.pause()
    }
    assert_eq(attempts.val, 1)
    ignore(tc.adjust(1L))
    settle(() => attempts.val == 2)
    settle(() => tc.pending_count() > 0)
    ignore(tc.adjust(1000L))
    settle(() => attempts.val == 3)
    assert_eq(read_n(server_end, 2), [Ping, MetricsSnapshot([])])
    send_response(server_end, Pong)
    settle(() => client.is_connected())
    assert_eq(client.connection_count(), 1)
    client.shutdown()
  })
}

///|
async test "client: a dropped connection is re-established" {
  let tc = @Concurrent.TestClock::new()
  let (c1, s1) = @Net.WebSocketConn::pair()
  let (c2, s2) = @Net.WebSocketConn::pair()
  let conns = [c1, c2]
  let attempts : Ref[Int32] = { val: 0, }
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      ignore(read_requests(s1))
      send_response(s1, Pong)
    })
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => {
        let c = conns[attempts.val]
        attempts.val = attempts.val + 1
        Success(c)
      },
      options=test_options(tc),
    )
    assert_true(client.is_connected())
    // The server goes away.
    s1.close()
    settle(() => !client.is_connected())
    client.send_unsafe(MetricsSnapshot([]))
    settle(() => tc.pending_count() > 0)
    ignore(tc.adjust(1000L))
    assert_eq(read_n(s2, 2), [Ping, MetricsSnapshot([])])
    send_response(s2, Pong)
    settle(() => client.is_connected())
    assert_eq(client.connection_count(), 2)
    client.shutdown()
  })
}

///|
async test "client: invalid server data ends the connection" {
  let tc = @Concurrent.TestClock::new()
  let (c1, s1) = @Net.WebSocketConn::pair()
  @async.with_task_group(g => {
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => Success(c1),
      options=test_options(
        tc,
        reconnect=@Schedule.StepSchedule::recurs(0),
        startup_timeout=@Concurrent.Duration::zero(),
      ),
    )
    assert_eq(read_requests(s1), [Ping])
    ignore(s1.send_text("{\"_tag\":\"Bogus\"}\n"))
    // recurs(0): the client gives up after the first failure and then drops.
    assert_eq(s1.recv(), Success(None))
    settle(() => {
      client.send_unsafe(Ping)
      client.buffered() == 0
    })
    assert_false(client.is_connected())
    client.shutdown()
  })
}

///|
async test "client: NDJSON responses may span frames and use CRLF" {
  let tc = @Concurrent.TestClock::new()
  let (client_end, server_end) = @Net.WebSocketConn::pair()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      ignore(read_requests(server_end))
      ignore(server_end.send_text("{\"_tag\":\"Po"))
      ignore(server_end.send_text("ng\"}\r"))
      ignore(server_end.send_text("\n\n{\"_tag\":\"MetricsRequest\"}\r\n"))
    })
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => Success(client_end),
      options=test_options(tc),
    )
    assert_true(client.is_connected())
    assert_eq(read_n(server_end, 1), [MetricsSnapshot([])])
    client.shutdown()
  })
}

///|
async test "client: periodic metrics on metrics_interval" {
  let tc = @Concurrent.TestClock::new()
  let (client_end, server_end) = @Net.WebSocketConn::pair()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      ignore(read_requests(server_end))
      send_response(server_end, Pong)
    })
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => Success(client_end),
      options=test_options(
        tc,
        metrics_interval=@Concurrent.Duration::seconds(10L),
      ),
    )
    assert_true(client.is_connected())
    // ping every 3 s, metrics every 10 s
    for step in [3000L, 3000L, 3000L, 1000L] {
      settle(() => tc.pending_count() >= 2)
      ignore(tc.adjust(step))
    }
    let got = read_n(server_end, 4)
    assert_eq(got.filter(r => r is Ping).length(), 3)
    assert_eq(got.filter(r => r is MetricsSnapshot(_)).length(), 1)
    client.shutdown()
  })
}
