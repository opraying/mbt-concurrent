///|
fn w16_echo_rpc() -> @Rpc.Rpc[String, String, String] {
  @Rpc.Rpc::make(
    "W16Echo",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::string(),
  )
}

///|
fn w16_stream_rpc() -> @Rpc.Rpc[Int32, Int32, String] {
  @Rpc.Rpc::make_stream(
    "W16Stream",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
}

///|
fn w16_client_stream_rpc() -> @Rpc.Rpc[Int32, Int32, String] {
  @Rpc.Rpc::make(
    "W16ClientStream",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
}

///|
fn w16_group() -> @Rpc.RpcGroup {
  @Rpc.RpcGroup::empty()
  .add(w16_echo_rpc())
  .add(w16_stream_rpc())
  .add(w16_client_stream_rpc())
}

///|
async test "wave16: HTTP RPC unary propagates Interrupted instead of Failure(disconnected)" {
  let echo_rpc = w16_echo_rpc()
  let http_client = @Http.HttpClient::make((_req, _scope) => {
    Interrupted(UserRequested("mock http cancelled"))
  })
  let proto = @Rpc.RpcClient::make_protocol_http(
    url="http://rpc.test/rpc",
    http_client~,
    serialization=@Rpc.RpcSerialization::json(),
    batch_max_size=1,
  )
  let client = @Rpc.RpcClient::make(proto)
  match client.call(echo_rpc, "hello") {
    Interrupted(_) | InterruptedWithCleanup(_, _) => ()
    other => fail("expected Interrupted, got \{other.map(_ => ())}")
  }
}

///|
async test "wave16: HTTP RPC streaming propagates Interrupted from response stream" {
  let stream_rpc = w16_stream_rpc()
  let http_client = @Http.HttpClient::make((req, _scope) => {
    let interrupted_stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_pull(fn(
        _scope,
        _tg,
      ) {
        @Stream.Pull::halt(
          @Concurrent.Cause::interrupt(
            UserRequested("mock http stream cancelled"),
          ),
        )
      },
    )
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        body=@Http.HttpBody::stream(interrupted_stream),
      ),
    )
  })
  let proto = @Rpc.RpcClient::make_protocol_http(
    url="http://rpc.test/rpc",
    http_client~,
    serialization=@Rpc.RpcSerialization::ndjson(),
    batch_max_size=1,
  )
  let client = @Rpc.RpcClient::make(proto)
  match client.call_stream(stream_rpc, 5).run_collect() {
    Interrupted(_) | InterruptedWithCleanup(_, _) => ()
    other =>
      fail(
        "expected Interrupted from cancelled stream, got \{other.map(_ => ())}",
      )
  }
}

///|
async test "wave16: HTTP RPC batch flusher cancellation does not hang queued or subsequent callers" {
  let echo_rpc = w16_echo_rpc()
  let group = w16_group()
  let handlers = @Rpc.RpcHandlers::empty().handle(echo_rpc, (s, _ctx) => {
    Success("echo:\{s}")
  })
  let client = @Rpc.RpcTest::make_http_client(
    group,
    handlers,
    serialization=@Rpc.RpcSerialization::ndjson(),
    batch_window_ms=60,
    batch_max_size=8,
  )
  @async.with_task_group(tg => {
    let fiber_a : @Async.Fiber[String, Unit] = @Async.Fiber::fork(tg, async fn() {
      match client.call(echo_rpc, "a") {
        Success(v) => @Concurrent.Exit::succeed("ok:\{v}")
        Interrupted(_) | InterruptedWithCleanup(_, _) =>
          @Concurrent.Exit::succeed("interrupted")
        Failure(_) | FailureWithCleanup(_, _) =>
          @Concurrent.Exit::succeed("failure")
        Defect(_) => @Concurrent.Exit::succeed("defect")
      }
    })
    ignore(@Async.sleep(@Concurrent.Duration::millis(5L)))
    let fiber_b : @Async.Fiber[String, Unit] = @Async.Fiber::fork(tg, async fn() {
      match client.call(echo_rpc, "b") {
        Success(v) => @Concurrent.Exit::succeed(v)
        other => @Concurrent.Exit::succeed("unexpected:\{other.map(_ => ())}")
      }
    })
    ignore(@Async.sleep(@Concurrent.Duration::millis(5L)))
    ignore(fiber_a.interrupt())
    let b_out = @Async.timeout(@Concurrent.Duration::seconds(2L), async fn() {
      match fiber_b.await_exit() {
        ExitSuccess(v) => Success(v)
        ExitFailure(_) => Failure("fiber_b failed")
      }
    })
    assert_eq(b_out, Success("echo:b"))
    let c_out = @Async.timeout(@Concurrent.Duration::seconds(2L), async fn() {
      match client.call(echo_rpc, "c") {
        Success(v) => Success(v)
        other => Failure("unexpected:\{other.map(_ => ())}")
      }
    })
    assert_eq(c_out, Success("echo:c"))
  })
}

///|
async test "wave16: RpcClient::call_stream reports overflow cleanly instead of silent frame drops" {
  let stream_rpc = w16_stream_rpc()
  let req_id_ref : Ref[@Rpc.RequestId?] = { val: None, }
  let (client, write_from_server) = @Rpc.RpcClient::make_no_serialization(on_from_client=msg => {
    match msg {
      Request(env) => req_id_ref.val = Some(env.id)
      _ => ()
    }
  })
  @async.with_task_group(tg => {
    let scope = @Async.AsyncScope::make()
    let pull = client.call_stream(stream_rpc, 1).to_pull(scope, tg)
    for _ in 0..<5 {
      ignore(@Async.yield_now())
    }
    guard req_id_ref.val is Some(req_id) else {
      fail("expected Request frame to be sent")
    }
    for i in 0..<300 {
      write_from_server(
        Chunk(request_id=req_id, values=[Json::number(i.to_double())]),
      )
    }
    let mut saw_overflow = false
    for _ in 0..<310 {
      match pull.next() {
        Emit(_) => ()
        End => break
        Halt(cause) => {
          match cause.find_fail() {
            Some(ClientError(err)) =>
              if err.message().contains("overflow") {
                saw_overflow = true
              }
            _ => ()
          }
          break
        }
      }
    }
    ignore(scope.close(Succeeded, 0))
    assert_true(saw_overflow)
  })
}

///|
async test "wave16: RpcServer client-streaming bounded queue handles early consumer exit cleanly" {
  let cs_rpc = w16_client_stream_rpc()
  let group = w16_group()
  let handlers = @Rpc.RpcHandlers::empty().handle_client_stream(cs_rpc, async fn(
    stream,
    _ctx,
  ) {
    match stream.take(2).run_collect() {
      Success(items) => {
        let mut sum = 0
        for x in items {
          sum = sum + x
        }
        Success(sum)
      }
      _ => Failure("stream failed")
    }
  })
  @async.with_task_group(tg => {
    let client = @Rpc.RpcTest::make_client(group, handlers, tg)
    let big : Array[Int32] = []
    for i in 1..<=400 {
      big.push(i)
    }
    let input : @Stream.Stream[Int32, Unit] = @Stream.Stream::from_array(big)
    let out = @Async.timeout(@Concurrent.Duration::seconds(3L), async fn() {
      match client.call_client_stream(cs_rpc, input) {
        Success(v) => Success(v)
        other => Failure("unexpected:\{other.map(_ => ())}")
      }
    })
    assert_eq(out, Success(3))
  })
}
