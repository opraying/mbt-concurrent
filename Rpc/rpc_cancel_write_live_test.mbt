///|
async test "Rpc/live: cancelling unpaced streams mid-flight keeps the connection usable" {
  let ping_rpc = @Rpc.Rpc::make(
    "CwPing",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let flood_rpc = @Rpc.Rpc::make_stream(
    "CwFlood",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  // Smoke test for frame-atomic server writes (rpc_server.mbt write_to_socket).
  // It does not reliably reproduce the original race (a write cancelled while
  // blocked on a full send buffer), which needs a stalled reader.
  // ~4 KiB per element and no pacing, so the server keeps the socket send
  // buffer full and its writes block when the client stops reading.
  let blob = String::make(4096, 'x')
  let group = @Rpc.RpcGroup::empty().add(ping_rpc).add(flood_rpc)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(ping_rpc, (n, _ctx) => Success(n + 1))
    .handle_stream(flood_rpc, (_n, _ctx) => {
      @Stream.Stream::from_pull((_scope, _tg) => {
        @Stream.Pull::new(fn() { Emit([blob]) })
      })
    })
  let sock_server = match @Net.SocketServer::listen(host="127.0.0.1", port=0) {
    Success(s) => s
    _ => fail("listen failed")
  }
  let addr = sock_server.address()
  let server_scope = @Async.AsyncScope::new()
  let client_scope = @Async.AsyncScope::new()
  @async.with_timeout(60000, () => {
    @async.with_task_group(tg => {
      let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
        socket_server=sock_server,
        tg~,
        scope=server_scope,
      )
      let _server = @Rpc.RpcServer::make(group, handlers, server_proto, tg)
      let sock = match
        @Net.Socket::connect(addr.host, addr.port, scope=client_scope) {
        Success(s) => s
        _ => fail("connect failed")
      }
      let client = @Rpc.RpcClient::make(
        @Rpc.RpcClient::make_protocol_socket(
          socket=sock,
          tg~,
          scope=client_scope,
        ),
      )
      for i in 0..<100 {
        match client.call_stream(flood_rpc, i).take(3).run_collect() {
          Success(xs) => assert_eq(xs.length(), 3)
          other =>
            fail(
              "cycle \{i}: stream failed: \{@debug.to_string(other.to_cause())}",
            )
        }
      }
      // The connection survived every mid-flight cancellation.
      match client.call(ping_rpc, 41) {
        Success(v) => assert_eq(v, 42)
        other => fail("ping failed: \{@debug.to_string(other.to_cause())}")
      }
      client.close()
      ignore(client_scope.close_sequential(Succeeded, 5000))
      ignore(server_scope.close_sequential(Succeeded, 5000))
      tg.return_immediately()
    })
  })
}
