# Wave 12 parity audit: Schema API surface and SchemaBinary wording

Schema / Encoding only. Recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by `oracle_*_test.mbt`. Wire-format or codec differences are bugs; only language-forced differences stay allowlisted.

This document does not replace `docs/AUDIT_WAVE11.md`. Wire / Runtime findings from Wave 11 stay there.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10 / 11.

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
