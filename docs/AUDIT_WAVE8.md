# Wave 8 parity audit: oracle suites for Layer/Context, Stm, State and Persistence; ExecutionPlan, Duration, Cookies and Rpc SchemaBinary alignment

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. The wire-compatibility policy applies: an encoding or wire-format difference is a bug, and only differences forced by the language stay allowlisted, each with its reason.

**Status words used below:**
- **fixed:** it was a real divergence and we changed it.
- **allowlisted:** a deliberate difference; the reason is in `scripts/oracle/allowlist.json`.
- **noted:** a difference outside the oracle that is documented and deliberately kept.
- **open:** a known gap, not done in this pass.

## New and extended suites

| Suite | Package | Cases | Covers | Found |
|---|---|---|---|---|
| layer (new) | Layer | 30 | Layer graphs: leaves with acquire/release logs, `merge`, `mergeAll`, `provide`, `provideMerge`, `fresh`, shared (memoized) layers and failing leaves. Records the build/release order and the resulting services. Also `Context` `add`/`merge`/`mergeAll`/`pick`/`omit`/`get`. | Nothing; all cases matched as written. |
| stm (new) | Stm | 68 | Scripts of transactions, each committed or aborted (rolled back), over `TxRef`, `TxQueue` (bounded/dropping/sliding/unbounded), `TxHashMap`, `TxHashSet` (incl. union/intersection/difference/isSubset), `TxChunk`, `TxPriorityQueue`, `TxSemaphore` and `TxDeferred`, plus 40 sampled scripts | fixed: `TxQueue::offer_all` now returns the rejected items. `TxHashMap::modify` now updates a present key and returns the previous value; the old Option form is `modify_at`. |
| state (new) | State | 73 | `Ref`, `SynchronizedRef` and `SubscriptionRef` running every update/modify operation, with what subscribers that joined at given points receive. `Cache` and `ScopedCache` on a TestClock: hits, misses, failure caching, capacity/LRU, TTL (fixed, zero, per exit), `set`, `invalidate`, `invalidateWhen`, `invalidateAll`, `refresh`, `size`/`keys`/`values`/`entries`, the scoped acquire/release log, and 24 sampled scripts | fixed: `Cache::new` / `ScopedCache::make` did not cache failures. A zero TTL still cached. `refresh` of a failing key was not stored. `get_option` swallowed cached failures. `invalidate_when` had the wrong shape. `size` pruned expired entries. `ScopedCache` evicted after the lookup instead of before it, and released LRU entries last on close. `SynchronizedRef::modify_some` had a different signature. |
| persistence (new) | Persistence | 21 | `KeyValueStore` memory and prefixed views: get/set/bytes/remove/has/size/isEmpty/keys/clear/clearPrefix/modify, with a raw dump of the store. The bytes a `Persistence` store writes through `layerKvs`: key namespace and escaping, `[exit, expires]` envelope, exit encoding of success/fail/die, TTL expiry and removal, overwrite, `clear`, reading hand-written entries. `PersistedCache.make`: lookups, in-memory TTL, persisted TTL, invalidation, capacity, stored bytes. | fixed: the stored envelope was `"<expires>\|<payload>"` and the store id was not escaped. The `Cause` JSON was a nested Sequential tree instead of Effect's flat reason array. Memory `get` of a value written as bytes decoded it instead of giving Base64. New `PersistedCache::from_persistence` produces Effect's bytes. |
| stream (+22) | Stream | 1030 | New `executionPlan` op: `Stream.withExecutionPlan` over provider steps (attempts, schedules, `while` gates, layer failures, defects, `preventFallbackOnPartialStream`), with the per-attempt layer acquire/release log, emitted values, events and the final result | fixed: the stream loop used the old step-selection rules. The layer was built once per step and the stream did not rerun with the attempt's context. The first error was reported instead of the last. Partial-stream prevention stopped retries as well as fallback. |
| resilience (+3) | Resilience | 302 | `ep/layer-per-attempt*`: a counted layer per step, with retries, schedules and defects | fixed: the layer is now rebuilt and released for every attempt. |
| duration (+make op) | Concurrent | 2413 | Constructors `nanos`…`weeks` over positive, negative and boundary values | fixed: negative values were clamped to zero. Allowlisted (existing `int64-range` tag): values beyond Int64 nanoseconds saturate, while Effect switches to bigint. |
| http (+5) | Http | 163 | `cookies.setSequence`: sequences of `setCookie` with names, domains (with/without a leading dot, case) and paths, plus `get`, `toCookieHeader` and `remove` | fixed: `set_cookie` replaced by name only and kept the old position. Effect replaces by (name, domain, path) and appends. `get` returned the first match instead of the last. |

## Rpc SchemaBinary and WebSocket

| Suite | Package | Cases | Covers | Found |
|---|---|---|---|---|
| schema_binary (new) | Encoding | 530 | `SchemaBinary` default and fingerprint modes: every number form, strings, structs, row runs, number runs, tuples, unions, records, exits, the dictionary, decoding Effect's bytes, schema evolution, malformed input, the streaming parser with `maxFrameSize` | fixed: the format was our own. It is now a port of Effect's layout compiler and wire format, byte for byte. |
| rpc (+60) | Rpc | 870 | schemaBinary envelopes of every message kind, batches, decoding Effect's bytes whole, byte by byte and split, framing limits, and in-memory server/client sessions comparing payload, chunk and exit holes | fixed: the "OPEN GAP" `tag:schema-binary-envelope` entry is removed, and no allowlist entry remains for encodings. |

Interop (`scripts/interop/run.sh`): schemaBinary works over HTTP and WebSocket in both directions: our client against Effect's server, and Effect's client against our server. New `RpcServer::layer_protocol_websocket` / `to_http_effect_websocket` are covered by native loopback tests on port 0. The Effect-client direction runs through `make_protocol_websocket`, which is built on them.

Known limits:
- Client streams are not part of Effect's binary envelope, so they fail to encode over schemaBinary.
- Our `Schema::int()` maps to Effect's `Schema.Int` layout, not `Schema.Number`. The two give the same bytes for a single value but different bytes inside arrays, so peers must declare matching schemas.
- A payload decode failure is reported with our message text, not Effect's SchemaIssue formatting.
- Hole layouts are cached per procedure tag.

## Live Postgres: COPY flake check

The SqlPg live suite ran against a throwaway `postgres:17` container (unique name, random host port, removed afterwards). It ran one warm-up and then 5 rounds of 4 concurrent `moon test -p opraying/concurrent/SqlPg --target native` processes, each with its own target dir. Every run passed (67/67), and the wave-6 COPY fix held. No flake reproduced, so the SqlPg code is unchanged.

## Noted differences (kept, documented)

- **Stm:** Effect's `TxSemaphore.tryAcquireN(0)` dies with "Number of permits must be positive", while ours returns `true`. The case was left out of the suite.
- **State** (resolved in wave 9)**:** `ScopedCache::get_option` is synchronous and returns `Success(None)` for a lookup still in flight; Effect's `getOption` waits for it. `Cache::get_option` does wait. `Cache::get_success` awaits an in-flight lookup, while Effect's `getSuccess` polls it (`None` while running).
- **Persistence:**
  - Our `Defect` is a struct, so a defect with a location is written as `{"message","location"}`; one without a location is written as Effect's plain string.
  - Interrupts are written with `"fiberId": null`, as there are no fiber ids, so the cancel reason does not survive a round trip.
  - A `Cleanup` failure, which Effect has no reason for, is written as a `Die` with a `{"name":"CleanupFailure",...}` defect.
  - `PersistedCache::make` keeps its stale-while-revalidate design and its own L2 format. Use `from_persistence` for Effect-compatible storage. (Resolved in wave 9: `make` is Effect's design and `from_persistence` its alias.)
- **Persistence:** test helpers that wrap `KeyValueStore::memory()` with `KeyValueStore::custom` now write text through `set`. Like Effect's `layerMemory`, the memory store returns a value written as bytes from `get` as Base64.

## Not covered

- **Stm:** blocking operations (`take` on an empty queue, `acquire` without permits, `TxDeferred.await`) and `TxReentrantLock` / `TxPubSub` / `TxSubscriptionRef`. The suite runs only non-blocking operations, so every case is deterministic.
- **State:** concurrency inside `Cache` (singleflight across fibers, cancellation of a leader) is covered by unit tests, not by the oracle.