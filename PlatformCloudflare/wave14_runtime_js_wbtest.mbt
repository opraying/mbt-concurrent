///|
extern "js" fn ffi_w14_pending_kv_env() -> RawEnv =
  #| () => ({
  #|   PENDING_KV: {
  #|     get: () => new Promise(() => {}),
  #|     getWithMetadata: () => new Promise(() => {}),
  #|     put: () => new Promise(() => {}),
  #|     delete: () => new Promise(() => {}),
  #|     list: () => new Promise(() => {}),
  #|   },
  #| })

///|
extern "js" fn ffi_w14_cancel_web_stream(
  resp : JsVal,
) -> @js_async.Promise[Unit] =
  #| async (resp) => {
  #|   const reader = resp.body.getReader();
  #|   await reader.cancel("client disconnected");
  #| }

///|
extern "js" fn ffi_w14_ws_bridge_env() -> JsVal =
  #| () => {
  #|   const victimWs = { id: "victim-ws", closed: false, close() { this.closed = true; } };
  #|   let leakedToken = "";
  #|   const victimFetcher = {
  #|     async fetch() {
  #|       return {
  #|         status: 101,
  #|         headers: new Headers({ upgrade: "websocket" }),
  #|         webSocket: victimWs,
  #|         async arrayBuffer() { return new ArrayBuffer(0); },
  #|       };
  #|     },
  #|   };
  #|   const attackerFetcher = {
  #|     async fetch() {
  #|       const h = new Headers({ upgrade: "websocket" });
  #|       if (leakedToken) h.set("x-mbt-cf-ws-bridge-id", leakedToken);
  #|       return {
  #|         status: 101,
  #|         headers: h,
  #|         async arrayBuffer() { return new ArrayBuffer(0); },
  #|       };
  #|     },
  #|   };
  #|   return {
  #|     env: { VICTIM: victimFetcher, ATTACKER: attackerFetcher },
  #|     setLeakedToken(t) { leakedToken = t; },
  #|     victimWs,
  #|   };
  #| }

///|
extern "js" fn ffi_w14_set_leaked(fixture : JsVal, token : String) -> Unit =
  #| (f, t) => f.setLeakedToken(t)

///|
extern "js" fn ffi_w14_resp_ws_id(resp : JsVal) -> String =
  #| (r) => (r && r.webSocket && r.webSocket.id) ? String(r.webSocket.id) : ""

///|
extern "js" fn ffi_w14_resp_has_bridge_header(resp : JsVal) -> Bool =
  #| (r) => !!(r && r.headers && r.headers.has("x-mbt-cf-ws-bridge-id"))

///|
extern "js" fn ffi_w14_bridge_size() -> Int32 =
  #| () => (globalThis.__mbtCfWs101Bridge instanceof Map) ? globalThis.__mbtCfWs101Bridge.size : 0

///|
extern "js" fn ffi_w14_clear_bridge() -> Unit =
  #| () => { if (globalThis.__mbtCfWs101Bridge instanceof Map) globalThis.__mbtCfWs101Bridge.clear(); }

///|
extern "js" fn ffi_w14_jsval_to_raw_env(v : JsVal) -> RawEnv =
  #| (v) => v

///|
async test "wave14: CfKv JS Promise wait propagates cancellation as Interrupted" {
  let raw_env = ffi_w14_pending_kv_env()
  let kv = raw_env_get_kv(raw_env, "PENDING_KV")
  @async.with_task_group(group => {
    let t = group.spawn(no_wait=true, allow_failure=true, () => {
      raw_kv_get_text(kv, "k")
    })
    @async.pause()
    t.cancel()
    let out = t.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("outer cancelled"))
    }
    assert_true(out is Interrupted(_))
  })
}

///|
async test "wave14: StreamBody ReadableStream.cancel interrupts blocked MoonBit stream" {
  let pulled : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let finalized : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let src : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_async(() => {
      ignore(pulled.succeed(()))
      ignore(gate.wait())
      @Concurrent.Outcome::Success(b"never")
    },
  ).ensuring(() => ignore(finalized.succeed(())))
  let resp = @Http.HttpServerResponse::stream(src)
  let web_resp = response_to_web_js(resp)
  ignore(pulled.wait())
  ffi_w14_cancel_web_stream(web_resp).wait()
  ignore(finalized.wait())
  assert_true(finalized.is_done())
}

///|
extern "js" fn ffi_w14_with_cf_response_shim(f : () -> Unit) -> Unit =
  #| (f) => {
  #|   const OrigResponse = globalThis.Response;
  #|   class CfMockResponse {
  #|     constructor(body, init) {
  #|       this.body = body;
  #|       this.status = init && init.status != null ? init.status : 200;
  #|       this.headers = new Headers(init && init.headers ? init.headers : undefined);
  #|       this.webSocket = init && init.webSocket ? init.webSocket : null;
  #|     }
  #|   }
  #|   globalThis.Response = CfMockResponse;
  #|   try { f(); } finally { globalThis.Response = OrigResponse; }
  #| }

///|
async test "wave14: __mbtCfWs101Bridge isolates 101 WebSocket and strips forged headers" {
  ffi_w14_clear_bridge()
  let fixture = ffi_w14_ws_bridge_env()
  let env = ffi_w14_jsval_to_raw_env(ffi_js_prop(fixture, "env"))
  let victim = raw_env_get_fetcher(env, "VICTIM")
  let attacker = raw_env_get_fetcher(env, "ATTACKER")
  let req = @Http.HttpServerRequest::make(Get, "https://example.test/ws")
  let victim_resp = match
    raw_fetcher_forward_server_req(victim, "VICTIM", req) {
    Success(r) => r
    _ => fail("victim forward failed")
  }
  let token = victim_resp.headers.get("x-mbt-cf-ws-bridge-id").unwrap_or("")
  assert_true(token.length() >= 16)
  ffi_w14_set_leaked(fixture, token)
  let attacker_resp = match
    raw_fetcher_forward_server_req(attacker, "ATTACKER", req) {
    Success(r) => r
    _ => fail("attacker forward failed")
  }
  assert_true(attacker_resp.headers.get("x-mbt-cf-ws-bridge-id") is None)
  let mut attacker_ws_id = "unset"
  let mut attacker_has_hdr = true
  let mut victim_ws_id = ""
  let mut victim_has_hdr = true
  ffi_w14_with_cf_response_shim(() => {
    let attacker_web = response_to_web_js(attacker_resp)
    attacker_ws_id = ffi_w14_resp_ws_id(attacker_web)
    attacker_has_hdr = ffi_w14_resp_has_bridge_header(attacker_web)
    let victim_web = response_to_web_js(victim_resp)
    victim_ws_id = ffi_w14_resp_ws_id(victim_web)
    victim_has_hdr = ffi_w14_resp_has_bridge_header(victim_web)
  })
  assert_eq(attacker_ws_id, "")
  assert_false(attacker_has_hdr)
  assert_eq(victim_ws_id, "victim-ws")
  assert_false(victim_has_hdr)
  assert_eq(ffi_w14_bridge_size(), 0)
  assert_true(
    ffi_js_is_nullish(ffi_env_get_binding_with_method(env, "toString", "call")),
  )
}
