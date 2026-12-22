# concurrent (`mbt-concurrent`)

Pure-MoonBit structured concurrency, protocol & platform SDK (`opraying/concurrent`, `native+wasm+js`, `preferred_target = "native"`): 38 packages total — 10 pure-sync zero-FFI packages (`Concurrent`, `ConcurrentKernel`, `Config`, `Crypto`, `Data`, `Protobuf`, `Schema`, `Stm`, `Cbor`, `Asn1`) plus 28 `moonbitlang/core/async` and host-platform packages (FFI isolated in `SqlSqlite`, `SqlD1`, and `PlatformCloudflare` only).

## Layout

| Path | Role |
| --- | --- |
| `Concurrent/`, `Data/`, `Config/`, `Stm/`, `Schema/`, `Protobuf/`, `Crypto/`, `Cbor/`, `Asn1/` | Pure synchronous zero-FFI foundation (`native+wasm+js`, zero `core/async`) |
| `Async/`, `Schedule/`, `Layer/`, `State/`, `Persistence/`, `Resilience/`, `Stream/` | Structured concurrency (`Task`, `Fiber`, `Scheduler`, `Layer`, `Channel`, `Stream`, `Sink`, `CircuitBreaker`, `RateLimiter`) |
| `Observe/`, `Otlp/`, `Testing/`, `Encoding/` | Observability (`Logger`, `Tracer`, `MetricRegistry`, OTLP/Prometheus), shrinking property tests, wire/text encodings |
| `Platform/`, `PlatformCloudflare/`, `Net/`, `Http/`, `Cli/`, `HttpApi/`, `Rpc/` | Tri-target platform services, Cloudflare Workers runtime/bindings (`fetch`, `R2`, `KV`, `ServiceBinding`, `Cache`, `Access`, `DO`, `Queues`, `CfMemory`), TCP/TLS/WebSocket/DNS, HTTP client/server, CLI, typed HttpApi & RPC |
| `Sql/`, `SqlPg/`, `SqlSqlite/`, `SqlD1/`, `Redis/`, `Ai/` | Effect-style SQL abstraction, PostgreSQL, SQLite, and Cloudflare D1/DO-SQLite drivers (FFI isolated in `SqlSqlite`, `SqlD1`, and `PlatformCloudflare` only), a pure-MoonBit Redis RESP client with Persistence stores, and the Effect AI language-model SDK |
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

- **Strict `core/async` isolation**: `Concurrent/`, `Data/`, `Config/`, `Stm/`, `Schema/`, `Protobuf/`, `Crypto/`, `Cbor/`, and `Asn1/` MUST NOT import `moonbitlang/core/async` (`scripts/check-tree.sh` enforces it).
- **Zero raw FFI / zero `%identity`**: All packages declare `supported_targets = "native+wasm+js"`. The SDK has zero `extern` declarations and zero unsafe type-punning, except the documented `SqlSqlite`, `SqlD1`, and `PlatformCloudflare` host-engine drivers, which isolate FFI (`extern "c"`, `extern "js"`, and moonrun `moonbitlang/sqlite` imports) in those packages only (`scripts/check-tree.sh` enforces the exception).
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

## Workspace & Temporary Files

- **Shared workspace**: Build/test via `source "$HOME/.cache/mbt/workspaces/core/env.sh"` (one shared `_build/` + `ccache`). Never leave in-repo `_build/`, `.mooncakes/`, or `moon.work` (`mbt-workspace ws hygiene --clean`), and keep registry pins only in `moon.mod`.
- **Temp files (`scratchpad/`)**: Put all agent temp files, logs, screenshots, and probes in `scratchpad/` (gitignored & `.moonignore`d) — never `/tmp`, `$TMPDIR`, or `$HOME`. Never commit or import it.
- **Ephemeral workspaces (exception, must expire)**: A non-core workspace is allowed ONLY for an isolated branch override, a custom member subset absent from core, or parallel-session isolation. It MUST be named with task + date (`$HOME/.cache/mbt/workspaces/<task>-<MMDD>` or `scratchpad/<task>-ws-<MMDD>`) and MUST be deleted at task end. Backstop collector: `mbt-workspace ws gc --clean` (default expiry 48h; `core` and `proofs/` are never collected). Unnamed or undated workspaces are garbage by definition.
- **Task-end cleanup contract (proof-only retention)**: A task is NOT done until cleanup runs. Delete every build workspace/directory you created (cache workspaces, trial `*-ws` dirs, in-repo `_build/`, introduced `node_modules/`/`target/`), then run `mbt-workspace ws hygiene --clean`. Retain ONLY acceptance/handoff proof under `scratchpad/proofs/<MMDD>-<task>/`: screenshots of finished pages, trimmed logs for failures/blockers, and a short report — enough for a human to verify the result and continue the work. Limits per proof dir: at most 20 files and 100 MB total (one representative screenshot per page; tail logs and redact secrets). Everything else left in `scratchpad/` becomes garbage. The final reply MUST carry a cleanup line — `Cleanup: deleted <dirs>; proofs retained at <path> (<n> files, <size>)` — no cleanup line means the task is incomplete.
- **Recovery**: Missing/moved repo → re-run `mbt-workspace ws init ...`; isolated branch build → `mbt-workspace ws init --workspace-dir "$HOME/.cache/mbt/workspaces/<branch>" --override <mod>=<dir>`.

## Development & Release Workflow

- **Daily loop**: Load workspace env → edit across repos → run checks/tests → sync `pkg.generated.mbti` (`moon info`) → commit with Conventional Commits (`feat:`, `fix:`, `feat!:`/`BREAKING CHANGE:` for public API changes, `docs:`/`test:`/`chore:` for non-release changes).
- **No manual versioning**: Never bump `moon.mod` `version`, tag `v*`, or run `moon publish` manually; keep `.moonignore` / `.mbtx` prebuilds clean (`mbt-workspace ci package-audit`).
- **Milestones**: Versioning, `CHANGELOG.md`, `moon work sync` pins, `MOON_WORK=off` gating, consumer acceptance, and publishing are automated in `mbt-workspace` (`milestone plan` → `run` → `remote`; see `mbt-workspace/RELEASE_FLOW.md`).
