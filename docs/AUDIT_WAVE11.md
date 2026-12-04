# Wave 11 parity audit: SchemaBinary / Encoding error wording

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. Wire-format or codec differences are bugs; only language-forced differences stay allowlisted.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10.

## SchemaBinary / Encoding — malformed decode wording

| Area | Package | Cases | Covers | Found |
|---|---|---|---|---|
| schema_binary (malformed text) | Encoding | 530 (decode errors now assert messages) | Truncated / wrong-tag / envelope / count-bomb payloads | **fixed:** decode failures use Effect's `reportInput: true` SchemaIssue form `Expected <expected>, got <input>`. Truncated and wrong-kind reads report `got undefined`; envelope mismatches report the offending byte (`got 33` / `got 32`); array allocation bombs report the count (`got 4294967295`). Oracle `decode/*` cases compare `{error: message}` instead of `{raised: true}`. Encode-side codec/cross failures and parser step failures stay `{raised: true}`. Array counts are read as Effect's safe-integer uvarint (not Int32) so the allocation-limit check runs before an Int32 overflow. |

Allowlist: no new entries.

## Noted

- MoonBit still raises `EncodingError` (not `SchemaError` / `SchemaIssue`). The **message text** matches Effect's defaultFormatter with `reportInput: true`; the error type shape remains a documented difference from Wave 10.
- Streaming parser oracle steps still collapse failures to `{raised: true}` (parser `parseOptions` / spent-parser messages differ from one-shot decode).

## Not covered (open)

- Parser / dictionary feed errors are not yet compared as SchemaIssue text.
- Encode-side `Expected a boolean` (no `got`, Effect's encodeUnknownSync path without reportInput) stays `{raised: true}`.
- Otlp / Crypto AEAD / Jose JWE / ScopedCache.refresh / Platform FS — other Wave 11 owners.
