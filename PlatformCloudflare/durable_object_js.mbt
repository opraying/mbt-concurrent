///|
#external
priv type RawDoId

///|
#external
priv type RawDoNamespace

///|
#external
priv type RawDoStub

///|
#external
priv type RawDoState

///|
#external
priv type RawWs

///|
extern "js" fn ffi_jsval_to_do_ns(v : JsVal) -> RawDoNamespace =
  #| (v) => v

///|
extern "js" fn ffi_jsval_to_do_id(v : JsVal) -> RawDoId =
  #| (v) => v

///|
extern "js" fn ffi_jsval_to_do_stub(v : JsVal) -> RawDoStub =
  #| (v) => v

///|
extern "js" fn ffi_do_id_from_name(ns : RawDoNamespace, name : String) -> JsVal =
  #| (ns, name) => {
  #|   try {
  #|     const id = ns.idFromName(name);
  #|     return { ok: true, id, hex: String(id.toString()), name: id.name ?? name };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_id_from_string(
  ns : RawDoNamespace,
  hex : String,
) -> JsVal =
  #| (ns, hex) => {
  #|   try {
  #|     const id = ns.idFromString(hex);
  #|     return { ok: true, id, hex: String(id.toString()), name: id.name ?? null };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_new_unique_id(ns : RawDoNamespace) -> JsVal =
  #| (ns) => {
  #|   try {
  #|     const id = ns.newUniqueId();
  #|     return { ok: true, id, hex: String(id.toString()), name: null };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_get_stub(ns : RawDoNamespace, id : RawDoId) -> JsVal =
  #| (ns, id) => {
  #|   try {
  #|     return { ok: true, stub: ns.get(id) };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_stub_as_fetcher(stub : RawDoStub) -> RawFetcher =
  #| (s) => s

///|
extern "js" fn ffi_take_do_state_bridge(id : Int32) -> RawDoState =
  #| (id) => {
  #|   const b = globalThis.__mbtCfBridge;
  #|   if (!(b instanceof Map)) return null;
  #|   const v = b.get(id) ?? null;
  #|   b.delete(id);
  #|   return v;
  #| }

///|
extern "js" fn ffi_take_ws_bridge(id : Int32) -> RawWs =
  #| (id) => {
  #|   const b = globalThis.__mbtCfBridge;
  #|   if (!(b instanceof Map)) return null;
  #|   const v = b.get(id) ?? null;
  #|   b.delete(id);
  #|   return v;
  #| }

///|
extern "js" fn ffi_do_state_id(state : RawDoState) -> JsVal =
  #| (state) => (state && state.id) ? { ok: true, id: state.id, hex: String(state.id.toString()), name: state.id.name ?? null } : { ok: false, error: "Invalid DurableObjectState" }

///|
extern "js" fn ffi_do_state_sql(state : RawDoState) -> JsVal =
  #| (state) => (state && state.storage && state.storage.sql) ? state.storage : null

///|
extern "js" fn ffi_do_get_alarm(state : RawDoState) -> @js_async.Promise[JsVal] =
  #| async (state) => {
  #|   try {
  #|     const v = await state.storage.getAlarm();
  #|     return { ok: true, hasAlarm: v !== null && v !== undefined, value: v ?? 0 };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_set_alarm(
  state : RawDoState,
  ms : Double,
) -> @js_async.Promise[JsVal] =
  #| async (state, ms) => {
  #|   try {
  #|     await state.storage.setAlarm(ms);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_delete_alarm(
  state : RawDoState,
) -> @js_async.Promise[JsVal] =
  #| async (state) => {
  #|   try {
  #|     await state.storage.deleteAlarm();
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_accept_ws(
  state : RawDoState,
  ws : RawWs,
  tags : FixedArray[String],
) -> JsVal =
  #| (state, ws, tags) => {
  #|   try {
  #|     if (tags.length > 0) state.acceptWebSocket(ws, Array.from(tags));
  #|     else state.acceptWebSocket(ws);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_do_get_websockets(
  state : RawDoState,
  tag : String?,
) -> JsVal =
  #| (state, tag) => {
  #|   try {
  #|     if (!state || typeof state.getWebSockets !== "function") return [];
  #|     return tag != null ? state.getWebSockets(tag) : state.getWebSockets();
  #|   } catch {
  #|     return [];
  #|   }
  #| }

///|
extern "js" fn ffi_jsval_to_ws(v : JsVal) -> RawWs =
  #| (v) => v

///|
extern "js" fn ffi_ws_send_text(ws : RawWs, text : String) -> JsVal =
  #| (ws, text) => {
  #|   try {
  #|     if (!ws || typeof ws.send !== "function") {
  #|       return { ok: false, error: "WebSocket send unavailable" };
  #|     }
  #|     ws.send(text);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_ws_send_bytes(ws : RawWs, data : Bytes) -> JsVal =
  #| (ws, data) => {
  #|   try {
  #|     if (!ws || typeof ws.send !== "function") {
  #|       return { ok: false, error: "WebSocket send unavailable" };
  #|     }
  #|     ws.send(data);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_ws_close(ws : RawWs, code : Int32, reason : String) -> JsVal =
  #| (ws, code, reason) => {
  #|   try {
  #|     if (!ws || typeof ws.close !== "function") {
  #|       return { ok: false, error: "WebSocket close unavailable" };
  #|     }
  #|     ws.close(code, reason);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_ws_serialize_attachment(
  ws : RawWs,
  json_text : String,
) -> JsVal =
  #| (ws, txt) => {
  #|   try {
  #|     ws.serializeAttachment(JSON.parse(txt));
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_ws_deserialize_attachment(ws : RawWs) -> JsVal =
  #| (ws) => (ws && typeof ws.deserializeAttachment === "function") ? ws.deserializeAttachment() : null

///|
fn raw_env_get_do_namespace(
  env : RawEnv,
  name : String,
) -> RawDoNamespace raise CfError {
  let b = ffi_env_get_binding_with_method(env, name, "idFromName")
  if ffi_js_is_nullish(b) {
    raise BindingNotFound(name~)
  }
  ffi_jsval_to_do_ns(b)
}

///|
fn decode_do_id_res(res : JsVal) -> CfDurableObjectId raise CfError {
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    raise DurableObjectError(
      message=ffi_js_str(ffi_js_prop(res, "error"), "DurableObjectId error"),
    )
  }
  {
    raw: ffi_jsval_to_do_id(ffi_js_prop(res, "id")),
    hex: ffi_js_str(ffi_js_prop(res, "hex"), ""),
    name: ffi_js_opt_str(ffi_js_prop(res, "name")),
  }
}

///|
fn raw_do_id_from_name(
  ns : RawDoNamespace,
  name : String,
) -> CfDurableObjectId raise CfError {
  decode_do_id_res(ffi_do_id_from_name(ns, name))
}

///|
fn raw_do_id_from_string(
  ns : RawDoNamespace,
  hex : String,
) -> CfDurableObjectId raise CfError {
  decode_do_id_res(ffi_do_id_from_string(ns, hex))
}

///|
fn raw_do_new_unique_id(ns : RawDoNamespace) -> CfDurableObjectId raise CfError {
  decode_do_id_res(ffi_do_new_unique_id(ns))
}

///|
fn raw_do_get_stub(
  ns : RawDoNamespace,
  id : CfDurableObjectId,
) -> RawDoStub raise CfError {
  let res = ffi_do_get_stub(ns, id.raw)
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    raise DurableObjectError(
      message=ffi_js_str(ffi_js_prop(res, "error"), "DO get stub failed"),
    )
  }
  ffi_jsval_to_do_stub(ffi_js_prop(res, "stub"))
}

///|
async fn raw_do_stub_http_request(
  stub : RawDoStub,
  req : @Http.HttpClientRequest,
) -> @Concurrent.Outcome[@Http.HttpClientResponse, @Http.HttpClientError] noraise {
  raw_fetcher_http_request(ffi_do_stub_as_fetcher(stub), req)
}

///|
async fn raw_do_stub_fetch(
  stub : RawDoStub,
  req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, CfError] noraise {
  raw_fetcher_forward_server_req(
    ffi_do_stub_as_fetcher(stub),
    "DurableObjectStub",
    req,
  )
}

///|
fn raw_do_state_take_bridge(id : Int32) -> RawDoState {
  ffi_take_do_state_bridge(id)
}

///|
fn raw_do_state_id(state : RawDoState) -> CfDurableObjectId raise CfError {
  decode_do_id_res(ffi_do_state_id(state))
}

///|
fn raw_do_state_sql(state : RawDoState) -> @SqlD1.DoSqliteHandle raise CfError {
  let sql = ffi_do_state_sql(state)
  if ffi_js_is_nullish(sql) {
    raise DurableObjectError(
      message="Durable Object state has no storage.sql binding",
    )
  }
  @SqlD1.DoSqliteHandle::from_handle_id(ffi_bridge_stash(sql))
}

///|
async fn raw_do_get_alarm(
  state : RawDoState,
) -> @Concurrent.Outcome[Int64?, CfError] noraise {
  let res = match
    await_js_outcome(
      ffi_do_get_alarm(state),
      "CfDoState::get_alarm cancelled",
      err => DurableObjectError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      DurableObjectError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "DO getAlarm failed"),
      ),
    )
  }
  if ffi_js_bool(ffi_js_prop(res, "hasAlarm")) {
    Success(Some(ffi_js_double(ffi_js_prop(res, "value"), 0.0).to_int64()))
  } else {
    Success(None)
  }
}

///|
async fn raw_do_set_alarm(
  state : RawDoState,
  ms : Int64,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let res = match
    await_js_outcome(
      ffi_do_set_alarm(state, ms.to_double()),
      "CfDoState::set_alarm cancelled",
      err => DurableObjectError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      DurableObjectError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "DO setAlarm failed"),
      ),
    )
  }
  Success(())
}

///|
async fn raw_do_delete_alarm(
  state : RawDoState,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let res = match
    await_js_outcome(
      ffi_do_delete_alarm(state),
      "CfDoState::delete_alarm cancelled",
      err => DurableObjectError(message=err.to_string()),
    ) {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) => return Failure(e)
    Interrupted(r) | InterruptedWithCleanup(r, _) => return Interrupted(r)
    Defect(d) => return Defect(d)
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      DurableObjectError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "DO deleteAlarm failed"),
      ),
    )
  }
  Success(())
}

///|
fn raw_do_accept_ws(
  state : RawDoState,
  ws : RawWs,
  tags : ArrayView[String],
) -> Unit raise CfError {
  let res = ffi_do_accept_ws(state, ws, FixedArray::from_iter(tags.iter()))
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    raise DurableObjectError(
      message=ffi_js_str(ffi_js_prop(res, "error"), "acceptWebSocket failed"),
    )
  }
}

///|
fn raw_do_get_websockets(state : RawDoState, tag : String?) -> Array[RawWs] {
  let arr = ffi_do_get_websockets(state, tag)
  let n = ffi_js_array_len(arr)
  let out : Array[RawWs] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    out.push(ffi_jsval_to_ws(ffi_js_array_get(arr, i)))
  }
  out
}

///|
fn raw_ws_take_bridge(id : Int32) -> RawWs {
  ffi_take_ws_bridge(id)
}

///|
fn raw_ws_send_text(
  ws : RawWs,
  text : String,
) -> @Concurrent.Outcome[Unit, CfError] {
  let res = ffi_ws_send_text(ws, text)
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    Failure(
      DurableObjectError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "WebSocket send failed"),
      ),
    )
  } else {
    Success(())
  }
}

///|
fn raw_ws_send_bytes(
  ws : RawWs,
  data : Bytes,
) -> @Concurrent.Outcome[Unit, CfError] {
  let res = ffi_ws_send_bytes(ws, data)
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    Failure(
      DurableObjectError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "WebSocket send failed"),
      ),
    )
  } else {
    Success(())
  }
}

///|
fn raw_ws_close(
  ws : RawWs,
  code : Int32,
  reason : String,
) -> @Concurrent.Outcome[Unit, CfError] {
  let res = ffi_ws_close(ws, code, reason)
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    Failure(
      DurableObjectError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "WebSocket close failed"),
      ),
    )
  } else {
    Success(())
  }
}

///|
fn raw_ws_serialize_attachment(
  ws : RawWs,
  value : @json.Json,
) -> Unit raise CfError {
  let res = ffi_ws_serialize_attachment(ws, value.stringify())
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    raise DurableObjectError(
      message=ffi_js_str(
        ffi_js_prop(res, "error"),
        "serializeAttachment failed",
      ),
    )
  }
}

///|
fn raw_ws_deserialize_attachment(ws : RawWs) -> @json.Json? {
  js_json_opt(ffi_ws_deserialize_attachment(ws))
}
