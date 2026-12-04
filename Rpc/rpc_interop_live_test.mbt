// Native live interop with Effect itself: Effect's RpcServer and RpcClient
// run in Node (the sibling mbt-effect checkout, or EFFECT_DIR pointing at its
// node_modules/effect) and talk to ours over HTTP and WebSocket with the json,
// ndjson, jsonRpc, ndJsonRpc and schemaBinary (RpcSerialization.
// layerSchemaBinary) serializations, in both directions. Real sockets on
// 127.0.0.1 with ephemeral ports; every wait is bounded. When node or Effect
// is not available the tests print a note and pass without running.

///|
/// Effect RpcServer: one node process serving the Double / Count / Boom group
/// on POST /http/<serialization> and GET /websocket/<serialization>.
let effect_rpc_server_js : String =
  #|import { Effect, Layer, Schema, Stream } from "effect"
  #|import { Rpc, RpcGroup, RpcServer, RpcSerialization } from "effect/rpc"
  #|import { HttpRouter, HttpServer } from "effect/http"
  #|import * as NodeHttpServer from "@effect/platform-node/NodeHttpServer"
  #|import { createServer } from "node:http"
  #|const out = (v) => process.stdout.write(JSON.stringify(v) + "\n")
  #|setTimeout(() => { out({ timeout: true }); process.exit(3) }, 60000).unref()
  #|process.stdin.on("end", () => process.exit(0)); process.stdin.on("error", () => process.exit(0)); process.stdin.resume()
  #|const Group = RpcGroup.make(
  #|  Rpc.make("Double", { payload: Schema.Int, success: Schema.Int, error: Schema.String }),
  #|  Rpc.make("Count", { payload: Schema.Int, success: Schema.Int, error: Schema.String, stream: true }),
  #|  Rpc.make("Boom", { payload: Schema.Int, success: Schema.Int })
  #|)
  #|const Handlers = Group.toLayer({
  #|  Double: (n) => n < 0 ? Effect.fail("neg:" + n) : Effect.succeed(n * 2),
  #|  Count: (n) => n < 0 ? Stream.fail("bad-count:" + n) : Stream.range(1, n),
  #|  Boom: () => Effect.die(new Error("kaboom"))
  #|})
  #|const serializations = { json: RpcSerialization.layerJson, ndjson: RpcSerialization.layerNdjson, jsonRpc: RpcSerialization.layerJsonRpc(), ndJsonRpc: RpcSerialization.layerNdJsonRpc(), schemaBinary: RpcSerialization.layerSchemaBinary() }
  #|const routes = []
  #|for (const protocol of ["http", "websocket"]) {
  #|  for (const [name, ser] of Object.entries(serializations)) {
  #|    routes.push(RpcServer.layerHttp({ group: Group, path: "/" + protocol + "/" + name, protocol }).pipe(Layer.provide(ser)))
  #|  }
  #|}
  #|const Announce = Layer.effectDiscard(Effect.gen(function*() {
  #|  const server = yield* HttpServer.HttpServer
  #|  out({ port: server.address.port })
  #|}))
  #|const Main = HttpRouter.serve(Layer.mergeAll(...routes).pipe(Layer.provide(Handlers)), { disableLogger: true, disableListenLog: true }).pipe(
  #|  Layer.merge(Announce),
  #|  Layer.provide(NodeHttpServer.layer(createServer, { port: 0, host: "127.0.0.1" }))
  #|)
  #|Layer.launch(Main).pipe(Effect.runFork)

///|
/// Effect RpcClient: runs the same calls against /http/<s> and
/// /websocket/<s> of RPC_BASE and prints one summary line per case.
let effect_rpc_client_js : String =
  #|import { Cause, Effect, Exit, Layer, Schema, Stream } from "effect"
  #|import { Rpc, RpcClient, RpcGroup, RpcSerialization } from "effect/rpc"
  #|import { FetchHttpClient } from "effect/http"
  #|import { Socket } from "effect/socket"
  #|const out = (v) => process.stdout.write(JSON.stringify(v) + "\n")
  #|setTimeout(() => { out({ timeout: true }); process.exit(3) }, 60000).unref()
  #|out({ started: true })
  #|const Group = RpcGroup.make(
  #|  Rpc.make("Double", { payload: Schema.Int, success: Schema.Int, error: Schema.String }),
  #|  Rpc.make("Count", { payload: Schema.Int, success: Schema.Int, error: Schema.String, stream: true }),
  #|  Rpc.make("Boom", { payload: Schema.Int, success: Schema.Int })
  #|)
  #|const serializations = { json: RpcSerialization.layerJson, ndjson: RpcSerialization.layerNdjson, jsonRpc: RpcSerialization.layerJsonRpc(), ndJsonRpc: RpcSerialization.layerNdJsonRpc(), schemaBinary: RpcSerialization.layerSchemaBinary() }
  #|const defect = (d) => d instanceof Error ? { name: d.name, message: d.message } : d
  #|const show = (exit) => {
  #|  if (Exit.isSuccess(exit)) return { ok: exit.value }
  #|  const failure = exit.cause.reasons.find(Cause.isFailReason)
  #|  if (failure) return { fail: failure.error }
  #|  const die = exit.cause.reasons.find(Cause.isDieReason)
  #|  if (die) return { die: defect(die.defect) }
  #|  return { interrupted: true }
  #|}
  #|const base = process.env.RPC_BASE
  #|const protocols = (process.env.RPC_PROTOCOLS ?? "http,websocket").split(",")
  #|for (const protocol of protocols) {
  #|  for (const [name, ser] of Object.entries(serializations)) {
  #|    // effectWebsocket: RpcServer::to_http_effect_websocket mounted on GET /effect/<s>
  #|    const wsPath = protocol === "effectWebsocket" ? "/effect/" : "/websocket/"
  #|    const proto = protocol === "http"
  #|      ? RpcClient.layerProtocolHttp({ url: "http://" + base + "/http/" + name }).pipe(Layer.provide(FetchHttpClient.layer))
  #|      : RpcClient.layerProtocolSocket({ retryTransientErrors: false }).pipe(
  #|          Layer.provide(Socket.layerWebSocket("ws://" + base + wsPath + name)),
  #|          Layer.provide(Socket.layerWebSocketConstructorGlobal))
  #|    const program = Effect.gen(function*() {
  #|      const client = yield* RpcClient.make(Group)
  #|      const double = show(yield* Effect.exit(client.Double(21)))
  #|      const failure = show(yield* Effect.exit(client.Double(-3)))
  #|      const stream = show(yield* Effect.exit(Stream.runCollect(client.Count(4))))
  #|      const streamFailure = show(yield* Effect.exit(Stream.runCollect(client.Count(-1))))
  #|      const boom = show(yield* Effect.exit(client.Boom(1)))
  #|      return { case: protocol + "/" + name, double, failure, stream, streamFailure, boom }
  #|    }).pipe(Effect.scoped, Effect.provide(proto), Effect.provide(ser), Effect.timeout("15 seconds"))
  #|    const exit = await Effect.runPromise(Effect.exit(program))
  #|    out(Exit.isSuccess(exit) ? exit.value : { case: protocol + "/" + name, error: String(Cause.squash(exit.cause)) })
  #|  }
  #|}
  #|out({ done: true })
  #|process.exit(0)

///|
// Schema.Int mirrors our Schema::int() (SchemaBinary's int layout).
let interop_serialization_names : Array[String] = [
  "json", "ndjson", "jsonRpc", "ndJsonRpc", "schemaBinary",
]

///|
fn interop_serialization(name : String) -> @Rpc.RpcSerialization {
  match name {
    "json" => @Rpc.RpcSerialization::json()
    "ndjson" => @Rpc.RpcSerialization::ndjson()
    "jsonRpc" => @Rpc.RpcSerialization::json_rpc()
    "schemaBinary" => @Rpc.RpcSerialization::schema_binary()
    _ => @Rpc.RpcSerialization::nd_json_rpc()
  }
}

///|
fn interop_double_rpc() -> @Rpc.Rpc[Int32, Int32, String] {
  @Rpc.Rpc::make(
    "Double",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
}

///|
fn interop_count_rpc() -> @Rpc.Rpc[Int32, Int32, String] {
  @Rpc.Rpc::make_stream(
    "Count",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::string(),
  )
}

///|
fn interop_boom_rpc() -> @Rpc.Rpc[Int32, Int32, String] {
  @Rpc.Rpc::make(
    "Boom",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::int(),
    error=@Schema.Schema::never(),
  )
}

///|
fn interop_group() -> @Rpc.RpcGroup {
  @Rpc.RpcGroup::empty()
  .add(interop_double_rpc())
  .add(interop_count_rpc())
  .add(interop_boom_rpc())
}

///|
/// The handlers of the Effect server script, in MoonBit.
fn interop_handlers() -> @Rpc.RpcHandlers {
  @Rpc.RpcHandlers::empty()
  .handle(interop_double_rpc(), (n, _ctx) => {
    if n < 0 {
      Failure("neg:\{n}")
    } else {
      Success(n * 2)
    }
  })
  .handle_stream(interop_count_rpc(), (n, _ctx) => {
    if n < 0 {
      @Stream.Stream::fail("bad-count:\{n}")
    } else {
      @Stream.Stream::range(1, n + 1)
    }
  })
  .handle(interop_boom_rpc(), (_n, _ctx) => {
    Defect({ message: "kaboom", location: "interop Boom", })
  })
}

///|
/// Summarise an outcome the way the Effect client script summarises an Exit.
fn[A : ToJson] interop_show(
  out : @Concurrent.Outcome[A, @Rpc.RpcCallError[String]],
) -> Json {
  match out {
    Success(v) => { "ok": v.to_json() }
    Failure(RpcError(e)) | FailureWithCleanup(RpcError(e), _) =>
      { "fail": Json::string(e) }
    Failure(other) | FailureWithCleanup(other, _) =>
      { "clientError": Json::string(@debug.to_string(other)) }
    Defect(d) =>
      { "die": { "name": "Error", "message": Json::string(d.message) } }
    Interrupted(_) | InterruptedWithCleanup(_, _) => { "interrupted": true }
  }
}

///|
/// The summary line every case must produce (Effect against Effect prints
/// exactly this).
fn interop_expected(case_name : String) -> Json {
  {
    "case": Json::string(case_name),
    "double": { "ok": 42 },
    "failure": { "fail": "neg:-3" },
    "stream": { "ok": [1, 2, 3, 4] },
    "streamFailure": { "fail": "bad-count:-1" },
    "boom": { "die": { "name": "Error", "message": "kaboom" } },
  }
}

///|
async fn interop_run_calls(client : @Rpc.RpcClient, case_name : String) -> Json {
  let double = interop_show(client.call(interop_double_rpc(), 21))
  let failure = interop_show(client.call(interop_double_rpc(), -3))
  let stream = interop_show(
    client.call_stream(interop_count_rpc(), 4).run_collect(),
  )
  let stream_failure = interop_show(
    client.call_stream(interop_count_rpc(), -1).run_collect(),
  )
  // Effect's server treats a handler defect as fatal for the client (no
  // disableFatalDefects), so Boom goes last.
  let boom = interop_show(client.call(interop_boom_rpc(), 1))
  {
    "case": Json::string(case_name),
    "double": double,
    "failure": failure,
    "stream": stream,
    "streamFailure": stream_failure,
    "boom": boom,
  }
}

///|
async test "interop: our RpcClient -> Effect RpcServer (node), HTTP and WebSocket" {
  @async.with_task_group(g => {
    let lines = interop_spawn_node(g, effect_rpc_server_js)
    guard interop_next_json(lines) is Some(first) else {
      fail("node produced no output")
    }
    if interop_skip_reason(first) is Some(why) {
      println("skipped Rpc interop with Effect: \{why}")
      return
    }
    guard first is Object({ "port": Number(port, ..), .. }) else {
      fail("unexpected first line \{first.stringify()}")
    }
    let base = "127.0.0.1:\{port.to_int()}"
    for protocol in ["http", "websocket"] {
      for name in interop_serialization_names {
        let case_name = "\{protocol}/\{name}"
        let serialization = interop_serialization(name)
        let result = @async.with_timeout_opt(20000, () => {
          let proto = if protocol == "http" {
            @Rpc.RpcClient::make_protocol_http(
              url="http://\{base}/http/\{name}",
              http_client=@Http.HttpClient::live(),
              serialization~,
            )
          } else {
            guard @Net.WebSocketConn::connect(
                "ws://\{base}/websocket/\{name}",
                group=g,
                timeout=@Concurrent.Duration::seconds(10L),
              )
              is Success(conn) else {
              fail("\{case_name}: websocket connect failed")
            }
            @Rpc.RpcClient::make_protocol_websocket(conn~, tg=g, serialization~)
          }
          let client = @Rpc.RpcClient::make(proto)
          let summary = interop_run_calls(client, case_name)
          client.close()
          summary
        })
        let got = match result {
          Some(j) => j
          None => { "case": Json::string(case_name), "timeout": true }
        }
        assert_eq(got.stringify(), interop_expected(case_name).stringify())
      }
    }
  })
}

///|
async test "interop: Effect RpcClient (node) -> our RpcServer, HTTP, WebSocket and to_http_effect_websocket" {
  let group = interop_group()
  let handlers = interop_handlers()
  let failure : Ref[String?] = { val: None, }
  @async.with_task_group(tg => {
    let mut router = @Http.HttpRouter::empty()
    for name in interop_serialization_names {
      let serialization = interop_serialization(name)
      router = @Rpc.RpcServer::to_http_router(
        group,
        handlers,
        path="/http/\{name}",
        router~,
        serialization~,
      )
      let (protocol, ws_router) = @Rpc.RpcServer::make_protocol_websocket(
        path="/websocket/\{name}",
        router~,
        serialization~,
      )
      router = ws_router
      ignore(@Rpc.RpcServer::make(group, handlers, protocol, tg))
      router = router.get(
        "/effect/\{name}",
        @Rpc.RpcServer::to_http_effect_websocket(
          group,
          handlers,
          tg,
          serialization~,
        ),
      )
    }
    let outcome = @Http.HttpServer::with_live(
      router.to_http_app(),
      host="127.0.0.1",
      port=0,
      async fn(addr) {
        let run = async fn() {
          @async.with_task_group(g => {
            let lines = interop_spawn_node(g, effect_rpc_client_js, env=[
              ("RPC_BASE", "127.0.0.1:\{addr.port}"),
              ("RPC_PROTOCOLS", "http,websocket,effectWebsocket"),
            ])
            guard interop_next_json(lines) is Some(first) else {
              fail("node produced no output")
            }
            if interop_skip_reason(first) is Some(why) {
              println("skipped Rpc interop with Effect: \{why}")
              return
            }
            let got : Array[String] = []
            for ;; {
              match interop_next_json(lines) {
                Some(Object({ "done": True, .. })) => break
                Some(Object({ "case": String(_), .. }) as j) =>
                  got.push(j.stringify())
                Some(j) => fail("unexpected line \{j.stringify()}")
                None =>
                  fail("node did not finish (got \{@debug.to_string(got)})")
              }
            }
            let expected : Array[String] = []
            for protocol in ["http", "websocket", "effectWebsocket"] {
              for name in interop_serialization_names {
                expected.push(
                  interop_expected("\{protocol}/\{name}").stringify(),
                )
              }
            }
            assert_eq(got, expected)
          })
        }
        run() catch {
          e => failure.val = Some(e.to_string())
        }
        Success(())
      },
    )
    guard outcome is Success(_) else { fail("live server failed") }
  })
  assert_eq(failure.val, None)
}

///|
async test "websocket loopback: our RpcClient <-> our RpcServer for every serialization" {
  let group = interop_group()
  let handlers = interop_handlers()
  let results : Array[String] = []
  @async.with_task_group(tg => {
    let mut router = @Http.HttpRouter::empty()
    for name in interop_serialization_names {
      let (protocol, ws_router) = @Rpc.RpcServer::make_protocol_websocket(
        path="/websocket/\{name}",
        router~,
        serialization=interop_serialization(name),
      )
      router = ws_router
      ignore(@Rpc.RpcServer::make(group, handlers, protocol, tg))
    }
    let outcome = @Http.HttpServer::with_live(
      router.to_http_app(),
      host="127.0.0.1",
      port=0,
      async fn(addr) {
        for name in interop_serialization_names {
          let case_name = "websocket/\{name}"
          let summary : Ref[Json] = {
            val: { "case": Json::string(case_name), "timeout": true },
          }
          @async.with_timeout(20000, () => {
            @async.with_task_group(g => {
              guard @Net.WebSocketConn::connect(
                  "ws://127.0.0.1:\{addr.port}/websocket/\{name}",
                  group=g,
                  timeout=@Concurrent.Duration::seconds(10L),
                )
                is Success(conn) else {
                fail("\{case_name}: websocket connect failed")
              }
              let client = @Rpc.RpcClient::make(
                @Rpc.RpcClient::make_protocol_websocket(
                  conn~,
                  tg=g,
                  serialization=interop_serialization(name),
                ),
              )
              summary.val = interop_run_calls(client, case_name)
              client.close()
            })
          }) catch {
            e =>
              summary.val = {
                "case": Json::string(case_name),
                "error": Json::string(e.to_string()),
              }
          }
          let got = summary.val
          results.push(got.stringify())
        }
        Success(())
      },
    )
    guard outcome is Success(_) else {
      fail("websocket loopback server failed")
    }
  })
  let expected = interop_serialization_names.map(name => {
    interop_expected("websocket/\{name}").stringify()
  })
  assert_eq(results, expected)
}

///|
/// Our client over WebSocket against `router` served on an ephemeral port,
/// for each serialization; the summaries per case.
async fn interop_websocket_loopback(
  router : @Http.HttpRouter,
  names : Array[String],
  path_of : (String) -> String,
) -> Array[String] {
  let results : Array[String] = []
  let outcome = @Http.HttpServer::with_live(
    router.to_http_app(),
    host="127.0.0.1",
    port=0,
    async fn(addr) {
      for name in names {
        let case_name = "websocket/\{name}"
        let summary : Ref[Json] = {
          val: { "case": Json::string(case_name), "timeout": true },
        }
        @async.with_timeout(20000, () => {
          @async.with_task_group(g => {
            guard @Net.WebSocketConn::connect(
                "ws://127.0.0.1:\{addr.port}\{path_of(name)}",
                group=g,
                timeout=@Concurrent.Duration::seconds(10L),
              )
              is Success(conn) else {
              fail("\{case_name}: websocket connect failed")
            }
            let client = @Rpc.RpcClient::make(
              @Rpc.RpcClient::make_protocol_websocket(
                conn~,
                tg=g,
                serialization=interop_serialization(name),
              ),
            )
            summary.val = interop_run_calls(client, case_name)
            client.close()
          })
        }) catch {
          e =>
            summary.val = {
              "case": Json::string(case_name),
              "error": Json::string(e.to_string()),
            }
        }
        results.push(summary.val.stringify())
      }
      Success(())
    },
  )
  guard outcome is Success(_) else { fail("websocket loopback server failed") }
  results
}

///|
async test "websocket loopback: RpcServer::to_http_effect_websocket mounted as a GET route" {
  let expected = interop_serialization_names.map(name => {
    interop_expected("websocket/\{name}").stringify()
  })
  @async.with_task_group(tg => {
    let mut router = @Http.HttpRouter::empty()
    for name in interop_serialization_names {
      router = router.get(
        "/effect/\{name}",
        @Rpc.RpcServer::to_http_effect_websocket(
          interop_group(),
          interop_handlers(),
          tg,
          serialization=interop_serialization(name),
        ),
      )
    }
    let got = interop_websocket_loopback(router, interop_serialization_names, name => {
      "/effect/\{name}"
    })
    assert_eq(got, expected)
  })
}

///|
async test "websocket loopback: RpcServer::layer_protocol_websocket from Layer.Context" {
  @async.with_task_group(tg => {
    // The serialization comes from RpcSerialization::tag(), the base router
    // from @Http.HttpRouter::tag() (here already holding another route).
    let base_router = @Http.HttpRouter::empty().get("/health", _ => {
      Success(@Http.HttpServerResponse::text("ok"))
    })
    let layer : @Layer.Layer[String] = @Rpc.RpcServer::layer_protocol_websocket(
      path="/layer",
    ).provide(
      @Rpc.RpcSerialization::layer_schema_binary().merge(
        @Layer.Layer::succeed(@Http.HttpRouter::tag(), base_router),
      ),
    )
    let (out, _) = @Layer.with_layer(layer, async fn(ctx) {
      guard ctx.get(@Rpc.RpcServerProtocol::tag()) is Some(protocol) else {
        return Failure("missing RpcServerProtocol")
      }
      guard ctx.get(@Http.HttpRouter::tag()) is Some(router) else {
        return Failure("missing HttpRouter")
      }
      ignore(
        @Rpc.RpcServer::make(interop_group(), interop_handlers(), protocol, tg),
      )
      let got = interop_websocket_loopback(router, ["schemaBinary"], _ => {
        "/layer"
      }) catch {
        e => return Failure(e.to_string())
      }
      Success(got)
    })
    guard out is Success(got) else { fail("layer failed: \{out}") }
    assert_eq(got, [interop_expected("websocket/schemaBinary").stringify()])
  })
}
