///|
/// Two tasks call Conn::send_text on the same connection at the same time.
/// send_text = start_message (sync) + write + end_message (async). The second
/// start_message runs while the first message is still being written and
/// calls abort(), killing the whole process instead of waiting or raising.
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
    let big = String::make(4 * 1024 * 1024, 'x')
    println("starting two concurrent send_text calls")
    group.spawn_bg(allow_failure=true, () => client.send_text(big))
    group.spawn_bg(allow_failure=true, () => client.send_text("second"))
    @async.sleep(1000)
    println("not reached: both sends started without aborting")
    server.close()
    group.return_immediately()
  })
}
