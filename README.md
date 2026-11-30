# opraying/concurrent

Pure-MoonBit (**`native + wasm + js`**, `preferred_target = "native"`, zero FFI, zero external dependencies) Effect-v4-grade **15-package** structured concurrency, data, config, STM, scheduling, property/deterministic testing, state, persistence, streaming/channel/codecs, resilience, event sourcing, durable workflows, observability, and dependency-injection SDK.

> **Relationship to `opraying/effect`**: [`opraying/effect`](https://github.com/opraying/mbt-effect) is the `--target js` binding over npm `effect` v4 (preferred for JS/Web/Workers targets). `opraying/concurrent` (`v0.4.0`) is the **pure-MoonBit native & Wasm-first (`native + wasm + js`)** Effect-aligned direct-style runtime SDK built directly on MoonBit `v0.10.22+` (`raise?`, `defer`, and isolated `moonbitlang/core/async`) with **1,777 documented public functions** across **15 packages** and zero monad tax.

## Packages (15 packages, 1,777 `pub fn`s, 182 types)

| Package | Target | `core/async`? | `pub fn` | Contents |
| --- | --- | --- | ---: | --- |
| `opraying/concurrent/Concurrent` | `native+wasm+js` | No (pure sync) | 254 | `Duration` (`parse`/`format`/`abs_diff`/`times`/`to_hrtime`/`ToDuration`), lossless `Cause`/`Exit`/`Outcome`, standard errors, `CancelToken`, exit-aware `Scope` (`fork`), `Clock`/`TestClock`, `SimRng`/`Random`, `Console`/`TestConsole`, `ErrorReporter`, sync `Pool`/`RcMap` |
| `opraying/concurrent/Data` | `native+wasm+js` | No (pure sync) | 148 | `Chunk[A]`, `Differ[Value, Patch]` (`MapPatch`/`SetPatch`/`ArrayPatch`), `SemVer`/`SemVerRange`, `ByteSize`, `Combiner`/`Reducer`, consistent `HashRing`, `Graph` (`bfs`/`dfs`/`topo_sort`/`dijkstra`/`reverse`/`find_cycle`/`strongly_connected_components`), prefix `Trie` |
| `opraying/concurrent/Config` | `native+wasm+js` | No (pure sync) | 43 | Masked `Redacted[T]`, `ConfigError`, `ConfigProvider` (`from_map`/`from_entries`/`from_json`/`constant_case`/`within`/`or_else`), multi-error `Config[A]` |
| `opraying/concurrent/Stm` | `native+wasm+js` | No (pure sync) | 146 | Optimistic STM (`TxRef` receiver API, typed `TxOutcome[A, E]`, nested savepoints, `or_else_typed`) + all 10 `Tx*` containers (`TxQueue`, `TxSemaphore`, `TxDeferred`, `TxHashMap`, `TxHashSet`, `TxChunk`, `TxPriorityQueue`, `TxPubSub`, `TxReentrantLock`, `TxSubscriptionRef`) |
| `opraying/concurrent/Observe` | `native+wasm+js` | Yes (async span) | 120 | Structured `Logger` (`console`/`json_lines`/`logfmt`/`in_memory`/`dynamic_min_level`), `Tracer`/`Span` (`SpanKind`, `SpanLink`, W3C `traceparent`, OTLP JSON), multi-label `MetricRegistry` (`Counter`/`Gauge`/`Histogram`/`Summary` P50..P99/`Frequency`, Prometheus + OTLP JSON) |
| `opraying/concurrent/Async` | `native+wasm+js` | Yes (isolated) | 251 | Immutable `Env`, unboxed `Task[A, E]` + 23 `|>` combinators, `Async::callback`/`while_loop`, first-class `Fiber[A, E]`, `FiberHandle`/`FiberMap`/`FiberSet` (`only_if_missing`/`run_task`/`join_all`), heterogeneous `all2`..`all4`/`race`/`filter_concurrent`, `[D : ToDuration]` `sleep`/`timeout*`, `AsyncScope`, `AsyncClock::as_clock`, `Deferred`, `Latch`, `Semaphore`, `SynchronizedRef`, `PubSub`, `RcRef`/`RcMap`, `ScopedRef`, `Supervisor`, `atomically_typed` |
| `opraying/concurrent/Schedule` | `native+wasm+js` | Yes (driver) | 103 | Canonical `Schedule` (`StepSchedule`) with `[D : ToDuration]`, `add_duration`/`from_durations`/`collect_all`/`recur_while`/`recur_until`, `AsyncSchedule` async hooks, timezone-aware `Cron`, injectable `clock?` on `retry*`/`repeat*`, `|>` `retry_task*`/`repeat_task*`, `atomically_scheduled` |
| `opraying/concurrent/Testing` | `native+wasm+js` | Yes (harness) | 48 | Integrated `ShrinkTree[A]` + `Gen[A]` property generators, deterministic `TestHarness` (`advance_until_idle`/`with_test_env`), sync `check`/`check_result` and async `check_async` shrinking property runners |
| `opraying/concurrent/Layer` | `native+wasm+js` | Yes | 73 | Zero-FFI Universal-Slot `ServiceTag[S]` & `Context` (`update`/`require`/`pick`/`omit`/`merge_all`), `MemoMap`, `Layer[E]` (`from_config`/`unwrap`/`tap`/`retry`/`memoize`/`launch`), `LayerMap[K, E]`, `LayerRef[S, E]`, `ManagedRuntime[E]` (`run`/`run_task`/`fork_task`/`dispose`) |
| `opraying/concurrent/State` | `native+wasm+js` | Yes | 170 | `Ref`, `SubscriptionRef`, `PartitionedSemaphore`, O(1) `Queue` (covariant `Dequeue::map` & contravariant `Enqueue::contramap`), `PubSub` (`take_between`), `Pool` (`make_duration`, `target_utilization`), `Cache::make_with`/`invalidate_when`, `ScopedCache`, `Resource[A, E]` |
| `opraying/concurrent/Persistence` | `native+wasm+js` | Yes | 45 | Pluggable `KeyValueStore` (`memory`/`custom`/`prefix_view`/`get_many`/`set_many`/`remove_many`/`export_json`/`import_json`), L1+L2 `stale_while_revalidate` `PersistedCache[K, V, E]`, crash-recoverable `PersistedQueue[A]` (`peek`/`drain_batch`/`clear`/dead-letter) |
| `opraying/concurrent/Resilience` | `native+wasm+js` | Yes | 82 | `CircuitBreaker::make` (`ignore_error`, `protect_task`), `RateLimiter`/`KeyedRateLimiter`, bounded FIFO `Bulkhead`, durable `PersistedRateLimiter` & `PersistedCircuitBreaker`, `RequestEntry`/`RequestResolver`, `ExecutionPlan` (`from_schedule_with_layer`) |
| `opraying/concurrent/Stream` | `native+wasm+js` | Yes | 236 | `Take[A, E]`, bidirectional `Channel` (`scoped`/`acquire_use_release`/`suspend`/`catch_all`), `Stream::callback`, channel bridges (`from_channel`/`to_channel`/`pipe_through*`), `paginate*`/`sliding`/`dedupe`/`changes_by`/`partition_either`/`halt_after`/`interrupt_after`, `[D : ToDuration]` `throttle`, streaming UTF-8 & NDJSON codecs, 40+ `Sink` combinators |
| `opraying/concurrent/EventLog` | `native+wasm+js` | Yes | 29 | Append-only `EventJournal` (`memory` + `backed_by_kv`), typed `EventDef[A]` & `EventGroup`, `EventLog[E]` (`on_event`/`emit`/`replay_from`/`compact_by_key`/live `@Stream.Stream` `changes`) |
| `opraying/concurrent/Workflow` | `native+wasm+js` | Yes | 29 | Crash-resumable durable execution: journaled `Activity[A, E]` + retry, durable `sleep`, `DurableDeferred[A, E]`, idempotent `DurableQueue[A]`, `Workflow[In, Out, E]` & `WorkflowEngine` (`start`/`resume_run`/`complete_deferred`/`send_queue`/`cancel`/`status`) |

## Quick Start

```bash
./scripts/concurrent-build.sh check
./scripts/concurrent-build.sh test
./scripts/concurrent-build.sh run examples/hello
./scripts/concurrent-build.sh run examples/workbench
```

## Documentation

- [`API_PARITY.md`](API_PARITY.md) — Package-by-package benchmark against Effect v4 core modules with exact `.mbti` function counts.
- [`AGENTS.md`](AGENTS.md) — Contributor & agent invariants and forced CLI recipes.
- [`BUILD.md`](BUILD.md) — Build, test, and consumer SDK packaging cookbook.
- [`CHANGELOG.md`](CHANGELOG.md) — Release history.
- [`NOTICE`](NOTICE) — Upstream Apache-2.0 attribution (`CharlesHoskinson/selune`).

## License

Apache-2.0 (`LICENSE`).
