///|
fn[A, E : @debug.Debug] rpc_live_expect_ok(
  out : @Concurrent.Outcome[A, E],
) -> A raise {
  match out {
    Success(v) => v
    _ =>
      fail(
        "expected Success outcome in rpc_live_test, got \{@debug.to_string(out.to_cause())}",
      )
  }
}

///|
fn[A, E] rpc_live_expect_err(out : @Concurrent.Outcome[A, E]) -> E raise {
  match out {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure outcome in rpc_live_test")
  }
}

///|
async test "Rpc/live TCP loopback: unary, streaming, middleware error on Never RPC, mid-stream cancel" {
  let add_rpc = @Rpc.Rpc::make(
    "LiveAdd",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let seq_rpc = @Rpc.Rpc::make_stream(
    "LiveSeq",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let auth_mw = @Rpc.RpcMiddleware::require_header(
    name="LiveAuth",
    header_name="x-api-key",
    error_schema=@Schema.Schema::string(),
    on_missing=() => "missing-api-key",
    validate=v => if v == "valid-key" { Ok(()) } else { Err("bad-api-key") },
  )
  let never_auth_rpc : @Rpc.Rpc[String, String, Unit] = @Rpc.Rpc::make(
    "LiveProtected",
    payload=@Schema.Schema::string(),
    success=@Schema.Schema::string(),
    error=@Schema.Schema::never(),
  ).middleware(auth_mw)
  let infinite_rpc = @Rpc.Rpc::make_stream(
    "LiveInfinite",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )

  let produced : Ref[Int32] = { val: 0, }
  let group = @Rpc.RpcGroup::empty()
    .add(add_rpc)
    .add(seq_rpc)
    .add(never_auth_rpc)
    .add(infinite_rpc)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(add_rpc, (n, ctx) => {
      if n < 0 {
        Failure("negative:\{n}")
      } else {
        let bonus = match ctx.header("x-bonus") {
          Some("10") => 10
          _ => 0
        }
        Success(n + bonus)
      }
    })
    .handle_stream(seq_rpc, (count, _ctx) => {
      @Stream.Stream::range(1, count + 1, chunk_size=2)
    })
    .handle(never_auth_rpc, (name, _ctx) => Success("welcome:\{name}"))
    .handle_stream(infinite_rpc, (start, _ctx) => {
      let cur : Ref[Int32] = { val: start, }
      @Stream.Stream::from_pull((_scope, _tg) => {
        @Stream.Pull::new(async fn() {
          // Paced (not a busy producer): an unpaced stream can fill the socket
          // send buffer under load, and a server write cancelled while blocked
          // on a full buffer closes the whole connection (see report).
          @async.sleep(1)
          let v = cur.val
          cur.val = v + 1
          produced.val = produced.val + 1
          Emit([v])
        })
      })
    })

  let sock_server = rpc_live_expect_ok(
    @Net.SocketServer::listen(host="127.0.0.1", port=0),
  )
  let listen_addr = sock_server.address()
  let server_scope = @Async.AsyncScope::new()
  let client_scope = @Async.AsyncScope::new()

  @async.with_task_group(tg => {
    let server_proto = @Rpc.RpcServer::make_protocol_socket_server(
      socket_server=sock_server,
      tg~,
      serialization=@Rpc.RpcSerialization::ndjson(),
      scope=server_scope,
    )
    let _server = @Rpc.RpcServer::make(group, handlers, server_proto, tg)

    let client_sock = rpc_live_expect_ok(
      @Net.Socket::connect(
        listen_addr.host,
        listen_addr.port,
        scope=client_scope,
      ),
    )
    let client_proto = @Rpc.RpcClient::make_protocol_socket(
      socket=client_sock,
      tg~,
      serialization=@Rpc.RpcSerialization::ndjson(),
      scope=client_scope,
    )
    let client = @Rpc.RpcClient::make(client_proto)

    // 1. Ping + unary RPC success + typed RPC error
    rpc_live_expect_ok(client.ping())
    let sum = rpc_live_expect_ok(
      client.call(
        add_rpc,
        32,
        headers=@Http.Headers::from_input([("x-bonus", "10")][:]),
      ),
    )
    assert_eq(sum, 42)
    let neg_err = rpc_live_expect_err(client.call(add_rpc, -7))
    assert_eq(neg_err, @Rpc.RpcCallError::RpcError("negative:-7"))

    // 2. Streaming RPC over real TCP
    let items = rpc_live_expect_ok(client.call_stream(seq_rpc, 5).run_collect())
    assert_eq(items, [1, 2, 3, 4, 5])

    // 3. Middleware error on Never-error RPC (missing header -> MiddlewareError; valid header -> Success)
    let mw_err = rpc_live_expect_err(client.call(never_auth_rpc, "alice"))
    assert_true(mw_err.is_middleware_error())
    assert_eq(
      mw_err.decode_middleware_error(@Schema.Schema::string()),
      Some(Ok("missing-api-key")),
    )
    let authed_ok = rpc_live_expect_ok(
      client.call(
        never_auth_rpc,
        "alice",
        headers=@Http.Headers::from_input([("x-api-key", "valid-key")][:]),
      ),
    )
    assert_eq(authed_ok, "welcome:alice")

    // 4. Mid-stream cancellation over live TCP (take(3) cancels server stream cleanly)
    let first3 = rpc_live_expect_ok(
      client.call_stream(infinite_rpc, 100).take(3).run_collect(),
    )
    assert_eq(first3, [100, 101, 102])
    // Connection stays healthy after mid-stream cancellation
    let after_cancel = rpc_live_expect_ok(client.call(add_rpc, 5))
    assert_eq(after_cancel, 5)
    // the server stream is really stopped: a live one would emit ~1/ms
    let snap = produced.val
    let _ = @async.handle_cancellation(() => @async.sleep(200))
    assert_true(produced.val - snap < 20)

    client.close()
    let _ = client_scope.close_sequential(Succeeded, 2000)
    let _ = server_scope.close_sequential(Succeeded, 2000)
  })
}

///|
async test "Rpc/live HTTP loopback: NDJSON & SchemaBinary codecs + streaming + automatic batching" {
  let square_rpc = @Rpc.Rpc::make(
    "LiveSquare",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let range_rpc = @Rpc.Rpc::make_stream(
    "LiveRange",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
  let group = @Rpc.RpcGroup::empty().add(square_rpc).add(range_rpc)
  let handlers = @Rpc.RpcHandlers::empty()
    .handle(square_rpc, (n, _ctx) => {
      if n < 0 {
        Failure("neg:\{n}")
      } else {
        Success(n * n)
      }
    })
    .handle_stream(range_rpc, (n, _ctx) => {
      @Stream.Stream::range(1, n + 1, chunk_size=2)
    })

  let router = @Rpc.RpcServer::to_http_router(
    group,
    handlers,
    path="/rpc-ndjson",
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
  let router = @Rpc.RpcServer::to_http_router(
    group,
    handlers,
    path="/rpc-bin",
    router~,
    serialization=@Rpc.RpcSerialization::schema_binary(),
  )

  let server_outcome = @Http.HttpServer::with_live(
    router.to_http_app(),
    host="127.0.0.1",
    port=0,
    async fn(addr) {
      let base = addr.url()

      // 1. Live HTTP NDJSON codec + batched concurrent requests
      let nd_http_calls : Ref[Int32] = { val: 0, }
      let nd_http = @Http.HttpClient::live().tap_request(_req => {
        nd_http_calls.val = nd_http_calls.val + 1
      })
      let nd_proto = @Rpc.RpcClient::make_protocol_http(
        url="\{base}/rpc-ndjson",
        http_client=nd_http,
        serialization=@Rpc.RpcSerialization::ndjson(),
        batch_window_ms=0,
        batch_max_size=16,
      )
      let nd_client = @Rpc.RpcClient::make(nd_proto)
      let nd_batch : @Concurrent.Outcome[
        (
          @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
          @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
          @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
        ),
        Unit,
      ] = @Async.all3(
        async fn() { Success(nd_client.call(square_rpc, 4)) },
        async fn() { Success(nd_client.call(square_rpc, -3)) },
        async fn() { Success(nd_client.call(square_rpc, 6)) },
      )
      let (n1, n2, n3) = rpc_live_expect_ok(nd_batch)
      assert_eq(n1, Success(16))
      assert_eq(n2, Failure(@Rpc.RpcCallError::RpcError("neg:-3")))
      assert_eq(n3, Success(36))
      assert_eq(nd_http_calls.val, 1)

      let nd_stream = rpc_live_expect_ok(
        nd_client.call_stream(range_rpc, 4).run_collect(),
      )
      assert_eq(nd_stream, [1, 2, 3, 4])

      // 2. Live HTTP SchemaBinary codec + batched concurrent requests + streaming
      let bin_http_calls : Ref[Int32] = { val: 0, }
      let bin_http = @Http.HttpClient::live().tap_request(_req => {
        bin_http_calls.val = bin_http_calls.val + 1
      })
      let bin_proto = @Rpc.RpcClient::make_protocol_http(
        url="\{base}/rpc-bin",
        http_client=bin_http,
        serialization=@Rpc.RpcSerialization::schema_binary(),
        batch_window_ms=0,
        batch_max_size=16,
      )
      let bin_client = @Rpc.RpcClient::make(bin_proto)
      let bin_batch : @Concurrent.Outcome[
        (
          @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
          @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
          @Concurrent.Outcome[Int32, @Rpc.RpcCallError[String]],
        ),
        Unit,
      ] = @Async.all3(
        async fn() { Success(bin_client.call(square_rpc, 7)) },
        async fn() { Success(bin_client.call(square_rpc, -9)) },
        async fn() { Success(bin_client.call(square_rpc, 8)) },
      )
      let (b1, b2, b3) = rpc_live_expect_ok(bin_batch)
      assert_eq(b1, Success(49))
      assert_eq(b2, Failure(@Rpc.RpcCallError::RpcError("neg:-9")))
      assert_eq(b3, Success(64))
      assert_eq(bin_http_calls.val, 1)

      let bin_stream = rpc_live_expect_ok(
        bin_client.call_stream(range_rpc, 5).run_collect(),
      )
      assert_eq(bin_stream, [1, 2, 3, 4, 5])

      Success(())
    },
  )
  assert_true(server_outcome is Success(_))
}
