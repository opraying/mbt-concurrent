/// - **Overlay**: raii-async — JS target stubs for TCP Socket::connect and SocketServer::listen (loopback Socket::pair() works on JS).

///|
#warnings("-unused_async")
async fn tcp_connect(
  _host : String,
  _port : Int32,
  _scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  Failure(
    UnsupportedError(
      "Net.Socket::connect is not supported on the js target; use Socket::pair() for in-memory sockets",
    ),
  )
}

///|
#warnings("-unused_async")
async fn tcp_listen(
  _host : String,
  _port : Int32,
  _max_connections : Int32?,
) -> @Concurrent.Outcome[SocketServer, SocketServerError] noraise {
  Failure(
    ServerOpenError(
      "Net.SocketServer::listen is not supported on the js target",
    ),
  )
}
