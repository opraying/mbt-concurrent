# Wave 13 parity audit: SQLite, Redis, and Effect AI

This file records the Wave 13 SQLite, Redis, and AI slices against Effect 4.2.0. It does not replace earlier wave audits.

## SQLite host-engine driver

This slice records the Wave 13 SQLite work against Effect 4.2.0 `@effect/sql` / `@effect/sql-sqlite-node`. It does not cover Redis or AI, and it does not replace earlier wave audits.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10 / 11 / 12.

## Sql: `makeSqliteAcquirers` (mapped)

| Effect export | Outcome |
|---|---|
| `sql/SqlClient.makeSqliteAcquirers` | **fixed:** implemented as `@Sql.SqlClient::make_sqlite_acquirers` in the FFI-free `Sql` package. One shared connection is leased through an internal `MultiSemaphore(1)`. After a failed `COMMIT` cleanup the acquirer is poisoned. `ROLLBACK` issued when no transaction is active is swallowed (`is_no_transaction_error`). Callers pass `acquirer`, `transaction_acquirer`, `on_commit_failure`, and `is_transaction` into `SqlClient::make`. |
| `sql/SqlClient.activeTransactionConnection` | **noted:** unchanged. There is no ambient fiber context; `with_transaction` passes a transaction-bound `SqlClient` to its callback (`SqlClient::in_transaction` reports it). |

Tests: `Sql/sqlite_acquirers_test.mbt` (lease / serialize, inactive `ROLLBACK` swallow).

## SqlSqlite: host-engine `SqliteClient`

`SqlSqlite` is the documented raw-FFI exception (`AGENTS.md`, `README.md`, `moon.mod`, `scripts/check-tree.sh`). FFI stays inside this package. The public client follows Effect `SqliteClient`: `make`, `make_memory`, `scoped`, `layer`, `layer_config`, `close`, and `backup` (`VACUUM INTO`). Writable clients begin with `BEGIN IMMEDIATE` (plain `BEGIN` when `read_only`). WAL is enabled unless `disable_wal` or `read_only` is set. `busy_timeout` defaults to 5 seconds. The MoonBit field is `read_only` because `readonly` is reserved.

| Target | Engine | Outcome |
|---|---|---|
| native | Vendored official SQLite 3.49.1 amalgamation (`SqlSqlite/vendor/`, public domain; no system `libsqlite3`) | **verified:** in-memory and file-backed tests pass. |
| wasm | moonrun `moonbitlang/sqlite` host imports (pinned moonrun) | **verified:** in-memory tests pass. The host has no `sqlite3_get_autocommit` or `sqlite3_last_insert_rowid`; the engine tracks transactions from SQL tags (`engine_note_sql`) and reports `last_insert_rowid` as `0`. |
| js | Node.js 22.5+ `node:sqlite` (`process.getBuiltinModule`) | **verified:** in-memory and file-backed tests pass. |

### Host limits (wasm)

| Area | Outcome |
|---|---|
| `PRAGMA busy_timeout` / `PRAGMA journal_mode = WAL` | **noted:** moonrun's SQLite authorizer returns `SQLITE_AUTH` for these connect pragmas. `configure_connection` skips a host-denied pragma so the client can still open. WAL failures on `:memory:` are also ignored. Native and js still apply the pragmas and fail on unexpected errors. |
| File-backed databases | **noted:** file tests are compiled for native and js only. wasm coverage is in-memory. |
| `last_insert_rowid` | **noted:** always `0` on wasm (API missing on the host). |
| Autocommit | **noted:** wasm `engine_is_transaction` is SQL-tag tracking, not `sqlite3_get_autocommit`. |

### Implementation notes

- Isolated engines: `engine_native.mbt` (C stub + amalgamation, `SQLITE_THREADSAFE=1`, URI + `FULLMUTEX` open flags), `engine_wasm.mbt` (host imports; open uses the host null-handle as VFS), `engine_js.mbt` (handle table on `globalThis`; `js_step` uses `columns().length` so queries call `all()` and DML calls `run()` once; column kind does not call a MoonBit extern from JavaScript).
- `engine_note_sql` is a wasm transaction-tag hook; native and js provide a no-op so call sites stay shared.
- Blob values use `Bytes::from_array` (this toolchain has no `Bytes::make`).
- `backup` is `VACUUM INTO` plus `PRAGMA page_count` on the destination when it can be opened.

Allowlist: no new oracle allowlist entries (this slice has no Effect oracle suite).

## Tests and checks

Recorded 2026-12-04 (Asia/Hong_Kong) in the `wave13-sqlite` worktree, toolchain `moon` 0.1.20261119 / `moonc` v0.10.22+124d61d05 via `PATH`.

| Command | Result |
|---|---|
| `moon test --target native --deny-warn SqlSqlite Sql` | 46 passed, 0 failed |
| `moon test --target wasm --deny-warn SqlSqlite Sql` | 44 passed, 0 failed (no file-backed tests on wasm) |
| `moon test --target js --deny-warn SqlSqlite Sql` | 46 passed, 0 failed |
| `./scripts/concurrent-build.sh check SqlSqlite Sql` | ok (`native`, `wasm`, `js`, `--deny-warn`) |

In-memory coverage (all three targets): `CREATE` / `INSERT` / `SELECT`, parameter binding, `with_transaction` commit and rollback, nested savepoint, unique-constraint classification, `layer_memory`, `layer_config`, sqlite dialect identifier quoting. File-backed coverage (native and js): persist across close/reopen, and backup.

## Redis client and Persistence Redis stores

This file records the Redis slice only. It does not cover SQLite or AI work, and it does not replace `docs/AUDIT_WAVE12.md`.

Effect reference: 4.2.0 (`/Users/kee/Workspace/github/mbt-effect/node_modules/effect/src`, especially `persistence/Redis.ts` and the Redis store constructors in `Persistence.ts`, `RateLimiter.ts`, `CircuitBreaker.ts`, and `PersistedQueue.ts`). Matrix: `EFFECT_SRC` set to that tree, `node scripts/api-matrix.mjs`.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10 / 11 / 12.

## Redis

The 2026-12-01 “Redis out of scope” decision is revoked. `persistence/Redis` is mapped, and the previously n/a Redis store constructors are implemented on types in the new root package `Redis` (same pattern as `Sql` / `SqlPg`: the package owns the client and the Persistence/Resilience stores).

`Redis` is a pure-MoonBit RESP2 client over `@Net` (`native+wasm+js`, no FFI, not moonredis). A command pool and a reserve pool are `@State.AsyncPool`. `rediss://` uses `@Net.Socket::connect_tls`. Lua scripts from Effect 4.2.0 are embedded and addressed by SHA-1 (`@Crypto.Digest`, matching Redis `SCRIPT LOAD`).

### API matrix (verified)

Generated totals after this wave: **283 mapped modules | 3,445 same + 165 alias = 3,610 matched | 0 elsewhere | 360 n/a | 0 missing | 0 modules without counterpart | 67 skipped modules**.

| Effect module | Exports covered | Outcome |
|---|---|---|
| `persistence/Redis` | `make`, `script` | **fixed:** un-skipped. `@Redis.Redis::make` (pooled TCP/TLS client) and `@Redis.Redis::script`. Coverage 100%. `send`, `eval`, `reserve`, `subscribe`, `from_url`, `scoped`, `layer`, and `layer_config` are methods on the service or extra constructors (ours-only in the matrix; Effect exposes `send` / `eval` / `reserve` / `subscribe` as service fields, not module value exports). |
| `persistence/Persistence` | `layerBackingRedis`, `layerRedis` | **fixed:** `@Redis.ResultPersistenceRedis::layer_backing_redis` and `layer_redis`. Remaining n/a are the SQL-backed layers only. |
| `persistence/RateLimiter` | `makeStoreRedis`, `layerStoreRedis`, `layerStoreRedisConfig` | **fixed:** `@Redis.RateLimiterRedis::*`. Coverage 100%. |
| `persistence/CircuitBreaker` | `layerStoreRedis`, `layerStoreRedisConfig` | **fixed:** `@Redis.CircuitBreakerRedis::*`. Coverage 100%. (`make_store_redis` is also provided, ours-only.) |
| `persistence/PersistedQueue` | `makeStoreRedis`, `layerStoreRedis` | **fixed:** `@Redis.PersistedQueueRedis::*`. Coverage 100%. (`make_factory_redis` is ours-only.) |

### Semantics that differ from Effect by design (noted)

| Area | Effect 4.2.0 | This SDK | Status |
|---|---|---|---|
| `Redis.make` | Builds a service from caller-supplied send/subscribe/eval/reserve operations (the package does not open sockets). | `@Redis.Redis::make` / `from_url` / `scoped` open a pooled `@Net` client (AUTH, SELECT, TLS). There is no make-from-raw-ops constructor. | **noted:** leftover. The matrix name `make` is the pooled constructor. |
| ResultPersistence TTL | Redis-native `SET … PX`. | Values go through Redis `KeyValueStore` and MoonBit's `[value, expires]` envelope (`ResultPersistence::from_kv`). | **noted:** leftover by the chosen KV shape, not a missing store. |
| Persisted queue `poll` | Waiting `take` / long-poller. | Non-blocking `takeRedis` (batch 1) plus opportunistic `expireAll` / `resetQueue`. Callers loop if they want to wait. | **noted:** leftover. |
| Lock refresh | Background fiber refreshes claim locks. | Opportunistic refresh on poll/settle, plus a scope finalizer when `scope` is passed to `make_store_redis`. No daemon fiber unless the caller provides a `TaskGroup`. | **noted:** leftover for long handlers without a scope/group. |
| `subscribe` reconnect | Node/Deno subscribers reconnect and re-subscribe after interruption; Bun does not. | Scope-bound subscription on a reserved connection; no automatic reconnect. | **noted:** leftover. |
| JS TLS (`rediss://`) | Host TLS. | `@Net.Socket::connect_tls` returns `UnsupportedError` on the js target, same as the rest of `@Net`. | **noted:** same as SqlPg / Net. |

### Tests (verified)

- Unit tests: RESP encode/decode, URL parsing, key escaping, `NOSCRIPT` detection, SHA-1 stability of the CAS script.
- Fake-socket tests (`@Net.Socket::pair`): PING/SET/GET/DEL, AUTH handshake, Redis `KeyValueStore` compare-and-set via `SCRIPT LOAD` / `EVALSHA`, `reserve`.
- Live tests in `Redis/redis_live_test.mbt` are **native only** and no-ops unless `MBT_REDIS_URL` is set (for example `redis://127.0.0.1:6379/15`). Default `moon test` and CI do not require a Redis server.

Commands run on this branch:

- `./scripts/concurrent-build.sh check Redis` — clean on the claimed targets.
- `moon test -p Redis --target native` — 65 passed, 0 failed (5 live tests skipped without `MBT_REDIS_URL`).
- `moon test -p Redis --target wasm` — 60 passed, 0 failed.
- `moon test -p Redis --target js` — 60 passed, 0 failed.

## Effect 4.2.0 AI language-model SDK

Every case is recorded from Effect 4.2.0 (`effect/src/ai/`) and exercised by `Ai/ai_test.mbt` on `native`, `wasm`, and `js`. This document covers only the AI slice. It does not replace `docs/AUDIT_WAVE12.md`.

**Status words:** fixed / allowlisted / noted / open / verified — same as earlier waves.

## Scope

The 23 previously skipped Effect `ai/*` LLM modules are now implemented in the new `@Ai` package (pure MoonBit, `native+wasm+js`, zero FFI). `Mcp*` is unchanged in this wave except that `McpClient.toolkit` remains n/a (converting MCP server tools into an `Ai.Toolkit` would add an `Ai` dependency to `Mcp` and was left as follow-up). `chat/*` is still out of scope.

HTTP providers are not called in unit tests. `LanguageModel::scripted` is the in-repo stand-in for `LanguageModel.make`. `AgUiServer` lands the Effect API surface (`endpoint`, `handler`, `layerHttp`, `agent`, `agentHandler`, `RunInput`) without mounting a live `HttpApi` router.

## Modules implemented

| Effect module | MoonBit | Notes |
|---|---|---|
| `AiError` | `AiError`, `AiErrorReason`, `ai_illegal` | `module`/`method` are reserved; fields are `source` / `operation`. `IllegalArgumentError` is wrapped as `AiIllegalArgumentError` because the Concurrent struct is not a raise-able error type. |
| `Prompt` | `Prompt`, `Message`, `PromptPart` | `concat`, `set_system`, `prepend_system`, `append_system`, `from_response_parts` follow Effect (prepend/append keep the original system message and insert a combined leading one). |
| `Response` | `ResponsePart`, usage / finish helpers | Streaming and complete part constructors. |
| `Tool` / `Toolkit` | `Tool`, `Toolkit` | Default execution is `Server`. Client-executed tools have no handler. |
| `LanguageModel` | `LanguageModel`, `GenerateOptions` | `generate_text` / `generate_object` / `stream_text`; tool resolution is one-shot per call. |
| `Chat` | `Chat` | In-memory history `Ref`. `export` is `export_history`. |
| `IdGenerator` | `IdGenerator` | Default `id_` + 16 alphanumeric characters. |
| `Tokenizer` | `Tokenizer` | `truncate` keeps the newest messages that fit. |
| `ResponseIdTracker` | `ResponseIdTracker` | Tracks by per-message `identity` (MoonBit has no JS object identity). |
| `Model` | `Model` | Layer-style provider/model name tags. |
| `Skill` | `Skill`, `SkillFrontmatter` | SKILL.md YAML frontmatter, `to_files` / `from_files`. |
| `Telemetry` | `add_span_attributes`, `add_gen_ai_annotations` | Observe attributes are `String`/`String`. |
| `Decision` / `DecisionModel` | `Decision`, `DecisionModel` | `classify` / `rate` / `probability` / `locate` / `make`; `decide` via `generate_object`. |
| `EmbeddingModel` / `TranscriptionModel` | same names | Hooks plus scripted-friendly constructors; no live provider. |
| `WorkloadIdentity` | `WorkloadIdentity` | URL checks and exchange body only; HTTP is left to the caller. |
| `OpenAiStructuredOutput` / `AnthropicStructuredOutput` | `to_codec_openai`, `to_codec_anthropic` | JSON Schema keyword/format filters. |
| `AgUi` / `AgUiSchema` / `AgUiServer` | same names | `protocolVersion = "1.0"`, `to_prompt`, `from_stream_parts`, `with_run_lifecycle`. Server is API surface without full HttpApi wiring. |

## API matrix (23 modules un-skipped; 0 missing)

`EFFECT_SRC` pointed at Effect 4.2.0. After this wave: **305** mapped modules, **0 missing**, **45** skipped (was 68). The 29 `ai/*` modules (MCP + the new LLM surface, including `TranscriptionModel`) are all mapped.

AI lowercase-export coverage: **112 same**, **6 alias**, **22 n/a**, **0 missing**.

### Still n/a (with reasons in `scripts/api-matrix.map.d/ai.json`)

| Effect export | Reason |
|---|---|
| `isAiError` / `isAiErrorReason` / `isPrompt` / `isMessage` / `isPart` / `isMcpClient*` | Runtime type guards; MoonBit types are matched statically |
| `Prompt.makePart` / `makeMessage` / `Response.makePart` | Typed constructors (`text_part`, `system_message`, `tool_call_response`, ...) instead of a string-tagged factory |
| `Chat.makePersisted` / `layerPersisted` | Persistence layers are not in this slice; `Chat` is an in-memory `Ref` of `Prompt` |
| `LanguageModel.defaultCodecTransformer` | Provider codec hook; no live HTTP provider is wired |
| `Tool.failureResultSchema` / `isEmptyParamsRecord` | TypeScript Schema / record helpers; tools take JSON Schema as `Json` |
| `McpClient.toolkit` | Follow-up: would convert MCP server tools into an `Ai.Toolkit` and add an `Ai` dependency to `Mcp` |

## Tests

`Ai/ai_test.mbt`: Prompt / Response / scripted `LanguageModel` / toolkit tool loop / client-executed tools skipped by the loop / Chat history / `AgUi.to_prompt` (trusted and untrusted, tool-result naming) / event lifecycle and JSON codecs.

Results (package `opraying/concurrent/Ai`): **11/11 passed** on `native`, `wasm`, and `js`. `moon check --deny-warn` and `./scripts/concurrent-build.sh check Ai` are clean on all three targets.

## Leftovers

- Live HTTP providers (OpenAI, Anthropic, …) and `AgUiServer` HttpApi/SSE router mounting
- `Chat.makePersisted` / `layerPersisted`
- `LanguageModel` multi-round `maxSteps` auto-loop (Effect `Chat.streamText` + `agent`)
- `McpClient.toolkit` glue
- `chat/*` remains out of scope

## Wave 13 hardening review

Recorded 2026-12-04 (Asia/Hong_Kong) on branch `wave13/harden` (worktree `~/.cursor/worktrees/mbt-concurrent/wave13-harden`), off local main `7904968`. This section appends review findings and fixes; it does not replace the landed SQLite, Redis, or AI sections above.

Three review passes covered correctness vs Effect 4.2.0, edge cases / cross-backend behavior, and tests. Changes stay on this feature branch and are not squash-merged to main here.

### Fixed

| Area | Issue | Fix |
|---|---|---|
| SqlSqlite (wasm) | `engine_note_sql` treated `ROLLBACK TO SAVEPOINT` as a full `ROLLBACK`, clearing the SQL-tag transaction flag while the outer transaction was still open. A later `on_commit_failure` rollback could then be skipped. | Shared `sql_closes_transaction` / `is_rollback_to_savepoint` helpers. Only a plain `ROLLBACK` / `ROLLBACK TRANSACTION`, `COMMIT`, or `END` clears the flag. |
| SqlSqlite (js) | `changes()` / `last_insert_rowid` were process-global, and `js_step` zeroed them after any statement with columns (`SELECT`, `INSERT … RETURNING`). `rows_affected` then disagreed with native/wasm. | Store counters on the per-database handle. After `all()`, read `SELECT changes(), last_insert_rowid()`. |
| SqlSqlite file tests | Paths were `/tmp/mbt-sql-sqlite-wave13-<engine>-<seq>.sqlite` with no cleanup, so leftover files accumulated and `VACUUM INTO` could fail on rerun when the destination already existed. | Unique paths (`engine` + timestamp + seq). Native tests `defer` `FileSystem::live().remove` of the db and `-wal`/`-shm`/`-journal` sidecars. js cannot use `FileSystem::live()` (it is `Unsupported`); `file_js_test.mbt` deletes with `node:fs` and asserts the files are gone. |
| Redis URL | `percent_decode` turned `+` into a space in userinfo, so `redis://:p@ss+word@host` lost a literal `+` in the password. | `+` is a space only in the query string. Userinfo, host, and path keep `+`. |
| Redis RESP | Bulk/array lengths less than `-1` (for example `$-2`) were accepted as null. | Only `-1` is null; any other negative length is a protocol error. |
| Redis subscribe | `RedisSubscription::take` called `read_value` without the session lock, so concurrent `take`s could interleave RESP reads. | `RedisConn::read_reply` holds the session lock. (`send` already locked around `read_value`; the mutex is not re-entrant.) |

### Tests added

- `SqlSqlite/engine_error_wbtest.mbt`: `ROLLBACK TO` vs full `ROLLBACK` / `COMMIT` / `END`.
- `SqlSqlite/client_test.mbt`: `INSERT … RETURNING` `rows_affected`, and `SELECT` keeping the last DML change count; nested savepoint then outer commit.
- `SqlSqlite/file_test.mbt` (native) and `SqlSqlite/file_js_test.mbt` (js): unique paths + cleanup; js uses `node:fs` because `FileSystem::live()` is unsupported there.
- `Redis/config_test.mbt`: literal `+` in a userinfo password; query `password=p@ss+word` still decodes `+` as space.
- `Redis/resp_test.mbt`: `$-2` / `*-2` rejected.

### Checks and tests run on this branch

`PATH` included `~/.moon/bin` (`moon` 0.1.20261119).

| Command | Result |
|---|---|
| `moon check --deny-warn -p SqlSqlite` (`native`, `wasm`, `js`) | ok |
| `moon check --deny-warn -p Redis` (`native`, `wasm`, `js`) | ok |
| `moon test --target native --deny-warn -p SqlSqlite` | **13 passed, 0 failed** |
| `moon test --target wasm --deny-warn -p SqlSqlite` | **11 passed, 0 failed** (no file-backed tests) |
| `moon test --target js --deny-warn -p SqlSqlite` | **13 passed, 0 failed** |
| `moon test --target native --deny-warn -p Redis` | **67 passed, 0 failed** (`MBT_REDIS_URL` unset; live tests no-op). Was 65 plus 2 new URL/RESP tests. |
| `moon test --target wasm --deny-warn -p Redis` | **62 passed, 0 failed**. Was 60 plus 2 new tests. |
| `moon test --target js --deny-warn -p Redis` | **62 passed, 0 failed**. Was 60 plus 2 new tests. |
| `./scripts/concurrent-build.sh check SqlSqlite Redis` | ok (`native`, `wasm`, `js`, `--deny-warn`) |

A first js test run on this branch still left timestamped `/tmp` databases because `@Platform.FileSystem::live()` is unsupported on js and `remove` failures were ignored. Cleanup for js now uses `node:fs` in `SqlSqlite/file_js_test.mbt`; native still uses `FileSystem::live()` in `file_test.mbt`. Tests assert the files are gone. A later `moon test --target js --deny-warn -p SqlSqlite` left no new temp DBs. Pre-existing leftovers from earlier Wave 13 runs (`/tmp/mbt-sql-sqlite-wave13-{,js-,native-}{1,2,3}.sqlite` from 18:23–18:25 HKT) were not deleted.

### Reviewed, left as-is (known leftovers or false alarms)

- wasm: no `get_autocommit` / `last_insert_rowid` (rowid 0; tx from SQL tags, now with the `ROLLBACK TO` fix). Connect pragmas skipped on `SQLITE_AUTH`. File tests remain native+js only.
- js `allowExtension: true` matches Effect 4.2.0 `@effect/sql-sqlite-node` (`SqliteClient.ts`). Not changed.
- Redis: no make-from-raw-ops; ResultPersistence uses `[value, expires]` rather than `PX`; queue `poll` is non-blocking; no lock-refresh daemon without a scope; no subscribe reconnect; js `rediss://` TLS is `@Net` `UnsupportedError`. Live tests still gated on `MBT_REDIS_URL` (unset in this run).
- AI: reviewed Prompt / Chat / Toolkit / LanguageModel / secure JSON parse. No additional correctness fix in this pass. Still n/a: type guards, `Chat.makePersisted`, live HTTP providers, `McpClient.toolkit`, AgUiServer HttpApi/SSE mounting, multi-round `maxSteps`, `chat/*`.
- `Chat.stream_text` still materializes via `generate_text` then re-emits parts (known leftover vs a true incremental stream).
- Did not start the Testing/Async oracles slice (`wave13/oracles` was left alone). No `Sql` / Persistence / AI source edits, so conflict risk with that work is low (docs only append to `docs/AUDIT_WAVE13.md`).
- API matrix was not regenerated (no mapped API or map-file changes).
- Did not push, open a PR, or squash onto main. The primary checkout was not modified.

## Testing and Async Effect oracles, and remaining n/a reasons

This section covers the leftover Testing/Async Effect oracles and the remaining empty n/a reasons. It does not replace the SQLite, Redis, or AI slices above.

### Oracles

Generated from Effect 4.2.0 with `EFFECT_DIR` pointing at `mbt-effect/node_modules/effect`:

`node scripts/oracle/gen.mjs testing async`

- **Testing** (31 cases): TestClock scripts and TestConsole single-string `*Lines`. Runner `Testing/oracle_testing_test.mbt` uses TestHarness, precomputes results, then looks them up with sync `oracle_check` (same pattern as `Layer/oracle_layer_test.mbt`). It waits for TestClock waiters (`pending_count` / `@async.pause`, stable for three pauses) before `adjust`, and interrupts leftover fibers before leaving `@async.with_task_group`. The fixture `log` field is filtered to `ConsoleLevel::Log` so `lines()` (all levels, aliased `log_lines`) is unchanged.
- **Async** (61 cases): Task combinators, Deferred, Latch, Semaphore, Fiber, and TestClock sleep / `timeoutOption` / race. Runner `Async/oracle_async_test.mbt` uses `@Concurrent.TestClock` and `@Async.Env::test_env` (no Testing import), with the same precompute, settle, and interrupt pattern. Timeout cases wait for two clock waiters before adjust.

Allowlisted language / scheduler / API differences in `scripts/oracle/allowlist.json`:

| Suite | Case | Reason |
|---|---|---|
| testing | `clock/zero-sleep` | A 0ms `AsyncClock` sleep is already due when registered (`wake_at` equals now) and completes immediately; Effect's TestClock only drains waiters on `adjust` / `setTime`, so a 0ms sleep stays pending until `adjust(0)`. |
| async | `sem/zero` | `MultiSemaphore::release` clamps availability to `max_permits`, so releasing on a 0-permit semaphore stays at 0; Effect `Semaphore.release` can raise availability above the constructed permit count. |
| async | `clock/race-ready-wins` | `Task::race` of an already-succeeded task against a sleep completes as soon as it is forked; Effect's forked race stays pending until a TestClock / scheduler turn (`adjust(0)`). |

`ConsoleLevel::Log` and `Console::log_line` were added so TestConsole `logLines` can be compared without changing `lines()`. `Latch.release` wakes waiters without opening the latch on both sides (the case id `latch/release-opens` is poorly named; the fixtures match).

Effect 4.2.0 suite notes used while generating: no `Effect.orElse` (use `Effect.catch`); Fiber `pollUnsafe` rather than `poll`; Deferred.poll is `Option<Effect>`; Latch.isOpen is sync; Semaphore uses `takeIfAvailable` / `release` / `releaseAll` / `resize`; `Effect.all` mode is `"default"` / `"result"`. Fixture `releaseAll` logs `{ t, available }` only, because Effect returns the resulting availability and MoonBit `release_all` returns the taken count.

### API matrix n/a reasons

All **283** previously empty n/a reasons are now filled (**373 / 373** n/a have reasons). New map entries were added for modules that had no entry yet: Deferred, Latch, PathFilter, and Redacted (type-guard n/a only). Existing methodology was left alone: no silent remaps, un-skips, or unshelving of cluster / eventlog / workflow or `chat/*`.

Regenerated with:

`EFFECT_SRC=.../effect/src node scripts/api-matrix.mjs`

Totals are unchanged: **306** mapped modules, **same 3530** + **alias 168** = **3698** matched, **n/a 373**, **missing 0**, **skipped 44**, excluded **8** directories (**277** modules). After `Console::log_line`, Console "ours only" is 7 (was 6). `moon info --target native` refreshed `Concurrent/pkg.generated.mbti` for `ConsoleLevel::Log` and `log_line`.

### Tests (verified)

- `./scripts/concurrent-build.sh check Concurrent Testing Async` — clean on native, wasm, and js (`moon check --deny-warn` per target).
- `./scripts/concurrent-build.sh test --package opraying/concurrent/Testing` — native **43/43**, wasm **37/37**, js **37/37** (6 fewer on wasm/js because `bench_native_test.mbt` is native-only).
- `./scripts/concurrent-build.sh test --package opraying/concurrent/Async` — **95/95** on native, wasm, and js.
- `./scripts/concurrent-build.sh test --package opraying/concurrent/Concurrent` — **94/94** on native, wasm, and js (covers the additive `ConsoleLevel::Log` / `Console::log_line`).
- Oracles: native already passed on the previous commit (Testing 31 cases, Async 61 cases, 1/1 each). Re-run on wasm and js:
  - `moon test --target wasm --package opraying/concurrent/Testing -f "oracle: Testing*"` — **1/1**
  - `moon test --target js --package opraying/concurrent/Testing -f "oracle: Testing*"` — **1/1**
  - `moon test --target wasm --package opraying/concurrent/Async -f "oracle: Async*"` — **1/1**
  - `moon test --target js --package opraying/concurrent/Async -f "oracle: Async*"` — **1/1**

Repo-wide `./scripts/concurrent-build.sh fmt-check` still fails on pre-existing unformatted files from earlier Wave 13 packages (Ai, Redis, Encoding, and others). This slice's MoonBit sources were formatted with `moonfmt -w`; `Testing/oracle_testing_test.mbt` and `Async/oracle_async_test.mbt` are included in this follow-up.

## Wave 13 Redis follow-up: subscribe reconnect and scoped lock refresh

This slice keeps Redis a pure-MoonBit RESP2 client over `@Net` (no new FFI) and does not port Effect `internal/` as a public module.

### Subscribe reconnect

`Redis.subscribe` / `RedisSubscription::take` now match Effect 4.2.0 Node/Deno subscribers: after the first `SUBSCRIBE` succeeds, a dropped session is reconnected and the channel is re-subscribed. Messages published during recovery are dropped (delivery gaps). The initial connect or `SUBSCRIBE` is not retried. `take` interrupted mid-read does not reconnect in that call. Closing the subscription scope sets `closed`, closes the session, and stops reconnect attempts. Concurrent `take` calls share a subscription lock so only one reconnect runs. Backoff matches node-redis / `NodeRedis`: `min(2^retries * 50, 2000)` ms plus 0–200 ms of jitter.

### Scoped lock-refresh daemon

`PersistedQueueRedis::make_store_redis` / `make_factory_redis` / `layer_store_redis` take an optional `group? : @async.TaskGroup`. When **both** `scope` and `group` are provided, a fiber is started with `@Async.Fiber::fork_in(group, scope, …)` that sleeps `lock_refresh_interval` (default 30s) and then runs `expireAll` on the store's active locks, ignoring errors, until the scope closes. If only `scope` is set, behavior is unchanged: locks are refreshed on `poll` / `settle`, and a finalizer clears the lock set. There is no unscope / detached daemon.

### Deliberately left as-is

- **js `rediss://` TLS**: `@Net.Socket::connect` and `connect_tls` both return `UnsupportedError` on js. A working `rediss://` client would need a js TCP stack in `@Net` first; Redis stays on `@Net` and does not add a target-specific TLS path. `rediss://` URL parsing (tls flag and trust) already works on all targets.
- **Queue `poll`**: `PersistedQueueStore.poll` stays non-blocking. The queue waits on `poll_interval`. Making store `poll` block would break that contract.
- **ResultPersistence TTL**: values stay in MoonBit's `[value, expires]` envelope via `ResultPersistence::from_kv`. Effect's `layerBackingRedis` uses Redis `SET … PX`; switching would break stored data. An additive PX constructor was not added in this slice.
- **`Redis.make` from raw ops**: Effect's generic `{ send, subscribe, connect }` constructor is not added. Transport injection already covers test and host hooks.
- Periodic per-queue `resetQueue` (Effect runs it on a scoped fiber) is still only invoked from `poll`.

### Tests

Unit tests over in-memory `@Net.Socket::pair()` (no live Redis): subscribe reconnect after a disconnect; scope close during reconnect backoff returns promptly; lock-refresh `expireAll` runs after `poll` without another poll when `scope` and `group` are set, and stops when the scope closes. Live tests remain gated on `MBT_REDIS_URL`.

## Wave 13 AI follow-up: Chat persistence, maxSteps, and AgUi SSE

This section is additive. It does not replace the SQLite, Redis, AI, hardening, or oracle sections above.

### AgUi recommendation: yes

Ray asked to evaluate AgUi before expanding it. The remaining work is mounting a live HttpApi/SSE transport on a protocol that already landed in `@Ai` (`AgUi` / `AgUiSchema` / `AgUiServer`, `protocolVersion = "1.0"`, `to_prompt`, `from_stream_parts`, `with_run_lifecycle`). This repo already has `HttpApiSchema::as_stream_sse` / `encode_sse_stream`, `HttpApiBuilder::handle_raw`, and an in-process `HttpApiTest` client. The mount is pure MoonBit, uses existing packages, and is useful for production `@Ai`. It does not need the excluded Effect `chat/` or `ui/` directories, and a stub router would not have been worth adding.

**Implemented:** `AgUiEndpoint::http_api_endpoint`, `AgUiHttpLayer::mount` / `router` / `mount_agent` / `agent_router`. POST JSON `RunAgentInput` (requires `threadId` and `runId`) returns a `text/event-stream` of AG-UI events with `Cache-Control: no-cache`. An invalid body or a frontend/server tool-name conflict is answered with HTTP 400 before the stream opens. `agent` / `agent_stream` use `Chat.stream_text` with `max_steps` and append a summary `RUN_FINISHED` (usage and `pendingToolCallIds`).

**Leftover:** SSE keepalive comments every 15 seconds are not implemented. `@HttpApi.HttpApiSchema::as_stream_sse` has no `keepAlive` interval yet; this is a gap, not a reason to skip the mount.

### Chat persistence and streaming

- `Chat::make_persisted` / `layer_persisted` (Effect `makePersisted` / `layerPersisted`) are backed by `@Persistence.KeyValueStore`. History is stored as `JSON.stringify([prompt, expiresAtMillis | null])` under a percent-encoded `storeId:` prefix, matching this repo's other persistence envelopes. `get` / `get_or_create` raise `ChatPersistenceError::NotFound` for a missing or expired id. New messages are stamped with a shared `messageId` under the provider-options key `effect/ai/Chat/Persisted`.
- `Chat.stream_text` no longer materializes via `generate_text`. It pulls `LanguageModel.stream_text` incrementally, loops on `max_steps` when `should_continue_round` is true (finish reason `tool-calls` and every tool call has a final result), and writes history in `ensuring` so an interrupted or failed round keeps partial output. `Chat.generate_text` stays single-round, as in Effect 4.2.0.
- `LanguageModel.stream_text` accepts an optional `stream_parts` hook. Otherwise the array hook (or `generate_text`) is emitted one part at a time, and server tools are resolved as `tool-call` parts appear.

### Still leftovers (not started in this slice)

- Live HTTP providers (OpenAI, Anthropic, …)
- `McpClient.toolkit` glue
- `chat/*` remains out of scope; Effect `internal/` is reference-only and is not a public module

### Tests (verified)

- `moon check --deny-warn --target native|wasm|js Ai` — clean
- `moon test --target native|wasm|js -p opraying/concurrent/Ai` — **21/21** on each target (the original 11 plus follow-up coverage for persistence, `max_steps`, and AgUi SSE)
- API matrix (regenerated with `EFFECT_SRC` set): **306** mapped modules, **same 3532** + **alias 168** = **3700** matched, **n/a 371** (was 373; `Chat.makePersisted` / `layerPersisted` are now same), **missing 0**, **skipped 44**
