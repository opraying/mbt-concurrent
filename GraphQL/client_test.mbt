///|
fn hello_op() -> @GraphQL.Operation[String?, String] {
  @GraphQL.Operation::query(
    "Hello",
    Source("query Hello($name: String) { hello(name: $name) }"),
    variables=@Schema.Schema::struct1(
      @Schema.Field::optional("name", @Schema.Schema::string()),
      build=n => n,
      deconstruct=n => n,
    ),
    result=@Schema.Schema::struct1(
      @Schema.Field::required("hello", @Schema.Schema::string()),
      build=h => h,
      deconstruct=h => h,
    ),
  )
}

///|
let counter_op : @GraphQL.Operation[Int32, Int32] = @GraphQL.Operation::subscription(
  "Counter",
  Source("subscription Counter($to: Int!) { counter(to: $to) }"),
  variables=@Schema.Schema::struct1(
    @Schema.Field::required("to", @Schema.Schema::int()),
    build=n => n,
    deconstruct=n => n,
  ),
  result=@Schema.Schema::struct1(
    @Schema.Field::required("counter", @Schema.Schema::int()),
    build=n => n,
    deconstruct=n => n,
  ),
)

///|
fn boom_op() -> @GraphQL.Operation[Unit, (String?, String)] {
  @GraphQL.Operation::query(
    "Boom",
    Source("query Boom { boom hello }"),
    variables=@GraphQL.no_variables(),
    result=@Schema.Schema::struct2(
      @Schema.Field::optional_or_null("boom", @Schema.Schema::string()),
      @Schema.Field::required("hello", @Schema.Schema::string()),
      build=(b, h) => (b, h),
      deconstruct=t => t,
    ),
  )
}

///|
fn set_greeting_op() -> @GraphQL.Operation[String, String] {
  @GraphQL.Operation::mutation(
    "SetGreeting",
    Source("mutation SetGreeting($text: String!) { setGreeting(text: $text) }"),
    variables=@Schema.Schema::struct1(
      @Schema.Field::required("text", @Schema.Schema::string()),
      build=n => n,
      deconstruct=n => n,
    ),
    result=@Schema.Schema::struct1(
      @Schema.Field::required("setGreeting", @Schema.Schema::string()),
      build=n => n,
      deconstruct=n => n,
    ),
  )
}

///|
fn local_client(f : Fixture) -> @GraphQL.GraphQLClient {
  @GraphQL.GraphQLClient::make(@GraphQL.GraphQLProtocol::from_schema(f.schema))
}

///|
fn[A] reason_of(
  o : @Concurrent.Outcome[A, @GraphQL.GraphQLClientError],
) -> @GraphQL.GraphQLClientErrorReason raise {
  match o {
    Failure(e) => e.reason()
    _ => fail("expected a GraphQLClientError")
  }
}

///|
async test "GraphQLClient: typed execute over the in-process transport" {
  let f = fixture()
  let client = local_client(f)
  assert_eq(client.execute(hello_op(), Some("Ada")), Success("Hello, Ada!"))
  assert_eq(client.execute(hello_op(), None), Success("Hello, world!"))
  assert_eq(client.execute(set_greeting_op(), "hey"), Success("hey"))
  assert_eq(f.greeting.val, "hey")
}

///|
async test "GraphQLClient: errors map to GraphQLClientError reasons" {
  let client = local_client(fixture())
  let out = client.execute(boom_op(), ())
  guard reason_of(out) is ResponseError(r) else { fail("not a ResponseError") }
  assert_eq(r.errors.length(), 1)
  assert_eq(r.errors[0].message, "secret database password")
  assert_eq(r.data, Some({ "boom": Json::null(), "hello": "Hello, world!" }))
  match out {
    Failure(e) => {
      assert_eq(e.message(), "Boom: ResponseError: secret database password")
      assert_false(e.is_retryable())
    }
    _ => fail("expected failure")
  }
  // Partial results keep the data and the errors.
  match client.execute_partial(boom_op(), ()) {
    Success(p) => {
      assert_eq(p.data, (None, "Hello, world!"))
      assert_eq(p.errors.length(), 1)
    }
    _ => fail("expected partial success")
  }
  // Data that does not match the result schema.
  let wrong : @GraphQL.Operation[Unit, Int32] = @GraphQL.Operation::query(
    "Wrong",
    Source("query Wrong { hello }"),
    variables=@GraphQL.no_variables(),
    result=@Schema.Schema::struct1(
      @Schema.Field::required("hello", @Schema.Schema::int()),
      build=n => n,
      deconstruct=n => n,
    ),
  )
  assert_true(reason_of(client.execute(wrong, ())) is DecodeError(_))
  // Variables that do not encode.
  let strict_vars : @GraphQL.Operation[String, String] = @GraphQL.Operation::query(
    "Hello",
    Source("query Hello($name: String) { hello(name: $name) }"),
    variables=@Schema.Schema::struct1(
      @Schema.Field::required("name", @Schema.Schema::non_empty_string()),
      build=n => n,
      deconstruct=n => n,
    ),
    result=@Schema.Schema::struct1(
      @Schema.Field::required("hello", @Schema.Schema::string()),
      build=h => h,
      deconstruct=h => h,
    ),
  )
  assert_true(reason_of(client.execute(strict_vars, "")) is EncodeError(_))
  // Request errors have no data.
  let invalid : @GraphQL.Operation[Unit, Json] = @GraphQL.Operation::query(
    "Invalid",
    Source("query Invalid { nope }"),
    variables=@GraphQL.no_variables(),
    result=@Schema.Schema::json(),
  )
  guard reason_of(client.execute(invalid, ())) is ResponseError(r) else {
    fail("not a ResponseError")
  }
  assert_eq(r.data, None)
}

///|
async test "GraphQLClient: subscriptions over the in-process transport" {
  let client = local_client(fixture())
  assert_eq(client.subscribe(counter_op, 3).run_collect(), Success([1, 2, 3]))
  let failing : @GraphQL.Operation[Unit, Int32] = @GraphQL.Operation::subscription(
    "Failing",
    Source("subscription Failing { failing }"),
    variables=@GraphQL.no_variables(),
    result=@Schema.Schema::int(),
  )
  match client.subscribe(failing, ()).run_collect() {
    Failure(e) => assert_eq(e.reason().message(), "stream broke")
    _ => fail("expected failure")
  }
  // A subscription cannot be executed.
  assert_true(client.execute(counter_op, 1) is Defect(_))
}

///|
async test "GraphQLClient: middlewares wrap requests in group then operation order" {
  let seen : Array[String] = []
  let protocol = @GraphQL.GraphQLProtocol::make(
    execute=request => {
      seen.push(request.headers.get("x-trace").unwrap_or(""))
      Success({
        body: { "data": { "hello": Json::string(request.operation_name) } },
        status: Some(200),
        headers: [],
      })
    },
    subscribe=_ => @Stream.Stream::empty(),
  )
  let tag = (label : String) => {
    @GraphQL.GraphQLMiddleware::map_request((request, _) => {
      let previous = request.headers.get("x-trace").unwrap_or("")
      { ..request, headers: request.headers.set("x-trace", previous + label), }
    })
  }
  let op = hello_op().middleware(tag("op"))
  let group = @GraphQL.GraphQLGroup::make([op.erase()]).middleware(
    tag("group,"),
  )
  let client = @GraphQL.GraphQLClient::make(protocol, group~)
  assert_eq(client.execute(op, None), Success("Hello"))
  assert_eq(seen, ["group,op"])
  // Merged groups keep their middlewares.
  let merged = @GraphQL.GraphQLGroup::merge([group])
  let client = @GraphQL.GraphQLClient::make(protocol, group=merged)
  assert_eq(client.execute(op, None), Success("Hello"))
  assert_eq(seen, ["group,op", "group,op"])
  // Operations outside the group are rejected.
  assert_true(
    reason_of(client.execute(set_greeting_op(), "x")) is EncodeError(_),
  )
  // Duplicate names fail.
  let dup = try {
    @GraphQL.GraphQLGroup::make([
      hello_op().erase(),
      { ..set_greeting_op().erase(), name: "Hello", },
    ])
    |> ignore
    false
  } catch {
    _ => true
  }
  assert_true(dup)
}

///|
async test "GraphQLClient: response classification" {
  let respond = (status : Int32, body : Json, headers : Array[(String, String)]) => {
    @GraphQL.GraphQLProtocol::make(
      execute=_ => Success({ body, status: Some(status), headers, }),
      subscribe=_ => @Stream.Stream::empty(),
    )
  }
  let clock = @Async.AsyncClock::from_test_clock(@Concurrent.TestClock::new())
  let client = @GraphQL.GraphQLClient::make(
    respond(503, {}, [("retry-after", "7")]),
    clock~,
  )
  let out = client.execute(hello_op(), None)
  guard reason_of(out) is TransportError(t) else {
    fail("not a TransportError")
  }
  assert_eq(t.description, "HTTP 503 response without GraphQL errors")
  assert_eq(t.status, Some(503))
  match out {
    Failure(e) => {
      assert_true(e.is_retryable())
      assert_eq(e.retry_after(), Some(@Concurrent.Duration::seconds(7L)))
      assert_eq(e.status(), Some(503))
    }
    _ => fail("expected failure")
  }
  let client = @GraphQL.GraphQLClient::make(
    respond(200, { "data": Json::null() }, []),
  )
  assert_eq(
    reason_of(client.execute(hello_op(), None)),
    DecodeError("data is null or missing without errors"),
  )
  let client = @GraphQL.GraphQLClient::make(respond(200, [1, 2], []))
  assert_true(
    reason_of(client.execute(hello_op(), None))
    .message()
    .has_prefix("Not a GraphQL response"),
  )
  let client = @GraphQL.GraphQLClient::make(
    respond(429, { "errors": [{ "message": "slow down" }] }, []),
  )
  match client.execute(hello_op(), None) {
    Failure(e) => {
      assert_true(e.reason() is ResponseError(_))
      assert_true(e.is_retryable())
    }
    _ => fail("expected failure")
  }
}

///|
test "is_fatal_close_code follows graphql-transport-ws" {
  for code in [1000, 1001, 1005, 1006, 1012, 1013, 1014, 4408, 4499, 3000] {
    assert_false(@GraphQL.is_fatal_close_code(code), msg="code \{code}")
  }
  for code in [1002, 1003, 1008, 1011, 4400, 4401, 4403, 4406, 4409, 4429, 4500] {
    assert_true(@GraphQL.is_fatal_close_code(code), msg="code \{code}")
  }
}

///|
async test "GraphQLClient: test clients answer from handlers" {
  let handlers = @GraphQL.TestHandlers::new()
    .on(hello_op(), (name, _) => Success("hi \{name.unwrap_or("?")}"))
    .on_subscription(counter_op, (to, _) => {
      @Stream.Stream::from_iter(Array::makei(to, i => i * 10).iter())
    })
  let client = @GraphQL.GraphQLClient::make_test(handlers)
  assert_eq(client.execute(hello_op(), Some("Bo")), Success("hi Bo"))
  assert_eq(client.subscribe(counter_op, 2).run_collect(), Success([0, 10]))
  match client.execute(set_greeting_op(), "x") {
    Defect(d) =>
      assert_eq(
        d.message,
        "GraphQLClient: Unimplemented operation \"SetGreeting\"",
      )
    _ => fail("expected a defect")
  }
}

///|
fn items_op() -> @GraphQL.Operation[String?, Json] {
  @GraphQL.Operation::query(
    "Items",
    Source(
      "query Items($after: String) { items(first: 2, after: $after) { pageInfo { hasNextPage endCursor } nodes { id } } }",
    ),
    variables=@Schema.Schema::struct1(
      @Schema.Field::optional("after", @Schema.Schema::string()),
      build=n => n,
      deconstruct=n => n,
    ),
    result=@Schema.Schema::json(),
  )
}

///|
fn item_connection(data : Json) -> @GraphQL.NodesConnection[String]? {
  guard data is Object(m) && m.get("items") is Some(Object(c)) else {
    return None
  }
  guard c.get("pageInfo") is Some(Object(info)) else { return None }
  let nodes = match c.get("nodes") {
    Some(Array(ns)) =>
      Some(
        ns.map(n => {
          match n {
            Object(o) =>
              match o.get("id") {
                Some(String(id)) => id
                _ => ""
              }
            _ => ""
          }
        }),
      )
    _ => None
  }
  Some({
    page_info: {
      has_next_page: info.get("hasNextPage") is Some(True),
      end_cursor: match info.get("endCursor") {
        Some(String(s)) => Some(s)
        _ => None
      },
    },
    nodes,
  })
}

///|
async test "GraphQLClient: pages and items follow cursors" {
  let client = local_client(fixture())
  assert_eq(
    client.items(items_op(), after => after, item_connection).run_collect(),
    Success(["item0", "item1", "item2", "item3", "item4"]),
  )
  let pages = client
    .pages(items_op(), after => after, item_connection, c => c.page_info)
    .run_collect()
  match pages {
    Success(ps) => assert_eq(ps.length(), 3)
    _ => fail("expected pages")
  }
  // A cursor that does not advance.
  let stuck = client.items(items_op(), _ => Some("0"), item_connection)
  match stuck.run_collect() {
    Failure(e) =>
      assert_eq(
        e.reason(),
        PaginationError(
          description="endCursor \"2\" did not advance",
          cursor=Some("2"),
        ),
      )
    other =>
      fail(
        "expected PaginationError, got \{@debug.to_string(other.cancel_reason())}",
      )
  }
}

///|
test "templates render joined and sliced documents" {
  let template : @GraphQL.DocumentTemplate = {
    variables: [{ name: "name", body: "String", }],
    directives: None,
    selections: [
      { alias_: None, name: Some("hello"), body: ["(name:$", "name", ")"], },
      { alias_: Some("again"), name: Some("hello"), body: [], },
    ],
    fragments: [],
  }
  assert_eq(
    template.join(Query, "Hello"),
    "query Hello($name:String){hello(name:$name)again:hello}",
  )
  assert_eq(
    template.render_slices(Query, "Hello", ["_0_", "_1_"]),
    "query Hello($_0_name:String$_1_name:String){_0_hello:hello(name:$_0_name)_0_again:hello _1_hello:hello(name:$_1_name)_1_again:hello}",
  )
  let result = @GraphQL.ExecutionResult::make(
    data={ "_0_hello": "a", "_0_again": "b", "_1_hello": "c", "_1_again": "d" },
    errors=[@GraphQL.GraphQLError::make("bad", path=[Key("_1_hello")])],
  )
  let split = template.split_result(result, ["_0_", "_1_"]).unwrap()
  assert_eq(split[0].data, Some({ "hello": "a", "again": "b" }))
  assert_eq(split[1].data, Some({ "hello": "c", "again": "d" }))
  assert_eq(split[0].errors.length(), 0)
  assert_eq(split[1].errors[0].path, Some([Key("hello")]))
  // Unattributable errors.
  let orphan = @GraphQL.ExecutionResult::make(data={}, errors=[
    @GraphQL.GraphQLError::make("bad"),
  ])
  assert_eq(template.split_result(orphan, ["_0_"]), None)
  let spread : @GraphQL.DocumentTemplate = {
    ..template,
    selections: [{ alias_: None, name: None, body: ["...F"], }],
  }
  let e = try {
    spread.render_slices(Query, "Q", ["_0_"]) |> ignore
    ""
  } catch {
    Failure(msg) => msg
  }
  assert_true(
    e.contains(
      "Cannot render slices of operation Q: it has a fragment spread or inline fragment at the root",
    ),
  )
}

///|
test "other_typename and enum_literals" {
  let other = @GraphQL.other_typename(["User", "Bot"])
  assert_eq(other.decode("Team"), "Team")
  assert_true((Some(other.decode("User")) catch { _ => None }) is None)
  let e = @GraphQL.enum_literals(["RED", "GREEN"])
  assert_eq(e.decode("BLUE"), "BLUE")
  let ann = e.annotations()
  assert_eq(ann.title, Some("enum(RED | GREEN)"))
  assert_eq(
    ann.description,
    Some("One of \"RED\", \"GREEN\", or any string the server adds later"),
  )
}
