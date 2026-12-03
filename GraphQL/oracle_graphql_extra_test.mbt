///|
/// The harness schema of graphql-js's validation tests, built once.
let oracle_harness_schema : Ref[@GraphQL.GraphQLSchema?] = { val: None, }

///|
fn oracle_harness() -> @GraphQL.GraphQLSchema raise {
  match oracle_harness_schema.val {
    Some(s) => s
    None => {
      guard @json.parse(oracle_graphql_corpus_schema()) is String(sdl) else {
        fail("no harness schema")
      }
      let s = @GraphQL.GraphQLSchema::from_sdl(sdl)
      oracle_harness_schema.val = Some(s)
      s
    }
  }
}

///|
/// The harness SDL, recovered from a recorded "build" case (the suite
/// records it as one of the build inputs).
fn oracle_graphql_corpus_schema() -> String {
  "\"" + oracle_harness_sdl_escaped + "\""
}

///|
let oracle_harness_sdl_escaped : String = {
  let doc = @json.parse(oracle_graphql_fixture) catch { _ => Json::null() }
  let mut found = ""
  if doc is Object(top) && top.get("cases") is Some(Array(cases)) {
    for c in cases {
      if c is Object(m) &&
        m.get("op") is Some(String("build")) &&
        m.get("in") is Some(String(s)) &&
        s.contains("type QueryRoot") &&
        s.contains("directive @onField") {
        let quoted = Json::string(s).stringify()
        found = quoted.unsafe_substring(start=1, end=quoted.length() - 1)
        break
      }
    }
  }
  found
}

///|
fn oracle_graphql_extra(op : String, input : Json) -> Json raise {
  match op {
    "build" => {
      guard input is String(s) else { fail("bad input") }
      try {
        let schema = @GraphQL.GraphQLSchema::from_sdl(s)
        { "print": Json::string(schema.print_schema()) }
      } catch {
        @GraphQL.GraphQLException(e) => { "error": Json::string(e.message) }
      }
    }
    "validate" => {
      guard input is Object(m) &&
        m.get("doc") is Some(String(doc)) &&
        m.get("hide") is Some(hide) else {
        fail("bad input")
      }
      let document = @GraphQL.parse(doc)
      let errors = @GraphQL.validate(
        oracle_harness(),
        document,
        options=@GraphQL.ValidationOptions::make(hide_suggestions=hide is True),
      )
      Json::array(errors.map(e => e.to_json()))
    }
    "template_join" => {
      guard input is Object(m) &&
        m.get("kind") is Some(String(kind)) &&
        m.get("name") is Some(String(name)) &&
        m.get("template") is Some(t) else {
        fail("bad input")
      }
      let kind : @GraphQL.OperationType = if kind == "mutation" {
        Mutation
      } else {
        Query
      }
      Json::string(oracle_template(t).join(kind, name))
    }
    "template_slices" => {
      guard input is Object(m) &&
        m.get("name") is Some(String(name)) &&
        m.get("template") is Some(t) &&
        m.get("prefixes") is Some(Array(ps)) else {
        fail("bad input")
      }
      let prefixes = ps.map(oracle_str)
      let template = oracle_template(t)
      { "doc": Json::string(template.render_slices(Query, name, prefixes)) } catch {
        Failure(msg) => { "error": Json::string(msg) }
      }
    }
    "template_split" => {
      guard input is Object(m) &&
        m.get("result") is Some(Object(r)) &&
        m.get("prefixes") is Some(Array(ps)) else {
        fail("bad input")
      }
      let prefixes = ps.map(oracle_str)
      let errors = match r.get("errors") {
        Some(Array(es)) => es.filter_map(@GraphQL.GraphQLError::from_json)
        _ => []
      }
      let result = @GraphQL.ExecutionResult::make(data?=r.get("data"), errors~)
      match oracle_split_template().split_result(result, prefixes) {
        None => Json::null()
        Some(slices) =>
          Json::array(
            slices.map(s => {
              "data": s.data.unwrap_or(Json::null()),
              "errors": Json::array(s.errors.map(e => e.to_json())),
            }),
          )
      }
    }
    "close_code" => {
      guard input is Number(code, ..) else { fail("bad input") }
      Json::boolean(@GraphQL.is_fatal_close_code(code.to_int()))
    }
    "retryable" => {
      guard input is Object(m) && m.get("reason") is Some(String(reason)) else {
        fail("bad input")
      }
      let int = (k : String) => {
        match m.get(k) {
          Some(Number(n, ..)) => Some(n.to_int())
          _ => None
        }
      }
      let r : @GraphQL.GraphQLClientErrorReason = if reason == "TransportError" {
        TransportError(
          @GraphQL.TransportError::make(
            "d",
            status?=int("status"),
            close_code?=int("closeCode"),
            fatal=m.get("fatal") is Some(True),
            retry_after?=int("retryAfter").map(ms => {
              @Concurrent.Duration::millis(ms.to_int64())
            }),
          ),
        )
      } else {
        let headers = match m.get("retryAfter") {
          Some(String(s)) => [("retry-after", s)]
          _ => []
        }
        ResponseError(
          @GraphQL.ResponseError::of_result({
            ..@GraphQL.ExecutionResult::make(errors=[
              @GraphQL.GraphQLError::make("a"),
              @GraphQL.GraphQLError::make("b"),
            ]),
            status: int("status"),
            headers,
          }),
        )
      }
      Json::boolean(r.is_retryable())
    }
    // Async ops are compared by the async test below.
    "execute" | "introspect" | "decode_result" => Json::null()
    _ => fail("unknown op " + op)
  }
}

///|
fn oracle_str(j : Json) -> String {
  if j is String(s) {
    s
  } else {
    ""
  }
}

///|
/// A DocumentTemplate from Effect's JSON form.
fn oracle_template(json : Json) -> @GraphQL.DocumentTemplate {
  let strings = (j : Json?) => {
    match j {
      Some(Array(a)) => a.map(oracle_str)
      _ => []
    }
  }
  let objects = (k : String) => {
    match json {
      Object(m) =>
        match m.get(k) {
          Some(Array(a)) =>
            a.filter_map(o => if o is Object(m) { Some(m) } else { None })
          _ => []
        }
      _ => []
    }
  }
  let str = (o : Map[String, Json], k : String) => {
    o.get(k).bind(j => if j is String(s) { Some(s) } else { None })
  }
  {
    variables: objects("variables").map(o => {
      name: str(o, "name").unwrap_or(""),
      body: str(o, "body").unwrap_or(""),
    }),
    directives: match json {
      Object(m) if m.get("directives") is Some(d) => Some(strings(Some(d)))
      _ => None
    },
    selections: objects("selections").map(o => {
      alias_: str(o, "alias"),
      name: str(o, "name"),
      body: strings(o.get("body")),
    }),
    fragments: objects("fragments").map(o => {
      name: str(o, "name").unwrap_or(""),
      body: strings(o.get("body")),
    }),
  }
}

///|
/// The template the suite splits results with (TEMPLATES[2]).
fn oracle_split_template() -> @GraphQL.DocumentTemplate {
  {
    variables: [],
    directives: None,
    selections: [
      { alias_: Some("a"), name: Some("user"), body: [], },
      { alias_: None, name: Some("posts"), body: [], },
    ],
    fragments: [],
  }
}

///|
/// Effect's codec of `query Op { a }` decoding `{ a: String }`, run through
/// a client whose transport answers `result`.
async fn oracle_decode_result(
  result : Map[String, Json],
  partial : Bool,
) -> Json {
  let headers = match result.get("headers") {
    Some(Object(h)) => h.iter().map(kv => (kv.0, oracle_str(kv.1))).collect()
    _ => []
  }
  let body : Map[String, Json] = Map([])
  if result.get("data") is Some(d) {
    body["data"] = d
  }
  if result.get("errors") is Some(e) {
    body["errors"] = e
  }
  let status = match result.get("status") {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
  let protocol = @GraphQL.GraphQLProtocol::make(
    execute=_ => Success({ body: Json::object(body), status, headers, }),
    subscribe=_ => @Stream.Stream::empty(),
  )
  let op : @GraphQL.Operation[Unit, String] = @GraphQL.Operation::query(
    "Op",
    Source("query Op { a }"),
    variables=@GraphQL.no_variables(),
    result=@Schema.Schema::struct1(
      @Schema.Field::required("a", @Schema.Schema::string()),
      build=a => a,
      deconstruct=a => a,
    ),
  )
  let client = @GraphQL.GraphQLClient::make(protocol)
  let failure = (e : @GraphQL.GraphQLClientError) => {
    let message = e.message()
    // Schema decoding messages are Schema-specific: compare the tag only.
    let schema_decode = e.reason() is DecodeError(d) &&
      d != "data is null or missing without errors"
    (
      {
        "tag": Json::string(e.reason().tag()),
        "message": if schema_decode {
          Json::null()
        } else {
          Json::string(message)
        },
        "status": match e.status() {
          Some(s) => Json::number(s.to_double())
          None => Json::null()
        },
        "retryable": Json::boolean(e.is_retryable()),
      } : Json)
  }
  if partial {
    match client.execute_partial(op, ()) {
      Success(p) =>
        {
          "ok": {
            "data": { "a": Json::string(p.data) },
            "errors": Json::array(p.errors.map(e => e.to_json())),
          },
        }
      Failure(e) => failure(e)
      _ => { "defect": true }
    }
  } else {
    match client.execute(op, ()) {
      Success(a) => { "ok": { "a": Json::string(a) } }
      Failure(e) => failure(e)
      _ => { "defect": true }
    }
  }
}

///|
let oracle_exec_schema : Ref[@GraphQL.GraphQLSchema?] = { val: None, }

///|
fn oracle_exec_sdl() -> String {
  let doc = @json.parse(oracle_graphql_fixture) catch { _ => Json::null() }
  if doc is Object(top) && top.get("cases") is Some(Array(cases)) {
    for c in cases {
      if c is Object(m) &&
        m.get("op") is Some(String("build")) &&
        m.get("in") is Some(String(s)) &&
        s.contains("union SearchResult") {
        return s
      }
    }
  }
  ""
}

///|
fn oracle_exec() -> @GraphQL.GraphQLSchema raise {
  match oracle_exec_schema.val {
    Some(s) => s
    None => {
      let resolvers = @GraphQL.Resolvers::new().field("Query", "echo", p => {
        Json::object(p.args)
      })
      let s = @GraphQL.GraphQLSchema::from_sdl(oracle_exec_sdl(), resolvers~)
      oracle_exec_schema.val = Some(s)
      s
    }
  }
}

///|
/// parse + validate + execute, as graphql-js \`graphql()\`.
async fn oracle_graphql_request(
  schema : @GraphQL.GraphQLSchema,
  query : String,
  root : Json,
  variables : Map[String, Json],
  operation_name : String?,
) -> Json {
  let document = @GraphQL.parse(query) catch {
    @GraphQL.GraphQLException(e) => return { "errors": [e.to_json()] }
  }
  let errors = @GraphQL.validate(schema, document)
  if errors.length() > 0 {
    return { "errors": Json::array(errors.map(e => e.to_json())) }
  }
  @GraphQL.execute(
    schema,
    document,
    root_value=root,
    variables~,
    operation_name?,
  ).to_json()
}

///|
async test "oracle: GraphQL execution and introspection against graphql-js 16" {
  let doc = @json.parse(oracle_graphql_fixture)
  guard doc is Object(top) && top.get("cases") is Some(Array(cases)) else {
    fail("malformed fixture")
  }
  let failures = []
  let mut total = 0
  for c in cases {
    guard c is Object(m) && m.get("op") is Some(String(op)) else { continue }
    guard m.get("in") is Some(input) && m.get("out") is Some(expected) else {
      continue
    }
    let actual = match (op, input) {
      ("introspect", Object(i)) => {
        guard i.get("sdl") is Some(String(sdl)) &&
          i.get("query") is Some(String(q)) else {
          fail("bad input")
        }
        let schema = @GraphQL.GraphQLSchema::from_sdl(sdl)
        oracle_graphql_request(schema, q, Json::null(), Map([]), None)
      }
      ("execute", Object(i)) => {
        guard i.get("query") is Some(String(q)) else { fail("bad input") }
        let variables = match i.get("variables") {
          Some(Object(v)) => v
          _ => Map([])
        }
        let operation_name = match i.get("operationName") {
          Some(String(n)) => Some(n)
          _ => None
        }
        oracle_graphql_request(
          oracle_exec(),
          q,
          i.get("root").unwrap_or(Json::null()),
          variables,
          operation_name,
        )
      }
      ("decode_result", Object(i)) => {
        guard i.get("result") is Some(Object(r)) else { fail("bad input") }
        let actual = oracle_decode_result(r, i.get("partial") is Some(True))
        // Schema-specific decode messages are not compared.
        match (actual, expected) {
          (Object(a), Object(e)) if a.get("message") is Some(Null) => {
            let e2 = Map::from_iter(e.iter())
            e2["message"] = Json::null()
            if Json::object(e2) == Json::object(a) {
              total += 1
              continue
            }
          }
          _ => ()
        }
        actual
      }
      _ => continue
    }
    total += 1
    if actual != expected {
      failures.push(
        "\{op}: in=\{input.stringify()}\n  graphql-js=\{expected.stringify()}\n  ours=\{actual.stringify()}",
      )
    }
  }
  if failures.length() > 0 {
    fail(
      "\{failures.length()} of \{total} differ:\n" +
      failures.iter().take(10).collect().join("\n"),
    )
  }
  assert_true(total > 50)
}
