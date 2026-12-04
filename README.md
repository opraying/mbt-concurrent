# opraying/concurrent

Structured concurrency for MoonBit, on `native`, `wasm`, and `js`, with no FFI except the documented `SqlSqlite` host-engine driver, and one external dependency (`moonbitlang/x`, for cryptographic primitives). It covers fibers, STM, streams, schema, scheduling, state, persistence, encoding, protobuf, cryptography, JOSE/JWT, HTTP and WebSocket servers and clients, RPC, MCP, GraphQL, SQL with PostgreSQL and SQLite drivers, a Redis client, Effect DevTools, CLI, and observability.

`opraying/effect` is the JavaScript binding of the TypeScript Effect library. This module is the pure-MoonBit runtime for native and Wasm. The same source also compiles to `js`.

## Scripts

`./scripts/concurrent-build.sh` is the entry point: `check` and `test`. `./scripts/ci.sh` is the full gate. `./scripts/new-app.sh` scaffolds an example. Commands and invariants are in `AGENTS.md`.

## Design

The concurrency, scope, STM, and schedule ideas were studied in [selune](https://github.com/CharlesHoskinson/selune) and in the TypeScript Effect library, then rewritten as direct-style MoonBit. Packages that do not wait stay free of `moonbitlang/core/async`. Async packages import it explicitly. Attribution is in `NOTICE`.

## Example

`examples/hello` is the module smoke test. The characteristic use is structured concurrency: two lookups run together and do not leak fibers. This fragment is the shape of [Getting started](docs/guides/getting-started.mbt.md):

```moonbit
async fn fetch_user(id : Int32) -> @Concurrent.Outcome[String, String] {
  ignore(@Async.sleep(@Concurrent.Duration::millis(5L)))
  @Concurrent.Outcome::Success("user-\{id}")
}

let both = @Async.all2(() => fetch_user(1), () => fetch_user(2))
```

`examples/workbench` walks fibers, streams, and the HTTP and CLI packages together. The guide snippets are compiled and tested by `moon test`.

## Guides

- [Getting started](docs/guides/getting-started.mbt.md)
- [Structured concurrency and cancellation](docs/guides/structured-concurrency.mbt.md)
- [Errors: Outcome, Cause and Exit](docs/guides/errors.mbt.md)
- [Streams](docs/guides/streams.mbt.md)
- [Building an HTTP service](docs/guides/http-service.mbt.md) (walkthrough of `examples/todo`)
- [Testing with TestClock and TestHarness](docs/guides/testing.mbt.md)
- [Production checklist](docs/guides/production-checklist.mbt.md)
- [Performance](docs/PERFORMANCE.md)

The guide snippets are compiled and tested by `moon test` (`docs/guides` package).

## Packages

The sync core is `Concurrent`, `Data`, `Config`, `Stm`, and `Schema`; none of them import `moonbitlang/core/async`. `Async` is the package that waits, and `Schedule` drives retries and repeats on top of it. `Stream`, `State`, `Persistence`, `Layer`, and `Resilience` build on those. Platform IO, HTTP, CLI, and observability are separate packages so a native program does not import them by accident.

## Scope

The reference is Effect 4.2.0. In scope: the root Effect modules and the `testing`, `persistence`, `http`, `http-api`, `process`, `socket`, `net`, `observability`, `encoding`, `cli`, `rpc`, `protobuf`, `crypto`, `jose`, `devtools`, `sql`, `graphql`, `schema` and `ai` (MCP only) directories of Effect 4.2.0. `node scripts/api-matrix.mjs` scans them; single modules that do not apply (the LLM provider layer in `ai/*`, the JS Schema code-generation compilers `schema/SchemaCompiler`, `SchemaJITCompiler` and `SchemaAOTCompiler`, ...) are listed as skipped with a reason. `schema/Model` and `schema/VariantSchema` are implemented in `Schema` (`Model`, `VariantSchema`, `VariantStruct`, `VariantField`, `Record`).

Out of scope: these directories are not scanned. `API_MATRIX.md` lists each one with its reason and modules, and the script fails on a directory that is neither scanned nor excluded.

| Effect `src/` directory | Why it is not ported |
| --- | --- |
| `workflow/`, `cluster/`, `eventlog/` | Shelved (decided 2026-12-02) |
| `workers/` | JS Web Worker runtime (Worker, SharedMemory, Transferable): out of scope |
| `reactivity/` | Covered by `opraying/reactive` (mbt-reactive) |
| `ui/` | Covered by `opraying/ui` (mbt-effect-ui) |
| `chat/` | LLM chat layer: out of scope, see `opraying/agent` |
| `internal/` | Private implementation modules, not exported by `effect` |

## License

Apache-2.0. Copyright the opraying contributors.