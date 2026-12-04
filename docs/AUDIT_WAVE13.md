# Wave 13 parity audit: Redis client and Persistence Redis stores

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
