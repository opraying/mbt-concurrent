///|
/// Deterministic pseudo-random client modes in `0..<kinds` (LCG from `seed`).
fn ws_soak_modes(n : Int32, kinds : Int32, seed : Int32) -> Array[Int32] {
  let mut state = seed.reinterpret_as_uint()
  Array::makei(n, _ => {
    state = state * 1103515245U + 12345U
    ((state >> 16) % kinds.reinterpret_as_uint()).reinterpret_as_int()
  })
}

///|
/// Soak, fully on our stack: 200 clients (24 at a time) against the live
/// HttpServer WebSocket route limited to 16 connections, mixing echo round
/// trips (with and without client keepalive), receives cancelled mid-wait,
/// connections dropped right after the upgrade, protocol violations from a raw
/// client, and raw clients vanishing mid-frame. Afterwards no handler runs,
/// every slot came back, and the server shuts down promptly.
async test "Http/soak: 200 mixed WebSocket clients on our server leave nothing behind" {
  let active : Ref[Int32] = { val: 0, }
  let router = @Http.HttpRouter::empty().websocket("/echo", async fn(ws, _req) {
    active.val = active.val + 1
    defer {
      active.val = active.val - 1
    }
    for ;; {
      match ws.recv() {
        Success(Some(Text(t))) => if !(ws.send_text(t) is Success(_)) { break }
        Success(Some(Binary(b))) =>
          if !(ws.send_bytes(b) is Success(_)) {
            break
          }
        _ => break
      }
    }
  })
  let modes = ws_soak_modes(200, 6, 31)
  let echoed : Ref[Int32] = { val: 0, }
  let violations : Ref[Int32] = { val: 0, }
  let closed_at : Ref[Int64] = { val: 0L, }
  @async.with_timeout(90000, () => {
    ws_live(
      router,
      async fn(port) {
        let url = "ws://127.0.0.1:\{port}/echo"
        let gate = @async.Semaphore(24)
        @async.with_task_group(tg => {
          for i in 0..<200 {
            let mode = modes[i]
            gate.acquire()
            tg.spawn_bg(allow_failure=true, () => {
              defer gate.release()
              match mode {
                0 | 1 => {
                  let keepalive_interval = if mode == 1 {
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
                      Success(
                        ws.recv() is Success(Some(Text(t))) && t == "m\{i}",
                      )
                    },
                  )
                  if out is Success(true) {
                    echoed.val = echoed.val + 1
                  }
                }
                2 => {
                  guard @Net.WebSocketConn::connect(url) is Success(ws) else {
                    return
                  }
                  defer ws.close()
                  ignore(@async.with_timeout_opt(5, () => ignore(ws.recv())))
                }
                3 =>
                  if @Net.WebSocketConn::connect(url) is Success(ws) {
                    ws.close()
                  }
                4 => {
                  let (sock, _, d) = ws_raw_open(port, "/echo")
                  defer sock.close()
                  ignore(
                    sock.write(
                      @Net.WebSocketFrame::new(Text, b"unmasked").encode(),
                    ),
                  )
                  if ws_raw_next(sock, d) is Some(Close(code=Some(1002), ..)) {
                    violations.val = violations.val + 1
                  }
                }
                _ => {
                  let (sock, _, _) = ws_raw_open(port, "/echo")
                  let frame = ws_masked(Binary, Bytes::make(4096, b'z'))
                  ignore(sock.write(frame[0:1000].to_owned()))
                  sock.close()
                }
              }
            })
          }
        })
        for _ in 0..<500 {
          if active.val == 0 {
            break
          }
          @async.sleep(10)
        }
        assert_eq(active.val, 0)
        // every slot is free: 32 sequential round trips are served
        for i in 0..<32 {
          let out = @Net.WebSocketConn::with_connect(url, ws => {
            ignore(ws.send_text("again \{i}"))
            Success(ws.recv() is Success(Some(Text(t))) && t == "again \{i}")
          })
          assert_eq(out, Success(true))
        }
        closed_at.val = @async.now()
      },
      options=@Http.HttpServerOptions::new(max_connections=Some(16)),
    )
  })
  assert_true(@async.now() - closed_at.val < 5000L)
  assert_eq(echoed.val, modes.filter(m => m == 0 || m == 1).length())
  assert_eq(violations.val, modes.filter(m => m == 4).length())
  assert_eq(active.val, 0)
}
