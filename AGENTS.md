# concurrent (`mbt-concurrent`)

Pure-MoonBit Effect-v4-grade 9-package structured concurrency SDK (`opraying/concurrent`, `0.2.0`): zero-FFI `native+js` pure-sync foundation (`Concurrent`, `Stm`) plus isolated `moonbitlang/core/async` packages (`Async`, `Schedule`, `State`, `Stream`, `Resilience`, `Observe`, `Layer`).

## Layout

| Path | Role |
| --- | --- |
| `Concurrent/` | Pure synchronous foundation (`supported_targets = "native+js"`, zero `core/async`, zero FFI): `Duration`, `Cause`/`Exit`/`Outcome`, `CancelToken`, `Scope`, `Clock`/`TestClock`, `Schedule`, `SimRng`, `Pool`, `RcMap`. |
| `Stm/` | Exception-safe optimistic STM & 10 transactional containers (`supported_targets = "native+js"`, zero `core/async`, zero FFI). |
| `Async/` | Isolated `moonbitlang/core/async` structured concurrency, bounded concurrent ops, `AsyncClock`, sync primitives, suspending `atomically`, fiber supervision, `AsyncRcRef`/`AsyncRcMap`/`ScopedRef`/`Supervisor`. |
| `Schedule/` | Immutable stateful `StepSchedule[Out, In]` algebra, pure-MoonBit 5/6-field UTC `Cron`, cancellation-safe `retry*`/`repeat*` drivers. |
| `State/` | `Ref`, `SubscriptionRef`, `PartitionedSemaphore`, O(1) `@deque.Deque`-backed `Queue` (`Enqueue`/`Dequeue`), `BackpressurePubSub`, elastic `AsyncPool`, O(1) cycle-free LRU+TTL singleflight `Cache`. |
| `Stream/` | Scoped pull-based `Stream[A, E]`/`Pull[A, E]`/`Sink[Out, In, E]` with back-pressured `merge`/`merge_all`, `map_async`, `grouped_within`, `debounce`, `throttle`, `split_lines`. |
| `Resilience/` | `CircuitBreaker`, `RateLimiter`, `KeyedRateLimiter[K]`, micro-batching `RequestResolver[K, V, E]`, multi-provider `ExecutionPlan[A, E]`. |
| `Observe/` | Structured `Logger` (`console`/`json_lines`/`in_memory`), hierarchical `Tracer`/`Span`, `MetricRegistry` (`Counter`/`Gauge`/`Histogram`/`Frequency` + Prometheus text). |
| `Layer/` | Zero-FFI Universal-Slot `ServiceTag[S]` & `Context`, singleflight `MemoMap`, exit-aware scoped `Layer[E]` diamond DI. |
| `tests/` | Cross-package production stress, cancellation-storm memory-retention, and 9-package E2E integration tests (`tests/production_stress`). |
| `examples/` | Runnable dual-target examples (`examples/hello`, `examples/workbench`). |
| `scripts/` | `concurrent-build.sh`, `ci.sh`, `check-tree.sh`, `check-fmt.sh`, `check-mbt-idioms.mjs`, `idiom-ratchet.json`, `pack-sdk.sh`, `test-sdk-consumer.sh`, `new-app.sh`, `api-snapshot.sh`. |

## Invariants

- **Strict `core/async` isolation**: `Concurrent/` and `Stm/` MUST NOT import `moonbitlang/core/async` (enforced by `scripts/check-tree.sh`). Only async packages (`Async/`, `Schedule/`, `State/`, `Stream/`, `Resilience/`, `Observe/`, `Layer/`, and async examples/tests) may import `moonbitlang/core/async`.
- **Zero raw FFI / zero `%identity`**: All 9 packages declare `supported_targets = "native+js"` and contain zero `extern` declarations and zero unsafe type-punning.
- **No generated TypeScript or JavaScript in git**: `check-tree.sh` rejects any tracked/unignored `.ts`/`.js`/`.mts`/`.cjs` files.
- **Cancellation hygiene**: Every async user callback caught for `Defect` MUST distinguish `Cancelled` via `@async.handle_cancellation`; every resource teardown under cancellation uses `@async.protect_from_cancel`; every waiter/in-flight registration cleans up in `defer` with zero leaked entries.
- **Idiom & ratchet hygiene**: Every `pub fn` has a `///` doc comment, uses `snake_case`, accepts `ArrayView[T]` instead of `Array[T]`, avoids `#derive(Show)` and legacy `Result[_, Int]`, and passes `node scripts/check-mbt-idioms.mjs` with `0` regressions.
- **Single-process checking**: `./scripts/concurrent-build.sh check` runs ONE `moon check --deny-warn` per target (`native`, `js`), never per-package loops.
- **No machine-local paths**: Resolve tools via `PATH`, `MOON_HOME`, and `API_BASELINE_DIR`.

## Forced Recipes

| # | Situation | Command (from repo root) | Forbidden substitutes |
| --- | --- | --- | --- |
| R1 | Regenerate / stamp one package | `./scripts/concurrent-build.sh generate <Pkg> --with-deps` then `check` | per-pkg loops; `ci.sh` |
| R2 | Regenerate / stamp all packages | `./scripts/concurrent-build.sh generate` then `check` | manual `_build` deletes |
| R3 | Whole-module 0-warning check (`native` + `js`) | `./scripts/concurrent-build.sh check` | `for p in ...; moon check` |
| R4 | Package unit tests (debug and release) | `./scripts/concurrent-build.sh test` / `test --release` | skipping either target |
| R5 | Tree, formatting, and packaging checks | `./scripts/check-tree.sh`, `./scripts/concurrent-build.sh fmt-check`, `./scripts/concurrent-build.sh publish-check` | skipping `--check` |
| R6 | Full CI gate (**once** at end) | `./scripts/ci.sh` | running `ci.sh` per save |
| R7 | Consumer SDK tarball & standalone smoke | `./scripts/concurrent-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` | packing without `--check` |
| R14 | Force generate hook | `./scripts/concurrent-build.sh generate --force` | `rm -rf _build` |
| R15 | Targeted generate hook | `./scripts/concurrent-build.sh generate <Pkg>` | ad-hoc scripts |

## Emitter and Performance Guardrails

- **Write-if-changed**: Pure-MoonBit source tree (no codegen emitter); keep `moon info` and `moonfmt` idempotent so warm `moon check` stays incremental.
- **Regression check**: After modifying build or packaging scripts, run `../../mbt-platforms/verify-script-ux.sh` and `../../mbt-platforms/bench-platforms.py --help`.
