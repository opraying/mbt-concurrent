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

///|
fn stream_limit_app() -> @Http.HttpApp {
  let upload_ep = @HttpApi.HttpApiEndpoint::post("upload", "/upload")
    .set_payload_schema(@HttpApi.HttpApiSchema::as_stream_uint8_array())
    .add_success(@Schema.Schema::int())
  let lines_ep = @HttpApi.HttpApiEndpoint::post("lines", "/lines")
    .set_payload_schema(
      @HttpApi.HttpApiSchema::as_stream_ndjson(@Schema.Schema::string()),
    )
    .add_success(@Schema.Schema::int())
  let buffered_ep = @HttpApi.HttpApiEndpoint::post("buffered", "/buffered")
    .set_payload(@Schema.Schema::string())
    .add_success(@Schema.Schema::int())
  let api = @HttpApi.HttpApi::make("StreamLimitApi").add(
    @HttpApi.HttpApiGroup::make("limit")
    .add(upload_ep)
    .add(lines_ep)
    .add(buffered_ep),
  )
  @HttpApi.HttpApiBuilder::make(api)
  .handle_payload_stream(upload_ep, req => {
    match req.payload.run_collect() {
      Success(chunks) => Success(chunks.length())
      Failure(e) | FailureWithCleanup(e, _) =>
        Failure(@HttpApi.HttpApiError::bad_request(message=e.message))
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  })
  // a handler that swallows the stream failure still yields a 413
  .handle_payload_stream(lines_ep, req => {
    match req.payload.run_collect() {
      Success(items) => Success(items.length())
      _ => Success(-1)
    }
  })
  .handle_payload_stream(buffered_ep, req => {
    match req.payload.run_collect() {
      Success(items) => Success(items.length())
      Failure(e) | FailureWithCleanup(e, _) =>
        Failure(@HttpApi.HttpApiError::bad_request(message=e.message))
      Defect(d) => Defect(d)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    }
  })
  .to_router()
  .to_http_app()
}

///|
fn stream_limit_request(
  path : String,
  err : @Http.HttpBodyError,
) -> @Http.HttpServerRequest {
  let chunks : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::succeed(
    b"\"abc\"\n",
  ).concat(@Stream.Stream::fail(err))
  @Http.HttpServerRequest::make(
    Post,
    path,
    body=StreamBody(
      chunks,
      content_type="application/json",
      content_length=None,
    ),
  )
}

///|
async test "handle_payload_stream answers a body past the server limit with 413" {
  let app = stream_limit_app()
  for path in ["/upload", "/lines", "/buffered"] {
    match app(stream_limit_request(path, TooLarge(8L))) {
      Success(resp) => assert_eq(resp.status, 413, msg=path)
      other => fail("\{path}: unexpected \{other.map(r => r.status)}")
    }
  }
  // any other body failure stays what the handler made of it
  match app(stream_limit_request("/upload", StreamError("reset"))) {
    Success(resp) => assert_eq(resp.status, 400)
    other => fail("unexpected \{other.map(r => r.status)}")
  }
  match app(stream_limit_request("/lines", StreamError("reset"))) {
    Success(resp) => assert_eq(resp.status, 200)
    other => fail("unexpected \{other.map(r => r.status)}")
  }
}
