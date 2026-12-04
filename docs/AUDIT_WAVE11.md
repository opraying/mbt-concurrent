# Wave 11 parity audit (Wire): thicker Otlp / Crypto AEAD+asymmetric / Jose JWE

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. Wire-format differences are bugs; only language-forced gaps may be allowlisted.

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
