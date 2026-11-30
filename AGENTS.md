# concurrent (`mbt-concurrent`)

Pure-MoonBit structured concurrency toolkit (`opraying/concurrent`, `0.1.0`): zero-FFI `native+js` sync foundation (`Concurrent`, `Stm`) plus isolated `moonbitlang/core/async` runtime (`Async`).

## Layout

| Path | Role |
| --- | --- |
| `Concurrent/` | Pure synchronous foundation (`supported_targets = "native+js"`, zero `core/async`, zero FFI). |
| `Stm/` | Exception-safe optimistic STM (`supported_targets = "native+js"`, zero `core/async`, zero FFI). |
| `Async/` | Isolated `moonbitlang/core/async` structured concurrency, synchronization, suspending STM, and dynamic fiber supervision (`supported_targets = "native+js"`). |
| `examples/` | Runnable dual-target examples (`examples/hello`, `examples/workbench`). |
| `scripts/` | `concurrent-build.sh`, `ci.sh`, `check-tree.sh`, `check-fmt.sh`, `check-mbt-idioms.mjs`, `idiom-ratchet.json`, `pack-sdk.sh`, `test-sdk-consumer.sh`, `new-app.sh`, `api-snapshot.sh`. |

## Invariants

- **Strict `core/async` isolation**: `Concurrent/` and `Stm/` MUST NOT import `moonbitlang/core/async` (enforced by `scripts/check-tree.sh`). Only `Async/` (and async examples/tests) may import `moonbitlang/core/async`.
- **Zero raw FFI**: All packages declare `supported_targets = "native+js"` and contain zero `extern` declarations.
- **No generated TypeScript or JavaScript in git**: `check-tree.sh` rejects any tracked/unignored `.ts`/`.js`/`.mts`/`.cjs` files.
- **Idiom & ratchet hygiene**: Every `pub fn` has a `///` doc comment, uses `snake_case`, accepts `ArrayView[T]` instead of `Array[T]`, avoids `#derive(Show)` and legacy `Result[_, Int]`, and passes `node scripts/check-mbt-idioms.mjs` with `0` regressions.
- **Single-process checking**: `./scripts/concurrent-build.sh check` runs ONE `moon check --deny-warn` per target (`native`, `js`), never per-package loops.
- **No machine-local paths**: Resolve tools via `PATH`, `MOON_HOME`, and `API_BASELINE_DIR`.

## Forced Recipes

| # | Situation | Command (from repo root) | Forbidden substitutes |
| --- | --- | --- | --- |
| R1 | Regenerate / stamp one package | `./scripts/concurrent-build.sh generate <Pkg> --with-deps` then `check` | per-pkg loops; `ci.sh` |
| R2 | Regenerate / stamp all packages | `./scripts/concurrent-build.sh generate` then `check` | manual `_build` deletes |
| R3 | Whole-module 0-warning check (`native` + `js`) | `./scripts/concurrent-build.sh check` | `for p in ...; moon check` |
| R4 | Package unit tests (debug and release) | `./scripts/concurrent-build.sh test` / `test --release` | skipping either target |
| R5 | Tree, formatting, and packaging checks | `./scripts/check-tree.sh`, `./scripts/concurrent-build.sh fmt-check`, `./scripts/concurrent-build.sh publish-check` | skipping `--check` |
| R6 | Full CI gate (**once** at end) | `./scripts/ci.sh` | running `ci.sh` per save |
| R7 | Consumer SDK tarball & standalone smoke | `./scripts/concurrent-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` | packing without `--check` |
| R14 | Force generate hook | `./scripts/concurrent-build.sh generate --force` | `rm -rf _build` |
| R15 | Targeted generate hook | `./scripts/concurrent-build.sh generate <Pkg>` | ad-hoc scripts |

## Emitter and Performance Guardrails

- **Write-if-changed**: Pure-MoonBit source tree (no codegen emitter); keep `moon info` and `moonfmt` idempotent so warm `moon check` stays incremental.
- **Regression check**: After modifying build or packaging scripts, run `../../mbt-platforms/verify-script-ux.sh` and `../../mbt-platforms/bench-platforms.py --help`.
