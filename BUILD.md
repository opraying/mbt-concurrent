# Build, Test & Packaging Guide (`opraying/concurrent`)

How to check, test, run examples, and package consumer SDKs for pure-MoonBit `opraying/concurrent`.
Invariants live in [`AGENTS.md`](AGENTS.md).

## 1. Prerequisites

- MoonBit toolchain (`moon` / `moonc` v0.10.22+ with built-in `moonbitlang/core/async`).
- Zero external registry or npm dependencies.

## 2. Unified CLI and Forced Recipes

| Command | Role |
| --- | --- |
| `./scripts/concurrent-build.sh generate [Pkg ...] [--with-deps] [-j N] [--force] [--check]` | Pure-MoonBit generate hook (no-op stamp). |
| `./scripts/concurrent-build.sh check [Pkg ...]` | Run ONE `moon check --deny-warn --target native` and ONE `moon check --deny-warn --target js`. |
| `./scripts/concurrent-build.sh test [args...]` | Run `moon test` on both `native` and `js`. |
| `./scripts/concurrent-build.sh build <path>` / `run <path>` | `moon build` / `moon run` (`MOON_TARGET=native\|js`). |
| `./scripts/concurrent-build.sh pack [--generate] [--check]` | Stage consumer tarball `_release/concurrent-<version>.tar.gz`. |
| `./scripts/concurrent-build.sh publish-check` | Tree invariants, 0-warning dual-target check, and `.moonignore` archive check. |
| `./scripts/concurrent-build.sh fmt` / `fmt-check` | Format / check MoonBit sources via `moonfmt`. |

| # | Situation | Command |
| --- | --- | --- |
| **R1** | Stamp one package | `./scripts/concurrent-build.sh generate <Pkg> --with-deps` then `check` |
| **R2** | Stamp all packages | `./scripts/concurrent-build.sh generate` then `check` |
| **R3** | 0-warning dual-target check | `./scripts/concurrent-build.sh check` |
| **R4** | Runtime tests | `./scripts/concurrent-build.sh test` or `test --release` |
| **R5** | Tree, fmt, publish check | `./scripts/check-tree.sh` and `./scripts/concurrent-build.sh publish-check` |
| **R6** | Full CI gate, once | `./scripts/ci.sh` |
| **R7** | Consumer tarball & workspace smoke | `./scripts/concurrent-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` |
| **R14** | Force generate hook | `./scripts/concurrent-build.sh generate --force` |
| **R15** | Targeted generate hook | `./scripts/concurrent-build.sh generate <Pkg>` |
