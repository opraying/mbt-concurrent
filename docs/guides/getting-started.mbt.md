# Getting started

This guide takes you from an empty module to a small concurrent program. The
other guides go deeper:

- [Structured concurrency and cancellation](structured-concurrency.mbt.md)
- [Errors: Outcome, Cause and Exit](errors.mbt.md)
- [Streams](streams.mbt.md)
- [Building an HTTP service](http-service.mbt.md)
- [Testing with TestClock and TestHarness](testing.mbt.md)
- [Production checklist](production-checklist.mbt.md)

Every `moonbit check` block in these guides is compiled and its tests run by
`moon test` (the guides are the `docs/guides` package).

## 1. Add the dependency

In `moon.mod`:

```
deps {
  "opraying/concurrent": "<version>",
}
```

Then import only the packages a package uses in its `moon.pkg`. The sync core
(`Concurrent`, `Data`, `Config`, `Stm`, `Schema`) never waits; `Async` and the
packages built on it (`Stream`, `Http`, `Rpc`, ...) do. A package that also
calls `moonbitlang/core/async` directly (for `@async.with_task_group`) needs
`options("allow-experimental-packages": [ "moonbitlang/core/async" ])`.

```
import {
  "opraying/concurrent/Async",
  "opraying/concurrent/Concurrent",
  "opraying/concurrent/Platform",
}

supported_targets = "native+wasm+js"
```

## 2. Results are values: `Outcome`

Code that can fail returns a `@Concurrent.Outcome[A, E]`: `Success(a)`, a typed
`Failure(e)`, an interruption, or a defect (a bug). Nothing is thrown past
your caller.

```moonbit check
///|
fn parse_port(raw : String) -> @Concurrent.Outcome[Int32, String] {
  if raw.is_empty() {
    return Failure("empty port")
  }
  let mut n = 0
  for c in raw {
    if c < '0' || c > '9' {
      return Failure("not a number: \{raw}")
    }
    n = n * 10 + (c.to_int() - '0'.to_int())
    if n > 65535 {
      return Failure("out of range: \{raw}")
    }
  }
  Success(n)
}

///|
test "parse_port" {
  assert_eq(parse_port("8080"), Success(8080))
  assert_eq(parse_port("http"), Failure("not a number: http"))
  // combinators keep the error channel typed
  assert_eq(parse_port("80").map(p => p + 1), Success(81))
}
```

## 3. Concurrency

Async functions run on fibers. Combinators such as `@Async.all2`, `race` and
`timeout` start fibers for you and never leak them: when the combinator
returns, every fiber it started has finished or was interrupted.

```moonbit check
///|
async fn fetch_user(id : Int32) -> @Concurrent.Outcome[String, String] {
  ignore(@Async.sleep(@Concurrent.Duration::millis(5L)))
  Success("user-\{id}")
}

///|
async test "all2 runs both lookups concurrently" {
  let both = @Async.all2(() => fetch_user(1), () => fetch_user(2))
  assert_eq(both, Success(("user-1", "user-2")))
}

///|
async test "timeout interrupts work that takes too long" {
  let never : @Async.Deferred[String, String] = @Async.Deferred::new()
  let out = @Async.timeout(@Concurrent.Duration::millis(10L), () => {
    never.wait().to_outcome()
  })
  assert_true(out is Interrupted(TimedOut(_)))
}
```

## 4. A program

An executable runs its program under `@Platform.Runtime::run_main`. It installs
SIGINT/SIGTERM as cancellation signals (the program is interrupted and its
finalizers run), reports failures, and exits with 0 on success, 1 (or
`error_exit_code(e)`) on failure and 130 when interrupted. The body of
`async fn main { ... }` in an executable package looks like this:

```moonbit check
///|
async fn run_program() -> Unit {
  @Platform.Runtime::run_main(
    (env, _scope) => {
      env.log_info("starting")
      let users = @Async.all2(() => fetch_user(1), () => fetch_user(2))
      @Concurrent.Exit::from_outcome(
        users.map(pair => println("\{pair.0} and \{pair.1}")),
      )
    },
    render_error=e => e,
  )
}

///|
test "run_program is an ordinary async function" {
  let _ : async () -> Unit = run_program
}
```

Build and run with `moon run --target native path/to/main`. Next:
[structured concurrency](structured-concurrency.mbt.md), or jump to the
[reference service](http-service.mbt.md).
