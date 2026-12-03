// Hermetic DevToolsServer tests over in-memory `@Net.WebSocketConn::pair`s,
// including our DevToolsClient talking to our DevToolsServer.

///|
async fn recv_text(conn : @Net.WebSocketConn) -> String {
  match conn.recv() {
    Success(Some(Text(t))) => t
    other => fail("expected a text frame, got \{@debug.to_string(other)}")
  }
}

///|
async test "server: answers Ping, queues requests and closes when the handler returns" {
  let (peer, server_end) = @Net.WebSocketConn::pair()
  let received : Array[@DevTools.Request] = []
  let event = @DevTools.Request::SpanEvent({
    trace_id: "t",
    span_id: "s",
    name: "e",
    start_time: 5L,
    attributes: None,
  })
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @DevTools.DevToolsServer::handle_socket(server_end, async fn(client) {
        // Two requests, then a metrics request, then the snapshot.
        for _ in 0..<2 {
          match client.take() {
            Some(r) => received.push(r)
            None => fail("client gone early")
          }
        }
        assert_true(client.request_metrics())
        match client.take() {
          Some(r) => received.push(r)
          None => fail("client gone early")
        }
      })
    })
    // Two requests and a Ping in one frame, the last line split across frames.
    ignore(
      peer.send_text(
        "{\"_tag\":\"Ping\"}\n" + event.encode() + "\n{\"_tag\":\"MetricsSn",
      ),
    )
    ignore(peer.send_text("apshot\",\"metrics\":[]}\n"))
    assert_eq(recv_text(peer), "{\"_tag\":\"Pong\"}\n")
    assert_eq(recv_text(peer), "{\"_tag\":\"MetricsRequest\"}\n")
    ignore(
      peer.send_text(@DevTools.Request::MetricsSnapshot([]).encode() + "\n"),
    )
    // The handler returned: the server closes the connection.
    assert_eq(peer.recv(), Success(None))
  })
  assert_eq(received, [event, MetricsSnapshot([]), MetricsSnapshot([])])
}

///|
async test "server: responses queued by a returning handler are flushed" {
  let (peer, server_end) = @Net.WebSocketConn::pair()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @DevTools.DevToolsServer::handle_socket(server_end, async fn(client) {
        assert_true(client.request_metrics())
      })
    })
    assert_eq(recv_text(peer), "{\"_tag\":\"MetricsRequest\"}\n")
    assert_eq(peer.recv(), Success(None))
  })
}

///|
async test "server: invalid requests fail the client's queue and close the socket" {
  let (peer, server_end) = @Net.WebSocketConn::pair()
  let ended : Ref[String] = { val: "", }
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @DevTools.DevToolsServer::handle_socket(server_end, async fn(client) {
        match client.queue().take() {
          Failed(_) => ended.val = "failed"
          Done => ended.val = "done"
          other => ended.val = @debug.to_string(other)
        }
        assert_false(client.is_connected())
      })
    })
    ignore(peer.send_text("{\"_tag\":\"Pong\"}\n"))
    guard peer.recv() is Failure(CloseError(code=1007, ..)) else {
      fail("expected close 1007")
    }
  })
  assert_eq(ended.val, "failed")
}

///|
async test "server: a clean client close ends the request stream" {
  let (peer, server_end) = @Net.WebSocketConn::pair()
  let collected : Ref[Array[@DevTools.Request]] = { val: [], }
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @DevTools.DevToolsServer::handle_socket(server_end, async fn(client) {
        match client.requests().run_collect() {
          Success(rs) => collected.val = rs
          _ => fail("stream failed")
        }
      })
    })
    ignore(peer.send_text("{\"_tag\":\"MetricsSnapshot\",\"metrics\":[]}\n"))
    ignore(peer.send_text("{\"_tag\":\"Ping\"}\n"))
    assert_eq(recv_text(peer), "{\"_tag\":\"Pong\"}\n")
    peer.close()
  })
  assert_eq(collected.val, [MetricsSnapshot([])])
}

///|
async test "server hub: yields clients and their requests; shutdown ends the stream" {
  let server = @DevTools.DevToolsServer::make()
  let (p1, s1) = @Net.WebSocketConn::pair()
  let (p2, s2) = @Net.WebSocketConn::pair()
  @async.with_task_group(g => {
    g.spawn_bg(() => server.serve(s1))
    g.spawn_bg(() => server.serve(s2))
    let a = server.accept().unwrap()
    let b = server.accept().unwrap()
    assert_true(a.id() != b.id())
    ignore(p1.send_text("{\"_tag\":\"MetricsSnapshot\",\"metrics\":[]}\n"))
    ignore(p2.send_text("{\"_tag\":\"MetricsSnapshot\",\"metrics\":[]}\n"))
    assert_eq(a.take(), Some(MetricsSnapshot([])))
    assert_eq(b.take(), Some(MetricsSnapshot([])))
    p1.close()
    a.await_disconnect()
    assert_eq(a.take(), None)
    b.close()
    server.shutdown()
    assert_true(server.accept() is None)
    guard server.clients().run_collect() is Success([]) else {
      fail("clients stream should be empty after shutdown")
    }
    p2.close()
  })
}

///|
async test "client <-> server in process: spans, metrics request and drain" {
  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let server = @DevTools.DevToolsServer::make()
  let (client_end, server_end) = @Net.WebSocketConn::pair()
  let registry = @Observe.MetricRegistry::new()
  registry.histogram("latency", [1.0, 10.0]).observe(4.0)
  @async.with_task_group(g => {
    g.spawn_bg(() => server.serve(server_end))
    let client = @DevTools.DevToolsClient::make(
      g,
      connect=() => Success(client_end),
      registry~,
      options=@DevTools.DevToolsClientOptions::new(
        clock=@Async.AsyncClock::from_test_clock(tc),
      ),
    )
    assert_true(client.is_connected())
    let remote = server.accept().unwrap()
    let tracer = client.make_tracer(
      tracer=@Observe.Tracer::new(clock=tc.as_clock()),
    )
    tracer.with_span_sync("op", span => span.add_event("step"))
    let names : Array[String] = []
    for _ in 0..<3 {
      match remote.take() {
        Some(Span(s)) => names.push("span:" + s.name)
        Some(SpanEvent(e)) => names.push("event:" + e.name)
        other => fail("unexpected \{@debug.to_string(other)}")
      }
    }
    assert_eq(names, ["span:op", "event:step", "span:op"])
    assert_true(remote.request_metrics())
    guard remote.take()
      is Some(MetricsSnapshot([Histogram(id="latency", count=1, buckets~, ..)])) else {
      fail("expected the histogram snapshot")
    }
    assert_eq(buckets, [(1.0, 0L), (10.0, 1L)])
    client.shutdown()
    // The final snapshot arrives, then the stream ends cleanly.
    guard remote.take() is Some(MetricsSnapshot(_)) else {
      fail("expected the final snapshot")
    }
    assert_eq(remote.take(), None)
    server.shutdown()
  })
}
