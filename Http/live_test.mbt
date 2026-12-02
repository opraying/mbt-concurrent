///|
async test "Http/live native server + client GET/POST/JSON/headers/streaming/errors/tracing" {
  let server_tracer = @Observe.Tracer::new()
  let client_tracer = @Observe.Tracer::new()

  let router = @Http.HttpRouter::empty()
    .get("/hello/:name", req => {
      let name = req.param("name").unwrap_or("world")
      let greeting = req.url_params().get_first("greeting").unwrap_or("Hello")
      let resp = @Http.HttpServerResponse::text("\{greeting}, \{name}!")
        .set_header("x-server", "mbt-concurrent")
        .set_cookie(
          "session",
          "tok-1",
          options=@Http.CookieOptions::new(path="/"),
        ) catch {
          _ => @Http.HttpServerResponse::empty(status=500)
        }
      Success(resp)
    })
    .post("/echo-json", async fn(req) {
      match req.json() {
        Success(j) =>
          Success(
            @Http.HttpServerResponse::json(
              {
                "echo": j,
                "header": Json::string(req.headers.get("x-req").unwrap_or("")),
              },
              status=201,
            ),
          )
        Failure(err) => Failure(err)
        FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    })
    .get("/stream", _req => {
      let chunks : Array[Bytes] = [b"part-1:", b"part-2:", b"part-3"]
      let s : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_view(
        chunks[:],
      )
      Success(@Http.HttpServerResponse::stream(s, content_type="text/plain"))
    })
    .get("/fail", _req => {
      Failure(
        InternalError(method_=Get, url="/fail", description="simulated boom"),
      )
    })
    .use_middleware(@Http.HttpMiddleware::tracer(server_tracer))

  let outcome = @Http.HttpServer::with_live(router.to_http_app(), async fn(
    addr,
  ) {
    let base = addr.url()
    let client = @Http.HttpClient::live().with_tracer_propagation(client_tracer)

    // 1. GET with path param, query param, custom header, and Set-Cookie
    let r1 = expect_ok(client.get("\{base}/hello/MoonBit?greeting=Welcome"))
    assert_eq(r1.status, 200)
    assert_eq(r1.headers.get("x-server"), Some("mbt-concurrent"))
    assert_eq(r1.cookies.get_value("session"), Some("tok-1"))
    assert_eq(expect_ok(r1.text()), "Welcome, MoonBit!")

    // 2. POST JSON with request header
    let r2 = expect_ok(
      client.execute(
        @Http.HttpClientRequest::post("\{base}/echo-json")
        .set_header("x-req", "trace-me")
        .body_json({ "count": 7 }),
      ),
    )
    assert_eq(r2.status, 201)
    assert_eq(expect_ok(r2.json()), {
      "echo": { "count": 7 },
      "header": "trace-me",
    })

    // 3. Scoped streaming response over chunked transfer encoding
    let scope = @Async.AsyncScope::new()
    let r3 = expect_ok(
      client.execute(@Http.HttpClientRequest::get("\{base}/stream"), scope~),
    )
    assert_eq(r3.status, 200)
    let chunks_out = expect_ok(r3.stream().run_collect())
    let _ = scope.close_sequential(Succeeded, 5000)
    let joined = StringBuilder()
    for c in chunks_out {
      joined.write_string(@utf8.decode(c) catch { _ => "" })
    }
    assert_eq(joined.to_string(), "part-1:part-2:part-3")

    // 4. Error status codes: 404 RouteNotFound and 500 InternalError
    let r404 = client.filter_status_ok().get("\{base}/missing")
    assert_true(r404 is Failure(StatusCodeError(status=404, ..)))
    let r500 = expect_ok(client.get("\{base}/fail"))
    assert_eq(r500.status, 500)

    Success(())
  })
  assert_true(outcome is Success(_))
  let server_spans = server_tracer.completed_spans()
  assert_true(server_spans.length() >= 5)
  assert_eq(server_spans[0].links.length(), 1)
}

///|
async test "Http/live native server graceful scoped shutdown on cancellation" {
  let router = @Http.HttpRouter::empty().get("/ping", _req => {
    Success(@Http.HttpServerResponse::text("pong"))
  })
  let server = expect_ok(@Http.HttpServer::live(host="127.0.0.1", port=0))
  let addr = server.address()
  let scope = @Async.AsyncScope::new()
  let finalizer_ran : Ref[Bool] = { val: false, }
  let _ = scope.add_finalizer("test-marker", _status => {
    finalizer_ran.val = true
    Ok(())
  })

  @async.with_task_group(tg => {
    let serve_task = tg.spawn(no_wait=true, allow_failure=true, () => {
      ignore(server.serve_router(router, scope))
    })
    let client = server.make_test_client()
    let ok = expect_ok(client.get("/ping"))
    assert_eq(ok.status, 200)
    assert_eq(expect_ok(ok.text()), "pong")

    // Cancel serve task and close scope cleanly
    serve_task.cancel()
    let _ = scope.close_sequential(Succeeded, 5000)
  })

  assert_true(finalizer_ran.val)
  // After shutdown, connecting to the closed port fails with TransportError
  let after = @Http.HttpClient::live().get("\{addr.url()}/ping")
  assert_true(after is Failure(TransportError(..)))
}
