///|
fn oracle_error_json(e : @GraphQL.GraphQLError) -> Json {
  e.to_json()
}

///|
fn oracle_graphql_run(op : String, input : Json) -> Json raise {
  match op {
    "parse" => {
      guard input is String(s) else { fail("bad input") }
      try {
        let doc = @GraphQL.parse(s)
        { "print": Json::string(@GraphQL.print(doc)) }
      } catch {
        @GraphQL.GraphQLException(e) => { "error": oracle_error_json(e) }
      }
    }
    "parse_max_tokens" => {
      guard input is Object(m) &&
        m.get("source") is Some(String(s)) &&
        m.get("max") is Some(Number(max, ..)) else {
        fail("bad input")
      }
      try {
        let doc = @GraphQL.parse(
          s,
          options=@GraphQL.ParseOptions::make(max_tokens=max.to_int()),
        )
        { "print": Json::string(@GraphQL.print(doc)) }
      } catch {
        @GraphQL.GraphQLException(e) => { "error": oracle_error_json(e) }
      }
    }
    _ => oracle_graphql_extra(op, input)
  }
}

///|
test "oracle: GraphQL against graphql-js 16 and Effect" {
  oracle_check(
    "graphql", oracle_graphql_fixture, oracle_graphql_allowlist, oracle_graphql_run,
  )
}
