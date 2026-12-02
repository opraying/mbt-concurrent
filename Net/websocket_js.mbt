/// - **Overlay**: raii-async — JS target stub for live WebSocketConn::connect (loopback WebSocketConn::pair() works on JS).

///|
#warnings("-unused_async")
async fn ws_connect(
  _url : String,
  _headers : ArrayView[(String, String)],
  _scope : @Async.AsyncScope?,
  _max_message_size : Int32?,
  _trust : TlsTrust?,
) -> @Concurrent.Outcome[WebSocketConn, SocketError] noraise {
  Failure(
    UnsupportedError(
      "Net.WebSocketConn::connect is not supported on the js target; use WebSocketConn::pair() for in-memory connections",
    ),
  )
}
