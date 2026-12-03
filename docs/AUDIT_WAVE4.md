# Wave 4 parity audit: Config, Stream/Sink, Schema, Data, Encoding

Compared against Effect 4.1.7 (`scripts/oracle`); the oracle fixtures were re-recorded from Effect 4.2.0 in wave 5 with no case differences (the Ini section-collision cases added then match too). Status: **fixed** (it was a real divergence and we changed it), **ok** (it matches, and an oracle or test now covers it), **allowlisted** (a deliberate difference, with the reason in `scripts/oracle/allowlist.json`), **open** (a known gap, not done in this pass).

| Package | Item | Status |
|---|---|---|
| Config | Oracle suite `config` (948 cases, fromUnknown + fromEnv) | ok |
| Config | `or_else` recovers every error, not only missing | fixed |
| Config | `port` range 1..65535 (0 rejected) | fixed |
| Config | Scalar read on an object/array node is missing, not invalid | fixed |
| Config | Array: the leaf value wins over indexed children; missing elements are invalid | fixed |
| Config | Record: missing or structured entries are invalid | fixed |
| Config | `int` accepts `1e3` / `10.0` (safe integral) | fixed |
| Config | `double` accepts Infinity / -Infinity / NaN | fixed |
| Config | `duration` `-Infinity` | fixed |
| Config | Trimming, case-insensitive booleans, bare-number durations and byte sizes, Int32, list item trim, strict record entries | allowlisted |
| Stream | `Sink.fold(s, cont, f)` semantics (no initial check, rest of chunk is leftover) | fixed (breaking) |
| Stream | `Sink.foldUntil(s, max, f)` is count based | fixed (breaking) |
| Stream | `Sink.takeWhile` consumes the boundary element (new fn; `collect_all_while` keeps it) | fixed (breaking) |
| Stream | `takeWhileFilter` / `takeWhileEffect` / `takeWhileFilterEffect` consume the boundary | fixed |
| Stream | `Stream.transduce`: final result at end, partial result before a typed failure, whole chunks | fixed |
| Stream | `transduce` with a sink that consumes nothing: we end the stream, Effect loops forever | allowlisted (by design) |
| Stream | Sink oracle (take, head, last, count, sum, collect, fold, foldUntil, reduceWhile, takeWhile*, takeUntil, every, some, find, drain) | ok |
| Stream | `filterMap` oracle | ok |
| Stream | Property test: transduce(take n) re-flattens to the input | ok |
| Schema | `isInt` is `Number.isSafeInteger` | fixed |
| Schema | `isInt32` / `isUint32` are filter groups (two messages) | fixed |
| Schema | First error mode stops inside a check group | fixed |
| Schema | `fromJsonString` parse-error message | fixed |
| Schema | `isUUID` JSON Schema `pattern`; versioned format exported as `uuid` | fixed |
| Schema | New oracle schemas: lessOrEqual, greaterOrEqual, uppercased, capitalized, endsWith, including, lengthBetween, arrayMinLength, uuid, int32, uint32, fromJsonString, tuple3, nullable array/record | ok |
| Schema | int32 / uint32 JSON Schema shape (we skip the `allOf` with the safe bounds) | allowlisted (equivalent) |
| Schema | `fromJsonString` JSON Schema `contentMediaType` / `contentSchema` | open |
| Data | Chunk: filter, filterMapWhile, partition, flatMap, reduceRight, findFirst/Last, tail, zipWith, sortWith, differenceWith, prependAll, appendAll, join | ok |
| Data | `Chunk.makeBy(0)` (Effect needs n >= 1) | allowlisted |
| Encoding | Base64/Base64Url/Hex/CSV/NDJSON/SSE/Json5/Jsonc oracle (357 cases) | ok (unchanged) |
| Encoding | Streaming CSV/NDJSON decoders under 1/2/3/7 char chunking vs the oracle | ok (new test) |
