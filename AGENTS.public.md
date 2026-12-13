# opraying/concurrent — Consumer Guide

Pure-MoonBit structured concurrency, STM, streams, schema, HTTP/RPC, SQL, and observability SDK (`native+wasm+js`, external dep `moonbitlang/x` only).

## Architecture

Layered around a strict sync/async boundary: 8 pure synchronous packages (`Concurrent`, `ConcurrentKernel`, `Data`, `Config`, `Stm`, `Schema`, `Protobuf`, `Crypto`) import neither `moonbitlang/core/async` nor FFI; `Async` bridges `moonbitlang/core/async` into supervised fibers, `EnvRef`, `Deferred`, and `Scheduler`; `Layer`, `Schedule`, `State`, `Persistence`, `Resilience`, and `Stream` compose resource scopes, backpressure, retries, and DI; `Platform`, `Net`, `Http`, `HttpApi`, `Rpc`, `Cli`, `Sql*`, `Redis`, `Otlp`, and `Ai` build I/O services on top.

## Packages

- **Sync core**: `Concurrent` (`Outcome`, `Cause`, `Exit`, `Duration`, `CancelToken`), `ConcurrentKernel`, `Data`, `Config`, `Stm`, `Schema`, `Protobuf`, `Crypto`.
- **Async & composition**: `Async` (`all2`, `all_concurrent`, `race`, `timeout`, `sleep`, `Deferred`), `Schedule`, `Layer` (`Layer`, `Context`, `ServiceTag`, `with_layer`), `State`, `Persistence`, `Resilience`, `Stream` (`Stream`, `Sink`, `Channel`).
- **Services & stores**: `Platform` (`Runtime::run_main`), `Net`, `Http`, `HttpApi`, `Rpc`, `Cli`, `Encoding`, `GraphQL`, `Jose`, `Mcp`, `Observe`, `Otlp`, `DevTools`, `Testing`, `Sql`, `SqlPg`, `SqlSqlite`, `Redis`, `Ai`.

## Common Usage Patterns

```moonbit
// Typed Outcome + structured concurrency without leaking fibers
async fn load_pair() -> @Concurrent.Outcome[(String, String), String] {
  @Async.all2(
    () => {
      ignore(@Async.sleep(@Concurrent.Duration::millis(5L)))
      @Concurrent.Outcome::Success("a")
    },
    () => @Concurrent.Outcome::Success("b"),
  )
}

// Entry point with signal handling and exit code mapping
async fn main {
  @Platform.Runtime::run_main(
    (_env, _scope) => @Concurrent.Exit::from_outcome(load_pair().map(_ => ())),
    render_error=e => e,
  )
}
```

## Consumer Invariants & Pitfalls

- **Keep sync packages async-free**: Import `Concurrent`, `Data`, `Config`, `Stm`, or `Schema` in domain packages when you do not need fiber suspension; only pull in `Async` and higher layers in effectful or executable packages.
- **Outcome & cancellation hygiene**: `Outcome` distinguishes `Success`, `Failure(E)`, `Interrupted(CancelReason)`, and `Defect(Defect)`. Never swallow cancellation inside catch blocks; protect teardown sections so finalizers complete under interruption.
- **Consumer `moon.pkg` setting for `core/async`**: If your package imports `moonbitlang/core/async` directly alongside `opraying/concurrent/Async`, add `options("allow-experimental-packages": [ "moonbitlang/core/async" ])` to `moon.pkg`.
- **`SqlSqlite` target requirements**: `SqlSqlite` is the sole package using host FFI (`native` vendored SQLite C stub, `wasm` host import `moonbitlang/sqlite`, `js` `node:sqlite` requiring Node 22.5+).
