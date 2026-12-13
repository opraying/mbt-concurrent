# opraying/concurrent

Structured concurrency, typed outcomes, STM, streams, schema validation, networking, HTTP/RPC, SQL, and observability for MoonBit (`native`, `wasm`, and `js`). Zero FFI across all packages except the `SqlSqlite` host-engine driver, with `moonbitlang/x` as the sole external dependency.

## Packages

| Group | Packages |
| --- | --- |
| Pure Sync Core (zero `core/async`, zero FFI) | `Concurrent`, `ConcurrentKernel`, `Data`, `Config`, `Stm`, `Schema`, `Protobuf`, `Crypto` |
| Structured Concurrency & Streams | `Async`, `Schedule`, `Layer`, `State`, `Persistence`, `Resilience`, `Stream` |
| Platform, Net, HTTP & RPC | `Platform`, `Net`, `Http`, `HttpApi`, `Rpc`, `Cli`, `Encoding`, `GraphQL`, `Jose`, `Mcp` |
| Observability & Testing | `Observe`, `Otlp`, `DevTools`, `Testing` |
| Data Stores & AI | `Sql`, `SqlPg`, `SqlSqlite`, `Redis`, `Ai` |

## Usage

Add `"opraying/concurrent"` to your `moon.mod` and import only the packages you use in `moon.pkg` (sync packages stay free of `moonbitlang/core/async`):

```moonbit
async fn fetch_user(id : Int32) -> @Concurrent.Outcome[String, String] {
  ignore(@Async.sleep(@Concurrent.Duration::millis(5L)))
  Success("user-\{id}")
}

async fn main {
  @Platform.Runtime::run_main(
    (env, _scope) => {
      env.log_info("starting")
      let both = @Async.all2(() => fetch_user(1), () => fetch_user(2))
      @Concurrent.Exit::from_outcome(
        both.map(pair => println("\{pair.0} and \{pair.1}")),
      )
    },
    render_error=e => e,
  )
}
```

## Design & Runtime Notes

- **Sync vs Async split**: `Concurrent`, `ConcurrentKernel`, `Data`, `Config`, `Stm`, `Schema`, `Protobuf`, and `Crypto` never import `moonbitlang/core/async`, keeping pure domain and validation packages lightweight and target-independent.
- **Structured supervision**: `Async` combinators (`all2`, `all_concurrent`, `race`, `timeout`) and `Stream` / `Channel` guarantee child fibers complete or are interrupted before returning, surfacing results as typed `@Concurrent.Outcome[A, E]` and `@Concurrent.Cause[E]` values.
- **SQLite FFI isolation**: All packages except `SqlSqlite` contain zero raw FFI. `SqlSqlite` adapts to each target (`native` C amalgamation, `wasm` `moonbitlang/sqlite` host imports, and `js` `node:sqlite` on Node 22.5+).
- **Experimental `core/async` opt-in**: Consumer packages that directly invoke `moonbitlang/core/async` APIs must declare `"allow-experimental-packages": [ "moonbitlang/core/async" ]` in `moon.pkg`.

## Changelog & License

See [`CHANGELOG.md`](CHANGELOG.md) for release notes, [`NOTICE`](NOTICE) for attributions, and [`LICENSE`](LICENSE) (Apache-2.0).
