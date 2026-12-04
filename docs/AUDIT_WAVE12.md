# Wave 12 parity audit: Schema API / SchemaBinary wording, Crypto named constructors, and Mcp API gaps

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. Wire-format or codec differences are bugs; only language-forced differences stay allowlisted.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10 / 11.

This document combines the Schema / Encoding slice, the Wire / Crypto slice, and the Runtime / Mcp slice. It does not replace `docs/AUDIT_WAVE11.md`.

## Schema API matrix (`isStringSymbol` fixed; 16 remaining n/a)

| Effect export | Outcome |
|---|---|
| `isStringSymbol` | **fixed:** implemented as `@Schema.is_string_symbol` (`^Symbol\(([\s\S]*)\)$`, expected `a string representing a symbol`), same pattern as `is_string_finite` / `is_string_big_int`. |
| `revealBottom` | **noted:** TypeScript-only widening to `Bottom`; identity at runtime. `naReasons` in `scripts/api-matrix.map.d/schema.json`. |
| `revealCodec` | **noted:** TypeScript inference helper; identity at runtime. |
| `isSchemaError` | **noted:** runtime type guard; `SchemaError` is a distinct static type (same pattern as `isIssue` / `isCryptoErrorReason`). |
| `toStandardSchemaV1` | **noted:** Standard Schema v1 host interop (`~standard.validate`). |
| `toStandardJSONSchemaV1` | **noted:** Standard JSON Schema V1 host interop. |
| `decodeUnknownPromise` / `decodePromise` / `encodeUnknownPromise` / `encodePromise` | **noted:** JavaScript `Promise` adapters. |
| `isSchema` | **noted:** runtime TypeId guard; `Schema` is a distinct static type (auto `is` + module name n/a). |
| `mutableKey` / `readonlyKey` | **noted:** TypeScript `readonly` property flag (`AST.isMutable`). JSON Schema, decode and encode are unchanged (verified against Effect 4.2.0). There is no separate `readonly` value export; the matrix name is `readonlyKey`. |
| `mutable` | **noted:** TypeScript mutable array/tuple modifier; JSON Schema of `Array` vs `mutable(Array)` is identical. |
| `instanceOf` | **noted:** JavaScript `instanceof` / constructor prototypes. |
| `makeClassTrusted` | **noted:** `@internal` JS class constructor bypass (`~payload` token); not a MoonBit class protocol. |
| `toRepresentation` | **noted:** wraps skipped `SchemaRepresentation` IR (out of scope for pure-sync Schema v1). |

Allowlist: no new entries.

## SchemaBinary / Encoding wording

Wave 11 already aligned one-shot malformed decode with Effect `reportInput: true` (`Expected <expected>, got <input>`). That path is unchanged.

| Area | Package | Covers | Found |
|---|---|---|---|
| encode (codec / named schema) | Encoding | SchemaError messages from `encodeUnknownSync` (no `reportInput`) | **fixed:** primitives already matched (`Expected a boolean`, `Expected an integer`, literals, never, 32/64-bit bounds). Structural failures now use `@Schema.Issue::format`: `Missing key` at `["a"]`, `[0]["name"]`, `[0]`, `[1]`; tuple overflow `Expected no excess property` at `[1]`; unions `Expected string \| number` and tagged `{ readonly "_tag": "A", ... } \| …`. Non-SchemaError throws stay `{raised: true}` (e.g. `mixed/conflict`: `Binary layout: union members are not uniquely identifiable`). The suite `toEffect` helper no longer TypeErrors when a tuple has no `rest`. |
| cross decode | Encoding | Schema evolution failures | **fixed:** recorded with `reportInput: true` so wording matches MoonBit decode (still `EncodingError`). One-shot `decode/*` cases are unchanged. |
| parser / dictionary feed | Encoding | Framing, `maxFrameSize`, leftover, spent parser, dictionary malformed feeds | **fixed:** parser recorded with `reportInput: true`. Framing errors include the Effect input form (`got 0`, `got 214`, `got Uint8Array([…])`, `got undefined` for spent). Values completed before a failure stay visible; the stashed body error is thrown on `end`. Dictionary success cases remain; malformed dictionary feeds are new `parser` cases with `dictionary: true`. |

Error **type** remains `EncodingError` (not Effect `SchemaError`). Message text matches. Not allowlisted.

Allowlist: no new entries.

## Crypto named constructors

Effect 4.2.0 exposes algorithm constants such as `Digest.sha256`, `Mac.hmacSha256`, `Aead.aes256Gcm`, `Cipher.aes128Ctr`, `Kdf.hkdfSha256` / `Kdf.pbkdf2`, and `KeyWrap.aes256Kw`. The port already had the same algorithms as enum variants; this wave adds the Effect-named constructors as thin aliases, following `SignatureAlgorithm::ed25519()` and `KdfAlgorithm::pbkdf2_sha256()`.

| Effect | MoonBit |
|---|---|
| `Digest.md5` / `sha1` / `sha256` / `sha384` / `sha512` | `DigestAlgorithm::md5` / `sha1` / `sha256` / `sha384` / `sha512` |
| `Mac.hmacSha1` / `hmacSha256` / `hmacSha384` / `hmacSha512` | `MacAlgorithm::hmac_sha1` / `hmac_sha256` / `hmac_sha384` / `hmac_sha512` |
| `Aead.aes128Gcm` / `aes256Gcm` / `chacha20Poly1305` / `xchacha20Poly1305` | `AeadAlgorithm::aes128_gcm` / `aes256_gcm` / `chacha20_poly1305` / `xchacha20_poly1305` |
| `Cipher.aes128Ctr` / `aes256Ctr` / `aes128Cbc` / `aes256Cbc` | `CipherAlgorithm::aes128_ctr` / `aes256_ctr` / `aes128_cbc` / `aes256_cbc` |
| `Kdf.hkdf` / `pbkdf2` | `KdfAlgorithm::hkdf` / `pbkdf2` |
| `Kdf.hkdfSha1` / `hkdfSha256` / `hkdfSha384` / `hkdfSha512` | `KdfAlgorithm::hkdf_sha1` / `hkdf_sha256` / `hkdf_sha384` / `hkdf_sha512` |
| `Kdf.pbkdf2Sha256` | already `KdfAlgorithm::pbkdf2_sha256` |
| `KeyWrap.aes128Kw` / `aes256Kw` | `KeyWrapAlgorithm::aes128_kw` / `aes256_kw` |

## Still n/a (with reasons in `scripts/api-matrix.map.d/crypto.json`)

| Effect | Reason |
|---|---|
| `fromCryptoKey` (Mac / Aead / Cipher / KeyWrap) | No host WebCrypto `CryptoKey`; keys are imported from raw bytes |
| `isKey` / `isPrivateKey` / `isPublicKey` | Static typing: each key type is distinct |
| `layerWebCryptoWith` (Mac / Aead) | Hook for a JS implementation; the pure-MoonBit `::make` covers every algorithm on every target |
| `family` / `privateKeyFromCryptoKey` / `publicKeyFromCryptoKey` | Host WebCrypto asymmetric-key plumbing |
| `Signature.mlDsa44` / `mlDsa65` / `mlDsa87` | ML-DSA (FIPS 204) is not implemented; not invented for the matrix |

## Oracle (suite `crypto`)

Wave 11 recorded digest / password / mac / aead / Ed25519 / X25519 (2200 cases). This wave brings the suite to 2606 cases and also records:

| Op | Outcome |
|---|---|
| `digest.alg` / `mac.alg` / `aead.alg` / `cipher.alg` / `kdf.alg` / `keywrap.alg` | **Recorded.** Named-constructor metadata (`name`, lengths, hash, mode, PBKDF2 iterations). `Kdf.pbkdf2Sha256` is compared as metadata only (600,000 iterations). |
| `cipher.encrypt` / `cipher.decrypt` / `cipher.key` | **Recorded.** Effect takes an explicit 16-byte IV, so AES-CTR and AES-CBC are deterministic with a fixed key+IV. Includes bad key / IV length and CBC non-block ciphertext. |
| `kdf.derive` | **Recorded.** HKDF-SHA-1/256/384/512 and PBKDF2 (10 iterations, via `Kdf.pbkdf2`) with fixed secret/salt/info. Argument errors (length 0, MD5 hash, info on PBKDF2, iterations 0) compare as `{raised: true}`. |
| `keywrap.wrap` / `keywrap.unwrap` / `keywrap.key` | **Recorded.** AES-KW (RFC 3394) wrapping AES-GCM and HMAC keys is deterministic. Tampered ciphertext and sub-16-byte payloads compare as `{raised: true}`. |
| RSA-OAEP wrap | **Not recorded.** OAEP padding draws WebCrypto CSPRNG. |
| ECDSA / RSA / ML-DSA signatures, ECDH P-256/384/521 keygen | **Still not recorded.** WebCrypto CSPRNG; same as Wave 11. |
| bcrypt PHC | **Still excluded** from the suite. Not allowlisted. |

Allowlist: no new entries for `crypto` (empty object unchanged).


## Mcp API gaps vs Effect 4.2.0 `ai/Mcp*`

The Effect 4.2.0 counterparts live under `ai/McpServer`, `ai/McpProtocol`, `ai/McpClient`, `ai/McpSchema`, and `ai/McpTest`. This wave fills the remaining in-scope server and protocol n/a items. Allowlist unchanged. No Testing oracle was added in this wave.

| Effect | Outcome |
|---|---|
| `McpServer.middleware` / `visibility` | **fixed:** request middleware and per-request visibility filters. |
| `McpServer.layerHttpRequestScoped` | **fixed:** request-scoped HTTP layer. Construction with a sessionful protocol raises `IllegalArgumentError`. |
| `McpServer.registerToolSource` / `toolSource` | **fixed:** dynamic tool sources. |
| `McpServer.registerSkill` / `skill` | **fixed:** SEP-2640 skills. |
| `McpServer.decodeNameHeader` | **fixed:** `x-mcp-header` name decoding. |
| `McpProtocol.v2024_11_05` … `v2026_07_28` | **fixed:** all version constants are `same`. `v2026_07_28` can be constructed and parsed, but is kept out of default `all()` / `latest()` (those still return the latest stateful revision, `2025-11-25`). |
| `McpClient.isMcpClient` / `toolkit` | **noted:** `isMcpClient` is a TypeScript runtime type guard; `toolkit` belongs to the LLM layer (`opraying/agent`). |
| `McpClientError.isMcpClientError` / `isMcpClientErrorReason` | **noted:** TypeScript runtime type guards; the MoonBit error types are matched statically. |
| `McpSchema.optional` / `optionalWithDefault` / `param` / `isParam` | **noted:** TypeScript Schema / URI-template helpers. Payloads are MoonBit records with `Option` fields and explicit `to_json` / `from_json`; template variables are `Map[String, String]`. |

Matrix after this slice (combined with Schema and Crypto): `ai/McpServer` 17 same / 0 n/a, `ai/McpProtocol` 5 same / 0 n/a, `ai/McpClient` 4 same / 2 n/a, `ai/McpClientError` 0 same / 2 n/a, `ai/McpSchema` 0 same / 4 n/a, `ai/McpTest` 1 same / 0 n/a.

## Not covered (open)

- SchemaBinary error type remains `EncodingError` (not Effect `SchemaError`). Message text matches. Not allowlisted.
- `Signature.mlDsa*` remains unimplemented.
- Host WebCrypto APIs (`fromCryptoKey`, `isKey`, `layerWebCryptoWith`, `family`, `*FromCryptoKey`) stay n/a.
- Jose algorithms beyond Effect 4.2.0's public `Jwe` (`dir` / `A256GCM`) still have no Effect surface to record against (Wave 11).
- Remaining Mcp n/a items above (`is*`, `toolkit`, Schema field/URI-template helpers) stay n/a with reasons.
- Testing / Async oracle suites were not started in this wave.
