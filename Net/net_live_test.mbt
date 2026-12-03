///|
async test "Net/live native TCP echo server and client with scoped cleanup" {
  let conn_finalizers : Ref[Int32] = { val: 0, }

  let handler : async (@Net.Socket, @Async.AsyncScope) -> Unit = async fn(
    sock,
    conn_scope,
  ) {
    let _ = conn_scope.add_finalizer("echo-conn", _status => {
      conn_finalizers.val = conn_finalizers.val + 1
      Ok(())
    })
    let _ = sock.run(async fn(chunk) { sock.write(chunk) })
  }

  let outcome = @Net.SocketServer::with_listen(handler, async fn(addr) {
    let res = @Net.Socket::with_connect(addr.host, addr.port, async fn(client) {
      let _ = expect_ok(client.write_string("echo-1"))
      let reply1 = expect_ok(client.read_string())
      assert_eq(reply1, Some("echo-1"))

      let _ = expect_ok(client.write_string("echo-2"))
      let reply2 = expect_ok(client.read_string())
      assert_eq(reply2, Some("echo-2"))
      Success(())
    })
    assert_true(res is Success(_))
    // Give the server connection handler a brief tick to observe EOF and run its finalizer
    let _ = @Async.sleep(@Concurrent.Duration::millis(20L))
    Success(())
  })

  assert_true(outcome is Success(_))
  assert_true(conn_finalizers.val >= 1)
}

///|
async test "Net/live native SocketServer graceful shutdown on cancellation" {
  let server = expect_ok(@Net.SocketServer::listen(host="127.0.0.1", port=0))
  let addr = server.address()
  let scope = @Async.AsyncScope::new()
  let closed_flag : Ref[Bool] = { val: false, }
  let _ = scope.add_finalizer("server-shutdown", _status => {
    closed_flag.val = true
    Ok(())
  })

  @async.with_task_group(tg => {
    let task = tg.spawn(no_wait=true, allow_failure=true, () => {
      ignore(
        server.run(
          async fn(sock, _conn_scope) {
            ignore(sock.write_string("hello-tcp"))
            sock.close()
          },
          scope,
        ),
      )
    })
    let got = @Net.Socket::with_connect(addr.host, addr.port, async fn(client) {
      client.read_string()
    })
    assert_eq(expect_ok(got), Some("hello-tcp"))
    task.cancel()
    let _ = scope.close_sequential(Succeeded, 5000)
  })

  assert_true(closed_flag.val)
  // the listener closes as the cancelled task unwinds; allow it a moment under load
  let mut refused = false
  for _ in 0..<100 {
    match @Net.Socket::connect(addr.host, addr.port) {
      Failure(OpenError(_)) => {
        refused = true
        break
      }
      Success(sock) => sock.close()
      _ => ()
    }
    let _ = @Async.sleep(@Concurrent.Duration::millis(20L))
  }
  assert_true(refused)
}

///|
async test "Net/live native UDP DatagramSocket localhost echo and AddressResolver::live" {
  let scope = @Async.AsyncScope::new()
  let server = expect_ok(
    @Net.DatagramSocket::bind(host="127.0.0.1", port=0, scope~),
  )
  let server_addr = server.local_address()
  assert_true(server_addr.port() > 0)

  let client = expect_ok(
    @Net.DatagramSocket::bind(host="127.0.0.1", port=0, scope~),
  )

  @async.with_task_group(tg => {
    let srv_task = tg.spawn(() => {
      let req = expect_ok(server.receive())
      assert_eq(req.payload_string(), "hello-native-udp")
      let _ = expect_ok(server.send_string("udp-echo-ok", req.address))
    })
    let _ = expect_ok(client.send_string("hello-native-udp", server_addr))
    let resp = expect_ok(client.receive())
    assert_eq(resp.payload_string(), "udp-echo-ok")
    assert_eq(resp.address, server_addr)
    srv_task.wait()
  })

  // Also test connected UdpClient path
  let connected = expect_ok(
    @Net.DatagramSocket::connect("127.0.0.1", server_addr.port(), scope~),
  )
  @async.with_task_group(tg => {
    let srv_task = tg.spawn(() => {
      let req = expect_ok(server.receive())
      assert_eq(req.payload_string(), "connected-ping")
      let _ = expect_ok(server.send_string("connected-pong", req.address))
    })
    let _ = expect_ok(connected.send_string("connected-ping", server_addr))
    let resp = expect_ok(connected.receive())
    assert_eq(resp.payload_string(), "connected-pong")
    srv_task.wait()
  })

  // Live OS AddressResolver resolves localhost
  let live_resolver = @Net.AddressResolver::live()
  let lh = expect_ok(
    live_resolver.resolve("localhost:8080", family=@Net.IpFamily::IPv4),
  )
  assert_eq(lh.port(), 8080)
  assert_true(lh.address().is_loopback())

  let _ = scope.close_sequential(Succeeded, 5000)
  assert_true(server.is_closed())
  assert_true(client.is_closed())
  assert_true(connected.is_closed())
}
