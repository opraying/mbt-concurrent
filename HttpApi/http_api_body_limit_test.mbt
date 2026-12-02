///|
fn body_limit_app() -> @Http.HttpApp {
  let echo_ep = @HttpApi.HttpApiEndpoint::post("echo", "/echo")
    .set_payload(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("LimitApi").add(
    @HttpApi.HttpApiGroup::make("limit").add(echo_ep),
  )
  @HttpApi.HttpApiBuilder::make(api)
  .handle(echo_ep, fn(req) { Success("echo:" + req.payload) })
  .to_router()
  .to_http_app()
}

///|
fn body_limit_request(err : @Http.HttpBodyError) -> @Http.HttpServerRequest {
  let chunks : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::succeed(
    b"\"abc",
  ).concat(@Stream.Stream::fail(err))
  @Http.HttpServerRequest::make(
    Post,
    "/echo",
    body=StreamBody(
      chunks,
      content_type="application/json",
      content_length=None,
    ),
  )
}

///|
async test "HttpApi answers a request body past the server limit with 413" {
  let app = body_limit_app()
  match app(body_limit_request(TooLarge(8L))) {
    Success(resp) => assert_eq(resp.status, 413)
    other => fail("unexpected \{other.map(r => r.status)}")
  }
  // any other body failure stays a 400 decode error
  match app(body_limit_request(StreamError("reset"))) {
    Success(resp) => assert_eq(resp.status, 400)
    other => fail("unexpected \{other.map(r => r.status)}")
  }
}
