///|
#external
priv type JsVal

///|
extern "js" fn ffi_js_is_num(v : JsVal) -> Bool =
  #| (v) => typeof v === "number" && Number.isFinite(v)

///|
extern "js" fn ffi_js_to_int32(v : JsVal) -> Int32 =
  #| (v) => (v | 0)

///|
#external
priv type RawD1

///|
extern "js" fn ffi_take_bridge(id : Int32) -> RawD1 =
  #| (id) => {
  #|   const b = globalThis.__mbtCfBridge;
  #|   if (!(b instanceof Map)) return null;
  #|   const v = b.get(id) ?? null;
  #|   b.delete(id);
  #|   return v;
  #| }

///|
extern "js" fn ffi_is_truthy(v : RawD1) -> Bool =
  #| (v) => Boolean(v && typeof v.prepare === "function")

///|
extern "js" fn ffi_js_null() -> JsVal =
  #| () => null

///|
extern "js" fn ffi_js_number(v : Double) -> JsVal =
  #| (v) => Number.isFinite(v) ? v : null

///|
extern "js" fn ffi_js_int(v : Int32) -> JsVal =
  #| (v) => v

///|
extern "js" fn ffi_js_string(v : String) -> JsVal =
  #| (v) => v

///|
extern "js" fn ffi_js_bytes(v : Bytes) -> JsVal =
  #| (v) => v instanceof Uint8Array ? v : new Uint8Array(v)

///|
extern "js" fn ffi_js_prop(obj : JsVal, key : String) -> JsVal =
  #| (obj, key) => (obj != null && typeof obj === "object" && Object.prototype.hasOwnProperty.call(obj, key) && obj[key] !== undefined) ? obj[key] : null

///|
extern "js" fn ffi_js_bool(val : JsVal) -> Bool =
  #| (val) => Boolean(val)

///|
extern "js" fn ffi_js_str(val : JsVal, fallback : String) -> String =
  #| (val, fb) => (val === null || val === undefined) ? fb : String(val)

///|
extern "js" fn ffi_js_opt_str(val : JsVal) -> String? =
  #| (val) => (val === null || val === undefined) ? undefined : String(val)

///|
extern "js" fn ffi_js_array_len(arr : JsVal) -> Int32 =
  #| (arr) => Array.isArray(arr) ? arr.length : 0

///|
extern "js" fn ffi_js_array_get(arr : JsVal, idx : Int32) -> JsVal =
  #| (arr, idx) => (Array.isArray(arr) && idx >= 0 && idx < arr.length) ? arr[idx] : null

///|
extern "js" fn ffi_js_object_keys(obj : JsVal) -> FixedArray[String] =
  #| (obj) => (obj && typeof obj === "object") ? Object.keys(obj) : []

///|
extern "js" fn ffi_js_string_array(val : JsVal) -> FixedArray[String] =
  #| (val) => Array.isArray(val) ? val.map((x) => String(x)) : []

///|
extern "js" fn ffi_js_changes(meta : JsVal) -> Double =
  #| (meta) => {
  #|   if (!meta || typeof meta !== "object") return 0;
  #|   if (typeof meta.changes === "number") return meta.changes;
  #|   if (typeof meta.rows_written === "number") return meta.rows_written;
  #|   return 0;
  #| }

///|
extern "js" fn ffi_classify_js_value(val : JsVal) -> Int32 =
  #| (val) => {
  #|   if (val === null || val === undefined) return 0;
  #|   if (typeof val === "boolean") return 1;
  #|   if (typeof val === "number") return Number.isSafeInteger(val) && Number.isSafeInteger(val) ? 2 : 3;
  #|   if (typeof val === "bigint") return 4;
  #|   if (typeof val === "string") return 5;
  #|   if (val instanceof ArrayBuffer || ArrayBuffer.isView(val) || Array.isArray(val)) return 6;
  #|   return 7;
  #| }

///|
extern "js" fn ffi_val_to_double(val : JsVal) -> Double =
  #| (val) => Number(val)

///|
extern "js" fn ffi_val_to_bytes(val : JsVal) -> Bytes =
  #| (val) => {
  #|   if (val instanceof Uint8Array) return new Uint8Array(val);
  #|   if (val instanceof ArrayBuffer) return new Uint8Array(val);
  #|   if (ArrayBuffer.isView(val)) return new Uint8Array(val.buffer, val.byteOffset, val.byteLength);
  #|   if (Array.isArray(val)) return new Uint8Array(val);
  #|   return new Uint8Array();
  #| }

///|
extern "js" fn ffi_json_stringify(val : JsVal) -> String =
  #| (val) => { try { return JSON.stringify(val); } catch { return String(val); } }

///|
extern "js" fn ffi_d1_execute_promise(
  db : RawD1,
  sql : String,
  params : FixedArray[JsVal],
) -> @js_async.Promise[JsVal] =
  #| async (db, sql, params) => {
  #|   try {
  #|     if (!db || typeof db.prepare !== "function") {
  #|       return { ok: false, error: "Invalid Cloudflare D1 binding" };
  #|     }
  #|     let stmt = db.prepare(sql);
  #|     if (params && params.length > 0) {
  #|       stmt = stmt.bind(...params);
  #|     }
  #|     const stripped = String(sql)
  #|       .replace(/^\s*(?:--[^\n]*(?:\n|$)|\/\*[\s\S]*?\*\/\s*)*/g, "")
  #|       .trimStart();
  #|     const returnsRows =
  #|       /^(?:SELECT|WITH|VALUES|PRAGMA|EXPLAIN)\b/i.test(stripped) ||
  #|       /\bRETURNING\b/i.test(stripped);
  #|     if (returnsRows && typeof stmt.raw === "function") {
  #|       const rawRes = await stmt.raw({ columnNames: true });
  #|       if (rawRes && !Array.isArray(rawRes) && (rawRes.success === false || rawRes.error)) {
  #|         throw new Error(String(rawRes.error || "D1 query failed"));
  #|       }
  #|       const arr = Array.isArray(rawRes) ? rawRes : [];
  #|       if (arr.length === 0) {
  #|         return { ok: true, raw: true, columnNames: [], results: [], meta: { changes: 0 } };
  #|       }
  #|       const columnNames = Array.isArray(arr[0]) ? arr[0].map(String) : [];
  #|       const rows = arr.slice(1);
  #|       const changes = /\bRETURNING\b/i.test(stripped) ? rows.length : 0;
  #|       return { ok: true, raw: true, columnNames, results: rows, meta: { changes } };
  #|     }
  #|     const res = await stmt.all();
  #|     if (res && (res.success === false || res.error)) {
  #|       throw new Error(String(res.error || "D1 query failed"));
  #|     }
  #|     return {
  #|       ok: true,
  #|       raw: false,
  #|       results: Array.isArray(res && res.results) ? res.results : [],
  #|       meta: (res && res.meta) || {},
  #|     };
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "D1 execute failed"),
  #|       code: cause && cause.code ? String(cause.code) : undefined,
  #|     };
  #|   }
  #| }

///|
extern "js" fn ffi_d1_batch_promise(
  db : RawD1,
  sqls : FixedArray[String],
  param_lists : FixedArray[FixedArray[JsVal]],
) -> @js_async.Promise[JsVal] =
  #| async (db, sqls, paramLists) => {
  #|   try {
  #|     if (!db || typeof db.prepare !== "function") {
  #|       return { ok: false, error: "Invalid Cloudflare D1 binding" };
  #|     }
  #|     const stmts = sqls.map((sql, idx) => {
  #|       let stmt = db.prepare(sql);
  #|       const p = paramLists[idx];
  #|       if (p && p.length > 0) {
  #|         stmt = stmt.bind(...p);
  #|       }
  #|       return stmt;
  #|     });
  #|     const out = await db.batch(stmts);
  #|     const items = Array.isArray(out) ? out : [];
  #|     for (let i = 0; i < items.length; i++) {
  #|       const item = items[i];
  #|       if (item && (item.success === false || item.error)) {
  #|         throw new Error(String(item.error || "D1 batch query failed"));
  #|       }
  #|     }
  #|     return { ok: true, items };
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "D1 batch failed"),
  #|       code: cause && cause.code ? String(cause.code) : undefined,
  #|     };
  #|   }
  #| }

///|
fn js_int64_to_val(i : Int64) -> JsVal {
  if i >= -9007199254740991L && i <= 9007199254740991L {
    ffi_js_number(i.to_double())
  } else {
    ffi_js_string(i.to_string())
  }
}

///|
fn js_sql_value_to_js(v : @Sql.SqlValue) -> JsVal {
  match v {
    Null => ffi_js_null()
    Bool(b) => ffi_js_int(if b { 1 } else { 0 })
    Int(i) => js_int64_to_val(i)
    Double(d) => ffi_js_number(d)
    Numeric(s) | Text(s) | Uuid(s) => ffi_js_string(s)
    Date(d) => ffi_js_int(d)
    Bytes(b) => ffi_js_bytes(b)
    Json(j) => ffi_js_string(j.stringify())
    Time(t) | Timestamp(t) | Timestamptz(t) => js_int64_to_val(t)
    Array(items) =>
      ffi_js_string(@json.Json::array(items.map(x => x.to_json())).stringify())
  }
}

///|
fn js_to_sql_value(val : JsVal) -> @Sql.SqlValue {
  match ffi_classify_js_value(val) {
    0 => Null
    1 => Bool(ffi_js_bool(val))
    2 => Int(ffi_val_to_double(val).to_int64())
    4 => {
      let s = ffi_js_str(val, "0")
      let parsed = @string.parse_int64(s) catch { _ => return Text(s) }
      Int(parsed)
    }
    3 => Double(ffi_val_to_double(val))
    5 => Text(ffi_js_str(val, ""))
    6 => Bytes(ffi_val_to_bytes(val))
    _ => Text(ffi_json_stringify(val))
  }
}

///|
fn classify_d1_error(msg : String, op : String) -> @Sql.SqlError {
  @Sql.SqlError::unknown(msg, operation=op)
}

///|
fn classify_do_sqlite_error(
  raw_res : JsVal,
  fallback : String,
  op : String,
) -> @Sql.SqlError {
  let msg = ffi_js_str(ffi_js_prop(raw_res, "error"), fallback)
  let code = ffi_js_opt_str(ffi_js_prop(raw_res, "code"))
  let num_val = ffi_js_prop(raw_res, "numericCode")
  let numeric_code : Int32? = if ffi_js_is_num(num_val) {
    Some(ffi_js_to_int32(num_val))
  } else {
    None
  }
  let constraint = ffi_js_opt_str(ffi_js_prop(raw_res, "constraint"))
  @Sql.SqlError::make(
    @Sql.classify_sqlite_error(
      code?,
      numeric_code?,
      constraint?,
      message=msg,
      cause=msg,
      operation=op,
    ),
  )
}

///|
fn extract_command_verb(sql : String) -> String {
  let trimmed = sql.trim()
  let mut idx = 0
  let chars = trimmed.to_array()
  while idx < chars.length() {
    let ch = chars[idx]
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      break
    }
    idx = idx + 1
  }
  trimmed[:idx].to_owned().to_upper()
}

///|
fn decode_raw_rows_result(
  sql : String,
  raw_rows : JsVal,
  explicit_cols : FixedArray[String],
  changes : Int64,
) -> @Sql.SqlResult {
  let n = ffi_js_array_len(raw_rows)
  let col_names = Array::from_iter(explicit_cols.iter())
  let cols : Array[@Sql.Column] = Array(capacity=col_names.length())
  for idx, name in col_names {
    cols.push({ name, type_id: idx, })
  }
  let rows : Array[@Sql.Row] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    let row_arr = ffi_js_array_get(raw_rows, i)
    let width = if col_names.length() > 0 {
      col_names.length()
    } else {
      ffi_js_array_len(row_arr)
    }
    let vals : Array[@Sql.SqlValue] = Array(capacity=width)
    for c = 0; c < width; c = c + 1 {
      vals.push(js_to_sql_value(ffi_js_array_get(row_arr, c)))
    }
    rows.push(@Sql.Row::make(col_names[:], vals[:]))
  }
  {
    command: extract_command_verb(sql),
    rows_affected: changes,
    columns: cols,
    rows,
  }
}

///|
fn decode_rows_result(
  sql : String,
  results : JsVal,
  changes : Int64,
  explicit_cols : FixedArray[String]?,
) -> @Sql.SqlResult {
  let n = ffi_js_array_len(results)
  let cols : Array[@Sql.Column] = []
  let rows : Array[@Sql.Row] = Array(capacity=n)
  let mut col_names : Array[String] = match explicit_cols {
    Some(names) => {
      let arr = Array::from_iter(names.iter())
      for idx, name in arr {
        cols.push({ name, type_id: idx, })
      }
      arr
    }
    None => []
  }
  for i = 0; i < n; i = i + 1 {
    let row_obj = ffi_js_array_get(results, i)
    if i == 0 && col_names.length() == 0 {
      col_names = Array::from_iter(ffi_js_object_keys(row_obj).iter())
      for idx, name in col_names {
        cols.push({ name, type_id: idx, })
      }
    }
    let vals : Array[@Sql.SqlValue] = Array(capacity=col_names.length())
    for name in col_names {
      vals.push(js_to_sql_value(ffi_js_prop(row_obj, name)))
    }
    rows.push(@Sql.Row::make(col_names[:], vals[:]))
  }
  {
    command: extract_command_verb(sql),
    rows_affected: changes,
    columns: cols,
    rows,
  }
}

///|
fn raw_d1_take_bridge(id : Int32) -> RawD1 {
  ffi_take_bridge(id)
}

///|
fn raw_d1_is_valid(db : RawD1) -> Bool {
  ffi_is_truthy(db)
}

///|
async fn raw_d1_execute(
  db : RawD1,
  sql : String,
  params : Array[@Sql.SqlValue],
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  let js_params = FixedArray::from_array(params.map(js_sql_value_to_js))
  let raw_res = ffi_d1_execute_promise(db, sql, js_params).wait() catch {
    err => {
      if @async.is_being_cancelled() {
        return Interrupted(UserRequested("D1 execute cancelled"))
      }
      return Failure(classify_d1_error(err.to_string(), "execute"))
    }
  }
  if @async.is_being_cancelled() {
    return Interrupted(UserRequested("D1 execute cancelled"))
  }
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    let msg = ffi_js_str(ffi_js_prop(raw_res, "error"), "D1 execute failed")
    return Failure(classify_d1_error(msg, "execute"))
  }
  let results = ffi_js_prop(raw_res, "results")
  let meta = ffi_js_prop(raw_res, "meta")
  let changes = ffi_js_changes(meta).to_int64()
  if ffi_js_bool(ffi_js_prop(raw_res, "raw")) {
    let cols = ffi_js_string_array(ffi_js_prop(raw_res, "columnNames"))
    Success(decode_raw_rows_result(sql, results, cols, changes))
  } else {
    Success(decode_rows_result(sql, results, changes, None))
  }
}

///|
async fn raw_d1_execute_batch(
  db : RawD1,
  stmts : Array[(String, Array[@Sql.SqlValue])],
) -> @Concurrent.Outcome[Array[@Sql.SqlResult], @Sql.SqlError] noraise {
  if stmts.is_empty() {
    return Success([])
  }
  let sqls_arr : Array[String] = Array(capacity=stmts.length())
  let param_lists : Array[FixedArray[JsVal]] = Array(capacity=stmts.length())
  for pair in stmts {
    sqls_arr.push(pair.0)
    param_lists.push(FixedArray::from_array(pair.1.map(js_sql_value_to_js)))
  }
  let raw_res = ffi_d1_batch_promise(
    db,
    FixedArray::from_array(sqls_arr),
    FixedArray::from_array(param_lists),
  ).wait() catch {
    err => {
      if @async.is_being_cancelled() {
        return Interrupted(UserRequested("D1 execute_batch cancelled"))
      }
      return Failure(classify_d1_error(err.to_string(), "execute_batch"))
    }
  }
  if @async.is_being_cancelled() {
    return Interrupted(UserRequested("D1 execute_batch cancelled"))
  }
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    let msg = ffi_js_str(ffi_js_prop(raw_res, "error"), "D1 batch failed")
    return Failure(classify_d1_error(msg, "execute_batch"))
  }
  let items = ffi_js_prop(raw_res, "items")
  let count = ffi_js_array_len(items)
  let decoded : Array[@Sql.SqlResult] = Array(capacity=count)
  for i = 0; i < count; i = i + 1 {
    let item = ffi_js_array_get(items, i)
    let sql_txt = if i < sqls_arr.length() { sqls_arr[i] } else { "" }
    let results = ffi_js_prop(item, "results")
    let meta = ffi_js_prop(item, "meta")
    let changes = ffi_js_changes(meta).to_int64()
    decoded.push(decode_rows_result(sql_txt, results, changes, None))
  }
  Success(decoded)
}
