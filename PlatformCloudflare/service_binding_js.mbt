///|
#external
priv type RawFetcher

///|
extern "js" fn ffi_jsval_to_fetcher(v : JsVal) -> RawFetcher =
  #| (v) => v

///|
extern "js" fn ffi_fetcher_fetch(
  fetcher : RawFetcher,
  url : String,
  http_method : String,
  header_keys : FixedArray[String],
  header_vals : FixedArray[String],
  has_body : Bool,
  body : Bytes,
) -> @js_async.Promise[JsVal] =
  #| async (fetcher, url, method, hKeys, hVals, hasBody, body) => {
  #|   try {
  #|     const headers = new Headers();
  #|     for (let i = 0; i < hKeys.length; i++) {
  #|       headers.append(hKeys[i], hVals[i]);
  #|     }
  #|     const init = { method, headers };
  #|     if (hasBody && method !== "GET" && method !== "HEAD") {
  #|       init.body = body;
  #|     }
  #|     const req = new Request(url, init);
  #|     const resp = await fetcher.fetch(req);
  #|     const outKeys = [];
  #|     const outVals = [];
  #|     const hasGetSetCookie = resp.headers && typeof resp.headers.getSetCookie === "function";
  #|     if (resp.headers && typeof resp.headers.forEach === "function") {
  #|       resp.headers.forEach((v, k) => {
  #|         const lk = String(k).toLowerCase();
  #|         if (lk === "x-mbt-cf-ws-bridge-id") return;
  #|         if (hasGetSetCookie && lk === "set-cookie") return;
  #|         outKeys.push(String(k));
  #|         outVals.push(String(v));
  #|       });
  #|     }
  #|     if (hasGetSetCookie) {
  #|       for (const sc of resp.headers.getSetCookie()) {
  #|         outKeys.push("set-cookie");
  #|         outVals.push(String(sc));
  #|       }
  #|     }
  #|     const status = resp.status | 0;
  #|     if (status === 101) {
  #|       if (resp.webSocket) {
  #|         if (!(globalThis.__mbtCfWs101Bridge instanceof Map)) {
  #|           globalThis.__mbtCfWs101Bridge = new Map();
  #|         }
  #|         const bridge = globalThis.__mbtCfWs101Bridge;
  #|         const now = Date.now();
  #|         const maxAgeMs = 30000;
  #|         const maxEntries = 256;
  #|         for (const [k, entry] of bridge) {
  #|           if (!entry || (now - entry.ts) > maxAgeMs) {
  #|             bridge.delete(k);
  #|             try { if (entry && entry.ws && typeof entry.ws.close === "function") entry.ws.close(1001, "abandoned"); } catch (_) {}
  #|           }
  #|         }
  #|         while (bridge.size >= maxEntries) {
  #|           const oldestKey = bridge.keys().next().value;
  #|           const oldest = bridge.get(oldestKey);
  #|           bridge.delete(oldestKey);
  #|           try { if (oldest && oldest.ws && typeof oldest.ws.close === "function") oldest.ws.close(1001, "abandoned"); } catch (_) {}
  #|         }
  #|         let token = "";
  #|         if (typeof crypto !== "undefined" && typeof crypto.getRandomValues === "function") {
  #|           const rnd = new Uint8Array(16);
  #|           crypto.getRandomValues(rnd);
  #|           for (let i = 0; i < rnd.length; i++) {
  #|             token += rnd[i].toString(16).padStart(2, "0");
  #|           }
  #|         } else if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
  #|           token = crypto.randomUUID();
  #|         } else {
  #|           token = String(now) + "-" + Math.random().toString(36).slice(2) + "-" + Math.random().toString(36).slice(2);
  #|         }
  #|         bridge.set(token, { ws: resp.webSocket, ts: now });
  #|         outKeys.push("x-mbt-cf-ws-bridge-id");
  #|         outVals.push(token);
  #|       }
  #|       return {
  #|         ok: true,
  #|         status,
  #|         hKeys: outKeys,
  #|         hVals: outVals,
  #|         body: new Uint8Array(0),
  #|       };
  #|     }
  #|     const ab = (status === 204 || status === 205 || status === 304) ? new ArrayBuffer(0) : await resp.arrayBuffer();
  #|     return {
  #|       ok: true,
  #|       status: resp.status | 0,
  #|       hKeys: outKeys,
  #|       hVals: outVals,
  #|       body: new Uint8Array(ab),
  #|     };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
fn raw_env_get_fetcher(env : RawEnv, name : String) -> RawFetcher raise CfError {
  let b = ffi_env_get_binding_with_method(env, name, "fetch")
  if ffi_js_is_nullish(b) {
    raise BindingNotFound(name~)
  }
  ffi_jsval_to_fetcher(b)
}

///|
fn encode_headers_pairs(
  headers : @Http.Headers,
  content_type : String?,
) -> (FixedArray[String], FixedArray[String]) {
  let keys : Array[String] = []
  let vals : Array[String] = []
  for pair in headers.iter() {
    keys.push(pair.0)
    vals.push(pair.1)
  }
  match content_type {
    Some(ct) if !headers.has("content-type") => {
      keys.push("content-type")
      vals.push(ct)
    }
    _ => ()
  }
  (FixedArray::from_array(keys), FixedArray::from_array(vals))
}

///|
fn has_http_or_ws_scheme(u : String) -> Bool {
  u.has_prefix("http://") ||
  u.has_prefix("https://") ||
  u.has_prefix("ws://") ||
  u.has_prefix("wss://")
}

///|
async fn raw_fetcher_http_request(
  fetcher : RawFetcher,
  req : @Http.HttpClientRequest,
) -> @Concurrent.Outcome[@Http.HttpClientResponse, @Http.HttpClientError] noraise {
  let raw_target = req.to_url().to_string() catch { _ => req.url_string() }
  let target_url = if has_http_or_ws_scheme(raw_target) {
    raw_target
  } else if raw_target.has_prefix("/") {
    "http://service.local" + raw_target
  } else {
    "http://service.local/" + raw_target
  }
  let body_bytes = match req.body.to_bytes() {
    Success(b) => b
    Failure(err) | FailureWithCleanup(err, _) =>
      return Failure(
        @Http.HttpClientError::EncodeError(
          method_=req.http_method,
          url=target_url,
          description=http_body_error_msg(err),
        ),
      )
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) =>
      return Failure(
        @Http.HttpClientError::TransportError(
          method_=req.http_method,
          url=target_url,
          description=d.to_string(),
        ),
      )
  }
  let (h_keys, h_vals) = encode_headers_pairs(
    req.headers,
    req.body.content_type(),
  )
  let has_body = req.http_method.has_body() && body_bytes.length() > 0
  let res = match
    await_js_outcome(
      ffi_fetcher_fetch(
        fetcher,
        target_url,
        req.http_method.to_string(),
        h_keys,
        h_vals,
        has_body,
        body_bytes,
      ),
      "CfFetcher::fetch cancelled",
      err => {
        @Http.HttpClientError::TransportError(
          method_=req.http_method,
          url=target_url,
          description=err.to_string(),
        )
      },
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    let msg = ffi_js_str(
      ffi_js_prop(res, "error"),
      "Service binding fetch failed",
    )
    return Failure(
      @Http.HttpClientError::TransportError(
        method_=req.http_method,
        url=target_url,
        description=msg,
      ),
    )
  }
  let status = ffi_js_int(ffi_js_prop(res, "status"), 200)
  let out_headers = build_headers_from_kv_arrays(
    ffi_js_str_array(ffi_js_prop(res, "hKeys")),
    ffi_js_str_array(ffi_js_prop(res, "hVals")),
  )
  let out_bytes = ffi_js_to_bytes(ffi_js_prop(res, "body"))
  let out_ct = out_headers
    .get("content-type")
    .unwrap_or("application/octet-stream")
  let resp_body = if out_bytes.length() == 0 {
    @Http.HttpBody::empty()
  } else {
    @Http.HttpBody::raw(out_bytes, content_type=out_ct)
  }
  Success(
    @Http.HttpClientResponse::make(
      req,
      status,
      headers=out_headers,
      body=resp_body,
    ),
  )
}

///|
async fn raw_fetcher_forward_server_req(
  fetcher : RawFetcher,
  binding_name : String,
  req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, CfError] noraise {
  let body_bytes = match req.bytes() {
    Success(b) => b
    Failure(err) | FailureWithCleanup(err, _) =>
      return Failure(HttpError(message=Show::to_string(err)))
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Failure(HttpError(message=d.to_string()))
  }
  let (h_keys, h_vals) = encode_headers_pairs(
    req.headers,
    req.headers.get("content-type"),
  )
  let target_url = if has_http_or_ws_scheme(req.url) {
    req.url
  } else if req.url.has_prefix("/") {
    "http://assets.local" + req.url
  } else {
    "http://assets.local/" + req.url
  }
  let has_body = req.http_method.has_body() && body_bytes.length() > 0
  let res = match
    await_js_outcome(
      ffi_fetcher_fetch(
        fetcher,
        target_url,
        req.http_method.to_string(),
        h_keys,
        h_vals,
        has_body,
        body_bytes,
      ),
      "CfFetcher::forward cancelled",
      err => BindingError(binding=binding_name, message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      BindingError(
        binding=binding_name,
        message=ffi_js_str(ffi_js_prop(res, "error"), "fetcher forward failed"),
      ),
    )
  }
  let status = ffi_js_int(ffi_js_prop(res, "status"), 200)
  let out_headers = build_headers_from_kv_arrays(
    ffi_js_str_array(ffi_js_prop(res, "hKeys")),
    ffi_js_str_array(ffi_js_prop(res, "hVals")),
  )
  let out_bytes = ffi_js_to_bytes(ffi_js_prop(res, "body"))
  let ct = out_headers.get("content-type").unwrap_or("application/octet-stream")
  if out_bytes.length() == 0 {
    Success(@Http.HttpServerResponse::empty(status~, headers=out_headers))
  } else {
    Success(
      @Http.HttpServerResponse::raw(
        out_bytes,
        status~,
        headers=out_headers,
        content_type=ct,
      ),
    )
  }
}
