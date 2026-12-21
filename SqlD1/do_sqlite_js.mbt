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
  #|     return { storage: v, sql: v.sql, levels: [] };
  #|   }
  #|   if (typeof v.exec === "function") {
  #|     return { storage: null, sql: v, levels: [] };
  #|   }
  #|   return null;
  #| }

///|
extern "js" fn ffi_do_is_valid(box : RawDoSqlite) -> Bool =
  #| (box) => Boolean(box && box.sql && typeof box.sql.exec === "function")

///|
extern "js" fn ffi_do_in_transaction(box : RawDoSqlite) -> Bool =
  #| (box) => Boolean(box && Array.isArray(box.levels) && box.levels.length > 0)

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
  #|     const cols = Array.isArray(cursor.columnNames) ? cursor.columnNames.map(String) : [];
  #|     const changes = typeof cursor.rowsWritten === "number" ? cursor.rowsWritten : 0;
  #|     if (typeof cursor.raw === "function") {
  #|       const rawRows = Array.from(cursor.raw());
  #|       return { ok: true, raw: true, results: rawRows, columnNames: cols, changes };
  #|     }
  #|     const rows = typeof cursor.toArray === "function" ? cursor.toArray() : Array.from(cursor);
  #|     return { ok: true, raw: false, results: rows, columnNames: cols, changes };
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "DO SQLite exec failed"),
  #|       code: cause && typeof cause.code === "string" ? cause.code : undefined,
  #|       numericCode: cause && typeof cause.code === "number" ? cause.code : (cause && typeof cause.errno === "number" ? cause.errno : undefined),
  #|       constraint: cause && typeof cause.constraint === "string" ? cause.constraint : undefined,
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
  #|       code: cause && typeof cause.code === "string" ? cause.code : undefined,
  #|       numericCode: cause && typeof cause.code === "number" ? cause.code : (cause && typeof cause.errno === "number" ? cause.errno : undefined),
  #|       constraint: cause && typeof cause.constraint === "string" ? cause.constraint : undefined,
  #|     };
  #|   }
  #| }

///|
extern "js" fn ffi_do_tx_open_promise(
  box : RawDoSqlite,
  depth : Int32,
) -> @js_async.Promise[JsVal] =
  #| (box, depth) => new Promise((resolveOpen) => {
  #|   if (!box || !box.storage || typeof box.storage.transaction !== "function") {
  #|     resolveOpen({
  #|       ok: false,
  #|       error: "Transactions require Durable Object storage; pass ctx.storage instead of ctx.storage.sql",
  #|     });
  #|     return;
  #|   }
  #|   if (!Array.isArray(box.levels)) {
  #|     box.levels = [];
  #|   }
  #|   const entry = { txn: null, resolve: null, done: null };
  #|   let settled = false;
  #|   let txPromise;
  #|   try {
  #|     txPromise = Promise.resolve(
  #|       box.storage.transaction((txn) =>
  #|         new Promise((resolveTxn) => {
  #|           entry.txn = txn;
  #|           entry.resolve = resolveTxn;
  #|           box.levels[depth] = entry;
  #|           settled = true;
  #|           resolveOpen({ ok: true });
  #|         })
  #|       )
  #|     );
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     resolveOpen({
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "Failed transaction"),
  #|       code: cause && typeof cause.code === "string" ? cause.code : undefined,
  #|       numericCode: cause && typeof cause.code === "number" ? cause.code : (cause && typeof cause.errno === "number" ? cause.errno : undefined),
  #|       constraint: cause && typeof cause.constraint === "string" ? cause.constraint : undefined,
  #|     });
  #|     return;
  #|   }
  #|   entry.done = txPromise.then(
  #|     () => ({ ok: true }),
  #|     (err) => {
  #|       const cause = err && err.cause ? err.cause : err;
  #|       const failure = {
  #|         ok: false,
  #|         error: String((cause && cause.message) || err || "Failed transaction"),
  #|         code: cause && typeof cause.code === "string" ? cause.code : undefined,
  #|       numericCode: cause && typeof cause.code === "number" ? cause.code : (cause && typeof cause.errno === "number" ? cause.errno : undefined),
  #|       constraint: cause && typeof cause.constraint === "string" ? cause.constraint : undefined,
  #|       };
  #|       if (!settled) {
  #|         settled = true;
  #|         resolveOpen(failure);
  #|       }
  #|       return failure;
  #|     }
  #|   );
  #| })

///|
extern "js" fn ffi_do_tx_close_promise(
  box : RawDoSqlite,
  depth : Int32,
) -> @js_async.Promise[JsVal] =
  #| async (box, depth) => {
  #|   if (!box || !Array.isArray(box.levels) || !box.levels[depth]) {
  #|     return { ok: true };
  #|   }
  #|   const level = box.levels[depth];
  #|   box.levels.length = depth;
  #|   try {
  #|     if (typeof level.resolve === "function") {
  #|       level.resolve();
  #|     }
  #|     return level.done ? await level.done : { ok: true };
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "Failed transaction"),
  #|       code: cause && typeof cause.code === "string" ? cause.code : undefined,
  #|       numericCode: cause && typeof cause.code === "number" ? cause.code : (cause && typeof cause.errno === "number" ? cause.errno : undefined),
  #|       constraint: cause && typeof cause.constraint === "string" ? cause.constraint : undefined,
  #|     };
  #|   }
  #| }

///|
extern "js" fn ffi_do_tx_mark_rollback(
  box : RawDoSqlite,
  depth : Int32,
) -> JsVal =
  #| (box, depth) => {
  #|   try {
  #|     if (!box || !Array.isArray(box.levels) || !box.levels[depth]) {
  #|       return { ok: true };
  #|     }
  #|     const level = box.levels[depth];
  #|     if (level.txn && typeof level.txn.rollback === "function") {
  #|       level.txn.rollback();
  #|     }
  #|     return { ok: true };
  #|   } catch (err) {
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "Failed transaction rollback"),
  #|       code: cause && typeof cause.code === "string" ? cause.code : undefined,
  #|       numericCode: cause && typeof cause.code === "number" ? cause.code : (cause && typeof cause.errno === "number" ? cause.errno : undefined),
  #|       constraint: cause && typeof cause.constraint === "string" ? cause.constraint : undefined,
  #|     };
  #|   }
  #| }

///|
extern "js" fn ffi_do_tx_rollback_and_close_promise(
  box : RawDoSqlite,
  depth : Int32,
) -> @js_async.Promise[JsVal] =
  #| async (box, depth) => {
  #|   if (!box || !Array.isArray(box.levels) || !box.levels[depth]) {
  #|     return { ok: true };
  #|   }
  #|   const level = box.levels[depth];
  #|   try {
  #|     if (level.txn && typeof level.txn.rollback === "function") {
  #|       level.txn.rollback();
  #|     }
  #|   } catch (err) {
  #|     box.levels.length = depth;
  #|     if (typeof level.resolve === "function") {
  #|       level.resolve();
  #|     }
  #|     const cause = err && err.cause ? err.cause : err;
  #|     return {
  #|       ok: false,
  #|       error: String((cause && cause.message) || err || "Failed transaction rollback"),
  #|       code: cause && typeof cause.code === "string" ? cause.code : undefined,
  #|       numericCode: cause && typeof cause.code === "number" ? cause.code : (cause && typeof cause.errno === "number" ? cause.errno : undefined),
  #|       constraint: cause && typeof cause.constraint === "string" ? cause.constraint : undefined,
  #|     };
  #|   }
  #|   box.levels.length = depth;
  #|   if (typeof level.resolve === "function") {
  #|     level.resolve();
  #|   }
  #|   return level.done ? await level.done : { ok: true };
  #| }

///|
fn raw_do_sqlite_take_bridge(id : Int32) -> RawDoSqlite {
  ffi_take_do_bridge(id)
}

///|
fn raw_do_sqlite_is_valid(sql : RawDoSqlite) -> Bool {
  ffi_do_is_valid(sql)
}

///|
fn raw_do_sqlite_in_transaction(sql : RawDoSqlite) -> Bool {
  ffi_do_in_transaction(sql)
}

///|
fn raw_do_sqlite_exec_sync(
  box : RawDoSqlite,
  sql : String,
  params : Array[@Sql.SqlValue],
) -> @Sql.SqlResult raise @Sql.SqlError {
  let js_params = FixedArray::from_array(params.map(js_sql_value_to_js))
  let raw_res = ffi_do_exec(box, sql, js_params)
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    raise classify_do_sqlite_error(raw_res, "DO SQLite exec failed", "execute")
  }
  let results = ffi_js_prop(raw_res, "results")
  let col_arr = ffi_js_string_array(ffi_js_prop(raw_res, "columnNames"))
  let changes = ffi_val_to_double(ffi_js_prop(raw_res, "changes")).to_int64()
  if ffi_js_bool(ffi_js_prop(raw_res, "raw")) {
    decode_raw_rows_result(sql, results, col_arr, changes)
  } else {
    let explicit_cols = if col_arr.length() > 0 { Some(col_arr) } else { None }
    decode_rows_result(sql, results, changes, explicit_cols)
  }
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
    raise classify_do_sqlite_error(
      raw_res, "DO transactionSync failed", "transaction_sync",
    )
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

///|
async fn raw_do_sqlite_tx_open(
  box : RawDoSqlite,
  depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  let raw_res = ffi_do_tx_open_promise(box, depth).wait() catch {
    err => {
      if @async.is_being_cancelled() {
        let _ = @async.protect_from_cancel(() => {
          let _ = ffi_do_tx_rollback_and_close_promise(box, depth).wait() catch {
            _ => ffi_js_null()
          }
        }) catch {
          _ => ()
        }
        return Interrupted(
          UserRequested("DO SQLite transaction open cancelled"),
        )
      }
      return Failure(
        @Sql.SqlError::unknown(err.to_string(), operation="transaction"),
      )
    }
  }
  if @async.is_being_cancelled() {
    let _ = @async.protect_from_cancel(() => {
      let _ = ffi_do_tx_rollback_and_close_promise(box, depth).wait() catch {
        _ => ffi_js_null()
      }
    }) catch {
      _ => ()
    }
    return Interrupted(UserRequested("DO SQLite transaction open cancelled"))
  }
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    return Failure(
      classify_do_sqlite_error(raw_res, "Failed transaction", "transaction"),
    )
  }
  Success(())
}

///|
async fn raw_do_sqlite_tx_close(
  box : RawDoSqlite,
  depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  let raw_res = ffi_do_tx_close_promise(box, depth).wait() catch {
    err => {
      if @async.is_being_cancelled() {
        return Interrupted(
          UserRequested("DO SQLite transaction close cancelled"),
        )
      }
      return Failure(
        @Sql.SqlError::unknown(err.to_string(), operation="transaction"),
      )
    }
  }
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    return Failure(
      classify_do_sqlite_error(raw_res, "Failed transaction", "transaction"),
    )
  }
  Success(())
}

///|
#warnings("-unused_async")
async fn raw_do_sqlite_tx_mark_rollback(
  box : RawDoSqlite,
  depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  let raw_res = ffi_do_tx_mark_rollback(box, depth)
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    return Failure(
      classify_do_sqlite_error(
        raw_res, "Failed transaction rollback", "transaction",
      ),
    )
  }
  Success(())
}

///|
async fn raw_do_sqlite_tx_rollback_and_close(
  box : RawDoSqlite,
  depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  let raw_res = ffi_do_tx_rollback_and_close_promise(box, depth).wait() catch {
    err => {
      if @async.is_being_cancelled() {
        return Interrupted(
          UserRequested("DO SQLite transaction rollback cancelled"),
        )
      }
      return Failure(
        @Sql.SqlError::unknown(err.to_string(), operation="transaction"),
      )
    }
  }
  if !ffi_js_bool(ffi_js_prop(raw_res, "ok")) {
    return Failure(
      classify_do_sqlite_error(
        raw_res, "Failed transaction rollback", "transaction",
      ),
    )
  }
  Success(())
}
