///|
/// Soak: 200 clients (24 at a time, so the 16-slot server keeps a backlog) mixing complete requests, abandoned
/// partial heads, cancelled in-flight requests and bare connects against a
/// server limited to 16 connections. Afterwards no handler is still running,
/// every connection slot came back (sequential requests are served), and the
/// server shuts down promptly.
async test "Http/soak: 200 mixed clients leave no handler, slot or listener behind" {
  let in_flight : Ref[Int32] = { val: 0, }
  let served : Ref[Int32] = { val: 0, }
  let router = @Http.HttpRouter::empty()
    .get("/fast/:id", req => {
      served.val = served.val + 1
      Success(@Http.HttpServerResponse::text(req.param("id").unwrap_or("")))
    })
    .get("/slow", async fn(_req) {
      in_flight.val = in_flight.val + 1
      defer {
        in_flight.val = in_flight.val - 1
      }
      @async.sleep(150)
      Success(@Http.HttpServerResponse::text("slow"))
    })
  let options = @Http.HttpServerOptions::new(
    max_connections=Some(16),
    header_read_timeout=Some(@Concurrent.Duration::millis(300L)),
    graceful_shutdown_timeout=@Concurrent.Duration::seconds(2L),
  )
  let modes = soak_modes(200, 4, 7)
  let ok : Ref[Int32] = { val: 0, }
  let shutdown_started : Ref[Int64] = { val: 0L, }
  let out = @async.with_timeout(60000, () => {
    @Http.HttpServer::with_live(router.to_http_app(), options~, async fn(addr) {
      let base = addr.url()
      let client = @Http.HttpClient::live()
      let gate = @async.Semaphore(24)
      @async.with_task_group(tg => {
        for i in 0..<200 {
          let mode = modes[i]
          gate.acquire()
          tg.spawn_bg(allow_failure=true, () => {
            defer gate.release()
            match mode {
              0 =>
                // a complete request
                if client.get("\{base}/fast/\{i}") is Success(r) &&
                  r.text() is Success(body) &&
                  body == i.to_string() {
                  ok.val = ok.val + 1
                }
              1 => {
                // a partial head, then the client goes away
                let c = @socket.Tcp::connect(
                  @socket.Addr::parse("127.0.0.1:\{addr.port}"),
                )
                defer c.close()
                c.write(b"GET /fast/x HTTP/1.1\r\nHost: x\r\n"[:])
              }
              2 =>
                // cancelled while the handler runs
                ignore(
                  @async.with_timeout_opt(20, () => {
                    ignore(client.get("\{base}/slow"))
                  }),
                )
              _ => {
                // connect and close without a byte
                let c = @socket.Tcp::connect(
                  @socket.Addr::parse("127.0.0.1:\{addr.port}"),
                )
                c.close()
              }
            }
          })
        }
      })
      // every abandoned handler finishes
      for _ in 0..<250 {
        if in_flight.val == 0 {
          break
        }
        @async.sleep(20)
      }
      assert_eq(in_flight.val, 0)
      // all 16 slots are free again: 32 sequential requests are served
      for i in 0..<32 {
        let r = client.get("\{base}/fast/\{i}")
        guard r is Success(resp) && resp.status == 200 else {
          fail("request \{i} after the soak failed")
        }
      }
      shutdown_started.val = @async.now()
      Success(())
    })
  })
  assert_true(out is Success(_))
  // shutdown with nothing in flight is prompt
  assert_true(@async.now() - shutdown_started.val < 5000L)
  assert_eq(ok.val, modes.filter(m => m == 0).length())
  assert_true(served.val >= ok.val + 32)
}

///|
/// Deterministic pseudo-random client modes in `0..<kinds` (LCG from `seed`).
fn soak_modes(n : Int32, kinds : Int32, seed : Int32) -> Array[Int32] {
  let mut state = seed.reinterpret_as_uint()
  Array::makei(n, _ => {
    state = state * 1103515245U + 12345U
    ((state >> 16) % kinds.reinterpret_as_uint()).reinterpret_as_int()
  })
}
