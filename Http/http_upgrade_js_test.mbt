///|
async test "Http/upgrade js: HttpClient::live refuses upgrade requests up front" {
  // fetch cannot hand over a connection: the request is never sent
  let out = @Http.HttpClient::live().execute(
    @Http.HttpClientRequest::get("http://127.0.0.1:1/x").upgrade(
      protocol="custom/1",
    ),
  )
  guard out is Failure(TransportError(description~, ..)) else {
    fail("expected a TransportError")
  }
  assert_true(description.contains("not supported on the js target"))
}
