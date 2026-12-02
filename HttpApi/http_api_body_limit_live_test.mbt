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
