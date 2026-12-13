# concurrent (`mbt-concurrent`)

Pure-MoonBit structured concurrency, protocol & platform SDK (`opraying/concurrent`, `native+wasm+js`, `preferred_target = "native"`): zero-FFI pure-sync foundation (`Concurrent`, `Data`, `Config`, `Stm`, `Schema`, `Protobuf`, `Crypto`) plus 26 isolated `moonbitlang/core/async` packages.

## Layout

| Path | Role |
| --- | --- |
| `Concurrent/`, `Data/`, `Config/`, `Stm/`, `Schema/`, `Protobuf/`, `Crypto/` | Pure synchronous zero-FFI foundation (`native+wasm+js`, zero `core/async`) |
| `Async/`, `Schedule/`, `Layer/`, `State/`, `Persistence/`, `Resilience/`, `Stream/` | Structured concurrency (`Task`, `Fiber`, `Scheduler`, `Layer`, `Channel`, `Stream`, `Sink`, `CircuitBreaker`, `RateLimiter`) |
| `Observe/`, `Otlp/`, `Testing/`, `Encoding/` | Observability (`Logger`, `Tracer`, `MetricRegistry`, OTLP/Prometheus), shrinking property tests, wire/text encodings |
| `Platform/`, `Net/`, `Http/`, `Cli/`, `HttpApi/`, `Rpc/` | Tri-target platform services, TCP/TLS/WebSocket/DNS, HTTP client/server, CLI, typed HttpApi & RPC |
| `Sql/`, `SqlPg/`, `SqlSqlite/`, `Redis/`, `Ai/` | Effect-style SQL abstraction, PostgreSQL and SQLite drivers (FFI isolated in `SqlSqlite` only), a pure-MoonBit Redis RESP client with Persistence stores, and the Effect AI language-model SDK |
| `examples/`, `tests/` | `examples/{hello,workbench}`, `tests/production_stress` |
| `scripts/` | `concurrent-build.sh`, `ci.sh`, `check-tree.sh`, `check-fmt.sh`, `check-mbt-idioms.mjs`, `api-matrix.mjs`, `pack-sdk.sh`, `test-sdk-consumer.sh`, `new-app.sh`, `api-snapshot.sh` |
| `BUILD.md`, `README.md` | Build cookbook and human introduction |

## Scope

Effect reference: 4.2.0. In scope: the root Effect modules and the `testing`, `persistence`, `http`, `http-api`, `process`, `socket`, `net`, `observability`, `encoding`, `cli`, `rpc`, `protobuf`, `crypto`, `jose`, `devtools`, `sql`, `graphql`, `schema` and `ai` directories of Effect 4.2.0. `node scripts/api-matrix.mjs` scans them; single modules that do not apply (the JS Schema code-generation compilers `schema/SchemaCompiler`, `SchemaJITCompiler` and `SchemaAOTCompiler`, ...) are listed as skipped with a reason. `schema/Model` and `schema/VariantSchema` are implemented in `Schema` (`Model`, `VariantSchema`, `VariantStruct`, `VariantField`, `Record`).

Out of scope: these directories are not scanned. `API_MATRIX.md` lists each one with its reason and modules, and the script fails on a directory that is neither scanned nor excluded. Keep this section, the README and `API_PARITY.md` in sync with `scripts/api-matrix.map.json` (`includeDirs`, `excludeDirs`).

| Effect `src/` directory | Why it is not ported |
| --- | --- |
| `workflow/`, `cluster/`, `eventlog/` | Shelved (decided 2026-12-02) |
| `workers/` | JS Web Worker runtime (Worker, SharedMemory, Transferable): out of scope |
| `reactivity/` | Covered by `opraying/reactive` (mbt-reactive) |
| `ui/` | Covered by `opraying/ui` (mbt-effect-ui) |
| `chat/` | LLM chat layer: out of scope, see `opraying/agent` |
| `internal/` | Private implementation modules, not exported by `effect` |

## Invariants

- **Strict `core/async` isolation**: `Concurrent/`, `Data/`, `Config/`, `Stm/`, `Schema/`, `Protobuf/`, and `Crypto/` MUST NOT import `moonbitlang/core/async` (`scripts/check-tree.sh` enforces it).
- **Zero raw FFI / zero `%identity`**: All packages declare `supported_targets = "native+wasm+js"`. The SDK has zero `extern` declarations and zero unsafe type-punning, except the documented `SqlSqlite` host-engine driver, which isolates FFI (`extern "c"`, `extern "js"`, and moonrun `moonbitlang/sqlite` imports) in that package only (`scripts/check-tree.sh` enforces the exception).
- **Cancellation hygiene**: Async callbacks catching `Defect` must distinguish `Cancelled` via `@async.handle_cancellation`; teardown under cancellation uses `@async.protect_from_cancel`; waiter registrations clean up in `defer`.
- **Idiom & tree hygiene**: Zero tracked `.ts`/`.js`/`.mts`/`.cjs` (`check-tree.sh`); every `pub fn` has `///` docs, `snake_case`, `ArrayView[T]` inputs, and 0 regressions in `node scripts/check-mbt-idioms.mjs`.
- **Single-process checking & loop bans**: `./scripts/concurrent-build.sh check` runs ONE `moon check --deny-warn` per target (`native`, `wasm`, `js`). Never loop `for p in ...; moon check`, never `rm -rf _build` first, and never run `ci.sh` per save.
- **Dependencies**: `moonbitlang/x` is the only external module allowed (`scripts/check-tree.sh` enforces it). Wrap its primitives in Effect-style APIs instead of re-implementing them.
- **API changes**: Pre-1.0 fast iteration — breaking changes are allowed when they give a better API. Record each one in `CHANGELOG.md`, then re-save the baseline with `./scripts/api-snapshot.sh save "$API_BASELINE_DIR"` so `ci.sh` step 8 passes.
- **No machine-local paths or credentials**: Resolve tools via `PATH`, `MOON_HOME`, and `API_BASELINE_DIR`.
- **Wire compatibility with Effect**: Data encodings, wire formats and standards (JSON/NDJSON/JSON-RPC envelopes, Schema JSON codecs and JSON Schema, OpenAPI documents, HTTP error bodies, Base64/Hex, OTLP payloads, log/metric text formats, Duration/DateTime/Cron text, Cookies/headers/URL params) MUST produce exactly what Effect 4.2.0 produces, so our services interoperate with Effect (TypeScript) services. This holds even where Effect deviates from the RFC or spec (e.g. keep Effect's JSON-RPC error codes). The oracle suites (`node scripts/oracle/gen.mjs`) and the interop tests (`scripts/interop/run.sh`) check it. An entry in `scripts/oracle/allowlist.json` about encoding or wire output is a bug to fix. Only differences forced by the language (e.g. 32-bit `Int` vs JS number range, `Json` having no `undefined`) may stay allowlisted, each with a precise reason.

## Forced Recipes

| # | Situation | Command (from repo root) | Forbidden substitutes |
| --- | --- | --- | --- |
| R1 | Regenerate / stamp one package | `./scripts/concurrent-build.sh generate <Pkg> --with-deps` then `check` | per-pkg loops; `ci.sh` |
| R2 | Regenerate / stamp all packages | `./scripts/concurrent-build.sh generate` then `check` | manual `_build` deletes |
| R3 | Whole-module 0-warning check (`native` + `wasm` + `js`) | `./scripts/concurrent-build.sh check` | `for p in ...; moon check` |
| R4 | Package unit tests (debug and release) | `./scripts/concurrent-build.sh test` / `test --release` | skipping targets |
| R5 | Tree, formatting, and packaging checks | `./scripts/check-tree.sh`, `./scripts/concurrent-build.sh fmt-check`, `./scripts/concurrent-build.sh publish-check` | skipping `--check` |
| R6 | Full CI gate (**once** at end) | `./scripts/ci.sh` | running `ci.sh` per save |
| R7 | Consumer SDK tarball & standalone smoke | `./scripts/concurrent-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` | packing without `--check` |
| R14 | Force generate hook | `./scripts/concurrent-build.sh generate --force` | `rm -rf _build` |
| R15 | Targeted generate hook | `./scripts/concurrent-build.sh generate <Pkg>` | ad-hoc scripts |

## Guardrails

- **Write-if-changed**: Pure-MoonBit source tree (no codegen emitter); keep `moon info` and `moonfmt` idempotent so warm `moon check` stays incremental.
- **Regression check**: After modifying build or packaging scripts, run `../../mbt-platforms/verify-script-ux.sh` and `../../mbt-platforms/bench-platforms.py --help`.

## Workspace, Temp Artifacts & Release

- **Shared external workspace (`mbt-workspace`)**: Develop, check, and test this repo as a member of the shared external workspace (`source "$HOME/.cache/mbt/workspaces/core/env.sh"`, initialized via `mbt-workspace ws init`) so all 32 `opraying/*` modules and consumers share one external `_build/` + `ccache`. Do not create or commit in-repo `_build/`, `.mooncakes/`, or `moon.work` (`mbt-workspace ws hygiene` enforces zero in-repo build artifacts); committed `moon.mod` keeps registry version pins only (never `path =` or machine-local paths).
- **Project-local temp & verification artifacts (`scratchpad/`)**: Place all agent-generated temporary files, verification logs, screenshots, recordings, and one-off scripts inside this repo's gitignored & `.moonignore`d `scratchpad/` directory — **never** write to `/tmp`, `$TMPDIR`, or `$HOME`. Never import from or commit `scratchpad/`.
- **Zero-bump daily dev & milestone releases**: Do **not** manually bump `version` in `moon.mod`, edit `pub fn version()`, tag `v*`, or run `moon publish` after edits. Use Conventional Commits (`feat:`, `fix:`, `feat!:` / `BREAKING CHANGE:` for public API removals or signature changes, `docs:`/`test:`/`chore:` for non-release commits) and keep `pkg.generated.mbti` synced (`moon info`). Versioning (`0.x`: breaking → minor, feat/fix → patch), `CHANGELOG.md`, downstream `moon work sync` pins, isolated `MOON_WORK=off` registry gate + `ci package-audit`, consumer acceptance (`holt`, `verx-studio`, `design-studio`), and publishing are automated at milestones via `mbt-workspace` (`milestone plan` → `milestone run` → `milestone remote`; see `mbt-workspace/RELEASE_FLOW.md`).
