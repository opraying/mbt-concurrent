# `PlatformCloudflare` & `SqlD1` 架构设计文档（`opraying/concurrent`）

> **状态**：Design Proposal（待评审后实施）  
> **归属模块**：`opraying/concurrent`（`mbt-concurrent` 内置平台包，不独立建仓）  
> **目标**：对齐 Effect v4 `@effect/platform-*` + `@effect/sql-d1` / `@effect/sql-sqlite-do` 的分层哲学，为纯 MoonBit 生态提供生产级 Cloudflare Workers (`workerd`) 平台层——**零 npm `effect`、零 Node API 依赖、完整接入 `opraying/concurrent` 的 `Layer` / `SqlClient` / `HttpClient` / `HttpApi` / `KeyValueStore` / `ConfigProvider` / `Jose` / `Stream` / `Observe`**，并支持 `native + wasm + js` 三端编译与内存仿真测试。

---

## 1. 关键架构决策：Cloudflare Workers 上编译到 `js` 还是 `wasm` / `wasm-gc`？

在落地 `PlatformCloudflare` 之前，必须先回答一个根本问题：**MoonBit 跑在 Cloudflare `workerd` 时，主运行时应该编译为 `--target js` 还是 `--target wasm` / `--target wasm-gc`？**

我们直接审计了社区代表项目 [`peter-jerry-ye/worker`](https://github.com/peter-jerry-ye/worker)（`--target wasm-gc` 路线）、`opraying/concurrent` 与 `opraying/ui*` 的工具链实测支持矩阵，以及 Wave 6 真实 `workerd` 全栈实测数据。结论明确：

> **核心裁决：Cloudflare Workers 主运行时采用 `--target js`；仅在纯 CPU 密集型同步计算内核上按需挂载 Sidecar `.wasm` 模块。**

### 1.1 四维硬核实证对比（`js` vs `wasm-gc` vs `wasm`）

| 评估维度 | `--target js`（**推荐主运行时**） | `--target wasm-gc`（如 `peter-jerry-ye/worker`） | `--target wasm`（线性内存 WASI） |
| :--- | :--- | :--- | :--- |
| **1. `moonbitlang/core/async` 与结构化并发** | ✅ **原生支持**：`async fn`、`@Async.all2/race/timeout`、`@Stream`、`@Sql.SqlClient`、`@Http`、`@HttpApi` 100% 跑通 | ❌ **当前不支持**：实测 `moon check --target wasm-gc` 直接报错（`opraying/concurrent` 与 `core/async` 仅支持 `[js, native, wasm]`）；`workerd` 也未默认开启 Wasm JSPI 挂起 Wasm 栈，只能退回手写 `Promise::bind` 回调链（见 `peter-jerry-ye/worker/js/promise.wasm-gc.mbt`） | ⚠️ `mbt-concurrent` 的 `wasm` 目标面向 WASI / `moonrun` 宿主导入，与 `workerd` JS 异步 I/O 模型（`Promise`）不匹配，无法直接 `await` D1/R2/Fetch |
| **2. 与 `opraying/ui*` SSR 栈兼容** | ✅ `mbt-ui` / `mbt-ui-host` / `mbt-ui-kit` / `mbt-ui-native` / `mbt-tailwind` 全部 `supported_targets = "native+js"`，可直接进程内调用 `HostSsr` / `UiNativeSsr` 零回环 SSR | ❌ 全部 UI 栈均不支持 `wasm-gc` | ❌ 全部 UI 栈均不支持 `wasm` |
| **3. JS ↔ MoonBit 边界开销与胶水代码** | ✅ **零拷贝 + 零外部胶水**：MoonBit `String` 就是 V8 JS `string`，`Bytes` 就是 `Uint8Array`；`extern "js"` 直接内联在 `.mbt` 中，无需维护额外 `.mjs` import 表 | ❌ **边界税极高 + 双份胶水**：`wasm-gc` 无法内联 JS，每个 Cloudflare API 都要手写一份 `import.mjs`（见 `peter-jerry-ye/worker/cloudflare/import.mjs`）；每次跨边界传字符串都要逐码点拷贝（`JsString::from_string` 遍历写入 `JsArray[Int]` 再调 `String.fromCodePoint`），对高频 SQL / JSON / HTML SSR 灾难性降速 | ❌ 每次跨边界需在线性内存做 `TextEncoder`/`TextDecoder` 与手工分配释放，且需自行维护整套 JS 句柄表 |
| **4. 产物大小、冷启动与 Cloudflare 配额** | ✅ **实测远低于配额**：Wave 6 全栈 `worker.js`（含 `@Sql` + `SqlD1` + `R2` + `KV` + `ServiceBinding` + `@Jose` ES256 + `HostSsr`）minified **1.22 MB raw / 300.6 KB gzip**，仅为 Workers 免费版 3 MB gzip 上限的 **10%**（付费版 10 MB 的 **3%**），`workerd` 冷启动 < 10 ms | ✅ 极简裸逻辑 `.wasm` 体积小（数十 KB），但一旦加上完整 JS 胶水层、JSON/SQL/HTTP 框架与字符串编解码，真实业务总包体积与 V8 实例化成本优势迅速收窄 | ⚠️ 同左，且线性内存堆需额外预分配 |
| **5. `mbt-concurrent` 仓库守则兼容** | ✅ `extern "js"` 内联在 `*_js.mbt` 中，仓库内 **0 份 `.js`/`.mjs`/`.ts` 胶水文件**，完整遵守 `check-tree.sh` 规范 | ❌ 强依赖外置 `import.mjs` 胶水脚本，违反纯 `.mbt` 模块自包含性 | ❌ 同左 |

### 1.2 什么时候应该用 Wasm？（混合 Sidecar 模式）

Workers 的主体业务几乎全是 **I/O 密集 + 字符串/JSON/HTML 密集型**（路由、JWT 鉴权、SQL 拼装与行映射、R2/KV 元数据、SSR HTML 拼接），这类负载在 V8 JS 引擎里执行零拷贝字符串操作远比频繁穿越 Wasm 边界更快、更省 CPU。

唯一值得使用 Wasm 的场景是**纯 CPU 密集、大块 `Bytes` 进出、边界调用极少的同步内核**（如图像/PDF 编解码、自定义压缩算法、密码学重计算、语法解析器）：
- 这类纯同步内核写在 `mbt-concurrent`（或业务）中原本就是 `native + wasm + js` 三端兼容的纯 MoonBit 包；
- 部署时可作为独立的 Sidecar `.wasm` 模块通过 `import kernelWasm from "./kernel.wasm"` 挂载到 `--target js` 的主 Worker 中按需调用，**两者完全正交、互不冲突**。

---

## 2. 放进 `mbt-concurrent` 内部的分包与三端纯洁性方案

为响应“放进 `mbt-concurrent` 内部而不是独立建仓”的要求，同时**绝不破坏 `mbt-concurrent` 现有的 `native + wasm + js` 三端编译与 `check-tree.sh` 守则**，我们完全复用 `mbt-concurrent` 里 **`Platform/` + `SqlSqlite/` 已经验证成熟的隔离模式**：

### 2.1 新增包结构（2 个内聚包，对齐 `Platform/` + `SqlSqlite/`）

| 包名 | 职责定位 | `supported_targets` | FFI 隔离边界 |
| :--- | :--- | :---: | :--- |
| **`SqlD1/`** | Cloudflare D1 与 Durable Object SQLite 驱动（对齐 `SqlSqlite/`、`SqlPg/` 与上游 `@effect/sql-d1`、`@effect/sql-sqlite-do`） | `native+wasm+js` | 仅 `*_js.mbt` 含 `extern "js"`；`*_stub.mbt` 在 `native+wasm` 提供 `Unsupported` 桩；内存仿真层三端零 FFI 可测 |
| **`PlatformCloudflare/`** | Cloudflare Workers 完整平台层（对齐 `Platform/` 与上游 `@effect/platform-node` / `@effect/platform-bun`） | `native+wasm+js` | 仅 `*_js.mbt` 含 `extern "js"`；公共接口、错误模型、`CfAccess`（`@Jose`）、`CfMemory` 内存测试 `Layer` 三端零 FFI 可测 |

### 2.2 对 `mbt-concurrent` 现有不变量的 0 破坏校验
检查 [`scripts/check-tree.sh`](scripts/check-tree.sh) 的 5 条铁律：
1. **无新增外部依赖**：`moon.mod` 依然只依赖 `moonbitlang/x`（**0 `opraying/effect`、0 `opraying/js`、0 npm 包**）。
2. **纯同步核心隔离不变**：`Concurrent` / `Data` / `Config` / `Stm` / `Schema` / `Protobuf` / `Crypto` 零改动、零 `core/async`。
3. **三端 `supported_targets = "native+wasm+js"` 不变**：`./scripts/concurrent-build.sh check` 在 `native`、`wasm`、`js` 三目标全绿。
4. **零 `.ts`/`.js`/`.mts`/`.cjs` 源文件**：所有 `workerd` 绑定以 inline `extern "js"` 写在 `*_js.mbt` 中；`check-tree.sh` 只需把 `ffi_allowed_pkgs` 从 `{"SqlSqlite"}` 明确扩展为 `{"SqlSqlite", "SqlD1", "PlatformCloudflare"}`（文档化宿主引擎 FFI 白名单）。
5. **与 `opraying/alchemy` 完美分工**：
   - `opraying/alchemy` 仅在构建机/CI 负责 IaC 资源编排（创建 D1 / R2 / KV / DO / Queue / Service Binding / Custom Domain）与上传编译好的纯 MoonBit `worker.js` + 静态 `assets/`；
   - `opraying/concurrent/{PlatformCloudflare, SqlD1}` 负责线上的纯 MoonBit `workerd` 运行时，彻底消除运行时 npm `effect` 依赖。

---

## 3. 详细模块与 API 设计

### 3.1 `SqlD1/`：Cloudflare D1 & Durable Object SQLite 驱动

直接对接 [`Sql/sql_connection.mbt`](Sql/sql_connection.mbt) 的 `SqlConnection::make(execute~, execute_batch~)` 与 `SqlClient`：

```text
SqlD1/
├── moon.pkg                 # supported_targets = "native+wasm+js"
├── config.mbt               # D1Config / DoSqliteConfig / D1Error 映射
├── d1_client.mbt            # 公共入口：D1Client::make, layer, from_env (三端可见)
├── d1_js.mbt                # [js] D1Database.prepare/bind/all/run/batch + SqlValue <-> JS 映射
├── d1_stub.mbt              # [native, wasm] Unsupported 桩
├── do_sqlite_client.mbt     # Durable Object `ctx.storage.sql` -> @Sql.SqlClient (同步 SQLite 零往返)
├── do_sqlite_js.mbt         # [js] SqlStorage.exec + cursor 行迭代 + transactionSync
├── do_sqlite_stub.mbt       # [native, wasm] Unsupported 桩
└── d1_test.mbt              # 跨端测试（SqlValue 编解码、错误分类、batch、Migrator 兼容）
```

**关键设计要点**：
1. **标准 `@Sql.SqlClient` 零改写复用**：
   - `SqlD1::client(db : D1Handle) -> @Sql.SqlClient`
   - `SqlD1::layer(db : D1Handle) -> @Layer.Layer[@Sql.SqlError]`（挂在 `@Sql.SqlClient::tag()` 上）
   - 业务代码只依赖 `@Sql.SqlClient`，可直接复用 `make_repository`、`find_one`、`find_all`、`find_by_id`、`@Sql.Migrator` 与 `@Sql.PersistedQueueSql`。
2. **`D1Database.batch()` 原生事务映射**：
   - 映射至 `SqlConnection::make(execute~, execute_batch~)` 的 `execute_batch` 回调，单次网络往返原子提交多条语句；
   - 注意 D1 不支持长连接交互式 `BEGIN`/`COMMIT` 事务（D1 官方强制推荐 `db.batch()`），在 `d1_client.mbt` 中显式文档化并提供 `D1Client::batch_statements` 强类型批处理 API。
3. **Durable Object 内置 SQLite (`ctx.storage.sql`)**：
   - 封装 `SqlStorage.exec(query, ...bindings)` + `storage.transactionSync`，同样产出标准 `@Sql.SqlClient`，让有状态 Actor 业务也能用同一套 `SqlSchema` / `Repository`。
4. **完整类型与错误保真**：
   - `SqlValue::{Null, Bool, Int32, Int64, Double, String, Bytes}` 精准映射 JS `null` / `number` / `string` / `Uint8Array`（含大 `Int64` 精度边界处理与 `Uint8Array -> Bytes` 零拷贝转换）；
   - 捕获 D1 异常文本与 `D1_ERROR` / `SQLITE_CONSTRAINT_*` 错误码，经 `@Sql.classify_sqlite_error` 转为结构化 `@Sql.SqlError`（`UniqueViolation` / `ForeignKeyViolation` / `NotNullViolation` 等）。

---

### 3.2 `PlatformCloudflare/`：完整 Cloudflare Workers 平台层

设计对齐 `opraying/concurrent/Platform` 的服务化风格，全部能力均暴露为 **`@Layer.ServiceTag` + `@Layer.Layer`**，且全部返回 **`@Concurrent.Outcome[T, CfError]`**（严禁向业务泄漏未捕获 JS 异常）：

```text
PlatformCloudflare/
├── moon.pkg                 # supported_targets = "native+wasm+js"
├── error.mbt                # CfError（BindingNotFound / D1 / R2 / Kv / Queue / Do / AccessJwt / Fetch / Timeout / UnsupportedTarget）
├── env.mbt                  # CfEnv / CfExecutionContext / CfRequestMeta (req.cf: colo, country, asn, tlsVersion...)
├── env_js.mbt / env_stub.mbt
├── config_provider.mbt      # CfEnv::config_provider(env) -> @Config.ConfigProvider（无缝对接 @Config.Config）
├── worker.mbt               # CfWorkerHandler：fetch / scheduled / queue / WebSocket 统一导出适配器
├── worker_js.mbt / worker_stub.mbt
├── http_bridge.mbt          # Web Fetch Request/Response <-> @Http.HttpServerRequest/Response（含流式 ReadableStream <-> @Stream.Stream）
├── service_binding.mbt      # CfFetcher -> @Http.HttpClient & @Layer.Layer（含 Assets 绑定与下游 Worker RPC）
├── service_binding_js.mbt / service_binding_stub.mbt
├── r2.mbt                   # R2Bucket：get/put/head/delete/list + Streaming ReadableStream + Range + Multipart + Conditional Headers + HttpMetadata
├── r2_js.mbt / r2_stub.mbt
├── kv.mbt                   # KvNamespace（含 TTL / expiration / metadata / list）+ KvNamespace::as_key_value_store() -> @Persistence.KeyValueStore
├── kv_js.mbt / kv_stub.mbt
├── cache.mbt                # CfCache（caches.default & named caches：match / put / delete）
├── cache_js.mbt / cache_stub.mbt
├── access.mbt               # CfAccess：基于纯 MoonBit @Jose + CfCache/Kv 自动缓存 JWKS 校验 Cf-Access-Jwt-Assertion（零 FFI，三端可测！）
├── durable_object.mbt       # DurableObjectNamespace / Stub / State / Alarm / WebSocket Hibernation（acceptWebSocket / getWebSockets）
├── durable_object_js.mbt / durable_object_stub.mbt
├── queue.mbt                # QueueProducer (send / send_batch / delay_seconds) + QueueBatch / QueueMessage (ack / retry / ack_all / retry_all)
├── queue_js.mbt / queue_stub.mbt
├── memory.mbt               # CfMemory：三端（native+wasm+js）纯内存仿真层（R2 / KV / Cache / Queue / ServiceBinding / Env），单测无需启 workerd！
└── cloudflare_test.mbt      # 三端共享测试（ConfigProvider、KeyValueStore、CfAccess JWT、CfMemory、HttpBridge）
```

---

### 3.3 深度能力细节设计（生产级必备，不只是 Demo）

#### 1. 按请求生命周期与 `ctx.waitUntil` 绑定（防止 Isolate 并发串态与后台任务丢失）
- **铁律**：Cloudflare Workers 单 Isolate 并发交错处理多请求，且 `env` / `ctx` 仅在单次 `fetch(request, env, ctx)` / `scheduled` / `queue` 调用内合法。
- `CfWorker::serve_http_app(make_app)` 强制采用 **per-request scope** 模式：
  ```moonbit
  pub fn serve_fetch(
    handler : async (
      @Http.HttpServerRequest,
      CfEnv,
      CfExecutionContext,
      @Async.AsyncScope,
    ) -> @Http.HttpServerResponse noraise,
    on_error? : (CfError) -> @Http.HttpServerResponse,
  ) -> Unit
  ```
- **后台任务安全落地**：提供 `CfExecutionContext::wait_until(task : async () -> Unit noraise)`，让异步日志上报（`@Otlp`）、Cache 写入（`caches.default.put`）、审计落库在响应返回后继续由 `workerd` 保活直至完成，绝不提前被 Isolate 砍掉。
- **零 1101 死锁保证**：外层 JS Promise 桥接统一具备 `settled` 幂等锁 + 同步 `try/catch` + 异步协程 `try/catch`，任何异常或超时均稳定产出 `500` 响应。

#### 2. 真流式 I/O（`ReadableStream` ↔ `@Stream.Stream[Bytes, E]`）
- **HTTP Streaming / SSE**：`HttpServerResponse` 支持流式 `HttpBody::Stream(@Stream.Stream[Bytes, HttpBodyError])` 转换为原生 Web `ReadableStream`，直接支撑 AI 流式输出（SSE）、大文件代理与未来 Streaming SSR。
- **R2 大文件流式上传下载与 Multipart**：
  - `R2Bucket::get_stream(key, range?, only_if?)` 直接把 `R2ObjectBody.body`（`ReadableStream`）桥接为 `@Stream.Stream[Bytes, CfError]`，避免大制品（如 macOS `.dmg` / Android `.apk` 分发包）撑爆 Workers 128 MB 内存上限！
  - `R2Bucket::create_multipart_upload` / `upload_part` / `complete` 支撑 `boom/studio/control-plane` 的大版本包分片上传与分发。

#### 3. 与 `opraying/concurrent` 现有标准服务无缝合流
| 业务想要的能力 | 写法（100% 平台无关） | Cloudflare 运行时注入的 `Layer` | 本地单测（`native`）注入的 `Layer` |
| :--- | :--- | :--- | :--- |
| 读环境变量 / Secrets | `@Config.string("APP_ENV")` | `CfEnv::config_provider_layer(env)` | `@Config.ConfigProvider::from_map(...)` |
| 关系型数据库 | `@Sql.SqlClient` | `SqlD1::layer_from_env(env, "DB")` | `@SqlSqlite.layer_memory()` |
| 键值缓存 / `PersistedCache` | `@Persistence.KeyValueStore` | `CfKv::layer_kv_store_from_env(env, "KV")` | `@Persistence.KeyValueStore::layer_memory()` |
| 调下游微服务 API | `@HttpApi.HttpApiClient` | `CfServiceBinding::layer_http_client(env, "BACKEND")` | `CfMemory::service_binding_layer(mock_router)` |
| 验 Cloudflare Access JWT | `@PlatformCloudflare.CfAccess` | `@Jose` + `CfCache`/`CfKv` 自动缓存 JWKS（TTL 1h） | 本地测试密钥对 JWK（零网络请求） |
- **可观测性日志与链路** | `@Observe.Logger` / `@Otlp` | JSON 结构化日志输出到 Workers Logpush + `wait_until` flush OTLP | `@Observe.Logger::layer_memory()` |

#### 3.1 Wave 7 生产契约加固要点
- **D1 / DO SQLite 事务语义**：
  - 针对 D1 REST/Workerd 与 DO SQLite（禁止手工 SQL `BEGIN` / `COMMIT` / `SAVEPOINT`），自定义拒绝事务获取器：调用 `with_transaction` / `savepoint` 直接返回 `Failure(@Sql.SqlError::unknown(..., operation="begin"))`，**绝不**向底层发送无效 `BEGIN` 语句；
  - 新增 `DoSqliteClient::exec_sync` / `transaction_sync` 对接 `ctx.storage.transactionSync`，并在 `ffi_do_state_sql` 传入 `state.storage` 以同时支持 `storage.sql` 与 `storage.transactionSync`。
- **Worker / R2 / KV / Access / Queue 生产契约**：
  - `CfWorker::serve_fetch(max_body_bytes~)`：请求体流式限流（超限返回 HTTP `413`），未知 HTTP Method 返回 `405`，`101`/`204`/`205`/`304` 强制返回空体（含 `StreamBody`），`ReadableStream({ pull, cancel })` 背压与取消清理；在 Cloudflare `workerd` 环境下自动将 `setTimeout(fn, <=0)` 桥接至 `queueMicrotask`，避免并发请求的 MoonBit 协程调度定时器绑定到先结束请求的 `IoContext` 而被取消（彻底消除并发冷启动/SSR `Promise will never complete.`）；
  - `R2Bucket::get` / `get_stream` 返回 `R2GetResult` / `R2StreamResult` 显式区分 `NotFound`、`PreconditionFailed(meta)` 与 `Found`/`Stream`，`get_stream` 挂载 `.ensuring` 幂等执行 `reader.cancel()` + `releaseLock()`；`put` / `create_multipart_upload` 完整传递 `httpMetadata`（`cacheControl`/`contentDisposition`/`contentEncoding`/`contentLanguage`），`delete_many` 按 1000 键自动分片；
  - `KvNamespace::put_*` 与 `CfMemoryKv` 强制校验 `expiration_ttl >= 60`，`as_key_value_store().remove` 使用 `list(prefix=key, limit=1)` 检查存在性以避免下载最高 25 MB 值；
  - `CfAccess` 默认 Fail-Closed：强制非空 `expected_issuer` 与 `expected_audience`，远端 JWKS 须经 `@Jose.KeySet::parse` 校验通过后才写入 KV（防投毒），遇到 `KeyNotFound` 自动触发一次 KV 缓存失效与远端重拉，支持 `Cf-Access-Jwt-Assertion`、`Bearer`（大小写无关）与 `CF_Authorization` Cookie，Service Token 回退 `common_name`；
  - `CfQueue::send_bytes` / `send_batch` 按 100 条自动分片并解析二进制队列体；`CfHibernatedWebSocket` 返回 `@Concurrent.Outcome[Unit, CfError]`。

#### 4. 与 `opraying/ui-native`（`UiNativeSsr`）的协作边界
- **`mbt-concurrent` 绝不反向依赖 `opraying/ui*`**（保持依赖图严格单向：上层应用 / `worker/` 同时依赖 `opraying/concurrent/{PlatformCloudflare, SqlD1}` 与 `opraying/ui-native/UiNativeSsr`）。
- 典型全栈 Worker 请求分发极其干净：
  1. `/assets/*` → `env.assets("ASSETS").forward(req)`（含 `Cache-Control: immutable` 静态指纹 JS & 构建期预编译去重 CSS）；
  2. `/api/*` → `@HttpApi.HttpApiBuilder`（经 `CfAccess` 鉴权 + `SqlD1` + `CfR2` + `CfKv` + `CfServiceBinding`）；
  3. 其余页面路由 → 按请求构造 `shared/` Provider（直连当次请求的 `SqlClient` / `R2Bucket`，**0 HTTP 回环**）→ `@UiNativeSsr.render_to_html(..., collect_css=false, include_base_css=false, include_theme_vars=false)` + `document_html(include_style=false)` → 返回 `@Http.HttpServerResponse::html(...)`。

---

## 4. 演进路线图与验收门禁

### Phase 1：MVP 核心平台层（直接支撑 `boom/website` & `boom/studio/control-plane` 迁移）
- **交付包**：`SqlD1/`（D1 `execute` + `batch` + `Migrator`）+ `PlatformCloudflare/` 核心子集（`CfError`、`CfEnv` + `ConfigProvider`、`CfWorker` `fetch` + `scheduled` + `wait_until` + 流式 `ReadableStream`、`CfServiceBinding` + `CfAssets`、`CfR2` 含流式 `get_stream`/`put`/Range/Multipart、`CfKv` 实现 `@Persistence.KeyValueStore`、`CfCache`、`CfAccess` `@Jose` + JWKS 缓存、`CfMemory` 三端内存测试层）。
- **验证门禁**：
  1. `mbt-concurrent` 全仓 `./scripts/check-tree.sh`（更新 `ffi_allowed_pkgs` 白名单）、`./scripts/concurrent-build.sh check`（`native + wasm + js` 0 警告）、`./scripts/concurrent-build.sh test` 全绿；
  2. 真实 `workerd`（Miniflare）集成测试套件覆盖 D1 CRUD/Batch/Constraint Error、R2 流式与 Multipart、KV + `PersistedCache`、Cache API、Service Binding、`CfAccess` ES256/RS256 JWKS 缓存与过期拒绝、并发请求隔离与异步异常 500 兜底；
  3. 将 `mbt-platforms/examples/pure-mbt-cloudflare-fullstack/` 切到消费 `opraying/concurrent/{PlatformCloudflare, SqlD1}`（删除试点内临时 `cf_runtime/`），复验 Chromium + macOS `desktop.exe` 双向读写全绿，并确认 `worker.js` 保持零 `effect` / 零 `TailwindCompiler` / ≤ 320 KB gzip。

### Phase 2：深度 Cloudflare 原生能力
- **`SqlD1/do_sqlite_*`**：Durable Object 内置 SQLite (`ctx.storage.sql`) → `@Sql.SqlClient`。
- **`PlatformCloudflare/durable_object*`**：Durable Object Stub RPC、Alarms、WebSocket Hibernation API（直接支撑实时协作与 DevTools Hub）。
- **`PlatformCloudflare/queue*`**：Queue Producer (`send` / `send_batch`) 与 Consumer (`queue(batch, env, ctx)`，含 `ack` / `retry` / 幂等批处理)。
- **可选扩展**：`CfWorkflow`（持久化步骤编排）、`CfHyperdrive`（配合既有 `SqlPg` 连接外部 Postgres）、`CfAi` / `CfVectorize`。
- **Deployment 样板**：提供一个纯构建期 `opraying/alchemy` stack 模板，展示 `alchemy` 仅在 CI/部署期编排资源，线上 Worker 100% 跑纯 MoonBit `opraying/concurrent` + `opraying/ui-native`。
