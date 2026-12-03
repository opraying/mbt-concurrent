///|
fn http_client(
  router : @Http.HttpRouter,
  query_method~ : @GraphQL.QueryMethod = Post,
) -> @GraphQL.GraphQLClient {
  @GraphQL.GraphQLClient::make(
    @GraphQL.GraphQLProtocol::http(
      router.to_client(),
      "http://localhost/graphql?tenant=a",
      query_method~,
    ),
  )
}

///|
async test "GraphQLProtocol.http: client and server end to end" {
  let f = fixture()
  let methods : Array[String] = []
  let server = @GraphQL.GraphQLServer::make(f.schema, context=req => {
    methods.push(
      "\{@debug.to_string(req.http_method)} \{req.url_params().get_first("tenant").unwrap_or("-")}",
    )
    @Layer.Context::empty()
  })
  let r = server.mount(@Http.HttpRouter::empty())
  let client = http_client(r, query_method=Get)
  assert_eq(client.execute(hello_op(), Some("Net")), Success("Hello, Net!"))
  assert_eq(client.execute(set_greeting_op(), "ok"), Success("ok"))
  assert_eq(methods, ["Get a", "Post a"])
  // Request errors carry the HTTP status.
  let invalid : @GraphQL.Operation[Unit, Json] = @GraphQL.Operation::query(
    "Invalid",
    Source("query Invalid { nope }"),
    variables=@GraphQL.no_variables(),
    result=@Schema.Schema::json(),
  )
  match client.execute(invalid, ()) {
    Failure(e) => {
      assert_eq(e.status(), Some(400))
      assert_true(e.reason() is ResponseError(_))
    }
    _ => fail("expected failure")
  }
  // Subscriptions read graphql-sse.
  assert_eq(
    http_client(r).subscribe(counter_op, 3).run_collect(),
    Success([1, 2, 3]),
  )
}

///|
async test "GraphQLProtocol.http: non-GraphQL responses are transport errors" {
  let r = @Http.HttpRouter::empty()
    .post("/graphql", _ => {
      Success(
        @Http.HttpServerResponse::text(
          "<html>",
          status=200,
          content_type="text/html",
        ),
      )
    })
    .post("/busy", _ => {
      Success(
        @Http.HttpServerResponse::json(
          { "message": "busy" },
          status=503,
          headers=@Http.Headers::from_input([("retry-after", "3")]),
        ),
      )
    })
  let client = http_client(r)
  match client.execute(hello_op(), None) {
    Failure(e) =>
      match e.reason() {
        TransportError(t) => {
          assert_eq(
            t.description,
            "Expected a GraphQL response, received Content-Type text/html",
          )
          assert_eq(t.status, Some(200))
        }
        _ => fail("not a TransportError")
      }
    _ => fail("expected failure")
  }
  let busy = @GraphQL.GraphQLClient::make(
    @GraphQL.GraphQLProtocol::http(r.to_client(), "http://localhost/busy"),
  )
  match busy.execute(hello_op(), None) {
    Failure(e) => {
      assert_true(e.reason() is TransportError(_))
      assert_eq(e.status(), Some(503))
      assert_true(e.is_retryable())
      assert_eq(e.retry_after(), Some(@Concurrent.Duration::seconds(3L)))
    }
    _ => fail("expected failure")
  }
}
