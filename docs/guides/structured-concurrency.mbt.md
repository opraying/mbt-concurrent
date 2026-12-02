# Structured concurrency and cancellation

Every fiber has an owner, and the owner does not return before its fibers
have finished. This makes three things true by construction:

1. no fiber outlives the operation that started it (no leaks);
2. when one part fails, its siblings are cancelled and their cleanup runs;
3. cancellation (a timeout, a lost race, SIGTERM) is delivered to every
   fiber below the cancelled one, and finalizers still run.

## Task groups

`@async.with_task_group` is the primitive owner. A child that raises fails the
group: the other children are cancelled, their `defer` blocks run, and the
error is re-raised by `with_task_group`.

```moonbit check
///|
async test "a failing child cancels its siblings" {
  let log : Array[String] = []
  let result = try {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        defer log.push("sibling cleaned up")
        @async.sleep(60_000)
      })
      group.spawn_bg(() => fail("boom"))
    })
    "finished"
  } catch {
    _ => "failed"
  }
  assert_eq(result, "failed")
  assert_eq(log, ["sibling cleaned up"])
}
```

## Fibers with typed results

`@Async.Fiber` wraps a child task that produces an `Exit`. `join` waits for it,
`interrupt` cancels it and waits until its finalizers have run.

```moonbit check
///|
async test "fork, join and interrupt fibers" {
  @async.with_task_group(group => {
    let quick = @Async.Fiber::fork_outcome(group, () => {
      (Success(21 * 2) : @Concurrent.Outcome[Int32, String])
    })
    let stuck = @Async.Fiber::fork_outcome(group, () => {
      let gate : @Async.Deferred[Int32, String] = @Async.Deferred::new()
      gate.wait().to_outcome()
    })
    assert_eq(quick.join().value_option(), Some(42))
    let exit = stuck.interrupt()
    assert_true(exit.has_interrupts())
  })
}
```

## Races and timeouts

`@Async.race` returns the first result and interrupts the loser before it
returns; `@Async.timeout` is a race against the clock.

```moonbit check
///|
async test "race interrupts the loser and waits for its cleanup" {
  let loser_cleaned : Ref[Bool] = { val: false, }
  let out = @Async.race(
    () => {
      defer {
        loser_cleaned.val = true
      }
      let gate : @Async.Deferred[String, String] = @Async.Deferred::new()
      gate.wait().to_outcome()
    },
    () => Success("fast"),
  )
  assert_eq(out, Success("fast"))
  assert_true(loser_cleaned.val)
}
```

## Scopes and finalizers

An `@Async.AsyncScope` owns resources. `with_async_scope` closes it when the
body returns, fails or is interrupted, running finalizers in reverse order
(`Sequential`) with a time budget. It returns the body's `Outcome` and the
scope's whole `Cause`, which includes finalizer failures: they are never
silently dropped.

```moonbit check
///|
async test "finalizers run in reverse order, also when the body fails" {
  let events : Array[String] = []
  let (out, cause) = @Async.with_async_scope(Sequential, 1000, scope => {
    let conn = scope.acquire_release(
      "connection",
      () => {
        events.push("open")
        (Success("conn-1") : @Concurrent.Outcome[String, String])
      },
      (conn, _exit) => {
        events.push("close \{conn}")
        Ok(())
      },
    )
    guard conn is Success(_) else { return conn.map(_ => ()) }
    ignore(
      scope.add_finalizer("flush", _exit => {
        events.push("flush")
        Ok(())
      }),
    )
    Failure("query failed")
  })
  assert_eq(out, Failure("query failed"))
  // the Cause is the scope's whole exit: the body's failure plus any
  // finalizer failures (none here)
  assert_eq(cause.first_failure(), Some("query failed"))
  assert_true(cause.all_cleanup_failures().is_empty())
  assert_eq(events, ["open", "flush", "close conn-1"])
}
```

## Cancellation-safe cleanup

Cancellation is delivered at suspension points. `handle_cancellation` lets a
fiber notice it (it returns `None`) but cannot undo it: in a cancelled fiber,
every later unprotected suspension unwinds. Work that must complete (flushing
a buffer, draining in-flight requests) runs inside `protect_from_cancel`, with
its own bound.

```moonbit check
///|
async test "cleanup that must finish runs protected" {
  let flushed : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let worker = group.spawn(allow_failure=true, () => {
      let _ = @async.handle_cancellation(() => @async.sleep(60_000))
      @async.protect_from_cancel(() => {
        @async.sleep(1)
        flushed.val = true
      })
    })
    @async.pause()
    worker.cancel()
  })
  assert_true(flushed.val)
}
```

The reference service uses exactly this shape for graceful shutdown
(`examples/todo/server.mbt`, `serve`): the accept loop runs protected, the main
fiber waits with `handle_cancellation` for SIGTERM or `TodoServer::shutdown`,
and the drain (stop accepting, finish in-flight requests, flush telemetry)
runs protected and bounded by `TODO_SHUTDOWN_TIMEOUT`.

## Rules of thumb

- Start fibers from an owner (`with_task_group`, a combinator, a `Fiber` in a
  group); never keep a task handle beyond its group.
- Prefer combinators (`all2`, `race`, `timeout`, `for_each_concurrent` with a
  `concurrency` bound) over hand-written spawn/join.
- Acquire resources in a scope (`acquire_release`), not with `defer` in a
  long-lived fiber, so they are released on interruption too.
- Keep protected sections short and bounded; an unbounded protected wait
  makes the process ignore SIGTERM.
- `Interrupted` is not a failure: map it explicitly where a caller needs a
  value (the todo server maps an interrupted accept loop to a clean stop).