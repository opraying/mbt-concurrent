///|
#external
priv type RawQueue

///|
extern "js" fn ffi_jsval_to_queue(v : JsVal) -> RawQueue =
  #| (v) => v

///|
extern "js" fn ffi_queue_send(
  q : RawQueue,
  body_json : String,
  content_type : String,
  has_delay : Bool,
  delay_sec : Int32,
) -> @js_async.Promise[JsVal] =
  #| async (q, bodyJson, contentType, hasDelay, delaySec) => {
  #|   try {
  #|     const body = contentType === "text" ? JSON.parse(bodyJson) : JSON.parse(bodyJson);
  #|     const opts = { contentType };
  #|     if (hasDelay) opts.delaySeconds = delaySec;
  #|     await q.send(body, opts);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_queue_send_batch(
  q : RawQueue,
  bodies_json : FixedArray[String],
  content_types : FixedArray[String],
  has_delays : FixedArray[Bool],
  delays : FixedArray[Int32],
) -> @js_async.Promise[JsVal] =
  #| async (q, bodiesJson, contentTypes, hasDelays, delays) => {
  #|   try {
  #|     const batch = [];
  #|     for (let i = 0; i < bodiesJson.length; i++) {
  #|       const item = { body: JSON.parse(bodiesJson[i]), contentType: contentTypes[i] };
  #|       if (hasDelays[i]) item.delaySeconds = delays[i];
  #|       batch.push(item);
  #|     }
  #|     await q.sendBatch(batch);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_queue_msg_ack(msg : JsVal) -> Unit =
  #| (m) => { if (m && typeof m.ack === "function") m.ack(); }

///|
extern "js" fn ffi_queue_msg_retry(
  msg : JsVal,
  has_delay : Bool,
  delay : Int32,
) -> Unit =
  #| (m, hasDelay, delay) => {
  #|   if (m && typeof m.retry === "function") {
  #|     if (hasDelay) m.retry({ delaySeconds: delay });
  #|     else m.retry();
  #|   }
  #| }

///|
extern "js" fn ffi_queue_batch_ack_all(batch : JsVal) -> Unit =
  #| (b) => { if (b && typeof b.ackAll === "function") b.ackAll(); }

///|
extern "js" fn ffi_queue_batch_retry_all(
  batch : JsVal,
  has_delay : Bool,
  delay : Int32,
) -> Unit =
  #| (b, hasDelay, delay) => {
  #|   if (b && typeof b.retryAll === "function") {
  #|     if (hasDelay) b.retryAll({ delaySeconds: delay });
  #|     else b.retryAll();
  #|   }
  #| }

///|
extern "js" fn ffi_queue_msg_timestamp_ms(msg : JsVal) -> Double =
  #| (m) => (m && m.timestamp && typeof m.timestamp.getTime === "function") ? m.timestamp.getTime() : Number((m && m.timestamp) || 0)

///|
fn raw_env_get_queue(env : RawEnv, name : String) -> RawQueue raise CfError {
  let b = ffi_env_get_binding_with_method(env, name, "send")
  if ffi_js_is_nullish(b) {
    raise BindingNotFound(name~)
  }
  ffi_jsval_to_queue(b)
}

///|
async fn raw_queue_send(
  q : RawQueue,
  body : @json.Json,
  content_type : String,
  delay_seconds : Int32?,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let res = ffi_queue_send(
    q,
    body.stringify(),
    content_type,
    delay_seconds is Some(_),
    delay_seconds.unwrap_or(0),
  ).wait() catch {
    err => return Failure(QueueError(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      QueueError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "Queue send failed"),
      ),
    )
  }
  Success(())
}

///|
async fn raw_queue_send_batch(
  q : RawQueue,
  items : ArrayView[CfQueueSendItem],
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let n = items.length()
  let bodies = FixedArray::makei(n, i => items[i].body.stringify())
  let cts = FixedArray::makei(n, i => items[i].content_type)
  let has_d = FixedArray::makei(n, i => items[i].delay_seconds is Some(_))
  let ds = FixedArray::makei(n, i => items[i].delay_seconds.unwrap_or(0))
  let res = ffi_queue_send_batch(q, bodies, cts, has_d, ds).wait() catch {
    err => return Failure(QueueError(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      QueueError(
        message=ffi_js_str(ffi_js_prop(res, "error"), "Queue sendBatch failed"),
      ),
    )
  }
  Success(())
}

///|
fn decode_message_batch(raw_batch : JsVal) -> CfMessageBatch {
  let queue = ffi_js_str(ffi_js_prop(raw_batch, "queue"), "")
  let raw_msgs = ffi_js_prop(raw_batch, "messages")
  let n = ffi_js_array_len(raw_msgs)
  let msgs : Array[CfQueueMessage] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    let m = ffi_js_array_get(raw_msgs, i)
    let body_json = js_json_opt(ffi_js_prop(m, "body")).unwrap_or(@json.null)
    msgs.push({
      id: ffi_js_str(ffi_js_prop(m, "id"), ""),
      timestamp_ms: ffi_queue_msg_timestamp_ms(m).to_int64(),
      body_json,
      attempts: ffi_js_int(ffi_js_prop(m, "attempts"), 1),
      ack_fn: () => ffi_queue_msg_ack(m),
      retry_fn: delay => {
        ffi_queue_msg_retry(m, delay is Some(_), delay.unwrap_or(0))
      },
    })
  }
  {
    queue,
    messages: msgs,
    ack_all_fn: () => ffi_queue_batch_ack_all(raw_batch),
    retry_all_fn: delay => {
      ffi_queue_batch_retry_all(raw_batch, delay is Some(_), delay.unwrap_or(0))
    },
  }
}
