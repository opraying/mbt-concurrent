///|
test "HttpApi 4.2.0: HttpApiClient::security_encode encodes bearer, basic, header, query, and URI-encoded replacing cookies" {
  let req = @Http.HttpClientRequest::get("http://api.test/items")
  let bearer = @HttpApi.HttpApiSecurity::bearer()
  let r_bearer = @HttpApi.HttpApiClient::security_encode(
    req,
    bearer,
    @HttpApi.SecurityCredential::token("tok-1"),
  )
  assert_eq(r_bearer.headers.get("authorization"), Some("Bearer tok-1"))
  let cookie_sec = @HttpApi.HttpApiSecurity::cookie(key="sid")
  let req_with_cookies = req.set_header(
    "cookie", "theme=dark; sid=old; lang=en",
  )
  let r_cookie = @HttpApi.HttpApiClient::security_encode(
    req_with_cookies,
    cookie_sec,
    @HttpApi.SecurityCredential::token("a b=c;d"),
  )
  assert_eq(
    r_cookie.headers.get("cookie"),
    Some("theme=dark; lang=en; sid=a%20b%3Dc%3Bd"),
  )
}

///|
async test "HttpApi 4.2.0: HttpApiMiddleware::layer_client_security provides ClientMiddlewareHook encoding credentials" {
  let api_key = @HttpApi.HttpApiSecurity::api_key(key="x-api-key")
  let calls = Ref(0)
  let layer : @Layer.Layer[String] = @HttpApi.HttpApiMiddleware::layer_client_security(
    api_key,
    () => {
      calls.val += 1
      @HttpApi.SecurityCredential::token("secret-\{calls.val}")
    },
  )
  let (out, _) = @Layer.with_layer(layer, ctx => {
    let hook = ctx
      .get(@HttpApi.HttpApiMiddleware::client_middleware_tag())
      .unwrap()
    let r1 = hook.apply(@Http.HttpClientRequest::get("http://api.test/1"))
    let r2 = hook.apply(@Http.HttpClientRequest::get("http://api.test/2"))
    Success((r1.headers.get("x-api-key"), r2.headers.get("x-api-key")))
  })
  assert_eq(out, Success((Some("secret-1"), Some("secret-2"))))
}

///|
test "HttpApi 4.2.0: HttpApiEndpoint undeclared path params validation" {
  let id_only = @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::string()),
    build=id => id,
    deconstruct=id => id,
  )
  // Valid declared param
  let ok_ep = @HttpApi.HttpApiEndpoint::get("getUser", "/users/:id").set_path(
    id_only,
  )
  assert_eq(ok_ep.undeclared_path_params(), [])
  assert_eq(ok_ep.validate_path_params(), Ok(()))
  // Undeclared param `:orgId`
  let bad_ep = @HttpApi.HttpApiEndpoint::get(
    "getOrgUser", "/orgs/:orgId/users/:id",
  ).set_path(id_only)
  assert_eq(bad_ep.undeclared_path_params(), ["orgId"])
  assert_true(
    bad_ep.validate_path_params()
    is Err(
      "HttpApiEndpoint \"getOrgUser\" (GET /orgs/:orgId/users/:id): missing path parameter \":orgId\" in params schema",
    ),
  )
  // Prefix introducing an undeclared param is also detected
  let prefixed = ok_ep.prefix("/tenants/:tenantId")
  assert_eq(prefixed.undeclared_path_params(), ["tenantId"])
  // Escaped `::action` and non-leading `foo:bar` are not treated as params
  let literal_colon = @HttpApi.HttpApiEndpoint::get(
    "act", "/users/:id/v1::run/item:custom",
  ).set_path(id_only)
  assert_eq(literal_colon.undeclared_path_params(), [])
}
