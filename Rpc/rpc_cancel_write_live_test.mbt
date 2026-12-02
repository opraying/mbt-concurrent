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

///|
async test "Rpc/live: a client that stops reading is disconnected after write_timeout" {
  let flood_rpc = @Rpc.Rpc::make_stream(
    "SlowFlood",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
  let ping_rpc = @Rpc.Rpc::make(
    "SlowPing",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let blob = String::make(16384, 'x')
  let emitted : Ref[Int32] = { val: 0, }
  let group = @Rpc.RpcGroup::empty().add(flood_rpc).add(ping_rpc)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(ping_rpc, (n, _ctx) => Success(n + 1))
    .handle_stream(flood_rpc, (_n, _ctx) => {
      @Stream.Stream::from_pull((_scope, _tg) => {
        @Stream.Pull::new(fn() {
          emitted.val = emitted.val + 1
          Emit([blob])
        })
      })
    })
  let sock_server = match @Net.SocketServer::listen(host="127.0.0.1", port=0) {
    Success(s) => s
    _ => fail("listen failed")
  }
  let addr = sock_server.address()
  let server_scope = @Async.AsyncScope::new()
  let client_scope = @Async.AsyncScope::new()
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
        socket_server=sock_server,
        tg~,
        scope=server_scope,
        // no acks: the stream is paced by the socket alone
        supports_ack=false,
        write_timeout=Some(@Concurrent.Duration::millis(200L)),
      )
      let server = @Rpc.RpcServer::make(group, handlers, server_proto, tg)
      // A raw client that asks for an endless stream and never reads.
      let stalled = match @Net.Socket::connect(addr.host, addr.port) {
        Success(s) => s
        _ => fail("connect failed")
      }
      defer stalled.close()
      ignore(
        stalled.write(
          b"{\"_tag\":\"Request\",\"id\":\"1\",\"tag\":\"SlowFlood\",\"payload\":0,\"headers\":[]}\n",
        ),
      )
      // Wait until the socket buffers are full and the stream is held back.
      let mut last = -1
      for _ in 0..<400 {
        @async.sleep(20)
        if emitted.val > 0 && emitted.val == last {
          break
        }
        last = emitted.val
      }
      assert_true(emitted.val > 0)
      // The stalled client is evicted: its stream is interrupted and the
      // server holds no request for it any more.
      for _ in 0..<250 {
        if server.in_flight_count() == 0 {
          break
        }
        @async.sleep(20)
      }
      assert_eq(server.in_flight_count(), 0)
      let frozen = emitted.val
      @async.sleep(100)
      assert_eq(emitted.val, frozen)
      // Other clients are still served.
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
      match client.call(ping_rpc, 1) {
        Success(v) => assert_eq(v, 2)
        other => fail("ping failed: \{@debug.to_string(other.to_cause())}")
      }
      client.close()
      ignore(client_scope.close_sequential(Succeeded, 5000))
      // Shutting the server down with the stalled client attached completes.
      let t0 = @async.now()
      ignore(server_scope.close_sequential(Succeeded, 5000))
      sock_server.close()
      tg.return_immediately()
      assert_true(@async.now() - t0 < 10000L)
    })
  })
}
