# Changelog

## 0.3.0 (2026-12-01)

Major Effect-v4 parity and **Native + Wasm first-class (`native + wasm + js`)** expansion scaling `opraying/concurrent` from 9 packages (`831` `pub fn`s) to **12 packages (`1,463` documented `.mbti` `pub fn`s, `152` public types, zero FFI, zero `%identity`, zero external deps)**:

- **Tri-Target Native + Wasm + JS Verification**: Enabled `supported_targets = "native+wasm+js"` (`preferred_target = "native"`) across all 12 packages, examples, stress tests, `scripts/concurrent-build.sh`, `scripts/pack-sdk.sh`, and `scripts/test-sdk-consumer.sh` (`158/158` tests passing in debug and `--release` on `native`, `wasm`, and `js`).
- **3 New Packages**:
  - **`Data` (81 `pub fn`, pure sync)**: `ByteSize` (`parse`/`format`), `Combiner`/`Reducer`, consistent 64-bit virtual-node `HashRing` (`get_n`), directed/undirected `Graph` (`bfs`/`dfs`/`topo_sort`/`dijkstra`), prefix `Trie` (`longest_prefix`/`keys_with_prefix`).
  - **`Config` (43 `pub fn`, pure sync)**: Secret-masking `Redacted[T]` (`Show` + `@debug.Debug` always `"<redacted>"`), `ConfigError`, `ConfigProvider` (`from_map`/`from_entries`/`from_json`/`constant_case`/`kebab_case`/`within`/`or_else`), and multi-error-accumulating `Config[A]` (`string`/`int`/`int64`/`double`/`bool`/`duration`/`byte_size`/`redacted`/`literal`/`array_of`/`map_of`/`zip`..`zip4`).
  - **`Persistence` (36 `pub fn`)**: Pluggable `KeyValueStore` (`memory`/`custom`/`prefix_view`), L1+L2 `PersistedCache[K, V, E]` with `stale_while_revalidate` singleflight background refresh, and crash-recoverable `PersistedQueue[A]` (`offer`/`take_receipt`/`ack`/`nack`/`requeue_unacked`/dead-letter).
- **Effect-Aligned Direct-Style Upgrades Across All 9 Existing Packages**:
  - **`Concurrent` (238 `pub fn`)**: `Duration::{from_nanos, parse, format}`, standard structured errors (`TimeoutError`, `ExceededCapacityError`, `IllegalArgumentError`, `NoSuchElementError`), full `Outcome`/`Exit` combinator parity, `Random` (`uuid_v4`/`shuffle`/`choice`), `Console`/`TestConsole`, `ErrorReporter`, and `#alias(make)` constructors.
  - **`Stm` (146 `pub fn`)**: `TxRef` receiver methods (`get`/`set`/`update`/`modify`), typed `TxOutcome[A, E]` (`run_tx_typed`/`or_else_typed`), `TxQueue::{end, is_done, clear, take_n, poll}`, `TxSemaphore::{try_acquire, capacity}`, `TxReentrantLock::{with_read_lock, with_write_lock}`, `TxPubSub::shutdown`.
  - **`Observe` (120 `pub fn`)**: Multi-dimensional canonical metric labels (`*_with_labels`, `tagged`) across all metric types (note: `MetricSnapshot` variants now carry `labels~`), new sliding-window quantile **`Summary`** metric (P50/P90/P95/P99 + Prometheus `summary` exposition), `SpanKind`/`SpanLink`, W3C `traceparent` parse/format, OTLP JSON export, `Logger::logfmt`, and `Logger::dynamic_min_level`.
  - **`Async` (219 `pub fn`)**: Concurrency-safe immutable **`Env`**, unboxed **`Task[A, E]`** + `|>` pipeline helpers, first-class **`Fiber[A, E]`** (`fork_in`/`interrupt`/`interrupt_all`), heterogeneous `all2`..`all4`/`race`/`filter_concurrent`/`find_first_concurrent`/`replicate`/`forever`/`iterate`, `[D : ToDuration]` `sleep`/`timeout*`, canonical aliases (`Semaphore`, `RcRef`, `RcMap`), `MultiSemaphore::{with_permit, take_scoped}`, `Deferred::complete_with`, `AsyncRcMap` LRU `capacity` & `touch`, `atomically_typed`, and `atomically_timeout`.
  - **`Schedule` (94 `pub fn`)**: Canonical `Schedule` alias, `[D : ToDuration]` required duration parameters, `during`/`delays`/`max`/`min`/`concat_result`/`as_`/`concat`, `AsyncSchedule` async hooks, timezone-aware `Cron` (`format`/`next_ms`/`prev_ms`/`sequence`), `|>` `retry_task`/`repeat_task`, and `atomically_scheduled`.
  - **`Layer` (70 `pub fn`)**: `Context::{require, pick, omit, merge_all}`, `Layer::{unwrap, tap, tap_error, retry, memoize, launch}`, plus new **`LayerMap[K, E]`**, **`LayerRef[S, E]`**, and **`ManagedRuntime[E]`**.
  - **`State` (162 `pub fn`)**: Canonical `Pool`/`PubSub` aliases, `Queue::{clear, take_n, is_done, await_completion}`, `SubscriptionRef` extras, `AsyncPool` `target_utilization`, `Cache::make_with` positive/negative dynamic TTL + `get_option`/`keys`/`values`/`entries`, plus new **`ScopedCache[K, V, E]`** (per-entry `AsyncScope` cleanup on eviction/expiry) and **`Resource[A, E]`** (`manual` & `auto_refresh`).
  - **`Resilience` (63 `pub fn`)**: `CircuitBreaker::make` (`[D : ToDuration]`, `ignore_error`, `protect_task`), `RateLimitPolicy::sliding_window`, `RequestEntry` + `RequestResolver::{from_entries, grouped, around, with_cache, as_cache, set_delay, race}`, and `ExecutionPlan` (`PlanEvent`, `PlanStep::{from_schedule, with_layer}`, `merge`, `to_task`).
  - **`Stream` (191 `pub fn`)**: New **`Take[A, E]`** and bidirectional scoped **`Channel`**, cross-package bridges (`from_queue`/`to_queue`/`from_backpressure_pubsub`/`to_pubsub`/`from_subscription_ref`/`from_schedule`/`from_task`/`with_span`), `flat_map_concurrent`, `broadcast`/`distributed_with`/`partition`/`group_by_key`/`group_adjacent_by`, `buffer`/`rechunk`/`zip_latest`/`zip_with_previous_and_next`/`timeout*`/`interrupt_when`/`retry`/`transduce`/`aggregate_within`, and 30+ `Sink` combinators.

## 0.2.0 (2026-11-30)

Production-grade 9-package pure-MoonBit (`native + js`, zero FFI, zero npm dependencies) concurrency SDK expansion (831 documented `pub fn`s, 100% backwards-compatible with `0.1.0`):

- **`Concurrent` (+55 `pub fn`, 164 total)**:
  - Value-type nanosecond `Duration` + `Infinity` with saturating arithmetic, `Eq`/`Compare`/`Show`/`@debug.Debug`, and `ToDuration` trait (`Duration`, `Int32`, `Int64`, `Double`).
  - Full Effect-v4 `Cause[E]` & `Exit[A, E]` combinators (`size`, `squash_with`, `find_fail`/`find_die`/`find_interrupt`, `strip_interrupts`/`strip_failures`/`keep_defects`, `is_fail_only`/`is_interrupted_only`/`is_die_only`, `map`, `flat_map`, `filter_reasons`, `pretty`/`pretty_with`; `Exit::{succeed, fail, fail_cause, die, interrupt, zip, zip_with, flat_map, flatten, get_or_else, exists, for_each, match_exit, cause_option, value_option}`).
- **`Stm` (+84 `pub fn`, 123 total, pure sync)**:
  - Persistent O(1) amortized two-list `TxQueue` (zero `Array::remove(0)`) with `unbounded`/`dropping`/`sliding`/`try_offer`/`take_up_to`/`take_between`/`shutdown`.
  - Atomic multi-ref commit + post-cleanup waiter notification, `or_else`/`or_else_watch`, and `RetryWatch::combine` with auto-unsubscribe zero waiter retention.
  - 8 new transactional containers (10 total): `TxDeferred`, `TxHashMap`, `TxHashSet`, `TxChunk`, `TxPriorityQueue`, `TxPubSub`/`TxSubscription`, `TxReentrantLock` (writer-starvation-free with `read_gate` wakeup & optional `owner_id` reentrancy), and `TxSubscriptionRef`.
- **`Async` (+46 `pub fn`, 121 total)**:
  - Bounded fixed-worker-pool concurrency operators (`Concurrency::{Unbounded, Bounded(Int), Sequential_}`): `for_each_concurrent`, `for_each_discard_concurrent`, `all_concurrent`, `all_validate`, `partition_concurrent`, `race_all`, `race_first`, `timeout_outcome`, `timeout_to`, `timeout_option` with strict `@async.handle_cancellation` `Interrupted` preservation.
  - Injectable `AsyncClock` (`live()` and `from_test_clock(TestClock)` with `defer` waiter cleanup for 0ms deterministic async time tests).
  - Singleflight cancellation-safe `AsyncRcRef[A, E]`, `AsyncRcMap[K, A, E]` (TTL + `evict_expired`, `invalidate`, `get_scoped`), serialized `ScopedRef[A, E]`, and `Supervisor` with protected scope teardown.
- **`Schedule` (new, 62 `pub fn`)**:
  - Immutable stateful `StepSchedule[Out, In]` algebra (`StepDriver`, `StepMetadata`, `StepDecision`, 39 constructors/combinators), pure-MoonBit 5/6-field UTC `Cron` parser/matcher, and cancellation-safe `retry*`/`repeat*` + `sleep_on_test_clock` drivers.
- **`State` (new, 130 `pub fn`)**:
  - `Ref`, `SubscriptionRef`, auto-evicting `PartitionedSemaphore`, O(1) `@deque.Deque`-backed Effect-v4 `Queue` (`Enqueue`/`Dequeue`, `bounded`/`unbounded`/`dropping`/`sliding`, `end`/`fail`/`take_between`), `BackpressurePubSub` + replay & scoped auto-unsubscribe, elastic `AsyncPool`, and O(1) cycle-free index-arena LRU+TTL singleflight `Cache` with invalidation-epoch protection.
- **`Stream` (new, 76 `pub fn`)**:
  - Scoped pull-based `Stream[A, E]`/`Pull[A, E]`/`Sink[Out, In, E]` with strict `PullStep` (`Emit`/`End`/`Halt`), bounded `map_async` (ordered/unordered), `AsyncScope`-bound `merge`/`merge_all`, `grouped_within`, `debounce`, `throttle`, `split_lines`, defect/interrupt-preserving `catch_all`, `ensuring`/`on_exit`, and `scoped_acquire_release`.
- **`Resilience` (new, 35 `pub fn`)**:
  - Serialized HalfOpen `CircuitBreaker` (exponential backoff + `defer` probe slot release), `TokenBucket` & `SlidingWindow` `RateLimiter`, LRU/TTL-bounded `KeyedRateLimiter[K]`, micro-batching/deduplicating `RequestResolver[K, V, E]`, and multi-provider `ExecutionPlan[A, E]`.
- **`Observe` (new, 82 `pub fn`)**:
  - Structured `LogLevel`/`LogEntry`/`Logger` (`console`, `json_lines`, ring-buffered `in_memory`, `filter_min_level`, `combine`, `with_annotations`), hierarchical `Tracer`/`Span` with `defer` exit recording (`with_span_sync`/`with_span_async`), and `Counter`/`Gauge`/`Histogram`/overflow-bounded `Frequency`/`MetricRegistry` with Prometheus text exposition.
- **`Layer` (new, 38 `pub fn`)**:
  - Zero-FFI/zero-`%identity` Universal-Slot `ServiceTag[S]` & `Context` with `defer` slot clearing, singleflight `MemoMap` diamond-DAG deduplication, and exit-aware scoped `Layer[E]` (`with_layer`) with strict reverse LIFO teardown.
- **Verification**: Added `tests/production_stress` (5,000-item `Bounded(16)` stress, 1,000-waiter cancellation storm across `Queue`/`MultiSemaphore`/`AsyncClock`/`Cache` with 0 retained waiters, and 9-package E2E pipeline), expanded `examples/workbench` and `scripts/test-sdk-consumer.sh` to all 9 packages, and added `API_PARITY.md`.

## 0.1.0 (2026-11-30)

- Initial standalone pure-MoonBit (`native+js`) release of `opraying/concurrent`.
- **`Concurrent`**: Lossless flat `Cause[E]`, `Exit[A, E]`, `Outcome[A, E]`, `CancelToken` (`raise?`-safe `protect_from_cancel`), exit-aware LIFO `Scope` with child `Scope::fork`, deterministic `Clock`/`TestClock`, composable `Schedule`, SplitMix64 `SimRng`, `Pool[A]` (`raise?` `with_resource`), `RcMap[K, A]`, and Effect-v4 concurrency DST test suite.
- **`Stm`**: Exception-safe (`defer` + `raise?`) optimistic STM (`TxRef`, nested-savepoint `TxJournal`, `RetryWatch`, `TxQueue`, `TxSemaphore`).
- **`Async`**: Isolated `moonbitlang/core/async` layer (`AsyncScope` sequential/parallel + `fork`, cancellation-gap-free `bracket_protected*`, `run_fail_fast_outcomes`, `run_speculative_wave`, `race_outcomes`, `Deferred`, epoch-counted `Latch`, waiter-queued `MultiSemaphore`, `SynchronizedRef`, `PubSub`, suspending `atomically` STM, and back-pressured `FiberHandle`/`FiberMap[K, A, E]`/`FiberSet`).
