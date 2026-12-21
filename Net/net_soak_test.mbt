///|
/// Deterministic pseudo-random client modes in `0..<kinds` (LCG from `seed`).
fn net_soak_modes(n : Int32, kinds : Int32, seed : Int32) -> Array[Int32] {
  let mut state = seed.reinterpret_as_uint()
  Array::makei(n, _ => {
    state = state * 1103515245U + 12345U
    ((state >> 16) % kinds.reinterpret_as_uint()).reinterpret_as_int()
  })
}

///|
/// Soak: 200 clients (24 at a time) against an echo SocketServer limited to
/// 16 connections, mixing echo round trips, bare connects, writes without
/// reading, and clients cancelled while waiting for the echo. Afterwards no
/// handler runs, every slot came back, and the server closes promptly.
async test "Net/soak: SocketServer survives 200 mixed clients without leaking handlers or slots" {
  let active : Ref[Int32] = { val: 0, }
  let handler = async fn(sock : @Net.Socket, _scope : @Async.AsyncScope) {
    active.val = active.val + 1
    defer {
      active.val = active.val - 1
    }
    while true {
      match sock.read() {
        Success(Some(chunk)) => {
          // a short pause makes cancelled clients race the reply
          @async.sleep(5)
          guard sock.write(chunk) is Success(_) else { break }
        }
        _ => break
      }
    }
  }
  let modes = net_soak_modes(200, 4, 11)
  let echoed : Ref[Int32] = { val: 0, }
  let closed_at : Ref[Int64] = { val: 0L, }
  let out = @async.with_timeout(60000, () => {
    @Net.SocketServer::with_listen(handler, max_connections=16, async fn(addr) {
      let gate = @async.Semaphore(24)
      @async.with_task_group(tg => {
        for i in 0..<200 {
          let mode = modes[i]
          gate.acquire()
          tg.spawn_bg(allow_failure=true, () => {
            defer gate.release()
            guard @Net.Socket::connect(addr.host, addr.port) is Success(s) else {
              return
            }
            defer s.close()
            match mode {
              0 => {
                let msg = @utf8.encode("ping-\{i}")
                ignore(s.write(msg))
                if s.read() is Success(Some(reply)) && reply == msg {
                  echoed.val = echoed.val + 1
                }
              }
              1 => ()
              2 => ignore(s.write(b"never read"))
              _ =>
                ignore(
                  @async.with_timeout_opt(2, () => {
                    ignore(s.write(b"cancel me"))
                    ignore(s.read())
                  }),
                )
            }
          })
        }
      })
      for _ in 0..<250 {
        if active.val == 0 {
          break
        }
        @async.sleep(20)
      }
      assert_eq(active.val, 0)
      // every slot is free: 32 sequential round trips are served
      for i in 0..<32 {
        let s = match @Net.Socket::connect(addr.host, addr.port) {
          Success(s) => s
          _ => fail("connect \{i} after the soak failed")
        }
        defer s.close()
        ignore(s.write(b"again"))
        guard s.read() is Success(Some(b"again")) else {
          fail("round trip \{i} after the soak failed")
        }
      }
      closed_at.val = @async.now()
      Success(())
    })
  })
  assert_true(out is Success(_))
  assert_true(@async.now() - closed_at.val < 5000L)
  assert_eq(echoed.val, modes.filter(m => m == 0).length())
}

///|
/// Soak: 200 live WebSocket clients (24 at a time) against an echo server:
/// echo round trips through `with_connect` (with and without keepalive),
/// receives cancelled mid-wait, and connections dropped right after the
/// upgrade. Afterwards every server-side connection has ended (no client
/// connection leaked) and a new client is still served.
async test "Net/soak: 200 mixed WebSocket clients leave no connection behind" {
  let active : Ref[Int32] = { val: 0, }
  let modes = net_soak_modes(200, 4, 23)
  let echoed : Ref[Int32] = { val: 0, }
  let echoed_keepalive : Ref[Int32] = { val: 0, }
  @async.with_timeout(60000, () => {
    @async.with_task_group(tg => {
      let http_srv = @http.Server::Server(@socket.Addr::parse("127.0.0.1:0"))
      defer http_srv.close()
      let url = "ws://127.0.0.1:\{http_srv.local_addr().port}/"
      let acceptor = tg.spawn(allow_failure=true, () => {
        @async.with_task_group(conns => {
          while true {
            let conn = http_srv.accept()
            active.val = active.val + 1
            conns.spawn_bg(allow_failure=true, () => {
              defer {
                active.val = active.val - 1
                conn.close()
              }
              let ws = @websocket.from_http_server(conn.read_request(), conn)
              defer ws.close()
              while true {
                let msg = ws.recv()
                match msg.kind {
                  Text => ws.send_text(msg.text.read_all())
                  Binary => ws.send_binary(msg.read_all())
                }
              }
            })
          }
        })
      })
      let gate = @async.Semaphore(24)
      @async.with_task_group(clients => {
        for i in 0..<200 {
          let mode = modes[i]
          gate.acquire()
          clients.spawn_bg(allow_failure=true, () => {
            defer gate.release()
            match mode {
              0 | 3 => {
                let keepalive_interval = if mode == 3 {
                  // Generous: under CPU load a pong can take well over 50 ms, which
                  // (correctly) fails the keepalive. Pong-timeout behaviour has its
                  // own deterministic test.
                  Some(@Concurrent.Duration::millis(1000L))
                } else {
                  None
                }
                let out = @Net.WebSocketConn::with_connect(
                  url,
                  options=@Net.WebSocketOptions::new(keepalive_interval~),
                  ws => {
                    guard ws.send_text("m\{i}") is Success(_) else {
                      return Success(false)
                    }
                    Success(ws.recv() is Success(Some(Text(t))) && t == "m\{i}")
                  },
                )
                if out is Success(true) {
                  if mode == 3 {
                    echoed_keepalive.val = echoed_keepalive.val + 1
                  } else {
                    echoed.val = echoed.val + 1
                  }
                }
              }
              1 => {
                guard @Net.WebSocketConn::connect(url) is Success(ws) else {
                  return
                }
                defer ws.close()
                ignore(@async.with_timeout_opt(5, () => ignore(ws.recv())))
              }
              _ =>
                if @Net.WebSocketConn::connect(url) is Success(ws) {
                  ws.close()
                }
            }
          })
        }
      })
      for _ in 0..<250 {
        if active.val == 0 {
          break
        }
        @async.sleep(20)
      }
      assert_eq(active.val, 0)
      let again = @Net.WebSocketConn::with_connect(url, ws => {
        ignore(ws.send_text("again"))
        Success(ws.recv() is Success(Some(Text("again"))))
      })
      assert_true(again is Success(true))
      // the listener close does not wake accept (upstream): cancel it
      acceptor.cancel()
    })
  })
  assert_eq(echoed.val, modes.filter(m => m == 0).length())
  assert_eq(echoed_keepalive.val, modes.filter(m => m == 3).length())
}
