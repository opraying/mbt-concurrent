# opraying/concurrent

Pure-MoonBit (`native + js`, zero FFI, zero npm dependencies) Effect-v4-style structured concurrency, resource scopes, optimistic & async-suspending STM, scheduling, deterministic virtual time, and dynamic fiber supervision.

> **Relationship to `opraying/effect`**: [`opraying/effect`](https://github.com/opraying/mbt-effect) is a `--target js` binding over the npm `effect` v4 runtime. `opraying/concurrent` is the **pure-MoonBit, cross-target (`native + js`)** direct-style concurrency toolkit built directly on MoonBit `v0.10.22+` (`raise?`, `defer`, and isolated `moonbitlang/core/async`) with zero monad tax.

## Packages

| Package | Target | `core/async`? | Contents |
| --- | --- | --- | --- |
| `opraying/concurrent/Concurrent` | `native+js` | No (pure sync) | `Cause`, `Reason`, `Exit`, `Outcome`, `CancelToken`, exit-aware `Scope` (`fork`), `Clock`, `TestClock`, `Schedule`, `SimRng`, `Pool`, `RcMap` |
| `opraying/concurrent/Stm` | `native+js` | No (pure sync) | `TxRef`, nested-savepoint `TxJournal`, `RetryWatch`, `run_tx*` (`raise?`), `TxQueue`, `TxSemaphore` |
| `opraying/concurrent/Async` | `native+js` | Yes (isolated) | `AsyncScope` (`Sequential`/`Parallel`/`fork`), `bracket_protected*`, `run_fail_fast_outcomes`, `run_speculative_wave`, `race_outcomes`, `Deferred`, `Latch`, `MultiSemaphore`, `SynchronizedRef`, `PubSub`, suspending `atomically`, back-pressured `FiberHandle`, `FiberMap[K, A, E]`, `FiberSet` |

## Quick Start

```bash
./scripts/concurrent-build.sh check
./scripts/concurrent-build.sh test
./scripts/concurrent-build.sh run examples/hello
./scripts/concurrent-build.sh run examples/workbench
```

## Documentation

- [`AGENTS.md`](AGENTS.md) — Contributor & agent invariants and forced CLI recipes.
- [`BUILD.md`](BUILD.md) — Build, test, and consumer SDK packaging cookbook.
- [`CHANGELOG.md`](CHANGELOG.md) — Release history.
- [`NOTICE`](NOTICE) — Upstream Apache-2.0 attribution (`CharlesHoskinson/selune`).

## License

Apache-2.0 (`LICENSE`).
