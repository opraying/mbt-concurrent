///|
#external
priv type RawDoSqlite

///|
extern "js" fn ffi_take_do_bridge(id : Int32) -> RawDoSqlite =
  #| (id) => {
  #|   const b = globalThis.__mbtCfBridge;
  #|   if (!(b instanceof Map)) return null;
  #|   const v = b.get(id) ?? null;
  #|   b.delete(id);
  #|   return v;
  #| }

///|
extern "js" fn ffi_do_is_valid(sql : RawDoSqlite) -> Bool =
  #| (sql) => Boolean(sql && typeof sql.exec === "function")

///|
extern "js" fn ffi_do_exec(
  storage_sql : RawDoSqlite,
  query : String,
  params : FixedArray[JsVal],
) -> JsVal =
  #| (storageSql, query, params) => {
  #|   try {
  #|     if (!storageSql || typeof storageSql.exec !== "function") {
  #|       return { ok: false, error: "Invalid DO SQLite storage.sql binding" };
  #|     }
  #|     const cursor = params && params.length > 0
  #|       ? storageSql.exec(query, ...params)
  #|       : storageSql.exec(query);
  #|     const rows = typeof cursor.toArray === "function" ? cursor.toArray() : Array.from(cursor);
  #|     const cols = Array.isArray(cursor.columnNames) ? cursor.columnNames.map(String) : [];
  #|     const changes = typeof cursor.rowsWritten === "number" ? cursor.rowsWritten : 0;
  #|     return { ok: true, results: rows, columnNames: cols, changes };
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "DO SQLite exec failed"),
  #|       code: cause && cause.code ? String(cause.code) : undefined,
  #|     };
  #|   }
  #| }

///|
extern "js" fn ffi_js_string_array(val : JsVal) -> FixedArray[String] =
  #| (val) => Array.isArray(val) ? val.map((x) => String(x)) : []

///|
fn raw_do_sqlite_take_bridge(id : Int32) -> RawDoSqlite {
  ffi_take_do_bridge(id)
}

///|
fn raw_do_sqlite_is_valid(sql : RawDoSqlite) -> Bool {
  ffi_do_is_valid(sql)
}

///|

///|
#warnings("-unused_async")
async fn raw_do_sqlite_execute(
  storage_sql : RawDoSqlite,
  sql : String,
  params : Array[@Sql.SqlValue],
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  let js_params = FixedArray::from_array(params.map(js_sql_value_to_js))
  let raw_res = ffi_do_exec(storage_sql, sql, js_params)
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    let msg = ffi_js_str(ffi_js_prop(raw_res, "error"), "DO SQLite exec failed")
    let code = ffi_js_opt_str(ffi_js_prop(raw_res, "code"))
    return Failure(classify_sql_error(msg, code, "execute"))
  }
  let results = ffi_js_prop(raw_res, "results")
  let col_arr = ffi_js_string_array(ffi_js_prop(raw_res, "columnNames"))
  let explicit_cols = if col_arr.length() > 0 { Some(col_arr) } else { None }
  let changes = ffi_val_to_double(ffi_js_prop(raw_res, "changes")).to_int64()
  Success(decode_rows_result(sql, results, changes, explicit_cols))
}
