///|
test "percentile uses nearest rank" {
  let xs = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0]
  assert_eq(@loadgen.percentile(xs[:], 50.0), 5.0)
  assert_eq(@loadgen.percentile(xs[:], 90.0), 9.0)
  assert_eq(@loadgen.percentile(xs[:], 99.0), 10.0)
  assert_eq(@loadgen.percentile(xs[:], 100.0), 10.0)
  assert_eq(@loadgen.percentile(xs[:1], 99.0), 1.0)
  assert_eq(@loadgen.percentile([][:], 50.0), 0.0)
}

///|
test "LoadReport::from_samples summarises unsorted samples" {
  let r = @loadgen.LoadReport::from_samples(
    "s",
    4,
    [400.0, 100.0, 300.0, 200.0][:],
    1,
    2.0,
  )
  assert_eq(r.requests, 4)
  assert_eq(r.errors, 1)
  assert_eq(r.throughput, 2.0)
  assert_eq(r.mean_us, 250.0)
  assert_eq(r.p50_us, 200.0)
  assert_eq(r.max_us, 400.0)
  assert_eq(
    r.to_markdown_row(),
    "| s | 4 | 4 | 1 | 2 | 0.25 | 0.20 | 0.40 | 0.40 | 0.40 |",
  )
  assert_true(r.to_text().contains("throughput:  2 req/s"))
  assert_true(r.to_json() is Object(_))
}

///|
test "split_origin separates origin and request target" {
  assert_eq(
    @loadgen.split_origin("http://127.0.0.1:80/todos?x=1"),
    Some(("http://127.0.0.1:80", "/todos?x=1")),
  )
  assert_eq(@loadgen.split_origin("http://h:1"), Some(("http://h:1", "/")))
  assert_eq(@loadgen.split_origin("/relative"), None)
}

///|
async test "run_load issues exactly the request budget across workers" {
  let per_worker = [0, 0, 0, 0]
  let r = @loadgen.run_load("budget", 4, Requests(103), w => {
    per_worker[w] += 1
    @async.pause()
    per_worker[w] % 10 != 0
  })
  assert_eq(r.requests, 103)
  assert_eq(per_worker.fold(init=0, (a, b) => a + b), 103)
  // every worker took part
  assert_true(per_worker.iter().all(n => n > 0))
  let failed = per_worker.fold(init=0, (a, n) => a + n / 10)
  assert_eq(r.errors, failed)
  assert_eq(r.concurrency, 4)
}

///|
async test "run_load counts raised errors as failures and runs setup first" {
  let ready : Array[Int32] = []
  let r = @loadgen.run_load(
    "raise",
    2,
    Requests(6),
    w => {
      assert_true(ready.contains(w))
      fail("boom")
    },
    setup=w => ready.push(w),
  )
  assert_eq((r.requests, r.errors), (6, 6))
}
