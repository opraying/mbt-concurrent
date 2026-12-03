///|
/// The SDL of the schema shared by the transport, client and resolver tests.
let fixture_sdl : String =
  #|type Query {
  #|  hello(name: String = "world"): String!
  #|  user(id: ID!): User
  #|  users(ids: [ID!]!): [User]!
  #|  usersPage(ids: [ID!]!, more: Boolean = false): UserPage!
  #|  boom: String
  #|  items(first: Int = 2, after: String): ItemConnection
  #|  nested: Nested
  #|  echo(value: String): String
  #|}
  #|type Mutation {
  #|  setGreeting(text: String!): String!
  #|}
  #|type Subscription {
  #|  counter(to: Int!): Int!
  #|  failing: Int!
  #|}
  #|type User {
  #|  id: ID!
  #|  name: String!
  #|}
  #|type UserPage {
  #|  pageInfo: PageInfo!
  #|  nodes: [User]!
  #|}
  #|type ItemConnection {
  #|  pageInfo: PageInfo!
  #|  nodes: [Item!]
  #|}
  #|type PageInfo {
  #|  hasNextPage: Boolean!
  #|  endCursor: String
  #|}
  #|type Item {
  #|  id: ID!
  #|}
  #|type Nested {
  #|  nested: Nested
  #|  leaf: Int
  #|}

///|
/// Counters observed by the tests.
struct Fixture {
  schema : @GraphQL.GraphQLSchema
  users_calls : Ref[Int32]
  greeting : Ref[String]
  /// Variables of every \`users\` call, in order.
  users_batches : Array[Array[String]]
}

///|
fn user_json(id : String) -> Json {
  if id == "missing" {
    Json::null()
  } else {
    { "id": Json::string(id), "name": Json::string("User " + id) }
  }
}

///|
fn fixture() -> Fixture raise {
  let users_calls = Ref(0)
  let greeting = Ref("hi")
  let users_batches = []
  let ids_of = (p : @GraphQL.ResolveParams) => {
    match p.arg("ids") {
      Some(Array(ids)) =>
        ids.map(i => {
          match i {
            String(s) => s
            _ => ""
          }
        })
      _ => []
    }
  }
  let resolvers = @GraphQL.Resolvers::new()
    .field("Query", "hello", p => {
      match p.arg("name") {
        Some(String(n)) => Json::string("Hello, \{n}!")
        _ => Json::string("Hello!")
      }
    })
    .field("Query", "user", p => {
      match p.arg("id") {
        Some(String(id)) => user_json(id)
        _ => Json::null()
      }
    })
    .field("Query", "users", p => {
      users_calls.val += 1
      let ids = ids_of(p)
      users_batches.push(ids)
      Json::array(ids.map(user_json))
    })
    .field("Query", "usersPage", p => {
      users_calls.val += 1
      let ids = ids_of(p)
      users_batches.push(ids)
      let more = p.arg("more") is Some(True)
      {
        "pageInfo": {
          "hasNextPage": Json::boolean(more),
          "endCursor": Json::null(),
        },
        "nodes": Json::array(ids.rev().map(user_json)),
      }
    })
    .field("Query", "boom", _ => raise Failure("secret database password"))
    .field("Query", "items", p => {
      let first = match p.arg("first") {
        Some(Number(n, ..)) => n.to_int()
        _ => 2
      }
      let start = match p.arg("after") {
        Some(String(c)) =>
          match @json.parse(c) {
            Number(n, ..) => n.to_int() + 1
            _ => 0
          }
        _ => 0
      }
      let total = 5
      let nodes = []
      let mut last = start - 1
      for i = start; i < total && i < start + first; i = i + 1 {
        nodes.push(({ "id": Json::string("item\{i}") } : Json))
        last = i
      }
      {
        "pageInfo": {
          "hasNextPage": Json::boolean(last + 1 < total),
          "endCursor": if nodes.length() == 0 {
            Json::null()
          } else {
            Json::string(last.to_string())
          },
        },
        "nodes": Json::array(nodes),
      }
    })
    .field("Query", "nested", _ => { "leaf": 1 })
    .field("Nested", "nested", _ => { "leaf": 1 })
    .field("Mutation", "setGreeting", p => {
      if p.arg("text") is Some(String(t)) {
        greeting.val = t
      }
      Json::string(greeting.val)
    })
    .subscription("Subscription", "counter", p => {
      let to = match p.arg("to") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      @Stream.Stream::from_iter(
        Array::makei(to, i => {
          ({ "counter": Json::number((i + 1).to_double()) } : Json)
        }).iter(),
      )
    })
    .subscription("Subscription", "failing", _ => {
      @Stream.Stream::fail(@GraphQL.GraphQLError::make("stream broke"))
    })
  let schema = @GraphQL.GraphQLSchema::from_sdl(fixture_sdl, resolvers~)
  { schema, users_calls, greeting, users_batches, }
}
