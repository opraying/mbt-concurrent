///|
async test "wave16: WebSocketConn::accept returns Interrupted when cancelled during handshake" {
  let (client_sock, server_sock) = @Net.Socket::pair()
  defer client_sock.close()
  defer server_sock.close()
  let opts = @Net.WebSocketOptions::new(
    keepalive_interval=None,
    random=@Crypto.SecureRandom::deterministic(seed=42UL),
  )
  @async.with_task_group(tg => {
    let accept_fiber : @Async.Fiber[String, Unit] = @Async.Fiber::fork(tg, async fn() {
      let out = @Net.WebSocketConn::accept(
        server_sock,
        tg,
        options=opts,
        timeout=@Concurrent.Duration::seconds(5L),
      )
      match out {
        Success(ws) => {
          ignore(ws.close())
          @Concurrent.Exit::succeed("success")
        }
        Failure(e) | FailureWithCleanup(e, _) =>
          @Concurrent.Exit::succeed("failure:\{e}")
        Interrupted(_) | InterruptedWithCleanup(_, _) =>
          @Concurrent.Exit::succeed("interrupted")
        Defect(d) => @Concurrent.Exit::succeed("defect:\{d.message}")
      }
    })
    // Yield so accept_fiber enters ws_read_head and blocks on server_sock.read().
    ignore(@Async.sleep(@Concurrent.Duration::millis(20L)))
    ignore(accept_fiber.interrupt())
    match accept_fiber.await_exit() {
      ExitSuccess(tag) => assert_eq(tag, "interrupted")
      ExitFailure(cause) => assert_true(cause.has_interrupts())
    }
  })
}

///|
async test "wave16: WebSocketConn::accept returns Failure(OpenError) on timeout" {
  let (client_sock, server_sock) = @Net.Socket::pair()
  defer client_sock.close()
  defer server_sock.close()
  let opts = @Net.WebSocketOptions::new(
    keepalive_interval=None,
    random=@Crypto.SecureRandom::deterministic(seed=43UL),
  )
  @async.with_task_group(tg => {
    let out = @Net.WebSocketConn::accept(
      server_sock,
      tg,
      options=opts,
      timeout=@Concurrent.Duration::millis(30L),
    )
    match out {
      Failure(OpenError(_)) => ()
      Success(ws) => {
        ignore(ws.close())
        fail("expected Failure(OpenError), got Success")
      }
      Failure(other) =>
        fail("expected Failure(OpenError), got Failure(\{other})")
      Interrupted(r) =>
        fail("expected Failure(OpenError), got Interrupted(\{r})")
      other => fail("expected Failure(OpenError), got \{other.map(_ => ())}")
    }
  })
}

///|
async test "wave16: empty 0-byte WebSocket messages respect receive buffer budget" {
  let empty_frame = @Net.WebSocketFrame::new(Text, b""[:]).encode()
  let reads : Ref[Int32] = { val: 0, }
  let total_frames = 10
  let closed : Ref[Bool] = { val: false, }
  let sock = @Net.Socket::make(
    read=() => {
      if closed.val {
        return Success(None)
      }
      if reads.val < total_frames {
        reads.val = reads.val + 1
        Success(Some(empty_frame))
      } else {
        Success(None)
      }
    },
    write=_ => Success(()),
    end=() => Success(()),
    close=() => closed.val = true,
    is_closed=() => closed.val,
  )
  let opts = @Net.WebSocketOptions::new(
    keepalive_interval=None,
    max_message_size=Some(3),
    random=@Crypto.SecureRandom::deterministic(seed=44UL),
  )
  @async.with_task_group(tg => {
    let ws = @Net.WebSocketConn::from_socket(
      sock,
      tg,
      role=Client,
      options=opts,
    )
    for _ in 0..<10 {
      ignore(@Async.yield_now())
    }
    // Reader may have buffered 3 messages and read 1 more waiting in deliver(),
    // so total socket reads must stay bounded (<= 4), never draining all 10 frames.
    assert_true(reads.val <= 4)
    let mut received = 0
    for _ in 0..<total_frames {
      match ws.recv() {
        Success(Some(Text(""))) => received = received + 1
        other => fail("expected empty Text message, got \{other.map(_ => ())}")
      }
    }
    assert_eq(received, total_frames)
    assert_eq(reads.val, total_frames)
    ignore(ws.close())
  })
}
