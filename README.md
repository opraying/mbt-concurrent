# opraying/concurrent

Pure-MoonBit (**`native + wasm + js`**, `preferred_target = "native"`, zero FFI, zero external dependencies) Effect-v4-grade **12-package** structured concurrency, data, config, STM, scheduling, state, persistence, streaming/channel, resilience, observability, and dependency-injection SDK.

> **Relationship to `opraying/effect`**: [`opraying/effect`](https://github.com/opraying/mbt-effect) is the `--target js` binding over npm `effect` v4 (preferred for JS/Web/Workers targets). `opraying/concurrent` (`v0.3.0`) is the **pure-MoonBit native & Wasm-first (`native + wasm + js`)** Effect-aligned direct-style runtime SDK built directly on MoonBit `v0.10.22+` (`raise?`, `defer`, and isolated `moonbitlang/core/async`) with **1,463 documented public functions** across **12 packages** and zero monad tax.

## Packages (12 packages, 1,463 `pub fn`s, 152 types)

| Package | Target | `core/async`? | `pub fn` | Contents |
| --- | --- | --- | ---: | --- |
| `opraying/concurrent/Concurrent` | `native+wasm+js` | No (pure sync) | 238 | `Duration` (`parse`/`format`/`ToDuration`), lossless `Cause`/`Exit`/`Outcome`, standard errors, `CancelToken`, exit-aware `Scope` (`fork`), `Clock`/`TestClock`, `SimRng`/`Random`, `Console`/`TestConsole`, `ErrorReporter`, sync `Pool`/`RcMap` |
| `opraying/concurrent/Data` | `native+wasm+js` | No (pure sync) | 81 | `ByteSize` (`parse`/`format`), `Combiner`/`Reducer`, consistent `HashRing` (`get_n`), directed/undirected `Graph` (`bfs`/`dfs`/`topo_sort`/`dijkstra`), prefix `Trie` |
| `opraying/concurrent/Config` | `native+wasm+js` | No (pure sync) | 43 | Masked `Redacted[T]`, `ConfigError`, `ConfigProvider` (`from_map`/`from_entries`/`from_json`/`constant_case`/`within`/`or_else`), multi-error `Config[A]` |
| `opraying/concurrent/Stm` | `native+wasm+js` | No (pure sync) | 146 | Optimistic STM (`TxRef` receiver API, typed `TxOutcome[A, E]`, nested savepoints, `or_else_typed`) + all 10 `Tx*` containers (`TxQueue`, `TxSemaphore`, `TxDeferred`, `TxHashMap`, `TxHashSet`, `TxChunk`, `TxPriorityQueue`, `TxPubSub`, `TxReentrantLock`, `TxSubscriptionRef`) |
| `opraying/concurrent/Observe` | `native+wasm+js` | Yes (async span) | 120 | Structured `Logger` (`console`/`json_lines`/`logfmt`/`in_memory`/`dynamic_min_level`), `Tracer`/`Span` (`SpanKind`, `SpanLink`, W3C `traceparent`, OTLP JSON), multi-label `MetricRegistry` (`Counter`/`Gauge`/`Histogram`/`Summary` P50..P99/`Frequency`, Prometheus + OTLP JSON) |
| `opraying/concurrent/Async` | `native+wasm+js` | Yes (isolated) | 219 | Immutable `Env`, unboxed `Task[A, E]` + `|>` pipelines, first-class `Fiber[A, E]` (`fork_in`/`interrupt`), heterogeneous `all2`..`all4`/`race`/`filter_concurrent`, `[D : ToDuration]` `sleep`/`timeout*`, `AsyncScope`, `AsyncClock`, `Deferred`, `Latch`, `Semaphore` (`MultiSemaphore`), `SynchronizedRef`, `PubSub`, `RcRef`/`RcMap` (LRU `capacity`), `ScopedRef`, `Supervisor`, `atomically_typed` |
| `opraying/concurrent/Schedule` | `native+wasm+js` | Yes (driver) | 94 | Canonical `Schedule` (`StepSchedule`) with `[D : ToDuration]`, `AsyncSchedule` async hooks, timezone-aware `Cron` (`format`/`next_ms`/`prev_ms`/`sequence`), `|>` `retry_task`/`repeat_task`, `atomically_scheduled` |
| `opraying/concurrent/Layer` | `native+wasm+js` | Yes | 70 | Zero-FFI Universal-Slot `ServiceTag[S]` & `Context`, `MemoMap`, `Layer[E]` (`unwrap`/`tap`/`retry`/`memoize`/`launch`), `LayerMap[K, E]`, `LayerRef[S, E]`, `ManagedRuntime[E]` |
| `opraying/concurrent/State` | `native+wasm+js` | Yes | 162 | `Ref`, `SubscriptionRef`, `PartitionedSemaphore`, O(1) `Queue` (`Enqueue`/`Dequeue`), `PubSub` (`BackpressurePubSub`), `Pool` (`AsyncPool` + `target_utilization`), `Cache::make_with` dynamic positive/negative TTL, `ScopedCache[K, V, E]`, `Resource[A, E]` |
| `opraying/concurrent/Persistence` | `native+wasm+js` | Yes | 36 | Pluggable `KeyValueStore` (`memory`/`custom`/`prefix_view`), L1+L2 `stale_while_revalidate` `PersistedCache[K, V, E]`, crash-recoverable `PersistedQueue[A]` with dead-letter support |
| `opraying/concurrent/Resilience` | `native+wasm+js` | Yes | 63 | `CircuitBreaker::make` (`ignore_error`, `protect_task`), `RateLimiter`/`KeyedRateLimiter`, `RequestEntry` + `RequestResolver::{from_entries, grouped, around, with_cache, as_cache, race}`, `ExecutionPlan` (`Schedule` + `Layer` + `PlanEvent`) |
| `opraying/concurrent/Stream` | `native+wasm+js` | Yes | 191 | `Take[A, E]`, bidirectional `Channel`, `Pull`, `Stream[A, E]` (bridges to `Queue`/`BackpressurePubSub`/`SubscriptionRef`/`Schedule`/`Task`/`Tracer`, `flat_map_concurrent`, `broadcast`/`partition`/`group_by_key`, `buffer`/`rechunk`/`zip_latest`/`timeout*`/`retry`/`transduce`), 30+ `Sink` combinators |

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
