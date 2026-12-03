// Effect 4.2.0 additions: HttpApiClient.securityEncode and
// HttpApiMiddleware.layerClientSecurity.

///|
test "HttpApiClient::security_encode encodes every scheme" {
  let request = @Http.HttpClientRequest::get("http://api.test/items")
  let bearer = @HttpApi.HttpApiClient::security_encode(
    request,
    @HttpApi.HttpApiSecurity::bearer(),
    @HttpApi.SecurityCredential::token("t0k"),
  )
  assert_eq(bearer.headers.get("authorization"), Some("Bearer t0k"))
  let header = @HttpApi.HttpApiClient::security_encode(
    request,
    @HttpApi.HttpApiSecurity::api_key(key="x-api-key"),
    @HttpApi.SecurityCredential::token("secret"),
  )
  assert_eq(header.headers.get("x-api-key"), Some("secret"))
  let query = @HttpApi.HttpApiClient::security_encode(
    request,
    @HttpApi.HttpApiSecurity::api_key(key="api_key", location=Query),
    @HttpApi.SecurityCredential::token("a b"),
  )
  assert_eq(query.url_params.get_first("api_key"), Some("a b"))
}

///|
test "HttpApiClient::security_encode URI-encodes cookies and replaces same-name ones" {
  let scheme = @HttpApi.HttpApiSecurity::cookie(key="session")
  let request = @Http.HttpClientRequest::get(
    "http://api.test/",
    headers=@Http.Headers::from_input([
      ("cookie", "a=1; session=old;  b=x%20y ;;"),
    ]),
  )
  let encoded = @HttpApi.HttpApiClient::security_encode(
    request,
    scheme,
    @HttpApi.SecurityCredential::token("v=1; é"),
  )
  assert_eq(
    encoded.headers.get("cookie"),
    Some("a=1; b=x%20y; session=v%3D1%3B%20%C3%A9"),
  )
  let fresh = @HttpApi.HttpApiClient::security_encode(
    @Http.HttpClientRequest::get("http://api.test/"),
    scheme,
    @HttpApi.SecurityCredential::token("s"),
  )
  assert_eq(fresh.headers.get("cookie"), Some("session=s"))
  // The server side decodes the encoded value back
  let server_request = @Http.HttpServerRequest::make(
    Get,
    "/",
    headers=encoded.headers,
  )
  guard scheme.decode_security(server_request) is Some(Token(token)) else {
    fail("expected a token")
  }
  assert_eq(token.value(), "v=1; é")
}

///|
async test "HttpApiMiddleware::layer_client_security encodes a fresh credential per request" {
  let counter = Ref(0)
  let layer : @Layer.Layer[String] = @HttpApi.HttpApiMiddleware::layer_client_security(
    @HttpApi.HttpApiSecurity::api_key(key="x-api-key"),
    () => {
      counter.val += 1
      @HttpApi.SecurityCredential::token("key-\{counter.val}")
    },
  )
  let scope = @Async.AsyncScope::new()
  guard layer.build_scoped(scope) is ExitSuccess(context) else { fail("build") }
  guard context.get(@HttpApi.HttpApiMiddleware::client_middleware_tag())
    is Some(hook) else {
    fail("hook")
  }
  let request = @Http.HttpClientRequest::get("http://api.test/")
  assert_eq(hook.apply(request).headers.get("x-api-key"), Some("key-1"))
  assert_eq(hook.apply(request).headers.get("x-api-key"), Some("key-2"))
}

///|
fn w5_user_path() -> @Schema.Schema[String] {
  @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::string()),
    build=id => id,
    deconstruct=id => id,
  )
}

///|
test "panic HttpApiEndpoint::set_path aborts on a path parameter the schema lacks" {
  ignore(
    @HttpApi.HttpApiEndpoint::get("getUser", "/users/:id/posts/:post").set_path(
      w5_user_path(),
    ),
  )
}

///|
test "panic HttpApiEndpoint::prefix aborts on a prefix parameter the schema lacks" {
  ignore(
    @HttpApi.HttpApiEndpoint::get("getUser", "/users/:id")
    .set_path(w5_user_path())
    .prefix("/tenants/:tenant"),
  )
}

///|
test "HttpApiEndpoint path checks accept declared, open and non-struct params" {
  // every parameter declared
  ignore(
    @HttpApi.HttpApiEndpoint::get("getUser", "/v1/users/:id")
    .set_path(w5_user_path())
    .prefix("/api"),
  )
  // a schema that is not a closed struct is not checked (as in Effect)
  ignore(
    @HttpApi.HttpApiEndpoint::get("raw", "/raw/:a/:b").set_path(
      @Schema.Schema::string(),
    ),
  )
}

///|
async test "HttpApiClient requests carry the endpoint url template" {
  let endpoint = @HttpApi.HttpApiEndpoint::get("getUser", "/users/:id")
    .set_path(w5_user_path())
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("Users").add(
    @HttpApi.HttpApiGroup::make("users").add(endpoint).prefix("/v1"),
  )
  let templates : Array[String?] = []
  let http = @Http.HttpClient::make((request, _) => {
    templates.push(request.url_template())
    Success(
      @Http.HttpClientResponse::make(
        request,
        200,
        body=@Http.HttpBody::json(Json::string("ann")),
      ),
    )
  })
  let client = @HttpApi.HttpApiClient::make(
    api,
    http,
    base_url="http://api.test/base",
  )
  let got = client.call(
    endpoint,
    path="7",
    url_params=(),
    headers=(),
    payload=(),
  )
  guard got is Success("ann") else { fail("call: \{got}") }
  assert_eq(templates, [Some("/v1/users/:id")])
}
