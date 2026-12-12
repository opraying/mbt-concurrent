# Changelog

## [0.7.1] - 2026-12-12

_Changes since `dd601b6e4a579352d331a187ddc86db8ab564c83`_

### Bug Fixes

- fix(package): ship only packages and standard docs (#3) (`5dcb148`)

## [0.7.0] - 2026-12-12

_Changes since `690250384aaa436f0200b1b68132b7aaeb3d54d6`_

### Features

- feat(Http): generic HTTP/1.1 upgrades on client and server (`5aa8e3b`)
- feat(SqlPg): layers, COPY streams, text values, pipelined batches; SqlClient service tag (`906f4b5`)
- feat(Http): full UTS #46 + NFC for Url hosts; IPv4 hosts and userinfo encoding (`2681722`)
- feat(SqlPg): pure-MoonBit PostgreSQL protocol v3 driver (`9d19903`)
- feat(Http): background idle eviction for HttpClientPool (`ed23d14`)
- feat(Jose): import and export RSA-OAEP / ECDH-ES JWE keys as SPKI, PKCS#8 and PEM (`568cd67`)
- feat(Crypto)!: blind RSA private-key operations against timing attacks (`2f7df05`)
- feat(Sql): Statement compilers, SqlClient transactions, schema, resolvers, model, migrator (`2f9de14`)
- feat(Net): WebSocket client on the in-house RFC 6455 engine, with permessage-deflate (`b4f2a38`)
- feat(Stream)!: Channel::from_iterable takes an iterator factory and re-iterates per run (`c6ac4f0`)
- feat(Http): keep-alive connection pool for HttpClient::live (`ce76bdb`)
- feat(examples): HTTP/RPC load generator, bench script and PERFORMANCE.md (`a1ddce7`)
- feat(Crypto): Signature, KeyAgreement, KeyFormat and RSA-OAEP KeyWrap (`a5f17de`)
- feat(Crypto): constant-time field, curve and RSA primitives (`86ea780`)
- feat(Crypto): SecureRandom::system seeded from @env.rand; MCP session ids use it (`c151096`)
- feat(Schema)!: JSON Schema export matches Effect for structs, numbers, strings (`9834014`)
- feat(Net): WebSocketConn::make_channel; map Effect Socket WebSocket exports (`eae29c5`)
- feat(examples): reference todo service with native e2e and SIGTERM smoke test (`277b8be`)
- feat(Http): server-side WebSocket upgrade on the live HTTP server (`d9c6800`)
- feat(Data)!: SemVerRange applies node-semver pre-release exclusion like Effect (`61ed505`)
- feat(Net): RFC 6455 sans-IO codec, server handshake and WebSocket engine over any Socket (`6f7ff18`)
- feat(Encoding): iterative YAML/JSON5/TOML parsers, depth 1000, YAML alias budget (`b1595b9`)
- feat(Http): keep empty query/fragment markers and convert IDNA hosts (`c4bb4f6`)
- feat(platform): add secure_random_live seeding Crypto.SecureRandom from /dev/urandom (`891ad03`)
- feat(Mcp): add Model Context Protocol package (schema, protocol, server, client, McpTest) (`8761e5b`)
- feat(Protobuf): add the Protobuf package (wire format, descriptors, message codec) (`45fffc2`)
- feat(Platform): cross-process lock protocol for the file-system KeyValueStore (`a449463`)
- feat(Persistence): atomic compare-and-set on KeyValueStore (`105113e`)
- feat(crypto): add Crypto package with Digest, Mac, Kdf, Aead, Cipher, KeyWrap, Password and SecureRandom (`7d1a8b6`)
- feat(Http)!: fold HttpClient::live_with into live; connect timeout, response size limit, idempotent retries; fix timeout (`cbe547e`)
- feat(Net)!: fold connect variants into connect(timeout?, ...); WebSocket defaults and keepalive (`50ebeee`)
- feat(Otlp): per-attempt request timeout, Effect retry policy, loss accounting (`d77fea2`)
- feat(Http)!: HttpServerOptions with bounded production defaults; request-head limits (`5dfffaa`)
- feat(Platform)!: ChildProcessHandle::kill sends exactly the requested signal (`ca001a6`)
- feat(Platform): add SystemErrorKind::DirectoryNotEmpty, map ENOTEMPTY to it (`e1b4448`)
- feat: deep audit of all 22 packages (~120 fixes, +500 tests) (`b45f4a3`)
- feat: Add more feature modules coverage (`406cb5d`)

### Bug Fixes

- fix(oracle): pin Effect fiber ids in the devtools traced fixture so --check is order-independent (`2ae6c83`)
- fix(Schema): int exports int32 bounds and reports Effect issues; oracle allowlist trimmed (`510466c`)
- fix(HttpApi): handle_payload_stream answers 413 past max_body_size (`4409b4e`)
- fix(Schedule,Stream,Layer): retry follows Effect findRecoverableError (`6247773`)
- fix(Cli): diagnostics go to stderr even without a Stdio service (`801800b`)
- fix(Config): Config::duration accepts Effect Duration.fromInput strings (`033b1a1`)
- fix(HttpApi): OpenAPI schemas reject excess properties (`613314e`)
- fix(HttpApi): a chunked request body past max_body_size answers 413 (`f3f8117`)
- fix(Http): a stale-connection retry never reuses a handed-over pooled connection (`c1b484b`)
- fix(Platform): fair in-process queue for hot keys in the file-system KeyValueStore (`20946b1`)
- fix(Platform): run_main exits explicitly after a cancellation signal (`1542151`)
- fix(Stream): re-runnable from_iter, lossless mid-chunk failures, retry schedule reset (`a1d5d14`)
- fix(Http): honour HTTP/1.0 connection semantics on the live server (`e29dad0`)
- fix(Http): drain unread request bytes before closing a rejected live connection (`c19df1c`)
- fix(Mcp): hoist HTTP DELETE/405/origin handlers to top-level functions (`479fb3e`)
- fix(Observe): a metric of another kind never replaces a registered metric (`9bd03cf`)
- fix(Platform): release watchers on a closed scope; keep read_line cancellation (`ad420b6`)
- fix(Resilience): CAS-safe persisted limiter and breaker, unified breaker defaults (`5962afd`)
- fix(Otlp): keep OTLP export retries now that retry_transient skips POST by default (`fcc9fa2`)
- fix(Rpc): bounded per-client write queue and write_timeout for the socket server (`e4c5b49`)
- fix(Schema): bound Schema::suspend recursion so deep input cannot overflow the stack (`d5dc0c9`)
- fix(Data): RegExp is a linear-time Pike VM; hostile patterns fail to compile (`03dba0f`)
- fix(Persistence,Resilience): crash consistency and concurrent-writer fixes (`81329e6`)
- fix(Encoding): hostile-input hardening, configurable max_depth, single-document Yaml::parse (`d196cd2`)
- fix(State): AsyncPool creation can run detached in a task group so cancelled borrowers stop waiting (`5ca307b`)
- fix(Stream): a cancelled pull no longer latches stateful operators (`5cd844a`)
- fix(State): ScopedCache followers survive leader cancellation and invalidation (`723e791`)
- fix(Layer)!: LayerRef::get borrows the live generation instead of a stale cache (`bfb595d`)
- fix(Schedule): match Effect v4 fixed/during exact-boundary semantics (`5c40314`)

### Performance & Refactors

- refactor(Ai,Redis): accept ArrayView[T] in public API signatures (`c736067`)
- perf(SqlPg): amortized-linear message buffering; bound queued notifications (`146adb4`)
- perf(examples/loadgen): drive HTTP load through the pooled HttpClient::live (`d41d5dd`)
- perf(examples/todo): queue id allocation behind an in-process mutex (`7851ece`)
- perf(Stream): flatten nested concat; add Stream::concat_all (`e457821`)
- perf(Stm,Stream): cheaper small transactions and chunked from_queue (`3ae35ed`)
- perf(Encoding): single-pass Base64/Base64Url/Hex decoding; add native benchmarks (`22391b2`)
- refactor(Schema)!: JsonSchemaDocument::to_json(dialect?) replaces to_draft07_json/to_draft04_json (`0cb7dd2`)
- refactor(Encoding)!: fold Zip decode_*_limited into decode/decode_bytes with safe ZIP-bomb defaults (`d2788e2`)
- perf(Async): O(1) FIFO dequeue in Scheduler and MultiSemaphore; add native bench harness (`7b63b5a`)
- refactor(Observe)!: fold side-by-side metric/tracer constructors (`8489a87`)
- refactor!: fold side-by-side API variants into canonical functions (`4ed028c`)
- refactor(Async)!: fold side-by-side clock/traced variants into canonical functions (`d50706f`)

### Other Changes

- Prove concurrent kernels and fix semaphore overflow/resize bugs (`acec9eb`)
- chore: remove hardcoded home-directory paths (`61ac1c0`)
- ci: check version() against moon.mod (`270f1ce`)
- style: moonfmt sources; check-fmt.sh covers moon.pkg/moon.mod (`57fac81`)
- Wave 13: Chat persistence, maxSteps streaming, and AgUi HttpApi/SSE (`0c75d6f`)
- Wave 13: Redis subscribe reconnect and scoped lock refresh (`ab78887`)
- Wave 13: Testing/Async Effect oracles and remaining n/a reasons (`2317e72`)
- Wave 13: harden SQLite and Redis after review (`4686c4c`)
- Wave 13: port Effect 4.2.0 AI language-model SDK as pure MoonBit (`7904968`)
- Wave 13: add a pure-MoonBit Redis client and Persistence Redis stores (`dfbba8b`)
- Wave 13: add SqlSqlite host-engine driver and make_sqlite_acquirers (`063475d`)
- Wave 12: fill Mcp API gaps vs Effect 4.2.0 (`b8f8290`)
- Wave 12: Schema is_string_symbol and SchemaBinary wording parity (`2afdff6`)
- Wave 12: add Crypto named constructors and record Cipher, Kdf, and AES-KW oracles (`1390203`)
- Wave 11: thicken Otlp and record Crypto AEAD/Ed25519/X25519 and Jose JWE (`aad97be`)
- Wave 11: align ScopedCache.refresh with Effect 4.2.0 and add conc oracles (`2af9bb6`)
- Wave 11: align SchemaBinary decode error wording with Effect 4.2.0 (`9d724af`)
- Wave 10: Crypto, Jose, Protobuf, and Otlp oracle suites vs Effect 4.2.0 (`80c9686`)
- Wave 10: State cacheConc leader-cancel/refresh races and Http Url/Etag oracles (`be177ba`)
- Wave 10 phase 1: Schema number wording and SchemaBinary NaN bits (`7ab1327`)
- docs: replace README example with structured concurrency (`a9ce1e8`)
- Wave 9b: Net, Platform, State concurrency and Http oracle suites; Persistable Effect storage (`488593e`)
- Wave 9a: Stm blocking semantics, cache in-flight lookups, Effect PersistedCache, Rpc wire text (`86f0d2a`)
- Wave 8b: oracle suites for Layer, Stm, State, Persistence and SchemaBinary; ExecutionPlan, Duration, Cookies and Rpc binary alignment (`7676b8c`)
- Wave 8: wire compatibility with Effect 4.2.0 and cross-runtime interop tests (`c78babe`)
- test(Net): live stress closed-port check tolerates ephemeral port reuse under load (`7499f5e`)
- Docs: Wave 7 changelog, AUDIT_WAVE7 and API matrix (`42093c0`)
- Oracle suites for Cause, Observe, Resilience, Cli, HttpApi and Rpc (`ebcb648`)
- Platform: kill and scope close wake pending child-process pipe reads and writes (`b9c567d`)
- PersistedQueueSql: run Effect 4.2.0's queue SQL through a PersistedQueueStore (`4c7422e`)
- Wave 6: wake reads on close (U1), Mcp limits/void results, TestTerminal layer, new oracles (`71f18ec`)
- agy: upgrade to Effect 4.2.0 and version 0.6.0 (uncommitted work from the agy session, committed as-is) (`8389019`)
- docs(CHANGELOG): wave 5 heading and oracle count (`84ce744`)
- Wave 5: close the Effect 4.2.0 open items, SqlPg makeClient/onAcquire/retry (`4517cd9`)
- Schema: VariantSchema and Model; Sql: SqlModel on Model variants (`1b924a9`)
- Wave 5: Effect 4.2.0 parity and API matrix scope accounting (`c31df12`)
- docs(CHANGELOG): wave 4 summary and counts (`9fab631`)
- Wave 4 parity audit: Config, Stream/Sink, Schema, Data, Encoding vs Effect (`56ca2a1`)
- feat(GraphQL, Net): multiplexed graphql-transport-ws client; Net hosts on the shared UTS #46 code (`d2e67da`)
- test(Net): deep live refused-port check tolerates ephemeral port reuse under load (`9724be4`)
- chore: integrate wave 3 (GraphQL, Sql, SqlPg, DevTools, WebSocket client, follow-ups, upstream issues); docs (`4c1ea06`)
- GraphQL: Effect client oracle, live tests and SDK registration (`952970d`)
- GraphQL: typed client, protocols, middleware, groups and resolvers (`deaface`)
- GraphQL: request limits and GraphQL-over-HTTP / graphql-transport-ws server (`fd3f805`)
- chore(scripts): register Sql and SqlPg in api-matrix and the SDK consumer smoke test (`f1fc4c8`)
- docs: link upstream workarounds to docs/UPSTREAM_ISSUES.md (`924c7fb`)
- docs: add UPSTREAM_ISSUES.md with standalone upstream repros (`738e9f3`)
- chore(scripts): skip nested repro modules in check-tree and check-fmt (`e5e10bd`)
- GraphQL: spec parser, printer, type system, validation, execution and introspection (`626fc0f`)
- style(Net): moon fmt the WebSocket client tests (`f8ab3a8`)
- scripts: register DevTools (api-matrix devtools dir, SDK consumer smoke) (`2b37104`)
- DevTools: Effect devtools protocol, client, server and layers (`7cc8e84`)
- Observe: add Tracer::subscribe span lifecycle hook (`6b0b196`)
- test(Net): WebSocket client live interop (Node WebSocket, Node zlib server, wss, CONNECT proxy) and keepalive; 30 s default handshake timeout (`3a8f8a7`)
- chore: integrate wave 2 (Jose, asymmetric Crypto, WebSocket server, HttpClient pool, parity, e2e); docs (`f9cd7b3`)
- chore: regenerate API_MATRIX (`6fe8a37`)
- test(examples/todo): a chunked body over the limit is a 413 behind HttpApi (`586e3cf`)
- style(Http): moon fmt (`7f6ca26`)
- scripts: map Jose Jwk asymmetric import/export in the API matrix (`f2455b2`)
- Jose: asymmetric RFC vectors, jose npm/Effect oracle fixtures and confusion tests (`68b543e`)
- Jose: asymmetric JWS, JWE and JWK on Crypto's Signature, KeyAgreement, KeyWrap and KeyFormat (`4abed3c`)
- test(Http): keep the client reading during its ping; watchdog for live tests (`f888179`)
- docs: compiled guides, README Guides section, BUILD.md section (`324165f`)
- docs(api-matrix): map Effect Signature, KeyAgreement, KeyFormat and RSA-OAEP (`ae19451`)
- test(Crypto): Wycheproof subsets, Node WebCrypto cross-checks, benchmarks (`c75bca6`)
- scripts: register Jose in the SDK consumer smoke test and API matrix (`4a9cf3f`)
- Jose: RFC vectors, jose/Effect oracle fixtures and negative tests (`7f1266c`)
- Jose: add Effect-style JOSE package (Jwk, Jwks, Jws, Jwe, Jwt) (`fbaa735`)
- test(Http): our engine in client role against our server over TCP (`4459638`)
- style: moon fmt; regenerate API_MATRIX (`a3c8c72`)
- test: deterministic debounce, gated benchmarks, load-proof live tests (`c5d4777`)
- chore: integrate wave 1 (Crypto, Protobuf, Mcp, KV CAS, Effect oracles); docs (`06a6d23`)
- test(Mcp): make the exiting stdio server test deterministic (`8185d64`)
- test(Mcp): layer, unit and session-id tests; document the session id entropy caveat (`7fe0bd1`)
- chore(scripts): register Mcp in api-matrix (ai/ modules) and SDK consumer smoke test (`a325686`)
- test(Mcp): HTTP parity with Effect, live HTTP/stdio/pipe tests (`3257d61`)
- docs(oracle): describe allowlist key forms in gen.mjs header (`3541e5d`)
- test(Mcp): Effect parity transcripts, schema goldens, wire and feature suites (`3d9bed5`)
- test(oracle): Encoding oracle; YAML core tags; harness canonicalises non-finite numbers (`9797493`)
- test(oracle): Http headers, URL params, cookies and URL oracle; opaque origin (`c5b7275`)
- test(oracle): Chunk and Graph oracle (`587272c`)
- docs(api-matrix): map Effect crypto/* modules onto Crypto (`cead037`)
- build(scripts): register Crypto and allow moonbitlang/x as the only external module (`42b5347`)
- test(crypto): add RFC, Wycheproof, Effect-oracle and service test suites (`145eced`)
- test(oracle): BigDecimal, Rational, SemVer, SemVerRange, ByteSize oracle (`628e6cf`)
- test(oracle): Schema decode/encode and JSON Schema oracle; parity fixes (`8cb18c2`)
- test: production stress DateTime::add expectation follows Effect order (`7c71f10`)
- chore(scripts): register Protobuf (pure-sync list, SDK smoke test, API matrix) (`b6b8bf7`)
- test(Protobuf): Effect golden vectors, canonical vectors, fuzzing and benchmarks (`c26429b`)
- test(sdk): exercise KeyValueStore::compare_and_set in the consumer smoke test (`c29a5a5`)
- test(oracle): Stream pipeline oracle; grouped/take_right flush before failure (`2b78a44`)
- test(oracle): Schedule delay-sequence oracle (436 cases, no differences) (`faa7186`)
- test(oracle): DateTime oracle; DateTime::add follows Effect's unit order (`9c8e93b`)
- test(oracle): Cron oracle over UTC, offsets and DST zones; align gap firing and format with Effect (`5a1adbb`)
- test(oracle): Effect differential fixture pipeline; Duration oracle and fixes (`7c0004d`)
- chore: integrate production pass; docs, SDK smoke test, API baseline (`da7f6db`)
- chore: regenerate API_MATRIX after Net/Http API consolidation (`92d6c75`)
- test: native soak tests for HttpServer, SocketServer, WebSocket and the Rpc socket server (`241c70d`)
- test(Stream): acquire_release release on early sink exit and cancellation; regen API matrix (`5adfe54`)
- test(Testing): property-check State.Queue FIFO (keeps State test import used on every target) (`0281b67`)
- chore(api-matrix): map Metric.summaryWithTimestamp to MetricRegistry::summary (`dbe0780`)
- test(Cli): validate generated completion scripts with real shells (`1f76b65`)
- docs: unify AGENTS.md to standard mbt-* template (`5d098f0`)
- docs: rewrite the README around scripts, design, and an example (`f98a16b`)
- chore(infra): add Nix flake.nix, flake.lock, and .envrc pinning MoonBit v0.10.22 (`76738c0`)

## 0.7.0

- **Ai / Redis**: parameters that took `Array[T]` now take `ArrayView[T]`. Callers passing an `Array` still compile; code that stores these functions as `(Array[T]) -> …` values must update the type.
- CI: `version()` is checked against moon.mod; the shared `check-fmt.sh` covers moon.pkg / moon.mod / .mbtx; the 0.6.0 API baseline was re-taken from the released archive.

## 0.6.0

### Wave 13 (SQLite): host-engine SqlSqlite driver and SqlClient.makeSqliteAcquirers (Effect 4.2.0)

- **Sql**: `SqlClient::make_sqlite_acquirers` (Effect `SqlClient.makeSqliteAcquirers`) is a pure-MoonBit helper: a semaphore of one connection, poison after a failed `COMMIT` cleanup, and an inactive `ROLLBACK` swallow. Drivers pass the resulting acquirers into `SqlClient::make`.
- **SqlSqlite** (new package; the only documented raw-FFI exception): Effect-style `SqliteClient` (`make` / `make_memory` / `scoped` / `layer` / `layer_config`) over a single serialized host-engine connection. Writable clients use `BEGIN IMMEDIATE` and enable WAL unless `disable_wal` is set; `busy_timeout` defaults to 5 seconds. `readonly` is spelled `read_only` (MoonBit reserved word).
  - **native**: vendored official SQLite 3.49.1 amalgamation (`SqlSqlite/vendor/`, public domain).
  - **wasm**: moonrun `moonbitlang/sqlite` host imports. The host has no `get_autocommit` / `last_insert_rowid`; transactions are tracked from SQL tags, and `last_insert_rowid` is `0`. Optional connect pragmas (`busy_timeout`, `journal_mode=WAL`) are skipped when the host returns `SQLITE_AUTH`.
  - **js**: Node.js 22.5+ `node:sqlite` via `process.getBuiltinModule`.
- Tests: in-memory CREATE / INSERT / SELECT / bind / transaction / savepoint / unique-constraint / layer tests on native, wasm, and js; file-backed persist and `VACUUM INTO` backup tests on native and js.
- Matrix: `sql/SqlClient.makeSqliteAcquirers` is mapped to `@Sql.SqlClient::make_sqlite_acquirers` (no longer n/a).
- Audit: `docs/AUDIT_WAVE13.md` (SQLite slice only).

### Wave 13: Redis client and Persistence Redis stores (Effect 4.2.0)

32 packages (`Redis` is new alongside `SqlSqlite`). API matrix: 283 mapped Effect modules, 3,611 matched, 0 missing (`persistence/Redis` un-skipped; Redis store constructors filled). Audit: `docs/AUDIT_WAVE13.md`.

- **New `Redis`**: a pure-MoonBit RESP2 client over `@Net` (no FFI). Command and reserve pools (`@State.AsyncPool`), AUTH/SELECT, `send` / `eval` (`SCRIPT LOAD` + `EVALSHA`), `reserve`, `subscribe`, `from_url` / `scoped`, `layer` / `layer_config`. `rediss://` uses `@Net.Socket::connect_tls`.
- **Persistence stores** live in `Redis` (same pattern as `Sql.PersistedQueueSql`):
  - `ResultPersistenceRedis::layer_backing_redis` / `layer_redis` and `Redis::key_value_store` (Lua compare-and-set). TTL uses MoonBit's `[value, expires]` envelope, not Redis `PX`.
  - `RateLimiterRedis::make_store_redis` / `layer_store_redis` / `layer_store_redis_config`.
  - `CircuitBreakerRedis::layer_store_redis` / `layer_store_redis_config`.
  - `PersistedQueueRedis::make_store_redis` / `layer_store_redis`. Queue `poll` is non-blocking; lock refresh is scoped.
- Tests: unit and fake-socket coverage on native, wasm, and js. Live tests are native-only and gated on `MBT_REDIS_URL`.

### Wave 13: Effect 4.2.0 AI language-model SDK (pure MoonBit)

33 packages. `Ai` is new alongside `SqlSqlite` and `Redis` (the 23 previously skipped Effect `ai/*` LLM modules: Prompt, Response, Tool, Toolkit, LanguageModel with a scripted model, Chat, AgUi / AgUiSchema / AgUiServer, and related services). `Mcp` is unchanged except that `McpClient.toolkit` stays n/a. `chat/*` is still out of scope. Native / wasm / js: `Ai` 11/11 unit tests. API matrix: 306 mapped Effect modules, 3,698 matched, 0 missing (combined with the SQLite and Redis slices).

- **Ai**: Effect-aligned prompt/response model, toolkit tool loop, in-memory Chat, Skill files, structured-output schema filters, Decision/Embedding/Transcription/WorkloadIdentity helpers, and AG-UI `toPrompt` / `fromStreamParts` / `withRunLifecycle` (`protocolVersion = "1.0"`). No live HTTP provider in this slice.
- Audit: `docs/AUDIT_WAVE13.md`.

### Wave 13: Testing and Async Effect oracles, and remaining n/a reasons (Effect 4.2.0)

- **Testing oracle** (31 cases): TestClock scripts and TestConsole `*Lines`, generated from Effect 4.2.0. Runner precomputes under TestHarness and checks with sync `oracle_check`. Allowlisted: `clock/zero-sleep` (MoonBit 0ms sleep completes immediately; Effect drains only on `adjust` / `setTime`).
- **Async oracle** (61 cases): Task, Deferred, Latch, Semaphore, Fiber, and TestClock sleep / `timeoutOption` / race. Runner uses `@Concurrent.TestClock` and `@Async.Env::test_env`. Allowlisted: `sem/zero` (`MultiSemaphore::release` clamps to `max_permits`) and `clock/race-ready-wins` (an already-succeeded `Task::race` completes without a scheduler turn).
- **Console**: additive `ConsoleLevel::Log` and `Console::log_line` so TestConsole `logLines` can be compared without changing `lines()`.
- **API matrix**: all 283 previously empty n/a reasons filled (373/373 reasoned). New entries for Deferred, Latch, PathFilter, and Redacted. Totals unchanged (306 mapped, same 3530, alias 168, n/a 373, missing 0, skipped 44). Tests: Testing 43/43 native and 37/37 wasm/js; Async 95/95 and Concurrent 94/94 on native/wasm/js; oracles 1/1 on all three targets. Audit: `docs/AUDIT_WAVE13.md`.



### Wave 13: Redis follow-up — subscribe reconnect and scoped lock refresh (Effect 4.2.0)

- **Redis.subscribe**: after the first `SUBSCRIBE` succeeds, `take` reconnects and re-subscribes on a dropped session (Connection / Protocol / Timeout, or a dead socket). Backoff is `min(2^retries * 50, 2000)` ms plus 0–200 ms of jitter, matching node-redis / Effect Node and Deno. The initial connect is not retried; a cancelled `take` does not reconnect in that call; closing the scope stops reconnects. Messages published during recovery may be dropped.
- **PersistedQueueRedis**: `make_store_redis` / `make_factory_redis` / `layer_store_redis` take optional `group? : @async.TaskGroup`. When both `scope` and `group` are provided, a scoped fiber refreshes active locks every `lock_refresh_interval`. Scope-only stores still refresh on `poll` and clear locks on close. There is no unscope daemon.
- Left as-is: js `rediss://` still depends on `@Net` TLS (unsupported on js, same as `Socket::connect`); queue `poll` stays non-blocking; ResultPersistence keeps the `[value, expires]` envelope rather than Redis `PX`; no Effect-style raw-ops `Redis.make`.
- Tests: fake-socket coverage on native, wasm, and js. Live tests remain gated on `MBT_REDIS_URL`. Audit: `docs/AUDIT_WAVE13.md`.

### Wave 13 AI follow-up: Chat persistence, maxSteps, and AgUi SSE (Effect 4.2.0)

- **AgUi:** evaluated as yes — mount a live HttpApi POST + SSE transport on the already-landed AG-UI protocol, using existing `@HttpApi` `StreamSse` / `encode_sse_stream`. `AgUiHttpLayer::mount` / `mount_agent` serve `text/event-stream` with `Cache-Control: no-cache`. Invalid `RunAgentInput` (missing `threadId` / `runId`) and frontend/server tool-name conflicts return HTTP 400 before the stream opens. `agent` / `agent_stream` use `Chat.stream_text` with `max_steps` and a summary `RUN_FINISHED`. SSE keepalive comments every 15 seconds are still a leftover (`as_stream_sse` has no `keepAlive` interval).
- **Chat persistence:** `Chat::make_persisted` / `layer_persisted` over `@Persistence.KeyValueStore`, with a percent-encoded `storeId:` prefix and a `[prompt, expires|null]` envelope. `get` / `get_or_create` treat missing or expired ids as `ChatPersistenceError::NotFound`. New messages share a `messageId` under `effect/ai/Chat/Persisted`.
- **Streaming:** `Chat.stream_text` is incremental and auto-loops on `max_steps` when a round ends in fully resolved tool calls. `LanguageModel.stream_text` can take a `stream_parts` hook and resolves server tools as calls appear. `Chat.generate_text` remains a single round.
- Still not started: live HTTP providers and `McpClient.toolkit`. `chat/*` and Effect `internal/` stay out of scope.
- Tests: `@Ai` **21/21** on native, wasm, and js. Audit: `docs/AUDIT_WAVE13.md`.

### Wave 10 (partial): State cache concurrency and Http Url/Etag oracle holes (Effect 4.2.0)

- **State** (breaking): `Cache::refresh` matches Effect 4.2.0:
  - A missing key refreshes through `get`, so a concurrent `get` joins the singleflight.
  - An existing key (cached or in-flight) runs an independent lookup and always writes back on a non-interrupted completion, even if `invalidate` / `invalidate_all` ran during the refresh.
- **State**: oracle `cacheConc` gains leader-cancel / all-cancel and Cache refresh/get races (96 cases total).
- **Http** (breaking): `Url::set_host` and `Url::set_port` no longer raise on invalid values (WHATWG / Effect leave the URL unchanged). `set_username` / `set_password` percent-encode with the WHATWG userinfo set.
- **Http**: `Etag::from_file_web` / `EtagGenerator::from_file_web` match Effect `Generator.fromFileWeb`; oracle covers `url.setter`, `etag.fromFileWeb`, and ours-only `etag.fromBytes` (406 cases total).
- Audit: `docs/AUDIT_WAVE9.md` (Wave 10 State/Http section).

### Wave 9: Stm blocking semantics, cache in-flight lookups, PersistedCache and Persistable storage, Rpc wire text, Net and Platform parsers (Effect 4.2.0)

- **Stm** (breaking): `TxQueue` follows Effect's lifecycle (`Open` / `Closing(cause)` / `Done(cause)`):
  - `end` closes with `Cause.Done`; `fail` / `fail_cause` / `interrupt` close with a cause; a closing queue drains and then is done.
  - `take`, `peek`, `take_all`, `take_n` and `take_between` retry while the queue is empty (`take_all` and `peek` used to return at once).
  - `take_n` takes at most the capacity; `take_between` with `min <= 0` returns `[]`; `clear` on a closing queue makes it done.
  - `shutdown` returns `Bool` (clear + interrupt); `is_shutdown` is `is_done`.
  - Capacities are no longer normalized (`bounded(0)` is a zero-capacity queue, as in Effect); `unbounded` has capacity `2147483647` (Effect's `Infinity`).
- **Stm** (breaking): `TxSemaphore` aborts where Effect dies: `new` with negative permits ("Permits must be non-negative"), and `acquire` / `try_acquire` / `release` / `with_permits` with a non-positive count ("Number of permits must be positive"). A zero-permit semaphore is allowed. They used to clamp or return early.
- **Stm** (breaking): `TxReentrantLock` follows Effect:
  - `acquire_read` / `acquire_write` / `release_read` / `release_write` return the lock count (`Int32`); releasing a lock that is not held returns `0`.
  - The sole reader may upgrade to a writer, and a waiting writer no longer blocks new readers (the writer gate is gone).
  - Locks are keyed by `owner_id`; anonymous calls are not reentrant.
- **Stm** (breaking): `TxPubSub`:
  - `shutdown` keeps the subscribers (`subscriber_count` is unchanged) and is a no-op when already shut down.
  - `subscribe` does not check for shutdown.
  - Capacities are not normalized; unbounded is `2147483647`.
  - New `TxSubscription::queue`; `unsubscribe` gains the alias `release` and shuts the subscription's queue down.
- **Stm** (breaking): `TxSubscriptionRef::update` returns `Unit`; the new `update_and_get` returns the new value.
- **Stm**: the oracle suite covers blocking transactions (retry and wake order, rollback, abort after wake) for `TxQueue`, `TxSemaphore`, `TxDeferred`, `TxRef`, `TxReentrantLock`, `TxPubSub` and `TxSubscriptionRef` (118 cases). Effect's dies are allowlisted as language-forced (a MoonBit abort cannot be caught) and covered by panic tests.
- **State** (breaking): `ScopedCache::get_option` is `async` and waits for an in-flight lookup, like Effect's `getOption`. On a closed cache it is `Interrupted`.
- **State** (breaking): `Cache::get_success` is synchronous and polls: `None` while a lookup is in flight, like Effect's `getSuccess`.
- **Persistence** (breaking): `PersistedCache::make` is Effect's `PersistedCache.make`: an in-memory `Cache` (`in_memory_capacity`, default 1024, and `in_memory_ttl`) over a `ResultPersistence` store, with entries stored as `"<store_id>:<primary key>"` → `[encodedExit, expiresAt | null]`. `from_persistence` is now an alias of `make`.
  - Removed: the stale-while-revalidate design, its own L2 envelope, the `prefix` / `encode` / `decode` parameters, `stats` and `PersistedCacheStats`.
  - Entries written by the old `make` do not decode; they count as misses and are recomputed.
  - `invalidate` returns `Bool`; new `set_exit`, `contains`, `size` and `in_memory`.
- **Rpc** (breaking, wire): payload decode failures answer with Effect's text: `SchemaIssue.defaultFormatter` of the first issue, without the input, with the JSON codec's number messages (`Expected string\n  at ["name"]`, `Expected number | "Infinity" | "-Infinity" | "NaN"`). The `RPC '<tag>' payload decode failed:` prefix is gone, also from `RpcInvalidRequest.message`.
- **Rpc** (breaking, wire): a response that does not encode ends the request with Effect's string defect `Failed to encode response for RPC "<tag>": <issue>`, with the issue path inside the encoded exit (`["value"]`, `["cause"]["reasons"][0]["error"]`, or the index in the stream chunk). It used to be an `Error` defect with our own text.
- **Rpc** (breaking, wire): a handler defect is fatal, as in Effect: unless `disable_fatal_defects` is set (it used to be ignored), the server answers a request or stream that dies (without an interruption) with a connection-level `Defect` message instead of an `Exit`. Notifications and discarded calls still only fail themselves. Clients end every pending call with that defect.
- **Rpc** (breaking): `RpcClient::call_client_stream` over `schema_binary` dies before sending anything, with the `SchemaError` text Effect's SchemaBinary parser throws for a message outside its envelope. Effect 4.2.0 has no client streams; it used to send the request and then fail to encode the first chunk.
- **Rpc**: new oracle cases (`serveJson/*`) run Effect's `RpcServer.make` in memory over the json serialization and compare every message the server sends: payload decode failures, response encode failures, fatal defects and unknown tags.
- **Interop**: `scripts/interop/run.sh` also runs Effect's `RpcClient` against `RpcServer::to_http_effect_websocket` for every serialization.
- **Net** (breaking): new `NAPTR` and `TLSA` DNS records; the SOA `admin` field is a `String`; `record_types` follows Effect's order (12 types); `make_record` failures use Effect's messages.
- **Net** (breaking): `DnsError`, `NetAddressError`, `SocketError`, `SocketServerError` and the datagram "unsupported" error carry Effect's messages (e.g. `SocketError::OpenError` reads "An error occurred during Open"; the detail stays in `Show`).
- **Net** (breaking): the address parsers follow Effect's order of checks and messages:
  - IPv4: "expected exactly four decimal octets", "leading zeroes are not allowed", "octets must be at most 255"; IPv6 is a port of `parseIpv6Segments`; scoped IPv6 validates the zone ("invalid IPv6 scope identifier", numeric zones above 2^32−1 fail) and `scoped_ipv6_literal_from_string` requires a `%`.
  - `MacAddress::parse`: "expected six two-digit hexadecimal octets separated by colons"; `from_octets` / `from_segments` name the valid range.
  - `InetAddress::parse` is a port of `inetAddressFromString` (bracket, scope and port order; "only IPv6 addresses use brackets"); ports must be unpadded decimals. `InetAddress::from_host_string` goes through it and resolves zone names through the interface scope ids.
  - Host names: any character outside `[A-Za-z0-9_.-]` fails first with "invalid domain name"; labels then fail with Effect's combined message. `NameServer::from_string` uses Effect's `host:53` / `[host]:53` rule. `IpNetwork` prefixes must be unpadded digits ("prefix length must be an integer from 0 through 32/128").
  - URLs (`to_url`, `format_url`) use WHATWG host serialisation: bracketed compressed IPv6 without a dotted IPv4 tail; scoped addresses fail with "scoped IPv6 addresses are not supported by WHATWG URLs".
- **Net**: new oracle suite (346 cases) for addresses, hosts, name servers, networks, URLs, DNS records and error messages.
- **Platform** (breaking): `CommandLine` quoting is a port of Effect's (reserved words, Windows argument and program rules, PowerShell `--%`, NUL and Windows double-quote errors with Effect's messages). `CommandLine::display` no longer raises: secrets print as unquoted `<redacted>` and control characters are escaped. `CommandLine::template` errors end with " in template part N", and blanks are space, tab and newline only.
- **Platform** (breaking): `Path::format` follows Node (adds the dot to `ext`, no extra separator when `dir` is the root). `Path::from_file_url` uses Effect's method name and descriptions, reads backslashes as `/`, removes dot segments and accepts `%00`.
- **Platform** (breaking): `UserDirectories::from_platform` no longer raises; an unknown platform uses the Linux (XDG) rules.
- **Platform** (breaking): the noop `FileSystem` (`make_noop`) behaves like Effect's `makeNoop`: `copy` / reads / writes fail with `NotFound` naming Effect's method, and directory / temp-file creation die with "not implemented".
- **Platform** (breaking): the file-system key-value store escapes keys with the `encodeURIComponent` set (`! * ' ( )` are kept, a leading dot is no longer escaped), names its internal files `#kv-tmp-` / `#kv-lock-` / `#kv-stale-`, and reports "Invalid key <key>". Stores written by earlier versions may hold keys under other file names.
- **Platform**: new oracle suite (759 cases) for paths, command lines, child-process builders, user directories, terminals, the noop file system and the file KV store.
- **State** (breaking): `Cache` and `ScopedCache` `size`, `contains` / `has` and `keys` count a key whose lookup is still running, as Effect stores the pending entry (`keys` lists those first). `size` and `keys` now require `K : Eq + Hash`. `stats().size` still counts stored entries only.
- **State** (breaking): a `ScopedCache` lookup invalidated while it runs answers its leader and followers with the value, like Effect; the cache does not keep it and releases its entry scope at once. It used to interrupt them with `Superseded`.
- **State**: new oracle cases (`cacheConc/*`, `scopedCacheConc/*`) for in-flight dedup, invalidation during a lookup and TTL on a TestClock.
- **Persistence** (breaking, storage): `Persistable::make` with string codecs stores Effect's `exitSchema` format, each encoded value or error as a JSON string (`{"_tag":"Success","value":"..."}`, `{"_tag":"Failure","cause":[{"_tag":"Fail","error":"..."}]}`). The custom `{"tag":"success",...}` format is gone; entries written in it no longer decode (`CodecError`). `PersistedCache::size` requires `K : Eq + Hash`.
- **Http**: new oracle cases for `Etag` file-info generators and `Template.make` / `Template.stream` (no divergence found).
- Audit: `docs/AUDIT_WAVE9.md`.

### Wave 8: wire compatibility with Effect 4.2.0 (oracle allowlist burn-down, cross-runtime interop tests)

Policy (new AGENTS.md invariant "Wire compatibility with Effect"): encodings, wire formats and standards produce exactly what Effect 4.2.0 produces. `scripts/oracle/allowlist.json` now keeps only differences forced by the language or the JS engine, plus one Effect SQL bug, each with its reason.

- **Rpc** (breaking): `FromClient` gains `Unexpected(Json)`. `FromClient::from_json` returns it for an unknown or missing `_tag` (it used to fail), and `RpcServer` answers it with Effect's `Defect("Unknown request tag: <tag>")`.
- **Rpc** (breaking, wire): JSON-RPC decoding follows Effect's `decodeJsonRpcMessage`:
  - An unknown `@effect/rpc/<X>` control becomes `Unexpected({_tag: X, requestId?})`.
  - A message without `method` becomes Effect's response shape.
  - An error with a null id decodes as an `Exit` failure for request id `""` (it used to be a `Defect`).
  - `nd_json_rpc` writes each response of a batch on its own line.
- **Rpc** (breaking, wire): a defect is encoded as `{"name":"Error","message":...}`, Effect's encoding of an `Error`. It used to be a debug string, affecting `ExitEncoded::from_cause` and `from_outcome`.
- **Rpc** (breaking): a server `Defect` frame ends pending client calls with a `Defect` outcome (it used to be `Failure(ClientError(Defect(..)))`). A defect object with a string `message` decodes to that message.
- **Rpc**: new `RpcServer::make_protocol_websocket` and `RpcClient::make_protocol_websocket`. As in Effect, each WebSocket message carries whole messages.
- **Encoding** (breaking): `Base64::decode_lenient` follows Effect:
  - input containing `-` or `_` goes to Base64Url;
  - otherwise only CR/LF are stripped, then padding is added;
  - spaces are rejected.

  `Base64::decode_string`, `Base64Url::decode_string` and `Hex::decode_string` decode UTF-8 lossily (U+FFFD) and keep a BOM, like `TextDecoder` with `ignoreBOM`.
- **Schema** (breaking): `number_from_string` uses JS `Number(s)` / `String(n)` semantics, with expected text "a string that will be decoded as a number".
- **Schema** (breaking): `non_empty_array` reports a missing `[0]`. Its JSON Schema adds `minItems: 1` and `prefixItems`.
- **Schema** (breaking, JSON Schema):
  - `is_int` documents safe-integer bounds.
  - Filter groups export `allOf`.
  - `from_json_string` emits `contentMediaType` and `contentSchema`.
  - `bytes_from_base64`, `bytes_from_base64_url` and `bytes_from_hex` no longer emit a `format` keyword.
  - The `string_from_*` schemas decode UTF-8 lossily.
- **Schema**: the `finite_from_string` alias of `number_from_string` is now its own function, `Schema::finite_from_string` (Effect `FiniteFromString`: `number_from_string` plus `is_finite`).
- **Concurrent** (breaking, output): `Cause` pretty output labels the interruptor like Effect, with the new `CancelReason::interruptor_label`. `Cause::filter_interruptors` returns `Ok` for any interrupt cause and drops anonymous interruptors.
- **Concurrent** (breaking): `Duration::from_input` / `from_input_unsafe` accept only Effect's grammar (`<n> <unit>`, `Infinity`, `-Infinity`). Use `Duration::parse` for lenient input.
- **Concurrent** (breaking): `Duration` arithmetic is signed:
  - `sub` can return negative values; finite minus `Infinity` is `-Infinity`.
  - `times` / `scale` accept negative factors.
  - `divided_by` / `divide_unsafe` follow Effect's millis vs nanos rules.
  - New `Duration::to_millis_f64` is Effect's `toMillis`.
- **Observe** (breaking): `LogLevel` gains `All` (ordinal 0; `Trace`..`Off` shift to 1..7). `as_str` gives `ALL` and `NONE` (for `Off`).
- **Observe** (breaking): `LogLevel::from_string` / `parse` decode only Effect's exact literals (`All`, `Trace`, …, `None`). The new `LogLevel::from_string_lenient` keeps the old trimmed, case-insensitive parsing.
- **Observe** (breaking, output): `Logger::tracer_logger` writes Effect's `effect.fiberId`, `effect.logLevel` and `effect.cause` attributes after the annotations.
- **Observe** (breaking): `Summary::quantiles_snapshot` and `MetricSnapshot::SummarySnapshot.quantiles` are `Array[(Double, Double?)]`, with every configured quantile present and `None` when it has no sample. Prometheus and OTLP output skip the `None` ones, as Effect does.
- **Observe** (breaking): `Tracer::start_span`, `start_span_with_external_parent`, `with_span_async` and `with_span_sync` drop the `root` parameter. In Effect an explicit parent always wins over `root`, and there is no ambient parent here.
- **Otlp** (breaking, wire): the JSON export bodies match Effect byte for byte (checked live), apart from the SDK-identity resource and scope fields:
  - key order;
  - `count`, `bucketCounts` and `asInt` as numbers;
  - `unit` always written;
  - metrics that share a name grouped into one entry;
  - the metrics scope is `{name}` only;
  - log `severityText` and `effect.*` attributes;
  - span `parentSpanId` order and the exception event.

  `OtlpAttributeValue::to_json` writes a safe-integer `IntValue` as a JSON number.
- **HttpApi** (breaking, wire): built-in errors travel as Effect's `{"_tag":"<Tag>"}`. `HttpApiError::to_json` and `from_json` use that form, and the message is not on the wire. `HttpApiError::status_schema` for a built-in tag documents the component `effect_HttpApiError_<Tag>Encoded`.
- **HttpApi** (breaking, wire): request decode failures answer an empty 400, and unknown routes and oversized bodies an empty 404 / 413, as in Effect. Structured `HttpApiDecodeError` bodies are opt-in with `HttpApiBuilder::with_decode_error_handler(e => e.to_response())`.
- **HttpApi** (breaking, OpenAPI):
  - Parameters are documented in Effect's string form: numbers become a string pattern, and booleans, `null` and literals become string enums.
  - Optional parameters drop their `null` alternative.
  - Endpoint paths are kept as written, and prefixes join like `HttpRouter.prefixPath`.
- **Config** (breaking): parsing follows Effect's `Config`:
  - numbers are not trimmed and use Effect's number pattern;
  - `bool` is case-sensitive (adds `y`/`n`);
  - `duration` takes only `Duration.fromInput` strings;
  - `byte_size` is exact;
  - `string_array` / `array_of` do not trim;
  - `record_of` skips malformed entries and gains `trim~` and `keep_empty_values~`.
- **Http** (breaking):
  - `Headers` lowercase names with JS (Unicode) rules.
  - `UrlParams::from_string` decodes like `URLSearchParams` (U+FFFD, a literal bad `%`).
  - `parse_http_date` / `parse_retry_after` require Effect's exact layouts.
  - `Cookie::parse_set_cookie` keeps the Domain's case and a negative Max-Age.
  - Cookie domain validation follows Effect.
- **Data** (breaking):
  - `Chunk::make_by(n < 1)` returns one element.
  - `Chunk::union` with an empty side returns the other side unchanged.
  - `Graph::minimum_spanning_forest` raises `KindMismatch` on directed graphs.
  - `TimeZone::from_string` reads offsets like Effect (`+24:00` and `+25:00` are accepted).
  - `DateTime::make` rolls days 29–31 over like V8 and rejects `±HH` offsets.
- **Schedule** (breaking): `Cron::format` writes `*` only for fields written as `*` (`sun-sat` formats as `0-6`). `Cron` equality distinguishes the two.
- **Interop**: new live tests against Effect 4.2.0 in Node:
  - `Rpc/rpc_interop_*`: both directions over HTTP and WebSocket, with json, ndjson, jsonRpc and ndJsonRpc.
  - `Otlp/otlp_interop_*`: byte comparison of trace, metric and log payloads.
  - `HttpApi/http_api_interop_*`: our client against an Effect server, plus the OpenAPI document.

  `scripts/interop/run.sh` runs them, and `ci.sh` step 4c runs it when node and an Effect checkout are available.
- **Resilience** (breaking): an `ExecutionPlan` step's layer is built for every attempt and released right after it, as in Effect (it used to be built once per step). `with_execution_plan_stream`'s `prevent_fallback_on_partial_stream` only stops the fallback to later steps once the stream has emitted; retries within the step continue, like Effect.
- **Stream** (breaking): `Stream::with_execution_plan` and `Stream::from_execution_plan` take an `@Resilience.ExecutionPlan` and follow Effect's `Stream.withExecutionPlan`: the same step selection as `Resilience`, the stream rerun from the start on each attempt with that attempt's layer context, and failure with the last attempt's error. New signatures: `with_execution_plan(self, plan, prevent_fallback_on_partial_stream~, on_event?)` and `from_execution_plan(plan, make : (@Layer.Context, PlanMetadata) -> Stream[A, E], prevent_fallback_on_partial_stream~, on_event?)`.
- **Concurrent** (breaking): `Duration` constructors (`nanos`, `micros`, `millis`, `seconds`, `minutes`, `hours`, `days`, `weeks`) keep negative values, as Effect does (they used to clamp to zero). Overflow saturates to `Infinity` / `-Infinity`.
- **Http** (breaking): `Cookies::set_cookie` (and `set_all_cookie`, `from_array`) replaces the cookie with the same name, domain (a leading `.` stripped, case-insensitive) and path and appends the new one at the end, as Effect does. Cookies that differ only in domain or path coexist. `Cookies::get` returns the last match, and `to_cookie_header` writes one entry per name with its latest value.
- **Stm** (breaking):
  - `TxQueue::offer_all` returns the rejected items (`Array[A]`) like Effect's `TxQueue.offerAll` (it returned `Bool`).
  - `TxHashMap::modify(tx, key, f : (V) -> V)` is Effect's `modify`: it updates a present key and returns the previous value.
  - The old `(V?) -> V?` form is now `TxHashMap::modify_at`, which returns `Unit` like Effect's `modifyAt`.
- **State** (breaking): `Cache` / `ScopedCache` follow Effect's `Cache` / `ScopedCache`:
  - `Cache::new` (`ttl_ms?`) and `ScopedCache::make` (`ttl?`) cache failures as well as successes, for the TTL or until evicted. A zero TTL caches nothing. `Cache::new` used to cache only successes, and `ttl_ms=0` meant "no expiry"; omit `ttl_ms` for that now.
  - `get_option` returns `Outcome[V?, E]` and fails with a cached error. The old `V?` form is `get_success` (Effect `getSuccess`).
  - `invalidate_when(key, predicate on the value) -> Bool` is Effect's `invalidateWhen`. The old key-predicate form is `invalidate_keys_when`.
  - `size` counts an expired entry until an access notices it, like Effect.
  - `ScopedCache` evicts (and releases) the least recently used entry before running the lookup for a new key, and `close` / `invalidate_all` release entries least recently used first.
- **Async / State** (breaking): `SynchronizedRef::modify_some` / `modify_some_async` and `SubscriptionRef::modify_some_async` take Effect's `(A) -> (B, A?)` function (the `default` argument is gone), like `Ref::modify_some`.
- **Persistence** (breaking, wire): `ResultPersistenceStore` writes Effect's `layerBackingKvs` entries byte for byte. The key is `<storeId with % and : escaped>:<primaryKey>` and the value is `[encodedExit, expiresAtMillis | null]`. It used to write `"<expires>|<payload>"` under `"<storeId>:"`. `Persistable::exit_schema` encodes a `Cause` as Effect's flat reason array:
  - `Interrupt` carries `"fiberId": null`, so the cancel reason no longer survives a round trip.
  - A located defect is `{"message","location"}`.
  - A cleanup failure is written as a `Die`. The old nested form still decodes.
- **Persistence**: new `PersistedCache::from_persistence(persistence~, store_id~, persistable~, lookup~, time_to_live~, in_memory_capacity~, in_memory_ttl?)`. It is Effect's `PersistedCache.make` (an in-memory `Cache` in front of a `ResultPersistence` store) and stores Effect's bytes. `PersistedCache::make` keeps its stale-while-revalidate design and its own L2 format.
- **Persistence** (breaking): `KeyValueStore::memory()` reads a value written with `set_bytes` back from `get` as Base64 text, like Effect's `layerMemory`. `import_json` restores text values as text.
- **Oracle**: new suites `layer` (30 cases), `stm` (68), `state` (73), `persistence` (21) and `schema_binary` (530). `rpc` grows to 870 cases (67 of them schemaBinary). Stream `executionPlan` gains 22 cases, resilience 3, duration a `make` op, and http `cookies.setSequence`. See `docs/AUDIT_WAVE8.md`.
- **Encoding** (breaking, wire): `SchemaBinary` is a port of Effect's `SchemaBinary` and writes Effect 4.2.0's bytes. It has Effect's layout compiler (fingerprint), default and fingerprint envelopes, field wire codes, row runs, number runs, string interning and the dictionary. New `BinaryLayout` (builders for every layout kind, `codec`, `encoder`, `parser`, `fingerprint`, `from_schema`, `from_json_schema`), `BinaryField::required` / `optional` and `SchemaBinary::bytes()`. Breaking:
  - `SchemaBinary::to_codec_strict(schema, fingerprint?)` is now `to_codec_strict(schema)`.
  - `SchemaBinary::parser` without `max_frame_size` is unbounded, as in Effect (it was 16 MiB).
  - Layouts come from our JSON Schema documents. Effect classes and transformations beyond the encoded side have no layout here, and an unrecognised shape becomes a JSON leaf.
- **Rpc** (breaking, wire): `RpcSerialization::schema_binary` is byte-compatible with Effect's `RpcSerialization.makeSchemaBinary`. Envelopes use `RpcMessage.EncodedSchema` in fingerprint mode. Payloads, chunks and exits travel as binary holes (Effect's `codecFor`), cached per procedure tag. Breaking:
  - `schema_binary(max_frame_size~, fingerprint_payloads~, dictionary~)` and `layer_schema_binary` drop `dictionary~`.
  - `ExitEncoded` gains `Hole(Bytes)`, and `RpcDef` gains private fields.
  - Over `schema_binary`, malformed or oversized frames raise `JsonDecodeError` (it was `MaxBufferSizeExceeded`).
  - Client streams (`ClientChunk` / `ClientEnd`), which Effect's binary envelope does not carry, fail to encode.
  - The server's unknown-procedure defect is Effect's "Unknown request tag: X" everywhere.
  - `RpcServer::make_no_serialization`, `RpcServerProtocol::make`, `RpcClient::make_no_serialization` and `RpcClientProtocol::make_duplex` take an optional `serialization?` to fill binary holes.
  - The `tag:schema-binary-envelope` allowlist entry is gone; no encoding entry remains.
- **Rpc**: new `RpcServer::layer_protocol_websocket`, `to_http_effect_websocket` and `make_protocol_with_http_effect_websocket` (Effect `layerProtocolWebsocket` / `toHttpEffectWebsocket`). `make_protocol_websocket` is built on them. `scripts/interop/run.sh` runs schemaBinary in both directions over HTTP and WebSocket.

### Wave 7: oracle suites for Cause, Observe, Resilience, Cli, HttpApi and Rpc; real PersistedQueue SQL; child-process close wakes reads

- **Concurrent** (breaking, output): `Cause::pretty` / `pretty_with` now produce Effect 4.2.0's `Cause.pretty` text:
  - `Error: <message>` per failure, and `    at <location>` after a defect that has a location.
  - Cleanup failures read `CleanupError: <resource>: <message>`.
  - Interruptions are rendered only when nothing else failed, as Effect's `InterruptError: All fibers interrupted without error` block.
  - An empty cause renders as `""`.
- **Concurrent** (breaking, output): `Cause::pretty_errors` skips interruptions unless they are the only reasons. `squash` / `squash_with` of an interrupt-only cause gives "All fibers interrupted without error", and of an empty cause "Empty cause". `filter_interruptors` drops duplicates.
- **Persistence**: new `PersistedQueueStore` (`new(offer~, poll~, cleanup~, poll_interval~)`, `offer`, `poll`, `cleanup`) with `PersistedQueueOffer`, `PersistedQueueClaim`, `PersistedQueueSettlement` and `PersistedQueueDeduplicate`; the shape of Effect's `PersistedQueue.PersistedQueueStore`. `PersistedQueue::from_store` and `PersistedQueue::make_factory_from_store` build queues on a store. They do not support `peek`, `dead_letters` or `clear` (each fails with `BackendError`), and `requeue_unacked` returns 0. A payload that does not decode is dead-lettered. Also new: `persisted_queue_default_retry_delay` (Effect's `min(2^(attempts-1) s, 300 s)`).
- **Persistence**: `PersistedQueue::offer` takes `deduplicate~ : PersistedQueueDeduplicate = UntilRemoved`. With `UntilExecuted`, a completed or dead-lettered id can be offered again. `PersistedQueueFactory::open` takes `retry_delay?`.
- **Sql** (breaking): `PersistedQueueSql` (`make_storage_sql`, `make_store_sql`, `layer_storage_sql`, `layer_store_sql`) no longer stores the queue as key–value rows. It now runs Effect 4.2.0's queue SQL per dialect (pg, mysql, mssql, sqlite) on the migrated table:
  - offer with `ON CONFLICT` / `INSERT IGNORE` / an MSSQL `IF NOT EXISTS` insert that swallows duplicate-key errors, and replace-after-execution;
  - claim with `FOR UPDATE SKIP LOCKED` / `UPDLOCK, READPAST`;
  - complete, retry, fail, interrupt;
  - lock refresh, expired-lock recovery and batched cleanup.

  Rows written by older versions are not read. The functions take new `poll_interval?`, `lock_refresh_interval?` and `lock_expiration?` parameters.
- **Sql**: new `PersistedQueueSqlStore` (`new(client, table_name~, poll_interval~, lock_refresh_interval~, lock_expiration~, clock?, lock_generator?)`, `offer`, `poll`, `refresh_locks`, `fail_expired`, `cleanup`, `to_store`).
- **Platform** (fix): on native and wasm, killing a child process (once it is reaped) or closing its scope now wakes pending `stdout`/`stderr`/`all` reads (they end the stream) and blocked `stdin` writes (they fail with `BadResource`). This holds even when a grandchild still keeps the pipe open. Reads and writes go through `@Async.CloseGate` (upstream U1). Before this fix such a read waited until every holder of the pipe exited.
- **Observe** (breaking): `LogEntry` gains `fiber_id : Int?`, `log_spans : Array[(String, Int64)]` and `cause : String?`. Struct literals need the new fields, or use the new `LogEntry::new(timestamp_ms~, level~, message~, ...)`.
- **Observe** (breaking, output): the logfmt, simple, structured, JSON, pretty and console formats (`LogEntry::to_*_line`, `to_structured` and the `Logger::format_*` / `console_*` loggers) now produce Effect's output:
  - ISO timestamps, `fiber=#id`, `cause=` and `label=Nms` span fields;
  - the pretty output is multi-line;
  - `trace_id`/`span_id` are appended when present.
- **Observe** (breaking): `MetricRegistry::dump()` renders Effect's `Metric.dump` table and drops its `prefix` parameter. Use `to_prometheus_text(prefix~)` for the exposition format.
- **Observe** (breaking, behaviour):
  - `linear_boundaries`, `exponential_boundaries` and `boundaries_from_array` keep the original order and distinct values above 0, and end in `+Infinity`.
  - `Summary` quantiles are nearest-rank, count/sum/min/max are lifetime values, and the age window excludes future-dated samples.
  - The default `timer` boundaries are `exponential_boundaries(0.5, 2, 35)` plus `+Infinity`, and its `time_unit` label wins over user labels.
- **Observe**: repeated annotation keys keep their first position and take the last value. Added `Logger::with_log_span`, `Logger::with_fiber_id`, `cause?` on `Logger::log` and the level shortcuts, and `preregistered_words?` on `MetricRegistry::frequency`.
- **Resilience**: added `RateLimiterMemoryStore::adaptive_consume`, `adaptive_feedback` and `sweep`, plus `RateLimitAdaptivePhase` and `RateLimitAdaptiveResult` (Effect `adaptiveConsume` / `adaptiveFeedback`). `CircuitBreaker::make` / `layer` take `idle_time_to_live?` (default 1 hour). `PlanStep::from_schedule`, `from_schedule_with_layer` and `provider_with_schedule` take `max_attempts?`.
- **Resilience** (breaking, behaviour): `RateLimiterMemoryStore::consume` matches Effect's in-memory store exactly:
  - nanosecond rounding;
  - `tokens = 0` reads the state without consuming;
  - a key keeps its state across config changes;
  - token-bucket refill.

  `sleep` returns the delay it slept.
- **Resilience** (breaking, behaviour): after a probe closes a `CircuitBreaker`, the opening count is kept until the circuit has stayed closed for as long as it was last open. Calls admitted in an older generation are no longer recorded.
- **Resilience** (breaking, behaviour): `with_execution_plan`, `ExecutionPlan::run` and `run_with_report` follow Effect's step-selection rules:
  - a later step is entered only if its `while_error` and schedule accept the previous error, after the schedule's first delay;
  - a failed layer build is a retryable attempt;
  - a defect ends the plan;
  - skipped steps report 0 attempts.
- **Cli** (breaking, behaviour):
  - `Primitive::is_true_literal` / `is_false_literal` are case-sensitive.
  - `Primitive::get_type_name` returns "number" for float, plus "choice", "path", "string" and "none".
  - `Primitive::integer` / `float` accept only Effect's finite-number syntax (no trimming; `+`, exponents and `.5` are allowed) and return Effect's error messages.
  - `Flag::key_value_pair` needs at least one occurrence, so an absent optional flag gives None.
- **Cli** (breaking, output): help text uses Effect's layout. `Completions::generate` scripts match Effect's byte for byte. `Completions::from_command` drops custom global flags, adds an entry for each subcommand alias, and uses Effect's repeatable/required rules. Choice and key=value errors use Effect's wording. Unknown-flag suggestions come only from the current command's flags. Fixed double quoting in the bash flag list.
- **HttpApi**: added `HttpApiError::method_not_allowed_schema`, `not_acceptable_schema`, `request_timeout_schema`, `gone_schema` and `not_implemented_schema`. The client URL builder supports optional `:id?` params and rejects "." and ".." values.
- **HttpApi** (breaking): `HttpApiSchema::as_text` / `as_text_with` default to `text/plain`. Payloads of GET/HEAD/OPTIONS/TRACE endpoints are sent and decoded as URL parameters. `as_empty` no longer sets a reason-phrase description.
- **HttpApi** (breaking, output): `OpenApi::from_api` changes:
  - the title defaults to "Api", and `security: []` is always emitted;
  - response descriptions follow Effect, and same-status responses are grouped with `anyOf`;
  - there is no automatic 400 decode-error response and no automatic security-middleware 401;
  - the scheme name keeps its casing;
  - path templates follow Effect: only parameters the path schema declares become `{name}`, including `:a-:b`, `:id?` and regex forms.
- **Rpc** (breaking, wire):
  - `RpcSerialization::json()` batches are always a JSON array.
  - Request envelopes write `traceId`/`spanId`/`sampled` before `headers`.
  - NDJSON skips whitespace-only lines.
- **Rpc** (breaking, wire): the JSON-RPC encoding changes:
  - Failed exits encode `error` as `{_tag:"Cause", code, message, data}`; the -32601/-32603 codes are gone.
  - Defects encode with `"id":-32603` and `code` 1; decode errors use `-32700`/`-32600` with a null id.
  - Requests and chunks use Effect's key order.
  - Client batches are empty for no messages, an object for one message, and one line per message for `nd_json_rpc`.
- **Rpc** (breaking, wire): JSON-RPC decoding changes:
  - An `"id": null` request is a request with id `""`, and notifications decode with id `""` (was 0).
  - Control methods count only when the id is absent or null.
  - Trace context needs a non-empty `spanId`.
  - A response with no id decodes as an Exit for `""`.
- **Oracle**: new suites `cause` (1631 cases), `observe` (628), `resilience` (299), `cli` (691), `http_api` (224) and `rpc` (810). `persisted_queue_sql` grows to 106 cases with 80 store cases: every statement of offer, claim, settlement, cleanup, lock refresh and expired-lock recovery, per dialect. Allowlisted differences, each with its reason, are in `scripts/oracle/allowlist.json`. See `docs/AUDIT_WAVE7.md`.

### Wave 6: close-wakes-read (U1), Mcp limits and void results, TestTerminal layer, new oracles

- **Async**: new `CloseGate` (`new(release?)`, `race`, `close`, `is_closed`, `in_flight`). `race` runs a blocking call and returns `None` when the gate is closed while it is pending. The release callback runs once the gate is closed and no call is in flight, so a handle (for example a TLS session) is never freed under a pending read. This is the workaround for upstream U1: core/async does not wake a pending read when the socket is closed.
- **Net** (fix): `close`/`end` on sockets from `wrap_tcp_socket`, `wrap_tls_socket`, `udp_bind` and `udp_connect` now wake a pending read, write or receive in another task. TCP/TLS reads see end of stream (`Success(None)`), and a write fails with `WriteError`. Datagram receive and send fail with `DatagramClosedError`. Before this fix they stayed blocked forever.
- **SqlPg** (fix): the plain and TLS transports use the same gate, so closing a session wakes its pending read.
- **Http** (fix): closing an upgraded socket wakes its pending read, on both the server passthrough socket and the client upgrade socket. Closing the scope of a streamed client response wakes a body read pending in another task, which then fails with `StreamError("response body discarded: its scope was closed")`.
- **Mcp** (breaking): `McpServer::http_router` now raises the new `McpIllegalArgumentError` when `max_sessions` is `Some(n)` with `n <= 0`, instead of aborting. `McpServer::layer_http` now returns `Layer[@Concurrent.IllegalArgumentError]` and fails with that error, matching Effect's `Cause.IllegalArgumentError`. This is testable on wasm.
- **Mcp** (breaking): a tool returns an absent result (no content, no `structuredContent`, no `outputSchema`) only when its success schema is void, as Effect 4.2.0's `isAbsentAst` decides. Previously this depended on the encoded value being `null`. A `Schema::null()` success now returns the text content `"null"`.
- **Schema**: new `Schema::void_()` (Effect `Schema.Void`; `void` is a reserved word) and `Schema::is_void()`. `is_void` is also true for unions made only of void members.
- **Platform** (breaking): `TestTerminal::layer(self)` is replaced by `TestTerminal::layer(columns~ = 80, rows~ = 24, open~ = false)`, matching Effect's `TestTerminal.layer`. It builds a fresh test terminal on every build and provides both `Terminal::tag()` and the new `TestTerminal::tag()`. For an existing instance, use `tt.terminal().layer()`.
- **Sql** (fix): the `PersistedQueueSql` migrations now match Effect 4.2.0:
  - The MySQL sequence is `BIGINT UNSIGNED AUTO_INCREMENT`.
  - The MSSQL create checks `sysobjects`.
  - The MSSQL 0002 migration copies the existing rows with `IDENTITY_INSERT`. Before this fix, upgrading lost the queue's data.
- **Sql**: the `RecordingDriver` `Mssql` dialect compiles `[x]` identifiers and `@pN` placeholders.
- **Encoding** (breaking): `Xml::elements_ns` now fails with a `Syntax` `XmlError` when any start tag of the document is not namespace-well-formed, as Effect's `namespaces: "strict"` does. This covers:
  - an undeclared element or attribute prefix;
  - a rebound `xml` or `xmlns` prefix or namespace;
  - a prefix bound to `""`;
  - two attributes with the same expanded name.

  Docs now say that `Xml::attribute` and `Xml::resolve_qname` follow Effect #11406, which is not in 4.2.0.
- **Oracle**: new suites:
  - `persisted_queue_sql` (26 cases: pg, mysql, mssql and sqlite migrations). Two MSSQL cases are allowlisted because Effect itself interpolates the table name inside the `N'idx_...'` literals.
  - `xml_namespaces` (28 cases).
- **Tests**:
  - New close-wakes-read regression tests for Net TCP, TLS and UDP, SqlPg transport, the Http upgrade and the Http response stream. Each fails without the fix.
  - Each process running the SqlPg live tests now uses its own database, so parallel runs against one server do not collide.
  - The COPY interrupt test now waits until the source has stalled instead of using a fixed 300 ms timeout. It also uses a longer `cancel_timeout_ms`.

### Wave 5: Effect 4.2.0, scope accounting, Schema Model/VariantSchema, SqlModel on Model, 4.2.0 follow-ups

Reference moved from Effect 4.1.7 (snapshot 4641c9c7) to 4.2.0. API matrix: 282 mapped Effect modules, 0 missing, 0 in-scope modules without a counterpart (`schema/Model` and `schema/VariantSchema` landed in this wave); 8 excluded directories. Oracle: 33,315 cases re-recorded from 4.2.0 with no case differences; 33,609 after the new `model` suite and later additions.

- **API matrix scope accounting** (`scripts/api-matrix.mjs`, `scripts/api-matrix.map.json`, new `scripts/api-matrix.map.d/scope.json`):
  - Every top-level Effect `src/` directory is now either scanned (`includeDirs`) or excluded with a reason (`excludeDirs`). `API_MATRIX.md` gains an "Excluded directories" table with the modules of each one, `API_MATRIX.json` gains `excluded` rows, and an unclassified directory fails the script.
  - Excluded: `workflow`, `cluster`, `eventlog` (shelved, 2026-12-02), `workers` (JS Web Worker runtime), `reactivity` (`opraying/reactive`), `ui` (`opraying/ui`), `chat` (`opraying/agent`), `internal`.
  - `schema/` is now scanned. `SchemaCompiler`, `SchemaJITCompiler` and `SchemaAOTCompiler` are skipped (JS code-generation compilers; MoonBit Schema decodes directly). `schema/Model` and `schema/VariantSchema` are reported as not implemented yet.
  - The Effect version in the matrix header is read from `effect/package.json`.
- **New Effect 4.2.0 APIs:**
  - Http, W3C baggage (Effect `HttpTraceContext.Baggage`): `BaggageEntry` (`BaggageEntry::new`), `HttpTraceContext::baggage_from_header` / `baggage_to_header`, `HttpServerRequest::baggage` / `with_baggage`, `HttpMiddleware::baggage()` and `HttpClient::with_baggage(baggage)`. There is no fiber-local `CurrentBaggage`: the server middleware puts the parsed baggage on the request and the client takes it explicitly. `HttpClient::follow_redirects` now also drops `baggage` on a cross-origin redirect.
  - `HttpMiddleware::rate_limit(store, limit~, window~, key~, algorithm?, tokens?, exceeded_response?)` (Effect `HttpMiddleware.rateLimit`): sets `ratelimit-limit`, `ratelimit-remaining`, `ratelimit-reset` (keeping lower values set by an inner limiter) and answers 429 with `retry-after` over quota. A failed outcome passes through without headers.
  - `HttpClient::retry_after_at_most(max)`: a `StepSchedule::while_` predicate that stops retrying when a `StatusCodeError`'s `retry-after` asks for more than `max`.
  - HttpApi: `HttpApiClient::security_encode(request, security, credential)` and `HttpApiMiddleware::layer_client_security(security, credential)`.
  - Platform: `TestTerminal` (Effect `testing/TestTerminal`): `make(columns?, rows?, open?)`, `terminal`, `layer`, `input_text`, `input_key`, `end_input`, `output`.
  - Encoding: `Tar::encode(omit_end_of_archive?)` leaves out the two closing zero blocks, so archives can be concatenated.
  - Mcp: `TOOL_ERROR_META_KEY` (`"website.effect/toolError"`, Effect `McpSchema.ToolErrorInfo`).
  - n/a with reasons in the matrix: `ai/TranscriptionModel` (LLM layer). (`Context.isServiceNotFoundError` and the PersistedQueue SQL storage were first marked n/a here; the merged 0.6.0 port below implements them.)
- **Behaviour changes and breaks** (to match 4.2.0):
  - Mcp: a failed tool result carries `_meta: {"website.effect/toolError": {"kind": ...}}` with `invalidInput`, `failure` (plus the payload's `_tag` as `tag`) or `internal`. `CallToolResult::to_json` and the wire projection now write `_meta` first, as Effect's schema does.
  - Mcp: a tool whose `success` schema is a string returns the raw string as its only text block, with no `outputSchema` and no `structuredContent` (it used to send the JSON-quoted string plus `structuredContent`).
  - HttpApi (breaking on the wire): `HttpApiSecurity` cookie credentials are URI-encoded and replace any cookie of the same name in an existing `cookie` header instead of being appended.
  - Encoding (breaking, source compatible): `Tar::encode` takes the optional `omit_end_of_archive` argument.
  - Cli: `Prompt::list(delimiter="")` splits the input into single characters (it used to return the whole line).
- **Effect 4.2.0 items closed in the second wave-5 pass** (the previous "Open" list):
  - Rpc (breaking): `RpcServer` constructors (`make`, the layer and protocol entry points that took `disable_fatal_defects~`) take `on_invalid_request? : async (RpcInvalidRequest) -> Unit noraise` (Effect `onInvalidRequest`). New `RpcInvalidRequest { reason, message, client_id, request }` and `RpcInvalidRequestReason { UnknownTag, InvalidPayload }`; malformed headers and ids are still answered by the protocol decoder. A request with an unknown tag or a payload that does not decode is now rejected before the discard ack and before any middleware runs (it used to reach the middleware and fail inside the handler); the hook runs first, then the client gets an `Exit` with a `Die`, and nothing is sent for a notification.
  - Rpc: `span_attributes~` on `RpcServer` constructors, `RpcClient::make` / `make_no_serialization` / `layer` and `RpcMiddleware::tracer` (Effect `spanAttributes`); `RpcTest::make_client` and `make_http_client` take `span_prefix?` and `span_attributes~` for both sides (Effect `RpcTest` options). `RpcClient` and `RpcServer` gain a `span_attributes` field.
  - HttpApi (behaviour): `HttpApiEndpoint::set_path` and `HttpApiEndpoint::prefix` abort when a closed struct path schema lacks a segment-leading `:param` of the path, with Effect's message (`HttpApiEndpoint "getUser" (GET /users/:id/posts/:post): missing path parameter ":post" in params schema`). Non-struct and open schemas are not checked, as in Effect.
  - Http (breaking): `HttpClient::with_rate_limiter` takes `fails_with~ : RateLimiterFailsWith` (Effect `failsWith`). The default `RateLimiterError` reports a refusal as the new `HttpClientError::RateLimiterError(method_~, url~, error~ : @Resilience.RateLimitExceededError)` variant (it used to be a `TransportError`, which `retry_transient` retried and `circuit_breaker` counted); `HttpClientError` keeps the old `TransportError`. Exhaustive matches on `HttpClientError` need the new arm.
  - Http (breaking): client spans of `HttpClient::with_tracer_propagation` are named like Effect's `SpanNameGenerator`: `"GET /users/:id"` for an endpoint request, `"GET"` otherwise (they were `"http.client GET"`); `span_name?` overrides it. Endpoint requests carry `url.template`. New `HttpClientRequest::with_url_template(template, path~)`, `without_url_template()` and `url_template()` (kept while the URL still ends with the filled-in path, so a base URL keeps it and a rewrite drops it); `HttpApiClient` sets it on every endpoint request and `follow_redirects` drops it on a redirect hop. `HttpClientRequest` gains a private field.
  - Http: request-level pre-response handlers (Effect `RequestState.preResponseHandler`): `HttpServerRequest::append_pre_response_handler(handler)` and `run_pre_response_handlers(response)`. They run once, in order, on whatever response is sent: the app's, one rendered from its failure, or one a middleware returned without running the app. The live server, `HttpEffect::to_handled` (after the `RequestScope` handlers) and `HttpRouter::to_client` run them. `HttpServerRequest` gains a private field.
  - Http (behaviour): `HttpMiddleware::rate_limit` now also sets the quota headers on a response rendered from a failed app outcome (through a pre-response handler, as in Effect).
  - Resilience (behaviour): in `Fail` mode the memory store's fixed window opens on its first admission and lasts the whole window, so `reset_after` (and `ratelimit-reset`) is the window reset: 60 s for the first of 2 requests per 60 s, where it used to be 30 s (Effect 4.2.0 `fixedWindow` with a limit). `Delay` mode is unchanged.
  - Mcp: `McpServer::http_router` and `McpServer::layer_http` take `max_sessions~ : Int? = Some(10_000)` (Effect `maxSessions`; `None` is `"unbounded"`). At capacity `initialize` closes the least recently used idle sessions; sessions with a running request are kept. A non-positive limit aborts `http_router` and fails `layer_http` with a defect.
- **Http upgrades:** new live tests for the raw (non-WebSocket) path of `HttpServerRequest::upgrade_channel` and for the `503` refusal of `upgrade_socket` while the server shuts down. Fix: closing an upgraded raw socket now wakes a pending read on it (it used to hang until the peer closed, docs/UPSTREAM_ISSUES.md#u1), so ending the channel input closes the connection and ends the output. The `upgrade_channel` doc says that ending the input closes the connection (there is no half-close).
- **Net:** the WebSocket handshake header checks (`Connection`/`Upgrade` token lists and header field validity) are shared by the client and server code instead of being duplicated. No behaviour change.
- **SqlPg:**
  - Breaking: `PgClient::listen` yields Effect's whole `Notification` (channel, payload, process id) instead of the payload.
  - `PgClient::make_client(scope, config, acquire_for_stream?, ...)` (Effect `makeClient`): one session opened eagerly and never reconnected; once it closes, statements fail with a `ConnectionError`. With `acquire_for_stream=true` each streamed query gets a separate session. `listen` still uses its own session.
  - `on_acquire? : PgAcquireHook` (Effect `onAcquire`) runs after every checkout (statements, transactions, `reserve`, `listen`), and `connect_retry? : @Schedule.StepSchedule[Int64, @Sql.SqlError]` (Effect `connectRetrySchedule`) retries retryable connect failures inside `acquire_timeout`; authentication failures are not retried. Both are on `make`, `scoped`, `layer` and `layer_config`. Unlike Effect, the retry has no separate clock parameter.
  - Breaking: `PgClient::layer_config` returns `@Layer.Layer[PgLayerError]`, where `PgLayerError` is `Config(@Config.ConfigError)` or `Sql(@Sql.SqlError)`, following Effect's separate `ConfigError` (it used to fold config errors into `SqlError`). A malformed URL is a `Config` error because the URL is read while the config loads; Effect reports a `ConnectionError` there. `PgClient::layer_from` is generic over the error type.
  - Live tests against a throwaway `postgres:17` container cover `make_client`, `on_acquire` and `connect_retry`, and the listen process id.
- Docs: README, `API_PARITY.md` and `AGENTS.md` share one scope section (in scope, excluded directories with reasons). `API_PARITY.md` and `docs/AUDIT_WAVE4.md` name Effect 4.2.0.
- **Schema: `VariantSchema` and `Model`** (Effect `schema/VariantSchema`, `schema/Model`; new files `Schema/variant_schema.mbt`, `Schema/model.mbt`):
  - A field list is declared once and each variant is extracted as its own struct schema. `VariantField[A]` is a typed field key (Effect `Field` / a plain schema in a `Struct`) with one schema per variant, all of value type `A`; `VariantStruct` (`new`, `add`, `merge`, `fields`, `variant_keys`, `extract`, `make`) is Effect `Struct`; `VariantSchema::make(variants, default_variant~)` gives `field`, `field_only`, `field_except`, `field_evolve`, `extract`, `class_` and `union`; `VariantClass` (`add`, `merge`, `extend_`, `variant`, `schema`, `fields`, `make`) is Effect `Class`, annotating variants `Name.variant` and the class schema `Name`; `VariantUnion` is Effect `Union`.
  - Values are `Record`s: type-erased field values read and written through the typed keys (`Record::new().set(name, "ann")`, `record.get(name)`), with `Eq`, `Hash` and `Show`. A record only hands a value back to the field (by identity) that wrote it; `field_evolve` and `with_default` keep the identity.
  - `Model`: the six variants (`select` default, `insert`, `update`, `json`, `jsonCreate`, `jsonUpdate`), `Model::class_(name).add(...)` with `select`/`insert`/`update`/`json`/`json_create`/`json_update`/`variant`/`schema`/`make`/`extend_`, and the helpers `generated_by_db` (alias `generated`), `generated_by_app`, `sensitive`, `optional_option`, `field_option`, `boolean_sqlite`, `date`, `date_with_now`, `date_time_with_now`, `date_time_from_number_with_now`, `date_time_insert`, `date_time_insert_from_number`, `date_time_update`, `date_time_update_from_number`, `json_from_string`, `uuid_v4_insert`, `uuid_v7_insert`, `uuid_v4_bytes_insert`.
  - Constructor defaults (Effect `Overrideable` / `withConstructorDefault`, `VariantField::with_default`) fill missing values in `make` and when a record is encoded; decoding still requires the key, as in Effect. Timestamps take the clock explicitly (`clock~ : @Concurrent.Clock`, e.g. `TestClock::as_clock()`), and generated ids take their source (`generate~`, e.g. `() => secure_random.uuid_v4()`): the pure `Schema` package has neither a live clock nor a secure random source.
  - Differences from Effect: one value type per field across variants (Effect lets a `Field` hold unrelated types per variant; use `transform` to encode differently); no `Override` brand (setting the value overrides the default); `DateTime*FromDate` / `Uint8Array` / `*WithGenerate` schemas are not ported (JS `Date` / runtime schema values); `extend` is `extend_` (`extend` is a MoonBit keyword) and adds fields with `add`/`merge`.
  - Oracle suite `model` (294 cases from Effect 4.2.0, `scripts/oracle/suites/model.mjs`): the fields of every variant of a model, an extended model and a generic variant struct, decoding messages (first/all) and re-encoded values, and JSON Schema documents; one allowlisted case (`from_json_string` exports no `contentSchema`, `is_int` no safe-integer bounds).
  - `Transformation::date_time_utc_from_string` failures now read `Expected a valid UTC DateTime string, got "..."` (Effect's message).
- **Sql: `SqlModel` on `@Schema.Model` (breaking):** `make_repository(client, model, id~, table_name~, soft_delete_column?)` and `make_resolvers(client, model, id~, table_name~, soft_delete_column?, batch_window_ms?)` take a `@Schema.Model` and its id `VariantField` (the id column is its key, its `select` schema encodes ids) instead of separate `model~` / `insert_schema~` / `update_schema~` / `id_schema~` / `id_column~` / `id_of~`. Inserts encode the `insert` variant (filling `date_time_insert` / generated-id defaults), updates the `update` variant, and rows decode as the class (`select`) schema. `Repository[A, I, U, Id]` is now `Repository[Id]` and `RepositoryResolvers[A, I, Id]` is `RepositoryResolvers[Id]`, over `@Schema.Record` values.
- API matrix: `schema/Model` and `schema/VariantSchema` are mapped in `scripts/api-matrix.map.json` (100%; `isStruct` / `isField` n/a) and their "not implemented yet" entries left `scripts/api-matrix.map.d/scope.json`.

- **Merged the parallel 0.6.0 port** (branch `agy-0.6.0`, also on Effect 4.2.0). Where both sides implemented the same 4.2.0 item, the wave-5 version above was kept: W3C baggage, `HttpMiddleware::rate_limit`, `HttpClient::retry_after_at_most`, `HttpApiClient::security_encode` / `HttpApiMiddleware::layer_client_security` and the cookie encoding, the HttpApi path-parameter check (an abort, as Effect asserts; the port's non-aborting `undeclared_path_params` / `validate_path_params` were not taken), `TestTerminal`, Rpc `on_invalid_request` / `span_attributes`, Mcp `max_sessions` and string tool results, and `Prompt::list(delimiter="")`. Its tests that covered behaviour the wave-5 tests did not were kept (`*/effect_420_test.mbt`). New from the port:
  - Version 0.6.0: `moon.mod` and `@Concurrent.version()` (was 0.5.0).
  - Layer: `ServiceNotFoundError` (`key()`), `Context::get_unsafe(tag)` raising it and `Context::is_service_not_found_error(err)` (Effect `Context.getUnsafe`, `ServiceNotFoundError`, `isServiceNotFoundError`).
  - Sql: `PersistedQueueSql` (Effect `PersistedQueue.migrationsSql`, `layerMigrationsSql`, `makeStorageSql`, `layerStorageSql`, `makeStoreSql`, `layerStoreSql`): SQL-backed `@Persistence.PersistedQueueFactory` with its own migrations (PostgreSQL also gets `0003_widen_sequence`), so the schema can be migrated separately from worker startup. `Sql` now imports `Persistence`.
  - Sql (source compatible): `SqlClient::make` takes `is_transaction? : (SqlConnection) -> Bool`; when the database ended a transaction by itself (SQLite `ON CONFLICT ROLLBACK`), later statements and savepoints fail with `"SqlClient: the transaction has already ended"` and no rollback is sent.
  - Encoding: `Xml::elements_ns`, `Xml::attribute(element, namespace_uri, local_name)` and `Xml::resolve_qname` with `XmlNamespaces`, `XmlQName`, `XmlElement`, `XmlElementChild`; namespace bindings inherited from outside the collected subtree are kept.
  - Mcp: legacy (`2024-11-05`, `2025-03-26`) tool input schemas keep `$defs`.
  - Rpc (behaviour): an `uninterruptible` unary or client-streaming handler is also guarded against a raising middleware/handler (it becomes a `Defect` instead of escaping the fiber).
  - Bug fixes from 4.2.0: `DateTime::end_of` across a forward time-zone transition clamps to the last instant before the gap instead of jumping into the next period; `OtlpTracer` does not export spans with `sampled=false` (they still propagate their trace context).
  - Regression tests for `Ini::parse` section precedence, `SchemaBinary::to_codec` encode validation, `StepSchedule::min` with a completed child, and linear-time `Schema::is_email`.
  - API matrix: `isServiceNotFoundError` and the PersistedQueue SQL functions are mapped (n/a 416 → 409). Tests after the merge: native 2,666, wasm 2,466, js 2,467.

### Wave 4: SqlPg layers and COPY, multiplexed GraphQL WebSocket client, generic HTTP upgrades, core parity audit

30 packages. Native tests 2,549 → 2,604; wasm 2,368 → 2,409, js 2,368 → 2,410. Oracle (Effect differential) cases: 33,285. API matrix: 279 mapped Effect modules, 0 missing.

- **SqlPg: layers, COPY and the rest of the @effect/sql-pg surface** (several breaking):
  - Layers: `PgClient::layer(config)`, `PgClient::layer_config(config)` and `PgClient::layer_from(acquire)` provide the client under both `PgClient::tag()` and `@Sql.SqlClient::tag()`. The pool shuts down when the layer's scope closes. `PgConfig::config(url?, host?, port?, ...)` builds the `@Config.Config[PgConfig]` that `layer_config` loads (Effect `Config.Wrap`): the URL is applied first and explicit fields override it. The provider comes from the argument, else the context, else the environment. Configuration errors fail the layer with a `ConnectionError` whose operation is `"config"`.
  - `@Sql.SqlClient::tag()` and `@Sql.SqlClient::layer(client)` add the generic `SqlClient` service. `Sql` now imports `Layer`.
  - COPY: `PgConnection::copy_from` / `PgClient::copy_from` feed `COPY ... FROM STDIN` from a `Stream[Bytes, SqlError]`, and `copy_from_rows` takes a stream of rows. `PgConnection::copy_to` / `PgClient::copy_to` stream `COPY ... TO STDOUT`, and `copy_to_rows` parses rows from the text format.
    - The source is only pulled after the previous chunk has been written, and `copy_to` only reads when the consumer pulls.
    - Data is sent in CopyData messages of at most `copy_chunk_size` bytes (default 64 KiB), and `max_copy_bytes` caps the total in either direction.
    - When the source fails, the caller is interrupted, or the limit is hit, the driver sends CopyFail and the session stays usable. An abandoned `copy_to` sends a CancelRequest and drains back to ReadyForQuery.
    - Helpers: `encode_copy_text_row`, `parse_copy_text_row`, `encode_copy_data` and `encode_copy_done`.
  - Breaking: `BackendMessage::CopyInResponse`, `CopyOutResponse` and `CopyBothResponse` now carry `format~` and `columns~`.
  - `PgClient::query_text_values` / `PgConnection::query_text_values` return raw text values with field metadata in a new `PgTextResult` (Effect `queryTextValues`).
  - `PgConnection::execute_batch` pipelines a batch in one round trip, and `SqlClient::batch` on a `PgClient` uses it.
  - `PgClient::with_transaction` passes a transaction-bound `PgClient`, so COPY and text-value queries join the transaction. `PgClient::reserve` returns the native session, and `PgClient::in_transaction` is new.
  - Breaking: `PgConfig` gains the fields `prepare` (turn off the named-statement cache for PgBouncer), `min_connections`, `idle_timeout_ms`, `connection_ttl_ms`, `acquire_timeout_ms`, `span_attributes`, `copy_chunk_size` and `max_copy_bytes`. `PgConfig::make` takes matching optional arguments.
  - Behaviour changes:
    - Nested pg transactions now issue `RELEASE SAVEPOINT`, as @effect/sql-pg does.
    - A closed `PgClient` fails new statements instead of reopening sessions.
    - `PgClient::scoped` preallocates `min_connections`.
  - Tests: hermetic fake-server transcripts for every COPY path, layers, batches and `prepare=false`. A second postgres:17 session (COPY, CopyFail, text values, batch) is captured and replayed byte for byte. New live tests are gated by `MBT_PG_URL`.
- **GraphQL: graphql-transport-ws client multiplexes one shared connection** (breaking):
  - `GraphQLProtocol::websocket` and `websocket_url` now open a single WebSocket per transport, lazily on the first operation, and multiplex every operation over it by id (Effect `GraphQLProtocol.makeWebSocket`, graphql-ws `createClient`). There is one `connection_init` / `connection_ack` per socket. Operations wait for the ack, then get their own `subscribe`. Stopping or interrupting an operation's stream sends `complete` for its id. Keep-alive pings are sent per connection.
  - Breaking: both functions take a `@async.TaskGroup` as their first argument. The reader, timers and closes run as `no_wait` tasks of that group. Once the group ends, new operations fail with a fatal `TransportError`.
  - New options: `idle_timeout_ms` (default 0) closes the socket with code 1000 when no operation is left, either at once or after the timeout. `clock` paces the ack timeout, keep-alive, idle close and reconnect delays.
  - New `reconnect` option, a `@Schedule.StepSchedule[Int64, TransportError]`. By default there is no reconnect: a lost connection fails its operations and the next operation reconnects. With a schedule, a retryable loss reopens the socket and resubscribes subscriptions and unsent operations with their ids. Queries and mutations already sent are never replayed. Attempts reset after each ack. Fatal close codes are not retried. `default_websocket_reconnect()` gives graphql-ws's 5 jittered exponential attempts.
  - Tests: concurrent operations on one connection, id routing, complete on stop and on interruption, idle close, lazy reconnect, schedule-driven resubscription, fatal codes, keep-alive and ack timeout. They use scripted loopback peers and a TestClock.
- **IDNA is shared between Net and Http** (breaking):
  - The UTS #46 + NFC implementation and its Unicode 17 tables move from `Http/url_idna*.mbt` to `Data` (`Data/idna.mbt`, `Data/idna_data.mbt`). `Data` is a pure package that both `Net` and `Http` now import, so core/async isolation is unchanged. New `@Data.idna_to_ascii(domain, check_bidi?)` runs the full UTS #46 ToASCII with no ASCII shortcut.
  - Breaking: `@Http.punycode_encode` / `punycode_decode` move to `@Data.punycode_encode` / `punycode_decode`. `@Http.domain_to_ascii` keeps its WHATWG behaviour (ASCII fast path, forbidden code points) on top of the shared core.
  - Behaviour change: `@Net.DomainName` (and so `Host` / `HostPort`) drops its own hand-written case folding and Punycode code. Names with non-ASCII code points or `xn--` labels go through `@Data.idna_to_ascii` with CheckBidi: the full UTS #46 mapping, NFC, CONTEXTJ, the Bidi Rule and A-label verification. The RFC 1123 rules (with underscores) and the hyphen rules on the Unicode form of A-labels are then applied on top.
    - For example, `"cafe\u{301}.fr"` now equals `"café.fr"`, `"Ⅻ.com"` becomes `"xii.com"`, and stray ZWJ and disallowed code points are rejected.
    - Inputs longer than 1024 code units are rejected up front.
  - Parity tests: every name that `DomainName` accepts from the Http IDNA vectors and the Node oracle rows converts exactly as `@Http.domain_to_ascii(check_bidi=true)`.
- **Http: generic HTTP/1.1 protocol upgrades on client and server** (behaviour changes):
  - Client: `HttpClientResponse::upgrade()` hands over the connection of a `101 Switching Protocols` response as a raw `@Net.Socket` (Effect `HttpClientResponse.upgrade`). Ask for it with `HttpClientRequest::upgrade(protocol=...)`. Bytes the server sent right after the response head come first on the socket. The connection can be taken once, the caller owns it, and closing the request's scope closes it. Any other status fails with `StatusCodeError` ("expected 101 Switching Protocols"); a 101 without a connection (`make`, in-process clients) fails with `TransportError`.
  - Pool ownership: an upgraded connection is detached from its `HttpClientPool` (slot freed, never reused, evicted or closed by the pool, and it survives `pool.close()`).
  - Server: `HttpServerRequest::upgrade_socket(protocol?, headers~)` switches to any protocol and returns the raw connection (Effect `upgradeWith` for non-WebSocket protocols). It answers `101` with `Connection: Upgrade`, `Upgrade: <protocol>` and `headers`, discards an unread request body first (413 past `max_body_size`), and refuses with 426 (no or another protocol offered, or HTTP/1.0), 400 (no `upgrade` token in `Connection`) or 503 (shutting down). Invalid response headers fail without answering. The connection is closed when the handler returns. `HttpServerRequest::upgrade_protocols()` lists the offered protocols.
  - The WebSocket upgrade (`HttpServerRequest::upgrade`, `HttpRouter::websocket`) is now built on the same protocol switch; the live server itself only knows raw upgrades.
  - Behaviour change: `HttpServerRequest::upgrade_channel` switches non-WebSocket protocols to a raw byte channel instead of failing the WebSocket handshake with 400.
  - Behaviour change: `HttpClient::live` sends `Connection: Upgrade` for requests with an `Upgrade` header (it used to drop the request's `Connection` header, or send `keep-alive` with a pool). A `101` answering a request without `Upgrade` now fails with `TransportError` and closes the connection. On js, where `fetch` cannot hand over a connection, upgrade requests fail up front with a `TransportError` saying so.
  - Behaviour change: `@Http.domain_to_ascii` returns `None` for non-ASCII domains longer than 1024 UTF-16 code units, before Punycode runs (the limit `@Net.DomainName` uses). ASCII domains are unaffected.
  - Tests: native loopback tests for a custom protocol (both directions, early bytes, large writes), refusals (426/400/413/HTTP/1.0, invalid headers), pooled reuse and detachment, unexpected 101, scope close, and a WebSocket running over a client upgrade. All-target tests for non-upgradeable responses and requests, and a js test for the up-front refusal.
- **Core parity audit: Config, Stream/Sink, Schema, Data, Encoding against Effect 4.1.7** (several breaking; table in `docs/AUDIT_WAVE4.md`):
  - New oracle suite `config` (948 cases): every `Config` constructor and combinator loaded from `ConfigProvider.fromUnknown` / `fromEnv`, compared as value, missing or invalid. The `stream` suite gains sinks run to a result and through `transduce` plus `filterMap` (1,008 cases), `collections` gains 14 more `Chunk` operations, and `schema` gains 15 schemas and 26 inputs (7,105 cases). A new test feeds the CSV and NDJSON fixture documents to the streaming decoders in 1, 2, 3 and 7 character chunks.
  - Breaking (behaviour): `Config::or_else` falls back on every error, as Effect's `Config.orElse` does (missing data, invalid data and unavailable sources). It used to recover only missing data. When both sides fail the error is `Or(self_error, fallback_error)`, which counts as missing exactly when the fallback's error does. To recover only missing data, use `with_default` or `option`.
  - Breaking (behaviour): `Config::port` accepts 1 to 65535 (Effect `Config.Port`). Port 0 is now invalid.
  - Behaviour changes in Config:
    - A scalar config that finds a JSON object or array reports the key as missing instead of invalid. `ConfigProvider::from_json` / `from_unknown` no longer raise `InvalidData` for a container read as a scalar, so `with_default` and `option` apply.
    - `array_of` / `string_array` read a value at the key before indexed children (`K=a,b` wins over `K_0`).
    - Inside an array or record that exists, a missing element (an index gap, an empty or structured entry) is `InvalidData`, not `Missing`.
    - `Config::int` / `int64` / `port` accept an exactly integral number in exponent or decimal form (`1e3`, `10.0`). Hex is still rejected.
    - `Config::double` accepts `Infinity`, `-Infinity` and `NaN`.
    - `Config::duration` reads `-Infinity` as negative infinity (it gave positive infinity).
  - Breaking (Sink API, names now mean what they mean in Effect):
    - `Sink::fold(initial, cont, f)` is Effect's `Sink.fold`. It stops as soon as `cont(acc)` is false after an element (the rest of the chunk is leftover) and does not check `cont` on `initial`. The old two-argument `Sink::fold(initial, f)` is `Sink::reduce(() => initial, f)`.
    - `Sink::fold_until(initial, max, f)` is Effect's `Sink.foldUntil`: it folds at most `max` elements. The old predicate form is the new `Sink::fold`, or `reduce_while` to also check the initial state.
    - `Sink::take_while(pred)` is a new function with Effect's `Sink.takeWhile` semantics: the first failing element is consumed and dropped. It used to be an alias of `collect_all_while`, which still keeps the boundary element as leftover.
  - Breaking (behaviour): `Sink::take_while_filter`, `take_while_async` and `take_while_filter_async` consume and drop the first rejected element, as Effect's `takeWhileFilter` / `takeWhileEffect` / `takeWhileFilterEffect` do. They used to keep it as leftover, so `transduce` stopped there.
  - Breaking (behaviour): `Stream::transduce` follows Effect's `Stream.transduce`:
    - The run that sees upstream end emits its result. An empty stream emits one result, and a sink that finishes exactly at the end of input is followed by one result for the empty remainder (`[1, 2, 3, 4]` with `take(2)` gives `[[1, 2], [3, 4], []]`).
    - A typed upstream failure ends the current run like the end of input: its partial result is emitted before the stream fails. Leftovers are dropped.
    - Sinks now receive whole chunks instead of one element at a time.
    - A run that consumes nothing while upstream is still open still ends the stream; Effect would emit forever.
  - Schema:
    - `is_int` requires a safe integer (|x| ≤ 2^53 − 1, Effect `isInt`), so `1e21` is rejected.
    - `is_int32` / `is_uint32` are the group of `is_int` and the range check. They report Effect's two messages ("Expected an integer" / "Expected a value between …") instead of one combined message.
    - In `First` error mode, decoding stops at the first issue of a check group too.
    - `from_json_string` reports "Expected a valid JSON string, got …" for unparsable input, instead of the parser's message.
    - `is_uuid` exports Effect's `pattern`.
    - A versioned `is_uuid(version=n)` exports the JSON Schema format `uuid`; it used to export `uuid:n`, which is not a JSON Schema format.
  - Allowlisted differences, each with a reason in `scripts/oracle/allowlist.json`:
    - Config: trimming, case-insensitive booleans, bare-number durations and byte sizes, Int32, trimmed list items, strict record entries.
    - Chunk: `make_by(0)` is empty.
    - Schema: equivalent int32/uint32 JSON Schemas, and the missing `contentSchema` of `from_json_string`.

### Wave 3: GraphQL, Sql and SqlPg, DevTools, our own WebSocket client, follow-ups

30 packages. `DevTools`, `GraphQL`, `Sql` and `SqlPg` are new. Native tests 2,368 → 2,549; wasm and js 2,215 → 2,368 each. API matrix: 279 mapped Effect modules, 0 missing.

- **`docs/UPSTREAM_ISSUES.md`** (new) lists 11 upstream bugs and limitations, each with a standalone repro project under `docs/upstream-repros/`:
  - core/async: closing a listener does not wake `accept`;
  - the core/async WebSocket client aborts the process on concurrent sends, on pings over 125 bytes and on scheme-less URLs, and `close` does not wake `ping`;
  - a moonc `--release` internal assertion;
  - x json5 has no nesting limit;
  - `@env.rand` returns `None` on wasm-gc;
  - and others. Each entry links to the workaround in our code.
- **New `GraphQL`** (Effect `graphql/*`):
  - Typed client with HTTP, SSE, graphql-transport-ws and in-process transports, plus groups, middleware, resolvers and pagination.
  - A spec server: October 2021 parser and printer, all 27 graphql-js validation rules, async execution, introspection, `QueryLimits` (size, tokens, depth, complexity, aliases), and GraphQL-over-HTTP, graphql-sse and graphql-transport-ws endpoints.
  - 2,590 graphql-js and Effect oracle cases.
- **New `Sql`** (Effect `sql/*`):
  - Parameter-bound `Statement` builder with pg, sqlite and mysql compilers.
  - `SqlClient` with nested savepoint transactions and `after_commit`.
  - `SqlResolver`, `SqlSchema`, `SqlModel`, `Migrator` (file-system loader) and a recording test driver.
- **New `SqlPg`**: a pure-MoonBit PostgreSQL protocol v3 driver.
  - Authentication: SCRAM-SHA-256(-PLUS); MD5 and cleartext only when opted in. TLS with libpq-style `sslmode`.
  - Queries: prepared-statement LRU cache; binary and text decoding (arrays, numeric, json, timestamps); streaming portals.
  - LISTEN/NOTIFY as a Stream, and a CancelRequest when a query fiber is interrupted.
  - Pool, row and byte limits, and `statement_timeout`.
  - Live suite against postgres:17, gated by `MBT_PG_URL`.
- **New `DevTools`** (Effect `devtools/*`):
  - Byte-compatible wire schema.
  - A client that mirrors the Tracer, the metrics and the pings, and reconnects on a Schedule with a bounded buffer.
  - A server hub on `HttpRouter::websocket`, and layers.
  - Interop with Effect's client and server in Node is tested in both directions.
  - `Observe` gains `Tracer::subscribe`.
- **WebSocket client on our own engine** (breaking):
  - The client no longer uses the core/async WebSocket client.
  - Masks come from `SecureRandom::system`. Sends are serialised. The close handshake has a timeout, and keepalive has no lost-pong race.
  - Supports subprotocols, custom headers (reserved ones refused), `wss://` and HTTP CONNECT proxies.
  - permessage-deflate (RFC 7692) on client and server, with a decompression-bomb limit.
  - `connect`, `with_connect` and `make_channel` now take `options`, `protocols`, `group` and `proxy*`.
  - `WebSocketConn::accept` performs the server handshake on a raw socket. Handshakes time out after 30 s by default.
- **Follow-ups** (several breaking):
  - RSA private-key operations are blinded and each result is verified.
  - `Url` hosts: full UTS #46 mapping and NFC normalisation (Unicode 17), the CONTEXTJ and Bidi rules, the WHATWG IPv4 host parser, and percent-encoded userinfo.
  - `HttpClientPool` evicts idle connections in the background when given a `group`.
  - Jose imports and exports RSA-OAEP and ECDH-ES JWE keys as SPKI, PKCS#8 and PEM.
  - `handle_payload_stream` answers 413.
  - `Channel::from_iterable` takes an iterator factory and runs again on every run.
  - Retry never retries a defect or a plain interruption, as in Effect.
  - `Schema::int` exports int32 bounds and reports Effect's issues.
  - The table generators are in `scripts/gen/idna/`.
- **Test hardening**: three live tests no longer race under parallel load: the Net abrupt-disconnect test, the Net listener-closed test, and the HttpClientPool idle-close test.

### Wave 2: JOSE, asymmetric crypto, WebSocket server, connection pool, parity

26 packages (`Jose` is new). Native tests 2,077 → 2,368; wasm/js 1,961 → 2,215. API matrix: 258 mapped Effect modules, 0 missing.

- **Crypto: asymmetric**
  - Ed25519, X25519, ECDSA and ECDH on P-256/384/521, and RSA (PKCS#1 v1.5, PSS, OAEP), in constant-time pure MoonBit.
  - `KeyFormat`: SPKI, PKCS#8, PKCS#1/SEC1 (read only), PEM and JWK.
  - Verified with Wycheproof subsets and Node WebCrypto cross-checks.
- **Crypto: randomness** (breaking)
  - `SecureRandom::system()` is seeded from `@env.rand`, which is OS entropy on native, js and wasm.
  - `@Platform.secure_random_live` is removed.
  - MCP HTTP session ids now come from it.
- **New `Jose`** (Effect `jose/*`):
  - JWS: HS*, RS*, PS*, ES* and EdDSA; compact, flattened and general JSON forms.
  - JWE: dir, AES-KW, AES-GCMKW, PBES2, RSA-OAEP and ECDH-ES(+KW), with AES-GCM or AES-CBC-HS content encryption.
  - JWK/JWKS with RFC 7638 thumbprints and a cached remote key set; JWT claim validation.
  - Security hardening per RFC 8725: `alg: none` must be opted into, algorithm confusion is blocked, inputs are bounded.
  - Verified with RFC 7515–7520/8037 vectors, plus jose npm and Effect oracles in both directions.
- **Server-side WebSocket** (`HttpRouter::websocket`, `HttpServerRequest::upgrade`, a working `upgrade_channel`):
  - Pure RFC 6455 codec, handshake and engine (`Net/websocket_*.mbt`). Enforces client masking, 1002/1007/1009 closes and size limits.
  - Keepalive and idle timers, subprotocols, and a same-origin check by default.
  - Shares the HTTP server's connection limits; open WebSockets get close code 1001 on shutdown.
- **`HttpClient` connection pool** (`HttpClientPool`, `HttpClient::live(pool?)`):
  - Keyed by origin, proxy and TLS settings; idle, lifetime and per-host limits; FIFO waiting.
  - Each idle connection is probed before reuse. Idempotent requests are retried once on a stale connection.
  - Breaking: `layer_live` pools by default.
  - Plain GET throughput: about 23k → 31k req/s, with no more port exhaustion after ~16k requests.
- **Parity and hardening** (several breaking):
  - `Stream::concat_all`, and `concat` flattens nested chains, so 1000 nested concats take 0.07 s instead of 0.2 s.
  - YAML, JSON5 and TOML parsers no longer recurse, so `ENCODING_DEFAULT_MAX_DEPTH` is Effect's 1000.
  - YAML alias-expansion budget (`max_alias_expansion`, default 1M nodes) against billion-laughs input.
  - `Jsonc::parse` rejects trailing commas by default.
  - `SemVerRange` excludes pre-releases the node-semver way (`include_prerelease` opts back in).
  - Schema's JSON Schema output matches Effect: `additionalProperties`, number checks, `minLength`, tuples and unions. HttpApi's OpenAPI output uses `additionalProperties: false`, as Effect does.
  - `Url` keeps an empty `?` / `#` and converts internationalised hosts to Punycode.
- **Fixes**:
  - `Stream::from_iter` can be re-run; it replays up to `replay_limit` elements, and `from_iterable` is new.
  - `scan_async` and `map_accum_async` keep the elements they emitted before a failure.
  - `retry` resets its schedule after progress.
  - `run_main` exit codes follow Effect.
  - The file-system KeyValueStore queues writers to the same key fairly within a process: 3× throughput, p99 from 726 ms to 33 ms.
  - HttpApi answers an oversized chunked body with 413 (`HttpBodyError::TooLarge`).
  - `Config::duration` accepts Effect duration strings.
  - Cli prints diagnostics to stderr.
  - The live HTTP server drains the request before closing a rejected connection, and honours HTTP/1.0 connection semantics.
- **Production evidence**:
  - Reference service `examples/todo`: HttpApi, Rpc, Layer, a file-system KeyValueStore, metrics, OTLP, Cli, and graceful SIGTERM drain. It has a native e2e test and `scripts/e2e-todo.sh` (CI step 4b).
  - Load generator `examples/loadgen`, run by `scripts/bench-http.sh`; results in `docs/PERFORMANCE.md`.
  - Seven guides under `docs/guides`, compiled and tested on all targets.

### Wave 1: new modules and production backlog

25 packages: `Crypto`, `Protobuf` and `Mcp` are new. Native tests 1,878 → 2,077; wasm/js 1,769 → 1,961. API matrix: 252 mapped Effect modules, 0 missing.

- **Dependency policy**: `moonbitlang/x@0.5.9` is now the only allowed external module. Its hashes, HMAC, AES, ChaCha and bcrypt back `Crypto`. `scripts/check-tree.sh` enforces the rule.
- **New `Crypto`** (Effect `crypto/*`, pure sync):
  - `Digest`, `Mac` (HMAC with constant-time verify), `Kdf` (HKDF, PBKDF2).
  - `Aead` (AES-GCM, ChaCha20-Poly1305, XChaCha20-Poly1305), `Cipher` (AES-CTR, AES-CBC), `KeyWrap` (AES-KW).
  - `Password` (PBKDF2 and bcrypt, PHC format).
  - `SecureRandom` (ChaCha20; uuid v4/v7, ulid). Its live entropy source changed in wave 2.
  - Checked against RFC, NIST and Wycheproof vectors. Signatures, key agreement and asymmetric key formats are planned.
- **New `Protobuf`** (Effect `protobuf/*`, pure sync):
  - Wire reader and writer with exact 64-bit integers; descriptor registry for proto2, proto3 and editions.
  - Dynamic message codec with unknown fields and extensions; limits against hostile input.
  - Checked against Effect golden vectors, canonical vectors and fuzzing.
- **New `Mcp`** (Effect `ai/Mcp*`):
  - Model Context Protocol server and client: tools, resources, prompts, completion, logging, sampling, roots and elicitation.
  - stdio and streamable-HTTP transports, plus `McpTest`.
  - Checked against Effect transcript oracles.
- **Persistence**:
  - Breaking: `KeyValueStore::compare_and_set` and `modify_atomic`, and `StoreError::Conflict`.
  - The file-system store uses a cross-process lock-file protocol with stale-lock recovery, and is tested with two real processes.
  - `PersistedRateLimiter` and `PersistedCircuitBreaker` use CAS loops, so instances and processes can share a key. The breaker adds generations and a probe lease.
- **Resilience defaults unified** (breaking):
  - Both breakers back off uncapped unless `max_reset_timeout` is given.
  - `Retry-After` hints are capped at one hour.
- **Observe**: a metric's kind is part of its identity. A gauge no longer replaces a counter of the same name (Effect behaviour).
- **Platform**: `FileSystem::watch` releases its watcher when the scope is already closed.
- **Effect oracle pipeline** (`scripts/oracle/`, `node scripts/oracle/gen.mjs`):
  - 25,510 differential cases across Duration, Cron, DateTime, Schedule, Stream, Schema, numeric types, collections, Http and Encoding.
  - Behaviour fixed to match Effect:
    - Duration parsing and formatting;
    - Cron DST-gap firing and `format`;
    - `DateTime::add` unit order;
    - `Stream::grouped` and `take_right` flush before failing;
    - Schema JSON Schema output and messages;
    - `SemVerRange` formatting;
    - `Url.origin` for opaque schemes;
    - YAML core tags.
  - Remaining intentional differences are in `scripts/oracle/allowlist.json`, each with a reason.

### Production pass (breaking)

Fast-iteration policy: breaking changes are accepted when they give a better API; the API baseline is re-saved afterwards. Native tests 1,810 → 1,878, wasm/js 1,723 → 1,769. `pub fn` 6,095 → 6,066 because duplicated variants were folded together.

- **Breaking: side-by-side variants folded into one canonical function**
  - `Async`:
    - `bracket_protected[_with_cause](clock?)` replaces the `*_clock` variants.
    - `MultiSemaphore::with_permits(wait_span?, wait_span_attributes?)` replaces `with_permits_traced`.
    - `Task::yield_now(priority?)` replaces `yield_now_with`.
    - `timeout_outcome` is removed (use `timeout`); `timeout_to` and `timeout_option` gain `clock?`.
  - `Layer`: `LayerRef::get(scope)` is now async and returns `Outcome`; it borrows the live generation and absorbs `get_scoped`. The old sync `get` could return a service that had already been released.
  - `Stream`:
    - `grouped_within(clock?)` replaces `grouped_within_with_clock`.
    - `from_queue(max_chunk_size~ = 4096)` drains buffered items into one chunk per pull.
  - `Resilience`:
    - `CircuitBreaker::make(max_failures?, trip_policy?, reset_timeout~, ...)` replaces `new` and `make_with_policy`.
    - `protect_async(ignore_error?)` replaces `protect_async_with`.
  - `State`: `ScopedCache::get_scoped` is removed; use `get(scope~)`.
  - `Stm`: `run_tx(max_attempts~)` replaces `run_tx_with_retry`.
  - `Observe`:
    - `counter`, `gauge`, `frequency`, `summary`, `histogram` and `timer` take `labels?` / `boundaries?` / `max_age_ms?`; the `*_with_labels`, `summary_with_timestamp` and `timer_with_boundaries` variants are removed.
    - `Tracer::new(rng?)` replaces `Tracer::with_rng`.
  - `Encoding`: `Zip::decode` and `decode_bytes` take the limits directly, replacing `*_limited`. Defaults are now bounded: 65,535 entries and 256 MiB.
  - `Schema`: `JsonSchemaDocument::to_json(dialect?)` with the new `JsonSchemaDialect` replaces `to_draft07_json` and `to_draft04_json`.
  - `Http`:
    - `HttpServer::live` and `with_live` take `options~ : HttpServerOptions`, replacing `live_with`, `serve_with` and `live_graceful`.
    - `HttpClient::live(..., connect_timeout?, max_response_size?)` replaces `live_with`.
  - `Net`:
    - `Socket::connect` and `connect_tls` take `timeout?`, replacing the `*_with_timeout` variants.
    - `WebSocketConn::connect` and `with_connect` take `max_message_size` (default 16 MiB), `timeout?`, `trust`, `close_timeout` and `keepalive_interval?`, replacing `connect_with_options`, `connect_with_trust` and `with_connect_options`.
  - `Platform`: `ChildProcessHandle::kill(signal, force_kill_after?)` sends exactly the requested signal; escalation to SIGKILL is now opt-in. Before, it escalated silently after 200 ms.
- **Secure defaults**:
  - `HttpServerOptions` defaults:
    - 1,024 connections;
    - 60 s keep-alive idle timeout;
    - 30 s request-head read timeout (Slowloris protection, answered with 408);
    - 16 KiB request head and 100 header fields (431 when exceeded);
    - 16 MiB body;
    - 20 s graceful drain on close.
  - `HttpClient::retry_transient` retries only idempotent methods unless `retry_non_idempotent=true`. OTLP opts in.
  - Rpc socket server: each client gets a bounded write queue, and `write_timeout` (default 30 s) disconnects clients that stop reading.
  - Parsers have a nesting limit, `max_depth`, defaulting to `ENCODING_DEFAULT_MAX_DEPTH = 256`. Over-deep input returns an error instead of overflowing the stack.
  - `Schema::suspend` recursion is capped at 256 levels.
  - `Data.RegExp` is now a linear-time Pike VM, so catastrophic patterns can no longer hang or overflow the stack.
- **Behavior changes**:
  - `Yaml::parse` fails on a stream with more than one document (use `parse_all`). It also rejects duplicate keys, `a: b: c`, and invalid merges (Effect parity).
  - `Schedule::fixed` and `Schedule::during` match Effect exactly at boundaries.
  - `SystemErrorKind::DirectoryNotEmpty` is new (ENOTEMPTY).
  - `HttpClient::timeout` returns an immediate failure at once, instead of waiting out the timeout and reporting "timed out".
- **Fixes**:
  - `Stream`: a cancelled pull no longer permanently ends `split_lines`, `decode_utf8`, `ndjson_decode`, the compression codecs, `take_right`, `concat` and the other stateful operators.
  - `State`: `ScopedCache` followers survive leader cancellation and `invalidate`. `Cache` and `ScopedCache` discard values from abandoned lookups. `AsyncPool` borrowers can be cancelled while their item is being created (with `group?`).
  - `Persistence`: `PersistedQueue` no longer loses its dedupe record when a crash happens during `ack`, and duplicate offers can no longer race.
  - `Resilience`: in `PersistedCircuitBreaker`, a stale slow result no longer flips the breaker's state.
  - `Otlp`:
    - every attempt has a timeout (`request_timeout`, default 10 s), and `OTEL_EXPORTER_OTLP_*_TIMEOUT` is honoured;
    - a 429 without `Retry-After` backs off 5 s (Effect policy);
    - `discarded_count` counts all telemetry that was lost.
  - `Net`: WebSocket keepalive.
- **Performance** (native, release):
  - `Scheduler::flush` is no longer quadratic: 20k tasks went from 160 ms to ~0.
  - The `MultiSemaphore` waiter queue is O(1).
  - `from_queue` streaming is 5× faster.
  - Small Stm transactions are ~17% faster.
  - Base64 and Hex decoding are 2× faster.
- **New tests**:
  - Seeded fuzz tests for every Encoding decoder and the Data parsers.
  - Native soak tests with 200 clients and random cancellation for `HttpServer`, `SocketServer`, WebSocket and the Rpc socket server.
  - Real-shell syntax checks of the generated completion scripts.
  - A native benchmark harness (`Testing/bench_native_test.mbt`, `Encoding/encoding_bench_test.mbt`).

### Deep audit

Two deep audit passes over all 22 packages: about 120 correctness fixes, each with a regression test, plus a test-hardening pass that removed wall-clock races (8 parallel stress runs × 3 targets with no failures). Native tests 1,306 → 1,809, wasm/js 1,280 → 1,723. `pub fn` 6,009 → 6,095. Signatures stayed compatible in this pass.

- **Behavior changes callers may notice**:
  - `Cli`: a non-repeatable flag given twice is now an `InvalidValue` error instead of silently keeping the last value (Effect parity).
  - `Otlp`: counters export `isMonotonic` from the counter's `incremental` flag (default `false`) and no longer clamp negative deltas (Effect parity).
  - `Observe`: trace and span ids are random; use `Tracer::with_rng` for deterministic ids.
  - `Http`: the live server closes the connection on `Connection: close`, on Content-Length + Transfer-Encoding (400), after a failed body, and when a streamed response fails mid-body (no fake final chunk). `HEAD` falls back to `GET` routes. `follow_redirects` returns a 307/308 instead of replaying a consumed streamed body.
  - `Rpc`: JSON-RPC 2.0 errors use the standard codes (-32700/-32600/-32601) and typed errors keep their own `code`/`message`.
  - `Net`: the UDP DNS resolver ignores datagrams from other sources or with a wrong id/question, and retries truncated (TC) answers over TCP.
  - `State`: cancelling a `Cache` lookup leader with no followers now cancels the lookup.
  - `Data`: `SemVerRange::parse` accepts npm partial versions, X-ranges and hyphen ranges.
  - `Testing`: `Gen::zip` shrinks both sides; all-negative `int_between` ranges shrink toward zero.
- **Fixes by package** (highlights): Duration signed saturation, Pool double release, `RcMap::invalidate` while in use (`Concurrent`); MultiSemaphore oversize/overflow, FiberHandle/FiberMap races, self-interrupt abort, `fork_in` finalizer growth, shield-token leak, zero-delay `forever` starvation (`Async`); `merge_all` fail-fast and scoped release timeouts (`Layer`); quadratic exponential schedules and zero-delay spins (`Schedule`); Stm nested-transaction read propagation; `$ref` escaping, `tagged_union` tag handling, draft-04 export (`Schema`); `Stream::sliding` partial window, hangs when writing into Dropping queues (`Stream`); PersistedQueue crash recovery ordering (`Persistence`); Bulkhead cancel-on-grant (`Resilience`); memory FileSystem parity with live, child stderr deadlock, KV temp-file cleanup, ELOOP mapping (`Platform`); shell injection in generated completions (`Cli`); request smuggling, 100-continue, header injection via URL, open redirect in the static server, cookie `Expires` parsing (`Http`); socket-client fd leak, in-flight interrupts on disconnect, JSON-RPC batches (`Rpc`); WebSocket aborts on malformed URL/oversized ping/concurrent sends, datagram leak (`Net`); SSE field injection, TOML/YAML/XML/JSON5/CSV conformance, SchemaBinary dictionary rollback (`Encoding`); Prometheus `+Inf`/NaN output (`Observe`); OTLP double-counted deltas, lost batches on cancel, shutdown timeout (`Otlp`).
- **Second pass**:
  - Fixes: forked fibers cancelled before they start now run their `defer`s; `Fiber::run_in` unregisters its finalizer; concurrent `ManagedRuntime::dispose` waits for teardown; `Random::next_between` overflow; `Resource::auto_refresh` close during a stuck refresh; `PartitionedSemaphore` oversize waiters and release overflow; `RpcClient::close` sends `Eof` before closing; the Rpc server forgets ended clients; exact JSON-RPC ids; linear-time NDJSON/line splitting with a buffer limit; random DNS transaction ids; `HttpServer` and `SocketServer` no longer hang on close (closing the listener does not wake `accept` upstream) and retry transient accept errors; Base64 accepts non-zero trailing bits (Effect parity); TOML i64 range; INI section ordering; Tar large uid/gid and negative mtimes; streaming JsonArray pointer mode; OTLP span status per Effect (Unset + `effect.fiber.interrupted`); future `traceparent` versions; logfmt key injection; `ChildProcess` `is_running` after exit; `Terminal::from_stdio` concurrent and cancelled reads; `Prompt.multi_select` order.
  - Also: Rpc socket servers write each frame atomically (a cancelled handler no longer tears down the connection mid-frame); a cancelled `RequestResolver` leader on an injected clock no longer flushes the batch early.
  - Behavior changes: `Chunk::range(start > end)` returns `[start]`; Cli variadic count errors are `InvalidValue` (both Effect parity).
  - New modules: `Data.PathFilter` with `PathFilter::gitignore`/`dockerignore` (Effect `PathFilter` + `IgnoreFile`, checked against ~760 cases generated from Effect), `Platform.FileSystem::glob`.
  - Additions: `Supervisor::combine`, `Task::with_supervisor`, `Layer.SupervisorLayer::layer`, `MultiSemaphore::with_permits_traced`, `bracket_protected_clock`, `bracket_protected_with_cause_clock`, `Cause::combine_dedupe`, `Match::when_filter`, `Filter::map`, `Yaml::{parse_all, stringify, stringify_all}`, `Stream::grouped_within_with_clock`, `HttpServer::live_graceful` (graceful drain), `HttpApiClient::from_group`, `WebSocketConn::connect_with_trust`.
  - `API_MATRIX.md` is regenerated against the current local Effect sources: 229 mapped modules, 0 missing, 0 elsewhere, 0 unmapped.
- **Additions (first pass)**: `HttpServer::{live_with, serve_with}` (`max_connections`, `idle_timeout`, `max_body_size`); `WebSocketConn::{send_close, connect_with_options, with_connect_options}`; `Socket::{connect_with_timeout, connect_tls_with_timeout}`; `Queue::is_open`, `Enqueue::is_open`, `BackpressurePubSub::is_open`; `JsonSchemaDocument::to_draft04_json`; `Zip::{decode_bytes_limited, decode_limited}`; `Tracer::with_rng`; `MetricRegistry::counter_is_incremental`.

## 0.5.0 (2026-12-01)

Full Effect v4.1.7 Core, Protocol, CLI, Observability & Platform parity release scaling `opraying/concurrent` to **22 pure-MoonBit packages (`native + wasm + js`, zero FFI, zero `%identity`, zero external deps; `6,009` documented `.mbti` `pub fn`s, `684` public types; `226 / 226` mapped Effect v4 modules with `3,193 same + 123 alias = 3,316` matched exports, `311 n/a`, `0 missing`, `0 elsewhere`, `0 unmapped` in `API_MATRIX.md`)**:

- **Scope Pruning**: Removed experimental `EventLog/` and `Workflow/` packages to focus on the core 22-package concurrency, data, schema, encoding, platform, networking, HTTP, CLI, OTLP, HttpApi, and RPC SDK.
- **Breaking changes in retained packages** (from `./scripts/api-snapshot.sh diff` against the `0.4.0` baseline; every other signature change only appends optional `?` parameters and stays source compatible):
  - `Data.Trie` is now persistent: `Trie::insert` and `Trie::remove` return the new `Trie[V]` instead of the previous value (`V?`). Read the old value with `get` before the update.
  - `State.Cache::get_option` (alias `get_success`) is now `async`: it awaits an in-flight singleflight lookup for the key (Effect `Cache.getOption`).
  - `State.PubSubSubscription::take_all` is now `async`: it suspends while the buffer is empty until a message, `end`, or shutdown arrives (Effect `PubSub.takeAll`).
  - `State.AsyncPool::make_duration` is now `async` so it can prewarm `min_size` items (new `concurrency?`).
  - `Testing.check_async` is no longer `noraise`: `Defect`, `Interrupted`, and task cancellation from the property now propagate as `CheckAbort` instead of being reported as a shrinkable failure.
- **9 New Pure-MoonBit Packages (`native + wasm + js`)**:
  - **`Schema` (374 `pub fn`, pure sync)**: Bidirectional `Json` codecs (`decode_to`/`encode_to`/`link`/`link_decoding`/`to_iso_source`/`to_iso_focus`/`override_to_codec_iso`), `Brand` & `BrandError` (`Schema::brand`/`from_brand`), `@Schema.schema` `Config` bridge, multi-path `SchemaIssue` (`default_formatter`/`make_formatter_default`), 65+ checks (`BigInt`/`DateTime`/`BigDecimal`/`make_is_*`), 0-`n/a` `SchemaGetter` (48/48 `same`) & `SchemaTransformation` (`error_from_json_error`/`byte_size_from_{big_int,number}`), Draft 04/07/2020-12 & OpenAPI 3.0/3.1 `JsonSchema` export + `Schema::from_json_schema_document` compiler, `TestSchema`, and deterministic `arbitrary`.
  - **`Encoding` (185 `pub fn`)**: All 17 `encoding/*` modules (`Base64`, `Base64Url`, `Hex`, `Csv`, `Ndjson` with BOM & UTF-8 byte limits, `JsonArray`, non-BMP-safe `Sse`, `SchemaBinary`, `Ini`, `Jsonc`, `Json5`, `Toml`, `Yaml`, `Xml`, streaming PAX/UStar `Tar` with `BodyConsumed`, and `Zip`).
  - **`Platform` (215 `pub fn`)**: `PlatformError`, `Path`, `FileSystem` (`live` on `native+wasm`, clean `Unsupported` stub on `js`, full `memory` backend with `r+` non-truncating overwrite, `no_follow`, symlink-resolved `stat`, `birthtime`, and advisory `File::{lock, try_lock, unlock, with_lock}`), streaming `Stdio`/`Terminal`, `CommandLine` quote parser & templates, pipeline-wide scoped `ChildProcess` (non-deadlocking async large-stdin feeder & immediate `SigKill` reaping), `Runtime::run_main`, atomic file-backed `KeyValueStore` (`layer_file_system`), `logger_to_file`, `.env` loader, and `UserDirectories`.
  - **`Net` (399 `pub fn`)**: Full IPv4/IPv6 (RFC 5952)/MAC/CIDR/IDNA-Punycode `Host`/DNS algebra (`NetAddress`, `IpNetwork`, `IpInterface`, `Host`, RFC 1035 wire `DnsMessage` with 64-hop compression loop guard + live UDP `DnsResolver::udp`, `AddressResolver` with TTL caching), split-UTF-8 streaming TCP `Socket`/`SocketServer`, native/wasm client TLS (`Socket::connect_tls`/`TlsTrust`), RFC 6455 `WebSocketConn` (`connect`/`pair`/`to_socket`), and UDP `DatagramSocket`.
  - **`Http` (457 `pub fn`)**: Complete 31-module HTTP stack: radix+regex `FindMyWay` router (`:opt?`, `/:id(regex)`, `/:a-:b`), `Headers`, `Url`, `UrlParams`, `Cookies`, `HttpBody`, `HttpClient::{live, live_with}` (TLS trust root + HTTP proxy), `HttpServer*` (keep-alive unread body draining, `HEAD` `Content-Length` preservation, wire `Content-Encoding` passthrough), `@Schema`-integrated `HttpRouter`/`HttpServerRequest`/`HttpServerResponse`/`HttpClientRequest`/`HttpClientResponse`, RFC 9110 streaming compression/decompression + weak `ETag`, `Multipart`, `Mime`, `Etag`, `ProblemDetails`, `Template`, `HttpStaticServer`.
  - **`Cli` (257 `pub fn`)**: Two-stage declarative CLI parser (`Flag`/`Argument`/`Param`/`GlobalFlag`/`Command`), shared vs local subcommand flag scoping, boolean literals, Levenshtein auto-suggestions, `HelpDoc`/`Usage`, interactive `Prompt` & `wizard`, and escaped Bash/Zsh/Fish/PowerShell `Completions`.
  - **`Otlp` (82 `pub fn`)**: All 9/9 `observability/*` modules at 0 `n/a`: batched `OtlpExporter` with gzip compression (reused across retries) & shutdown timeout interruption, `OtlpProxy` (`/v1/{traces,logs,metrics}` HTTP proxy + `layer_from_config`), OTLP JSON & spec-compliant Protobuf wire encoding, `OtlpResource`, `OtlpLogger`/`OtlpMetrics`/`OtlpTracer`, and unified `PrometheusMetrics` exporter.
  - **`HttpApi` (330 `pub fn`)**: Declarative `@Schema`-typed `HttpApi`/`HttpApiGroup`/`HttpApiEndpoint`, real RFC 7578 multipart & W3C SSE/NDJSON/binary streaming schemas, `WithHeaders` server/client validation, multi-status & group/API runtime error dispatch, `HttpApiBuilder`, `HttpApiClient`, OpenAPI 3.1.0, Swagger & Scalar UI.
  - **`Rpc` (219 `pub fn`)**: `@Schema`-typed unary & bidirectional streaming `Rpc`/`RpcGroup`, middleware error decoding on `Never`-error RPCs, custom `defect` schema, JSON/NDJSON/JSON-RPC/`SchemaBinary` serialization, HTTP batching & cancellation propagation, TCP `Socket`/`SocketServer` & `Stdio` transports, `RpcTest`, and OpenRPC 1.3.2.
- **Deep Effect v4 Parity Across Existing 13 Packages**:
  - **`Concurrent` (364 `pub fn`)**: `Version` (`get_current_version`/`set_current_version`), signed/comparison/match `Duration` ops, `Cause` reason constructors/predicates/`Done`/`AnnotatedCause` preservation, `Exit::filter_*`, 0-`n/a` `ErrorReporter` (`is_ignored`/`get_severity`/`get_attributes`), interleaved LIFO `Scope` + `FinalizerStrategy::Parallel`, dual wall/monotonic `TestClock`.
  - **`Data` (864 `pub fn`, pure sync)**: New `Newtype[Key, Carrier]` module (6/6 `same`), `Match` combinator algebra & ES2025 `RegExp::escape` + `RegExp` matcher, `DateTime`/`TimeZone` (`zone_make_local`/`format_local`, leap-year calendar add, ISO weeks, sub-minute offsets), `Chunk::{make, from_array_unsafe}`, `BigDecimal`/`Rational`, persistent `Trie`, `JsonPointer`/`JsonPatch`, `Glob`, `TextDiff`, `Filter`, `Optic` 4×4 composition, `Graph` + `mutate`, `SemVer`.
  - **`Config` (71 `pub fn`, pure sync)**: `Config::unwrap`/`record_of`, `ConfigProvider::{make_value, make_record, make_array}`, FIFO `map_input`, `SourceUnavailable` propagation, `Redacted` `label?` & wipe-safe equality.
  - **`Stm` (214 `pub fn`, pure sync)**: Explicit abort vs conflict separation, nested `or_else_watch` merge, `TxReentrantLock` reentrancy/upgrade/downgrade, `TxHashMap::{get_hash, has_hash}`.
  - **`Async` (450 `pub fn`)**: Priority `Scheduler` (`get_default_scheduler`), full `References.ts` `EnvRef`s, `Env::service_option`, `Fiber::get_current`, `Task::{fiber, with_fiber, with_fiber_succeed, yield_now_with, await_all_children, provide, provide_service_effect, on_exit_primitive, *eager}`, `AsyncScope::{update_service_scoped, acquire_disposable}`, `SchemaTask` async `@Schema` bridges, `with_permit_scoped` (`TxSemaphore`), nested `uninterruptible_mask` & `interruptible_mask`, `FiberHandle`/`FiberMap`/`FiberSet` `runtime`, proactive `TestClock` TTL `RcRef`/`RcMap`, FIFO `MultiSemaphore`.
  - **`Schedule` (121 `pub fn`) / `Layer` (136 `pub fn`) / `Observe` (204 `pub fn`)**: Exact-boundary `fixed`/`windowed`, DST `@Data.TimeZone`-aware `Cron`, `CurrentTimeZone` layers/tasks, `ConfigProviderLayer`, `LoggerLayer`, `ErrorReporterLayer`, `FiberRuntimeMetrics`, `Context::{has_same_cache, get_or_undefined*, share_default_value}`, cross-scope ref-counted `MemoMap`, `Layer::{span, parent_span, with_span, with_parent_span}`, reentrant-safe `ManagedRuntime::dispose`, timed `Logger::batched`, `Tracer` sampling, sliding-window `Summary` expiry.
  - **`State` (219 `pub fn`) / `Persistence` (108 `pub fn`) / `Resilience` (143 `pub fn`) / `Stream` (533 `pub fn`) / `Testing` (64 `pub fn`)**: Prewarmed `AsyncPool`, lease-counted `ScopedCache`, sticky `BackpressurePubSub::end`, `KeyValueStore::{to_schema_store, layer_storage}`, `Persistable::{exit_schema, from_schema}`, `PersistedQueue::layer_store_memory`, `ResultPersistence::layer_backing_*`, `PersistedCircuitBreaker::layer_store_memory`, `Stream::changes_stream` (`TxSubscriptionRef`), distinct `run_into_pub_sub`/`to_pub_sub_scoped`, 0-`n/a` `Pull`, `@Layer`-integrated `Stream`/`Channel`/`Sink`, leftover-preserving `Sink`/`peel`, 1-byte-safe gzip/deflate/zlib streams, 0-`n/a` `TestClock`/`TestConsole` layers & `Gen::configure_global`.

## 0.4.0 (2026-12-01)

Full Effect-v4 parity & durable runtime expansion scaling `opraying/concurrent` from 12 packages (`1,463` `pub fn`s, `152` types) to **15 packages (`1,777` documented `.mbti` `pub fn`s, `182` public types, zero FFI, zero `%identity`, zero external deps, `190/190` debug+release tests across `native`, `wasm`, `js`)**:

- **3 New Packages**:
  - **`Testing` (48 `pub fn`, 4 types)**: Integrated lazy `ShrinkTree[A]` + `Gen[A]` generators (`int_between`/`int64_between`/`bool`/`double`/`char`/`ascii_string`/`array_of`/`one_of`/`frequency`/`zip`/`map`/`flat_map`/`filter`), deterministic `TestHarness` (`advance_until_idle`, `sleep`, `with_test_env`), and sync/async property runners (`check`, `check_result`, `check_async`) with automatic counterexample shrinking.
  - **`EventLog` (29 `pub fn`, 5 types)**: Append-only `EventJournal` (`memory` + `KeyValueStore`-backed `backed_by_kv`, `write`, `entries`, `entries_after`, `compact`, `changes`, `subscriber_count`, `clear`), typed `EventDef[A]` & `EventGroup`, and `EventLog[E]` (`on_event`, `register_key_compactor`, `emit`, `replay_from`, `compact_by_key`, live `@Stream.Stream` `changes`).
  - **`Workflow` (29 `pub fn`, 8 types)**: Crash-resumable durable execution over `@Persistence.KeyValueStore`: journaled `Activity[A, E]` (`with_retry`) guaranteeing zero duplicate execution across restarts, durable `WorkflowContext::sleep` (persisted `wake_at_ms`), `DurableDeferred[A, E]` external signals with suspend/resume, idempotent journaled `DurableQueue[A]`, `Workflow[In, Out, E]`, and `WorkflowEngine` (`start`, `resume_run`, `complete_deferred`, `send_queue`, `cancel`, `status`, `list_run_ids`).
- **API & Ergonomic Parity Upgrades Across Existing Packages**:
  - **`Concurrent` (254 `pub fn`)**: `Duration::{abs_diff, times, to_hrtime}`, `Cause::{squash_option, die_message, flip_option, contains}`, promoted `Show::{output, to_string}` on concrete error/duration/status types.
  - **`Data` (148 `pub fn`, pure sync)**: Immutable `Chunk[A]`, `Differ[Value, Patch]` (`MapPatch`/`SetPatch`/`ArrayPatch`), `SemVer` & `SemVerRange`, and `Graph::{reverse, find_cycle, strongly_connected_components}` (Tarjan SCC).
  - **`Async` (251 `pub fn`)**: `AsyncClock::as_clock` + `[D : ToDuration]` `sleep`/`timeout*`, `Async::callback`/`while_loop`, 23 new `Task` pipeline combinators (`all`/`all_validate`/`all2`..`all4`/`for_each`/`race_all`/`race_first`/`scoped`/`acquire_use_release`/`suspend`/`never`/`delay`/`timed`/`sandbox`/`unsandbox`/`flip`/`option`/`result`/`tap_cause`/`on_interrupt`/`forever`/`replicate`), `FiberHandle`/`FiberMap` `only_if_missing` + `run_task`, `FiberMap::keys`, `FiberSet::{join_all, run_task}`.
  - **`Schedule` (103 `pub fn`)**: Injectable `clock? : @Async.AsyncClock` on `retry*`/`repeat*`, `StepSchedule::{add_duration, from_durations, collect_all, recur_while, recur_until}`, and `retry_task_{while, or_else}` / `repeat_task_{while, or_else}`.
  - **`Layer` (73 `pub fn`)**: `Context::update`, `Layer::from_config`, and scope-bound `ManagedRuntime::fork_task`.
  - **`State` (170 `pub fn`)**: Closure-backed covariant `Dequeue::map` and contravariant `Enqueue::contramap`, `PubSubSubscription::take_between`, `AsyncPool::make_duration`, `Cache::invalidate_when`, and `ScopedCache::{make_with, keys, invalidate_when}`.
  - **`Persistence` (45 `pub fn`)**: `KeyValueStore::{get_many, set_many, remove_many, export_json, import_json}` (lossless hex binary round-trip), promoted `StoreError::to_string`, and `PersistedQueue::{peek, drain_batch, clear}`.
  - **`Resilience` (82 `pub fn`)**: Cancellation-safe bounded FIFO **`Bulkhead`**, durable `KeyValueStore`-backed **`PersistedRateLimiter`** and **`PersistedCircuitBreaker`**, and `PlanStep::from_schedule_with_layer`.
  - **`Stream` (236 `pub fn`)**: `StreamEmitter[A, E]` + `Stream::callback`, channel bridges (`Stream::{from_channel, to_channel, pipe_through_channel, pipe_through}`, `Sink::{from_channel, to_channel}`), `[D : ToDuration]` `Stream::throttle` (shaping + enforcing + `burst`), `paginate`/`paginate_async`/`repeat_schedule`/`repeat_effect`/`sliding`/`dedupe`/`changes_by`/`partition_either`/`halt_after`/`interrupt_after`, cross-chunk lossless streaming codecs (`encode_utf8`/`decode_utf8`/`ndjson_encode`/`ndjson_decode`), `Channel::{scoped, acquire_use_release, suspend, catch_all, or_else}`, and 11 new `Sink` combinators (`sum_int64`, `sum_double`, `every`, `some`, `contains`, `for_each_chunk`, `for_each_while`, `drop_while`, `die`, `or_else`, `map_error`).

## 0.3.0 (2026-12-01)

Major Effect-v4 parity and **Native + Wasm first-class (`native + wasm + js`)** expansion scaling `opraying/concurrent` from 9 packages (`831` `pub fn`s) to **12 packages (`1,463` documented `.mbti` `pub fn`s, `152` public types, zero FFI, zero `%identity`, zero external deps)**:

- **Tri-Target Native + Wasm + JS Verification**: Enabled `supported_targets = "native+wasm+js"` (`preferred_target = "native"`) across all 12 packages, examples, stress tests, `scripts/concurrent-build.sh`, `scripts/pack-sdk.sh`, and `scripts/test-sdk-consumer.sh` (`158/158` tests passing in debug and `--release` on `native`, `wasm`, and `js`).
- **3 New Packages**:
  - **`Data` (81 `pub fn`, pure sync)**: `ByteSize` (`parse`/`format`), `Combiner`/`Reducer`, consistent 64-bit virtual-node `HashRing` (`get_n`), directed/undirected `Graph` (`bfs`/`dfs`/`topo_sort`/`dijkstra`), prefix `Trie` (`longest_prefix`/`keys_with_prefix`).
  - **`Config` (43 `pub fn`, pure sync)**: Secret-masking `Redacted[T]` (`Show` + `@debug.Debug` always `"<redacted>"`), `ConfigError`, `ConfigProvider` (`from_map`/`from_entries`/`from_json`/`constant_case`/`kebab_case`/`within`/`or_else`), and multi-error-accumulating `Config[A]` (`string`/`int`/`int64`/`double`/`bool`/`duration`/`byte_size`/`redacted`/`literal`/`array_of`/`map_of`/`zip`..`zip4`).
  - **`Persistence` (36 `pub fn`)**: Pluggable `KeyValueStore` (`memory`/`custom`/`prefix_view`), L1+L2 `PersistedCache[K, V, E]` with `stale_while_revalidate` singleflight background refresh, and crash-recoverable `PersistedQueue[A]` (`offer`/`take_receipt`/`ack`/`nack`/`requeue_unacked`/dead-letter).
- **Effect-Aligned Direct-Style Upgrades Across All 9 Existing Packages**:
  - **`Concurrent` (238 `pub fn`)**: `Duration::{from_nanos, parse, format}`, standard structured errors (`TimeoutError`, `ExceededCapacityError`, `IllegalArgumentError`, `NoSuchElementError`), full `Outcome`/`Exit` combinator parity, `Random` (`uuid_v4`/`shuffle`/`choice`), `Console`/`TestConsole`, `ErrorReporter`, and `#alias(make)` constructors.
  - **`Stm` (146 `pub fn`)**: `TxRef` receiver methods (`get`/`set`/`update`/`modify`), typed `TxOutcome[A, E]` (`run_tx_typed`/`or_else_typed`), `TxQueue::{end, is_done, clear, take_n, poll}`, `TxSemaphore::{try_acquire, capacity}`, `TxReentrantLock::{with_read_lock, with_write_lock}`, `TxPubSub::shutdown`.
  - **`Observe` (120 `pub fn`)**: Multi-dimensional canonical metric labels (`*_with_labels`, `tagged`) across all metric types (note: `MetricSnapshot` variants now carry `labels~`), new sliding-window quantile **`Summary`** metric (P50/P90/P95/P99 + Prometheus `summary` exposition), `SpanKind`/`SpanLink`, W3C `traceparent` parse/format, OTLP JSON export, `Logger::logfmt`, and `Logger::dynamic_min_level`.
  - **`Async` (219 `pub fn`)**: Concurrency-safe immutable **`Env`**, unboxed **`Task[A, E]`** + `|>` pipeline helpers, first-class **`Fiber[A, E]`** (`fork_in`/`interrupt`/`interrupt_all`), heterogeneous `all2`..`all4`/`race`/`filter_concurrent`/`find_first_concurrent`/`replicate`/`forever`/`iterate`, `[D : ToDuration]` `sleep`/`timeout*`, canonical aliases (`Semaphore`, `RcRef`, `RcMap`), `MultiSemaphore::{with_permit, take_scoped}`, `Deferred::complete_with`, `AsyncRcMap` LRU `capacity` & `touch`, `atomically_typed`, and `atomically_timeout`.
  - **`Schedule` (94 `pub fn`)**: Canonical `Schedule` alias, `[D : ToDuration]` required duration parameters, `during`/`delays`/`max`/`min`/`concat_result`/`as_`/`concat`, `AsyncSchedule` async hooks, timezone-aware `Cron` (`format`/`next_ms`/`prev_ms`/`sequence`), `|>` `retry_task`/`repeat_task`, and `atomically_scheduled`.
  - **`Layer` (70 `pub fn`)**: `Context::{require, pick, omit, merge_all}`, `Layer::{unwrap, tap, tap_error, retry, memoize, launch}`, plus new **`LayerMap[K, E]`**, **`LayerRef[S, E]`**, and **`ManagedRuntime[E]`**.
  - **`State` (162 `pub fn`)**: Canonical `Pool`/`PubSub` aliases, `Queue::{clear, take_n, is_done, await_completion}`, `SubscriptionRef` extras, `AsyncPool` `target_utilization`, `Cache::make_with` positive/negative dynamic TTL + `get_option`/`keys`/`values`/`entries`, plus new **`ScopedCache[K, V, E]`** (per-entry `AsyncScope` cleanup on eviction/expiry) and **`Resource[A, E]`** (`manual` & `auto_refresh`).
  - **`Resilience` (63 `pub fn`)**: `CircuitBreaker::make` (`[D : ToDuration]`, `ignore_error`, `protect_task`), `RateLimitPolicy::sliding_window`, `RequestEntry` + `RequestResolver::{from_entries, grouped, around, with_cache, as_cache, set_delay, race}`, and `ExecutionPlan` (`PlanEvent`, `PlanStep::{from_schedule, with_layer}`, `merge`, `to_task`).
  - **`Stream` (191 `pub fn`)**: New **`Take[A, E]`** and bidirectional scoped **`Channel`**, cross-package bridges (`from_queue`/`to_queue`/`from_backpressure_pubsub`/`to_pubsub`/`from_subscription_ref`/`from_schedule`/`from_task`/`with_span`), `flat_map_concurrent`, `broadcast`/`distributed_with`/`partition`/`group_by_key`/`group_adjacent_by`, `buffer`/`rechunk`/`zip_latest`/`zip_with_previous_and_next`/`timeout*`/`interrupt_when`/`retry`/`transduce`/`aggregate_within`, and 30+ `Sink` combinators.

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


