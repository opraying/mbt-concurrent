# concurrent (`mbt-concurrent`)

Pure-MoonBit Effect-v4-grade 22-package structured concurrency, protocol & platform SDK (`opraying/concurrent`, `0.5.0` dev): zero-FFI `native+wasm+js` (`preferred_target = "native"`) pure-sync foundation (`Concurrent`, `Data`, `Config`, `Stm`, `Schema`) plus isolated `moonbitlang/core/async` packages (`Observe`, `Async`, `Schedule`, `Testing`, `Layer`, `State`, `Persistence`, `Resilience`, `Stream`, `Encoding`, `Platform`, `Net`, `Http`, `Cli`, `Otlp`, `HttpApi`, `Rpc`).

## Layout

| Path | Role |
| --- | --- |
| `Concurrent/` | Pure synchronous foundation (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI): `Duration`, `Cause`/`Exit`/`Outcome`, standard errors, `CancelToken`, `Scope`+`fork`, `Clock`/`TestClock`, `SimRng`/`Random`, `Console`/`TestConsole`, `ErrorReporter`, sync `Pool`/`RcMap`. |
| `Data/` | Pure synchronous Effect-v4 data structures (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI): `Newtype`, `Chunk[A]`, `Differ`, `SemVer`/`SemVerRange`, `ByteSize`, `Combiner`/`Reducer`, `HashRing`, `Graph`, `Trie`, `DateTime`/`TimeZone`, `BigDecimal`, `Rational`, `Order`/`Ordering`/`Equivalence`, `JsonPointer`/`JsonPatch`, `Glob`, `TextDiff`, `PrimaryKey`/`Redactable`, `Filter`, `Optic`, `Match`, `RegExp`. |
| `Config/` | Pure synchronous configuration & secrets (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI): `Redacted[T]`, `ConfigError`, `ConfigProvider` (incl. `from_env`, `from_dot_env`), `Config[A]`. |
| `Stm/` | Exception-safe optimistic STM & 10 transactional containers + typed `TxOutcome[A, E]` (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI). |
| `Schema/` | Pure synchronous bidirectional `Json` codecs (`supported_targets = "native+wasm+js"`, zero `core/async`, zero FFI): `Schema[A]`, error-accumulating `SchemaIssue` trees, `SchemaParser`, `SchemaGetter`, `SchemaTransformation`, 45+ checks, struct/union/recursive builders, `ToJson`/`FromJson` interop, Draft 2020-12 `JsonSchema` export, `TestSchema` / deterministic `arbitrary` generator. |
| `Observe/` | Structured `Logger` (formatters + pluggable sink), `LogLevel`, hierarchical `Tracer`/`Span` (`ExternalSpan`, W3C `traceparent`, OTLP JSON), multi-label `MetricRegistry` (`Counter`/`Gauge`/`Histogram`/`Summary`/`Frequency`, `MetricBoundaries`, timers, Prometheus & OTLP JSON). |
| `Async/` | Isolated `moonbitlang/core/async` structured concurrency: `Scheduler`, extensible `Env` (`EnvRef`/`service_option`), unboxed `Task[A, E]`, `SchemaTask` async `@Schema` bridges, interruption masking (`uninterruptible`/`uninterruptible_mask`), memoization (`cached`/`once`), `Fiber` (`get_current`), `FiberHandle`/`FiberMap`/`FiberSet`, `AsyncClock`, sync primitives, `with_permit_scoped`, `RcRef`/`RcMap`/`ScopedRef`/`Supervisor`, `ChildExecutorDecision`. |
| `Schedule/` | Canonical `Schedule` (`StepSchedule`) algebra with `[D : ToDuration]`, `AsyncSchedule`, timezone-aware `Cron`, injectable `clock?`, `|>` `retry_task*`/`repeat_task*`, `atomically_scheduled`. |
| `Testing/` | Integrated `ShrinkTree[A]` + `Gen[A]` property generators, deterministic `TestHarness`, sync `check`/`check_result` and async `check_async` shrinking property runners. |
| `Layer/` | Zero-FFI Universal-Slot `ServiceTag[S]` & `Context`, `MemoMap` (`fork`), `Layer[E]` (`mock`/`fresh`/`catch_all`/`or_die`/`launch`), `LayerMap[K, E]`, `LayerRef[S, E]`, `ManagedRuntime[E]`. |
| `State/` | `Ref`, `SubscriptionRef`, `PartitionedSemaphore`, O(1) `Queue` (`Dequeue`/`Enqueue`), `PubSub`, `Pool`, `Cache`, `ScopedCache`, `Resource`. |
| `Persistence/` | Pluggable `KeyValueStore` (`TypedKeyValueStore`, `layer_memory`), `PersistedCache`, `PersistedQueue`, Schema-free `Persistable` & `ResultPersistence`. |
| `Resilience/` | `CircuitBreaker` (policies & transition log), `RateLimiter`/`KeyedRateLimiter`/`RateLimiterMemoryStore`, bounded FIFO `Bulkhead`, durable `PersistedRateLimiter` & `PersistedCircuitBreaker`, `RequestEntry`/`RequestResolver` + batched async `request`, `ExecutionPlan`. |
| `Stream/` | `Take`, bidirectional scoped `Channel` + `ChannelSchema`, `Pull`, full Effect-v4 `Stream` operators (`share`, `group_by`, `merge_halt`, `peel`, `debounce`, `throttle`, streaming UTF-8/NDJSON & gzip/deflate/zlib codecs), and `Sink` combinators. |
| `Encoding/` | Wire & text encodings (`Ndjson`, `MsgPack`, `Protobuf`, `Cbor`, `Csv`, `Xml`, `Yaml`, `Toml`, `Ini`, `Properties`, `Base64`/`Base32`/`Hex`, `Utf8`/`Utf16`, `Compression`, `Tar`/`Zip`). |
| `Platform/` | Tri-target platform services (`native+wasm` live over `core/async/{fs,process,stdio,signal}`; `js` clean `Unsupported` stub; full in-memory/mock backends on all 3 targets): `PlatformError`, `Path`, `FileSystem` (+ `Stream`/`Sink` bridges), `Stdio`, `Terminal`, `CommandLine`, `ChildProcess`/`ChildProcessSpawner`, `Runtime` (`run_main`), atomic file-backed `KeyValueStore`, `.env` file loader, `UserDirectories`. |
| `Net/` | Scoped TCP `Socket` (`Stream`/`Sink` bridges, tri-target `Socket::pair` loopback), client TLS (`Socket::connect_tls`/`TlsTrust`), RFC 6455 `WebSocketConn`, `SocketServer` (`native+wasm` live over `core/async/{socket,tls,websocket}`, `js` clean stub), `DatagramSocket`, RFC 1035 wire `DnsMessage` + live UDP `DnsResolver::udp`, `IpAddress`/`Cidr`, `SocketAddress`. |
| `Http/` | Tri-target HTTP toolkit (`Headers`, `UrlParams`, `Url`, `Cookies`, `HttpMethod`, `HttpBody`, `HttpTraceContext`, `Multipart`, `Template`, `FileSystem`/`StaticFiles`, `Sse`, `WebSocket`, middleware-composable `HttpClient` + `HttpClient::live` on `native+wasm+js`, `HttpRouter`, `HttpMiddleware`, `HttpServer` with `native+wasm` live server & `router.to_client()`). |
| `Cli/` | Declarative CLI framework (`Command`, `Flag`, `Argument`, `Param`, `Prompt`, `HelpDoc`, `Usage`, `CliConfig`, `CliError`, `Completions`, `BuiltInOptions`, `GlobalFlag`, `Primitive`, `CliOutput`). |
| `Otlp/` | OpenTelemetry & Prometheus observability exporters (`Otlp`, `OtlpExporter`, `OtlpLogger`, `OtlpMetrics`, `OtlpProxy`, `OtlpResource`, `OtlpSerialization`, `OtlpTracer`, `PrometheusMetrics`). |
| `HttpApi/` | Declarative typed HTTP APIs (`HttpApi`, `HttpApiGroup`, `HttpApiEndpoint`, `HttpApiSchema`, `HttpApiBuilder`, `HttpApiClient`, `HttpApiMiddleware`, `HttpApiSecurity`, `HttpApiError`, `HttpApiScalar`, `HttpApiSwagger`, `OpenApi`). |
| `Rpc/` | Typed RPC framework (`Rpc`, `RpcGroup`, `RpcSchema`, `RpcClient`, `RpcClientError`, `RpcMiddleware`, `RpcMessage`, `RpcSerialization`, `RpcServer`, `RpcTest`, `OpenRpc`). |
| `tests/` | Cross-package production stress, cancellation-storm memory-retention, and 22-package E2E integration tests (`tests/production_stress`). |
| `examples/` | Runnable tri-target examples (`examples/hello`, `examples/workbench`). |
| `scripts/` | `concurrent-build.sh`, `ci.sh`, `check-tree.sh`, `check-fmt.sh`, `check-mbt-idioms.mjs`, `idiom-ratchet.json`, `api-matrix.mjs`, `api-matrix.map.json`, `api-matrix.map.d/`, `pack-sdk.sh`, `test-sdk-consumer.sh`, `new-app.sh`, `api-snapshot.sh`. |

## Invariants

- **Strict `core/async` isolation**: `Concurrent/`, `Data/`, `Config/`, `Stm/`, and `Schema/` MUST NOT import `moonbitlang/core/async` (enforced by `scripts/check-tree.sh`). Only async packages (`Observe/`, `Async/`, `Schedule/`, `Testing/`, `Layer/`, `State/`, `Persistence/`, `Resilience/`, `Stream/`, `Encoding/`, `Platform/`, `Net/`, `Http/`, `Cli/`, `Otlp/`, `HttpApi/`, `Rpc/`, and async examples/tests) may import `moonbitlang/core/async`.
- **Zero raw FFI / zero `%identity`**: All 22 packages declare `supported_targets = "native+wasm+js"` and contain zero `extern` declarations and zero unsafe type-punning.
- **No generated TypeScript or JavaScript in git**: `check-tree.sh` rejects any tracked/unignored `.ts`/`.js`/`.mts`/`.cjs` files.
- **Cancellation hygiene**: Every async user callback caught for `Defect` MUST distinguish `Cancelled` via `@async.handle_cancellation`; every resource teardown under cancellation uses `@async.protect_from_cancel`; every waiter/in-flight registration cleans up in `defer` with zero leaked entries.
- **Idiom & ratchet hygiene**: Every `pub fn` has a `///` doc comment, uses `snake_case`, accepts `ArrayView[T]` instead of `Array[T]`, avoids `#derive(Show)` and legacy `Result[_, Int]`, and passes `node scripts/check-mbt-idioms.mjs` with `0` regressions.
- **Single-process checking**: `./scripts/concurrent-build.sh check` runs ONE `moon check --deny-warn` per target (`native`, `wasm`, `js`), never per-package loops.
- **No machine-local paths**: Resolve tools via `PATH`, `MOON_HOME`, and `API_BASELINE_DIR`.

## Forced Recipes

| # | Situation | Command (from repo root) | Forbidden substitutes |
| --- | --- | --- | --- |
| R1 | Regenerate / stamp one package | `./scripts/concurrent-build.sh generate <Pkg> --with-deps` then `check` | per-pkg loops; `ci.sh` |
| R2 | Regenerate / stamp all packages | `./scripts/concurrent-build.sh generate` then `check` | manual `_build` deletes |
| R3 | Whole-module 0-warning check (`native` + `wasm` + `js`) | `./scripts/concurrent-build.sh check` | `for p in ...; moon check` |
| R4 | Package unit tests (debug and release) | `./scripts/concurrent-build.sh test` / `test --release` | skipping targets |
| R5 | Tree, formatting, and packaging checks | `./scripts/check-tree.sh`, `./scripts/concurrent-build.sh fmt-check`, `./scripts/concurrent-build.sh publish-check` | skipping `--check` |
| R6 | Full CI gate (**once** at end) | `./scripts/ci.sh` | running `ci.sh` per save |
| R7 | Consumer SDK tarball & standalone smoke | `./scripts/concurrent-build.sh pack --check` and `./scripts/test-sdk-consumer.sh` | packing without `--check` |
| R14 | Force generate hook | `./scripts/concurrent-build.sh generate --force` | `rm -rf _build` |
| R15 | Targeted generate hook | `./scripts/concurrent-build.sh generate <Pkg>` | ad-hoc scripts |

## Emitter and Performance Guardrails

- **Write-if-changed**: Pure-MoonBit source tree (no codegen emitter); keep `moon info` and `moonfmt` idempotent so warm `moon check` stays incremental.
- **Regression check**: After modifying build or packaging scripts, run `../../mbt-platforms/verify-script-ux.sh` and `../../mbt-platforms/bench-platforms.py --help`.
