# opraying/concurrent

Pure-MoonBit (`native + js`, zero FFI, zero npm dependencies) Effect-v4-grade 9-package structured concurrency, STM, scheduling, state, streaming, resilience, observability, and dependency-injection SDK.

> **Relationship to `opraying/effect`**: [`opraying/effect`](https://github.com/opraying/mbt-effect) is a `--target js` binding over the npm `effect` v4 runtime. `opraying/concurrent` (`v0.2.0`) is the **pure-MoonBit, cross-target (`native + js`)** direct-style concurrency SDK built directly on MoonBit `v0.10.22+` (`raise?`, `defer`, and isolated `moonbitlang/core/async`) with zero monad tax and 831 documented public functions across 9 packages.

## Packages (9 packages, 831 `pub fn`s)

| Package | Target | `core/async`? | `pub fn` | Contents |
| --- | --- | --- | ---: | --- |
| `opraying/concurrent/Concurrent` | `native+js` | No (pure sync) | 164 | `Duration` + `ToDuration`, full Effect-v4 `Cause`/`Reason`/`Exit`/`Outcome`, `CancelToken`, exit-aware `Scope` (`fork`), `Clock`, `TestClock`, `Schedule`, `SimRng`, `Pool`, `RcMap` |
| `opraying/concurrent/Stm` | `native+js` | No (pure sync) | 123 | Optimistic STM (`TxRef`, nested-savepoint `TxJournal`, `RetryWatch`, `or_else`/`or_else_watch`, `run_tx*`) + 10 transactional containers: O(1) persistent `TxQueue`, `TxSemaphore`, `TxDeferred`, `TxHashMap`, `TxHashSet`, `TxChunk`, `TxPriorityQueue`, `TxPubSub`/`TxSubscription`, `TxReentrantLock`, `TxSubscriptionRef` |
| `opraying/concurrent/Async` | `native+js` | Yes (isolated) | 121 | `AsyncScope` (`Sequential`/`Parallel`/`fork`), `bracket_protected*`, bounded `for_each_concurrent`/`all_concurrent`/`all_validate`/`partition_concurrent`/`race_all`/`race_first`/`timeout_*`, `AsyncClock` (`TestClock`-backed), `Deferred`, `Latch`, `MultiSemaphore`, `SynchronizedRef`, `PubSub`, suspending `atomically`, `FiberHandle`/`FiberMap`/`FiberSet`, `AsyncRcRef`, `AsyncRcMap`, `ScopedRef`, `Supervisor` |
| `opraying/concurrent/Schedule` | `native+js` | Yes (driver) | 62 | Immutable stateful `StepSchedule[Out, In]` algebra (`StepDriver`, `StepMetadata`, `StepDecision`, 39 constructors/combinators), pure-MoonBit 5/6-field UTC `Cron`, cancellation-safe `retry*`/`repeat*` + `sleep_on_test_clock` |
| `opraying/concurrent/State` | `native+js` | Yes | 130 | `Ref`, `SubscriptionRef`, auto-evicting `PartitionedSemaphore`, O(1) `@deque.Deque`-backed `Queue` (`Enqueue`/`Dequeue`, `bounded`/`unbounded`/`dropping`/`sliding`, `end`/`fail`/`take_between`), `BackpressurePubSub` + replay, elastic `AsyncPool`, O(1) cycle-free LRU+TTL singleflight `Cache` |
| `opraying/concurrent/Stream` | `native+js` | Yes | 76 | Scoped pull-based `Stream[A, E]`/`Pull[A, E]`/`Sink[Out, In, E]`, strict `PullStep` (`Emit`/`End`/`Halt`), `map_async`, `merge`/`merge_all`, `grouped_within`, `debounce`, `throttle`, `split_lines`, `catch_all`, `ensuring`/`on_exit`, `scoped_acquire_release` |
| `opraying/concurrent/Resilience` | `native+js` | Yes | 35 | Serialized HalfOpen `CircuitBreaker` (exponential backoff), `TokenBucket` & `SlidingWindow` `RateLimiter`, LRU/TTL-bounded `KeyedRateLimiter[K]`, micro-batching/deduplicating `RequestResolver[K, V, E]`, multi-provider `ExecutionPlan[A, E]` |
| `opraying/concurrent/Observe` | `native+js` | Yes (async span) | 82 | `LogLevel`, `LogEntry`, `Logger` (`console`, `json_lines`, ring-buffered `in_memory`, `filter_min_level`, `combine`, `with_annotations`), hierarchical `Tracer`/`Span` (`with_span_sync`/`with_span_async`), `Counter`/`Gauge`/`Histogram`/overflow-bounded `Frequency`/`MetricRegistry` + Prometheus text exposition |
| `opraying/concurrent/Layer` | `native+js` | Yes | 38 | Zero-FFI/zero-`%identity` Universal-Slot `ServiceTag[S]` & `Context`, singleflight diamond-DAG `MemoMap`, exit-aware scoped `Layer[E]` (`succeed`/`sync`/`from_async`/`scoped`/`provide`/`merge`/`fresh`/`or_else`/`with_layer`) with strict LIFO teardown |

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
