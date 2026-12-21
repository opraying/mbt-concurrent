///|
#external
priv type RawCache

///|
extern "js" fn ffi_cache_default() -> JsVal =
  #| () => (typeof caches !== "undefined" && caches && caches.default) ? caches.default : null

///|
extern "js" fn ffi_jsval_to_cache(v : JsVal) -> RawCache =
  #| (v) => v

///|
extern "js" fn ffi_cache_open(name : String) -> @js_async.Promise[JsVal] =
  #| async (name) => {
  #|   try {
  #|     if (typeof caches === "undefined" || !caches || typeof caches.open !== "function") {
  #|       return { ok: false, error: "Cache API unavailable" };
  #|     }
  #|     const cache = await caches.open(name);
  #|     return { ok: true, cache };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_cache_match(
  cache : RawCache,
  url : String,
  ignore_method : Bool,
) -> @js_async.Promise[JsVal] =
  #| async (cache, url, ignoreMethod) => {
  #|   try {
  #|     const resp = await cache.match(url, ignoreMethod ? { ignoreMethod: true } : undefined);
  #|     if (!resp) return { ok: true, found: false };
  #|     const hKeys = [];
  #|     const hVals = [];
  #|     resp.headers.forEach((v, k) => { hKeys.push(String(k)); hVals.push(String(v)); });
  #|     const ab = await resp.arrayBuffer();
  #|     return { ok: true, found: true, status: resp.status | 0, hKeys, hVals, body: new Uint8Array(ab) };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_cache_put(
  cache : RawCache,
  url : String,
  web_resp : JsVal,
) -> @js_async.Promise[JsVal] =
  #| async (cache, url, resp) => {
  #|   try {
  #|     await cache.put(url, resp);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_cache_delete(
  cache : RawCache,
  url : String,
) -> @js_async.Promise[JsVal] =
  #| async (cache, url) => {
  #|   try {
  #|     const deleted = await cache.delete(url);
  #|     return { ok: true, deleted: Boolean(deleted) };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
fn raw_cache_default() -> RawCache raise CfError {
  let c = ffi_cache_default()
  if ffi_js_is_nullish(c) {
    raise CacheError(message="caches.default is unavailable in this runtime")
  }
  ffi_jsval_to_cache(c)
}

///|
async fn raw_cache_open(
  name : String,
) -> @Concurrent.Outcome[RawCache, CfError] noraise {
  let res = match
    await_js_outcome(ffi_cache_open(name), "CfCache::open cancelled", err => {
      CacheError(message=err.to_string())
    }) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      CacheError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "caches.open failed"),
      ),
    )
  }
  Success(ffi_jsval_to_cache(ffi_js_prop(res, "cache")))
}

///|
fn check_cache_url(url : String) -> CfError? {
  if url.has_prefix("http://") || url.has_prefix("https://") {
    None
  } else {
    Some(CacheError(message="CfCache requires absolute http(s):// URL: " + url))
  }
}

///|
async fn raw_cache_match(
  cache : RawCache,
  url : String,
  ignore_method : Bool,
) -> @Concurrent.Outcome[@Http.HttpServerResponse?, CfError] noraise {
  match check_cache_url(url) {
    Some(e) => return Failure(e)
    None => ()
  }
  let res = match
    await_js_outcome(
      ffi_cache_match(cache, url, ignore_method),
      "CfCache::match_ cancelled",
      err => CacheError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      CacheError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "cache.match failed"),
      ),
    )
  }
  if !ffi_js_bool(ffi_js_prop(res, "found")) {
    return Success(None)
  }
  let status = ffi_js_int(ffi_js_prop(res, "status"), 200)
  let headers = build_headers_from_kv_arrays(
    ffi_js_str_array(ffi_js_prop(res, "hKeys")),
    ffi_js_str_array(ffi_js_prop(res, "hVals")),
  )
  let bytes = ffi_js_to_bytes(ffi_js_prop(res, "body"))
  let ct = headers.get("content-type").unwrap_or("application/octet-stream")
  let resp = if bytes.length() == 0 {
    @Http.HttpServerResponse::empty(status~, headers~)
  } else {
    @Http.HttpServerResponse::raw(bytes, status~, headers~, content_type=ct)
  }
  Success(Some(resp))
}

///|
async fn raw_cache_put(
  cache : RawCache,
  url : String,
  response : @Http.HttpServerResponse,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  match check_cache_url(url) {
    Some(e) => return Failure(e)
    None => ()
  }
  let web_resp = response_to_web_js(response)
  let res = match
    await_js_outcome(
      ffi_cache_put(cache, url, web_resp),
      "CfCache::put cancelled",
      err => CacheError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      CacheError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "cache.put failed"),
      ),
    )
  }
  Success(())
}

///|
async fn raw_cache_delete(
  cache : RawCache,
  url : String,
) -> @Concurrent.Outcome[Bool, CfError] noraise {
  match check_cache_url(url) {
    Some(e) => return Failure(e)
    None => ()
  }
  let res = match
    await_js_outcome(
      ffi_cache_delete(cache, url),
      "CfCache::delete cancelled",
      err => CacheError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      CacheError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "cache.delete failed"),
      ),
    )
  }
  Success(ffi_js_bool(ffi_js_prop(res, "deleted")))
}
