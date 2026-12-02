/// - **Overlay**: raii-async — JS target stub for client TLS Socket::connect_tls.

///|
#warnings("-unused_async")
async fn tcp_connect_tls(
  _host : String,
  _port : Int32,
  _sni : Bool,
  _server_name : String?,
  _trust : TlsTrust,
  _scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[Socket, SocketError] noraise {
  Failure(
    UnsupportedError(
      "Net.Socket::connect_tls is not supported on the js target",
    ),
  )
}
