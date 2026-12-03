# Wave 7 parity audit: oracle suites for Cause, Observe, Resilience, Cli, HttpApi, Rpc and the PersistedQueue SQL store

Every case is recorded from Effect 4.2.0 (`scripts/oracle/suites/*.mjs`) and replayed by the package's `oracle_*_test.mbt`.

**Status words used below:**
- **fixed:** it was a real divergence and we changed it.
- **allowlisted:** a deliberate difference; the reason is in `scripts/oracle/allowlist.json`.
- **open:** a known gap, not done in this pass.

## Suites

| Suite | Package | Cases | Covers | Found |
|---|---|---|---|---|
| cause | Concurrent | 1631 | `Cause.pretty`, `prettyErrors`, `squash`, predicates (`hasFails`/`hasDies`/`hasInterrupts`/`isEmpty`…), `findError`/`findDefect`/`findInterrupt`/`findErrorOption`, `filterInterruptors`, `map`, `combine`, `Exit` construction and `asVoidAll` over generated causes (fail, die with and without a location, interrupt with and without a fiber, cleanup, nesting) | fixed: pretty text format (`Error: msg`, `at` lines, the InterruptError block only for interrupt-only causes, empty cause `""`), `prettyErrors` skipping interrupts, `squash` messages for interrupt-only and empty causes, `filterInterruptors` duplicates. Allowlisted: the interrupt label (we print the cancel reason, Effect prints the fiber id) and interrupts without a fiber id. |
| observe | Observe | 628 | Logger logfmt/simple/structured/json/pretty/default formats (date, fiber, log spans, annotations, cause); LogLevel order/labels/isEnabled/parse; counter/gauge/histogram/summary/frequency/timer state; boundaries; registry snapshot and dump; NativeSpan attributes/events/links/status/sampling | fixed: every log format diverged (now Effect's output); the summary used interpolated quantiles, a windowed count, and accepted future samples; boundaries were sorted with no +Inf; the timer used 20 buckets; dump printed Prometheus text. Allowlisted: the `All` level, the `NONE` label, lenient parse, root vs explicit parent (`trace/6`). |
| resilience | Resilience | 299 | RateLimiter (fixed-window, token-bucket, fail/delay, sleep, adaptive); CircuitBreaker (trip policies, open durations, probes, hints, classify, stale calls, idle expiry); ExecutionPlan (attempts, schedule, while gating, layer failures, defects, events, timing), all on a TestClock | fixed: RateLimiter store numbers, the sleep delay, the missing adaptive API, three CircuitBreaker semantics, ExecutionPlan step selection. Nothing allowlisted. |
| cli | Cli | 691 | Command/Flag/Argument parsing (bool/str/int/float/choice/kv/redacted, optional, variadic, defaults, aliases, negation, subcommands, `--`, clusters, `=`), errors and suggestions, help (full/summary/none), descriptors, bash/zsh/fish/pwsh completions, primitives, displayWidth | fixed: 341 differing cases down to 0. Case-sensitive booleans, the finite-number pattern and its messages, overflow, type names, choice/kv errors, kv min=1, suggestion scope, help layout, the completions rewrite and descriptor semantics, bash flag-list double quoting. Allowlisted: `int32`. |
| http_api | HttpApi | 224 | path/URL building (params, query, percent-encoding, base URLs); OpenApi.fromApi (groups, params, payloads, success/error schemas and statuses, annotations, servers, security schemes); status/description mapping | fixed: 11 divergences (title default, empty security, response descriptions/grouping, automatic 400/401, scheme casing, GET payload as query, path templates, optional/dot params in url_builder, text content type) plus 5 missing error schemas. Allowlisted: int-range, optional-null, builtin-error, schema-dedup, number-from-string-format, int-path-param, path-normalize, and one exact case. |
| rpc | Rpc | 810 | RpcSerialization json/ndjson/jsonRpc/ndJsonRpc encode and decode (byte-exact, partial and byte chunks, buffer limits, onDecodeError, batches, control messages, notifications, error mapping); SchemaBinary envelope; isTerminalResponse; content types | fixed: 10 divergences (json batch arrays, NDJSON blank lines, request/chunk key order, JSON-RPC exit code/message, defect encoding, null id vs notification, control-message id rule, trace gating, missing-id responses, client batch shape). Allowlisted: null-id-error, ndjsonrpc-batch-array, unknown-control, undefined-result, lenient-object, exact-int64-id, schema-binary-envelope. |
| persisted_queue_sql (extended) | Sql | 106 (80 new) | The statements `PersistedQueueSqlStore` runs for each dialect (pg, mysql, mssql, sqlite) on a RecordingDriver, compared with Effect's `PersistedQueue.makeStoreSql` on a recording connection. Covers offer (plain, delayed, `UntilExecuted`, replacing an executed row), claim, complete/retry/fail/interrupt, cleanup (both TTLs, completed only), lock refresh and expired-lock recovery. | fixed: `PersistedQueueSql` stored the queue as key–value rows; it now runs Effect's queue SQL and returns the same claims (attempt counts, mysql's +1). Statements match byte for byte after normalization. The random lock UUID is scrubbed. |

## Not covered

- **Layer/Context:** no oracle suite for deterministic Layer/Context behaviour (acquire/release order). Not done in this wave.
- **ExecutionPlan:**
  - The Stream loop (`Stream/stream_v4_ext.mbt`) still uses the old step-selection rules.
  - A step's layer is built once per step; Effect rebuilds it on every attempt.
- **Rpc:** the SchemaBinary envelope is not interoperable with Effect's `EncodedSchema` framing.
- **Observe:**
  - `Logger::tracer_logger` attribute names differ from Effect's (`effect.fiberId`, …).
  - `SummarySnapshot` leaves out quantiles that have no samples.
- **Live Postgres:** the `PersistedQueueSql` store was not run against live databases in this wave (Docker unavailable). Coverage comes from the statement oracle and the RecordingDriver tests.
