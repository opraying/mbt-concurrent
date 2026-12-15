///|
extern "js" fn ffi_extract_fetch_req(req : JsVal) -> @js_async.Promise[JsVal] =
  #| async (req) => {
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
  #|   if (method !== "GET" && method !== "HEAD" && req && typeof req.arrayBuffer === "function") {
  #|     const ab = await req.arrayBuffer();
  #|     body = new Uint8Array(ab);
  #|   }
  #|   return { method, url, hKeys, hVals, body, cf: (req && req.cf) || null };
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
  #|   for (let i = 0; i < hKeys.length; i++) {
  #|     headers.append(hKeys[i], hVals[i]);
  #|   }
  #|   return new Response(hasBody ? body : null, { status, headers });
  #| }

///|
extern "js" fn ffi_build_stream_response(
  status : Int32,
  h_keys : FixedArray[String],
  h_vals : FixedArray[String],
  start_pump : ((Bytes) -> Unit, () -> Unit, (String) -> Unit) -> Unit,
) -> JsVal =
  #| (status, hKeys, hVals, startPump) => {
  #|   const headers = new Headers();
  #|   for (let i = 0; i < hKeys.length; i++) {
  #|     headers.append(hKeys[i], hVals[i]);
  #|   }
  #|   const stream = new ReadableStream({
  #|     start(controller) {
  #|       startPump(
  #|         (chunk) => controller.enqueue(chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk)),
  #|         () => controller.close(),
  #|         (errMsg) => controller.error(new Error(String(errMsg || "stream error"))),
  #|       );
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
  #|     try {
  #|       return handler(rawReq, rawEnv, rawCtx);
  #|     } catch (err) {
  #|       return Promise.resolve(new Response(JSON.stringify({ ok: false, error: String((err && err.message) || err) }), {
  #|         status: 500,
  #|         headers: { "content-type": "application/json; charset=utf-8" },
  #|       }));
  #|     }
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
  headers : @Http.Headers,
) -> (FixedArray[String], FixedArray[String]) {
  let keys : Array[String] = []
  let vals : Array[String] = []
  for pair in headers.iter() {
    keys.push(pair.0)
    vals.push(pair.1)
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
#warnings("-unused_async")
fn response_to_web_js(resp : @Http.HttpServerResponse) -> JsVal {
  let (h_keys, h_vals) = split_wire_headers(resp.wire_headers())
  match resp.body {
    Empty => ffi_build_bytes_response(resp.status, h_keys, h_vals, false, b"")
    BytesBody(bytes, ..) => {
      let has_body = bytes.length() > 0 &&
        resp.status != 204 &&
        resp.status != 304
      ffi_build_bytes_response(resp.status, h_keys, h_vals, has_body, bytes)
    }
    StreamBody(stream, ..) =>
      ffi_build_stream_response(resp.status, h_keys, h_vals, fn(
        on_chunk,
        on_close,
        on_error,
      ) {
        ignore(
          @js_async.Promise::from_async(async fn() {
            match
              stream.run_for_each_while(async fn(chunk) noraise {
                on_chunk(chunk)
                Success(true)
              }) {
              Success(_) => on_close()
              Failure(err) | FailureWithCleanup(err, _) =>
                on_error(http_body_error_msg(err))
              Interrupted(_) | InterruptedWithCleanup(_, _) =>
                on_error("response stream interrupted")
              Defect(d) => on_error(d.to_string())
            }
          }),
        )
      })
  }
}

///|
fn raw_serve_fetch(
  global_name : String,
  handler : async (
    @Http.HttpServerRequest,
    CfEnv,
    CfExecutionContext,
    CfRequestMeta,
  ) -> @Http.HttpServerResponse noraise,
) -> Unit {
  ffi_install_fetch(global_name, fn(raw_req, raw_env, raw_ctx) {
    @js_async.Promise::from_async(async fn() {
      let parsed = ffi_extract_fetch_req(raw_req).wait() catch {
        err => return ffi_build_error_response(500, err.to_string())
      }
      let m_str = ffi_js_str(ffi_js_prop(parsed, "method"), "GET")
      let http_method = @Http.HttpMethod::parse(m_str).unwrap_or(
        @Http.HttpMethod::Get,
      )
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
  ffi_install_void_handler(global_name, fn(raw_event, raw_env, raw_ctx) {
    @js_async.Promise::from_async(async fn() {
      let event : CfScheduledEvent = {
        cron: ffi_js_str(ffi_js_prop(raw_event, "cron"), ""),
        scheduled_time_ms: ffi_js_double(
          ffi_js_prop(raw_event, "scheduledTime"),
          0.0,
        ).to_int64(),
        no_retry: ffi_js_bool(ffi_js_prop(raw_event, "noRetry")),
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
  ffi_install_void_handler(global_name, fn(raw_batch, raw_env, raw_ctx) {
    @js_async.Promise::from_async(async fn() {
      let batch = decode_message_batch(raw_batch)
      let env : CfEnv = { raw: ffi_raw_env_from_js(raw_env), }
      let ctx : CfExecutionContext = { raw: ffi_raw_ctx_from_js(raw_ctx), }
      handler(batch, env, ctx)
    })
  })
}
