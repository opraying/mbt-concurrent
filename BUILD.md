# Build, Test & Packaging Guide (`opraying/concurrent`)

How to check, test, run examples, and package consumer SDKs for pure-MoonBit `opraying/concurrent` (`v0.5.0`, 25 packages, `native + wasm + js`).
Invariants live in [`AGENTS.md`](AGENTS.md); Effect v4 parity matrix lives in [`API_PARITY.md`](API_PARITY.md).

## 1. Prerequisites

- MoonBit toolchain (`moon` / `moonc` / `moonrun` v0.10.22+ with built-in `moonbitlang/core/async`).
- Zero external registry or npm dependencies.

## 2. Unified CLI and Forced Recipes

| Command | Role |
| --- | --- |
| `./scripts/concurrent-build.sh generate [Pkg ...] [--with-deps] [-j N] [--force] [--check]` | Pure-MoonBit generate hook (no-op stamp). |
| `./scripts/concurrent-build.sh check [Pkg ...]` | Run ONE `moon check --deny-warn` per target (`native`, `wasm`, `js`). |
| `./scripts/concurrent-build.sh test [args...]` | Run `moon test` across all 25 packages and `tests/production_stress` on `native`, `wasm`, and `js`. |
| `./scripts/concurrent-build.sh build <path>` / `run <path>` | `moon build` / `moon run` (`MOON_TARGET=native\|wasm\|js`). |
| `./scripts/concurrent-build.sh pack [--generate] [--check]` | Stage consumer tarball `_release/concurrent-<version>.tar.gz`. |
| `./scripts/concurrent-build.sh publish-check` | Tree invariants, 0-warning tri-target check, and `.moonignore` archive check. |
| `./scripts/concurrent-build.sh fmt` / `fmt-check` | Format / check MoonBit sources via `moonfmt`. |
| `./scripts/test-sdk-consumer.sh` | Unpack SDK tarball and compile+run a 25-package standalone consumer app on `native`, `wasm`, and `js`. |
| `./scripts/api-snapshot.sh save\|diff <DIR>` | Snapshot / verify `.mbti` public interfaces across all 25 packages. |

| # | Situation | Command |
| --- | --- | --- |
| **R1** | Stamp one package | `./scripts/concurrent-build.sh generate <Pkg> --with-deps` then `check` |
| **R2** | Stamp all packages | `./scripts/concurrent-build.sh generate` then `check` |
| **R3** | 0-warning tri-target check | `./scripts/concurrent-build.sh check` |
| **R4** | Runtime tests | `./scripts/concurrent-build.sh test` or `test --release` |
| **R5** | Tree, fmt, publish check | `./scripts/check-tree.sh` and `./scripts/concurrent-build.sh publish-check` |
| **R6** | Full CI gate, once | `./scripts/ci.sh` |
| **R7** | Consumer tarball & workspace smoke | `./scripts/concurrent-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` |
| **R14** | Force generate hook | `./scripts/concurrent-build.sh generate --force` |
| **R15** | Targeted generate hook | `./scripts/concurrent-build.sh generate <Pkg>` |

## 3. Reference service, end-to-end tests and load benchmark

| Command | Role |
| --- | --- |
| `moon test --target native examples/todo` | Unit tests (all targets) and native end-to-end tests of the reference todo service on `127.0.0.1:0`. |
| `./scripts/e2e-todo.sh` | Build `examples/todo/main` and smoke-test the binary: `migrate`, `seed`, `serve`, CRUD with curl, real SIGTERM during a slow upload (drain, exit 130). Runs as `ci.sh` step 4b. |
| `moon test docs/guides` | Compile and run every `moonbit check` snippet of the guides in `docs/guides/*.mbt.md`. |
| `./scripts/bench-http.sh` | Manual load benchmark (not in CI): release builds of `examples/loadgen` and `examples/todo`, plain HTTP / todo / RPC scenarios; `DURATION=<s>`, `AB=1` for an `ab -k` cross-check. Results: [`docs/PERFORMANCE.md`](docs/PERFORMANCE.md). |
