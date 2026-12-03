///|
/// Closing a transport socket must wake a read that is pending on it
/// (closing a core/async socket does not: docs/UPSTREAM_ISSUES.md#u1).
/// The peer accepts and never writes, so no PostgreSQL server is needed.
async test "PgSocket live transport: close wakes a pending read" {
  guard @Net.SocketServer::listen(host="127.0.0.1", port=0) is Success(server) else {
    fail("listen failed")
  }
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        ignore(
          server.run(
            async fn(sock, _scope) {
              while sock.read() is Success(Some(_)) {

              }
            },
            scope,
          ),
        )
      })
      let config = @SqlPg.PgConfig::make(
        host="127.0.0.1",
        port~,
        ssl_mode=Disable,
      )
      guard @SqlPg.default_transport(config) is Success(transport) else {
        fail("transport failed")
      }
      let sock = transport.socket
      let reader = tg.spawn(() => sock.read())
      for _ in 0..<8 {
        @async.pause()
      }
      sock.close()
      assert_true(reader.wait() is Success(None))
      assert_true(sock.write(b"late") is Failure(WriteError(_)))
      server.close()
    })
  })
}
