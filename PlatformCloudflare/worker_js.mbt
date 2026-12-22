///|
extern "js" fn ffi_extract_fetch_req(
  req : JsVal,
  max_bytes : Double,
) -> @js_async.Promise[JsVal] =
  #| async (req, maxBytes) => {
  #|   const method = String((req && req.method) || "GET").toUpperCase();
  #|   const url = String((req && req.url) || "/");
  #|   const hKeys = [];
  #|   const hVals = [];
  #|   if (req && req.headers && typeof req.headers.forEach === "function") {
  #|     req.headers.forEach((v, k) => {
  #|       hKeys.push(String(k));
  #|       hVals.push(String(v));
  #|     });
  #|   }
  #|   let body = new Uint8Array(0);
  #|   const wantsBody = method !== "GET" && method !== "HEAD" && method !== "OPTIONS" && method !== "TRACE";
  #|   if (wantsBody && req && req.headers && typeof req.headers.get === "function") {
  #|     const clRaw = req.headers.get("content-length");
  #|     if (clRaw != null) {
  #|       const clNum = Number(clRaw);
  #|       if (Number.isFinite(clNum) && clNum > maxBytes) {
  #|         return { ok: false, tooLarge: true };
  #|       }
  #|     }
  #|   }
  #|   if (wantsBody && req && req.body && typeof req.body.getReader === "function") {
  #|     const reader = req.body.getReader();
  #|     const chunks = [];
  #|     let total = 0;
  #|     try {
  #|       while (true) {
  #|         const { done, value } = await reader.read();
  #|         if (done) break;
  #|         const u8 = value instanceof Uint8Array ? value : new Uint8Array(value || 0);
  #|         total += u8.byteLength;
  #|         if (total > maxBytes) {
  #|           try { await reader.cancel(); } catch (_) {}
  #|           return { ok: false, tooLarge: true };
  #|         }
  #|         chunks.push(u8);
  #|       }
  #|       body = new Uint8Array(total);
  #|       let off = 0;
  #|       for (const c of chunks) {
  #|         body.set(c, off);
  #|         off += c.byteLength;
  #|       }
  #|     } finally {
  #|       try { reader.releaseLock(); } catch (_) {}
  #|     }
  #|   } else if (wantsBody && req && typeof req.arrayBuffer === "function") {
  #|     const ab = await req.arrayBuffer();
  #|     if (ab.byteLength > maxBytes) {
  #|       return { ok: false, tooLarge: true };
  #|     }
  #|     body = new Uint8Array(ab);
  #|   }
  #|   return { ok: true, method, url, hKeys, hVals, body, cf: (req && req.cf) || null };
  #| }

///|
extern "js" fn ffi_build_bytes_response(
  status : Int32,
  h_keys : FixedArray[String],
  h_vals : FixedArray[String],
  has_body : Bool,
  body : Bytes,
) -> JsVal =
  #| (status, hKeys, hVals, hasBody, body) => {
  #|   const headers = new Headers();
  #|   let ws = undefined;
  #|   for (let i = 0; i < hKeys.length; i++) {
  #|     const k = hKeys[i];
  #|     if (String(k).toLowerCase() === "x-mbt-cf-ws-bridge-id") {
  #|       if (status === 101) {
  #|         const token = String(hVals[i]);
  #|         const bridge = globalThis.__mbtCfWs101Bridge;
  #|         if (bridge instanceof Map && bridge.has(token)) {
  #|           const entry = bridge.get(token);
  #|           bridge.delete(token);
  #|           if (entry && entry.ws !== undefined) {
  #|             ws = entry.ws;
  #|           }
  #|         }
  #|       }
  #|       continue;
  #|     }
  #|     headers.append(k, hVals[i]);
  #|   }
  #|   if (status === 101 && ws !== undefined) {
  #|     return new Response(null, { status: 101, headers, webSocket: ws });
  #|   }
  #|   return new Response(hasBody ? body : null, { status, headers });
  #| }

///|
extern "js" fn ffi_build_stream_response(
  status : Int32,
  h_keys : FixedArray[String],
  h_vals : FixedArray[String],
  start_pump : (
    () -> @js_async.Promise[Bool],
    (Bytes) -> Bool,
    () -> Unit,
    (String) -> Unit,
    (() -> Unit) -> Unit,
  ) -> Unit,
) -> JsVal =
  #| (status, hKeys, hVals, startPump) => {
  #|   const headers = new Headers();
  #|   for (let i = 0; i < hKeys.length; i++) {
  #|     if (String(hKeys[i]).toLowerCase() === "x-mbt-cf-ws-bridge-id") continue;
  #|     headers.append(hKeys[i], hVals[i]);
  #|   }
  #|   const state = { cancelled: false, closed: false, controller: null, pullResolve: null, onCancel: null };
  #|   const registerCancel = (fn) => {
  #|     if (state.cancelled) {
  #|       try { fn(); } catch (_) {}
  #|     } else {
  #|       state.onCancel = fn;
  #|     }
  #|   };
  #|   const waitPull = () => new Promise((resolve) => {
  #|     if (state.cancelled || state.closed) { resolve(false); return; }
  #|     if (state.controller && (state.controller.desiredSize ?? 0) > 0) { resolve(true); return; }
  #|     state.pullResolve = resolve;
  #|   });
  #|   const enqueue = (chunk) => {
  #|     if (state.cancelled || state.closed || !state.controller) return false;
  #|     try {
  #|       state.controller.enqueue(chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk));
  #|       return true;
  #|     } catch (_) {
  #|       state.closed = true;
  #|       return false;
  #|     }
  #|   };
  #|   const close = () => {
  #|     if (!state.cancelled && !state.closed && state.controller) {
  #|       try { state.controller.close(); } catch (_) {}
  #|     }
  #|     state.closed = true;
  #|     if (state.pullResolve) { const r = state.pullResolve; state.pullResolve = null; r(false); }
  #|   };
  #|   const fail = (errMsg) => {
  #|     if (!state.cancelled && !state.closed && state.controller) {
  #|       try { state.controller.error(new Error(String(errMsg || "stream error"))); } catch (_) {}
  #|     }
  #|     state.closed = true;
  #|     if (state.pullResolve) { const r = state.pullResolve; state.pullResolve = null; r(false); }
  #|   };
  #|   const stream = new ReadableStream({
  #|     start(controller) {
  #|       state.controller = controller;
  #|       startPump(waitPull, enqueue, close, fail, registerCancel);
  #|     },
  #|     pull() {
  #|       if (state.pullResolve) {
  #|         const r = state.pullResolve;
  #|         state.pullResolve = null;
  #|         r(!state.cancelled && !state.closed);
  #|       }
  #|     },
  #|     cancel() {
  #|       state.cancelled = true;
  #|       state.closed = true;
  #|       if (state.pullResolve) {
  #|         const r = state.pullResolve;
  #|         state.pullResolve = null;
  #|         r(false);
  #|       }
  #|       if (state.onCancel) {
  #|         const fn = state.onCancel;
  #|         state.onCancel = null;
  #|         try { fn(); } catch (_) {}
  #|       }
  #|     },
  #|   });
  #|   return new Response(stream, { status, headers });
  #| }

///|
extern "js" fn ffi_build_error_response(status : Int32, msg : String) -> JsVal =
  #| (status, msg) => new Response(JSON.stringify({ ok: false, error: String(msg || "Internal Error") }), {
  #|   status,
  #|   headers: { "content-type": "application/json; charset=utf-8" },
  #| })

///|
extern "js" fn ffi_install_fetch(
  global_name : String,
  handler : (JsVal, JsVal, JsVal) -> @js_async.Promise[JsVal],
) -> Unit =
  #| (globalName, handler) => {
  #|   globalThis[globalName] = (rawReq, rawEnv, rawCtx) => {
  #|     return Promise.resolve()
  #|       .then(() => handler(rawReq, rawEnv, rawCtx))
  #|       .catch((err) => new Response(JSON.stringify({ ok: false, error: String((err && err.message) || err) }), {
  #|         status: 500,
  #|         headers: { "content-type": "application/json; charset=utf-8" },
  #|       }));
  #|   };
  #| }

///|
extern "js" fn ffi_install_void_handler(
  global_name : String,
  handler : (JsVal, JsVal, JsVal) -> @js_async.Promise[Unit],
) -> Unit =
  #| (globalName, handler) => {
  #|   globalThis[globalName] = (payload, rawEnv, rawCtx) => handler(payload, rawEnv, rawCtx);
  #| }

///|
fn extract_cf_meta(cf : JsVal) -> CfRequestMeta {
  if ffi_js_is_nullish(cf) {
    return CfRequestMeta::empty()
  }
  {
    colo: ffi_js_opt_str(ffi_js_prop(cf, "colo")),
    country: ffi_js_opt_str(ffi_js_prop(cf, "country")),
    asn: ffi_js_opt_int(ffi_js_prop(cf, "asn")),
    city: ffi_js_opt_str(ffi_js_prop(cf, "city")),
    region: ffi_js_opt_str(ffi_js_prop(cf, "region")),
    timezone: ffi_js_opt_str(ffi_js_prop(cf, "timezone")),
    http_protocol: ffi_js_opt_str(ffi_js_prop(cf, "httpProtocol")),
    tls_version: ffi_js_opt_str(ffi_js_prop(cf, "tlsVersion")),
  }
}

///|
fn build_headers_from_kv_arrays(
  h_keys : FixedArray[String],
  h_vals : FixedArray[String],
) -> @Http.Headers {
  let mut headers = @Http.Headers::empty()
  let len = if h_keys.length() < h_vals.length() {
    h_keys.length()
  } else {
    h_vals.length()
  }
  for i = 0; i < len; i = i + 1 {
    headers = headers.append(h_keys[i], h_vals[i])
  }
  headers
}

///|
fn split_wire_headers(
  resp : @Http.HttpServerResponse,
) -> (FixedArray[String], FixedArray[String]) {
  let keys : Array[String] = []
  let vals : Array[String] = []
  for pair in resp.wire_headers().iter() {
    keys.push(pair.0)
    vals.push(pair.1)
  }
  if !resp.cookies.is_empty() {
    let set_cookies = resp.cookies.to_set_cookie_headers() catch { _ => [] }
    for sc in set_cookies {
      keys.push("set-cookie")
      vals.push(sc)
    }
  }
  (FixedArray::from_array(keys), FixedArray::from_array(vals))
}

///|
fn http_body_error_msg(err : @Http.HttpBodyError) -> String {
  match err {
    JsonError(s) | DecodeError(s) | StreamError(s) => s
    TooLarge(n) => "body too large: " + n.to_string()
  }
}

///|
extern "js" fn ffi_scheduled_no_retry(raw_event : JsVal) -> Unit =
  #| (ev) => {
  #|   try {
  #|     if (ev && typeof ev.noRetry === "function") ev.noRetry();
  #|   } catch (_) {}
  #| }

///|
fn is_null_body_status(status : Int32) -> Bool {
  status == 101 || status == 204 || status == 205 || status == 304
}

///|
#warnings("-unused_async")
fn response_to_web_js(resp : @Http.HttpServerResponse) -> JsVal {
  let (h_keys, h_vals) = split_wire_headers(resp)
  if is_null_body_status(resp.status) {
    return ffi_build_bytes_response(resp.status, h_keys, h_vals, false, b"")
  }
  match resp.body {
    Empty => ffi_build_bytes_response(resp.status, h_keys, h_vals, false, b"")
    BytesBody(bytes, ..) =>
      ffi_build_bytes_response(
        resp.status,
        h_keys,
        h_vals,
        bytes.length() > 0,
        bytes,
      )
    StreamBody(stream, ..) =>
      ffi_build_stream_response(resp.status, h_keys, h_vals, fn(
        wait_pull,
        on_chunk,
        on_close,
        on_error,
        register_cancel,
      ) {
        let cancel_ref : Ref[(() -> Unit)?] = { val: None, }
        let cancelled_early : Ref[Bool] = { val: false, }
        register_cancel(fn() {
          cancelled_early.val = true
          match cancel_ref.val {
            Some(do_cancel) => do_cancel()
            None => ()
          }
        })
        let p = @js_async.Promise::from_async(async fn() {
          if cancelled_early.val {
            return
          }
          @async.with_task_group(group => {
            let pump = group.spawn(no_wait=true, allow_failure=true, () => {
              match
                stream.run_for_each_while(async fn(chunk) noraise {
                  let can_push = wait_pull().wait() catch { _ => false }
                  if !can_push {
                    return Success(false)
                  }
                  Success(on_chunk(chunk))
                }) {
                Success(_) => on_close()
                Failure(err) | FailureWithCleanup(err, _) =>
                  on_error(http_body_error_msg(err))
                Interrupted(_) | InterruptedWithCleanup(_, _) =>
                  if !cancelled_early.val {
                    on_error("response stream interrupted")
                  }
                Defect(d) => on_error(d.to_string())
              }
            })
            cancel_ref.val = Some(fn() { pump.cancel() })
            if cancelled_early.val {
              pump.cancel()
            }
            ignore(pump.wait()) catch {
              _ => ()
            }
            cancel_ref.val = None
          }) catch {
            _ => ()
          }
        })
        ffi_silence_promise(p)
      })
  }
}

///|
extern "js" fn ffi_install_workerd_microtask_bridge() -> Unit =
  #| () => {
  #|   const isWorkerd =
  #|     typeof WebSocketPair !== "undefined" ||
  #|     (typeof navigator !== "undefined" && navigator.userAgent === "Cloudflare-Workers");
  #|   if (!isWorkerd || globalThis.__mbtCfTimerShimInstalled) return;
  #|   globalThis.__mbtCfTimerShimInstalled = true;
  #|   const origSetTimeout = globalThis.setTimeout.bind(globalThis);
  #|   const origClearTimeout = globalThis.clearTimeout.bind(globalThis);
  #|   globalThis.setTimeout = (fn, ms, ...args) => {
  #|     if ((ms ?? 0) <= 0 && typeof fn === "function") {
  #|       const tok = { __mbtMicro: true, cancelled: false };
  #|       queueMicrotask(() => { if (!tok.cancelled) fn(...args); });
  #|       return tok;
  #|     }
  #|     return origSetTimeout(fn, ms, ...args);
  #|   };
  #|   globalThis.clearTimeout = (tok) => {
  #|     if (tok && tok.__mbtMicro) {
  #|       tok.cancelled = true;
  #|       return;
  #|     }
  #|     return origClearTimeout(tok);
  #|   };
  #| }

///|
fn raw_serve_fetch(
  global_name : String,
  max_body_bytes : Int64,
  handler : async (
    @Http.HttpServerRequest,
    CfEnv,
    CfExecutionContext,
    CfRequestMeta,
  ) -> @Http.HttpServerResponse noraise,
) -> Unit {
  ffi_install_workerd_microtask_bridge()
  let limit_f64 = max_body_bytes.to_double()
  ffi_install_fetch(global_name, fn(raw_req, raw_env, raw_ctx) {
    @js_async.Promise::from_async(async fn() {
      let parsed = ffi_extract_fetch_req(raw_req, limit_f64).wait() catch {
        err => return ffi_build_error_response(500, err.to_string())
      }
      if !ffi_js_bool(ffi_js_prop(parsed, "ok")) {
        if ffi_js_bool(ffi_js_prop(parsed, "tooLarge")) {
          return ffi_build_error_response(413, "Payload Too Large")
        }
        return ffi_build_error_response(400, "Bad Request")
      }
      let m_str = ffi_js_str(ffi_js_prop(parsed, "method"), "GET")
      let http_method = match @Http.HttpMethod::parse(m_str) {
        Some(m) => m
        None =>
          return ffi_build_error_response(405, "Method Not Allowed: " + m_str)
      }
      let url = ffi_js_str(ffi_js_prop(parsed, "url"), "/")
      let h_keys = ffi_js_str_array(ffi_js_prop(parsed, "hKeys"))
      let h_vals = ffi_js_str_array(ffi_js_prop(parsed, "hVals"))
      let headers = build_headers_from_kv_arrays(h_keys, h_vals)
      let body_bytes = ffi_js_to_bytes(ffi_js_prop(parsed, "body"))
      let ct = headers.get("content-type").unwrap_or("application/octet-stream")
      let body = if body_bytes.length() == 0 {
        @Http.HttpBody::empty()
      } else {
        @Http.HttpBody::raw(body_bytes, content_type=ct)
      }
      let server_req = @Http.HttpServerRequest::make(
        http_method,
        url,
        headers~,
        body~,
      )
      let meta = extract_cf_meta(ffi_js_prop(parsed, "cf"))
      let env : CfEnv = { raw: ffi_raw_env_from_js(raw_env), }
      let ctx : CfExecutionContext = { raw: ffi_raw_ctx_from_js(raw_ctx), }
      let resp = handler(server_req, env, ctx, meta)
      response_to_web_js(resp)
    })
  })
}

///|
fn raw_serve_scheduled(
  global_name : String,
  handler : async (CfScheduledEvent, CfEnv, CfExecutionContext) -> Unit noraise,
) -> Unit {
  ffi_install_workerd_microtask_bridge()
  ffi_install_void_handler(global_name, fn(raw_event, raw_env, raw_ctx) {
    @js_async.Promise::from_async(async fn() {
      let event : CfScheduledEvent = {
        cron: ffi_js_str(ffi_js_prop(raw_event, "cron"), ""),
        scheduled_time_ms: ffi_js_double(
          ffi_js_prop(raw_event, "scheduledTime"),
          0.0,
        ).to_int64(),
        no_retry_fn: () => ffi_scheduled_no_retry(raw_event),
      }
      let env : CfEnv = { raw: ffi_raw_env_from_js(raw_env), }
      let ctx : CfExecutionContext = { raw: ffi_raw_ctx_from_js(raw_ctx), }
      handler(event, env, ctx)
    })
  })
}

///|
fn raw_serve_queue(
  global_name : String,
  handler : async (CfMessageBatch, CfEnv, CfExecutionContext) -> Unit noraise,
) -> Unit {
  ffi_install_workerd_microtask_bridge()
  ffi_install_void_handler(global_name, fn(raw_batch, raw_env, raw_ctx) {
    @js_async.Promise::from_async(async fn() {
      let batch = decode_message_batch(raw_batch)
      let env : CfEnv = { raw: ffi_raw_env_from_js(raw_env), }
      let ctx : CfExecutionContext = { raw: ffi_raw_ctx_from_js(raw_ctx), }
      handler(batch, env, ctx)
    })
  })
}
