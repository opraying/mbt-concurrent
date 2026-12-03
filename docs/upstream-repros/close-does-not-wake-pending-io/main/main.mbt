///|
/// Closing a TcpServer / Tcp does not wake a task that is blocked in
/// accept() / read() on it. Both scenarios time out after 2 s.
async fn main {
  accept_scenario()
  read_scenario()
}

///|
async fn accept_scenario() -> Unit {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let state : Ref[String] = { val: "still blocked", }
  let finished = @async.with_timeout_opt(2000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        state.val = try {
          let _ = server.accept()
          "accepted a connection"
        } catch {
          e => "accept raised: \{e}"
        }
      })
      @async.sleep(100)
      server.close()
    })
  })
  println("[accept] after TcpServer::close: \{state.val}")
  println(
    "[accept] " +
    (if finished is Some(_) {
      "task group finished"
    } else {
      "timed out after 2 s"
    }),
  )
}

///|
async fn read_scenario() -> Unit {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr.port
  let state : Ref[String] = { val: "still blocked", }
  let finished = @async.with_timeout_opt(2000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, () => {
        // keep the peer open and silent
        let (_conn, _) = server.accept()
        @async.sleep(60000)
      })
      let client = @socket.Tcp::connect(
        @socket.Addr::parse("127.0.0.1:\{port}"),
      )
      group.spawn_bg(() => {
        state.val = try {
          if client.read() is Some(_) {
            "read data"
          } else {
            "read returned EOF"
          }
        } catch {
          _ => "read raised an error"
        }
      })
      @async.sleep(100)
      client.close()
    })
  })
  server.close()
  println("[read] after Tcp::close: \{state.val}")
  println(
    "[read] " +
    (if finished is Some(_) {
      "task group finished"
    } else {
      "timed out after 2 s"
    }),
  )
}
