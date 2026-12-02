///|
fn p2a_ok(
  out : @Concurrent.Outcome[
    String,
    @HttpApi.HttpApiClientError[@HttpApi.HttpApiError],
  ],
) -> String raise {
  match out {
    Success(v) => v
    Failure(e) => fail("expected Success, got \{e}")
    _ => fail("expected Success, got an error outcome")
  }
}

///|
fn p2a_fixture() -> (
  @HttpApi.HttpApiGroup,
  @HttpApi.HttpApiEndpoint[
    Unit,
    Unit,
    Unit,
    Unit,
    String,
    @HttpApi.HttpApiError,
  ],
  @HttpApi.HttpApiEndpoint[
    Unit,
    Unit,
    Unit,
    Unit,
    String,
    @HttpApi.HttpApiError,
  ],
  @Http.HttpRouter,
) {
  let me = @HttpApi.HttpApiEndpoint::get("me", "/me").add_success(
    @Schema.Schema::string(),
  )
  let missing = @HttpApi.HttpApiEndpoint::get("missing", "/missing").add_success(
    @Schema.Schema::string(),
  )
  // Effect semantics: `prefix` applies to the endpoints added before it
  let group = @HttpApi.HttpApiGroup::make("users")
    .add(me)
    .add(missing)
    .prefix("/users")
  let api = @HttpApi.HttpApi::make("Big").add(group)
  let router = @HttpApi.HttpApiBuilder::make(api)
    .handle(me, fn(req) {
      Success("me:" + req.request.headers.get("x-tag").unwrap_or("-"))
    })
    .handle(missing, fn(_req) {
      Failure(@HttpApi.HttpApiError::not_found(message="nobody"))
    })
    .to_router()
  (group, me, missing, router)
}

///|
async test "proto2 HttpApiClient::from_group calls the group's endpoints" {
  let (group, me, missing, router) = p2a_fixture()
  let client = @HttpApi.HttpApiClient::from_group(group, router.to_client())
  let got = p2a_ok(
    client.call(me, path=(), url_params=(), headers=(), payload=()),
  )
  assert_eq(got, "me:-")
  let out = client.call(missing, path=(), url_params=(), headers=(), payload=())
  guard out is Failure(ApiError(status~, ..)) else {
    fail("expected a typed ApiError")
  }
  assert_eq(status, 404)
}

///|
async test "proto2 HttpApiClient::from_group applies transform_client and base_url" {
  let (group, me, _, router) = p2a_fixture()
  let seen_urls : Array[String] = []
  let client = @HttpApi.HttpApiClient::from_group(
    group,
    router.to_client(),
    base_url="http://example.test/",
    transform_client=c => {
      c.map_request(req => {
        seen_urls.push(req.url)
        req.set_header("x-tag", "t1")
      })
    },
  )
  let got = p2a_ok(
    client.call(me, path=(), url_params=(), headers=(), payload=()),
  )
  assert_eq(got, "me:t1")
  assert_eq(seen_urls, ["http://example.test/users/me"])
}
