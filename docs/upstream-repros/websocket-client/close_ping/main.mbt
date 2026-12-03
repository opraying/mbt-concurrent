///|
/// A task is waiting in Conn::ping for a PONG. Conn::close() is called.
/// The waiting ping() is never woken: it neither returns nor raises.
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
    let state : Ref[String] = { val: "still waiting", }
    group.spawn_bg(allow_failure=true, () => {
      // a reader task, as Conn::ping requires
      let _ = client.recv()
    })
    group.spawn_bg(allow_failure=true, () => {
      state.val = try {
        client.ping(msg=b"hello")
        "ping returned"
      } catch {
        e => "ping raised \{e}"
      }
    })
    @async.sleep(100)
    println("closing the client connection")
    client.close()
    @async.sleep(2000)
    println("ping 2 s after Conn::close: \{state.val}")
    server.close()
    group.return_immediately()
  })
}
