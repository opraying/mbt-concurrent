///|
// graphql-transport-ws client: one shared connection per transport. The
// server side is either the GraphQLServer on a loopback pair or a scripted
// peer; timers run on a TestClock.

///|
/// The next message of a scripted peer as a JSON object.
async fn peer_next(conn : @Net.WebSocketConn) -> Map[String, Json] {
  let text = ws_next(conn)
  let json = @json.parse(text) catch { _ => fail("not JSON: \{text}") }
  guard json is Object(m) else { fail("not an object: \{text}") }
  m
}

///|
/// Read connection_init from a scripted peer and acknowledge it.
async fn peer_ack(conn : @Net.WebSocketConn) -> Unit {
  assert_eq(peer_next(conn).get("type"), Some(Json::string("connection_init")))
  ws_send(conn, { "type": "connection_ack" })
}

///|
/// Read a subscribe message and return its id.
async fn peer_subscribe(conn : @Net.WebSocketConn) -> String {
  let m = peer_next(conn)
  assert_eq(m.get("type"), Some(Json::string("subscribe")))
  guard m.get("id") is Some(String(id)) else { fail("subscribe without id") }
  id
}

///|
/// Yield until \`ready\` holds (bounded by the test's timeout).
async fn wait_until(ready : () -> Bool) -> Unit {
  while !ready() {
    @async.pause()
  }
}

///|
/// A connect function handing out the client ends of \`pairs\` in order.
fn pair_connector(
  pairs : Array[(@Net.WebSocketConn, @Net.WebSocketConn)],
  count : Ref[Int32],
) -> async () -> @Concurrent.Outcome[@Net.WebSocketConn, @Net.SocketError] {
  () => {
    let i = count.val
    count.val += 1
    if i < pairs.length() {
      Success(pairs[i].1)
    } else {
      Failure(@Net.SocketError::OpenError("no more test connections"))
    }
  }
}

///|
let sub_request : @GraphQL.GraphQLRequest = @GraphQL.GraphQLRequest::make(
  Subscription,
  "subscription { x }",
  "X",
)

///|
let query_request : @GraphQL.GraphQLRequest = @GraphQL.GraphQLRequest::make(
  Query,
  "{ y }",
  "Y",
)

///|
fn bodies(
  out : @Concurrent.Outcome[
    Array[@GraphQL.ProtocolResponse],
    @GraphQL.TransportError,
  ],
) -> String {
  match out {
    Success(rs) => rs.map(r => r.body.stringify()).join(" ")
    Failure(e) => "failure: \{e.description}"
    _ => "other"
  }
}

///|
async test "graphql-transport-ws client: concurrent operations share one connection" {
  let server = @GraphQL.GraphQLServer::make(fixture().schema)
  let (server_end, client_end) = @Net.WebSocketConn::pair()
  let req = upgrade_request()
  let connects = Ref(0)
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        server.serve_websocket(server_end, req, require_protocol=false)
      })
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        pair_connector([(server_end, client_end)], connects),
        connection_params=() => Some({ "token": "t" }),
      )
      let client = @GraphQL.GraphQLClient::make(protocol)
      @async.with_task_group(ops => {
        let a = ops.spawn(() => client.subscribe(counter_op, 3).run_collect())
        let b = ops.spawn(() => client.subscribe(counter_op, 5).run_collect())
        let c = ops.spawn(() => client.execute(hello_op(), Some("ws")))
        let d = ops.spawn(() => client.subscribe(counter_op, 2).run_collect())
        assert_eq(a.wait(), Success([1, 2, 3]))
        assert_eq(b.wait(), Success([1, 2, 3, 4, 5]))
        assert_eq(c.wait(), Success("Hello, ws!"))
        assert_eq(d.wait(), Success([1, 2]))
      })
      assert_eq(connects.val, 1)
      group.return_immediately()
    })
  })
}

///|
async test "graphql-transport-ws client: ids, routing and a single connection_init" {
  let (peer, client_end) = @Net.WebSocketConn::pair()
  let connects = Ref(0)
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        pair_connector([(peer, client_end)], connects),
        keep_alive_ms=None,
      )
      let first = group.spawn(() => {
        protocol.subscribe(sub_request).run_collect()
      })
      let second = group.spawn(() => {
        protocol.subscribe(sub_request).run_collect()
      })
      peer_ack(peer)
      let ids = [peer_subscribe(peer), peer_subscribe(peer)]
      ids.sort()
      assert_eq(ids, ["1", "2"])
      // Interleaved results reach their own operation; unknown ids are
      // ignored.
      ws_send(peer, {
        "id": "2",
        "type": "next",
        "payload": { "data": { "n": 20 } },
      })
      ws_send(peer, {
        "id": "1",
        "type": "next",
        "payload": { "data": { "n": 10 } },
      })
      ws_send(peer, {
        "id": "9",
        "type": "next",
        "payload": { "data": { "n": 90 } },
      })
      ws_send(peer, { "id": "1", "type": "complete" })
      ws_send(peer, {
        "id": "2",
        "type": "next",
        "payload": { "data": { "n": 21 } },
      })
      assert_eq(bodies(first.wait()), "{\"data\":{\"n\":10}}")
      ws_send(peer, {
        "id": "2",
        "type": "error",
        "payload": [{ "message": "boom" }],
      })
      assert_eq(
        bodies(second.wait()),
        "{\"data\":{\"n\":20}} {\"data\":{\"n\":21}} {\"errors\":[{\"message\":\"boom\"}]}",
      )
      // Both completed by the server: no complete is sent, and the idle
      // connection closes with 1000.
      assert_eq(ws_next(peer), "closed")
      assert_eq(connects.val, 1)
    })
  })
}

///|
async test "graphql-transport-ws client: stopping or interrupting an operation sends complete" {
  let (peer, client_end) = @Net.WebSocketConn::pair()
  let tc = @Concurrent.TestClock::new()
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        () => Success(client_end),
        keep_alive_ms=None,
        idle_timeout_ms=5000,
        clock=@Async.AsyncClock::from_test_clock(tc),
      )
      // A consumer that stops after the first result.
      let first = group.spawn(() => {
        protocol.subscribe(sub_request).take(1).run_collect()
      })
      peer_ack(peer)
      assert_eq(peer_subscribe(peer), "1")
      ws_send(peer, {
        "id": "1",
        "type": "next",
        "payload": { "data": { "n": 1 } },
      })
      assert_eq(bodies(first.wait()), "{\"data\":{\"n\":1}}")
      assert_eq(ws_next(peer), "{\"id\":\"1\",\"type\":\"complete\"}")
      // An interrupted consumer: the connection is still open (idle
      // timeout), so no second connection_init.
      let delivered = Ref(0)
      let second = group.spawn(allow_failure=true, () => {
        protocol
        .subscribe(sub_request)
        .run_for_each(_ => {
          delivered.val += 1
          Success(())
        })
        |> ignore
      })
      assert_eq(peer_subscribe(peer), "2")
      ws_send(peer, {
        "id": "2",
        "type": "next",
        "payload": { "data": { "n": 2 } },
      })
      wait_until(() => delivered.val == 1)
      second.cancel()
      assert_eq(ws_next(peer), "{\"id\":\"2\",\"type\":\"complete\"}")
      // Idle for idle_timeout_ms: closed with 1000.
      wait_until(() => tc.pending_count() > 0)
      tc.adjust(5000L) |> ignore
      assert_eq(ws_next(peer), "closed")
    })
  })
}

///|
async test "graphql-transport-ws client: idle timeout keeps the connection for the next operation" {
  let (peer, client_end) = @Net.WebSocketConn::pair()
  let tc = @Concurrent.TestClock::new()
  let connects = Ref(0)
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        pair_connector([(peer, client_end)], connects),
        keep_alive_ms=None,
        idle_timeout_ms=5000,
        clock=@Async.AsyncClock::from_test_clock(tc),
      )
      let first = group.spawn(() => protocol.execute(query_request))
      peer_ack(peer)
      assert_eq(peer_subscribe(peer), "1")
      ws_send(peer, {
        "id": "1",
        "type": "next",
        "payload": { "data": { "y": 1 } },
      })
      ws_send(peer, { "id": "1", "type": "complete" })
      assert_true(first.wait() is Success(_))
      // Within the idle timeout the same connection serves the next one.
      wait_until(() => tc.pending_count() > 0)
      tc.adjust(4999L) |> ignore
      let second = group.spawn(() => protocol.execute(query_request))
      assert_eq(peer_subscribe(peer), "2")
      ws_send(peer, {
        "id": "2",
        "type": "next",
        "payload": { "data": { "y": 2 } },
      })
      assert_true(second.wait() is Success(_))
      // The query's stream stopped after its first result, before the
      // server's complete: the client completes it.
      assert_eq(ws_next(peer), "{\"id\":\"2\",\"type\":\"complete\"}")
      // The first timer was superseded; a full idle period closes.
      tc.adjust(1L) |> ignore
      wait_until(() => tc.pending_count() > 0)
      tc.adjust(5000L) |> ignore
      assert_eq(ws_next(peer), "closed")
      assert_eq(connects.val, 1)
    })
  })
}

///|
async test "graphql-transport-ws client: a lost connection fails its operations and the next one reconnects" {
  let pairs = [@Net.WebSocketConn::pair(), @Net.WebSocketConn::pair()]
  let connects = Ref(0)
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        pair_connector(pairs, connects),
        keep_alive_ms=None,
      )
      let first = group.spawn(() => protocol.execute(query_request))
      let peer = pairs[0].0
      peer_ack(peer)
      assert_eq(peer_subscribe(peer), "1")
      peer.send_close(code=1012, reason="restart") |> ignore
      match first.wait() {
        Failure(e) => {
          assert_eq(e.close_code, Some(1012))
          assert_false(e.fatal)
        }
        _ => fail("expected a failure")
      }
      // No reconnect policy: the next operation opens a new connection.
      let second = group.spawn(() => protocol.execute(query_request))
      let peer = pairs[1].0
      peer_ack(peer)
      assert_eq(peer_subscribe(peer), "2")
      ws_send(peer, {
        "id": "2",
        "type": "next",
        "payload": { "data": { "y": 2 } },
      })
      assert_eq(
        second.wait().map(r => r.body.stringify()),
        Success("{\"data\":{\"y\":2}}"),
      )
      assert_eq(connects.val, 2)
    })
  })
}

///|
async test "graphql-transport-ws client: reconnect resubscribes subscriptions but never replays queries" {
  let pairs = [@Net.WebSocketConn::pair(), @Net.WebSocketConn::pair()]
  let connects = Ref(0)
  let init_count = Ref(0)
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        pair_connector(pairs, connects),
        connection_params=() => {
          init_count.val += 1
          Some({ "attempt": Json::number(init_count.val.to_double()) })
        },
        keep_alive_ms=None,
        reconnect=@Schedule.StepSchedule::recurs(3).map(n => n.to_int64()),
      )
      let sub = group.spawn(() => protocol.subscribe(sub_request).run_collect())
      let peer = pairs[0].0
      peer_ack(peer)
      assert_eq(peer_subscribe(peer), "1")
      let query = group.spawn(() => protocol.execute(query_request))
      assert_eq(peer_subscribe(peer), "2")
      ws_send(peer, {
        "id": "1",
        "type": "next",
        "payload": { "data": { "n": 1 } },
      })
      peer.send_close(code=1012, reason="restart") |> ignore
      match query.wait() {
        Failure(e) => assert_eq(e.close_code, Some(1012))
        _ => fail("the query must not be replayed")
      }
      // The subscription is sent again, with its id, on the new socket.
      let peer = pairs[1].0
      let init = peer_next(peer)
      assert_eq(init.get("type"), Some(Json::string("connection_init")))
      assert_eq(init.get("payload"), Some({ "attempt": 2 }))
      ws_send(peer, { "type": "connection_ack" })
      assert_eq(peer_subscribe(peer), "1")
      ws_send(peer, {
        "id": "1",
        "type": "next",
        "payload": { "data": { "n": 2 } },
      })
      ws_send(peer, { "id": "1", "type": "complete" })
      assert_eq(bodies(sub.wait()), "{\"data\":{\"n\":1}} {\"data\":{\"n\":2}}")
      assert_eq(connects.val, 2)
    })
  })
}

///|
async test "graphql-transport-ws client: reconnect gives up on fatal codes and when the schedule is done" {
  // 4403 is fatal: no second attempt.
  let pairs = [@Net.WebSocketConn::pair(), @Net.WebSocketConn::pair()]
  let connects = Ref(0)
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        pair_connector(pairs, connects),
        keep_alive_ms=None,
        reconnect=@Schedule.StepSchedule::recurs(3).map(n => n.to_int64()),
      )
      let sub = group.spawn(() => protocol.subscribe(sub_request).run_collect())
      let peer = pairs[0].0
      ignore(peer_next(peer))
      peer.send_close(code=4403, reason="Forbidden") |> ignore
      assert_eq(
        bodies(sub.wait()),
        "failure: The graphql-ws connection closed with code 4403: Forbidden",
      )
      assert_eq(connects.val, 1)
    })
  })
  // Connection failures are retried until the schedule is done; the last
  // error is reported.
  let connects = Ref(0)
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        pair_connector([], connects),
        keep_alive_ms=None,
        reconnect=@Schedule.StepSchedule::recurs(2).map(n => n.to_int64()),
      )
      match protocol.execute(query_request) {
        Failure(e) =>
          // Effect's SocketError message for an open failure.
          assert_true(e.description.contains("An error occurred during Open"))
        _ => fail("expected a failure")
      }
      assert_eq(connects.val, 3)
    })
  })
}

///|
async test "graphql-transport-ws client: keep-alive pings and a missing pong" {
  let (peer, client_end) = @Net.WebSocketConn::pair()
  let tc = @Concurrent.TestClock::new()
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        () => Success(client_end),
        keep_alive_ms=Some(1000),
        clock=@Async.AsyncClock::from_test_clock(tc),
      )
      let sub = group.spawn(() => protocol.subscribe(sub_request).run_collect())
      peer_ack(peer)
      assert_eq(peer_subscribe(peer), "1")
      // A server ping is answered.
      ws_send(peer, { "type": "ping" })
      assert_eq(ws_next(peer), "{\"type\":\"pong\"}")
      wait_until(() => tc.pending_count() > 0)
      tc.adjust(1000L) |> ignore
      assert_eq(ws_next(peer), "{\"type\":\"ping\"}")
      ws_send(peer, { "type": "pong" })
      wait_until(() => tc.pending_count() > 0)
      tc.adjust(1000L) |> ignore
      assert_eq(ws_next(peer), "{\"type\":\"ping\"}")
      // No answer within the next interval: the connection is lost.
      wait_until(() => tc.pending_count() > 0)
      tc.adjust(1000L) |> ignore
      match sub.wait() {
        Failure(e) => {
          assert_eq(
            e.description,
            "The graphql-ws server did not answer the keep-alive ping",
          )
          assert_false(e.fatal)
        }
        _ => fail("expected a failure")
      }
    })
  })
}

///|
async test "graphql-transport-ws client: invalid server messages and close codes" {
  // A server that acknowledges and then sends garbage.
  let (peer, client_end) = @Net.WebSocketConn::pair()
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        () => Success(client_end),
        keep_alive_ms=None,
      )
      group.spawn_bg(() => {
        peer_ack(peer)
        ignore(peer_subscribe(peer))
        ws_send(peer, { "type": "next", "payload": {} })
        ws_next(peer) |> ignore
      })
      match protocol.subscribe(sub_request).run_collect() {
        Failure(e) => {
          assert_eq(
            e.description,
            "Invalid graphql-ws message: next without an id",
          )
          assert_eq(e.close_code, Some(4400))
        }
        other =>
          fail(
            "expected failure, got \{@debug.to_string(other.cancel_reason())}",
          )
      }
    })
  })
  // A server that closes with 4403.
  let (peer, client_end) = @Net.WebSocketConn::pair()
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        () => Success(client_end),
        keep_alive_ms=None,
      )
      group.spawn_bg(() => {
        ws_next(peer) |> ignore
        peer.send_close(code=4403, reason="Forbidden") |> ignore
      })
      match protocol.execute(sub_request) {
        Failure(e) => {
          assert_eq(e.close_code, Some(4403))
          assert_eq(
            e.description,
            "The graphql-ws connection closed with code 4403: Forbidden",
          )
          let err = @GraphQL.GraphQLClientError(
            operation="X",
            reason=TransportError(e),
          )
          assert_false(err.is_retryable())
        }
        _ => fail("expected failure")
      }
    })
  })
  // A server that never acknowledges.
  let (_peer, client_end) = @Net.WebSocketConn::pair()
  let tc = @Concurrent.TestClock::new()
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let protocol = @GraphQL.GraphQLProtocol::websocket(
        group,
        () => Success(client_end),
        ack_timeout_ms=3000,
        keep_alive_ms=None,
        clock=@Async.AsyncClock::from_test_clock(tc),
      )
      let op = group.spawn(() => protocol.execute(sub_request))
      wait_until(() => tc.pending_count() > 0)
      tc.adjust(3000L) |> ignore
      match op.wait() {
        Failure(e) =>
          assert_eq(
            e.description,
            "The graphql-ws server did not send connection_ack",
          )
        _ => fail("expected failure")
      }
    })
  })
}

///|
async test "graphql-transport-ws client: operations fail once the task group has ended" {
  let (_peer, client_end) = @Net.WebSocketConn::pair()
  let holder : Ref[@GraphQL.GraphQLProtocol?] = Ref(None)
  @async.with_task_group(group => {
    holder.val = Some(
      @GraphQL.GraphQLProtocol::websocket(
        group,
        () => Success(client_end),
        keep_alive_ms=None,
      ),
    )
  })
  guard holder.val is Some(protocol) else { fail("no protocol") }
  match protocol.execute(query_request) {
    Failure(e) => {
      assert_true(e.fatal)
      assert_eq(
        e.description,
        "The graphql-ws transport's task group has ended",
      )
    }
    _ => fail("expected failure")
  }
}
