// Native live interop with Effect itself: an Effect HttpApi server (HttpApi,
// HttpApiGroup, HttpApiEndpoint, HttpApiBuilder.layer on NodeHttpServer) runs
// in Node (the sibling mbt-effect checkout, or EFFECT_DIR pointing at its
// node_modules/effect) and our HttpApiClient calls it over a real socket on
// 127.0.0.1 with an ephemeral port. The same API is declared on both sides;
// Effect's OpenAPI document must equal OpenApi::from_api_json of ours. Every
// wait is bounded. When node or Effect is not available the test prints a
// note and passes without running.

///|
let interop_effect_server_js : String =
  #|import { Effect, Layer, Schema } from "effect"
  #|import { HttpRouter, HttpServer, HttpServerResponse } from "effect/http"
  #|import { HttpApi, HttpApiBuilder, HttpApiEndpoint, HttpApiError, HttpApiGroup, HttpApiSchema } from "effect/http-api"
  #|import * as NodeHttpServer from "@effect/platform-node/NodeHttpServer"
  #|import { createServer } from "node:http"
  #|const out = (v) => process.stdout.write(JSON.stringify(v) + "\n")
  #|setTimeout(() => { out({ timeout: true }); process.exit(3) }, 30000).unref()
  #|const User = Schema.Struct({ id: Schema.Int, name: Schema.String, tenant: Schema.String, q: Schema.String, page: Schema.optional(Schema.String) }).annotate({ identifier: "User" })
  #|const NewUser = Schema.Struct({ name: Schema.String, nickname: Schema.optional(Schema.String) }).annotate({ identifier: "NewUser" })
  #|const Created = Schema.Struct({ id: Schema.Int, name: Schema.String, nickname: Schema.optional(Schema.String) }).annotate({ identifier: "Created" })
  #|const UserNotFound = Schema.Struct({ _tag: Schema.tag("UserNotFound"), id: Schema.Int }).annotate({ identifier: "UserNotFound" }).pipe(HttpApiSchema.status(404))
  #|const Api = HttpApi.make("interop").add(
  #|  HttpApiGroup.make("users")
  #|    .add(HttpApiEndpoint.get("getUser", "/users/:id", {
  #|      params: { id: Schema.Int },
  #|      query: { q: Schema.String, page: Schema.optional(Schema.String) },
  #|      headers: { "x-tenant": Schema.String },
  #|      success: User,
  #|      error: [UserNotFound, HttpApiError.Unauthorized]
  #|    }))
  #|    .add(HttpApiEndpoint.post("createUser", "/users", {
  #|      payload: NewUser,
  #|      success: Created.pipe(HttpApiSchema.status(201))
  #|    }))
  #|)
  #|const UsersLive = HttpApiBuilder.group(Api, "users", (h) => h
  #|  .handle("getUser", ({ params, query, headers }) => {
  #|    if (params.id === 404) return Effect.fail({ _tag: "UserNotFound", id: params.id })
  #|    if (headers["x-tenant"] === "nobody") return Effect.fail(new HttpApiError.Unauthorized())
  #|    return Effect.succeed({ id: params.id, name: "user" + params.id, tenant: headers["x-tenant"], q: query.q, page: query.page })
  #|  })
  #|  .handle("createUser", ({ payload }) => Effect.succeed({ id: 7, name: payload.name, nickname: payload.nickname })))
  #|const ApiLive = HttpApiBuilder.layer(Api, { openapiPath: "/openapi.json" }).pipe(Layer.provide(UsersLive))
  #|// Not part of the API: lets the test stop node once it is done.
  #|const ExitLive = HttpRouter.add("POST", "/__exit", Effect.sync(() => {
  #|  setTimeout(() => process.exit(0), 20)
  #|  return HttpServerResponse.empty({ status: 204 })
  #|}))
  #|const Main = Layer.effectDiscard(Effect.gen(function*() {
  #|  const server = yield* HttpServer.HttpServer
  #|  out({ port: server.address.port })
  #|}))
  #|const program = HttpRouter.serve(Layer.merge(ApiLive, ExitLive), { disableListenLog: true, disableLogger: true }).pipe(
  #|  Layer.merge(Main),
  #|  Layer.provide(NodeHttpServer.layer(createServer, { port: 0, host: "127.0.0.1" }))
  #|)
  #|Layer.launch(program).pipe(Effect.runFork)

///|
#derive(Eq, @debug.Debug)
struct InteropUserQuery {
  q : String
  page : String?
}

///|
#derive(Eq, @debug.Debug)
struct InteropUser {
  id : Int32
  name : String
  tenant : String
  q : String
  page : String?
}

///|
#derive(Eq, @debug.Debug)
struct InteropNewUser {
  name : String
  nickname : String?
}

///|
#derive(Eq, @debug.Debug)
struct InteropCreated {
  id : Int32
  name : String
  nickname : String?
}

///|
/// The error channel of `getUser`: Effect's `UserNotFound` (404) or the
/// built-in `HttpApiError.Unauthorized` (401).
#derive(Eq, @debug.Debug)
enum InteropUserError {
  UserMissing(Int32)
  Denied
}

///|
fn interop_user_schema() -> @Schema.Schema[InteropUser] {
  @Schema.Schema::struct5(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("tenant", @Schema.Schema::string()),
    @Schema.Field::required("q", @Schema.Schema::string()),
    @Schema.Field::optional_or_null("page", @Schema.Schema::string()),
    build=(id, name, tenant, q, page) => { id, name, tenant, q, page, },
    deconstruct=u => (u.id, u.name, u.tenant, u.q, u.page),
  ).annotate(identifier="User")
}

///|
fn interop_new_user_schema() -> @Schema.Schema[InteropNewUser] {
  @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::optional_or_null("nickname", @Schema.Schema::string()),
    build=(name, nickname) => { name, nickname, },
    deconstruct=u => (u.name, u.nickname),
  ).annotate(identifier="NewUser")
}

///|
fn interop_created_schema() -> @Schema.Schema[InteropCreated] {
  @Schema.Schema::struct3(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::optional_or_null("nickname", @Schema.Schema::string()),
    build=(id, name, nickname) => { id, name, nickname, },
    deconstruct=c => (c.id, c.name, c.nickname),
  ).annotate(identifier="Created")
}

///|
fn interop_not_found_schema() -> @Schema.Schema[InteropUserError] {
  @Schema.Schema::struct2(
    @Schema.Field::tag("_tag", "UserNotFound"),
    @Schema.Field::required("id", @Schema.Schema::int()),
    build=(_, id) => UserMissing(id),
    deconstruct=e => {
      match e {
        UserMissing(id) => ((), id)
        Denied => ((), 0)
      }
    },
  ).annotate(identifier="UserNotFound")
}

///|
fn interop_unauthorized_schema() -> @Schema.Schema[InteropUserError] {
  @HttpApi.HttpApiError::unauthorized_schema().transform(decode=_ => Denied, encode=_ => {
    @HttpApi.HttpApiError::unauthorized()
  })
}

///|
/// `GET /users/:id` with an Int path param, a query, a header, a typed 404
/// error and the built-in 401 error (the Effect `getUser` endpoint).
fn interop_get_user_endpoint() -> @HttpApi.HttpApiEndpoint[
  Int32,
  InteropUserQuery,
  String,
  Unit,
  InteropUser,
  InteropUserError,
] {
  @HttpApi.HttpApiEndpoint::get("getUser", "/users/:id")
  .set_path(
    @Schema.Schema::struct1(
      @Schema.Field::required("id", @Schema.Schema::int()),
      build=id => id,
      deconstruct=id => id,
    ),
  )
  .set_url_params(
    @Schema.Schema::struct2(
      @Schema.Field::required("q", @Schema.Schema::string()),
      @Schema.Field::optional_or_null("page", @Schema.Schema::string()),
      build=(q, page) => { q, page, },
      deconstruct=q => (q.q, q.page),
    ),
  )
  .set_headers(
    @Schema.Schema::struct1(
      @Schema.Field::required("x-tenant", @Schema.Schema::string()),
      build=t => t,
      deconstruct=t => t,
    ),
  )
  .add_success(interop_user_schema())
  .add_error(interop_not_found_schema(), status=404)
  .add_error_for_status(interop_unauthorized_schema(), status=401)
}

///|
/// `POST /users` with a JSON payload and a 201 success, both with an
/// optional field (the Effect `createUser` endpoint).
fn interop_create_user_endpoint() -> @HttpApi.HttpApiEndpoint[
  Unit,
  Unit,
  Unit,
  InteropNewUser,
  InteropCreated,
  @HttpApi.HttpApiError,
] {
  @HttpApi.HttpApiEndpoint::post("createUser", "/users")
  .set_payload(interop_new_user_schema())
  .add_success(interop_created_schema(), status=201)
}

///|
/// Re-key every object in sorted key order so that two documents compare
/// equal regardless of the order their keys were written in.
fn interop_canon(j : Json) -> Json {
  match j {
    Object(m) => {
      let keys = m.keys().collect()
      keys.sort()
      let out : Map[String, Json] = Map([])
      for k in keys {
        out[k] = interop_canon(m.get(k).unwrap_or(Json::null()))
      }
      Json::object(out)
    }
    Array(xs) => Json::array(xs.map(interop_canon))
    other => other
  }
}

///|
/// The one language-forced difference: our `Int` is 32-bit, so its JSON
/// Schema documents int32 bounds where Effect documents safe-integer bounds.
fn interop_widen_int_bounds(j : Json) -> Json {
  match j {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        out[k] = match (k, v) {
          ("minimum", Number(n, ..)) if n == -2147483648.0 =>
            Json::number(-9007199254740991.0)
          ("maximum", Number(n, ..)) if n == 2147483647.0 =>
            Json::number(9007199254740991.0)
          _ => interop_widen_int_bounds(v)
        }
      }
      Json::object(out)
    }
    Array(xs) => Json::array(xs.map(interop_widen_int_bounds))
    other => other
  }
}

///|
async fn interop_raw(
  http : @Http.HttpClient,
  req : @Http.HttpClientRequest,
) -> (Int32, String) {
  guard http.execute(req) is Success(resp) else {
    fail("request to the Effect server failed")
  }
  guard resp.text() is Success(body) else { fail("unreadable body") }
  (resp.status, body)
}

///|
async test "live interop: our HttpApiClient -> Effect HttpApi server (node)" {
  @async.with_task_group(g => {
    let lines = interop_spawn_node(g, interop_effect_server_js)
    guard interop_next_json(lines) is Some(first) else {
      fail("node produced no output")
    }
    if interop_skip_reason(first) is Some(why) {
      println("skipped live HttpApi interop with Effect: \{why}")
      return
    }
    guard first is Object({ "port": Number(port, ..), .. }) else {
      fail("unexpected first line \{first.stringify()}")
    }
    let base_url = "http://127.0.0.1:\{port.to_int()}"
    let get_user = interop_get_user_endpoint()
    let create_user = interop_create_user_endpoint()
    let api = @HttpApi.HttpApi::make("interop").add(
      @HttpApi.HttpApiGroup::make("users").add(get_user).add(create_user),
    )
    let http = @Http.HttpClient::live()
    let client = @HttpApi.HttpApiClient::make(api, http, base_url~)

    // GET: Int path param, query (with an absent optional), header; Effect
    // encodes the absent optional success field as null.
    let got = client.call(
      get_user,
      path=42,
      url_params={ q: "hi there & more", page: None, },
      headers="acme",
      payload=(),
    )
    guard got is Success(user) else {
      fail("getUser failed: \{@debug.to_string(got)}")
    }
    assert_eq(user, {
      id: 42,
      name: "user42",
      tenant: "acme",
      q: "hi there & more",
      page: None,
    })
    let paged = client.call(
      get_user,
      path=-3,
      url_params={ q: "", page: Some("2"), },
      headers="t",
      payload=(),
    )
    guard paged is Success(user) else {
      fail("getUser (paged) failed: \{@debug.to_string(paged)}")
    }
    assert_eq(user, {
      id: -3,
      name: "user-3",
      tenant: "t",
      q: "",
      page: Some("2"),
    })

    // Typed custom error with a status (Schema struct + HttpApiSchema.status(404))
    let missing = client.call(
      get_user,
      path=404,
      url_params={ q: "x", page: None, },
      headers="acme",
      payload=(),
    )
    guard missing is Failure(ApiError(status=404, error=UserMissing(404))) else {
      fail("expected UserNotFound: \{@debug.to_string(missing)}")
    }

    // Declared built-in error: 401 with {"_tag":"Unauthorized"}
    let denied = client.call(
      get_user,
      path=1,
      url_params={ q: "x", page: None, },
      headers="nobody",
      payload=(),
    )
    guard denied is Failure(ApiError(status=401, error=Denied)) else {
      fail("expected Unauthorized: \{@debug.to_string(denied)}")
    }

    // POST JSON payload, 201 success with an optional field both ways
    let created = client.call(create_user, path=(), url_params=(), headers=(), payload={
      name: "ann",
      nickname: None,
    })
    guard created is Success(c) else {
      fail("createUser failed: \{@debug.to_string(created)}")
    }
    assert_eq(c, { id: 7, name: "ann", nickname: None, })
    let nicked = client.call(create_user, path=(), url_params=(), headers=(), payload={
      name: "bob",
      nickname: Some("b"),
    })
    guard nicked is Success(c) else {
      fail("createUser (nickname) failed: \{@debug.to_string(nicked)}")
    }
    assert_eq(c, { id: 7, name: "bob", nickname: Some("b"), })

    // Request decode failures are an empty 400, unknown routes an empty 404;
    // our client reports a status the endpoint does not declare as such.
    let bad_path = interop_raw(
      http,
      @Http.HttpClientRequest::get("\{base_url}/users/abc?q=x").set_header(
        "x-tenant", "acme",
      ),
    )
    assert_eq(bad_path, (400, ""))
    let bad_body = @Http.HttpClientRequest::post("\{base_url}/users").body_json({
        "name": 1,
      },
    )
    guard http.execute(bad_body) is Success(resp) else {
      fail("request to the Effect server failed")
    }
    assert_eq(resp.status, 400)
    let decoded = @HttpApi.HttpApiClient::decode_response(create_user, resp)
    guard decoded is Failure(UnexpectedStatus(status=400, body="")) else {
      fail("expected an empty 400: \{@debug.to_string(decoded)}")
    }
    assert_eq(
      interop_raw(http, @Http.HttpClientRequest::get("\{base_url}/nope")),
      (404, ""),
    )

    // Effect's OpenAPI document equals ours for the same API definition.
    let (status, doc) = interop_raw(
      http,
      @Http.HttpClientRequest::get("\{base_url}/openapi.json"),
    )
    assert_eq(status, 200)
    let effect_doc = interop_canon(@json.parse(doc))
    let ours = interop_canon(
      interop_widen_int_bounds(@HttpApi.OpenApi::from_api_json(api)),
    )
    if ours != effect_doc {
      fail(
        "OpenAPI differs\neffect=\{effect_doc.stringify()}\nours=\{ours.stringify()}",
      )
    }
    ignore(http.execute(@Http.HttpClientRequest::post("\{base_url}/__exit")))
  })
}
