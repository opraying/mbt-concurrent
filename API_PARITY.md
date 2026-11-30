# `opraying/concurrent` v0.2.0 — Effect v4 Core Parity Matrix

Pure-MoonBit (`native + js`, zero FFI, zero `%identity`, zero npm dependencies) direct-style parity benchmark against TypeScript Effect v4 core concurrency, state, streaming, resilience, observability, and dependency-injection modules.

> **Methodology**: Exact public function counts are extracted directly from each package's `pkg.generated.mbti` (`moon info --target native`, matching `^pub (?:async )?fn\b`). Direct-style MoonBit eliminates Effect's monadic boilerplate (`Effect.gen`, `Effect.flatMap`, pipe wrappers) while preserving lossless error/defect/interruption algebra, structured scopes, cancellation safety, and deterministic testability.

## Summary Table

| Package | Target | `core/async`? | `pub fn` (`.mbti`) | Pub Types | Effect v4 Reference Modules | Parity Scope |
| --- | --- | --- | ---: | ---: | --- | --- |
| `Concurrent` | `native+js` | No (pure sync) | **164** | 22 | `Duration`, `Cause`, `Exit`, `Scope`, `Clock`, `TestClock`, `Schedule` (stateless), `Random`, `Pool` (sync), `RcMap` (sync) | Full nanosecond `Duration` + `ToDuration`, flat lossless `Cause`/`Exit`/`Outcome` algebra, `CancelToken`, exit-aware `Scope`+`fork`, deterministic `TestClock` & SplitMix64 `SimRng` |
| `Stm` | `native+js` | No (pure sync) | **123** | 15 | `TxRef`, `TxQueue`, `TxSemaphore`, `TxDeferred`, `TxHashMap`, `TxHashSet`, `TxChunk`, `TxPriorityQueue`, `TxPubSub`, `TxReentrantLock`, `TxSubscriptionRef`, `STM` | Complete 10-container optimistic STM with nested savepoints, `or_else`/`or_else_watch`, `RetryWatch::combine`, O(1) persistent two-list `TxQueue`, writer-starvation-free `TxReentrantLock`, zero async dependency |
| `Async` | `native+js` | Yes (isolated) | **121** | 17 | `Effect` concurrency (`forEach`/`all`/`validate`/`partition`/`raceAll`/`raceFirst`/`timeout*`/`acquireRelease`), `Scope`, `Clock`, `Deferred`, `Latch`, `Semaphore`, `SynchronizedRef`, `PubSub`, `FiberHandle`, `FiberMap`, `FiberSet`, `RcRef`, `RcMap`, `ScopedRef`, `Supervisor` | Fixed-worker-pool bounded concurrency (zero fiber explosion), `AsyncClock` (live + virtual `TestClock`), cancellation-gap-free `AsyncScope`/`bracket_protected*`, suspending `atomically`, back-pressured supervision, singleflight `AsyncRcRef`/`AsyncRcMap`/`ScopedRef` |
| `Schedule` | `native+js` | Yes (driver) | **62** | 6 | `Schedule`, `Cron`, `Effect.retry*`, `Effect.repeat*` | Immutable reusable `StepSchedule[Out, In]` (`StepDriver`, `StepMetadata`, `StepDecision`, 39 constructors/combinators), pure-MoonBit 5/6-field UTC `Cron`, injectable-clock cancellation-safe `retry*`/`repeat*` + `sleep_on_test_clock` |
| `State` | `native+js` | Yes | **130** | 15 | `Ref`, `SubscriptionRef`, `PartitionedSemaphore`, `Queue` (`Enqueue`/`Dequeue`), `PubSub`, `Pool`, `Cache` | Sync `Ref`, `SubscriptionRef`, auto-evicting `PartitionedSemaphore`, O(1) `@deque.Deque` `Queue` (`bounded`/`unbounded`/`dropping`/`sliding`, `end`/`fail`/`take_between`), back-pressured replay `BackpressurePubSub`, elastic `AsyncPool`, O(1) cycle-free index-arena LRU+TTL singleflight `Cache` |
| `Stream` | `native+js` | Yes | **76** | 4 | `Stream`, `Pull`, `Sink` | Scoped pull-based `Stream[A, E]`/`Pull[A, E]`/`Sink[Out, In, E]`, strict `PullStep` (`Emit`/`End`/`Halt`), bounded ordered/unordered `map_async`, `AsyncScope`-bound `merge`/`merge_all`, `grouped_within`, `debounce`, `throttle`, `split_lines`, defect/interrupt-preserving `catch_all`, `ensuring`/`on_exit`, `scoped_acquire_release` |
| `Resilience` | `native+js` | Yes | **35** | 11 | `RateLimiter`, `RequestResolver`, `ExecutionPlan` (+ `CircuitBreaker`, `KeyedRateLimiter`) | Serialized HalfOpen `CircuitBreaker` (exponential backoff), `TokenBucket` & `SlidingWindow` `RateLimiter`, LRU/TTL-bounded `KeyedRateLimiter[K]`, micro-batching/deduplicating `RequestResolver[K, V, E]`, multi-provider `ExecutionPlan[A, E]` with lossless combined `Cause` |
| `Observe` | `native+js` | Yes (async span) | **82** | 14 | `Logger`, `LogLevel`, `Tracer`, `Span`, `Metric` (`Counter`, `Gauge`, `Histogram`, `Frequency`) | Composable `Logger` (`console`, `json_lines`, bounded ring-buffer `in_memory`, `filter_min_level`, `combine`, `with_annotations`), hierarchical `Tracer`/`Span` (`with_span_sync`/`with_span_async` with `defer` exit recording), `MetricRegistry` + overflow-bounded `Frequency` + Prometheus text exposition |
| `Layer` | `native+js` | Yes | **38** | 4 | `Context` / `ServiceMap`, `Layer`, `MemoMap` | Zero-FFI / zero-`%identity` Universal-Slot `ServiceTag[S]` & `Context` with `defer` slot clearing, singleflight `MemoMap` diamond-DAG deduplication, exit-aware scoped `Layer[E]` (`succeed`/`sync`/`from_async`/`scoped`/`provide`/`merge`/`fresh`/`or_else`/`with_layer`) with strict reverse LIFO teardown |
| **Total** | **`native+js`** | **2 sync / 7 async** | **831** | **108** | **Effect v4 Concurrency + State + Stream + Resilience + Telemetry + DI** | **Zero FFI, zero npm deps, 0 warnings, 0 idiom violations** |

## Detailed Parity Breakdown by Package

### 1. `Concurrent` (164 `pub fn` — pure sync)
- **Effect v4 `Duration`**: `zero`, `infinity`, `nanos`, `micros`, `millis`, `seconds`, `minutes`, `hours`, `days`, `from_parts`, `to_nanos`, `to_micros`, `to_millis`, `to_seconds_f64`, `is_zero`, `is_finite`, `add`, `sub`, `scale`, `divided_by`, `min`, `max`, `clamp`, `between`, `Eq`, `Compare`, `Show`, `@debug.Debug`, `ToDuration`.
- **Effect v4 `Cause` & `Exit`**: Flat lossless `Cause[E]` (`Reason::{Fail, Die, Interrupt, Cleanup}`) with `size`, `squash_with`, `find_fail`, `find_die`, `find_interrupt`, `strip_interrupts`, `strip_failures`, `keep_defects`, `is_fail_only`, `is_interrupted_only`, `is_die_only`, `map`, `flat_map`, `filter_reasons`, `pretty`, `pretty_with`; `Exit[A, E]` with `succeed`, `fail`, `fail_cause`, `die`, `interrupt`, `zip`, `zip_with`, `flat_map`, `flatten`, `get_or_else`, `exists`, `for_each`, `match_exit`, `cause_option`, `value_option`, `from_outcome`/`to_outcome`.
- **Effect v4 `Scope`, `Clock`, `TestClock`, `Pool`, `RcMap`**: Exit-aware LIFO `Scope` + `fork`, `CancelToken` (`raise?`-safe `protect_from_cancel`), deterministic `TestClock` + `SimRng`, sync `Pool[A]` & `RcMap[K, A]`.

### 2. `Stm` (123 `pub fn` — pure sync)
- **Core STM**: `TxRef[T]`, nested-savepoint `TxJournal`, `RetryWatch` + `RetryWatch::combine`, `run_tx`, `run_tx_isolated`, `run_tx_raising` (`raise?`), `run_tx_with_retry`, `run_tx_retry_scheduled`, `run_tx_watch`, `or_else`, `or_else_watch`, `active_tx_depth`.
- **10 Transactional Containers**: `TxQueue` (O(1) persistent two-list: `new`/`unbounded`/`dropping`/`sliding`/`try_offer`/`offer`/`offer_all`/`take`/`take_up_to`/`take_between`/`take_all`/`shutdown`), `TxSemaphore`, `TxDeferred`, `TxHashMap`, `TxHashSet`, `TxChunk`, `TxPriorityQueue`, `TxPubSub`/`TxSubscription`, `TxReentrantLock` (read/write lock with writer-starvation avoidance + optional `owner_id` reentrancy), `TxSubscriptionRef`.

### 3. `Async` (121 `pub fn` — isolated `moonbitlang/core/async`)
- **Bounded Concurrency**: `Concurrency::{Unbounded, Bounded(Int), Sequential_}`, `for_each_concurrent`, `for_each_discard_concurrent`, `all_concurrent`, `all_validate`, `partition_concurrent`, `race_all`, `race_first`, `race_outcomes`, `run_fail_fast_outcomes`, `run_speculative_wave`, `timeout_outcome`, `timeout_to`, `timeout_option`.
- **Virtual Async Time**: `AsyncClock::{live, from_test_clock, now_ms, sleep, sleep_ms, timeout_outcome}` with `defer` `TestClock` waiter cleanup.
- **Scopes & Brackets**: `AsyncScope` (`Sequential`/`Parallel`/`fork`/`acquire_release`/`add_finalizer_or_run`), `with_async_scope`, `bracket_protected*`.
- **Synchronization & Supervision**: `Deferred`, `Latch` (epoch-counted), `MultiSemaphore` (targeted waiter wakeups + `resize`), `SynchronizedRef`, `PubSub`/`Subscription`, suspending `atomically`, `FiberHandle`, `FiberMap[K, A, E]`, `FiberSet`, `AsyncRcRef`, `AsyncRcMap`, `ScopedRef`, `Supervisor`.

### 4. `Schedule` (62 `pub fn`)
- **Stateful Algebra**: `StepSchedule[Out, In]` (`once`, `stop`, `forever`, `recurs`, `spaced`, `fixed`, `windowed`, `linear`, `exponential`, `fibonacci`, `from_delays`, `count`, `elapsed`, `passthrough`, `succeed`, `from_step`, `from_step_with_metadata`, `cron`, `cron_expr`, `map`, `as_value`, `fold`, `both`, `either`, `and_then`, `while_input`, `until_input`, `while_output`, `until_output`, `up_to`, `max_delay`, `add_delay`, `modify_delay`, `jittered`, `reset_after`, `tap_input`, `tap_output`, `passthrough_of`, `delays_preview`, `to_driver`).
- **UTC `Cron`**: Pure-MoonBit 5-field and 6-field (`seconds`) parser/matcher with `matches_utc_minutes`, `matches_utc_ms`, `next_delay_ms`.
- **Async Drivers**: `retry`, `retry_while`, `retry_or_else`, `retry_times`, `repeat`, `repeat_while`, `repeat_or_else`, `sleep_on_test_clock`.

### 5. `State` (130 `pub fn`)
- **State & Coordination**: `Ref[A]` (`raise?` `update`/`modify`), `SubscriptionRef[A]`, auto-evicting `PartitionedSemaphore[K]`.
- **Queues & PubSub**: Effect-v4 split `Queue[A, E]` / `Enqueue[A, E]` / `Dequeue[A, E]` (`bounded`/`unbounded`/`dropping`/`sliding`, `end`/`fail`/`fail_cause`, `offer_all`/`take_up_to`/`take_between`/`take_all`, O(1) `@deque.Deque` storage) and `BackpressurePubSub[A]` (`bounded`/`unbounded`/`dropping`/`sliding`/`with_replay`/`subscribe_scoped`).
- **Pools & Caches**: Elastic `AsyncPool[A, E]` (`min_size`/`max_size`/`idle_ttl_ms`/`with_item`/`get_scoped`/`invalidate`/`reap_idle`/`shutdown`/`stats`) and O(1) cycle-free index-arena LRU+TTL singleflight `Cache[K, V, E]` (`get`/`get_either`/`refresh`/`set`/`invalidate`/`invalidate_all`/`stats`).

### 6. `Stream` (76 `pub fn`)
- **Core**: `PullStep[A, E]` (`Emit`/`End`/`Halt`), `Pull[A, E]`, scoped `Stream[A, E]`, `Sink[Out, In, E]`.
- **Constructors**: `empty`, `succeed`, `fail`, `fail_cause`, `die`, `from_view`, `from_iter`, `range`, `unfold`, `unfold_async`, `repeat_value`, `tick`, `from_pubsub`, `from_pull`, `scoped_acquire_release`.
- **Combinators & Sinks**: `map`, `map_chunks`, `map_error`, `map_async` (ordered & unordered), `filter`, `filter_map`, `flat_map`, `tap`, `tap_async`, `scan`, `take`/`take_while`, `drop`/`drop_while`, `concat`, `append`, `prepend`, `zip`, `interleave`, `merge`/`merge_all`, `grouped`, `grouped_within`, `debounce`, `throttle`, `changes`, `catch_all`/`or_else`, `ensuring`/`on_exit`, `split_lines`; `Sink::{collect_all, drain, count, head, last, fold, fold_until, for_each, take, sum_int, mk_string, map, contramap}` and `Stream::run*`.

### 7. `Resilience` (35 `pub fn`)
- `CircuitBreaker` (`Closed`/`Open`/`HalfOpen`, serialized half-open probes, exponential backoff, `on_transition`, `stats`, `trip`, `reset`).
- `RateLimiter` (`TokenBucket` & `@deque.Deque` `SlidingWindow`, `try_acquire`, `acquire_async`, `retry_after_ms`, `with_limit`) + LRU/TTL-bounded `KeyedRateLimiter[K]`.
- `RequestResolver[K, V, E]` (micro-batching, per-batch deduplication, guaranteed `Deferred` settlement via `defer`).
- `ExecutionPlan[A, E]` + `PlanStep[A, E]` + `PlanReport[A, E]` (multi-provider fallback with lossless combined `Cause`).

### 8. `Observe` (82 `pub fn`)
- `LogLevel`, `LogEntry`, `Logger` (`new`, `console`, `json_lines`, bounded ring-buffer `in_memory` + `InMemoryLogSink`, `filter_min_level`, `combine`, `with_annotations`, trace/span correlation).
- `Tracer` & `Span` (`start_span`, `with_span_sync` with `raise?`, `with_span_async` with `defer` exit recording, `SpanEvent`, `SpanSnapshot`, `on_span_end`).
- `MetricRegistry` (`Counter`, `Gauge`, `Histogram`, overflow-bounded `Frequency` with `"__other__"` bucket, `snapshot`, `to_prometheus_text`).

### 9. `Layer` (38 `pub fn`)
- `ServiceTag[S]` & `Context` (`empty`, `make`, `add`, `get`, `get_or_else`, `has`, `remove`, `merge`, `size`, `service_names`, `is_slot_empty`) via pure-MoonBit Universal Slot pattern (zero FFI, zero `%identity`, `defer` slot clearing).
- `MemoMap` (singleflight DAG deduplication with `defer` leader-cancel wakeup).
- `Layer[E]` (`empty`, `succeed`, `sync`, `sync_outcome`, `from_async`, `scoped`, `from_context`, `fail`, `fail_cause`, `provide`, `provide_merge`, `merge`, `merge_all`, `map_error`, `or_else`, `fresh`, `build_scoped`, `with_layer`) with strict reverse LIFO teardown.

## Intentional Direct-Style Differences vs TypeScript Effect v4

| Area | Effect v4 (JS/TS) | `opraying/concurrent` (Pure MoonBit `native+js`) |
| --- | --- | --- |
| Async execution model | Reified `Effect<A, E, R>` fiber interpreter | Native MoonBit stackless `async` coroutines (`moonbitlang/core/async`) + direct-style `Outcome[A, E]` / `Exit[A, E]` |
| Typed error propagation | Channel `E` in `Effect<A, E, R>` | Checked `raise`/`raise?` in pure-sync packages (`Concurrent`, `Stm`), lossless `Outcome[A, E]` / `Cause[E]` across async boundaries |
| Dependency Injection | `Context<R>` type-level phantom intersection | Universal-Slot `ServiceTag[S]` + runtime `Context` + singleflight `MemoMap` scoped `Layer[E]` (zero FFI / zero `%identity`) |
| Platform support | JavaScript / Node / Bun / Browser | Dual-target **`native` + `js`** with zero FFI and zero npm dependencies |
