# Wave 11 parity audit: SchemaBinary wording, ScopedCache.refresh, thicker Otlp / Crypto / Jose

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. Wire-format or codec differences are bugs; only language-forced differences stay allowlisted.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10.

## SchemaBinary / Encoding — malformed decode wording

| Area | Package | Cases | Covers | Found |
|---|---|---|---|---|
| schema_binary (malformed text) | Encoding | 530 (decode errors now assert messages) | Truncated / wrong-tag / envelope / count-bomb payloads | **fixed:** decode failures use Effect's `reportInput: true` SchemaIssue form `Expected <expected>, got <input>`. Truncated and wrong-kind reads report `got undefined`; envelope mismatches report the offending byte (`got 33` / `got 32`); array allocation bombs report the count (`got 4294967295`). Oracle `decode/*` cases compare `{error: message}` instead of `{raised: true}`. Encode-side codec/cross failures and parser step failures stay `{raised: true}`. Array counts are read as Effect's safe-integer uvarint (not Int32) so the allocation-limit check runs before an Int32 overflow. |

Allowlist: no new entries.

## State — ScopedCache.refresh

Merged locally onto main after the SchemaBinary wording commit (`9d724af`), as `2af9bb6`, before this Wire squash. Oracle suite: State 96→101.

| Area | Package | Cases | Covers | Found |
|---|---|---|---|---|
| scopedCacheConc (+5) | State | 101 | `ScopedCache.refresh` racing `get` / `invalidate`, plus a get-completion rule | **fixed:** a missing key joins `get` / singleflight; an existing key keeps an independent lookup and, on non-interrupted completion, always writes back (including when `invalidate` or `invalidate_all` ran during the refresh). `get` completion no longer overwrites a slot already filled by a concurrent refresh or `set`. Only a closed cache skips the write-back. |

Allowlist: no new entries.

## Otlp export bodies

| Suite | Before | After | Covers |
|---|---|---|---|
| otlp | 11 | 87 | Attribute / AnyValue matrix (string/bool/int/double/bytes/array/kvlist, non-finite doubles, i64 edges); span kind 0–5; status codes; rich events/links; hex-id edges; sum/gauge/histogram/summary variants; log body variants; severity/flags |

`bytesValue` is stored as base64 in fixture inputs (MoonBit JSON form) and converted to `Uint8Array` before Effect encoding. Effect 4.2.0's `otlpProtobuf` writer does not encode `ExponentialHistogram` (commented in the proto oneof, no writer branch), so it is not recorded.

## Crypto AEAD / asymmetric

| Op | Outcome |
|---|---|
| `aead.encrypt` / `aead.decrypt` / `aead.key` | **Recorded.** Effect takes an explicit nonce; fixed key+nonce+aad is deterministic. |
| `signature.ed25519.sign` / `verify` / `key` | **Recorded.** Ed25519 signing is deterministic with a fixed seed (RFC 8032). |
| `keyagreement.x25519.derive` | **Recorded.** Shared secret is a pure function of the two fixed keys. |
| ECDSA / RSA-PSS / RSASSA-PKCS1-v1_5 signatures | **Not recorded.** Effect's `Signature` docs: these signatures (and ECDSA/RSA key generation) draw WebCrypto's own CSPRNG and cannot be seeded. Round-trip `verify(sign(data))` unit tests remain outside this oracle. |
| ML-DSA signatures | **Not recorded.** Same WebCrypto CSPRNG constraint for signing; also runtime-dependent availability. |
| ECDH P-256/384/521 key generation | **Not recorded.** Key generation uses WebCrypto CSPRNG; no seeded raw private-key constructor path used here for NIST curves. |
| bcrypt PHC | **Still excluded** from the suite (MoonBit accepts some strings Effect `Password.decode` rejects). Not allowlisted. |

## Jose JWE

| Op | Outcome |
|---|---|
| `jwe.encrypt` / `jwe.decrypt` (`dir` / `A256GCM`) | **Recorded.** Effect 4.2.0's `jose/Jwe` only exposes `dir`+`A256GCM`. Encrypt draws a 12-byte IV from `SecureRandom`; the suite pins that stream with `SecureRandom.make` (bytes `(seq+i)&255`). MoonBit replay uses the same counter fill. |
| AES-KW / AES-GCM-KW / PBES2 / RSA-OAEP / ECDH-ES | **Not recorded against Effect 4.2.0.** Those algorithms exist in the MoonBit port and in separate npm-jose fixtures, but Effect 4.2.0's public `Jwe` module has no corresponding API surface to oracle against. |

## Wire bugs fixed

| Area | Fix |
|---|---|
| Otlp span/link/log/metric `flags` | Values above `Int32::max` (e.g. `0xffffffff`) were saturated via `pb_json_i32` → `to_int()`. Added `pb_json_u32` (full uint32 via `pb_json_u64`) for all flags fields. |
| Otlp `-0.0` double | Fixture JSON cannot preserve IEEE −0 through `canon` (it becomes `+0`). Suite stores `"-0"` and both Effect recording (`toEffect`) and MoonBit replay (`ootlp_revive`) revive it to −0. |

Allowlist: no new entries for `crypto` / `jose` / `otlp` (empty objects unchanged).

## Noted

- MoonBit still raises `EncodingError` (not `SchemaError` / `SchemaIssue`). The **message text** matches Effect's defaultFormatter with `reportInput: true`; the error type shape remains a documented difference from Wave 10.
- Streaming parser oracle steps still collapse failures to `{raised: true}` (parser `parseOptions` / spent-parser messages differ from one-shot decode).

## Not covered (open)

- Parser / dictionary feed errors are not yet compared as SchemaIssue text.
- Encode-side `Expected a boolean` (no `got`, Effect's encodeUnknownSync path without reportInput) stays `{raised: true}`.
- Crypto ECDSA / RSA-PSS / RSASSA-PKCS1-v1_5 / ML-DSA signatures, and ECDH P-256/384/521 key generation, cannot be recorded with a seeded oracle (WebCrypto CSPRNG). Not allowlisted.
- Jose algorithms beyond Effect 4.2.0's public `Jwe` (`dir` / `A256GCM`) have no Effect surface to record against.
- **Platform:** real FileSystem / Terminal; Windows paths.
- **Testing**, full **Async**.
- **Mcp:** no Effect 4.2.0 counterpart. **SqlPg:** live Postgres tests.
