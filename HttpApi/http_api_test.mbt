///|
fn[A, E] expect_success(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn[A, E] expect_failure(out : @Concurrent.Outcome[A, E]) -> E raise {
  match out {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure outcome")
  }
}

///|
#derive(Eq, @debug.Debug)
struct User {
  id : Int32
  name : String
  email : String
}

///|
#derive(Eq, @debug.Debug)
struct CreateUserPayload {
  name : String
  email : String
}

///|
#derive(Eq, @debug.Debug)
struct ListUsersQuery {
  limit : Int32?
  search : String?
}

///|
#derive(Eq, @debug.Debug)
struct RequestMetaHeaders {
  x_request_id : String
}

///|
#derive(Eq, @debug.Debug)
struct Principal {
  subject : String
  role : String
}

///|
#derive(Eq, @debug.Debug)
enum UserApiError {
  UserNotFound(Int32)
  EmailConflict(String)
  UnauthorizedAccess(String)
}

///|
fn user_schema() -> @Schema.Schema[User] {
  @Schema.Schema::struct3(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("email", @Schema.Schema::string()),
    build=(id, name, email) => { id, name, email, },
    deconstruct=u => (u.id, u.name, u.email),
  ).annotate(identifier="User", description="User account record")
}

///|
fn create_user_schema() -> @Schema.Schema[CreateUserPayload] {
  @Schema.Schema::struct2(
    @Schema.Field::required(
      "name",
      @Schema.Schema::string().check(@Schema.is_non_empty()),
    ),
    @Schema.Field::required(
      "email",
      @Schema.Schema::string().check(@Schema.is_email()),
    ),
    build=(name, email) => { name, email, },
    deconstruct=p => (p.name, p.email),
  ).annotate(identifier="CreateUserPayload", description="New user payload")
}

///|
fn user_id_path_schema() -> @Schema.Schema[Int32] {
  @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::int_from_string()),
    build=id => id,
    deconstruct=id => id,
  )
}

///|
fn list_users_query_schema() -> @Schema.Schema[ListUsersQuery] {
  @Schema.Schema::struct2(
    @Schema.Field::optional("limit", @Schema.Schema::int_from_string()),
    @Schema.Field::optional("search", @Schema.Schema::string()),
    build=(limit, search) => { limit, search, },
    deconstruct=q => (q.limit, q.search),
  )
}

///|
fn request_meta_headers_schema() -> @Schema.Schema[RequestMetaHeaders] {
  @Schema.Schema::struct1(
    @Schema.Field::required(
      "x-request-id",
      @Schema.Schema::string().check(@Schema.is_non_empty()),
    ),
    build=x_request_id => { x_request_id, },
    deconstruct=h => h.x_request_id,
  )
}

///|
fn user_api_error_schema() -> @Schema.Schema[UserApiError] {
  let not_found = @Schema.Schema::tagged_struct(
    "UserNotFound",
    @Schema.Fields::one(@Schema.Field::required("id", @Schema.Schema::int())),
  ).variant(id => UserNotFound(id), e => {
    match e {
      UserNotFound(id) => Some(id)
      _ => None
    }
  })
  let conflict = @Schema.Schema::tagged_struct(
    "EmailConflict",
    @Schema.Fields::one(
      @Schema.Field::required("email", @Schema.Schema::string()),
    ),
  ).variant(email => EmailConflict(email), e => {
    match e {
      EmailConflict(email) => Some(email)
      _ => None
    }
  })
  let unauth = @Schema.Schema::tagged_struct(
    "UnauthorizedAccess",
    @Schema.Fields::one(
      @Schema.Field::required("reason", @Schema.Schema::string()),
    ),
  ).variant(reason => UnauthorizedAccess(reason), e => {
    match e {
      UnauthorizedAccess(reason) => Some(reason)
      _ => None
    }
  })
  @Schema.Schema::tagged_union([
    ("UserNotFound", not_found),
    ("EmailConflict", conflict),
    ("UnauthorizedAccess", unauth),
  ]).annotate(identifier="UserApiError")
}

///|
fn user_api_error_status(err : UserApiError) -> Int32 {
  match err {
    UserNotFound(_) => 404
    EmailConflict(_) => 409
    UnauthorizedAccess(_) => 401
  }
}

///|
test "HttpApiError standard status codes, JSON codec, and ProblemDetails" {
  let cases : Array[(@HttpApi.HttpApiError, Int32, String)] = [
    (@HttpApi.HttpApiError::bad_request(), 400, "BadRequest"),
    (@HttpApi.HttpApiError::unauthorized(), 401, "Unauthorized"),
    (@HttpApi.HttpApiError::forbidden(), 403, "Forbidden"),
    (@HttpApi.HttpApiError::not_found(message="missing"), 404, "NotFound"),
    (@HttpApi.HttpApiError::conflict(message="dup"), 409, "Conflict"),
    (@HttpApi.HttpApiError::unprocessable_entity(), 422, "UnprocessableEntity"),
    (@HttpApi.HttpApiError::too_many_requests(), 429, "TooManyRequests"),
    (@HttpApi.HttpApiError::internal_server_error(), 500, "InternalServerError"),
    (@HttpApi.HttpApiError::service_unavailable(), 503, "ServiceUnavailable"),
  ]
  let schema = @HttpApi.HttpApiError::schema()
  for item in cases {
    let (err, expected_status, expected_tag) = item
    assert_eq(err.status(), expected_status)
    assert_eq(err.tag(), expected_tag)
    // Effect's wire form of a built-in error carries only its tag.
    let encoded = schema.encode(err)
    assert_eq(encoded, { "_tag": Json::string(expected_tag) })
    let decoded = schema.decode(encoded)
    assert_eq(decoded.tag(), err.tag())
    assert_eq(decoded.status(), err.status())
    let resp = err.to_response()
    assert_eq(resp.status, expected_status)
  }

  let decode_err = @HttpApi.HttpApiDecodeError::new(Payload, "invalid email", issues=[
    @Schema.FlatIssue::{
      path: [@Schema.PathSegment::Key("email")],
      message: "expected email",
    },
  ])
  assert_eq(decode_err.status(), 400)
  let decode_schema = @HttpApi.HttpApiDecodeError::schema()
  let roundtrip = decode_schema.decode(decode_schema.encode(decode_err))
  assert_eq(roundtrip, decode_err)

  let pd = @HttpApi.ProblemDetails::from_decode_error(decode_err)
  assert_eq(pd.status, 400)
  assert_eq(pd.title, "Bad Request")
  assert_eq(pd.errors.length(), 1)
  let pd_resp = pd.to_response()
  assert_eq(pd_resp.status, 400)
  assert_eq(pd_resp.body.content_type(), Some("application/problem+json"))
}

///|
test "HttpApiSchema encodings, status, param, and no-content" {
  let json_s = @HttpApi.HttpApiSchema::as_json(user_schema(), status=201)
  assert_eq(json_s.get_status_success(), 201)
  assert_eq(
    json_s.get_response_encoding().content_type(),
    Some("application/json"),
  )

  let text_s = @HttpApi.HttpApiSchema::as_text()
  let encoded_text = match text_s.encode_body("hello") {
    Ok(b) => b
    Err(_) => fail("text encode failed")
  }
  assert_eq(encoded_text.content_type(), Some("text/plain"))
  assert_eq(text_s.decode_body(b"hello"), Ok("hello"))

  let bin_s = @HttpApi.HttpApiSchema::as_bytes()
  assert_eq(bin_s.decode_body(b"\x01\x02\x03"), Ok(b"\x01\x02\x03"))

  let empty_s = @HttpApi.HttpApiSchema::as_empty(status=204)
  assert_true(empty_s.is_no_content())
  assert_eq(empty_s.get_status_success(), 204)

  let no_content_s = @HttpApi.HttpApiSchema::as_no_content(
    @Schema.Schema::string(),
    decode=() => "synthesized",
    status=204,
  )
  assert_eq(no_content_s.decode_body(b""), Ok("synthesized"))

  let form_s = @HttpApi.HttpApiSchema::as_form_url_encoded(
    list_users_query_schema(),
  )
  let form_val : ListUsersQuery = { limit: Some(10), search: Some("alice"), }
  let form_body = match form_s.encode_body(form_val) {
    Ok(b) => b
    Err(_) => fail("form encode failed")
  }
  assert_eq(form_body.content_type(), Some("application/x-www-form-urlencoded"))

  let id_param = @HttpApi.HttpApiSchema::param(
    "id",
    @Schema.Schema::int_from_string(),
    description="Numeric ID",
  )
  assert_eq(id_param.decode("42"), Ok(42))
  assert_eq(id_param.encode(42), Ok("42"))
}

///|
test "HttpApiSecurity bearer, basic, api_key (header/query/cookie) round-trip" {
  let bearer = @HttpApi.HttpApiSecurity::bearer(
    description="JWT bearer",
    bearer_format="JWT",
  )
  let basic = @HttpApi.HttpApiSecurity::basic(description="Basic auth")
  let hdr_key = @HttpApi.HttpApiSecurity::api_key(
    key="X-API-Key",
    location=Header,
  )
  let qry_key = @HttpApi.HttpApiSecurity::api_key(key="api_key", location=Query)
  let cky_key = @HttpApi.HttpApiSecurity::cookie(key="session_id")

  // Bearer encode -> decode
  let req_b = bearer.encode_security(
    @Http.HttpClientRequest::get("http://localhost/secure"),
    @HttpApi.SecurityCredential::token("tok-123"),
  )
  let srv_b = @Http.HttpServerRequest::from_client_request(req_b)
  assert_eq(
    bearer.decode_security(srv_b),
    Some(@HttpApi.SecurityCredential::token("tok-123")),
  )

  // Basic encode -> decode
  let req_basic = basic.encode_security(
    @Http.HttpClientRequest::get("http://localhost/secure"),
    @HttpApi.SecurityCredential::basic("admin", "s3cr3t:pass"),
  )
  let srv_basic = @Http.HttpServerRequest::from_client_request(req_basic)
  assert_eq(
    basic.decode_security(srv_basic),
    Some(@HttpApi.SecurityCredential::basic("admin", "s3cr3t:pass")),
  )

  // Header API key
  let req_h = hdr_key.encode_security(
    @Http.HttpClientRequest::get("http://localhost/secure"),
    @HttpApi.SecurityCredential::token("k-header"),
  )
  let srv_h = @Http.HttpServerRequest::from_client_request(req_h)
  assert_eq(
    hdr_key.decode_security(srv_h),
    Some(@HttpApi.SecurityCredential::token("k-header")),
  )

  // Query API key
  let req_q = qry_key.encode_security(
    @Http.HttpClientRequest::get("http://localhost/secure"),
    @HttpApi.SecurityCredential::token("k-query"),
  )
  let srv_q = @Http.HttpServerRequest::from_client_request(req_q)
  assert_eq(
    qry_key.decode_security(srv_q),
    Some(@HttpApi.SecurityCredential::token("k-query")),
  )

  // Cookie API key
  let req_c = cky_key.encode_security(
    @Http.HttpClientRequest::get("http://localhost/secure"),
    @HttpApi.SecurityCredential::token("sess-999"),
  )
  let srv_c = @Http.HttpServerRequest::from_client_request(req_c)
  assert_eq(
    cky_key.decode_security(srv_c),
    Some(@HttpApi.SecurityCredential::token("sess-999")),
  )

  // Set-Cookie helper
  let cookie_resp = @HttpApi.HttpApiBuilder::security_set_cookie(
    cky_key,
    @Http.HttpServerResponse::empty(status=200),
    @Config.Redacted::make("sess-abc"),
  )
  assert_eq(cookie_resp.cookies.get_value("session_id"), Some("sess-abc"))
}

///|
async test "HttpApi end-to-end typed CRUD, validation 400, typed 404/409, security 401, and middleware" {
  let principal_tag : @Layer.ServiceTag[Principal] = @Layer.ServiceTag::new(
    "test/Principal",
  )
  let bearer_scheme = @HttpApi.HttpApiSecurity::bearer(
    description="Bearer auth token",
    bearer_format="JWT",
  )
  let auth_mw = @HttpApi.HttpApiMiddleware::security_tag(
    "bearerAuth",
    bearer_scheme,
    principal_tag,
    fn(cred, _req) {
      match cred.as_token() {
        Some(tok) if tok.value() == "valid-token" =>
          Success({ subject: "alice", role: "admin", })
        _ =>
          Failure(@HttpApi.HttpApiError::unauthorized(message="invalid token"))
      }
    },
  )
  let header_mw = @HttpApi.HttpApiMiddleware::after("addApiHeader", fn(
    _req,
    resp,
  ) {
    resp.set_header("x-api-version", "1.0")
  })

  // Declarative endpoints
  let list_users = @HttpApi.HttpApiEndpoint::get("listUsers", "/users")
    .set_url_params(list_users_query_schema())
    .add_success(@Schema.Schema::array(user_schema()))
    .annotate(summary="List users", description="Returns filtered users")

  let get_user = @HttpApi.HttpApiEndpoint::get("getUser", "/users/:id")
    .set_path(user_id_path_schema())
    .add_success(user_schema())
    .add_error(
      user_api_error_schema(),
      status=404,
      status_of=user_api_error_status,
      description="User not found",
    )
    .annotate(summary="Get user by ID")

  let create_user = @HttpApi.HttpApiEndpoint::post("createUser", "/users")
    .set_headers(request_meta_headers_schema())
    .set_payload(create_user_schema())
    .add_success(user_schema(), status=201, description="Created user")
    .add_error(
      user_api_error_schema(),
      status=409,
      status_of=user_api_error_status,
      description="Email already exists",
    )
    .middleware(auth_mw)
    .annotate(summary="Create user")

  let update_user = @HttpApi.HttpApiEndpoint::put("updateUser", "/users/:id")
    .set_path(user_id_path_schema())
    .set_payload(create_user_schema())
    .add_success(user_schema())
    .add_error(
      user_api_error_schema(),
      status=404,
      status_of=user_api_error_status,
    )
    .middleware(auth_mw)

  let delete_user = @HttpApi.HttpApiEndpoint::del("deleteUser", "/users/:id")
    .set_path(user_id_path_schema())
    .add_success_schema(@HttpApi.HttpApiSchema::no_content())
    .add_error(
      user_api_error_schema(),
      status=404,
      status_of=user_api_error_status,
    )
    .middleware(auth_mw)

  let ping_text = @HttpApi.HttpApiEndpoint::get("ping", "/ping").add_success_schema(
    @HttpApi.HttpApiSchema::as_text(),
  )

  let users_group = @HttpApi.HttpApiGroup::make("users")
    .add(list_users)
    .add(get_user)
    .add(create_user)
    .add(update_user)
    .add(delete_user)
    .annotate(title="Users", description="User management endpoints")

  let health_group = @HttpApi.HttpApiGroup::make("health", top_level=true).add(
    ping_text,
  )

  let api = @HttpApi.HttpApi::make("UserService")
    .add(users_group)
    .add(health_group)
    .prefix("/api/v1")
    .middleware(header_mw)
    .annotate(
      title="User Service API",
      version="1.2.3",
      description="Declarative CRUD API",
      license={ name: "Apache-2.0", url: Some("https://apache.org/licenses"), },
      servers=[{ url: "https://api.example.com", description: Some("Prod"), }],
    )

  // In-memory store backing handlers
  let store : Array[User] = [
    { id: 1, name: "Alice", email: "alice@example.com", },
    { id: 2, name: "Bob", email: "bob@example.com", },
  ]
  let mut next_id = 3

  // Opt in to structured decode-error bodies (Effect answers an empty 400).
  let builder = @HttpApi.HttpApiBuilder::make(api)
    .with_decode_error_handler(e => e.to_response())
    .group("users", fn(g) {
      g
      .handle(list_users, fn(req) {
        let mut out : Array[User] = []
        for u in store {
          match req.url_params.search {
            Some(term) =>
              if u.name.contains(term) || u.email.contains(term) {
                out.push(u)
              }
            None => out.push(u)
          }
        }
        if req.url_params.limit is Some(lim) && lim >= 0 && lim < out.length() {
          let sliced : Array[User] = []
          for i = 0; i < lim; i = i + 1 {
            sliced.push(out[i])
          }
          out = sliced
        }
        Success(out)
      })
      .handle(get_user, fn(req) {
        for u in store {
          if u.id == req.path {
            return Success(u)
          }
        }
        Failure(UserNotFound(req.path))
      })
      .handle(create_user, fn(req) {
        // Verify security middleware injected Principal into context
        guard req.context.get(principal_tag) is Some(principal) else {
          return Failure(UnauthorizedAccess("missing principal"))
        }
        if principal.role != "admin" {
          return Failure(UnauthorizedAccess("admin required"))
        }
        for u in store {
          if u.email == req.payload.email {
            return Failure(EmailConflict(req.payload.email))
          }
        }
        let created : User = {
          id: next_id,
          name: req.payload.name,
          email: req.payload.email,
        }
        next_id += 1
        store.push(created)
        Success(created)
      })
      .handle(update_user, fn(req) {
        for i = 0; i < store.length(); i = i + 1 {
          if store[i].id == req.path {
            let updated : User = {
              id: req.path,
              name: req.payload.name,
              email: req.payload.email,
            }
            store[i] = updated
            return Success(updated)
          }
        }
        Failure(UserNotFound(req.path))
      })
      .handle(delete_user, fn(req) {
        for i = 0; i < store.length(); i = i + 1 {
          if store[i].id == req.path {
            ignore(store.remove(i))
            return Success(())
          }
        }
        Failure(UserNotFound(req.path))
      })
    })
    .handle(ping_text, fn(_req) { Success("pong") }, group_id="health")
    .with_swagger(path="/swagger", openapi_path="/swagger/openapi.json")
    .with_scalar(
      path="/scalar",
      openapi_path="/scalar/openapi.json",
      config=@HttpApi.ScalarConfig::new(theme=Moon, dark_mode=true),
    )

  let client = @HttpApi.HttpApiTest::make(builder)
  let authed = client.with_bearer_token("valid-token")

  // 1. Plain text endpoint with resolved /api/v1 prefix
  let ping_res = expect_success(client.call_empty(ping_text))
  assert_eq(ping_res, "pong")

  // 2. List with query params
  let filtered = expect_success(
    client.call(
      list_users,
      path=(),
      url_params={ limit: Some(1), search: Some("Alice"), },
      headers=(),
      payload=(),
    ),
  )
  assert_eq(filtered.length(), 1)
  assert_eq(filtered[0].name, "Alice")

  // 3. Get user by path param (found)
  let user1 = expect_success(client.call_with_path(get_user, 1))
  assert_eq(user1.email, "alice@example.com")

  // 4. Get user by path param (typed 404 NotFound)
  let not_found_err = expect_failure(client.call_with_path(get_user, 999))
  assert_eq(not_found_err, ApiError(status=404, error=UserNotFound(999)))

  // 5. Path validation 400 structured decode error (non-integer :id)
  let raw_http = builder.to_router().to_client()
  let bad_path_resp = expect_success(
    raw_http.get("http://localhost:3000/api/v1/users/not-a-number"),
  )
  assert_eq(bad_path_resp.status, 400)
  // Middleware added x-api-version header
  assert_eq(bad_path_resp.headers.get("x-api-version"), Some("1.0"))
  let bad_path_json = expect_success(bad_path_resp.json())
  match @HttpApi.HttpApiDecodeError::from_json(bad_path_json) {
    Some(derr) => {
      assert_eq(derr.location, Path)
      assert_eq(derr.status(), 400)
    }
    None => fail("expected structured HttpApiDecodeError JSON")
  }

  // 6. Security middleware rejects unauthenticated POST with 401
  let unauth_err = expect_failure(
    client.call(
      create_user,
      path=(),
      url_params=(),
      headers={ x_request_id: "req-1", },
      payload={ name: "Charlie", email: "charlie@example.com", },
    ),
  )
  assert_eq(unauth_err.status(), Some(401))

  // 7. Authenticated POST creates user (201)
  let created = expect_success(
    authed.call(
      create_user,
      path=(),
      url_params=(),
      headers={ x_request_id: "req-2", },
      payload={ name: "Charlie", email: "charlie@example.com", },
    ),
  )
  assert_eq(created.id, 3)
  assert_eq(created.name, "Charlie")

  // 8. Authenticated duplicate POST returns typed 409 Conflict
  let dup_err = expect_failure(
    authed.call(
      create_user,
      path=(),
      url_params=(),
      headers={ x_request_id: "req-3", },
      payload={ name: "Charlie 2", email: "charlie@example.com", },
    ),
  )
  assert_eq(
    dup_err,
    ApiError(status=409, error=EmailConflict("charlie@example.com")),
  )

  // 9. Payload validation 400 (invalid email)
  let bad_payload_resp = expect_success(
    raw_http.post(
      "http://localhost:3000/api/v1/users",
      headers=@Http.Headers::from_input([
        ("authorization", "Bearer valid-token"),
        ("x-request-id", "req-4"),
      ]),
      body=@Http.HttpBody::json({ "name": "Dan", "email": "not-an-email" }),
    ),
  )
  assert_eq(bad_payload_resp.status, 400)
  let bad_payload_json = expect_success(bad_payload_resp.json())
  match @HttpApi.HttpApiDecodeError::from_json(bad_payload_json) {
    Some(derr) => {
      assert_eq(derr.location, Payload)
      assert_true(derr.issues.length() >= 1)
    }
    None => fail("expected Payload HttpApiDecodeError JSON")
  }

  // 10. PUT update + DELETE 204 No Content
  let updated = expect_success(
    authed.call(update_user, path=3, url_params=(), headers=(), payload={
      name: "Charles",
      email: "charles@example.com",
    }),
  )
  assert_eq(updated.name, "Charles")

  let deleted = expect_success(authed.call_with_path(delete_user, 3))
  assert_eq(deleted, ())
  let after_del = expect_failure(client.call_with_path(get_user, 3))
  assert_eq(after_del, ApiError(status=404, error=UserNotFound(3)))

  // 11. Swagger UI & Scalar UI & /openapi.json routes
  let swagger_html_resp = expect_success(
    raw_http.get("http://localhost:3000/swagger"),
  )
  assert_eq(swagger_html_resp.status, 200)
  let swagger_html = expect_success(swagger_html_resp.text())
  assert_true(swagger_html.contains("SwaggerUIBundle"))
  assert_true(swagger_html.contains("User Service API"))

  let scalar_html_resp = expect_success(
    raw_http.get("http://localhost:3000/scalar"),
  )
  assert_eq(scalar_html_resp.status, 200)
  let scalar_html = expect_success(scalar_html_resp.text())
  assert_true(scalar_html.contains("Scalar.createApiReference"))
  assert_true(scalar_html.contains("\"theme\":\"moon\""))

  let openapi_resp = expect_success(
    raw_http.get("http://localhost:3000/swagger/openapi.json"),
  )
  assert_eq(openapi_resp.status, 200)
  let openapi_json = expect_success(openapi_resp.json())
  match openapi_json {
    Object(root) => {
      assert_eq(root.get("openapi"), Some(@json.Json::string("3.1.0")))
      match root.get("info") {
        Some(Object(info)) => {
          assert_eq(
            info.get("title"),
            Some(@json.Json::string("User Service API")),
          )
          assert_eq(info.get("version"), Some(@json.Json::string("1.2.3")))
        }
        _ => fail("missing info object")
      }
      match root.get("paths") {
        Some(Object(paths)) => {
          assert_true(paths.contains("/api/v1/users"))
          assert_true(paths.contains("/api/v1/users/{id}"))
          assert_true(paths.contains("/api/v1/ping"))
          match paths.get("/api/v1/users/{id}") {
            Some(Object(item)) => {
              assert_true(item.contains("get"))
              assert_true(item.contains("put"))
              assert_true(item.contains("delete"))
            }
            _ => fail("missing /api/v1/users/{id} path item")
          }
        }
        _ => fail("missing paths object")
      }
      match root.get("components") {
        Some(Object(comp)) => {
          match comp.get("schemas") {
            Some(Object(schemas)) => {
              assert_true(schemas.contains("User"))
              assert_true(schemas.contains("CreateUserPayload"))
              assert_true(schemas.contains("UserApiError"))
            }
            _ => fail("missing components.schemas")
          }
          match comp.get("securitySchemes") {
            Some(Object(sec)) => assert_true(sec.contains("bearer"))
            _ => fail("missing components.securitySchemes")
          }
        }
        _ => fail("missing components")
      }
    }
    _ => fail("expected OpenAPI JSON object")
  }
}

///|
async test "HttpApiMiddleware ProblemDetails layer, Client helpers, and Redaction" {
  let api_key_q = @HttpApi.HttpApiSecurity::api_key(
    key="secret_token",
    location=Query,
  )
  let echo_ep = @HttpApi.HttpApiEndpoint::post("echo", "/echo/:slug")
    .set_path(
      @Schema.Schema::struct1(
        @Schema.Field::required(
          "slug",
          @Schema.Schema::string().check(@Schema.is_min_length(3)),
        ),
        build=s => s,
        deconstruct=s => s,
      ),
    )
    .set_payload(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
    .security(api_key_q)

  let api = @HttpApi.HttpApi::make("EchoApi").add(
    @HttpApi.HttpApiGroup::make("echo").add(echo_ep),
  )

  // Redacted names introspection
  let redacted = api.get_endpoint_redacted_names("echo", "echo")
  assert_eq(redacted.params, ["secret_token"])
  assert_eq(api.get_endpoint_redacted_params("echo", "echo"), ["secret_token"])

  // Build ProblemDetails layer via Layer::build_scoped
  let pd_layer : @Layer.Layer[String] = @HttpApi.HttpApiMiddleware::layer_problem_details()
  let builder = @HttpApi.HttpApiBuilder::make(api).handle(echo_ep, fn(req) {
    Success("\{req.path}:\{req.payload}")
  })
  let combined_layer : @Layer.Layer[String] = builder
    .layer()
    .provide_merge(pd_layer)
  let (outcome, _cleanup) = @Layer.with_layer(combined_layer, fn(ctx) {
    match ctx.get(@Http.HttpRouter::tag()) {
      Some(router) => Success(router)
      None => Failure("missing router")
    }
  })
  let router = expect_success(outcome)
  let raw_client = router.to_client()

  // Trigger Path decode error (slug length < 3) -> ProblemDetails RFC 9457
  let bad_resp = expect_success(
    raw_client.post(
      "http://localhost:3000/echo/ab",
      body=@Http.HttpBody::json(@json.Json::string("hi")),
    ),
  )
  assert_eq(bad_resp.status, 400)
  assert_eq(
    bad_resp.headers.get("content-type"),
    Some("application/problem+json"),
  )

  // HttpApiClient url_builder, endpoint, and group helpers
  let api_client = @HttpApi.HttpApiTest::from_router(api, router)
  let url = api_client.url_builder(echo_ep, path="hello", url_params=())
  assert_eq(url, Ok("http://localhost:3000/echo/hello"))

  let bound_ep = api_client.endpoint(echo_ep, group_id="echo")
  let ok_val = expect_success(
    bound_ep.call(path="hello", url_params=(), headers=(), payload="world"),
  )
  assert_eq(ok_val, "hello:world")

  let bound_group = api_client.group("echo")
  let ok_val2 = expect_success(
    bound_group.call(
      echo_ep,
      path="moon",
      url_params=(),
      headers=(),
      payload="bit",
    ),
  )
  assert_eq(ok_val2, "moon:bit")

  // HttpApiTest::groups helper
  let gb = @HttpApi.HttpApiGroupBuilder::make("echo").handle(echo_ep, fn(req) {
    Success("grp:\{req.path}:\{req.payload}")
  })
  let groups_client = @HttpApi.HttpApiTest::groups(api, [gb])
  let grp_val = expect_success(
    groups_client.call(
      echo_ep,
      path="abc",
      url_params=(),
      headers=(),
      payload="123",
    ),
  )
  assert_eq(grp_val, "grp:abc:123")
}

///|
async test "HttpApiSwagger::layer and HttpApiScalar::layer_cdn compose over HttpRouter" {
  let ep = @HttpApi.HttpApiEndpoint::get("status", "/status").add_success(
    @Schema.Schema::string(),
  )
  let api = @HttpApi.HttpApi::make("DocsApi")
    .add(@HttpApi.HttpApiGroup::make("ops").add(ep))
    .annotate_all(
      @HttpApi.OpenApi::annotations(title="Docs API", version="2.0.0"),
    )

  let api_layer : @Layer.Layer[String] = @HttpApi.HttpApiBuilder::make(api)
    .handle(ep, fn(_req) { Success("ok") })
    .layer()
  let docs_layer : @Layer.Layer[String] = @HttpApi.HttpApiScalar::layer_cdn(
      api,
      path="/reference",
      openapi_path="/spec.json",
      version="1.25.0",
    )
    .provide(@HttpApi.HttpApiSwagger::layer(api, path="/docs"))
    .provide(api_layer)

  let (out, _cause) = @Layer.with_layer(docs_layer, fn(ctx) {
    match ctx.get(@Http.HttpRouter::tag()) {
      Some(r) => Success(r)
      None => Failure("no router")
    }
  })
  let client = expect_success(out).to_client()

  let r_status = expect_success(client.get("http://localhost:3000/status"))
  assert_eq(r_status.status, 200)
  assert_eq(expect_success(r_status.json()), @json.Json::string("ok"))

  let r_docs = expect_success(client.get("http://localhost:3000/docs"))
  assert_eq(r_docs.status, 200)
  assert_true(expect_success(r_docs.text()).contains("Docs API"))

  let r_ref = expect_success(client.get("http://localhost:3000/reference"))
  assert_eq(r_ref.status, 200)
  assert_true(
    expect_success(r_ref.text()).contains("@scalar/api-reference@1.25.0"),
  )

  let r_spec = expect_success(client.get("http://localhost:3000/spec.json"))
  assert_eq(r_spec.status, 200)
  match expect_success(r_spec.json()) {
    Object(obj) =>
      assert_eq(obj.get("openapi"), Some(@json.Json::string("3.1.0")))
    _ => fail("expected OpenAPI spec object")
  }
}

///|
async test "HttpApi binary, form-urlencoded, basic/cookie auth, before middleware, and async handlers" {
  let basic = @HttpApi.HttpApiSecurity::basic()
  let cookie_sec = @HttpApi.HttpApiSecurity::cookie(key="sid")
  let user_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("test/User")

  let multi_auth = @HttpApi.HttpApiMiddleware::security(
    "multiAuth",
    [basic, cookie_sec],
    async fn(cred, _req) {
      @async.pause()
      match cred {
        Basic(c) if c.username == "ops" && c.password.value() == "pw" =>
          Success(@Layer.Context::make(user_tag, "basic:ops"))
        Token(t) if t.value() == "cookie-ok" =>
          Success(@Layer.Context::make(user_tag, "cookie:ok"))
        _ => Failure(@HttpApi.HttpApiError::forbidden(message="denied"))
      }
    },
  )

  let guard_mw = @HttpApi.HttpApiMiddleware::before("blockHeader", fn(
    req,
    ctx,
  ) {
    if req.headers.get("x-block") == Some("yes") {
      Failure(@HttpApi.HttpApiError::too_many_requests().to_response())
    } else {
      Success((req, ctx))
    }
  })

  let upload_ep = @HttpApi.HttpApiEndpoint::post("upload", "/upload")
    .set_payload_schema(@HttpApi.HttpApiSchema::as_bytes())
    .add_success_schema(@HttpApi.HttpApiSchema::as_bytes())
    .middleware(multi_auth)
    .middleware(guard_mw)

  let form_ep = @HttpApi.HttpApiEndpoint::patch("updateForm", "/form")
    .set_payload_schema(
      @HttpApi.HttpApiSchema::as_form_url_encoded(list_users_query_schema()),
    )
    .add_success(@Schema.Schema::string())

  let head_ep = @HttpApi.HttpApiEndpoint::head("checkHead", "/check")
  let opt_ep = @HttpApi.HttpApiEndpoint::options("checkOptions", "/check")

  let api = @HttpApi.HttpApi::make("ExtraApi").add(
    @HttpApi.HttpApiGroup::make("extra")
    .add(upload_ep)
    .add(form_ep)
    .add(head_ep)
    .add(opt_ep),
  )

  let builder = @HttpApi.HttpApiBuilder::make(api)
    .handle(upload_ep, async fn(req) {
      @async.pause()
      let who = req.context.get(user_tag).unwrap_or("anon")
      let prefix = @utf8.encode("\{who}:")
      let combined : Array[Byte] = []
      for b in prefix {
        combined.push(b)
      }
      for b in req.payload {
        combined.push(b)
      }
      Success(Bytes::from_array(combined[:]))
    })
    .handle(form_ep, fn(req) {
      let lim = req.payload.limit.unwrap_or(0)
      let term = req.payload.search.unwrap_or("")
      Success("\{term}:\{lim}")
    })
    .handle(head_ep, fn(_req) { Success(()) })
    .handle(opt_ep, fn(_req) { Success(()) })

  let base_client = @HttpApi.HttpApiTest::make(builder)

  // Basic auth succeeds on binary upload
  let basic_client = base_client.with_basic_auth("ops", "pw")
  let uploaded = expect_success(
    basic_client.call_with_payload(upload_ep, b"DATA"),
  )
  assert_eq(uploaded, b"basic:ops:DATA")

  // Cookie auth succeeds on binary upload
  let cookie_client = base_client.with_api_key(cookie_sec, "cookie-ok")
  let uploaded2 = expect_success(
    cookie_client.call_with_payload(upload_ep, b"BIN"),
  )
  assert_eq(uploaded2, b"cookie:ok:BIN")

  // Wrong password returns 403 Forbidden
  let bad_basic = base_client.with_basic_auth("ops", "wrong")
  let err403 = expect_failure(bad_basic.call_with_payload(upload_ep, b"X"))
  assert_eq(err403.status(), Some(403))

  // Before middleware short-circuits with 429
  let err429 = expect_failure(
    basic_client.call_with_payload(
      upload_ep,
      b"X",
      extra_headers=@Http.Headers::from_input([("x-block", "yes")]),
    ),
  )
  assert_eq(err429.status(), Some(429))

  // Form-urlencoded PATCH round-trip
  let form_out = expect_success(
    base_client.call_with_payload(form_ep, {
      limit: Some(25),
      search: Some("moon"),
    }),
  )
  assert_eq(form_out, "moon:25")

  // HEAD and OPTIONS endpoints
  assert_eq(expect_success(base_client.call_empty(head_ep)), ())
  assert_eq(expect_success(base_client.call_empty(opt_ep)), ())
}

///|
test "HttpApiSchema multipart and streaming descriptors" {
  let mp = @HttpApi.HttpApiSchema::as_multipart(@Schema.Schema::string())
  assert_false(mp.is_stream_schema())
  assert_eq(
    mp.get_payload_encoding().content_type(),
    Some("multipart/form-data"),
  )

  let mps = @HttpApi.HttpApiSchema::as_multipart_stream(
    @Schema.Schema::string(),
  )
  assert_true(mps.is_stream_schema())
  assert_false(mps.is_stream_sse())

  let sse = @HttpApi.HttpApiSchema::as_stream_sse(@Schema.Schema::string())
  assert_true(sse.is_stream_schema())
  assert_true(sse.is_stream_sse())
  assert_false(sse.is_stream_ndjson())

  let bin = @HttpApi.HttpApiSchema::as_stream_uint8_array()
  assert_true(bin.is_stream_schema())
  assert_true(bin.is_stream_uint8_array())

  let nd = @HttpApi.HttpApiSchema::as_stream_ndjson(@Schema.Schema::string())
  assert_true(nd.is_stream_schema())
  assert_true(nd.is_stream_ndjson())
}
