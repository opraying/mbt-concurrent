# Wave 10 parity audit (phase 1): Schema / codec error wording and SchemaBinary NaN bits

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`. The wire-compatibility policy applies: an encoding or wire-format difference is a bug, and only differences forced by the language stay allowlisted, each with its reason.

**Status words used below:**
- **fixed:** it was a real divergence and we changed it.
- **allowlisted:** a deliberate difference; the reason is in `scripts/oracle/allowlist.json`.
- **noted:** a difference outside the oracle that is documented and deliberately kept.
- **open:** a known gap, not done in this pass.
- **verified:** checked on current main / this branch; the earlier hypothesis does not hold (already matched or intentionally allowlisted).

## Phase 1 — Schema / codec wording and binary NaN

| Area | Package | Cases | Covers | Found |
|---|---|---|---|---|
| schema (wording) | Schema | 7105 (unchanged suite) | Decode messages (`first` / `all`), re-encode of successes, JSON Schema documents | **verified:** a number field given a non-finite or ordinary string already reports Effect's type-level text `Expected number, got …` (and NullOr reports `Expected number \| null`). The earlier report that we said `Expected "Infinity" \| "-Infinity" \| "NaN"` described Effect's *JSON codec* messages (`toCodecJson`), which the oracle deliberately does not record; decode cases use `decodeUnknown`. **fixed:** `Schema::number()` now sets `node.expected = "number"` so `describe` / union / NullOr *expected* strings no longer expand to `number \| "Infinity" \| "-Infinity" \| "NaN"`. Allowlisted (`tag:non-finite-string`): we still *accept* the JSON codec's `"Infinity"` / `"-Infinity"` / `"NaN"` strings where Effect's type-level decode rejects them. |
| schema_binary (NaN bits) | Encoding | 530 | Default and fingerprint frames for every layout, including non-finite numbers | **fixed:** writing `NaN` now uses Effect/JS's canonical quiet NaN `0x7ff8_0000_0000_0000` (`…f87f` on the wire). MoonBit's `0.0/0.0` and `@double.not_a_number` are the sign-bit NaN `0xfff8_…` (`…f8ff`), which had failed six oracle cases. |
| schema_binary (malformed text) | Encoding | (errors collapsed to `{raised: true}`) | Truncated / wrong-tag payloads | **verified / noted:** Effect's SchemaBinary *Schema* issues say `Expected complete value` without `reportInput`, and `Expected complete value, got undefined` with `reportInput: true`. Our `EncodingError` message is `Expected complete value` (and `Expected bool`, …) — the no-`reportInput` form. The oracle only compares `{raised: true}`, so wording is not gated. Aligning the Schema-shaped `, got undefined` form is left **open** if a future suite compares SchemaIssue text. |

## API matrix

Unchanged by this phase (signature-only wording / wire bits). Re-run `node scripts/api-matrix.mjs` in a later wave if modules move.

## Noted differences (kept, documented)

- **Schema, JSON codec vs type-level:** Effect's `toCodecJson(Number)` rejects ordinary strings with `Expected "Infinity" \| "-Infinity" \| "NaN"` (and includes those alternatives in union codec messages). Our `Schema` is Json-encoded and accepts the non-finite strings (same wire form as Effect's codec) while keeping type-level *wording* for failures. `tag:non-finite-string` remains.
- **SchemaBinary, EncodingError vs SchemaIssue:** decode failures raise `EncodingError` with `Expected …`; Effect's `SchemaBinary.toCodec` surfaces `SchemaError` / SchemaIssue, optionally with `, got undefined` when `reportInput` is on.

## Language-forced differences (unchanged from Wave 9)

- Effect's `TxSemaphore` deaths become uncatchable aborts here (`tag:die`).
- A handler cannot die with a bare string, so it is always encoded as an Error (`serveJson/greet/dieString`).

## Not covered (open) — deferred to parallel Wave 10 slices

- New oracle suites: `Testing`, full `Async`.
- ~~`Crypto`, `Jose`, `Protobuf`, `Otlp` oracle suites~~ — done in Phase 2 below.
- **State:** cancellation of a singleflight leader and `refresh` racing a `get` (unit-tested only).
- **Http:** `Url` setters and `Etag::from_bytes`.
- **Platform:** real FileSystem / Terminal; Windows paths.
- **Mcp:** no Effect 4.2.0 counterpart. **SqlPg:** live Postgres tests.

## Phase 2 — Crypto / Jose / Protobuf / Otlp oracle suites (Effect Wire)

| Suite | Package | Cases | Covers | Found |
|---|---|---|---|---|
| crypto | Crypto | 415 | `Digest.digest`/`digestHex`, `Password.decode`/`encode` PHC, `Mac.sign`/`key` | **verified:** digests, PHC encode/decode, and HMAC tags match Effect 4.2.0. Bcrypt PHC strings are accepted by MoonBit but rejected by Effect `Password.decode` — excluded from the suite (not allowlisted). |
| jose | Jose | 99 | JWK thumbprint/URI, JWS HMAC sign/verify, JWT HMAC sign | **verified:** thumbprints and compact JWS/JWT match Effect 4.2.0. |
| protobuf | Protobuf | 221 | `ProtobufWriter`/`ProtobufReader` scalars, nested/packed/random messages, malformed tags | **fixed:** `ProtobufWriter::float`/`double` now write Effect/JS canonical quiet NaNs (`0x7fc0_0000` / `0x7ff8_0000_0000_0000`). |
| otlp | Otlp | 11 | traces/metrics/logs protobuf export bodies beyond the existing unit/parity checks | **fixed:** Otlp `PbWriter::write_double` uses the same canonical quiet NaN. Extended coverage for attributes, spans, histograms, summaries, and log bodies. |

Allowlist: no new language-forced entries for these suites (`crypto`/`jose`/`protobuf`/`otlp` keys are empty).

