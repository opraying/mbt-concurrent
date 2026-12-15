///|
extern "js" fn test_install_mock_workerd_globals() -> Unit =
  #| () => {
  #|   const kvMap = new Map();
  #|   const r2Map = new Map();
  #|   const cacheMap = new Map();
  #|   const queueSent = [];
  #|   const waitUntilList = [];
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
  #|     async list() {
  #|       return {
  #|         keys: Array.from(kvMap.keys()).map((name) => ({ name })),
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
  #|         httpEtag: "etag-" + key,
  #|         httpMetadata: opts && opts.httpMetadata ? opts.httpMetadata : { contentType: "application/octet-stream" },
  #|         customMetadata: (opts && opts.customMetadata) || {},
  #|         uploaded: new Date("2026-01-01T00:00:00Z"),
  #|       };
  #|       r2Map.set(key, { meta, bytes });
  #|       return meta;
  #|     },
  #|     async get(key) {
  #|       const rec = r2Map.get(key);
  #|       if (!rec) return null;
  #|       const bytes = rec.bytes;
  #|       return {
  #|         ...rec.meta,
  #|         body: new ReadableStream({
  #|           start(ctrl) {
  #|             ctrl.enqueue(bytes.slice(0, 3));
  #|             ctrl.enqueue(bytes.slice(3));
  #|             ctrl.close();
  #|           },
  #|         }),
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
  #|       return new Response(JSON.stringify({ service: "backend", url: req.url, method: req.method }), {
  #|         status: 200,
  #|         headers: { "content-type": "application/json" },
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
  #|   };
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
  let cp = env.config_provider()
  assert_eq(@Config.Config::string("ENV_NAME").load(cp), Ok("prod-edge"))

  let d1 = env.d1_client(name="DB")
  match
    d1.sql().unsafe_("SELECT ? AS x", params=[@Sql.SqlValue::Text("ok")]).raw() {
    Success(res) => assert_eq(res.rows.length(), 1)
    _ => fail("d1 query failed")
  }

  let r2 = env.r2("ARTIFACTS")
  ignore(r2.put("demo.bin", b"abcdef"))
  match r2.get_stream("demo.bin") {
    Success(Some((m, stream))) => {
      assert_eq(m.key, "demo.bin")
      match stream.run_collect() {
        Success(chunks) => assert_eq(chunks.length(), 2)
        _ => fail("r2 stream collect failed")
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
  let store = kv.as_key_value_store()
  ignore(store.set_bytes("key1", b"val1"))
  match store.get_bytes("key1") {
    Success(Some(v)) => assert_eq(v, b"val1")
    _ => fail("kv store get failed")
  }

  let backend = env.service("BACKEND")
  match backend.http_client().get("https://backend.internal/health") {
    Success(resp) => assert_eq(resp.status, 200)
    _ => fail("service binding http_client failed")
  }

  let q = env.queue("JOBS")
  ignore(q.send(@json.Json::object(Map([("id", @json.Json::number(1.0))]))))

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
  @PlatformCloudflare.CfWorker::serve_fetch(global_name="__test_cf_fetch", async fn(
    req,
    env,
    ctx,
    meta,
  ) noraise {
    run_js_workerd_checks(req, env, ctx, meta, background_done) catch {
      err => @Http.HttpServerResponse::text(err.to_string(), status=500)
    }
  })
  let out = ffi_test_invoke_worker_fetch("__test_cf_fetch").wait() catch {
    err => fail(err.to_string())
  }
  assert_eq(out, "200|SJC|chunk1:chunk2")
  assert_eq(ffi_test_kv_put_get_store_count(), 1)
  let wu = ffi_test_flush_wait_until().wait() catch { _ => 0 }
  assert_eq(wu, 1)
  assert_true(background_done.val)
}
