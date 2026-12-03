///|
async test "proto2: WebSocketConn::connect with trust validates the URL and limits on every target" {
  assert_true(
    @Net.WebSocketConn::connect("http://example.test/") is Failure(OpenError(_)),
  )
  assert_true(@Net.WebSocketConn::connect("no-scheme") is Failure(OpenError(_)))
  assert_true(
    @Net.WebSocketConn::connect("wss:///path") is Failure(OpenError(_)),
  )
  assert_true(
    @Net.WebSocketConn::connect(
      "wss://example.test/",
      trust=CustomPemFile("/nonexistent/ca.pem"),
      options=@Net.WebSocketOptions::new(max_message_size=Some(-1)),
    )
    is Failure(OpenError(_)),
  )
}
