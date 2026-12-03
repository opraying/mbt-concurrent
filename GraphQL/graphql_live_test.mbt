///|
/// Run \`body\` against a live HTTP server serving the fixture schema at
/// /graphql (HTTP and graphql-transport-ws).
async fn with_live_graphql(
  server : @GraphQL.GraphQLServer,
  body : async (Int32) -> Unit,
) -> Unit {
  let failure : Ref[String?] = Ref(None)
  let out = @Http.HttpServer::with_live(
    server.mount(@Http.HttpRouter::empty()).to_http_app(),
    async fn(addr) {
      @async.with_timeout(20000, () => body(addr.port)) catch {
        err => failure.val = Some(@debug.to_string(err))
      }
      Success(())
    },
    host="127.0.0.1",
    port=0,
  )
  if failure.val is Some(msg) {
    fail(msg)
  }
  guard out is Success(_) else { fail("server failed") }
}

///|
async test "live: GraphQL over HTTP and graphql-transport-ws on a real socket" {
  let f = fixture()
  let server = @GraphQL.GraphQLServer::make(f.schema, on_connect=(payload, _) => {
    payload is Object(m) && m.get("token") is Some(String("live"))
  })
  with_live_graphql(server, port => {
    let url = "http://127.0.0.1:\{port}/graphql"
    let http = @GraphQL.GraphQLProtocol::http(
      @Http.HttpClient::live(),
      url,
      query_method=Get,
    )
    let client = @GraphQL.GraphQLClient::make(http)
    assert_eq(client.execute(hello_op(), Some("live")), Success("Hello, live!"))
    assert_eq(client.execute(set_greeting_op(), "wire"), Success("wire"))
    assert_eq(client.subscribe(counter_op, 2).run_collect(), Success([1, 2]))
    // Subscriptions over WebSocket.
    @async.with_task_group(group => {
      let ws = @GraphQL.GraphQLProtocol::websocket_url(
        group,
        "ws://127.0.0.1:\{port}/graphql",
        connection_params=() => Some({ "token": "live" }),
      )
      let ws_client = @GraphQL.GraphQLClient::make(http.with_subscriptions(ws))
      assert_eq(
        ws_client.subscribe(counter_op, 3).run_collect(),
        Success([1, 2, 3]),
      )
      // A rejected connection_init closes with 4403, which is not retried.
      let denied = @GraphQL.GraphQLClient::make(
        @GraphQL.GraphQLProtocol::websocket_url(
          group,
          "ws://127.0.0.1:\{port}/graphql",
          connection_params=() => Some({ "token": "nope" }),
        ),
      )
      match denied.subscribe(counter_op, 1).run_collect() {
        Failure(e) =>
          match e.reason() {
            TransportError(t) => assert_eq(t.close_code, Some(4403))
            _ => fail("expected a TransportError")
          }
        _ => fail("expected failure")
      }
    })
  })
}
