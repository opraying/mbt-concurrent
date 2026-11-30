# Changelog

## 0.1.0 (2026-11-30)

- Initial standalone pure-MoonBit (`native+js`) release of `opraying/concurrent`.
- **`Concurrent`**: Lossless flat `Cause[E]`, `Exit[A, E]`, `Outcome[A, E]`, `CancelToken` (`raise?`-safe `protect_from_cancel`), exit-aware LIFO `Scope` with child `Scope::fork`, deterministic `Clock`/`TestClock`, composable `Schedule`, SplitMix64 `SimRng`, `Pool[A]` (`raise?` `with_resource`), `RcMap[K, A]`, and Effect-v4 concurrency DST test suite.
- **`Stm`**: Exception-safe (`defer` + `raise?`) optimistic STM (`TxRef`, nested-savepoint `TxJournal`, `RetryWatch`, `TxQueue`, `TxSemaphore`).
- **`Async`**: Isolated `moonbitlang/core/async` layer (`AsyncScope` sequential/parallel + `fork`, cancellation-gap-free `bracket_protected*`, `run_fail_fast_outcomes`, `run_speculative_wave`, `race_outcomes`, `Deferred`, epoch-counted `Latch`, waiter-queued `MultiSemaphore`, `SynchronizedRef`, `PubSub`, suspending `atomically` STM, and back-pressured `FiberHandle`/`FiberMap[K, A, E]`/`FiberSet`).
