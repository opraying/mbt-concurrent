// Native live interop with Effect itself: Effect's DevToolsServer and
// DevTools.layer run in Node (the sibling mbt-effect checkout, or EFFECT_DIR
// pointing at its node_modules/effect). Real sockets on 127.0.0.1 with
// ephemeral ports; every wait is bounded. When node or Effect is not
// available the tests print a note and pass without running.

///|
let effect_server_js : String =
  #|import { Effect, Queue, Schema } from "effect"
  #|import { DevToolsServer, DevToolsSchema } from "effect/devtools"
  #|import { SocketServer } from "effect/socket"
  #|import * as NodeSocketServer from "@effect/platform-node/NodeSocketServer"
  #|const Req = Schema.toCodecJson(DevToolsSchema.Request)
  #|const out = (v) => process.stdout.write(JSON.stringify(v) + "\n")
  #|setTimeout(() => { out({ timeout: true }); process.exit(3) }, 20000).unref()
  #|const program = Effect.gen(function*() {
  #|  const server = yield* SocketServer.SocketServer
  #|  out({ port: server.address.port })
  #|  return yield* DevToolsServer.run((client) => Effect.gen(function*() {
  #|    yield* client.send({ _tag: "MetricsRequest" })
  #|    while (true) {
  #|      const req = yield* Queue.take(client.queue)
  #|      out({ request: Schema.encodeSync(Req)(req) })
  #|      if (req._tag === "Span" && req.name === "done" && req.status._tag === "Ended") {
  #|        out({ end: true })
  #|        process.exit(0)
  #|      }
  #|    }
  #|  }))
  #|}).pipe(Effect.provide(NodeSocketServer.layerWebSocket({ port: 0, host: "127.0.0.1" })))
  #|Effect.runFork(program)

///|
let effect_client_js : String =
  #|import { Effect, Metric } from "effect"
  #|import { DevTools } from "effect/devtools"
  #|const out = (v) => process.stdout.write(JSON.stringify(v) + "\n")
  #|setTimeout(() => { out({ timeout: true }); process.exit(3) }, 20000).unref()
  #|out({ started: true })
  #|const program = Effect.gen(function*() {
  #|  yield* Metric.update(Metric.counter("node_requests", { description: "from node" }), 3)
  #|  yield* Effect.log("hello").pipe(Effect.withSpan("node-child", { attributes: { n: 1 } }))
  #|  yield* Effect.fail("boom").pipe(Effect.withSpan("node-fail"), Effect.ignore)
  #|}).pipe(Effect.withSpan("node-root"))
  #|await Effect.runPromise(program.pipe(Effect.provide(DevTools.layer(process.env.DEVTOOLS_URL))))
  #|out({ done: true })

///|
async test "live: DevToolsServer::run on an ephemeral port with our client" {
  let names : Array[String] = []
  @async.with_task_group(g => {
    let bound : @State.Queue[Int32, Unit] = @State.Queue::bounded(1)
    let server = g.spawn(no_wait=true, allow_failure=true, () => {
      @DevTools.DevToolsServer::run(
        async fn(client) {
          for ;; {
            match client.take() {
              Some(Span(s)) => names.push(s.name)
              Some(_) => ()
              None => break
            }
          }
        },
        port=0,
        on_listen=addr => ignore(bound.try_offer(addr.port)),
      )
    })
    guard @async.with_timeout(20000, () => bound.take()) is Value(port) else {
      fail("server did not start")
    }
    let client = @DevTools.DevToolsClient::make(
      g,
      url="ws://127.0.0.1:\{port}",
      options=@DevTools.DevToolsClientOptions::new(
        startup_timeout=@Concurrent.Duration::seconds(10L),
      ),
    )
    assert_true(client.is_connected())
    client.make_tracer().with_span_sync("live-op", _ => ())
    client.shutdown()
    // the handler saw both span messages before the client disconnected
    @async.with_timeout(20000, () => {
      while names.length() < 2 {
        @async.sleep(5)
      }
    })
    server.cancel()
  })
  assert_eq(names, ["live-op", "live-op"])
}

///|
async test "live interop: our DevToolsClient -> Effect DevToolsServer (node)" {
  @async.with_task_group(g => {
    let lines = spawn_node(g, effect_server_js)
    guard next_json(lines) is Some(first) else {
      fail("node produced no output")
    }
    if skip_reason(first) is Some(why) {
      println("skipped live interop with Effect: \{why}")
      return
    }
    guard first is Object({ "port": Number(port, ..), .. }) else {
      fail("unexpected first line \{first.stringify()}")
    }
    let registry = @Observe.MetricRegistry::new()
    registry.counter("mbt_requests", description="from moonbit").inc(delta=2.0)
    let client = @DevTools.DevToolsClient::make(
      g,
      url="ws://127.0.0.1:\{port.to_int()}",
      registry~,
      options=@DevTools.DevToolsClientOptions::new(
        startup_timeout=@Concurrent.Duration::seconds(10L),
      ),
    )
    assert_true(client.is_connected())
    let tracer = client.make_tracer()
    tracer.with_span_sync("root", root => {
      root.add_event("ev", attributes=[("k", "v")])
      tracer.with_span_sync("child", parent=root, attributes=[("n", "1")], _ => {
        ()
      })
    })
    tracer.with_span_sync("failing", _ => raise Failure("boom")) catch {
      _ => ()
    }
    tracer.with_span_sync("done", _ => ())
    // Effect decoded every message (else its server would have failed) and
    // printed its own re-encoding; decode that back and check the content.
    let seen : Array[String] = []
    let mut metrics_ok = false
    let mut child_parent_ok = false
    for ;; {
      guard next_json(lines) is Some(j) else { fail("node exited early") }
      guard j is Object(m) else { continue }
      if m.get("end") is Some(_) {
        break
      }
      guard m.get("request") is Some(raw) else {
        fail("unexpected \{j.stringify()}")
      }
      let request = @DevTools.Request::from_json(raw)
      // Effect's encoding of what it decoded is byte-identical to ours.
      assert_eq(request.encode(), raw.stringify())
      match request {
        Span(s) => {
          let phase = if s.status is Ended(..) { "end" } else { "start" }
          seen.push(s.name + ":" + phase)
          if s.name == "child" && s.parent is Some(Local({ name: "root", .. })) {
            child_parent_ok = true
          }
          if s.name == "failing" && s.status is Ended(exit~, ..) {
            assert_true(exit is ExitFailure([Fail(_)]))
          }
        }
        SpanEvent(e) => seen.push("event:" + e.name)
        MetricsSnapshot(ms) =>
          for metric in ms {
            if metric is Counter(id="mbt_requests", count=Number(2.0), ..) {
              metrics_ok = true
            }
          }
        Ping => ()
      }
    }
    assert_eq(seen, [
      "root:start", "event:ev", "child:start", "child:end", "root:end", "failing:start",
      "failing:end", "done:start", "done:end",
    ])
    assert_true(metrics_ok)
    assert_true(child_parent_ok)
    client.shutdown()
  })
}

///|
async test "live interop: Effect DevTools.layer (node) -> our DevToolsServer" {
  let server = @DevTools.DevToolsServer::make()
  let failure : Ref[String?] = { val: None, }
  let outcome = @Http.HttpServer::with_live(
    server.router().to_http_app(),
    host="127.0.0.1",
    port=0,
    async fn(addr) {
      let run = async fn() {
        @async.with_task_group(g => {
          let lines = spawn_node(g, effect_client_js, env=[
            ("DEVTOOLS_URL", "ws://127.0.0.1:\{addr.port}"),
          ])
          guard next_json(lines) is Some(first) else {
            fail("node produced no output")
          }
          if skip_reason(first) is Some(why) {
            println("skipped live interop with Effect: \{why}")
            return
          }
          let client = match @async.with_timeout(20000, () => server.accept()) {
            Some(c) => c
            None => fail("no client")
          }
          assert_true(client.request_metrics())
          let seen : Array[String] = []
          let mut node_metric = false
          let mut child_parent_ok = false
          let mut log_event = false
          for ;; {
            match @async.with_timeout(20000, () => client.take()) {
              Some(Span(s)) => {
                let phase = if s.status is Ended(..) { "end" } else { "start" }
                seen.push(s.name + ":" + phase)
                if s.name == "node-child" &&
                  s.parent is Some(Local({ name: "node-root", .. })) {
                  child_parent_ok = true
                }
                if s.name == "node-fail" && s.status is Ended(exit~, ..) {
                  assert_eq(exit.to_exit_status(), Failed("boom"))
                }
              }
              Some(SpanEvent(e)) => if e.name == "hello" { log_event = true }
              Some(MetricsSnapshot(ms)) =>
                for metric in ms {
                  if metric
                    is Counter(
                      id="node_requests",
                      description=Some("from node"),
                      count=Number(3.0),
                      ..
                    ) {
                    node_metric = true
                  }
                }
              Some(Ping) => ()
              None => break
            }
          }
          assert_eq(seen, [
            "node-root:start", "node-child:start", "node-child:end", "node-fail:start",
            "node-fail:end", "node-root:end",
          ])
          assert_true(child_parent_ok)
          assert_true(log_event)
          assert_true(node_metric)
          // the node program finished normally after its layer drained
          for ;; {
            match next_json(lines) {
              Some(Object({ "done": True, .. })) => break
              Some(_) => ()
              None => fail("node did not finish")
            }
          }
          server.shutdown()
        })
      }
      run() catch {
        e => failure.val = Some(e.to_string())
      }
      Success(())
    },
  )
  assert_eq(failure.val, None)
  guard outcome is Success(_) else { fail("live server failed") }
}
