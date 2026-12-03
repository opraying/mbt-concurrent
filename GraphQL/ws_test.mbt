///|
fn upgrade_request() -> @Http.HttpServerRequest raise {
  @Http.HttpServerRequest::from_client_request(
    @Http.HttpClientRequest::get("http://localhost/graphql"),
  )
}

///|
async fn ws_send(conn : @Net.WebSocketConn, json : Json) -> Unit {
  guard conn.send_text(json.stringify()) is Success(_) else {
    fail("send failed")
  }
}

///|
/// The next message as JSON, or "close <code>" / "closed".
async fn ws_next(conn : @Net.WebSocketConn) -> String {
  match conn.recv() {
    Success(Some(Text(t))) => t
    Success(Some(Binary(_))) => "binary"
    Success(None) => "closed"
    Failure(CloseError(code~, reason~)) => "close \{code} \{reason}"
    other => "error \{@debug.to_string(other.cancel_reason())}"
  }
}

///|
/// Run \`body\` against a graphql-transport-ws server on a loopback pair.
async fn with_ws_server(
  server : @GraphQL.GraphQLServer,
  body : async (@Net.WebSocketConn) -> Unit,
) -> Unit {
  let (server_end, client_end) = @Net.WebSocketConn::pair()
  let req = upgrade_request()
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        server.serve_websocket(server_end, req, require_protocol=false)
        server_end.close()
      })
      body(client_end)
      client_end.close()
    })
  })
}

///|
async test "graphql-transport-ws server: init, subscribe, next, complete, ping" {
  let server = @GraphQL.GraphQLServer::make(fixture().schema)
  with_ws_server(server, conn => {
    ws_send(conn, { "type": "connection_init", "payload": {} })
    assert_eq(ws_next(conn), "{\"type\":\"connection_ack\"}")
    ws_send(conn, { "type": "ping", "payload": { "n": 1 } })
    assert_eq(ws_next(conn), "{\"type\":\"pong\",\"payload\":{\"n\":1}}")
    ws_send(conn, {
      "id": "a",
      "type": "subscribe",
      "payload": { "query": "subscription { counter(to: 2) }" },
    })
    assert_eq(
      ws_next(conn),
      "{\"type\":\"next\",\"id\":\"a\",\"payload\":{\"data\":{\"counter\":1}}}",
    )
    assert_eq(
      ws_next(conn),
      "{\"type\":\"next\",\"id\":\"a\",\"payload\":{\"data\":{\"counter\":2}}}",
    )
    assert_eq(ws_next(conn), "{\"type\":\"complete\",\"id\":\"a\"}")
    // Queries are single results.
    ws_send(conn, {
      "id": "b",
      "type": "subscribe",
      "payload": { "query": "{ hello }" },
    })
    assert_eq(
      ws_next(conn),
      "{\"type\":\"next\",\"id\":\"b\",\"payload\":{\"data\":{\"hello\":\"Hello, world!\"}}}",
    )
    assert_eq(ws_next(conn), "{\"type\":\"complete\",\"id\":\"b\"}")
    // Request errors are error messages.
    ws_send(conn, {
      "id": "c",
      "type": "subscribe",
      "payload": { "query": "{ nope }" },
    })
    assert_eq(
      ws_next(conn),
      "{\"type\":\"error\",\"id\":\"c\",\"payload\":[{\"message\":\"Cannot query field \\\"nope\\\" on type \\\"Query\\\".\",\"locations\":[{\"line\":1,\"column\":3}]}]}",
    )
  })
}

///|
async test "graphql-transport-ws server: protocol violations close the socket" {
  let server = @GraphQL.GraphQLServer::make(fixture().schema)
  // subscribe before connection_ack
  with_ws_server(server, conn => {
    ws_send(conn, {
      "id": "a",
      "type": "subscribe",
      "payload": { "query": "{ hello }" },
    })
    assert_eq(ws_next(conn), "close 4401 Unauthorized")
  })
  // invalid JSON
  with_ws_server(server, conn => {
    guard conn.send_text("{oops") is Success(_) else { fail("send") }
    assert_eq(ws_next(conn), "close 4400 Invalid message received")
  })
  // a second connection_init
  with_ws_server(server, conn => {
    ws_send(conn, { "type": "connection_init" })
    assert_eq(ws_next(conn), "{\"type\":\"connection_ack\"}")
    ws_send(conn, { "type": "connection_init" })
    assert_eq(ws_next(conn), "close 4429 Too many initialisation requests")
  })
  // unknown message type
  with_ws_server(server, conn => {
    ws_send(conn, { "type": "connection_init" })
    assert_eq(ws_next(conn), "{\"type\":\"connection_ack\"}")
    ws_send(conn, { "type": "start" })
    assert_eq(ws_next(conn), "close 4400 Invalid message received")
  })
}

///|
async test "graphql-transport-ws server: on_connect and init timeout" {
  let schema = fixture().schema
  let picky = @GraphQL.GraphQLServer::make(schema, on_connect=(payload, _) => {
    payload is Object(m) && m.get("token") is Some(String("secret"))
  })
  with_ws_server(picky, conn => {
    ws_send(conn, { "type": "connection_init", "payload": { "token": "wrong" } })
    assert_eq(ws_next(conn), "close 4403 Forbidden")
  })
  with_ws_server(picky, conn => {
    ws_send(conn, {
      "type": "connection_init",
      "payload": { "token": "secret" },
    })
    assert_eq(ws_next(conn), "{\"type\":\"connection_ack\"}")
  })
  let quick = @GraphQL.GraphQLServer::make(
    schema,
    connection_init_timeout_ms=20,
  )
  with_ws_server(quick, conn => {
    assert_eq(ws_next(conn), "close 4408 Connection initialisation timeout")
  })
  // Without the subprotocol the server refuses the connection.
  let (server_end, client_end) = @Net.WebSocketConn::pair()
  quick.serve_websocket(server_end, upgrade_request())
  assert_eq(ws_next(client_end), "close 4406 Subprotocol not acceptable")
}
