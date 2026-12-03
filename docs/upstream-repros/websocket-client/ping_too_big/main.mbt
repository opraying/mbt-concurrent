///|
/// Conn::ping with a payload over the RFC 6455 limit of 125 bytes aborts the
/// process (guard! len <= 125) instead of raising an error.
async fn main {
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr.port
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      let (conn, _) = server.accept()
      let request = conn.read_request()
      let ws = @websocket.from_http_server(request, conn)
      // never calls recv(), so no PONG and no reading
      @async.sleep(60000)
      ws.close()
    })
    let client = @websocket.connect("ws://127.0.0.1:\{port}")
    println("calling ping with a 126-byte payload")
    let r = try {
      client.ping(msg=Bytes::make(126, b'a'))
      "ping returned"
    } catch {
      e => "ping raised \{e}"
    }
    println("not reached: \{r}")
    server.close()
    group.return_immediately()
  })
}
