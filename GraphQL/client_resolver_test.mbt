///|
#derive(Eq, @debug.Debug)
struct User {
  id : String
  name : String
}

///|
fn user_schema() -> @Schema.Schema[User] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::string()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=(id, name) => { id, name, },
    deconstruct=u => (u.id, u.name),
  )
}

///|
fn ids_variables() -> @Schema.Schema[Array[String]] {
  @Schema.Schema::struct1(
    @Schema.Field::required(
      "ids",
      @Schema.Schema::array(@Schema.Schema::string()),
    ),
    build=ids => ids,
    deconstruct=ids => ids,
  )
}

///|
fn users_op() -> @GraphQL.Operation[Array[String], Json] {
  @GraphQL.Operation::query(
    "Users",
    Source("query Users($ids: [ID!]!) { users(ids: $ids) { id name } }"),
    variables=ids_variables(),
    result=@Schema.Schema::json(),
  )
}

///|
fn users_page_op(more : Bool) -> @GraphQL.Operation[Array[String], Json] {
  @GraphQL.Operation::query(
    "UsersPage",
    Source(
      "query UsersPage($ids: [ID!]!) { usersPage(ids: $ids, more: \{more}) { pageInfo { hasNextPage } nodes { id name } } }",
    ),
    variables=ids_variables(),
    result=@Schema.Schema::json(),
  )
}

///|
async fn[K : Eq + Hash, V] request_many(
  resolver : @Resilience.RequestResolver[K, V, @GraphQL.GraphQLClientError],
  keys : ArrayView[K],
) -> Array[@Concurrent.Outcome[V, @GraphQL.GraphQLClientError]] {
  let thunks = keys
    .iter()
    .map(k => async fn() { @GraphQL.resolver_request(k, resolver) })
    .collect()
  @async.all(thunks[:])
}

///|
async test "GraphQLResolver.ordered batches keys into one list query" {
  let f = fixture()
  let resolver = local_client(f).ordered_resolver(
    users_op(),
    variables=keys => keys.to_owned(),
    path=["users"],
    item=user_schema(),
  )
  let results = request_many(resolver, ["1", "missing", "2", "1"])
  assert_eq(f.users_calls.val, 1)
  assert_eq(f.users_batches, [["1", "missing", "2"]])
  assert_eq(results[0], Success(Some({ id: "1", name: "User 1", })))
  assert_eq(results[1], Success(None))
  assert_eq(results[2], Success(Some({ id: "2", name: "User 2", })))
  assert_eq(results[3], Success(Some({ id: "1", name: "User 1", })))
}

///|
async test "GraphQLResolver.findById matches items by key" {
  let f = fixture()
  let resolver = local_client(f).find_by_id_resolver(
    users_page_op(false),
    variables=keys => keys.to_owned(),
    path=["usersPage", "nodes"],
    item=user_schema(),
    key=u => u.id,
  )
  let results = request_many(resolver, ["a", "b", "missing"])
  assert_eq(f.users_calls.val, 1)
  assert_eq(results[0], Success(Some({ id: "a", name: "User a", })))
  assert_eq(results[1], Success(Some({ id: "b", name: "User b", })))
  assert_eq(results[2], Success(None))
  // A truncated page is an error rather than missing results.
  let truncated = local_client(f).find_by_id_resolver(
    users_page_op(true),
    variables=keys => keys.to_owned(),
    path=["usersPage", "nodes"],
    item=user_schema(),
    key=u => u.id,
  )
  match request_many(truncated, ["a"])[0] {
    Failure(e) =>
      assert_true(
        e
        .reason()
        .message()
        .has_prefix("pageInfo.hasNextPage is true next to usersPage.nodes"),
      )
    _ => fail("expected failure")
  }
}

///|
async test "GraphQLResolver.aliased runs variable sets as one aliased document" {
  let f = fixture()
  let seen : Array[String] = []
  let base = @GraphQL.GraphQLProtocol::from_schema(f.schema)
  let protocol = @GraphQL.GraphQLProtocol::make(
    execute=request => {
      seen.push(request.query)
      base.execute(request)
    },
    subscribe=request => base.subscribe(request),
  )
  let template : @GraphQL.DocumentTemplate = {
    variables: [{ name: "name", body: "String", }],
    directives: None,
    selections: [
      { alias_: None, name: Some("hello"), body: ["(name:$", "name", ")"], },
    ],
    fragments: [],
  }
  let op : @GraphQL.Operation[String?, String] = @GraphQL.Operation::query(
    "Hello",
    Template(template),
    variables=hello_op().variables,
    result=hello_op().result,
  )
  let client = @GraphQL.GraphQLClient::make(protocol)
  let resolver = client.aliased_resolver(op)
  let results = request_many(resolver, [Some("a"), Some("b"), Some("a"), None])
  assert_eq(results, [
    Success("Hello, a!"),
    Success("Hello, b!"),
    Success("Hello, a!"),
    Success("Hello, world!"),
  ])
  assert_eq(seen, [
    "query Hello($_0_name:String$_1_name:String$_2_name:String){_0_hello:hello(name:$_0_name)_1_hello:hello(name:$_1_name)_2_hello:hello(name:$_2_name)}",
  ])
  // Operations without a template cannot be aliased.
  let refused = try {
    client.aliased_resolver(hello_op()) |> ignore
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}
