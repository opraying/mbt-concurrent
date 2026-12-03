///|
async test "HttpApi live: a chunked request body past max_body_size gets 413" {
  let echo_ep = @HttpApi.HttpApiEndpoint::post("echo", "/echo")
    .set_payload(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("LimitApi").add(
    @HttpApi.HttpApiGroup::make("limit").add(echo_ep),
  )
  let app = @HttpApi.HttpApiBuilder::make(api)
    .handle(echo_ep, fn(req) { Success("echo:" + req.payload) })
    .to_router()
    .to_http_app()
  let out = @Http.HttpServer::with_live(
    app,
    host="127.0.0.1",
    port=0,
    options=@Http.HttpServerOptions::new(max_body_size=Some(16L)),
    async fn(addr) {
      let client = @Http.HttpClient::live()
      let send = async fn(text : String) {
        // no content length: the client sends the body chunked
        let body : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_array([
            @utf8.encode(text),
          ],
        )
        match
          client.post(
            addr.url() + "/echo",
            body=StreamBody(
              body,
              content_type="application/json",
              content_length=None,
            ),
          ) {
          Success(resp) => resp.status
          other => fail("request: \{other.map(r => r.status)}")
        }
      }
      assert_eq(send("\"0123456789abcdefghij\""), 413)
      assert_eq(send("\"ok\""), 200)
      Success(())
    },
  )
  assert_true(out is Success(_), msg=@debug.to_string(out))
}

///|
async test "HttpApi live: handle_payload_stream answers a chunked body past max_body_size with 413" {
  let upload_ep = @HttpApi.HttpApiEndpoint::post("upload", "/upload")
    .set_payload_schema(@HttpApi.HttpApiSchema::as_stream_uint8_array())
    .add_success(@Schema.Schema::int())
  let api = @HttpApi.HttpApi::make("StreamLimitApi").add(
    @HttpApi.HttpApiGroup::make("limit").add(upload_ep),
  )
  let app = @HttpApi.HttpApiBuilder::make(api)
    .handle_payload_stream(upload_ep, req => {
      match req.payload.run_collect() {
        Success(chunks) => {
          let mut n = 0
          for c in chunks {
            n += c.length()
          }
          Success(n)
        }
        Failure(e) | FailureWithCleanup(e, _) =>
          Failure(@HttpApi.HttpApiError::bad_request(message=e.message))
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
    })
    .to_router()
    .to_http_app()
  let out = @Http.HttpServer::with_live(
    app,
    host="127.0.0.1",
    port=0,
    options=@Http.HttpServerOptions::new(max_body_size=Some(16L)),
    async fn(addr) {
      let client = @Http.HttpClient::live()
      let send = async fn(text : String) {
        let body : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_array([
            @utf8.encode(text),
          ],
        )
        match
          client.post(
            addr.url() + "/upload",
            body=StreamBody(
              body,
              content_type="application/octet-stream",
              content_length=None,
            ),
          ) {
          Success(resp) => resp.status
          other => fail("request: \{other.map(r => r.status)}")
        }
      }
      assert_eq(send("0123456789abcdefghij"), 413)
      assert_eq(send("ok"), 200)
      Success(())
    },
  )
  assert_true(out is Success(_), msg=@debug.to_string(out))
}
