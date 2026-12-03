///|
fn limited(limits : @GraphQL.QueryLimits) -> @GraphQL.RequestOptions {
  @GraphQL.RequestOptions::make(limits~)
}

///|
async fn messages(
  schema : @GraphQL.GraphQLSchema,
  source : String,
  options : @GraphQL.RequestOptions,
) -> Array[String] {
  @GraphQL.graphql(schema, source, options~).errors.map(e => e.message)
}

///|
test "QueryLimits defaults are safe" {
  let d = @GraphQL.QueryLimits::default()
  assert_eq(d.max_document_length, Some(100000))
  assert_eq(d.max_tokens, Some(10000))
  assert_eq(d.max_depth, Some(15))
  assert_eq(d.max_complexity, Some(1000))
  assert_eq(d.max_aliases, Some(100))
  assert_true(d.introspection)
  let u = @GraphQL.QueryLimits::unlimited()
  assert_eq(u.max_depth, None)
}

///|
async test "limits: depth, complexity with list multipliers, aliases" {
  let schema = fixture().schema
  let doc = @GraphQL.parse(
    "{ items(first: 50) { nodes { id } pageInfo { hasNextPage } } hello }",
  )
  let op = doc.operations()[0]
  // items: 1 + 50 * (nodes: 1 + id 1, pageInfo: 1 + 1) = 201; hello: 1.
  assert_eq(schema.complexity(doc, op), (3, 202))
  let with_vars = @GraphQL.parse(
    "query Q($n: Int) { items(first: $n) { nodes { id } } }",
  )
  assert_eq(
    schema.complexity(with_vars, with_vars.operations()[0], variables={
      "n": 10,
    }),
    (3, 21),
  )
  assert_eq(
    messages(
      schema,
      "{ items(first: 500) { nodes { id } } }",
      limited(@GraphQL.QueryLimits::make(max_complexity=Some(100))),
    ),
    [
      "The operation has complexity 1001, which exceeds the maximum complexity of 100.",
    ],
  )
  assert_eq(
    messages(
      schema,
      "query Deep { nested { nested { nested { leaf } } } }",
      limited(@GraphQL.QueryLimits::make(max_depth=Some(2))),
    ),
    ["Operation \"Deep\" has depth 4, which exceeds the maximum depth of 2."],
  )
  // Fragments count where they are spread.
  assert_eq(
    messages(
      schema,
      "{ nested { ...F } } fragment F on Nested { nested { nested { leaf } } }",
      limited(@GraphQL.QueryLimits::make(max_depth=Some(3))),
    ),
    ["The operation has depth 4, which exceeds the maximum depth of 3."],
  )
  assert_eq(
    messages(
      schema,
      "{ a: hello b: hello c: hello }",
      limited(@GraphQL.QueryLimits::make(max_aliases=Some(2))),
    ),
    ["The operation has 3 aliases, which exceeds the maximum of 2."],
  )
  // Within limits the request runs.
  let ok = @GraphQL.graphql(
    schema,
    "{ a: hello b: hello }",
    options=limited(@GraphQL.QueryLimits::make(max_aliases=Some(2))),
  )
  assert_eq(
    ok.to_json().stringify(),
    "{\"data\":{\"a\":\"Hello, world!\",\"b\":\"Hello, world!\"}}",
  )
}

///|
async test "limits: introspection, tokens and document length" {
  let schema = fixture().schema
  let no_intro = limited(@GraphQL.QueryLimits::make(introspection=false))
  assert_eq(messages(schema, "{ __schema { queryType { name } } }", no_intro), [
    "GraphQL introspection is not allowed, but the query contained __schema.",
  ])
  assert_eq(messages(schema, "{ __typename }", no_intro), [])
  assert_eq(
    messages(
      schema,
      "{ hello hello hello }",
      limited(@GraphQL.QueryLimits::make(max_tokens=Some(4))),
    ),
    [ // graphql-js wording, typo included.
      "Syntax Error: Document contains more that 4 tokens. Parsing aborted.",
    ],
  )
  let long = "{ hello }" + " ".repeat(200)
  let errs = messages(
    schema,
    long,
    limited(@GraphQL.QueryLimits::make(max_document_length=Some(100))),
  )
  assert_eq(errs.length(), 1)
  // Recursive fragments are validation errors, never unbounded work.
  assert_eq(
    messages(
      schema,
      "{ nested { ...A } } fragment A on Nested { nested { ...A } }",
      @GraphQL.RequestOptions::make(),
    ),
    ["Cannot spread fragment \"A\" within itself."],
  )
}

///|
async test "mask_errors hides resolver error messages" {
  let schema = fixture().schema
  let masked = @GraphQL.graphql(
    schema,
    "{ boom }",
    options=@GraphQL.RequestOptions::make(mask_errors=true),
  )
  assert_eq(masked.errors[0].message, "Unexpected error.")
  let open = @GraphQL.graphql(schema, "{ boom }")
  assert_eq(open.errors[0].message, "secret database password")
  // GraphQLException messages are never masked.
  let resolvers = @GraphQL.Resolvers::new().field("Query", "x", _ => {
    raise @GraphQL.GraphQLException(@GraphQL.GraphQLError::make("public"))
  })
  let s2 = @GraphQL.GraphQLSchema::from_sdl(
    "type Query { x: String }",
    resolvers~,
  )
  let r = @GraphQL.graphql(
    s2,
    "{ x }",
    options=@GraphQL.RequestOptions::make(mask_errors=true),
  )
  assert_eq(r.errors[0].message, "public")
}
