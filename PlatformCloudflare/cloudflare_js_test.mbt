///|
extern "js" fn test_install_mock_workerd_globals() -> Unit =
  #| () => {
  #|   const kvMap = new Map();
  #|   const r2Map = new Map();
  #|   const cacheMap = new Map();
  #|   const queueSent = [];
  #|   const waitUntilList = [];
  #|   const metrics = {
  #|     kvGetCount: 0,
  #|     r2ReaderCancelled: false,
  #|     r2ReaderReleased: false,
  #|     r2PullCount: 0,
  #|     scheduledNoRetryCalled: false,
  #|     jwksFetches: 0,
  #|   };
  #|   const mockD1 = {
  #|     prepare(sql) {
  #|       let args = [];
  #|       const s = {
  #|         bind(...a) { args = a; return s; },
  #|         async all() {
  #|           return { results: [{ sql, firstArg: args[0] ?? null }], meta: { changes: 0 } };
  #|         },
  #|       };
  #|       return s;
  #|     },
  #|     async batch(stmts) {
  #|       const out = [];
  #|       for (const s of stmts) out.push(await s.all());
  #|       return out;
  #|     },
  #|   };
  #|   const mockKv = {
  #|     async get(key, type) {
  #|       metrics.kvGetCount += 1;
  #|       const rec = kvMap.get(key);
  #|       if (!rec) return null;
  #|       if (type === "arrayBuffer") return rec.bytes.buffer.slice(rec.bytes.byteOffset, rec.bytes.byteOffset + rec.bytes.byteLength);
  #|       return new TextDecoder().decode(rec.bytes);
  #|     },
  #|     async getWithMetadata(key, type) {
  #|       const rec = kvMap.get(key);
  #|       if (!rec) return { value: null, metadata: null };
  #|       const v = type === "text" ? new TextDecoder().decode(rec.bytes) : rec.bytes;
  #|       return { value: v, metadata: rec.metadata ?? null };
  #|     },
  #|     async put(key, val, opts) {
  #|       const bytes = typeof val === "string" ? new TextEncoder().encode(val) : new Uint8Array(val);
  #|       kvMap.set(key, { bytes, metadata: (opts && opts.metadata) ?? null });
  #|     },
  #|     async delete(key) { kvMap.delete(key); },
  #|     async list(opts) {
  #|       const prefix = opts && opts.prefix ? opts.prefix : "";
  #|       const matched = Array.from(kvMap.keys()).filter((n) => n.startsWith(prefix)).sort();
  #|       const limit = (opts && typeof opts.limit === "number") ? opts.limit : matched.length;
  #|       return {
  #|         keys: matched.slice(0, limit).map((name) => ({ name })),
  #|         list_complete: true,
  #|       };
  #|     },
  #|   };
  #|   const mockR2 = {
  #|     async put(key, val, opts) {
  #|       const bytes = typeof val === "string" ? new TextEncoder().encode(val) : new Uint8Array(val);
  #|       const meta = {
  #|         key,
  #|         size: bytes.byteLength,
  #|         etag: "etag-" + key,
  #|         httpEtag: "\"etag-" + key + "\"",
  #|         httpMetadata: opts && opts.httpMetadata ? opts.httpMetadata : { contentType: "application/octet-stream" },
  #|         customMetadata: (opts && opts.customMetadata) || {},
  #|         uploaded: new Date("2026-01-01T00:00:00Z"),
  #|       };
  #|       r2Map.set(key, { meta, bytes });
  #|       return meta;
  #|     },
  #|     async get(key, opts) {
  #|       const rec = r2Map.get(key);
  #|       if (!rec) return null;
  #|       if (opts && opts.onlyIf && opts.onlyIf.etagMatches && opts.onlyIf.etagMatches !== rec.meta.etag) {
  #|         return { ...rec.meta };
  #|       }
  #|       const bytes = rec.bytes;
  #|       const chunks = [bytes.slice(0, 3), bytes.slice(3)];
  #|       let idx = 0;
  #|       const rs = new ReadableStream({
  #|         pull(ctrl) {
  #|           if (idx < chunks.length) {
  #|             ctrl.enqueue(chunks[idx++]);
  #|           } else {
  #|             ctrl.close();
  #|           }
  #|         },
  #|         cancel() {
  #|           metrics.r2ReaderCancelled = true;
  #|         },
  #|       });
  #|       const origGetReader = rs.getReader.bind(rs);
  #|       rs.getReader = () => {
  #|         const r = origGetReader();
  #|         const origRelease = r.releaseLock.bind(r);
  #|         const origCancel = r.cancel.bind(r);
  #|         r.cancel = (...args) => { metrics.r2ReaderCancelled = true; return origCancel(...args); };
  #|         r.releaseLock = () => { metrics.r2ReaderReleased = true; return origRelease(); };
  #|         return r;
  #|       };
  #|       return {
  #|         ...rec.meta,
  #|         body: rs,
  #|         async arrayBuffer() { return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength); },
  #|       };
  #|     },
  #|     async head(key) {
  #|       const rec = r2Map.get(key);
  #|       return rec ? rec.meta : null;
  #|     },
  #|     async delete(keys) {
  #|       if (Array.isArray(keys)) keys.forEach((k) => r2Map.delete(k));
  #|       else r2Map.delete(keys);
  #|     },
  #|     async list() {
  #|       return { objects: Array.from(r2Map.values()).map((r) => r.meta), truncated: false, delimitedPrefixes: [] };
  #|     },
  #|     async createMultipartUpload(key, opts) {
  #|       const parts = new Map();
  #|       const uploadId = "up-1";
  #|       return {
  #|         key,
  #|         uploadId,
  #|         async uploadPart(partNumber, bytes) {
  #|           const copy = new Uint8Array(bytes);
  #|           parts.set(partNumber, copy);
  #|           return { partNumber, etag: "p-" + partNumber };
  #|         },
  #|         async complete(list) {
  #|           const chunks = list.map((p) => parts.get(p.partNumber));
  #|           const total = chunks.reduce((a, b) => a + b.byteLength, 0);
  #|           const merged = new Uint8Array(total);
  #|           let off = 0;
  #|           for (const c of chunks) { merged.set(c, off); off += c.byteLength; }
  #|           return await mockR2.put(key, merged, opts);
  #|         },
  #|         async abort() {},
  #|       };
  #|     },
  #|   };
  #|   const mockBackend = {
  #|     async fetch(req) {
  #|       const headers = new Headers({ "content-type": "application/json" });
  #|       headers.append("set-cookie", "a=1; Path=/");
  #|       headers.append("set-cookie", "b=2; Path=/");
  #|       return new Response(JSON.stringify({ service: "backend", url: req.url, method: req.method }), {
  #|         status: 200,
  #|         headers,
  #|       });
  #|     },
  #|   };
  #|   const mockQueue = {
  #|     async send(body, opts) { queueSent.push({ body, opts }); },
  #|     async sendBatch(items) { items.forEach((i) => queueSent.push(i)); },
  #|   };
  #|   const mockCache = {
  #|     async match(url) { return cacheMap.get(String(url)) ?? undefined; },
  #|     async put(url, resp) { cacheMap.set(String(url), resp.clone()); },
  #|     async delete(url) { return cacheMap.delete(String(url)); },
  #|   };
  #|   globalThis.caches = { default: mockCache, async open() { return mockCache; } };
  #|   globalThis.__mockWorkerd = {
  #|     env: {
  #|       ENV_NAME: "prod-edge",
  #|       ENV_PORT: 8787,
  #|       DB: mockD1,
  #|       CACHE: mockKv,
  #|       ARTIFACTS: mockR2,
  #|       BACKEND: mockBackend,
  #|       JOBS: mockQueue,
  #|     },
  #|     ctx: {
  #|       waitUntil(p) { waitUntilList.push(p); },
  #|       passThroughOnException() {},
  #|     },
  #|     queueSent,
  #|     waitUntilList,
  #|     metrics,
  #|   };
  #| }

///|
extern "js" fn ffi_test_metrics_json() -> String =
  #| () => JSON.stringify(globalThis.__mockWorkerd.metrics)

///|
extern "js" fn ffi_test_worker_edge_cases(
  fetch_name : String,
  sched_name : String,
) -> @js_async.Promise[String] =
  #| async (fetchName, schedName) => {
  #|   const env = globalThis.__mockWorkerd.env;
  #|   const ctx = globalThis.__mockWorkerd.ctx;
  #|   const r413 = await globalThis[fetchName](
  #|     new Request("https://edge.example.test/upload", { method: "POST", body: new Uint8Array(64) }),
  #|     env,
  #|     ctx,
  #|   );
  #|   const r405 = await globalThis[fetchName](
  #|     new Request("https://edge.example.test/weird", { method: "CUSTOMVERB" }),
  #|     env,
  #|     ctx,
  #|   );
  #|   const r204 = await globalThis[fetchName](
  #|     new Request("https://edge.example.test/nocontent", { method: "GET" }),
  #|     env,
  #|     ctx,
  #|   );
  #|   await globalThis[schedName]({
  #|     cron: "*/5 * * * *",
  #|     scheduledTime: 1700000000000,
  #|     noRetry() { globalThis.__mockWorkerd.metrics.scheduledNoRetryCalled = true; },
  #|   }, env, ctx);
  #|   return r413.status + "|" + r405.status + "|" + r204.status + "|" + (r204.body === null);
  #| }

///|
extern "js" fn ffi_test_access_rotation_setup() -> @js_async.Promise[String] =
  #| async () => {
  #|   const b64u = (u8) => Buffer.from(u8).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  #|   const kp = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  #|   const pub = await crypto.subtle.exportKey("jwk", kp.publicKey);
  #|   pub.kid = "kid-rot-2";
  #|   pub.alg = "ES256";
  #|   pub.use = "sig";
  #|   const now = Math.floor(Date.now() / 1000);
  #|   const signJwt = async (claims) => {
  #|     const h = b64u(new TextEncoder().encode(JSON.stringify({ alg: "ES256", kid: "kid-rot-2", typ: "JWT" })));
  #|     const p = b64u(new TextEncoder().encode(JSON.stringify(claims)));
  #|     const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, kp.privateKey, new TextEncoder().encode(h + "." + p));
  #|     return h + "." + p + "." + b64u(new Uint8Array(sig));
  #|   };
  #|   const userJwt = await signJwt({ iss: "https://team.cloudflareaccess.com", aud: ["app-aud"], email: "alice@example.test", sub: "u1", exp: now + 3600 });
  #|   const svcJwt = await signJwt({ iss: "https://team.cloudflareaccess.com", aud: ["app-aud"], common_name: "svc-token-01", sub: "svc-sub", exp: now + 3600 });
  #|   const kvMap = new Map();
  #|   const mockKv = {
  #|     async get(key, type) {
  #|       const rec = kvMap.get(key);
  #|       if (!rec) return null;
  #|       if (type === "arrayBuffer") return rec.bytes.buffer.slice(rec.bytes.byteOffset, rec.bytes.byteOffset + rec.bytes.byteLength);
  #|       return new TextDecoder().decode(rec.bytes);
  #|     },
  #|     async getWithMetadata(key, type) {
  #|       const rec = kvMap.get(key);
  #|       if (!rec) return { value: null, metadata: null };
  #|       const v = type === "text" ? new TextDecoder().decode(rec.bytes) : rec.bytes;
  #|       return { value: v, metadata: rec.metadata ?? null };
  #|     },
  #|     async put(key, val, opts) {
  #|       const bytes = typeof val === "string" ? new TextEncoder().encode(val) : new Uint8Array(val);
  #|       kvMap.set(key, { bytes, metadata: (opts && opts.metadata) ?? null });
  #|     },
  #|     async delete(key) { kvMap.delete(key); },
  #|     async list() { return { keys: Array.from(kvMap.keys()).map((name) => ({ name })), list_complete: true }; },
  #|   };
  #|   let call = 0;
  #|   globalThis.__mockWorkerdAccess = {
  #|     env: {
  #|       CACHE: mockKv,
  #|       JWKS_SVC: {
  #|         async fetch() {
  #|           call += 1;
  #|           if (call === 1) {
  #|             return new Response("{not-valid-jwks", { status: 200 });
  #|           }
  #|           return new Response(JSON.stringify({ keys: [pub] }), { status: 200, headers: { "content-type": "application/json" } });
  #|         },
  #|       },
  #|     },
  #|     ctx: { waitUntil() {}, passThroughOnException() {} },
  #|   };
  #|   return userJwt + "|" + svcJwt;
  #| }

///|
extern "js" fn ffi_test_invoke_access_worker(
  global_name : String,
) -> @js_async.Promise[String] =
  #| async (globalName) => {
  #|   const req = new Request("https://edge.example.test/access-init", { method: "GET" });
  #|   const resp = await globalThis[globalName](req, globalThis.__mockWorkerdAccess.env, globalThis.__mockWorkerdAccess.ctx);
  #|   return String(resp.status);
  #| }

///|
extern "js" fn ffi_test_closed_ws() -> @PlatformCloudflare.CfHibernatedWebSocket =
  #| () => {
  #|   const b = (globalThis.__mbtCfBridge = globalThis.__mbtCfBridge || new Map());
  #|   const id = 999999;
  #|   b.set(id, {
  #|     send() { throw new Error("ws closed"); },
  #|     close() { throw new Error("ws already closed"); },
  #|   });
  #|   return id;
  #| }

///|
extern "js" fn ffi_test_invoke_worker_fetch(
  global_name : String,
) -> @js_async.Promise[String] =
  #| async (globalName) => {
  #|   const req = new Request("https://edge.example.test/stream", { method: "GET" });
  #|   req.cf = { colo: "SJC", country: "US" };
  #|   const resp = await globalThis[globalName](req, globalThis.__mockWorkerd.env, globalThis.__mockWorkerd.ctx);
  #|   const txt = await resp.text();
  #|   return resp.status + "|" + (resp.headers.get("x-colo") || "") + "|" + txt;
  #| }

///|
extern "js" fn ffi_test_kv_put_get_store_count() -> Int32 =
  #| () => globalThis.__mockWorkerd.queueSent.length

///|
extern "js" fn ffi_test_flush_wait_until() -> @js_async.Promise[Int32] =
  #| async () => {
  #|   await Promise.all(globalThis.__mockWorkerd.waitUntilList);
  #|   return globalThis.__mockWorkerd.waitUntilList.length | 0;
  #| }

///|
async fn run_js_workerd_checks(
  req : @Http.HttpServerRequest,
  env : @PlatformCloudflare.CfEnv,
  ctx : @PlatformCloudflare.CfExecutionContext,
  meta : @PlatformCloudflare.CfRequestMeta,
  background_done : Ref[Bool],
) -> @Http.HttpServerResponse {
  ctx.wait_until(async fn() noraise {
    @async.sleep(0)
    background_done.val = true
  })
  assert_eq(env.get_var("ENV_NAME"), Some("prod-edge"))
  assert_eq(env.get_var("ENV_PORT"), Some("8787"))
  let cp = env.config_provider()
  assert_eq(@Config.Config::string("ENV_NAME").load(cp), Ok("prod-edge"))

  let d1 = env.d1_client(name="DB")
  match
    d1.sql().unsafe_("SELECT ? AS x", params=[@Sql.SqlValue::Text("ok")]).raw() {
    Success(res) => assert_eq(res.rows.length(), 1)
    _ => fail("d1 query failed")
  }

  let r2 = env.r2("ARTIFACTS")
  let put_res = r2.put(
    "demo.bin",
    b"abcdef",
    options=@PlatformCloudflare.R2PutOptions::make(
      content_type="application/octet-stream",
      cache_control="max-age=60",
    ),
  )
  match put_res {
    Success(m) => {
      assert_eq(m.etag, "etag-demo.bin")
      assert_eq(m.cache_control, Some("max-age=60"))
    }
    _ => fail("r2 put failed")
  }
  match
    r2.get(
      "demo.bin",
      options=@PlatformCloudflare.R2GetOptions::make(
        only_if=@PlatformCloudflare.R2Conditional::make(etag_matches="stale"),
      ),
    ) {
    Success(@PlatformCloudflare.R2GetResult::PreconditionFailed(meta)) =>
      assert_eq(meta.key, "demo.bin")
    other => fail("expected PreconditionFailed, got: " + Show::to_string(other))
  }
  match r2.get_stream("demo.bin") {
    Success(@PlatformCloudflare.R2StreamResult::Stream(m, stream)) => {
      assert_eq(m.key, "demo.bin")
      match stream.take(1).run_collect() {
        Success(chunks) => assert_eq(chunks.length(), 1)
        _ => fail("r2 stream take(1) failed")
      }
    }
    _ => fail("r2 get_stream failed")
  }
  let up = match r2.create_multipart_upload("mp.bin") {
    Success(u) => u
    _ => fail("create_multipart_upload failed")
  }
  let p1 = match up.upload_part(1, b"hello-") {
    Success(p) => p
    _ => fail("upload_part 1 failed")
  }
  let p2 = match up.upload_part(2, b"world") {
    Success(p) => p
    _ => fail("upload_part 2 failed")
  }
  let mp_meta = match up.complete([p1, p2]) {
    Success(m) => m
    _ => fail("complete multipart failed")
  }
  assert_eq(mp_meta.size, 11L)

  let kv = env.kv("CACHE")
  match
    kv.put_text(
      "short-ttl",
      "x",
      options=@PlatformCloudflare.KvPutOptions::make(expiration_ttl=10),
    ) {
    Failure(@PlatformCloudflare.KvError(_)) => ()
    other =>
      fail("expected KvError for TTL < 60, got: " + Show::to_string(other))
  }
  let store = kv.as_key_value_store()
  ignore(store.set_bytes("key1", b"val1"))
  match store.get_bytes("key1") {
    Success(Some(v)) => assert_eq(v, b"val1")
    _ => fail("kv store get failed")
  }
  let pre_remove_metrics = ffi_test_metrics_json()
  if !pre_remove_metrics.contains("\"kvGetCount\":1") {
    fail("unexpected pre_remove_metrics: " + pre_remove_metrics)
  }
  match store.remove("key1") {
    Success(true) => ()
    _ => fail("kv store remove failed")
  }
  let post_remove_metrics = ffi_test_metrics_json()
  if !post_remove_metrics.contains("\"kvGetCount\":1") {
    fail("unexpected post_remove_metrics: " + post_remove_metrics)
  }

  let backend = env.service("BACKEND")
  match backend.http_client().get("/health?x=1") {
    Success(resp) => {
      assert_eq(resp.status, 200)
      let sc = resp.headers.get("set-cookie").unwrap_or("")
      assert_true(sc.contains("a=1"))
      assert_true(sc.contains("b=2"))
    }
    _ => fail("service binding relative http_client failed")
  }

  let q = env.queue("JOBS")
  ignore(q.send(@json.Json::object(Map([("id", @json.Json::number(1.0))]))))
  ignore(q.send_bytes(b"bin-job"))

  let cache = @PlatformCloudflare.CfCache::default()
  ignore(
    cache.put("https://cache.test/1", @Http.HttpServerResponse::text("hit")),
  )
  match cache.match_url("https://cache.test/1") {
    Success(Some(hit)) => assert_eq(hit.status, 200)
    _ => fail("cache match failed")
  }

  let body_stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_array([
      b"chunk1:", b"chunk2",
    ],
  )
  let hdrs = @Http.Headers::from_input([
    ("x-colo", meta.colo.unwrap_or("none")),
    ("x-url", req.url),
  ])
  @Http.HttpServerResponse::stream(
    body_stream,
    status=200,
    headers=hdrs,
    content_type="text/plain",
  )
}

///|
async test "PlatformCloudflare workerd fetch streaming, D1, R2 get_stream/multipart, KV Persistence, ServiceBinding, Cache, and Queue" {
  test_install_mock_workerd_globals()
  let background_done : Ref[Bool] = { val: false, }
  @PlatformCloudflare.CfWorker::serve_fetch(
    global_name="__test_cf_fetch",
    max_body_bytes=32L,
    async fn(req, env, ctx, meta) noraise {
      if req.url.contains("/nocontent") {
        let empty_stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_array([],
        )
        return @Http.HttpServerResponse::stream(empty_stream, status=204)
      }
      run_js_workerd_checks(req, env, ctx, meta, background_done) catch {
        err => @Http.HttpServerResponse::text(err.to_string(), status=500)
      }
    },
  )
  let scheduled_cron : Ref[String] = { val: "", }
  @PlatformCloudflare.CfWorker::serve_scheduled(global_name="__test_cf_sched", async fn(
    ev,
    _env,
    _ctx,
  ) noraise {
    @async.sleep(0)
    scheduled_cron.val = ev.cron
    ev.no_retry()
  })
  let out = ffi_test_invoke_worker_fetch("__test_cf_fetch").wait() catch {
    err => fail(err.to_string())
  }
  assert_eq(out, "200|SJC|chunk1:chunk2")
  assert_eq(ffi_test_kv_put_get_store_count(), 2)
  let wu = ffi_test_flush_wait_until().wait() catch { _ => 0 }
  assert_eq(wu, 1)
  assert_true(background_done.val)
  let edge = ffi_test_worker_edge_cases("__test_cf_fetch", "__test_cf_sched").wait() catch {
    err => fail(err.to_string())
  }
  assert_eq(edge, "413|405|204|true")
  assert_eq(scheduled_cron.val, "*/5 * * * *")
  let metrics_after = ffi_test_metrics_json()
  assert_true(metrics_after.contains("\"r2ReaderCancelled\":true"))
  assert_true(metrics_after.contains("\"r2ReaderReleased\":true"))
  assert_true(metrics_after.contains("\"scheduledNoRetryCalled\":true"))
}

///|
async test "PlatformCloudflare CfAccess JWKS refresh, poison defense, cookie/service-token auth, and closed WS outcome" {
  let tokens_joined = ffi_test_access_rotation_setup().wait() catch {
    err => fail(err.to_string())
  }
  let parts : Array[String] = []
  for s in tokens_joined.split("|") {
    parts.push(s.to_owned())
  }
  let user_jwt = parts[0]
  let svc_jwt = parts[1]
  // Install stale JWKS in KV with wrong kid so KeyNotFound refresh triggers
  let env_holder : Ref[@PlatformCloudflare.CfEnv?] = { val: None, }
  @PlatformCloudflare.CfWorker::serve_fetch(
    global_name="__test_cf_access_env",
    async fn(_req, env, _ctx, _meta) noraise {
      @async.sleep(0)
      env_holder.val = Some(env)
      @Http.HttpServerResponse::text("ok")
    },
  )
  ignore(ffi_test_invoke_access_worker("__test_cf_access_env").wait())
  let env = env_holder.val.unwrap()
  let kv = env.kv("CACHE")
  let jwks_client = env.service("JWKS_SVC").http_client()
  let stale_jwks =
    #|{"keys":[{"kty":"EC","crv":"P-256","x":"f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU","y":"x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0","kid":"old-kid"}]}
  ignore(kv.put_text("jwks-rot", stale_jwks))
  let cfg = @PlatformCloudflare.CfAccessConfig::make(
    expected_issuer="https://team.cloudflareaccess.com",
    expected_audience="app-aud",
    jwks_url="https://jwks.local/certs",
    cache_kv=kv,
    cache_key="jwks-rot",
  )
  let cookie_headers = @Http.Headers::from_input([
    ("cookie", "CF_Authorization=" + user_jwt),
  ])
  // 1st attempt fetches invalid JSON -> must fail WITHOUT overwriting stale_jwks
  match
    @PlatformCloudflare.CfAccess::verify_request(
      cookie_headers,
      cfg,
      http_client=jwks_client,
    ) {
    Failure(@PlatformCloudflare.JwtError(_)) => ()
    other =>
      fail("expected poison JWKS rejection, got: " + Show::to_string(other))
  }
  assert_eq(
    match kv.get_text("jwks-rot") {
      Success(v) => v
      _ => None
    },
    Some(stale_jwks),
  )
  // 2nd attempt fetches valid rotated JWKS and succeeds via CF_Authorization cookie
  match
    @PlatformCloudflare.CfAccess::verify_request(
      cookie_headers,
      cfg,
      http_client=jwks_client,
    ) {
    Success(principal) => assert_eq(principal.email, "alice@example.test")
    other =>
      fail("expected rotated JWKS auth success, got: " + Show::to_string(other))
  }
  // Service token claim falls back to common_name when email is absent
  let svc_headers = @Http.Headers::from_input([
    ("cf-access-jwt-assertion", svc_jwt),
  ])
  match
    @PlatformCloudflare.CfAccess::verify_request(
      svc_headers,
      cfg,
      http_client=jwks_client,
    ) {
    Success(principal) => assert_eq(principal.email, "svc-token-01")
    other =>
      fail("expected service token common_name, got: " + Show::to_string(other))
  }
  let closed_ws = ffi_test_closed_ws()
  assert_true(
    closed_ws.send_text("hi")
    is Failure(@PlatformCloudflare.DurableObjectError(_)),
  )
  assert_true(
    closed_ws.close() is Failure(@PlatformCloudflare.DurableObjectError(_)),
  )
}

///|
extern "js" fn ffi_test_install_do_state_for_sql(id : Int32) -> Unit =
  #| (id) => {
  #|   let store = [];
  #|   const state = {
  #|     id: { toString: () => "deadbeef01", name: "room-sql" },
  #|     storage: {
  #|       sql: {
  #|         exec(query, ...params) {
  #|           if (query.includes("DUP_COLS")) {
  #|             return {
  #|               columnNames: ["id", "id"],
  #|               rowsWritten: 0,
  #|               raw() { return [[11, 22]][Symbol.iterator](); },
  #|             };
  #|           }
  #|           if (query.trimStart().toUpperCase().startsWith("INSERT")) {
  #|             store.push([params[0]]);
  #|             return { columnNames: [], rowsWritten: 1, raw() { return [][Symbol.iterator](); } };
  #|           }
  #|           return {
  #|             columnNames: ["v"],
  #|             rowsWritten: 0,
  #|             raw() { return store.slice()[Symbol.iterator](); },
  #|           };
  #|         },
  #|       },
  #|       async transaction(fn) {
  #|         const snap = store.slice();
  #|         let rolledBack = false;
  #|         const txn = { rollback() { rolledBack = true; } };
  #|         try {
  #|           const out = await fn(txn);
  #|           if (rolledBack) store = snap;
  #|           return out;
  #|         } catch (e) {
  #|           store = snap;
  #|           throw e;
  #|         }
  #|       },
  #|     },
  #|   };
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) {
  #|     globalThis.__mbtCfBridge = new Map();
  #|   }
  #|   globalThis.__mbtCfBridge.set(id, state);
  #| }

///|
async test "PlatformCloudflare CfDurableObjectState::sql_client supports async with_transaction and duplicate columns" {
  ffi_test_install_do_state_for_sql(610)
  let do_state = @PlatformCloudflare.CfDurableObjectState::from_handle_id(610)
  let sql_client = do_state.sql_client()
  match
    sql_client.with_transaction(async fn(tx) {
      tx
      .unsafe_("INSERT INTO events VALUES (?)", params=[
        @Sql.SqlValue::Text("committed"),
      ])
      .execute()
      .map(_ => ())
    }) {
    Success(_) => ()
    _ => fail("expected DO state sql_client with_transaction commit")
  }
  let abort_out : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql_client
    .sql()
    .with_transaction(async fn(tx) {
      let _ = tx
        .unsafe_("INSERT INTO events VALUES (?)", params=[
          @Sql.SqlValue::Text("aborted"),
        ])
        .execute()
      Failure(@Sql.SqlError::unknown("abort", operation="test"))
    })
  match abort_out {
    Failure(_) => ()
    _ => fail("expected DO state sql_client with_transaction rollback")
  }
  match sql_client.sql().unsafe_("SELECT v FROM events").raw() {
    Success(res) => {
      assert_eq(res.rows.length(), 1)
      assert_eq(res.rows[0].at(0), Some(@Sql.SqlValue::Text("committed")))
    }
    _ => fail("expected 1 committed row")
  }
  match
    sql_client.sql().unsafe_("SELECT 11 AS id, 22 AS id -- DUP_COLS").raw() {
    Success(res) => {
      assert_eq(res.rows.length(), 1)
      assert_eq(res.rows[0].length(), 2)
      assert_eq(res.rows[0].at(0), Some(@Sql.SqlValue::Int(11L)))
      assert_eq(res.rows[0].at(1), Some(@Sql.SqlValue::Int(22L)))
    }
    _ => fail("expected duplicate columns preserved via DO state sql_client")
  }
}

///|
extern "js" fn ffi_test_invoke_cookie_worker(
  global_name : String,
) -> @js_async.Promise[String] =
  #| async (globalName) => {
  #|   const handler = globalThis[globalName];
  #|   const req = new Request("https://worker.local/login", { method: "POST" });
  #|   const resp = await handler(req, {}, {});
  #|   const list = typeof resp.headers.getSetCookie === "function"
  #|     ? resp.headers.getSetCookie()
  #|     : [resp.headers.get("set-cookie") || ""];
  #|   return list.join("|");
  #| }

///|
async test "PlatformCloudflare CfWorker::serve_fetch emits multiple Set-Cookie headers from resp.cookies" {
  @PlatformCloudflare.CfWorker::serve_fetch(
    global_name="__test_cf_cookie_worker",
    async fn(_req, _env, _ctx, _meta) noraise {
      @async.sleep(0)
      let base = @Http.HttpServerResponse::text("ok")
      let with_sid = base.set_cookie(
        "sid",
        "tok123",
        options=@Http.CookieOptions::new(
          path="/",
          http_only=true,
          secure=true,
          same_site=@Http.SameSite::Lax,
        ),
      ) catch {
        _ => return @Http.HttpServerResponse::text("err", status=500)
      }
      with_sid.set_cookie(
        "csrf",
        "c456",
        options=@Http.CookieOptions::new(path="/", http_only=false),
      ) catch {
        _ => @Http.HttpServerResponse::text("err", status=500)
      }
    },
  )
  let cookies = ffi_test_invoke_cookie_worker("__test_cf_cookie_worker").wait() catch {
    err => fail(err.to_string())
  }
  assert_true(cookies.contains("sid=tok123"))
  assert_true(cookies.contains("csrf=c456"))
}
