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
  #|   if (!v) return null;
  #|   if (v.sql && typeof v.sql.exec === "function") {
  #|     return { storage: v, sql: v.sql };
  #|   }
  #|   if (typeof v.exec === "function") {
  #|     return { storage: null, sql: v };
  #|   }
  #|   return null;
  #| }

///|
extern "js" fn ffi_do_is_valid(box : RawDoSqlite) -> Bool =
  #| (box) => Boolean(box && box.sql && typeof box.sql.exec === "function")

///|
extern "js" fn ffi_do_exec(
  box : RawDoSqlite,
  query : String,
  params : FixedArray[JsVal],
) -> JsVal =
  #| (box, query, params) => {
  #|   try {
  #|     const storageSql = box && box.sql;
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
extern "js" fn ffi_do_tx_sync(box : RawDoSqlite, run_cb : () -> Bool) -> JsVal =
  #| (box, runCb) => {
  #|   try {
  #|     if (!box || !box.storage || typeof box.storage.transactionSync !== "function") {
  #|       return { ok: false, missingStorage: true, error: "DoSqliteClient::transaction_sync requires ctx.storage" };
  #|     }
  #|     box.storage.transactionSync(() => {
  #|       if (!runCb()) {
  #|         throw new Error("__mbt_do_tx_rollback");
  #|       }
  #|     });
  #|     return { ok: true };
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "DO transactionSync failed"),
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
fn raw_do_sqlite_exec_sync(
  box : RawDoSqlite,
  sql : String,
  params : Array[@Sql.SqlValue],
) -> @Sql.SqlResult raise @Sql.SqlError {
  let js_params = FixedArray::from_array(params.map(js_sql_value_to_js))
  let raw_res = ffi_do_exec(box, sql, js_params)
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    let msg = ffi_js_str(ffi_js_prop(raw_res, "error"), "DO SQLite exec failed")
    let code = ffi_js_opt_str(ffi_js_prop(raw_res, "code"))
    raise classify_sql_error(msg, code, "execute")
  }
  let results = ffi_js_prop(raw_res, "results")
  let col_arr = ffi_js_string_array(ffi_js_prop(raw_res, "columnNames"))
  let explicit_cols = if col_arr.length() > 0 { Some(col_arr) } else { None }
  let changes = ffi_val_to_double(ffi_js_prop(raw_res, "changes")).to_int64()
  decode_rows_result(sql, results, changes, explicit_cols)
}

///|
fn[A] raw_do_sqlite_transaction_sync(
  box : RawDoSqlite,
  f : () -> A raise @Sql.SqlError,
) -> A raise @Sql.SqlError {
  let mut out : A? = None
  let mut saved_err : @Sql.SqlError? = None
  let raw_res = ffi_do_tx_sync(box, fn() {
    try {
      out = Some(f())
      true
    } catch {
      err => {
        saved_err = Some(err)
        false
      }
    }
  })
  match saved_err {
    Some(err) => raise err
    None => ()
  }
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    let msg = ffi_js_str(
      ffi_js_prop(raw_res, "error"),
      "DO transactionSync failed",
    )
    let code = ffi_js_opt_str(ffi_js_prop(raw_res, "code"))
    raise classify_sql_error(msg, code, "transaction_sync")
  }
  match out {
    Some(v) => v
    None =>
      raise @Sql.SqlError::unknown(
        "DO transactionSync callback produced no result",
        operation="transaction_sync",
      )
  }
}

///|
#warnings("-unused_async")
async fn raw_do_sqlite_execute(
  storage_sql : RawDoSqlite,
  sql : String,
  params : Array[@Sql.SqlValue],
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  try raw_do_sqlite_exec_sync(storage_sql, sql, params) catch {
    err => Failure(err)
  } noraise {
    res => Success(res)
  }
}
