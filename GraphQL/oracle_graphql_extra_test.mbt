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
    // Async ops are compared by the async test below.
    "execute" | "introspect" => Json::null()
    _ => fail("unknown op " + op)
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
