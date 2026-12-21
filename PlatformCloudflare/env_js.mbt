///|
#external
priv type JsVal

///|
#external
priv type RawEnv

///|
#external
priv type RawCtx

///|
extern "js" fn ffi_js_prop(obj : JsVal, key : String) -> JsVal =
  #| (obj, key) => (obj != null && obj[key] !== undefined) ? obj[key] : null

///|
extern "js" fn ffi_js_is_nullish(v : JsVal) -> Bool =
  #| (v) => v === null || v === undefined

///|
extern "js" fn ffi_js_bool(v : JsVal) -> Bool =
  #| (v) => Boolean(v)

///|
extern "js" fn ffi_js_str(v : JsVal, fallback : String) -> String =
  #| (v, fb) => (v === null || v === undefined) ? fb : String(v)

///|
extern "js" fn ffi_js_opt_str(v : JsVal) -> String? =
  #| (v) => (v === null || v === undefined) ? undefined : String(v)

///|
extern "js" fn ffi_js_opt_int(v : JsVal) -> Int32? =
  #| (v) => (typeof v === "number" && Number.isFinite(v)) ? (v | 0) : undefined

///|
extern "js" fn ffi_js_double(v : JsVal, fallback : Double) -> Double =
  #| (v, fb) => (typeof v === "number" && Number.isFinite(v)) ? v : fb

///|
extern "js" fn ffi_js_int(v : JsVal, fallback : Int32) -> Int32 =
  #| (v, fb) => (typeof v === "number" && Number.isFinite(v)) ? (v | 0) : fb

///|
extern "js" fn ffi_js_array_len(arr : JsVal) -> Int32 =
  #| (arr) => Array.isArray(arr) ? arr.length : 0

///|
extern "js" fn ffi_js_array_get(arr : JsVal, idx : Int32) -> JsVal =
  #| (arr, idx) => (Array.isArray(arr) && idx >= 0 && idx < arr.length) ? arr[idx] : null

///|
extern "js" fn ffi_js_str_array(arr : JsVal) -> FixedArray[String] =
  #| (arr) => Array.isArray(arr) ? arr.map((x) => String(x)) : []

///|
extern "js" fn ffi_js_to_bytes(v : JsVal) -> Bytes =
  #| (v) => {
  #|   if (v instanceof Uint8Array) return new Uint8Array(v);
  #|   if (v instanceof ArrayBuffer) return new Uint8Array(v);
  #|   if (ArrayBuffer.isView(v)) return new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
  #|   return new Uint8Array(0);
  #| }

///|
extern "js" fn ffi_js_json_parse_stringify(v : JsVal) -> String? =
  #| (v) => {
  #|   if (v === undefined || v === null) return undefined;
  #|   try { return JSON.stringify(v); } catch { return undefined; }
  #| }

///|
extern "js" fn ffi_bridge_stash(val : JsVal) -> Int32 =
  #| (val) => {
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) {
  #|     globalThis.__mbtCfBridge = new Map();
  #|     globalThis.__mbtCfBridgeSeq = 0;
  #|   }
  #|   let next = ((globalThis.__mbtCfBridgeSeq || 0) + 1) & 0x7fffffff;
  #|   if (next === 0) next = 1;
  #|   globalThis.__mbtCfBridgeSeq = next;
  #|   globalThis.__mbtCfBridge.set(next, val);
  #|   return next;
  #| }

///|
extern "js" fn ffi_env_get_var(env : RawEnv, name : String) -> String? =
  #| (env, name) => {
  #|   if (!env || typeof env !== "object" || !Object.prototype.hasOwnProperty.call(env, name)) return undefined;
  #|   const v = env[name];
  #|   if (typeof v === "string") return v;
  #|   if (typeof v === "number" || typeof v === "boolean") return String(v);
  #|   return undefined;
  #| }

///|
extern "js" fn ffi_env_var_pairs(env : RawEnv) -> FixedArray[String] =
  #| (env) => {
  #|   if (!env || typeof env !== "object") return [];
  #|   const out = [];
  #|   for (const [k, v] of Object.entries(env)) {
  #|     if (typeof v === "string" || typeof v === "number" || typeof v === "boolean") {
  #|       out.push(k, String(v));
  #|     }
  #|   }
  #|   return out;
  #| }

///|
extern "js" fn ffi_env_get_binding_with_method(
  env : RawEnv,
  name : String,
  method_name : String,
) -> JsVal =
  #| (env, name, methodName) => {
  #|   if (!env || typeof env !== "object" || !Object.prototype.hasOwnProperty.call(env, name)) return null;
  #|   const b = env[name];
  #|   return (b && typeof b[methodName] === "function") ? b : null;
  #| }

///|
extern "js" fn ffi_ctx_wait_until(
  ctx : RawCtx,
  p : @js_async.Promise[Unit],
) -> Unit =
  #| (ctx, p) => {
  #|   if (ctx && typeof ctx.waitUntil === "function") {
  #|     ctx.waitUntil(p);
  #|   }
  #| }

///|
extern "js" fn ffi_ctx_pass_through(ctx : RawCtx) -> Unit =
  #| (ctx) => {
  #|   if (ctx && typeof ctx.passThroughOnException === "function") {
  #|     ctx.passThroughOnException();
  #|   }
  #| }

///|
extern "js" fn ffi_raw_env_from_js(v : JsVal) -> RawEnv =
  #| (v) => v

///|
extern "js" fn ffi_raw_ctx_from_js(v : JsVal) -> RawCtx =
  #| (v) => v

///|
fn js_json_opt(v : JsVal) -> @json.Json? {
  match ffi_js_json_parse_stringify(v) {
    Some(txt) => Some(@json.parse(txt)) catch { _ => None }
    None => None
  }
}

///|
fn raw_env_get_var(env : RawEnv, name : String) -> String? {
  ffi_env_get_var(env, name)
}

///|
fn raw_env_vars(env : RawEnv) -> Map[String, String] {
  let pairs = ffi_env_var_pairs(env)
  let out : Map[String, String] = Map([])
  let mut i = 0
  while i + 1 < pairs.length() {
    out[pairs[i]] = pairs[i + 1]
    i = i + 2
  }
  out
}

///|
fn raw_env_take_d1(
  env : RawEnv,
  name : String,
) -> @SqlD1.D1Handle raise CfError {
  let b = ffi_env_get_binding_with_method(env, name, "prepare")
  if ffi_js_is_nullish(b) {
    raise BindingNotFound(name~)
  }
  let id = ffi_bridge_stash(b)
  @SqlD1.D1Handle::from_handle_id(id)
}

///|
fn raw_ctx_wait_until(ctx : RawCtx, task : async () -> Unit noraise) -> Unit {
  let p = @js_async.Promise::from_async(async fn() { task() })
  ffi_ctx_wait_until(ctx, p)
}

///|
fn raw_ctx_pass_through(ctx : RawCtx) -> Unit {
  ffi_ctx_pass_through(ctx)
}

///|
/// Await a JS `Promise`, preserving MoonBit fiber cancellation as
/// `@Concurrent.Outcome::Interrupted` instead of turning `@async.Cancelled`
/// into a domain failure.
async fn[A, E] await_js_outcome(
  p : @js_async.Promise[A],
  cancel_msg : String,
  on_err : (Error) -> E,
) -> @Concurrent.Outcome[A, E] noraise {
  let ac = @js_async.AbortController()
  let res : Result[A, E]? = @async.handle_cancellation(() => {
    Ok(p.wait(abort_controller=ac))
  }) catch {
    err => Some(Err(on_err(err)))
  }
  match res {
    Some(Ok(v)) => Success(v)
    Some(Err(e)) => Failure(e)
    None => Interrupted(UserRequested(cancel_msg))
  }
}

///|
extern "js" fn ffi_silence_promise(p : @js_async.Promise[Unit]) -> Unit =
  #| (p) => {
  #|   if (p && typeof p.catch === "function") {
  #|     p.catch(() => {});
  #|   }
  #| }
