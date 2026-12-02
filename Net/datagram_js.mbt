/// - **Overlay**: raii-async — JS target clean Unsupported stubs for live UDP DatagramSocket::bind and connect (in-memory DatagramSocket::pair() works on JS).

///|
#warnings("-unused_async")
async fn udp_bind(
  _host : String,
  _port : Int32,
  _scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[DatagramSocket, DatagramSocketError] noraise {
  Failure(
    DatagramUnsupportedError(
      "Net.DatagramSocket::bind is not supported on the js target; use DatagramSocket::pair() for in-memory UDP loopback",
    ),
  )
}

///|
#warnings("-unused_async")
async fn udp_connect(
  _host : String,
  _port : Int32,
  _scope : @Async.AsyncScope?,
) -> @Concurrent.Outcome[DatagramSocket, DatagramSocketError] noraise {
  Failure(
    DatagramUnsupportedError(
      "Net.DatagramSocket::connect is not supported on the js target; use DatagramSocket::pair() for in-memory UDP loopback",
    ),
  )
}
