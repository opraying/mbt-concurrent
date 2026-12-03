///|
test "Http/upgrade: responses without a handed-over connection cannot upgrade" {
  let req = @Http.HttpClientRequest::get("http://example.test/").upgrade(
    protocol="custom/1",
  )
  assert_eq(req.headers.get("upgrade"), Some("custom/1"))
  guard @Http.HttpClientResponse::make(req, 200).upgrade()
    is Failure(StatusCodeError(status=200, description~, ..)) else {
    fail("a 200 must not upgrade")
  }
  assert_eq(description, "expected 101 Switching Protocols")
  guard @Http.HttpClientResponse::make(req, 101).upgrade()
    is Failure(TransportError(description~, ..)) else {
    fail("a 101 without a connection must not upgrade")
  }
  assert_true(description.contains("did not hand over"))
}

///|
async test "Http/upgrade: in-process requests are not upgradeable" {
  let req = @Http.HttpServerRequest::make(
    Get,
    "/x",
    headers=@Http.Headers::from_input([
      ("Upgrade", "h2c, custom/1.0 ,,"),
      ("Connection", "Upgrade"),
    ]),
  )
  assert_eq(req.upgrade_protocols(), ["h2c", "custom/1.0"])
  assert_false(req.is_websocket_upgrade())
  guard req.upgrade_socket() is Failure(RequestParseError(description~, ..)) else {
    fail("expected RequestParseError")
  }
  assert_eq(description, "Not an upgradeable ServerRequest")
  assert_eq(@Http.HttpServerRequest::make(Get, "/").upgrade_protocols(), [])
  // the router answers the handler's failure in-process
  let client = @Http.HttpRouter::empty()
    .get("/x", async fn(r) {
      r.upgrade_socket().map(_ => @Http.HttpServerResponse::empty())
    })
    .to_client()
  let resp = client.get("http://localhost/x")
  guard resp is Success(resp) else { fail("in-process request failed") }
  assert_eq(resp.status, 400)
}
