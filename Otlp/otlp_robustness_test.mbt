///|
fn robust_body(items : ArrayView[String]) -> (@Http.HttpBody, () -> Unit) {
  let arr : Array[@json.Json] = []
  for s in items {
    arr.push(@json.Json::string(s))
  }
  (@Http.HttpBody::json(@json.Json::array(arr)), () => ())
}

///|
async test "OtlpExporter bounds each attempt by request_timeout and retries a hung request" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let attempts : Ref[Int32] = { val: 0, }
  let never = @Async.Latch::new(initial_open=false)
  let client = @Http.HttpClient::make((req, _scope) => {
    attempts.val = attempts.val + 1
    if attempts.val == 1 {
      // A collector that accepted the request but never answers.
      ignore(never.when_open())
    }
    Success(@Http.HttpClientResponse::make(req, 200))
  })
  let exporter : @Otlp.OtlpExporter[String] = @Otlp.OtlpExporter::make(
    url="http://collector.local/v1/custom",
    label="RequestTimeout",
    client~,
    request_timeout=@Concurrent.Duration::seconds(2L),
    retry_schedule=@Schedule.StepSchedule::spaced(
      @Concurrent.Duration::millis(100L),
    ),
    retry_times=2,
    clock~,
    body=robust_body,
  )
  exporter.push("x")
  @async.with_task_group(group => {
    let flush_task = group.spawn(() => exporter.flush())
    for _ in 0..<200 {
      if exporter.exported_batches() == 1L {
        break
      }
      if tc.pending_count() > 0 {
        ignore(tc.adjust(500L))
      }
      ignore(@Async.yield_now())
    }
    // Without a per-attempt timeout the flush would still be stuck here.
    flush_task.cancel()
  })
  assert_eq(attempts.val, 2)
  assert_eq(exporter.exported_batches(), 1L)
  assert_eq(exporter.discarded_count(), 0L)
}

///|
async test "OtlpExporter default retry policy waits 5s after a 429 without Retry-After" {
  let tc = @Concurrent.TestClock::new(start_ms=10_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  let client = make_collector_router(captured, fail_first_n=1, fail_status=429).to_client()
  let exporter : @Otlp.OtlpExporter[String] = @Otlp.OtlpExporter::make(
    url="http://collector.local/v1/custom",
    label="Default429",
    client~,
    clock~,
    body=robust_body,
  )
  exporter.push("rate-limited")
  @async.with_task_group(group => {
    let flush_task = group.spawn(() => exporter.flush())
    // Wait for the first (429) attempt to be answered and the backoff to start.
    for _ in 0..<200 {
      if tc.pending_count() > 0 && captured.length() == 0 {
        break
      }
      ignore(@Async.yield_now())
    }
    // Effect's policy: 1s is not enough after a bare 429...
    ignore(tc.adjust(1_000L))
    for _ in 0..<20 {
      ignore(@Async.yield_now())
    }
    assert_eq(captured.length(), 0)
    // ...the retry goes out once 5s have elapsed.
    for _ in 0..<200 {
      if captured.length() == 1 {
        break
      }
      ignore(tc.adjust(1_000L))
      ignore(@Async.yield_now())
    }
    flush_task.wait()
  })
  assert_eq(captured.length(), 1)
  assert_eq(tc.now_ms() - 10_000L >= 5_000L, true)
}

///|
async test "OtlpExporter discarded_count accounts for telemetry lost to failures, cooldown and shutdown" {
  let tc = @Concurrent.TestClock::new(start_ms=1_000L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let captured : Array[CapturedRequest] = []
  // 400 is permanent: the batch fails without retries.
  let client = make_collector_router(captured, fail_first_n=1, fail_status=400).to_client()
  let exporter : @Otlp.OtlpExporter[String] = @Otlp.OtlpExporter::make(
    url="http://collector.local/v1/custom",
    label="Discards",
    client~,
    max_batch_size=2,
    concurrency=1,
    clock~,
    body=robust_body,
  )
  exporter.push("a")
  exporter.push("b")
  exporter.push("c")
  exporter.flush()
  // The failed batch (a, b) and the queue cleared on entering cooldown (c).
  assert_eq(exporter.failed_batches(), 1L)
  assert_eq(exporter.discarded_count(), 3L)
  // Pushes rejected during the 60s cooldown are counted too.
  exporter.push("d")
  assert_eq(exporter.pending_count(), 0)
  assert_eq(exporter.discarded_count(), 4L)
  assert_eq(exporter.dropped_count(), 0L)
  ignore(tc.adjust(60_000L))
  exporter.push("e")
  exporter.flush()
  assert_eq(captured.length(), 1)
  assert_eq(exporter.exported_items(), 1L)
  exporter.shutdown()
  exporter.push("after-shutdown")
  assert_eq(exporter.discarded_count(), 5L)
}
