///|
/// Deterministic pseudo-random client modes in `0..<kinds` (LCG from `seed`).
fn rpc_soak_modes(n : Int32, kinds : Int32, seed : Int32) -> Array[Int32] {
  let mut state = seed.reinterpret_as_uint()
  Array::makei(n, _ => {
    state = state * 1103515245U + 12345U
    ((state >> 16) % kinds.reinterpret_as_uint()).reinterpret_as_int()
  })
}

///|
/// Soak: 200 RPC socket clients (24 at a time) mixing completed calls, calls
/// cancelled while the handler runs, garbage frames and bare connects.
/// Afterwards the server holds no request, still serves a new client, and its
/// scope closes promptly.
async test "Rpc/soak: socket server survives 200 mixed clients without leaking requests" {
  let ping_rpc = @Rpc.Rpc::make(
    "SoakPing",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let slow_rpc = @Rpc.Rpc::make(
    "SoakSlow",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(ping_rpc).add(slow_rpc)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(ping_rpc, (n, _ctx) => Success(n + 1))
    .handle(slow_rpc, async fn(n, _ctx) {
      @async.sleep(200)
      Success(n)
    })
  let sock_server = match @Net.SocketServer::listen(host="127.0.0.1", port=0) {
    Success(s) => s
    _ => fail("listen failed")
  }
  let addr = sock_server.address()
  let server_scope = @Async.AsyncScope::new()
  let modes = rpc_soak_modes(200, 4, 5)
  let answered : Ref[Int32] = { val: 0, }
  @async.with_timeout(60000, () => {
    @async.with_task_group(tg => {
      let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
        socket_server=sock_server,
        tg~,
        scope=server_scope,
      )
      let server = @Rpc.RpcServer::make(group, handlers, server_proto, tg)
      let gate = @async.Semaphore(24)
      @async.with_task_group(clients => {
        for i in 0..<200 {
          let mode = modes[i]
          gate.acquire()
          clients.spawn_bg(allow_failure=true, () => {
            defer gate.release()
            guard @Net.Socket::connect(addr.host, addr.port) is Success(sock) else {
              return
            }
            defer sock.close()
            match mode {
              0 | 1 =>
                @async.with_task_group(ctg => {
                  let client_scope = @Async.AsyncScope::new()
                  let client = @Rpc.RpcClient::make(
                    @Rpc.RpcClient::make_protocol_socket(
                      socket=sock,
                      tg=ctg,
                      scope=client_scope,
                    ),
                  )
                  if mode == 0 {
                    if client.call(ping_rpc, i) is Success(v) && v == i + 1 {
                      answered.val = answered.val + 1
                    }
                  } else {
                    ignore(
                      @async.with_timeout_opt(10, () => {
                        ignore(client.call(slow_rpc, i))
                      }),
                    )
                  }
                  client.close()
                  ignore(client_scope.close_sequential(Succeeded, 5000))
                  ctg.return_immediately()
                })
              2 => ignore(sock.write(b"{not json\n"))
              _ => ()
            }
          })
        }
      })
      for _ in 0..<250 {
        if server.in_flight_count() == 0 {
          break
        }
        @async.sleep(20)
      }
      assert_eq(server.in_flight_count(), 0)
      // a new client is still served
      let sock = match @Net.Socket::connect(addr.host, addr.port) {
        Success(s) => s
        _ => fail("connect after the soak failed")
      }
      let client_scope = @Async.AsyncScope::new()
      let client = @Rpc.RpcClient::make(
        @Rpc.RpcClient::make_protocol_socket(
          socket=sock,
          tg~,
          scope=client_scope,
        ),
      )
      match client.call(ping_rpc, 41) {
        Success(v) => assert_eq(v, 42)
        _ => fail("ping after the soak failed")
      }
      client.close()
      ignore(client_scope.close_sequential(Succeeded, 5000))
      let t0 = @async.now()
      ignore(server_scope.close_sequential(Succeeded, 5000))
      sock_server.close()
      assert_true(@async.now() - t0 < 5000L)
      tg.return_immediately()
    })
  })
  assert_eq(answered.val, modes.filter(m => m == 0).length())
}
