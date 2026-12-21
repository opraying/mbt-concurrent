///|
/// An HTTP exchange with a GraphQL endpoint mounted at /graphql.
struct Exchange {
  status : Int32
  content_type : String
  body : String
  allow : String?
}

///|
fn router(
  schema : @GraphQL.GraphQLSchema,
  options? : @GraphQL.RequestOptions,
) -> @Http.HttpRouter {
  @GraphQL.GraphQLServer::make(schema, options?).mount(
    @Http.HttpRouter::empty(),
  )
}

///|
async fn send(
  router : @Http.HttpRouter,
  request : @Http.HttpClientRequest,
) -> Exchange {
  match router.to_client().execute(request) {
    Success(response) => {
      let body = match response.text() {
        Success(t) => t
        _ => fail("unreadable body")
      }
      {
        status: response.status,
        content_type: response.headers.get("content-type").unwrap_or(""),
        body,
        allow: response.headers.get("allow"),
      }
    }
    other => fail("request failed: \{@debug.to_string(other.cancel_reason())}")
  }
}

///|
async fn post(
  router : @Http.HttpRouter,
  body : String,
  accept? : String,
  content_type~ : String = "application/json",
) -> Exchange {
  let headers = match accept {
    Some(a) => @Http.Headers::from_input([("accept", a)])
    None => @Http.Headers::empty()
  }
  send(
    router,
    @Http.HttpClientRequest::post("http://localhost/graphql", headers~).body_text(
      body,
      content_type~,
    ),
  )
}

///|
async fn get(
  router : @Http.HttpRouter,
  params : ArrayView[(String, String)],
  accept? : String,
) -> Exchange {
  let headers = match accept {
    Some(a) => @Http.Headers::from_input([("accept", a)])
    None => @Http.Headers::empty()
  }
  send(
    router,
    @Http.HttpClientRequest::get(
      "http://localhost/graphql",
      headers~,
      url_params=@Http.UrlParams::make(params),
    ),
  )
}

///|
async test "GraphQL over HTTP: POST executes and answers graphql-response+json" {
  let r = router(fixture().schema)
  let body =
    #|{"query":"query Q($n: String) { hello(name: $n) }","variables":{"n":"Ada"},"operationName":"Q"}
  let ex = post(r, body)
  assert_eq(ex.status, 200)
  assert_true(ex.content_type.has_prefix("application/graphql-response+json"))
  assert_eq(ex.body, "{\"data\":{\"hello\":\"Hello, Ada!\"}}")
}

///|
async test "GraphQL over HTTP: request errors are 400, or 200 for legacy application/json" {
  let r = router(fixture().schema)
  let bad = "{\"query\":\"{ nope }\"}"
  let ex = post(r, bad)
  assert_eq(ex.status, 400)
  assert_eq(
    ex.body,
    "{\"errors\":[{\"message\":\"Cannot query field \\\"nope\\\" on type \\\"Query\\\".\",\"locations\":[{\"line\":1,\"column\":3}]}]}",
  )
  let legacy = post(r, bad, accept="application/json")
  assert_eq(legacy.status, 200)
  assert_true(legacy.content_type.has_prefix("application/json"))
  let syntax = post(r, "{\"query\":\"{\"}")
  assert_eq(syntax.status, 400)
  assert_true(syntax.body.contains("Syntax Error: Expected Name, found <EOF>."))
}

///|
async test "GraphQL over HTTP: malformed requests" {
  let r = router(fixture().schema)
  let ex = post(r, "{\"query\":\"{ hello }\"}", content_type="text/plain")
  assert_eq(ex.status, 415)
  let ex = post(r, "{not json")
  assert_eq(ex.status, 400)
  assert_true(ex.body.contains("not valid JSON"))
  let ex = post(r, "{\"query\":1}")
  assert_eq(ex.status, 400)
  assert_true(ex.body.contains("\\\"query\\\" member must be a string"))
  let ex = post(r, "{\"query\":\"{ hello }\",\"variables\":[1]}")
  assert_eq(ex.status, 400)
  let ex = post(r, "{\"query\":\"{ hello }\"}", accept="image/png")
  assert_eq(ex.status, 406)
  let ex = send(
    r,
    @Http.HttpClientRequest::put("http://localhost/graphql").body_text(
      "{}",
      content_type="application/json",
    ),
  )
  assert_eq(ex.status, 405)
  assert_eq(ex.allow, Some("GET, POST"))
}

///|
async test "GraphQL over HTTP: GET runs queries but not mutations" {
  let f = fixture()
  let r = router(f.schema)
  let ex = get(r, [
    ("query", "query Q($n: String) { hello(name: $n) }"),
    ("variables", "{\"n\":\"GET\"}"),
  ])
  assert_eq(ex.status, 200)
  assert_eq(ex.body, "{\"data\":{\"hello\":\"Hello, GET!\"}}")
  let ex = get(r, [("query", "mutation { setGreeting(text: \"x\") }")])
  assert_eq(ex.status, 405)
  assert_eq(ex.allow, Some("POST"))
  assert_eq(f.greeting.val, "hi")
  let ex = get(r, [("query", "{ hello }"), ("variables", "[]")])
  assert_eq(ex.status, 400)
  let ex = get(r, [])
  assert_eq(ex.status, 400)
  // Mutations over POST run.
  let ex = post(r, "{\"query\":\"mutation { setGreeting(text: \\\"yo\\\") }\"}")
  assert_eq(ex.body, "{\"data\":{\"setGreeting\":\"yo\"}}")
  assert_eq(f.greeting.val, "yo")
}

///|
async test "GraphQL over HTTP: resolver errors are masked by default" {
  let f = fixture()
  let ex = post(router(f.schema), "{\"query\":\"{ boom hello }\"}")
  assert_eq(ex.status, 200)
  assert_eq(
    ex.body,
    "{\"errors\":[{\"message\":\"Unexpected error.\",\"locations\":[{\"line\":1,\"column\":3}],\"path\":[\"boom\"]}],\"data\":{\"boom\":null,\"hello\":\"Hello, world!\"}}",
  )
  let open = post(
    router(f.schema, options=@GraphQL.RequestOptions::make()),
    "{\"query\":\"{ boom }\"}",
  )
  assert_true(open.body.contains("secret database password"))
}

///|
async test "GraphQL over HTTP: limits reject deep documents" {
  let f = fixture()
  let r = router(
    f.schema,
    options=@GraphQL.RequestOptions::make(
      limits=@GraphQL.QueryLimits::make(max_depth=Some(3)),
      mask_errors=true,
    ),
  )
  let ex = post(r, "{\"query\":\"{ nested { nested { nested { leaf } } } }\"}")
  assert_eq(ex.status, 400)
  assert_true(
    ex.body.contains(
      "The operation has depth 4, which exceeds the maximum depth of 3.",
    ),
  )
  assert_true(ex.body.contains("DEPTH_LIMIT_EXCEEDED"))
  let ok = post(r, "{\"query\":\"{ nested { nested { leaf } } }\"}")
  assert_eq(ok.status, 200)
}

///|
async test "GraphQL over HTTP: subscriptions stream graphql-sse events" {
  let r = router(fixture().schema)
  let ex = post(
    r,
    "{\"query\":\"subscription { counter(to: 3) }\"}",
    accept="text/event-stream",
  )
  assert_eq(ex.status, 200)
  assert_true(ex.content_type.has_prefix("text/event-stream"))
  assert_eq(
    ex.body,
    "event: next\ndata: {\"data\":{\"counter\":1}}\n\nevent: next\ndata: {\"data\":{\"counter\":2}}\n\nevent: next\ndata: {\"data\":{\"counter\":3}}\n\nevent: complete\ndata: \n\n",
  )
  // A query answered as a single event.
  let ex = post(r, "{\"query\":\"{ hello }\"}", accept="text/event-stream")
  assert_eq(
    ex.body,
    "event: next\ndata: {\"data\":{\"hello\":\"Hello, world!\"}}\n\nevent: complete\ndata: \n\n",
  )
  // Without event-stream, subscriptions are request errors.
  let ex = post(r, "{\"query\":\"subscription { counter(to: 1) }\"}")
  assert_eq(ex.status, 400)
}

///|
async test "GraphQL over HTTP: bounded POST body rejects oversized payloads with 413 without reading full stream" {
  let f = fixture()
  let srv = @GraphQL.GraphQLServer::make(f.schema, max_body_size=100L)
  // Declared content-length over limit
  let req_cl = @Http.HttpServerRequest::make(
    Post,
    "/graphql",
    headers=@Http.Headers::from_input([
      ("content-type", "application/json"),
      ("content-length", "200"),
    ]),
    body=@Http.HttpBody::text(
      "{\"query\":\"{ hello }\"}",
      content_type="application/json",
    ),
  )
  match srv.handle(req_cl) {
    Success(resp) => assert_eq(resp.status, 413)
    _ => fail("expected 413 response")
  }
  // Streaming body without content-length over limit
  let pulled : Ref[Int32] = { val: 0, }
  let stream_body : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::unfold_async(
    0,
    (i : Int32) => {
      pulled.val += 1
      if i >= 100 {
        @Concurrent.Outcome::Success(None)
      } else {
        @Concurrent.Outcome::Success(Some((Bytes::make(64, b' '), i + 1)))
      }
    },
  )
  let req_stream = @Http.HttpServerRequest::make(
    Post,
    "/graphql",
    headers=@Http.Headers::from_input([("content-type", "application/json")]),
    body=@Http.HttpBody::stream(stream_body, content_type="application/json"),
  )
  match srv.handle(req_stream) {
    Success(resp) => assert_eq(resp.status, 413)
    _ => fail("expected 413 response for stream")
  }
  assert_true(pulled.val < 10)
}

///|
async test "GraphQL over HTTP: Interrupted body read propagates instead of HTTP 400" {
  let f = fixture()
  let srv = @GraphQL.GraphQLServer::make(f.schema)
  let int_stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::unfold_async(
    0,
    (_ : Int32) => {
      let out : @Concurrent.Outcome[(Bytes, Int32)?, @Http.HttpBodyError] = @Concurrent.Outcome::Interrupted(
        @Concurrent.CancelReason::UserRequested("cancelled"),
      )
      out
    },
  )
  let req = @Http.HttpServerRequest::make(
    Post,
    "/graphql",
    headers=@Http.Headers::from_input([("content-type", "application/json")]),
    body=@Http.HttpBody::stream(int_stream, content_type="application/json"),
  )
  match srv.handle(req) {
    Interrupted(_) => ()
    _ => fail("expected Interrupted propagation")
  }
}
