///|
test "Http 4.2.0: HttpTraceContext baggage_from_header and baggage_to_header W3C parity" {
  let parsed = @Http.HttpTraceContext::baggage_from_header(
    "tenant=acme%20corp;ttl=30, user=ada, bad key=1, noequals, tenant=beta%20inc;k=v",
  )
  assert_eq(
    parsed.get("tenant"),
    Some({ value: "beta inc", properties: Some("k=v"), }),
  )
  assert_eq(parsed.get("user"), Some({ value: "ada", properties: None, }))
  assert_eq(parsed.get("bad key"), None)
  // Invalid percent-escape UTF-8 yields replacement char; stray % preserved
  let lossy = @Http.HttpTraceContext::baggage_from_header("a=100%25%FF%zz")
  assert_true(lossy.get("a").unwrap().value.has_prefix("100%"))
  assert_true(lossy.get("a").unwrap().value.has_suffix("%zz"))
  // Encoding drops invalid properties (comma / control char) and invalid keys
  let bag : Map[String, @Http.BaggageEntry] = Map([
    ("tenant", { value: "acme corp", properties: Some("ttl=30"), }),
    ("safe", { value: "ok", properties: Some("bad,prop"), }),
    ("bad key", { value: "skip", properties: None, }),
  ])
  let encoded = @Http.HttpTraceContext::baggage_to_header(bag)
  let roundtrip = @Http.HttpTraceContext::baggage_from_header(encoded)
  assert_eq(
    roundtrip.get("tenant"),
    Some({ value: "acme corp", properties: Some("ttl=30"), }),
  )
  assert_eq(roundtrip.get("safe"), Some({ value: "ok", properties: None, }))
  assert_eq(roundtrip.get("bad key"), None)
}

///|
async test "Http 4.2.0: HttpClient::retry_after_at_most stops retries on long Retry-After" {
  let harness = @Testing.TestHarness::make(start_ms=1_000L)
  let attempts = Ref(0)
  let client = @Http.HttpClient::make((req, _scope) => {
    attempts.val += 1
    if attempts.val == 1 {
      Success(
        @Http.HttpClientResponse::make(
          req,
          429,
          headers=@Http.Headers::from_input([("retry-after", "5")]),
        ),
      )
    } else {
      Success(
        @Http.HttpClientResponse::make(
          req,
          429,
          headers=@Http.Headers::from_input([("retry-after", "120")]),
        ),
      )
    }
  }).retry_transient(
    @Schedule.StepSchedule::spaced(@Concurrent.Duration::millis(10L)).while_(
      @Http.HttpClient::retry_after_at_most(@Concurrent.Duration::seconds(30L)),
    ),
    times=5,
    clock=harness.clock(),
  )
  let mut result : @Http.HttpClientOutcome = Failure(
    TransportError(method_=Get, url="http://t", description="unset"),
  )
  @async.with_task_group(tg => {
    let task = tg.spawn(() => client.get("http://t"))
    @async.pause()
    ignore(harness.advance(5_000L))
    result = task.wait()
  })
  // Attempt 1 had Retry-After: 5 (<= 30s) so retried once; attempt 2 had 120 (> 30s) so stopped without sleeping!
  assert_eq(attempts.val, 2)
  match result {
    Success(resp) => assert_eq(resp.status, 429)
    _ => fail("expected 429 response")
  }
}
