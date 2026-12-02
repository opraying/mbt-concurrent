///|
fn[A, E] p2c_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
/// A mock transport answering with `statuses[i]` on attempt i (the last one
/// repeats); a status of 0 is a transport error.
fn p2c_scripted(
  statuses : Array[Int32],
  attempts : Ref[Int32],
) -> @Http.HttpClient {
  @Http.HttpClient::make((req, _scope) => {
    let i = attempts.val
    attempts.val = i + 1
    let status = statuses[if i < statuses.length() {
        i
      } else {
        statuses.length() - 1
      }]
    if status == 0 {
      Failure(
        TransportError(
          method_=req.http_method,
          url=req.url_string(),
          description="reset",
        ),
      )
    } else {
      Success(
        @Http.HttpClientResponse::make(
          req,
          status,
          body=@Http.HttpBody::text("s\{status}"),
        ),
      )
    }
  })
}

///|
async test "proto2 HttpClient retry_transient: ErrorsOnly ignores transient responses" {
  let harness = @Testing.TestHarness::make()
  let attempts : Ref[Int32] = { val: 0, }
  let client = p2c_scripted([503, 200], attempts).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=5,
    retry_on=ErrorsOnly,
    clock=harness.clock(),
  )
  let r = p2c_ok(client.get("http://example.test/"))
  assert_eq(r.status, 503)
  assert_eq(attempts.val, 1)
  // but transport errors are retried
  let attempts2 : Ref[Int32] = { val: 0, }
  let client2 = p2c_scripted([0, 0, 200], attempts2).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=5,
    retry_on=ErrorsOnly,
    clock=harness.clock(),
  )
  assert_eq(p2c_ok(client2.get("http://example.test/")).status, 200)
  assert_eq(attempts2.val, 3)
}

///|
async test "proto2 HttpClient retry_transient: ResponseOnly does not retry transport errors" {
  let harness = @Testing.TestHarness::make()
  let attempts : Ref[Int32] = { val: 0, }
  let client = p2c_scripted([0, 200], attempts).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=5,
    retry_on=ResponseOnly,
    clock=harness.clock(),
  )
  assert_true(client.get("http://example.test/") is Failure(TransportError(..)))
  assert_eq(attempts.val, 1)
  let attempts2 : Ref[Int32] = { val: 0, }
  let client2 = p2c_scripted([502, 429, 200], attempts2).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=5,
    retry_on=ResponseOnly,
    clock=harness.clock(),
  )
  assert_eq(p2c_ok(client2.get("http://example.test/")).status, 200)
  assert_eq(attempts2.val, 3)
}

///|
async test "proto2 HttpClient retry_transient: exhausted retries hand back the last transient response" {
  let harness = @Testing.TestHarness::make()
  let attempts : Ref[Int32] = { val: 0, }
  let client = p2c_scripted([500, 502, 503, 504], attempts).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=2,
    clock=harness.clock(),
  )
  let r = p2c_ok(client.get("http://example.test/"))
  // one attempt plus two retries
  assert_eq(attempts.val, 3)
  assert_eq(r.status, 503)
  assert_eq(p2c_ok(r.text()), "s503")
  // non-transient statuses are never retried
  let attempts2 : Ref[Int32] = { val: 0, }
  let client2 = p2c_scripted([404, 200], attempts2).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=5,
    clock=harness.clock(),
  )
  assert_eq(p2c_ok(client2.get("http://example.test/")).status, 404)
  assert_eq(attempts2.val, 1)
}

///|
async test "proto2 HttpClient retry: recurs bounds every failure kind, success stops early" {
  let harness = @Testing.TestHarness::make()
  let attempts : Ref[Int32] = { val: 0, }
  let client = p2c_scripted([404], attempts)
    .filter_status_ok()
    .retry(@Schedule.StepSchedule::recurs(2), clock=harness.clock())
  assert_true(
    client.get("http://example.test/")
    is Failure(StatusCodeError(status=404, ..)),
  )
  assert_eq(attempts.val, 3)
  let attempts2 : Ref[Int32] = { val: 0, }
  let client2 = p2c_scripted([0, 200], attempts2).retry(
    @Schedule.StepSchedule::recurs(5),
    clock=harness.clock(),
  )
  assert_eq(p2c_ok(client2.get("http://example.test/")).status, 200)
  assert_eq(attempts2.val, 2)
}

///|
async test "proto2 HttpClient catch_reason and filter_or_fail" {
  let attempts : Ref[Int32] = { val: 0, }
  let base = p2c_scripted([0], attempts)
  let recovered = base.catch_reason(err => err is TransportError(..), err => {
    Success(
      @Http.HttpClientResponse::make(
        @Http.HttpClientRequest::get("http://fallback.test/"),
        299,
        body=@Http.HttpBody::text("fallback:" + err.message()),
      ),
    )
  })
  let r = p2c_ok(recovered.get("http://example.test/"))
  assert_eq(r.status, 299)
  assert_true(p2c_ok(r.text()).has_prefix("fallback:"))
  // a predicate that does not match leaves the failure untouched
  let untouched = base.catch_reason(err => err is DecodeError(..), _err => {
    fail("handler must not run")
  })
  assert_true(
    untouched.get("http://example.test/") is Failure(TransportError(..)),
  )
  // filter_or_fail turns rejected responses into the given error
  let attempts2 : Ref[Int32] = { val: 0, }
  let filtered = p2c_scripted([201], attempts2).filter_or_fail(
    resp => resp.status == 200,
    resp => {
      DecodeError(
        method_=Get,
        url="http://example.test/",
        status=resp.status,
        description="want 200",
      )
    },
  )
  assert_true(
    filtered.get("http://example.test/") is Failure(DecodeError(status=201, ..)),
  )
}

///|
async test "proto2 HttpClient timeout on a TestClock cancels the pending exchange" {
  let harness = @Testing.TestHarness::make()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let cancelled : Ref[Bool] = { val: false, }
  let slow = @Http.HttpClient::make(async fn(req, _scope) {
    ignore(gate.wait())
    // `Deferred::wait` returns early (it does not raise) once cancelled
    if @async.is_being_cancelled() {
      cancelled.val = true
    }
    Success(@Http.HttpClientResponse::make(req, 200))
  }).timeout(@Concurrent.Duration::seconds(30L), clock=harness.clock())
  @async.with_timeout(10000, () => {
    @async.with_task_group(tg => {
      let call = tg.spawn(() => slow.get("http://example.test/slow"))
      // nothing happens until virtual time passes the timeout; wait until the
      // timeout has registered its TestClock waiter so the advance below is
      // never lost under load
      let mut spins = 0
      while harness.test_clock().pending_count() == 0 && spins < 2000 {
        @async.sleep(1)
        spins = spins + 1
      }
      assert_true(harness.test_clock().pending_count() > 0)
      ignore(harness.advance(@Concurrent.Duration::seconds(29L)))
      @async.sleep(20)
      assert_false(cancelled.val)
      ignore(harness.advance(@Concurrent.Duration::seconds(2L)))
      match call.wait() {
        Failure(TransportError(description~, ..)) =>
          assert_true(description.contains("timed out"))
        _ => fail("expected a timeout TransportError")
      }
      assert_true(cancelled.val)
    })
  })
}

///|
async test "proto2 HttpMiddleware compose order, identity and search_params_parser" {
  let trail : Array[String] = []
  let tag = (name : String) => {
    @Http.HttpMiddleware::make(app => {
      async fn(req) {
        trail.push("in:" + name)
        let out = app(req)
        trail.push("out:" + name)
        out
      }
    })
  }
  let seen_url : Ref[String] = { val: "", }
  let app : @Http.HttpApp = fn(req) {
    seen_url.val = req.url
    trail.push("app")
    Success(@Http.HttpServerResponse::text("ok"))
  }
  let mw = tag("a")
    .compose(tag("b"))
    .compose(@Http.HttpMiddleware::identity())
    .compose(@Http.HttpMiddleware::search_params_parser())
  let out = mw.apply(app)(
    @Http.HttpServerRequest::make(Get, "/p?b=2&a=1&a=%20x"),
  )
  assert_true(out is Success(_))
  assert_eq(trail, ["in:a", "in:b", "app", "out:b", "out:a"])
  // the query is parsed and re-encoded; repeated keys survive
  assert_true(seen_url.val.has_prefix("/p?"))
  assert_true(seen_url.val.contains("b=2"))
  assert_true(seen_url.val.contains("a=1"))
  // an empty query is dropped
  ignore(mw.apply(app)(@Http.HttpServerRequest::make(Get, "/q?")))
  assert_eq(seen_url.val, "/q")
}

///|
async test "proto2 HttpClient retry_transient: only idempotent methods are retried by default" {
  let harness = @Testing.TestHarness::make()
  let attempts : Ref[Int32] = { val: 0, }
  let client = p2c_scripted([0, 503, 200], attempts).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=5,
    clock=harness.clock(),
  )
  // POST and PATCH may already have taken effect: never resent
  assert_true(
    client.post("http://example.test/", body=@Http.HttpBody::text("x"))
    is Failure(TransportError(..)),
  )
  assert_eq(attempts.val, 1)
  attempts.val = 0
  assert_true(
    client.patch("http://example.test/") is Failure(TransportError(..)),
  )
  assert_eq(attempts.val, 1)
  // GET, PUT and DELETE are retried
  attempts.val = 0
  assert_eq(p2c_ok(client.get("http://example.test/")).status, 200)
  assert_eq(attempts.val, 3)
  attempts.val = 0
  assert_eq(p2c_ok(client.put("http://example.test/")).status, 200)
  assert_eq(attempts.val, 3)
  attempts.val = 0
  assert_eq(p2c_ok(client.del("http://example.test/")).status, 200)
  assert_eq(attempts.val, 3)
  // opting in retries POST as well
  let attempts2 : Ref[Int32] = { val: 0, }
  let opted = p2c_scripted([0, 200], attempts2).retry_transient(
    @Schedule.StepSchedule::forever(),
    times=5,
    retry_non_idempotent=true,
    clock=harness.clock(),
  )
  assert_eq(p2c_ok(opted.post("http://example.test/")).status, 200)
  assert_eq(attempts2.val, 2)
  assert_true(@Http.HttpMethod::Query.is_idempotent())
  assert_false(@Http.HttpMethod::Post.is_idempotent())
}

///|
async test "proto2 HttpClient timeout: an immediate failure comes back at once, not as a timeout" {
  let attempts : Ref[Int32] = { val: 0, }
  let client = p2c_scripted([0], attempts).timeout(
    @Concurrent.Duration::seconds(10L),
  )
  let t0 = @async.now()
  let out = @async.with_timeout(30000, () => client.get("http://example.test/"))
  // the real error, well before the 10 s timer
  assert_true(out is Failure(TransportError(description="reset", ..)))
  assert_true(@async.now() - t0 < 5000L)
  assert_eq(attempts.val, 1)
  // an exchange that never finishes times out with a readable duration
  let stuck = @Http.HttpClient::make((_req, _scope) => {
    @async.sleep(60000)
    Interrupted(UserRequested("unreachable"))
  }).timeout(@Concurrent.Duration::millis(50L))
  let timed = @async.with_timeout(30000, () => stuck.get("http://example.test/"))
  match timed {
    Failure(TransportError(description~, ..)) =>
      assert_eq(description, "timed out after 50ms")
    _ => fail("expected a timeout")
  }
}
