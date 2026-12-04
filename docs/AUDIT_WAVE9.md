# Wave 9 parity audit: Stm blocking, cache in-flight lookups, Persistence storage, Rpc wire text (9a); Net, Platform, State concurrency, Persistable and Http Etag/Template (9b)

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. The wire-compatibility policy applies: an encoding or wire-format difference is a bug, and only differences forced by the language stay allowlisted, each with its reason.

**Status words used below:**
- **fixed:** it was a real divergence and we changed it.
- **allowlisted:** a deliberate difference; the reason is in `scripts/oracle/allowlist.json`.
- **noted:** a difference outside the oracle that is documented and deliberately kept.
- **open:** a known gap, not done in this pass.

## Wave 9a

| Suite | Package | Cases | Covers | Found |
|---|---|---|---|---|
| stm (+50) | Stm | 118 | Blocking transactions (retry and wake order, rollback, abort after wake) for `TxQueue`, `TxSemaphore`, `TxDeferred`, `TxRef`, `TxReentrantLock`, `TxPubSub` and `TxSubscriptionRef` | fixed: `TxQueue` lifecycle (`Open` / `Closing` / `Done`) and blocking takes, `TxSemaphore` argument checks, `TxReentrantLock` counts, upgrade and keying, `TxPubSub` shutdown, `TxSubscriptionRef::update`. allowlisted (`tag:die`): Effect's dies are MoonBit aborts, covered by panic tests. |
| state | State | 73 | (unchanged in 9a) | fixed: `ScopedCache::get_option` waits for an in-flight lookup; `Cache::get_success` polls. |
| persistence | Persistence | 21 | `PersistedCache.make` storage | fixed: `PersistedCache::make` is Effect's design (in-memory `Cache` over a `ResultPersistence` store, `[encodedExit, expiresAt]` entries). |
| rpc (+16) | Rpc | 886 | `serveJson/*`: Effect's `RpcServer.make` in memory over json, comparing every server message | fixed: payload decode text, response encode defect, fatal handler defects, client streams over schemaBinary. |

## Wave 9b

| Suite | Package | Cases | Covers | Found |
|---|---|---|---|---|
| net (new) | Net | 346 | IPv4/IPv6 parsing and formatting (zones, embedded IPv4, compression), MAC addresses, `InetAddress` (bracket, scope and port order), host names and `HostPort`, name servers, `IpNetwork` prefixes, WHATWG URL serialisation, DNS record constructors and `record_types`, error messages of `DnsError` / `NetAddressError` / `SocketError` / `SocketServerError` | fixed: every parser now follows Effect's order of checks and its messages (`"expected exactly four decimal octets"`, `"leading zeroes are not allowed"`, `"invalid IPv6 scope identifier"`, `"port must be an unpadded decimal integer"`, ...). `InetAddress::parse` is a port of `inetAddressFromString`. Host validation rejects any character outside `[A-Za-z0-9_.-]` first. `NameServer::from_string` follows Effect's `[host]:53` rule. URLs use WHATWG host serialisation (bracketed compressed IPv6, no dotted IPv4 tail). New NAPTR and TLSA records; SOA `admin` is a `String`. allowlisted: `tag:int-args`, `tag:uint32-serial` (types make the input unrepresentable), `tag:open-kind` (see below). |
| platform (new) | Platform | 759 | POSIX `Path` (Node semantics, `format`, `fromFileUrl`), `PlatformError` messages, `CommandLine` `quote` / `join` / `display` / `template` for every format, `ChildProcess` builders, file-descriptor names, `UserDirectories` on linux/darwin/win32/freebsd with many env sets, `Terminal` scripts (keys, readLine, readAll), the noop `FileSystem`, and the key-value store over a file system (files written) | fixed: `CommandLine` quoting is a port of Effect's (reserved words, Windows rules, PowerShell `--%`), `display` no longer raises and prints `<redacted>` unquoted, template errors name the part. `Path::format` follows Node; `from_file_url` messages and dot segments. `UserDirectories::from_platform` falls back to Linux. Noop `FileSystem` dies or fails like Effect's `makeNoop`. The file KV store escapes keys with the `encodeURIComponent` set and names its internal files `#kv-*`. Nothing allowlisted. |
| state (+14) | State | 87 | `cacheConc/*` and `scopedCacheConc/*`: gated lookups forked in background fibers. In-flight dedup (success and failure), invalidation and `invalidateAll` during a running lookup, TTL counted from completion on a TestClock, distinct keys, a waiter arriving after the lookup started | fixed: `size` / `has` / `keys` count a key whose lookup is still running (Effect stores the pending entry). A `ScopedCache` lookup invalidated while it runs now answers its callers with the value (the cache forgets it and releases its scope at once); it used to interrupt them. |
| http (+39) | Http | 202 | `etag`: the file-info generators (strong and weak, absent/negative/large mtimes, large sizes) and `Etag.toString`. `template.make` / `template.stream`: text, optional, async and failing parts, streams, chunking of static text | Nothing; all cases matched as written. |
| persistence | Persistence | 21 | (unit tests) | fixed: `Persistable::make` with string codecs stores Effect's `exitSchema` format (`{"_tag":"Success","value":"..."}`, `{"_tag":"Failure","cause":[...]}`); the custom `{"tag":"success"}` format is gone. |

## API matrix

`node scripts/api-matrix.mjs`: 282 mapped modules, same 3395, alias 165, n/a 408, **missing 0**, no module without a counterpart. Wave 9b changed signatures only: `Cache::size` / `keys` and `ScopedCache::size` / `keys` now require `K : Eq + Hash`, and `CommandLine::display` no longer raises.

## Noted differences (kept, documented)

- **Net, API extras:** `SystemErrorKind::Unsupported` and `DnsErrorReason::FormatError` have no Effect counterpart; they cover platform gaps (an operation a target cannot do) and malformed DNS replies from our own resolver.
- **Net, `tag:open-kind`:** `SocketError::OpenError` carries no Unknown/Timeout kind; a timeout is an `OpenError` with a detail. Its message is therefore always Effect's Unknown text (`"An error occurred during Open"`). `SocketError` has no encoding, so no wire output differs.
- **Persistence:** defects with a location, interrupt reasons and cleanup failures are encoded as described in the wave 8 audit.

## Not covered (open)

- Packages without an oracle suite: `Async` (covered through Stream/State/Resilience suites and unit tests), `Crypto`, `Jose`, `Protobuf`, `Otlp`, `Mcp` (no Effect 4.2.0 counterpart to record from), `SqlPg` (live tests against a throwaway Postgres), `Testing`.
- **Platform:** the real (non-memory) `FileSystem` and `Terminal` are covered by live tests, not by the oracle; Windows paths (`path.win32`) are not ported.

## Wave 10 (State / Http oracle holes) — local branch `effect-runtime/wave10-state-http`

| Suite | Package | Cases | Covers | Found |
|---|---|---|---|---|
| state (+9) | State | 96 | `cacheConc` leader-cancel / all-cancel; Cache-only refresh/get races (`refresh-get-existing`, `refresh-get-missing`, `get-then-refresh`, `invalidate-during-refresh`, `invalidate-all-during-refresh`) | fixed: `Cache::refresh` of a missing key is `get` (so a concurrent `get` joins); refresh of an existing key always writes back on success even after `invalidate` / `invalidate_all` (Effect keeps the start-of-refresh `existing` flag). |
| http (+204) | Http | 406 | `url.setter` (`setHost`/`setPort`/…, `setUrlParams`, `modifyUrlParams`, `mutate`); `etag.fromFileWeb`; ours-only `etag.fromBytes` (FNV-1a content tag) | fixed: `Url::set_host` / `set_port` no longer raise on invalid values (WHATWG no-op); `set_username` / `set_password` percent-encode like WHATWG. Added `Etag::from_file_web` / `EtagGenerator::from_file_web` matching Effect `fromFileWeb`. |
