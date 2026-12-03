/// - **Overlay**: raii-async — JS target stub for the WebSocket client's HTTP proxy tunnel (WebSocketConn::handshake over Socket::pair works on JS).

///|
#warnings("-unused_async")
async fn ws_proxy_transport(
  _url : WebSocketUrl,
  _trust : TlsTrust,
  _proxy : WsProxy,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  Failure(
    UnsupportedError(
      "Net.WebSocketConn::connect is not supported on the js target; use WebSocketConn::handshake over Socket::pair() for in-memory connections",
    ),
  )
}
