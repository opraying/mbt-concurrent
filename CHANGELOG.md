# Changelog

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
