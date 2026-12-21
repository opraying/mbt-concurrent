/// - **Overlay**: ffi-js — Node.js `node:sqlite` (`DatabaseSync`) bindings.

///|
priv struct EngineDb {
  handle : Int64
  open : Ref[Bool]
}

///|
priv struct EngineStmt {
  db : EngineDb
  handle : Int64
}

///|
extern "js" fn js_last_message() -> String =
  #| () => (globalThis.__mbtSqlSqlite && globalThis.__mbtSqlSqlite.lastMessage) || ""

///|
extern "js" fn js_last_code() -> Int32 =
  #| () => (globalThis.__mbtSqlSqlite && globalThis.__mbtSqlSqlite.lastCode) || 0

///|
extern "js" fn js_last_extended() -> Int32 =
  #| () => (globalThis.__mbtSqlSqlite && globalThis.__mbtSqlSqlite.lastExtended) || 0

///|
extern "js" fn js_open(filename : String, read_only : Bool) -> Int64 =
  #| (filename, read_only) => {
  #|   const g = globalThis;
  #|   if (!g.__mbtSqlSqlite) {
  #|     g.__mbtSqlSqlite = { next: 1, dbs: new Map(), stmts: new Map(), lastMessage: "", lastCode: 0, lastExtended: 0 };
  #|   }
  #|   const S = g.__mbtSqlSqlite;
  #|   const fail = (e) => {
  #|     S.lastMessage = (e && (e.message || String(e))) || "sqlite error";
  #|     S.lastCode = (e && (e.errcode ?? e.errno)) || 1;
  #|     S.lastExtended = (e && (e.errcode ?? e.errno)) || S.lastCode;
  #|     return 0n;
  #|   };
  #|   try {
  #|     const { DatabaseSync } = process.getBuiltinModule("node:sqlite");
  #|     const db = new DatabaseSync(filename, { readOnly: !!read_only, allowExtension: true });
  #|     const id = BigInt(S.next++);
  #|     S.dbs.set(id, { db, lastChanges: 0n, lastInsertRowid: 0n });
  #|     S.lastMessage = "";
  #|     S.lastCode = 0;
  #|     S.lastExtended = 0;
  #|     return id;
  #|   } catch (e) {
  #|     return fail(e);
  #|   }
  #| }

///|
extern "js" fn js_close(handle : Int64) -> Int32 =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   if (!S) return 0;
  #|   try {
  #|     const entry = S.dbs.get(handle);
  #|     if (entry && entry.db) {
  #|       for (const [id, st] of S.stmts) {
  #|         if (st.db === handle) {
  #|           try { st.stmt.finalize?.(); } catch (_) {}
  #|           S.stmts.delete(id);
  #|         }
  #|       }
  #|       entry.db.close();
  #|       S.dbs.delete(handle);
  #|     }
  #|     S.lastMessage = "";
  #|     S.lastCode = 0;
  #|     S.lastExtended = 0;
  #|     return 0;
  #|   } catch (e) {
  #|     S.lastMessage = (e && (e.message || String(e))) || "sqlite error";
  #|     S.lastCode = (e && (e.errcode ?? e.errno)) || 1;
  #|     S.lastExtended = (e && (e.errcode ?? e.errno)) || S.lastCode;
  #|     return S.lastCode;
  #|   }
  #| }

///|
extern "js" fn js_is_transaction(handle : Int64) -> Bool =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const entry = S && S.dbs.get(handle);
  #|   const db = entry && entry.db;
  #|   return !!(db && db.isTransaction);
  #| }

///|
extern "js" fn js_changes(handle : Int64) -> Int64 =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.dbs.get(handle) && S.dbs.get(handle).lastChanges;
  #|   if (typeof st === "bigint") return st;
  #|   if (typeof st === "number") return BigInt(st);
  #|   return 0n;
  #| }

///|
extern "js" fn js_last_insert_rowid(handle : Int64) -> Int64 =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.dbs.get(handle) && S.dbs.get(handle).lastInsertRowid;
  #|   if (typeof st === "bigint") return st;
  #|   if (typeof st === "number") return BigInt(st);
  #|   return 0n;
  #| }

///|
extern "js" fn js_prepare(handle : Int64, sql : String) -> Int64 =
  #| (handle, sql) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const fail = (e) => {
  #|     S.lastMessage = (e && (e.message || String(e))) || "sqlite error";
  #|     S.lastCode = (e && (e.errcode ?? e.errno)) || 1;
  #|     S.lastExtended = (e && (e.errcode ?? e.errno)) || S.lastCode;
  #|     return 0n;
  #|   };
  #|   try {
  #|     const entry = S.dbs.get(handle);
  #|     const db = entry && entry.db;
  #|     if (!db) return fail(new Error("database is closed"));
  #|     const stmt = db.prepare(sql);
  #|     try { stmt.setReadBigInts(true); } catch (_) {}
  #|     try { stmt.setReturnArrays(true); } catch (_) {}
  #|     const id = BigInt(S.next++);
  #|     const tail = typeof stmt.sourceSQL === "string" ? stmt.sourceSQL.length : sql.length;
  #|     let schema = null;
  #|     try { schema = db.prepare("PRAGMA schema_version").get().schema_version; } catch (_) { schema = null; }
  #|     S.stmts.set(id, { db: handle, stmt, tail, params: [], iter: null, row: null, names: null, schema });
  #|     S.lastMessage = "";
  #|     S.lastCode = 0;
  #|     S.lastExtended = 0;
  #|     return id;
  #|   } catch (e) {
  #|     return fail(e);
  #|   }
  #| }

///|
extern "js" fn js_stmt_tail(handle : Int64) -> Int32 =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   return st ? st.tail : 0;
  #| }

///|
extern "js" fn js_finalize(handle : Int64) -> Unit =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   if (!S) return;
  #|   const st = S.stmts.get(handle);
  #|   if (st) {
  #|     try { st.stmt.finalize?.(); } catch (_) {}
  #|     S.stmts.delete(handle);
  #|   }
  #| }

///|
extern "js" fn js_reset(handle : Int64) -> Int32 =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return 21;
  #|   // node:sqlite keeps stale column metadata on a cached statement after the
  #|   // schema changes (ALTER TABLE, DROP/CREATE); report SQLITE_SCHEMA so the
  #|   // statement cache re-prepares it, matching sqlite3_step's auto-reprepare.
  #|   if (st.schema != null) {
  #|     try {
  #|       const entry = S.dbs.get(st.db);
  #|       const now = entry && entry.db ? entry.db.prepare("PRAGMA schema_version").get().schema_version : null;
  #|       if (now != null && now !== st.schema) return 17;
  #|     } catch (_) {}
  #|   }
  #|   try {
  #|     st.iter = null;
  #|     st.row = null;
  #|     st.params = [];
  #|     S.lastMessage = "";
  #|     S.lastCode = 0;
  #|     S.lastExtended = 0;
  #|     return 0;
  #|   } catch (e) {
  #|     S.lastMessage = (e && (e.message || String(e))) || "sqlite error";
  #|     S.lastCode = (e && (e.errcode ?? e.errno)) || 1;
  #|     S.lastExtended = (e && (e.errcode ?? e.errno)) || S.lastCode;
  #|     return S.lastCode;
  #|   }
  #| }

///|
extern "js" fn js_bind_null(handle : Int64, idx : Int32) -> Int32 =
  #| (handle, idx) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return 21;
  #|   st.params[idx - 1] = null;
  #|   return 0;
  #| }

///|
extern "js" fn js_bind_int64(
  handle : Int64,
  idx : Int32,
  value : Int64,
) -> Int32 =
  #| (handle, idx, value) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return 21;
  #|   st.params[idx - 1] = typeof value === "bigint" ? BigInt.asIntN(64, value) : value;
  #|   return 0;
  #| }

///|
extern "js" fn js_bind_double(
  handle : Int64,
  idx : Int32,
  value : Double,
) -> Int32 =
  #| (handle, idx, value) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return 21;
  #|   st.params[idx - 1] = value;
  #|   return 0;
  #| }

///|
extern "js" fn js_bind_text(
  handle : Int64,
  idx : Int32,
  value : String,
) -> Int32 =
  #| (handle, idx, value) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return 21;
  #|   st.params[idx - 1] = value;
  #|   return 0;
  #| }

///|
extern "js" fn js_bind_blob(
  handle : Int64,
  idx : Int32,
  value : Bytes,
) -> Int32 =
  #| (handle, idx, value) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return 21;
  #|   st.params[idx - 1] = value instanceof Uint8Array ? value : new Uint8Array(value);
  #|   return 0;
  #| }

///|
extern "js" fn js_step(handle : Int64) -> Int32 =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const fail = (e) => {
  #|     S.lastMessage = (e && (e.message || String(e))) || "sqlite error";
  #|     S.lastCode = (e && (e.errcode ?? e.errno)) || 1;
  #|     S.lastExtended = (e && (e.errcode ?? e.errno)) || S.lastCode;
  #|     return S.lastCode;
  #|   };
  #|   try {
  #|     const st = S.stmts.get(handle);
  #|     if (!st) return fail(new Error("statement is closed"));
  #|     if (!st.iter) {
  #|       const params = st.params.slice();
  #|       let names = null;
  #|       try { names = st.stmt.columns(); } catch (_) { names = null; }
  #|       st.names = Array.isArray(names) ? names.map((c) => (typeof c === "string" ? c : (c && c.name) || "")) : null;
  #|       const hasCols = st.names && st.names.length > 0;
  #|       const entry = S.dbs.get(st.db);
  #|       const readCount = (info) => {
  #|         if (info == null) return null;
  #|         if (typeof info === "bigint" || typeof info === "number") return info;
  #|         if (Array.isArray(info)) return info[0];
  #|         return info.c ?? info.changes ?? info["changes()"] ?? null;
  #|       };
  #|       const readRowid = (info) => {
  #|         if (info == null) return null;
  #|         if (Array.isArray(info)) return info[1];
  #|         return info.r ?? info.lastInsertRowid ?? info["last_insert_rowid()"] ?? null;
  #|       };
  #|       if (hasCols) {
  #|         const rows = st.stmt.all(...params);
  #|         st.rows = Array.isArray(rows) ? rows : [];
  #|         try {
  #|           const db = entry && entry.db;
  #|           const info = db ? db.prepare("SELECT changes() AS c, last_insert_rowid() AS r").get() : null;
  #|           if (entry) {
  #|             const c = readCount(info);
  #|             const r = readRowid(info);
  #|             if (c != null) entry.lastChanges = c;
  #|             if (r != null) entry.lastInsertRowid = r;
  #|           }
  #|         } catch (_) {}
  #|       } else {
  #|         const runInfo = st.stmt.run(...params);
  #|         st.rows = [];
  #|         if (entry) {
  #|           entry.lastChanges = runInfo && runInfo.changes != null ? runInfo.changes : 0;
  #|           entry.lastInsertRowid = runInfo && runInfo.lastInsertRowid != null ? runInfo.lastInsertRowid : 0;
  #|         }
  #|       }
  #|       st.iter = true;
  #|       st.rowIndex = 0;
  #|       if (st.rows.length === 0) {
  #|         st.row = null;
  #|         return 101;
  #|       }
  #|     }
  #|     if (st.rowIndex >= st.rows.length) {
  #|       st.row = null;
  #|       return 101;
  #|     }
  #|     st.row = st.rows[st.rowIndex++];
  #|     return 100;
  #|   } catch (e) {
  #|     return fail(e);
  #|   }
  #| }

///|
extern "js" fn js_column_count(handle : Int64) -> Int32 =
  #| (handle) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return 0;
  #|   if (st.names && st.names.length) return st.names.length;
  #|   if (Array.isArray(st.row)) return st.row.length;
  #|   if (st.row && typeof st.row === "object") return Object.keys(st.row).length;
  #|   return 0;
  #| }

///|
extern "js" fn js_column_name(handle : Int64, idx : Int32) -> String =
  #| (handle, idx) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   if (!st) return "";
  #|   if (st.names && idx < st.names.length) return String(st.names[idx] || "");
  #|   if (st.row && !Array.isArray(st.row) && typeof st.row === "object") {
  #|     return Object.keys(st.row)[idx] || "";
  #|   }
  #|   return "column" + idx;
  #| }

///|
extern "js" fn js_column_kind(handle : Int64, idx : Int32) -> Int32 =
  #| (handle, idx) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   const v = st && st.row != null
  #|     ? (Array.isArray(st.row) ? st.row[idx] : st.row[Object.keys(st.row)[idx]])
  #|     : undefined;
  #|   if (v === null || v === undefined) return 5;
  #|   if (typeof v === "bigint" || (typeof v === "number" && Number.isSafeInteger(v))) return 1;
  #|   if (typeof v === "number") return 2;
  #|   if (typeof v === "string") return 3;
  #|   if (v instanceof Uint8Array || (typeof Buffer !== "undefined" && Buffer.isBuffer(v))) return 4;
  #|   if (typeof v === "boolean") return 1;
  #|   return 3;
  #| }

///|
extern "js" fn js_column_int64(handle : Int64, idx : Int32) -> Int64 =
  #| (handle, idx) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   let v = st && st.row != null
  #|     ? (Array.isArray(st.row) ? st.row[idx] : st.row[Object.keys(st.row)[idx]])
  #|     : 0;
  #|   if (typeof v === "boolean") v = v ? 1 : 0;
  #|   if (typeof v === "bigint") return v;
  #|   if (typeof v === "number") return BigInt(Math.trunc(v));
  #|   return 0n;
  #| }

///|
extern "js" fn js_column_double(handle : Int64, idx : Int32) -> Double =
  #| (handle, idx) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   const v = st && st.row != null
  #|     ? (Array.isArray(st.row) ? st.row[idx] : st.row[Object.keys(st.row)[idx]])
  #|     : 0;
  #|   return typeof v === "number" ? v : Number(v);
  #| }

///|
extern "js" fn js_column_text(handle : Int64, idx : Int32) -> String =
  #| (handle, idx) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   const v = st && st.row != null
  #|     ? (Array.isArray(st.row) ? st.row[idx] : st.row[Object.keys(st.row)[idx]])
  #|     : "";
  #|   return v == null ? "" : String(v);
  #| }

///|
extern "js" fn js_column_blob(handle : Int64, idx : Int32) -> Bytes =
  #| (handle, idx) => {
  #|   const S = globalThis.__mbtSqlSqlite;
  #|   const st = S && S.stmts.get(handle);
  #|   const v = st && st.row != null
  #|     ? (Array.isArray(st.row) ? st.row[idx] : st.row[Object.keys(st.row)[idx]])
  #|     : new Uint8Array();
  #|   if (v instanceof Uint8Array) return v;
  #|   if (typeof Buffer !== "undefined" && Buffer.isBuffer(v)) return new Uint8Array(v);
  #|   return new Uint8Array();
  #| }

///|
fn js_error(fallback : Int32) -> EngineError {
  let mut code = js_last_code()
  if code == SQLITE_OK {
    code = fallback
  }
  let mut extended = js_last_extended()
  if extended == SQLITE_OK {
    extended = code
  }
  EngineError::make(code~, extended~, message=js_last_message())
}

///|
fn engine_target() -> String {
  "js"
}

///|
fn engine_version() -> String {
  "node:sqlite"
}

///|
fn engine_open(
  filename : String,
  read_only : Bool,
) -> Result[EngineDb, EngineError] {
  let handle = js_open(filename, read_only)
  if handle == 0L {
    return Err(js_error(14))
  }
  Ok({ handle, open: { val: true, }, })
}

///|
fn engine_close(db : EngineDb) -> Result[Unit, EngineError] {
  if !db.open.val {
    return Ok(())
  }
  let rc = js_close(db.handle)
  if rc == 0 {
    db.open.val = false
    Ok(())
  } else {
    Err(js_error(rc))
  }
}

///|
fn engine_is_open(db : EngineDb) -> Bool {
  db.open.val
}

///|
fn engine_is_transaction(db : EngineDb) -> Bool {
  db.open.val && js_is_transaction(db.handle)
}

///|
fn engine_note_sql(db : EngineDb, sql : String) -> Unit {
  ignore(db)
  // isTransaction is authoritative on this backend; still classify the
  // statement so the shared ROLLBACK TO helper stays in the js build.
  ignore(sql_closes_transaction(sql))
}

///|
fn engine_changes(db : EngineDb) -> Int64 {
  js_changes(db.handle)
}

///|
fn engine_last_insert_rowid(db : EngineDb) -> Int64 {
  js_last_insert_rowid(db.handle)
}

///|
fn engine_prepare(
  db : EngineDb,
  sql : String,
) -> Result[(EngineStmt, Int32), EngineError] {
  let handle = js_prepare(db.handle, sql)
  if handle == 0L {
    return Err(js_error(1))
  }
  Ok(({ db, handle, }, js_stmt_tail(handle)))
}

///|
fn engine_finalize(stmt : EngineStmt) -> Unit {
  ignore(stmt.db)
  js_finalize(stmt.handle)
}

///|
fn engine_reset(stmt : EngineStmt) -> Result[Unit, EngineError] {
  let rc = js_reset(stmt.handle)
  if rc == 0 {
    Ok(())
  } else {
    Err(js_error(rc))
  }
}

///|
fn engine_step(stmt : EngineStmt) -> Result[Int32, EngineError] {
  let rc = js_step(stmt.handle)
  if rc == SQLITE_ROW || rc == SQLITE_DONE {
    Ok(rc)
  } else {
    Err(js_error(rc))
  }
}

///|
fn check_bind(rc : Int32) -> Result[Unit, EngineError] {
  if rc == 0 {
    Ok(())
  } else {
    Err(js_error(rc))
  }
}

///|
fn engine_bind_null(
  stmt : EngineStmt,
  idx : Int32,
) -> Result[Unit, EngineError] {
  check_bind(js_bind_null(stmt.handle, idx))
}

///|
fn engine_bind_int64(
  stmt : EngineStmt,
  idx : Int32,
  value : Int64,
) -> Result[Unit, EngineError] {
  check_bind(js_bind_int64(stmt.handle, idx, value))
}

///|
fn engine_bind_double(
  stmt : EngineStmt,
  idx : Int32,
  value : Double,
) -> Result[Unit, EngineError] {
  check_bind(js_bind_double(stmt.handle, idx, value))
}

///|
fn engine_bind_text(
  stmt : EngineStmt,
  idx : Int32,
  value : String,
) -> Result[Unit, EngineError] {
  check_bind(js_bind_text(stmt.handle, idx, value))
}

///|
fn engine_bind_blob(
  stmt : EngineStmt,
  idx : Int32,
  value : Bytes,
) -> Result[Unit, EngineError] {
  check_bind(js_bind_blob(stmt.handle, idx, value))
}

///|
fn engine_column_count(stmt : EngineStmt) -> Int32 {
  js_column_count(stmt.handle)
}

///|
fn engine_column_name(stmt : EngineStmt, idx : Int32) -> String {
  js_column_name(stmt.handle, idx)
}

///|
fn engine_column_value(
  stmt : EngineStmt,
  idx : Int32,
) -> Result[@Sql.SqlValue, EngineError] {
  match js_column_kind(stmt.handle, idx) {
    1 => Ok(@Sql.SqlValue::Int(js_column_int64(stmt.handle, idx)))
    2 => Ok(@Sql.SqlValue::Double(js_column_double(stmt.handle, idx)))
    3 => Ok(@Sql.SqlValue::Text(js_column_text(stmt.handle, idx)))
    4 => Ok(@Sql.SqlValue::Bytes(js_column_blob(stmt.handle, idx)))
    _ => Ok(@Sql.SqlValue::Null)
  }
}
