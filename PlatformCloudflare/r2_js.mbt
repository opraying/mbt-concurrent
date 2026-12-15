///|
#external
priv type RawR2Bucket

///|
#external
priv type RawR2Upload

///|
extern "js" fn ffi_jsval_to_r2(v : JsVal) -> RawR2Bucket =
  #| (v) => v

///|
extern "js" fn ffi_r2_get(
  bucket : RawR2Bucket,
  key : String,
  has_range : Bool,
  has_offset : Bool,
  offset : Double,
  has_length : Bool,
  length : Double,
  has_suffix : Bool,
  suffix : Double,
  etag_matches : String?,
  etag_not_matches : String?,
  has_before : Bool,
  before_ms : Double,
  has_after : Bool,
  after_ms : Double,
) -> @js_async.Promise[JsVal] =
  #| async (
  #|   bucket, key, hasRange, hasOffset, offset, hasLength, length, hasSuffix, suffix,
  #|   etagMatches, etagNotMatches, hasBefore, beforeMs, hasAfter, afterMs
  #| ) => {
  #|   try {
  #|     const opts = {};
  #|     if (hasRange) {
  #|       const r = {};
  #|       if (hasOffset) r.offset = offset;
  #|       if (hasLength) r.length = length;
  #|       if (hasSuffix) r.suffix = suffix;
  #|       opts.range = r;
  #|     }
  #|     if (etagMatches != null || etagNotMatches != null || hasBefore || hasAfter) {
  #|       const cond = {};
  #|       if (etagMatches != null) cond.etagMatches = etagMatches;
  #|       if (etagNotMatches != null) cond.etagDoesNotMatch = etagNotMatches;
  #|       if (hasBefore) cond.uploadedBefore = new Date(beforeMs);
  #|       if (hasAfter) cond.uploadedAfter = new Date(afterMs);
  #|       opts.onlyIf = cond;
  #|     }
  #|     const obj = await bucket.get(key, opts);
  #|     if (!obj) return { ok: true, found: false };
  #|     const ab = obj.body ? await obj.arrayBuffer() : new ArrayBuffer(0);
  #|     return {
  #|       ok: true,
  #|       found: true,
  #|       obj,
  #|       bytes: new Uint8Array(ab),
  #|     };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_get_stream(
  bucket : RawR2Bucket,
  key : String,
  has_range : Bool,
  has_offset : Bool,
  offset : Double,
  has_length : Bool,
  length : Double,
  has_suffix : Bool,
  suffix : Double,
) -> @js_async.Promise[JsVal] =
  #| async (bucket, key, hasRange, hasOffset, offset, hasLength, length, hasSuffix, suffix) => {
  #|   try {
  #|     const opts = {};
  #|     if (hasRange) {
  #|       const r = {};
  #|       if (hasOffset) r.offset = offset;
  #|       if (hasLength) r.length = length;
  #|       if (hasSuffix) r.suffix = suffix;
  #|       opts.range = r;
  #|     }
  #|     const obj = await bucket.get(key, opts);
  #|     if (!obj) return { ok: true, found: false };
  #|     const reader = obj.body && typeof obj.body.getReader === "function" ? obj.body.getReader() : null;
  #|     return { ok: true, found: true, obj, reader };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_stream_reader_read(
  reader : JsVal,
) -> @js_async.Promise[JsVal] =
  #| async (reader) => {
  #|   try {
  #|     if (!reader) return { ok: true, done: true };
  #|     const res = await reader.read();
  #|     if (!res || res.done) return { ok: true, done: true };
  #|     const val = res.value instanceof Uint8Array ? res.value : new Uint8Array(res.value || 0);
  #|     return { ok: true, done: false, value: val };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_head(
  bucket : RawR2Bucket,
  key : String,
) -> @js_async.Promise[JsVal] =
  #| async (bucket, key) => {
  #|   try {
  #|     const obj = await bucket.head(key);
  #|     if (!obj) return { ok: true, found: false };
  #|     return { ok: true, found: true, obj };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_put(
  bucket : RawR2Bucket,
  key : String,
  bytes : Bytes,
  content_type : String?,
  meta_keys : FixedArray[String],
  meta_vals : FixedArray[String],
) -> @js_async.Promise[JsVal] =
  #| async (bucket, key, bytes, contentType, metaKeys, metaVals) => {
  #|   try {
  #|     const opts = {};
  #|     if (contentType != null && contentType !== "") {
  #|       opts.httpMetadata = { contentType };
  #|     }
  #|     if (metaKeys.length > 0) {
  #|       const customMetadata = {};
  #|       for (let i = 0; i < metaKeys.length; i++) {
  #|         customMetadata[metaKeys[i]] = metaVals[i];
  #|       }
  #|       opts.customMetadata = customMetadata;
  #|     }
  #|     const obj = await bucket.put(key, bytes, opts);
  #|     return { ok: true, obj };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_delete(
  bucket : RawR2Bucket,
  keys : FixedArray[String],
) -> @js_async.Promise[JsVal] =
  #| async (bucket, keys) => {
  #|   try {
  #|     if (keys.length === 1) await bucket.delete(keys[0]);
  #|     else if (keys.length > 1) await bucket.delete(Array.from(keys));
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_list(
  bucket : RawR2Bucket,
  prefix : String?,
  delimiter : String?,
  cursor : String?,
  has_limit : Bool,
  limit : Int32,
) -> @js_async.Promise[JsVal] =
  #| async (bucket, prefix, delimiter, cursor, hasLimit, limit) => {
  #|   try {
  #|     const opts = {};
  #|     if (prefix != null) opts.prefix = prefix;
  #|     if (delimiter != null) opts.delimiter = delimiter;
  #|     if (cursor != null) opts.cursor = cursor;
  #|     if (hasLimit) opts.limit = limit;
  #|     const res = await bucket.list(opts);
  #|     return {
  #|       ok: true,
  #|       objects: Array.isArray(res && res.objects) ? res.objects : [],
  #|       truncated: Boolean(res && res.truncated),
  #|       cursor: (res && typeof res.cursor === "string") ? res.cursor : undefined,
  #|       delimitedPrefixes: Array.isArray(res && res.delimitedPrefixes) ? res.delimitedPrefixes.map(String) : [],
  #|     };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_create_multipart(
  bucket : RawR2Bucket,
  key : String,
  content_type : String?,
  meta_keys : FixedArray[String],
  meta_vals : FixedArray[String],
) -> @js_async.Promise[JsVal] =
  #| async (bucket, key, contentType, metaKeys, metaVals) => {
  #|   try {
  #|     const opts = {};
  #|     if (contentType != null && contentType !== "") opts.httpMetadata = { contentType };
  #|     if (metaKeys.length > 0) {
  #|       const customMetadata = {};
  #|       for (let i = 0; i < metaKeys.length; i++) customMetadata[metaKeys[i]] = metaVals[i];
  #|       opts.customMetadata = customMetadata;
  #|     }
  #|     const upload = await bucket.createMultipartUpload(key, opts);
  #|     return { ok: true, upload, key: String((upload && upload.key) || key), uploadId: String((upload && upload.uploadId) || "") };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_resume_multipart(
  bucket : RawR2Bucket,
  key : String,
  upload_id : String,
) -> RawR2Upload =
  #| (bucket, key, uploadId) => bucket.resumeMultipartUpload(key, uploadId)

///|
extern "js" fn ffi_jsval_to_r2_upload(v : JsVal) -> RawR2Upload =
  #| (v) => v

///|
extern "js" fn ffi_r2_upload_part(
  upload : RawR2Upload,
  part_number : Int32,
  bytes : Bytes,
) -> @js_async.Promise[JsVal] =
  #| async (upload, partNumber, bytes) => {
  #|   try {
  #|     const part = await upload.uploadPart(partNumber, bytes);
  #|     return { ok: true, partNumber: Number(part.partNumber || partNumber) | 0, etag: String(part.etag || "") };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_complete_multipart(
  upload : RawR2Upload,
  part_numbers : FixedArray[Int32],
  etags : FixedArray[String],
) -> @js_async.Promise[JsVal] =
  #| async (upload, partNumbers, etags) => {
  #|   try {
  #|     const parts = [];
  #|     for (let i = 0; i < partNumbers.length; i++) {
  #|       parts.push({ partNumber: partNumbers[i], etag: etags[i] });
  #|     }
  #|     const obj = await upload.complete(parts);
  #|     return { ok: true, obj };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_abort_multipart(
  upload : RawR2Upload,
) -> @js_async.Promise[JsVal] =
  #| async (upload) => {
  #|   try {
  #|     await upload.abort();
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: String((err && err.message) || err) };
  #|   }
  #| }

///|
extern "js" fn ffi_r2_meta_pairs(obj : JsVal) -> FixedArray[String] =
  #| (obj) => {
  #|   const cm = obj && obj.customMetadata;
  #|   if (!cm || typeof cm !== "object") return [];
  #|   const out = [];
  #|   for (const [k, v] of Object.entries(cm)) {
  #|     out.push(String(k), String(v));
  #|   }
  #|   return out;
  #| }

///|
extern "js" fn ffi_r2_uploaded_iso(obj : JsVal) -> String =
  #| (obj) => (obj && obj.uploaded && typeof obj.uploaded.toISOString === "function") ? obj.uploaded.toISOString() : ""

///|
fn raw_env_get_r2(env : RawEnv, name : String) -> RawR2Bucket raise CfError {
  let b = ffi_env_get_binding_with_method(env, name, "put")
  if ffi_js_is_nullish(b) {
    raise BindingNotFound(name~)
  }
  ffi_jsval_to_r2(b)
}

///|
fn decode_r2_meta(obj : JsVal, fallback_key : String) -> R2ObjectMeta {
  let http_meta = ffi_js_prop(obj, "httpMetadata")
  let ct = ffi_js_str(
    ffi_js_prop(http_meta, "contentType"),
    "application/octet-stream",
  )
  let etag_raw = ffi_js_opt_str(ffi_js_prop(obj, "httpEtag")).unwrap_or(
    ffi_js_str(ffi_js_prop(obj, "etag"), ""),
  )
  let pairs = ffi_r2_meta_pairs(obj)
  let custom_metadata : Array[(String, String)] = []
  let mut i = 0
  while i + 1 < pairs.length() {
    custom_metadata.push((pairs[i], pairs[i + 1]))
    i = i + 2
  }
  {
    key: ffi_js_str(ffi_js_prop(obj, "key"), fallback_key),
    size: ffi_js_double(ffi_js_prop(obj, "size"), 0.0).to_int64(),
    etag: etag_raw,
    content_type: ct,
    uploaded: ffi_r2_uploaded_iso(obj),
    custom_metadata,
  }
}

///|
fn range_parts(
  range : R2Range?,
) -> (Bool, Bool, Double, Bool, Double, Bool, Double) {
  match range {
    None => (false, false, 0.0, false, 0.0, false, 0.0)
    Some(r) =>
      (
        true,
        r.offset is Some(_),
        r.offset.map(x => x.to_double()).unwrap_or(0.0),
        r.length is Some(_),
        r.length.map(x => x.to_double()).unwrap_or(0.0),
        r.suffix is Some(_),
        r.suffix.map(x => x.to_double()).unwrap_or(0.0),
      )
  }
}

///|
async fn raw_r2_get(
  bucket : RawR2Bucket,
  key : String,
  options : R2GetOptions,
) -> @Concurrent.Outcome[R2ObjectBody?, CfError] noraise {
  let (hr, ho, o, hl, l, hs, s) = range_parts(options.range)
  let (em, enm, hb, bm, ha, am) = match options.only_if {
    None => (None, None, false, 0.0, false, 0.0)
    Some(c) =>
      (
        c.etag_matches,
        c.etag_does_not_match,
        c.uploaded_before_ms is Some(_),
        c.uploaded_before_ms.map(x => x.to_double()).unwrap_or(0.0),
        c.uploaded_after_ms is Some(_),
        c.uploaded_after_ms.map(x => x.to_double()).unwrap_or(0.0),
      )
  }
  let res = ffi_r2_get(
    bucket, key, hr, ho, o, hl, l, hs, s, em, enm, hb, bm, ha, am,
  ).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(message=ffi_js_str(ffi_js_prop(res, "error"), "R2 get failed")),
    )
  }
  if !ffi_js_bool(ffi_js_prop(res, "found")) {
    return Success(None)
  }
  let meta = decode_r2_meta(ffi_js_prop(res, "obj"), key)
  let body = ffi_js_to_bytes(ffi_js_prop(res, "bytes"))
  Success(Some({ meta, body, }))
}

///|
async fn raw_r2_get_stream(
  bucket : RawR2Bucket,
  key : String,
  options : R2GetOptions,
) -> @Concurrent.Outcome[
  (R2ObjectMeta, @Stream.Stream[Bytes, CfError])?,
  CfError,
] noraise {
  let (hr, ho, o, hl, l, hs, s) = range_parts(options.range)
  let res = ffi_r2_get_stream(bucket, key, hr, ho, o, hl, l, hs, s).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(
        message=ffi_js_str(ffi_js_prop(res, "error"), "R2 get_stream failed"),
      ),
    )
  }
  if !ffi_js_bool(ffi_js_prop(res, "found")) {
    return Success(None)
  }
  let meta = decode_r2_meta(ffi_js_prop(res, "obj"), key)
  let reader = ffi_js_prop(res, "reader")
  let stream : @Stream.Stream[Bytes, CfError] = @Stream.Stream::unfold_async(
    false,
    async fn(finished) noraise {
      if finished || ffi_js_is_nullish(reader) {
        return Success(None)
      }
      let chunk_res = ffi_stream_reader_read(reader).wait() catch {
        err => return Failure(R2Error(message=err.to_string()))
      }
      if !ffi_js_bool(ffi_js_prop(chunk_res, "ok")) {
        return Failure(
          R2Error(
            message=ffi_js_str(
              ffi_js_prop(chunk_res, "error"),
              "R2 stream read failed",
            ),
          ),
        )
      }
      if ffi_js_bool(ffi_js_prop(chunk_res, "done")) {
        Success(None)
      } else {
        let bytes = ffi_js_to_bytes(ffi_js_prop(chunk_res, "value"))
        Success(Some((bytes, false)))
      }
    },
  )
  Success(Some((meta, stream)))
}

///|
async fn raw_r2_head(
  bucket : RawR2Bucket,
  key : String,
) -> @Concurrent.Outcome[R2ObjectMeta?, CfError] noraise {
  let res = ffi_r2_head(bucket, key).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(message=ffi_js_str(ffi_js_prop(res, "error"), "R2 head failed")),
    )
  }
  if !ffi_js_bool(ffi_js_prop(res, "found")) {
    return Success(None)
  }
  Success(Some(decode_r2_meta(ffi_js_prop(res, "obj"), key)))
}

///|
fn split_meta_pairs(
  pairs : Array[(String, String)],
) -> (FixedArray[String], FixedArray[String]) {
  let keys : Array[String] = Array(capacity=pairs.length())
  let vals : Array[String] = Array(capacity=pairs.length())
  for p in pairs {
    keys.push(p.0)
    vals.push(p.1)
  }
  (FixedArray::from_array(keys), FixedArray::from_array(vals))
}

///|
async fn raw_r2_put(
  bucket : RawR2Bucket,
  key : String,
  data : Bytes,
  options : R2PutOptions,
) -> @Concurrent.Outcome[R2ObjectMeta, CfError] noraise {
  let (mk, mv) = split_meta_pairs(options.custom_metadata)
  let res = ffi_r2_put(bucket, key, data, options.content_type, mk, mv).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(message=ffi_js_str(ffi_js_prop(res, "error"), "R2 put failed")),
    )
  }
  Success(decode_r2_meta(ffi_js_prop(res, "obj"), key))
}

///|
async fn raw_r2_delete_many(
  bucket : RawR2Bucket,
  keys : ArrayView[String],
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let arr = FixedArray::from_iter(keys.iter())
  let res = ffi_r2_delete(bucket, arr).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(message=ffi_js_str(ffi_js_prop(res, "error"), "R2 delete failed")),
    )
  }
  Success(())
}

///|
async fn raw_r2_list(
  bucket : RawR2Bucket,
  options : R2ListOptions,
) -> @Concurrent.Outcome[R2ListResult, CfError] noraise {
  let res = ffi_r2_list(
    bucket,
    options.prefix,
    options.delimiter,
    options.cursor,
    options.limit is Some(_),
    options.limit.unwrap_or(100),
  ).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(message=ffi_js_str(ffi_js_prop(res, "error"), "R2 list failed")),
    )
  }
  let objs = ffi_js_prop(res, "objects")
  let n = ffi_js_array_len(objs)
  let out : Array[R2ObjectMeta] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    out.push(decode_r2_meta(ffi_js_array_get(objs, i), ""))
  }
  Success({
    objects: out,
    truncated: ffi_js_bool(ffi_js_prop(res, "truncated")),
    cursor: ffi_js_opt_str(ffi_js_prop(res, "cursor")),
    delimited_prefixes: Array::from_iter(
      ffi_js_str_array(ffi_js_prop(res, "delimitedPrefixes")).iter(),
    ),
  })
}

///|
async fn raw_r2_create_multipart(
  bucket : RawR2Bucket,
  key : String,
  options : R2PutOptions,
) -> @Concurrent.Outcome[R2MultipartUpload, CfError] noraise {
  let (mk, mv) = split_meta_pairs(options.custom_metadata)
  let res = ffi_r2_create_multipart(bucket, key, options.content_type, mk, mv).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(
        message=ffi_js_str(
          ffi_js_prop(res, "error"),
          "R2 createMultipartUpload failed",
        ),
      ),
    )
  }
  Success({
    raw: ffi_jsval_to_r2_upload(ffi_js_prop(res, "upload")),
    key: ffi_js_str(ffi_js_prop(res, "key"), key),
    upload_id: ffi_js_str(ffi_js_prop(res, "uploadId"), ""),
  })
}

///|
fn raw_r2_resume_multipart(
  bucket : RawR2Bucket,
  key : String,
  upload_id : String,
) -> R2MultipartUpload raise CfError {
  if upload_id.trim().is_empty() {
    raise R2Error(message="empty R2 multipart upload_id")
  }
  { raw: ffi_r2_resume_multipart(bucket, key, upload_id), key, upload_id, }
}

///|
async fn raw_r2_upload_part(
  upload : RawR2Upload,
  part_number : Int32,
  data : Bytes,
) -> @Concurrent.Outcome[R2UploadedPart, CfError] noraise {
  let res = ffi_r2_upload_part(upload, part_number, data).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(
        message=ffi_js_str(ffi_js_prop(res, "error"), "R2 uploadPart failed"),
      ),
    )
  }
  Success({
    part_number: ffi_js_int(ffi_js_prop(res, "partNumber"), part_number),
    etag: ffi_js_str(ffi_js_prop(res, "etag"), ""),
  })
}

///|
async fn raw_r2_complete_multipart(
  upload : RawR2Upload,
  parts : ArrayView[R2UploadedPart],
) -> @Concurrent.Outcome[R2ObjectMeta, CfError] noraise {
  let nums = FixedArray::makei(parts.length(), i => parts[i].part_number)
  let etags = FixedArray::makei(parts.length(), i => parts[i].etag)
  let res = ffi_r2_complete_multipart(upload, nums, etags).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(
        message=ffi_js_str(
          ffi_js_prop(res, "error"),
          "R2 complete multipart failed",
        ),
      ),
    )
  }
  Success(decode_r2_meta(ffi_js_prop(res, "obj"), ""))
}

///|
async fn raw_r2_abort_multipart(
  upload : RawR2Upload,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  let res = ffi_r2_abort_multipart(upload).wait() catch {
    err => return Failure(R2Error(message=err.to_string()))
  }
  if !ffi_js_bool(ffi_js_prop(res, "ok")) {
    return Failure(
      R2Error(
        message=ffi_js_str(
          ffi_js_prop(res, "error"),
          "R2 abort multipart failed",
        ),
      ),
    )
  }
  Success(())
}
