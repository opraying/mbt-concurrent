# Testing with TestClock and TestHarness

Tests must be deterministic: no sleeps that race the scheduler, no wall-clock
margins. The tools:

- `@Concurrent.TestClock`: virtual time you move by hand;
- `@Testing.TestHarness`: a test environment bundling a TestClock-backed
  `AsyncClock`, in-memory logs, metrics, tracer, console and a seeded random;
- `@Async.Deferred` gates: hold a fiber at a known point (a request "in
  flight") until the test releases it;
- in-memory fakes: `KeyValueStore::memory()`, `Logger::in_memory()`,
  `HttpRouter::to_client()` (an `HttpClient` that calls the router directly).

## Virtual time

Callbacks scheduled on a `TestClock` fire only when the test moves time.

```moonbit check
///|
test "TestClock fires timers only when time is moved" {
  let clock = @Concurrent.TestClock::new(start_ms=1_000L)
  let fired : Array[Int64] = []
  ignore(clock.schedule_after(500L, () => fired.push(clock.now_ms())))
  ignore(clock.schedule_after(100L, () => fired.push(clock.now_ms())))
  assert_eq(clock.adjust(99L), 0)
  assert_eq(fired, [])
  assert_eq(clock.adjust(1L), 1)
  assert_eq(clock.adjust(1_000L), 1)
  assert_eq(fired, [1_100L, 1_500L])
}
```

## Async code on virtual time

Code under test takes an `AsyncClock` (the reference service threads one
through `TodoStore::make` and `Telemetry::make`). In tests, pass the harness
clock and drive it: `advance_until_idle(step)` moves time step by step until no
sleeper is pending.

```moonbit check
///|
async test "a retry policy runs in virtual time" {
  let h = @Testing.TestHarness::make(start_ms=0L)
  let attempts : Ref[Int32] = { val: 0, }
  let result : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let schedule = @Schedule.StepSchedule::spaced(
        @Concurrent.Duration::seconds(30L),
      ).both(@Schedule.StepSchedule::recurs(5))
      let out = @Schedule.retry(
        schedule,
        () => {
          attempts.val += 1
          if attempts.val < 3 {
            Failure("unavailable")
          } else {
            Success(attempts.val)
          }
        },
        clock=h.clock(),
      )
      result.val = Some(out)
    })
    // two retries of 30 s each, in microseconds of real time
    let fired = h.advance_until_idle(@Concurrent.Duration::seconds(30L))
    assert_eq(fired, 2)
  })
  assert_eq(result.val, Some(Success(3)))
  assert_eq(h.now_ms(), 60_000L)
}
```

## Observing logs, metrics and spans

The harness collects what the code under test emits.

```moonbit check
///|
async test "assert on logs and metrics" {
  @Testing.TestHarness::run(start_ms=0L, h => {
    h.env().log_info("order placed", annotations=[("order", "42")])
    h.metrics().counter("orders_total").inc()
    assert_eq(h.logs().len(), 1)
    assert_eq(h.logs().entries()[0].message, "order placed")
    assert_eq(h.metrics().counter("orders_total").value(), 1.0)
  })
}
```

## Gates for "in flight" states

To test what happens while something is running (shutdown with a request in
flight, a timeout racing a reply), block the work on a `Deferred` and release
it from the test. No sleeps: every step happens when the test says so.

```moonbit check
///|
async test "a gate holds work in flight until the test releases it" {
  let entered : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let finished : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      ignore(entered.succeed(()))
      ignore(gate.wait())
      finished.val = true
    })
    ignore(entered.wait())
    // the work is now provably in flight
    assert_false(finished.val)
    ignore(gate.succeed(()))
  })
  assert_true(finished.val)
}
```

The reference service's e2e test uses this to shut the server down with a
POST provably inside its handler (a `KeyValueStore::custom` whose `set` waits on
the gate), then checks the listener refuses new connections, the request
completes with `Connection: close`, and the server returns: see
`examples/todo/todo_e2e_test.mbt`.

## HTTP handlers without sockets

`HttpRouter::to_client()` gives an `HttpClient` that dispatches to the router
in memory, so handler tests run on every target.

```moonbit check
///|
async test "drive a router through an in-memory client" {
  let router = @Http.HttpRouter::empty().get("/hello/:name", req => {
    let name = req.params.get("name").unwrap_or("?")
    Success(@Http.HttpServerResponse::text("hello \{name}"))
  })
  let client = router.to_client()
  match client.get("http://localhost/hello/ada") {
    Success(resp) => {
      assert_eq(resp.status, 200)
      assert_eq(resp.text(), Success("hello ada"))
    }
    _ => fail("request failed")
  }
}
```

## Property tests

`@Testing.check` runs a property on generated inputs, shrinks a failing input
to a minimal counterexample, and is reproducible with `seed`.

```moonbit check
///|
test "property: reversing twice is the identity" {
  let report = @Testing.check(
    @Testing.Gen::array_of(@Testing.Gen::int_between(-100, 100)),
    xs => xs.rev().rev() == xs,
    seed=7UL,
  )
  assert_true(report.is_passed())
}
```
