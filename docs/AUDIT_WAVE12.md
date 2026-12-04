# Wave 12 parity audit: Crypto named constructors

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. Wire-format or codec differences are bugs; only language-forced differences stay allowlisted.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10 / 11.

This file covers the Wire / Crypto slice only. Schema and Runtime Wave 12 work, if any, should be merged into this audit rather than overwritten.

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

## Not covered (open)

- `Signature.mlDsa*` remains unimplemented.
- Host WebCrypto APIs (`fromCryptoKey`, `isKey`, `layerWebCryptoWith`, `family`, `*FromCryptoKey`) stay n/a.
- Jose algorithms beyond Effect 4.2.0's public `Jwe` (`dir` / `A256GCM`) still have no Effect surface to record against (Wave 11).
