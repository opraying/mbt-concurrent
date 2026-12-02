///|
async test "proto2: WebSocketConn::connect_with_trust validates the URL and limits on every target" {
  assert_true(
    @Net.WebSocketConn::connect_with_trust("http://example.test/")
    is Failure(OpenError(_)),
  )
  assert_true(
    @Net.WebSocketConn::connect_with_trust("no-scheme") is Failure(OpenError(_)),
  )
  assert_true(
    @Net.WebSocketConn::connect_with_trust("wss:///path")
    is Failure(OpenError(_)),
  )
  assert_true(
    @Net.WebSocketConn::connect_with_trust(
      "wss://example.test/",
      trust=CustomPemFile("/nonexistent/ca.pem"),
      max_message_size=-1,
    )
    is Failure(OpenError(_)),
  )
}
