///|
#external
priv type RawKv

///|
extern "js" fn ffi_jsval_to_kv(v : JsVal) -> RawKv =
  #| (v) => v

///|
extern "js" fn ffi_kv_get_text(
  kv : RawKv,
  key : String,
) -> @js_async.Promise[JsVal] =
  #| async (kv, key) => {
  #|   try {
  #|     const val = await kv.get(key, "text");
  #|     return { ok: true, found: val !== null && val !== undefined, value: val ?? "" };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_kv_get_bytes(
  kv : RawKv,
  key : String,
) -> @js_async.Promise[JsVal] =
  #| async (kv, key) => {
  #|   try {
  #|     const ab = await kv.get(key, "arrayBuffer");
  #|     if (ab === null || ab === undefined) return { ok: true, found: false };
  #|     return { ok: true, found: true, bytes: new Uint8Array(ab) };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_kv_get_with_metadata(
  kv : RawKv,
  key : String,
) -> @js_async.Promise[JsVal] =
  #| async (kv, key) => {
  #|   try {
  #|     const res = await kv.getWithMetadata(key, "text");
  #|     const val = res ? res.value : null;
  #|     const meta = res ? res.metadata : null;
  #|     return { ok: true, found: val !== null && val !== undefined, value: val ?? "", metadata: meta };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_kv_put_text(
  kv : RawKv,
  key : String,
  value : String,
  has_exp : Bool,
  expiration : Double,
  has_ttl : Bool,
  ttl : Int32,
  metadata_json : String?,
) -> @js_async.Promise[JsVal] =
  #| async (kv, key, value, hasExp, expiration, hasTtl, ttl, metadataJson) => {
  #|   try {
  #|     const opts = {};
  #|     if (hasExp) opts.expiration = expiration;
  #|     if (hasTtl) opts.expirationTtl = ttl;
  #|     if (metadataJson != null) opts.metadata = JSON.parse(metadataJson);
  #|     await kv.put(key, value, opts);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_kv_put_bytes(
  kv : RawKv,
  key : String,
  value : Bytes,
  has_exp : Bool,
  expiration : Double,
  has_ttl : Bool,
  ttl : Int32,
  metadata_json : String?,
) -> @js_async.Promise[JsVal] =
  #| async (kv, key, value, hasExp, expiration, hasTtl, ttl, metadataJson) => {
  #|   try {
  #|     const opts = {};
  #|     if (hasExp) opts.expiration = expiration;
  #|     if (hasTtl) opts.expirationTtl = ttl;
  #|     if (metadataJson != null) opts.metadata = JSON.parse(metadataJson);
  #|     await kv.put(key, value, opts);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_kv_delete(
  kv : RawKv,
  key : String,
) -> @js_async.Promise[JsVal] =
  #| async (kv, key) => {
  #|   try {
  #|     await kv.delete(key);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_kv_list(
  kv : RawKv,
  prefix : String?,
  has_limit : Bool,
  limit : Int32,
  cursor : String?,
) -> @js_async.Promise[JsVal] =
  #| async (kv, prefix, hasLimit, limit, cursor) => {
  #|   try {
  #|     const opts = {};
  #|     if (prefix != null) opts.prefix = prefix;
  #|     if (hasLimit) opts.limit = limit;
  #|     if (cursor != null) opts.cursor = cursor;
  #|     const res = await kv.list(opts);
  #|     return {
  #|       ok: true,
  #|       keys: Array.isArray(res && res.keys) ? res.keys : [],
  #|       listComplete: Boolean(res && res.list_complete),
  #|       cursor: (res && typeof res.cursor === "string") ? res.cursor : undefined,
  #|     };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
fn raw_env_get_kv(env : RawEnv, name : String) -> RawKv raise CfError {
  let b = ffi_env_get_binding_with_method(env, name, "getWithMetadata")
  if ffi_js_is_nullish(b) {
    raise BindingNotFound(name~)
  }
  ffi_jsval_to_kv(b)
}

///|
async fn raw_kv_get_text(
  kv : RawKv,
  key : String,
) -> @Concurrent.Outcome[String?, CfError] noraise {
  let res = match
    await_js_outcome(ffi_kv_get_text(kv, key), "CfKv::get_text cancelled", err => {
      KvError(message=err.to_string())
    }) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      KvError(message=ffi_js_str(ffi_js_prop(res, "error"), "KV get failed")),
    )
  }
  if !ffi_js_bool(ffi_js_prop(res, "found")) {
    Success(None)
  } else {
    Success(Some(ffi_js_str(ffi_js_prop(res, "value"), "")))
  }
}

///|
async fn raw_kv_get_bytes(
  kv : RawKv,
  key : String,
) -> @Concurrent.Outcome[Bytes?, CfError] noraise {
  let res = match
    await_js_outcome(ffi_kv_get_bytes(kv, key), "CfKv::get_bytes cancelled", err => {
      KvError(message=err.to_string())
    }) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      KvError(message=ffi_js_str(ffi_js_prop(res, "error"), "KV get failed")),
    )
  }
  if !ffi_js_bool(ffi_js_prop(res, "found")) {
    Success(None)
  } else {
    Success(Some(ffi_js_to_bytes(ffi_js_prop(res, "bytes"))))
  }
}

///|
async fn raw_kv_get_with_metadata(
  kv : RawKv,
  key : String,
) -> @Concurrent.Outcome[KvValueWithMetadata[String], CfError] noraise {
  let res = match
    await_js_outcome(
      ffi_kv_get_with_metadata(kv, key),
      "CfKv::get_with_metadata cancelled",
      err => KvError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      KvError(
        message=ffi_js_str(
          ffi_js_prop(res, "error"),
          "KV getWithMetadata failed",
        ),
      ),
    )
  }
  let value = if ffi_js_bool(ffi_js_prop(res, "found")) {
    Some(ffi_js_str(ffi_js_prop(res, "value"), ""))
  } else {
    None
  }
  let metadata = js_json_opt(ffi_js_prop(res, "metadata"))
  Success({ value, metadata, })
}

///|
async fn raw_kv_put_text(
  kv : RawKv,
  key : String,
  value : String,
  options : KvPutOptions,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let meta_json = options.metadata.map(j => j.stringify())
  let res = match
    await_js_outcome(
      ffi_kv_put_text(
        kv,
        key,
        value,
        options.expiration is Some(_),
        options.expiration.map(x => x.to_double()).unwrap_or(0.0),
        options.expiration_ttl is Some(_),
        options.expiration_ttl.unwrap_or(0),
        meta_json,
      ),
      "CfKv::put_text cancelled",
      err => KvError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      KvError(message=ffi_js_str(ffi_js_prop(res, "error"), "KV put failed")),
    )
  }
  Success(())
}

///|
async fn raw_kv_put_bytes(
  kv : RawKv,
  key : String,
  value : Bytes,
  options : KvPutOptions,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let meta_json = options.metadata.map(j => j.stringify())
  let res = match
    await_js_outcome(
      ffi_kv_put_bytes(
        kv,
        key,
        value,
        options.expiration is Some(_),
        options.expiration.map(x => x.to_double()).unwrap_or(0.0),
        options.expiration_ttl is Some(_),
        options.expiration_ttl.unwrap_or(0),
        meta_json,
      ),
      "CfKv::put_bytes cancelled",
      err => KvError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      KvError(message=ffi_js_str(ffi_js_prop(res, "error"), "KV put failed")),
    )
  }
  Success(())
}

///|
async fn raw_kv_delete(
  kv : RawKv,
  key : String,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let res = match
    await_js_outcome(ffi_kv_delete(kv, key), "CfKv::delete cancelled", err => {
      KvError(message=err.to_string())
    }) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      KvError(message=ffi_js_str(ffi_js_prop(res, "error"), "KV delete failed")),
    )
  }
  Success(())
}

///|
async fn raw_kv_list(
  kv : RawKv,
  options : KvListOptions,
) -> @Concurrent.Outcome[KvListResult, CfError] noraise {
  let res = match
    await_js_outcome(
      ffi_kv_list(
        kv,
        options.prefix,
        options.limit is Some(_),
        options.limit.unwrap_or(1000),
        options.cursor,
      ),
      "CfKv::list cancelled",
      err => KvError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      KvError(message=ffi_js_str(ffi_js_prop(res, "error"), "KV list failed")),
    )
  }
  let arr = ffi_js_prop(res, "keys")
  let n = ffi_js_array_len(arr)
  let keys : Array[KvKeyInfo] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    let item = ffi_js_array_get(arr, i)
    let exp_val = ffi_js_prop(item, "expiration")
    let exp = if ffi_js_is_nullish(exp_val) {
      None
    } else {
      Some(ffi_js_double(exp_val, 0.0).to_int64())
    }
    keys.push({
      name: ffi_js_str(ffi_js_prop(item, "name"), ""),
      expiration: exp,
      metadata: js_json_opt(ffi_js_prop(item, "metadata")),
    })
  }
  Success({
    keys,
    list_complete: ffi_js_bool(ffi_js_prop(res, "listComplete")),
    cursor: ffi_js_opt_str(ffi_js_prop(res, "cursor")),
  })
}
