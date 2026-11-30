# concurrent (`mbt-concurrent`)

Pure-MoonBit Effect-v4-grade 12-package structured concurrency SDK (`opraying/concurrent`, `0.3.0`): zero-FFI `native+wasm+js` (`preferred_target = "native"`) pure-sync foundation (`Concurrent`, `Data`, `Config`, `Stm`) plus isolated `moonbitlang/core/async` packages (`Observe`, `Async`, `Schedule`, `Layer`, `State`, `Persistence`, `Resilience`, `Stream`).

## Layout

| Path | Role |
| --- | --- |
| `Concurrent/` | Pure synchronous foundation (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI): `Duration` (`parse`/`format`/`ToDuration`), `Cause`/`Exit`/`Outcome`, standard errors, `CancelToken`, `Scope`+`fork`, `Clock`/`TestClock`, `SimRng`/`Random`, `Console`/`TestConsole`, `ErrorReporter`, sync `Pool`/`RcMap`. |
| `Data/` | Pure synchronous Effect-v4 data structures (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI): `ByteSize`, `Combiner`/`Reducer`, consistent `HashRing`, `Graph`, `Trie`. |
| `Config/` | Pure synchronous configuration & secrets (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI): `Redacted[T]`, `ConfigError`, `ConfigProvider`, `Config[A]`. |
| `Stm/` | Exception-safe optimistic STM & 10 transactional containers + typed `TxOutcome[A, E]` (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI). |
| `Observe/` | Structured `Logger` (`console`/`json_lines`/`logfmt`/`in_memory`/`dynamic_min_level`), hierarchical `Tracer`/`Span` (`SpanKind`, `SpanLink`, W3C `traceparent`, OTLP JSON), multi-label `MetricRegistry` (`Counter`/`Gauge`/`Histogram`/`Summary`/`Frequency` + Prometheus & OTLP JSON). |
| `Async/` | Isolated `moonbitlang/core/async` structured concurrency: immutable `Env`, unboxed `Task[A, E]` pipelines, first-class `Fiber[A, E]`, heterogeneous `all2`..`all4`, bounded concurrent ops, `AsyncClock`, sync primitives, `atomically_typed`, `Semaphore`/`RcRef`/`RcMap`/`ScopedRef`/`Supervisor`. |
| `Schedule/` | Canonical `Schedule` (`StepSchedule[Out, In]`) algebra with `[D : ToDuration]`, `AsyncSchedule` async hooks, timezone-aware `Cron`, `|>` `retry_task`/`repeat_task`, `atomically_scheduled`. |
| `Layer/` | Zero-FFI Universal-Slot `ServiceTag[S]` & `Context`, `MemoMap`, `Layer[E]` (`unwrap`/`retry`/`launch`), `LayerMap[K, E]`, `LayerRef[S, E]`, `ManagedRuntime[E]`. |
| `State/` | `Ref`, `SubscriptionRef`, `PartitionedSemaphore`, O(1) `Queue` (`Enqueue`/`Dequeue`), `PubSub` (`BackpressurePubSub`), `Pool` (`AsyncPool`), `Cache::make_with`, `ScopedCache[K, V, E]`, `Resource[A, E]`. |
| `Persistence/` | Pluggable `KeyValueStore`, L1+L2 `stale_while_revalidate` `PersistedCache[K, V, E]`, crash-recoverable `PersistedQueue[A]`. |
| `Resilience/` | `CircuitBreaker` (`ignore_error`), `RateLimiter`/`KeyedRateLimiter`, `RequestEntry`/`RequestResolver`, `ExecutionPlan` (`Schedule` + `Layer` + `PlanEvent`). |
| `Stream/` | `Take`, bidirectional scoped `Channel`, `Pull`, `Stream[A, E]` (bridges + `flat_map_concurrent` + `broadcast`/`partition`/`group_by_key` + `buffer`/`retry`/`transduce`), and 30+ `Sink` combinators. |
| `tests/` | Cross-package production stress, cancellation-storm memory-retention, and 12-package E2E integration tests (`tests/production_stress`). |
| `examples/` | Runnable tri-target examples (`examples/hello`, `examples/workbench`). |
| `scripts/` | `concurrent-build.sh`, `ci.sh`, `check-tree.sh`, `check-fmt.sh`, `check-mbt-idioms.mjs`, `idiom-ratchet.json`, `pack-sdk.sh`, `test-sdk-consumer.sh`, `new-app.sh`, `api-snapshot.sh`. |

## Invariants

- **Strict `core/async` isolation**: `Concurrent/`, `Data/`, `Config/`, and `Stm/` MUST NOT import `moonbitlang/core/async` (enforced by `scripts/check-tree.sh`). Only async packages (`Observe/`, `Async/`, `Schedule/`, `Layer/`, `State/`, `Persistence/`, `Resilience/`, `Stream/`, and async examples/tests) may import `moonbitlang/core/async`.
- **Zero raw FFI / zero `%identity`**: All 12 packages declare `supported_targets = "native+wasm+js"` and contain zero `extern` declarations and zero unsafe type-punning.
- **No generated TypeScript or JavaScript in git**: `check-tree.sh` rejects any tracked/unignored `.ts`/`.js`/`.mts`/`.cjs` files.
- **Cancellation hygiene**: Every async user callback caught for `Defect` MUST distinguish `Cancelled` via `@async.handle_cancellation`; every resource teardown under cancellation uses `@async.protect_from_cancel`; every waiter/in-flight registration cleans up in `defer` with zero leaked entries.
- **Idiom & ratchet hygiene**: Every `pub fn` has a `///` doc comment, uses `snake_case`, accepts `ArrayView[T]` instead of `Array[T]`, avoids `#derive(Show)` and legacy `Result[_, Int]`, and passes `node scripts/check-mbt-idioms.mjs` with `0` regressions.
- **Single-process checking**: `./scripts/concurrent-build.sh check` runs ONE `moon check --deny-warn` per target (`native`, `wasm`, `js`), never per-package loops.
- **No machine-local paths**: Resolve tools via `PATH`, `MOON_HOME`, and `API_BASELINE_DIR`.

## Forced Recipes

| # | Situation | Command (from repo root) | Forbidden substitutes |
| --- | --- | --- | --- |
| R1 | Regenerate / stamp one package | `./scripts/concurrent-build.sh generate <Pkg> --with-deps` then `check` | per-pkg loops; `ci.sh` |
| R2 | Regenerate / stamp all packages | `./scripts/concurrent-build.sh generate` then `check` | manual `_build` deletes |
| R3 | Whole-module 0-warning check (`native` + `wasm` + `js`) | `./scripts/concurrent-build.sh check` | `for p in ...; moon check` |
| R4 | Package unit tests (debug and release) | `./scripts/concurrent-build.sh test` / `test --release` | skipping targets |
| R5 | Tree, formatting, and packaging checks | `./scripts/check-tree.sh`, `./scripts/concurrent-build.sh fmt-check`, `./scripts/concurrent-build.sh publish-check` | skipping `--check` |
| R6 | Full CI gate (**once** at end) | `./scripts/ci.sh` | running `ci.sh` per save |
| R7 | Consumer SDK tarball & standalone smoke | `./scripts/concurrent-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` | packing without `--check` |
| R14 | Force generate hook | `./scripts/concurrent-build.sh generate --force` | `rm -rf _build` |
| R15 | Targeted generate hook | `./scripts/concurrent-build.sh generate <Pkg>` | ad-hoc scripts |

## Emitter and Performance Guardrails

- **Write-if-changed**: Pure-MoonBit source tree (no codegen emitter); keep `moon info` and `moonfmt` idempotent so warm `moon check` stays incremental.
- **Regression check**: After modifying build or packaging scripts, run `../../mbt-platforms/verify-script-ux.sh` and `../../mbt-platforms/bench-platforms.py --help`.
