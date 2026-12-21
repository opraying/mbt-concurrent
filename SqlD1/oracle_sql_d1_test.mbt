///|
// Differential oracle test for SqlD1 (D1Client & DoSqliteClient) against live
// Effect 4.2.0 @effect/sql-d1 and @effect/sql-sqlite-do over node:sqlite-backed
// mock Cloudflare D1 and Durable Object SqlStorage bindings.
// Fixture: scripts/oracle/suites/sql_d1.mjs.

///|
extern "js" fn osd_install_d1(id : Int32) -> Unit =
  #| (id) => {
  #|   const { DatabaseSync } = process.getBuiltinModule("node:sqlite");
  #|   const db = new DatabaseSync(":memory:");
  #|   const seen = { begin: false };
  #|   const checkTx = (sql) => {
  #|     if (/^\s*(BEGIN|COMMIT|ROLLBACK)\b/i.test(sql)) {
  #|       seen.begin = true;
  #|       throw new Error("D1_ERROR: SQL transaction control is forbidden");
  #|     }
  #|   };
  #|   const runAll = (sql, params) => {
  #|     checkTx(sql);
  #|     const stmt = db.prepare(sql);
  #|     const hasCols = stmt.columns().length > 0;
  #|     if (hasCols) {
  #|       return { success: true, results: stmt.all(...params), meta: { changes: 0 } };
  #|     }
  #|     const info = stmt.run(...params);
  #|     return { success: true, results: [], meta: { changes: Number(info.changes), last_row_id: Number(info.lastInsertRowid) } };
  #|   };
  #|   const runRaw = (sql, params, rawOpts) => {
  #|     checkTx(sql);
  #|     const stmt = db.prepare(sql);
  #|     stmt.setReturnArrays(true);
  #|     const cols = stmt.columns().map((c) => c.name);
  #|     const rows = stmt.all(...params);
  #|     if (rawOpts && rawOpts.columnNames) {
  #|       return rows.length === 0 ? [] : [cols, ...rows];
  #|     }
  #|     return rows;
  #|   };
  #|   const binding = {
  #|     prepare(sql) {
  #|       const makeStmt = (bound) => ({
  #|         bind(...args) { return makeStmt(args); },
  #|         async all() { return runAll(sql, bound); },
  #|         async raw(rawOpts) { return runRaw(sql, bound, rawOpts); },
  #|         async run() { return runAll(sql, bound); },
  #|       });
  #|       return makeStmt([]);
  #|     },
  #|     async batch(stmts) {
  #|       if (stmts.length === 0) throw new Error("D1 batch() rejects empty statement array");
  #|       const out = [];
  #|       db.exec("BEGIN");
  #|       try {
  #|         for (const s of stmts) out.push(await s.all());
  #|         db.exec("COMMIT");
  #|         return out;
  #|       } catch (e) {
  #|         try { db.exec("ROLLBACK"); } catch (_) {}
  #|         throw e;
  #|       }
  #|     },
  #|   };
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) globalThis.__mbtCfBridge = new Map();
  #|   if (!globalThis.__mbtOracleD1Meta) globalThis.__mbtOracleD1Meta = new Map();
  #|   globalThis.__mbtCfBridge.set(id, binding);
  #|   globalThis.__mbtOracleD1Meta.set(id, { db, seen });
  #| }

///|
extern "js" fn osd_d1_begin_issued(id : Int32) -> Bool =
  #| (id) => Boolean(globalThis.__mbtOracleD1Meta?.get(id)?.seen?.begin)

///|
extern "js" fn osd_cleanup(id : Int32) -> Unit =
  #| (id) => {
  #|   const m = globalThis.__mbtOracleD1Meta?.get(id);
  #|   if (m && m.db) { try { m.db.close(); } catch (_) {} }
  #|   globalThis.__mbtOracleD1Meta?.delete(id);
  #| }

///|
extern "js" fn osd_install_do(
  id : Int32,
  with_storage : Bool,
  err_json : String,
) -> Unit =
  #| (id, withStorage, errJson) => {
  #|   const { DatabaseSync } = process.getBuiltinModule("node:sqlite");
  #|   const db = new DatabaseSync(":memory:");
  #|   const errSpec = errJson ? JSON.parse(errJson) : null;
  #|   let depth = 0;
  #|   const sql = {
  #|     exec(query, ...params) {
  #|       if (errSpec) {
  #|         const e = new Error(errSpec.message);
  #|         if (errSpec.code !== undefined) e.code = errSpec.code;
  #|         if (errSpec.errno !== undefined) e.errno = errSpec.errno;
  #|         if (errSpec.constraint !== undefined) e.constraint = errSpec.constraint;
  #|         throw e;
  #|       }
  #|       const stmt = db.prepare(query);
  #|       const cols = stmt.columns().map((c) => c.name);
  #|       if (cols.length > 0) {
  #|         stmt.setReturnArrays(true);
  #|         const rawRows = stmt.all(...params).map((row) =>
  #|           row.map((v) => (v instanceof Uint8Array ? v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength) : v))
  #|         );
  #|         return {
  #|           columnNames: cols,
  #|           rowsWritten: 0,
  #|           raw() { return rawRows[Symbol.iterator](); },
  #|           toArray() {
  #|             return rawRows.map((r) => {
  #|               const o = {};
  #|               for (let i = 0; i < cols.length; i++) o[cols[i]] = r[i];
  #|               return o;
  #|             });
  #|           },
  #|         };
  #|       }
  #|       const info = stmt.run(...params);
  #|       return {
  #|         columnNames: [],
  #|         rowsWritten: Number(info.changes),
  #|         raw() { return [][Symbol.iterator](); },
  #|         toArray() { return []; },
  #|       };
  #|     },
  #|   };
  #|   const storage = {
  #|     sql,
  #|     async transaction(fn) {
  #|       const sp = "do_sp_" + depth++;
  #|       db.exec("SAVEPOINT " + sp);
  #|       let rolledBack = false;
  #|       const txn = {
  #|         rollback() {
  #|           if (!rolledBack) {
  #|             rolledBack = true;
  #|             db.exec("ROLLBACK TO SAVEPOINT " + sp);
  #|           }
  #|         },
  #|       };
  #|       try {
  #|         const out = await fn(txn);
  #|         db.exec("RELEASE SAVEPOINT " + sp);
  #|         depth--;
  #|         return out;
  #|       } catch (e) {
  #|         if (!rolledBack) { try { db.exec("ROLLBACK TO SAVEPOINT " + sp); } catch (_) {} }
  #|         try { db.exec("RELEASE SAVEPOINT " + sp); } catch (_) {}
  #|         depth--;
  #|         throw e;
  #|       }
  #|     },
  #|   };
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) globalThis.__mbtCfBridge = new Map();
  #|   if (!globalThis.__mbtOracleD1Meta) globalThis.__mbtOracleD1Meta = new Map();
  #|   globalThis.__mbtCfBridge.set(id, withStorage ? storage : sql);
  #|   globalThis.__mbtOracleD1Meta.set(id, { db });
  #| }

///|
fn osd_val_to_json(v : @Sql.SqlValue) -> Json {
  match v {
    Null => Json::null()
    Bool(b) => Json::boolean(b)
    Int(i) => Json::number(i.to_double())
    Double(d) => Json::number(d)
    Numeric(s) | Text(s) | Uuid(s) => Json::string(s)
    Date(d) => Json::number(d.to_double())
    Time(t) | Timestamp(t) | Timestamptz(t) => Json::number(t.to_double())
    Bytes(b) => {
      let arr : Array[Json] = Array(capacity=b.length())
      for i = 0; i < b.length(); i = i + 1 {
        arr.push(Json::number(b[i].to_int().to_double()))
      }
      Json::object({ "bytes": Json::array(arr) })
    }
    Json(j) => j
    Array(xs) => Json::array(xs.map(osd_val_to_json))
  }
}

///|
fn osd_row_to_json(row : @Sql.Row) -> Json {
  let obj : Map[String, Json] = Map([])
  for pair in row.to_pairs() {
    obj[pair.0] = osd_val_to_json(pair.1)
  }
  Json::object(obj)
}

///|
fn osd_rows_to_json(rows : Array[@Sql.Row]) -> Json {
  Json::array(rows.map(osd_row_to_json))
}

///|
fn osd_values_to_json(rows : Array[Array[@Sql.SqlValue]]) -> Json {
  Json::array(rows.map(r => Json::array(r.map(osd_val_to_json))))
}

///|
fn[A] osd_unwrap(out : @Concurrent.Outcome[A, @Sql.SqlError]) -> A raise {
  match out {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("sql_d1 oracle unexpected sql error: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      fail("sql_d1 oracle unexpected interrupt")
    Defect(d) => fail("sql_d1 oracle unexpected defect: " + d.to_string())
  }
}

///|
fn[A] osd_err_to_json(out : @Concurrent.Outcome[A, @Sql.SqlError]) -> Json {
  match out {
    Success(_) => Json::object({ "ok": Json::boolean(true) })
    Failure(e) | FailureWithCleanup(e, _) => {
      let obj : Map[String, Json] = Map([
        ("ok", Json::boolean(false)),
        ("tag", Json::string(e.reason().tag())),
        ("retryable", Json::boolean(e.is_retryable())),
      ])
      match e.reason() {
        UniqueViolation(_, constraint~) =>
          obj["constraint"] = Json::string(constraint)
        _ => ()
      }
      Json::object(obj)
    }
    _ =>
      Json::object({
        "ok": Json::boolean(false),
        "tag": Json::string("Interrupted"),
      })
  }
}

///|
fn osd_camel_to_snake(s : String) -> String {
  let out = StringBuilder()
  let mut first = true
  for c in s {
    if c >= 'A' && c <= 'Z' {
      if !first {
        out.write_char('_')
      }
      out.write_char((c.to_int() + 32).unsafe_to_char())
    } else {
      out.write_char(c)
    }
    first = false
  }
  out.to_string()
}

///|
fn osd_snake_to_camel(s : String) -> String {
  let out = StringBuilder()
  let mut upper = false
  for c in s {
    if c == '_' {
      upper = true
    } else if upper && c >= 'a' && c <= 'z' {
      out.write_char((c.to_int() - 32).unsafe_to_char())
      upper = false
    } else {
      out.write_char(c)
      upper = false
    }
  }
  out.to_string()
}

///|
async fn osd_run_d1_crud() -> Json {
  osd_install_d1(9001)
  defer osd_cleanup(9001)
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9001))
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, qty INTEGER NOT NULL)",
      )
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .unsafe_("INSERT INTO items (id, name, qty) VALUES (?, ?, ?)", params=[
        @Sql.SqlValue::Int(1L),
        @Sql.SqlValue::Text("alpha"),
        @Sql.SqlValue::Int(10L),
      ])
      .execute(),
    ),
  )
  let ret = osd_unwrap(
    sql
    .unsafe_(
      "INSERT INTO items (id, name, qty) VALUES (?, ?, ?) RETURNING id, name, qty",
      params=[
        @Sql.SqlValue::Int(2L),
        @Sql.SqlValue::Text("beta"),
        @Sql.SqlValue::Int(20L),
      ],
    )
    .execute(),
  )
  let all1 = osd_unwrap(
    sql.unsafe_("SELECT id, name, qty FROM items ORDER BY id").execute(),
  )
  ignore(
    osd_unwrap(
      sql
      .unsafe_("UPDATE items SET qty = ? WHERE id = ?", params=[
        @Sql.SqlValue::Int(99L),
        @Sql.SqlValue::Int(1L),
      ])
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .unsafe_("DELETE FROM items WHERE id = ?", params=[@Sql.SqlValue::Int(2L)])
      .execute(),
    ),
  )
  let remaining = osd_unwrap(
    sql.unsafe_("SELECT id, name, qty FROM items ORDER BY id").execute(),
  )
  let empty = osd_unwrap(
    sql
    .unsafe_("SELECT id, name FROM items WHERE id = ?", params=[
      @Sql.SqlValue::Int(404L),
    ])
    .execute(),
  )
  Json::object({
    "ret": osd_rows_to_json(ret),
    "all1": osd_rows_to_json(all1),
    "remaining": osd_rows_to_json(remaining),
    "empty": osd_rows_to_json(empty),
  })
}

///|
async fn osd_run_d1_transforms() -> Json {
  osd_install_d1(9002)
  defer osd_cleanup(9002)
  let client = @SqlD1.D1Client::make(
    @SqlD1.D1Handle::from_handle_id(9002),
    config=@SqlD1.D1Config::make(
      transform_query_names=osd_camel_to_snake,
      transform_result_names=osd_snake_to_camel,
    ),
  )
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE user_records (user_id INTEGER PRIMARY KEY, display_name TEXT NOT NULL, is_admin INTEGER NOT NULL)",
      )
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["INSERT INTO user_records ", ""], [
        @Sql.insert([
          [
            ("userId", @Sql.SqlValue::Int(1L)),
            ("displayName", @Sql.SqlValue::Text("Ada")),
            ("isAdmin", @Sql.SqlValue::Int(1L)),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["INSERT INTO user_records ", ""], [
        @Sql.insert([
          [
            ("userId", @Sql.SqlValue::Int(2L)),
            ("displayName", @Sql.SqlValue::Text("Bob")),
            ("isAdmin", @Sql.SqlValue::Int(0L)),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["UPDATE user_records SET ", " WHERE user_id = ", ""], [
        @Sql.update(
          [
            ("userId", @Sql.SqlValue::Int(99L)),
            ("displayName", @Sql.SqlValue::Text("Ada L.")),
          ],
          omit=["userId"],
        ),
        @Sql.SqlValue::Int(1L),
      ])
      .execute(),
    ),
  )
  let transformed = osd_unwrap(
    sql
    .unsafe_(
      "SELECT user_id, display_name, is_admin FROM user_records ORDER BY user_id",
    )
    .execute(),
  )
  let plain = osd_unwrap(
    sql
    .without_transforms()
    .unsafe_(
      "SELECT user_id, display_name FROM user_records WHERE user_id = ?",
      params=[@Sql.SqlValue::Int(2L)],
    )
    .execute(),
  )
  Json::object({
    "transformed": osd_rows_to_json(transformed),
    "plain": osd_rows_to_json(plain),
  })
}

///|
async fn osd_run_d1_values_and_raw() -> Json {
  osd_install_d1(9003)
  defer osd_cleanup(9003)
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9003))
  let sql = client.sql()
  ignore(
    osd_unwrap(sql.unsafe_("CREATE TABLE a (id INTEGER, tag TEXT)").execute()),
  )
  ignore(
    osd_unwrap(sql.unsafe_("CREATE TABLE b (id INTEGER, tag TEXT)").execute()),
  )
  ignore(
    osd_unwrap(
      sql.unsafe_("INSERT INTO a VALUES (1, 'L1'), (2, 'L2')").execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql.unsafe_("INSERT INTO b VALUES (10, 'R1'), (20, 'R2')").execute(),
    ),
  )
  let dup_q = "SELECT a.id AS id, b.id AS id, a.tag AS tag, b.tag AS tag FROM a JOIN b ON b.id = a.id * 10 ORDER BY a.id"
  let vals = osd_unwrap(sql.unsafe_(dup_q).values())
  let objs = osd_unwrap(sql.unsafe_(dup_q).execute())
  let raw_sel = osd_unwrap(
    sql.unsafe_("SELECT id, tag FROM a ORDER BY id").raw(),
  )
  Json::object({
    "vals": osd_values_to_json(vals),
    "objs": osd_rows_to_json(objs),
    "rawSelRows": osd_rows_to_json(raw_sel.rows),
  })
}

///|
async fn osd_run_d1_batch() -> Json {
  osd_install_d1(9004)
  defer osd_cleanup(9004)
  let client = @SqlD1.D1Client::make(
    @SqlD1.D1Handle::from_handle_id(9004),
    config=@SqlD1.D1Config::make(
      transform_query_names=osd_camel_to_snake,
      transform_result_names=osd_snake_to_camel,
    ),
  )
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE batch_t (item_id INTEGER PRIMARY KEY, item_name TEXT NOT NULL UNIQUE)",
      )
      .execute(),
    ),
  )
  let empty_batch = osd_unwrap(sql.batch([]))
  let ok_batch = osd_unwrap(
    sql.batch([
      sql.unsafe_("INSERT INTO batch_t (item_id, item_name) VALUES (?, ?)", params=[
        @Sql.SqlValue::Int(1L),
        @Sql.SqlValue::Text("one"),
      ]),
      sql.unsafe_("INSERT INTO batch_t (item_id, item_name) VALUES (?, ?)", params=[
        @Sql.SqlValue::Int(2L),
        @Sql.SqlValue::Text("two"),
      ]),
      sql.unsafe_("SELECT item_id, item_name FROM batch_t ORDER BY item_id"),
    ]),
  )
  let fail_batch = sql.batch([
    sql.unsafe_("INSERT INTO batch_t (item_id, item_name) VALUES (?, ?)", params=[
      @Sql.SqlValue::Int(3L),
      @Sql.SqlValue::Text("three"),
    ]),
    sql.unsafe_("INSERT INTO batch_t (item_id, item_name) VALUES (?, ?)", params=[
      @Sql.SqlValue::Int(4L),
      @Sql.SqlValue::Text("one"),
    ]),
  ])
  let after_fail = osd_unwrap(
    sql
    .unsafe_("SELECT item_id, item_name FROM batch_t ORDER BY item_id")
    .execute(),
  )
  Json::object({
    "emptyLen": Json::number(empty_batch.length().to_double()),
    "okBatch": Json::array(ok_batch.map(osd_rows_to_json)),
    "failErr": osd_err_to_json(fail_batch),
    "afterFail": osd_rows_to_json(after_fail),
  })
}

///|
async fn osd_run_d1_tx_refusal() -> Json {
  osd_install_d1(9005)
  defer osd_cleanup(9005)
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9005))
  let res = client
    .sql()
    .with_transaction(async fn(tx) { tx.unsafe_("SELECT 1 AS n").execute() })
  let failed = match res {
    Failure(_) | FailureWithCleanup(_, _) | Defect(_) => true
    _ => false
  }
  Json::object({
    "failed": Json::boolean(failed),
    "beginIssued": Json::boolean(osd_d1_begin_issued(9005)),
  })
}

///|
async fn osd_run_d1_error(kind : String) -> Json {
  osd_install_d1(9006)
  defer osd_cleanup(9006)
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(9006))
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE t (id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE)",
      )
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(sql.unsafe_("INSERT INTO t VALUES (1, 'a@b.com')").execute()),
  )
  let out = match kind {
    "unique" => sql.unsafe_("INSERT INTO t VALUES (2, 'a@b.com')").execute()
    "not_null" => sql.unsafe_("INSERT INTO t VALUES (2, NULL)").execute()
    _ => sql.unsafe_("SELEC FROM broken").execute()
  }
  osd_err_to_json(out)
}

///|
async fn osd_run_do_crud() -> Json {
  osd_install_do(9010, true, "")
  defer osd_cleanup(9010)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9010),
    config=@SqlD1.DoSqliteConfig::make(
      transform_query_names=osd_camel_to_snake,
      transform_result_names=osd_snake_to_camel,
    ),
  )
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE doc_items (doc_id INTEGER PRIMARY KEY, doc_title TEXT NOT NULL, raw_blob BLOB)",
      )
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["INSERT INTO doc_items ", ""], [
        @Sql.insert([
          [
            ("docId", @Sql.SqlValue::Int(1L)),
            ("docTitle", @Sql.SqlValue::Text("first")),
            ("rawBlob", @Sql.SqlValue::Bytes(b"\x00\x01\x80\xff")),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql
      .sql(["INSERT INTO doc_items ", ""], [
        @Sql.insert([
          [
            ("docId", @Sql.SqlValue::Int(2L)),
            ("docTitle", @Sql.SqlValue::Text("second")),
            ("rawBlob", @Sql.SqlValue::Null),
          ],
        ]),
      ])
      .execute(),
    ),
  )
  let rows = osd_unwrap(
    sql
    .unsafe_(
      "SELECT doc_id, doc_title, raw_blob FROM doc_items ORDER BY doc_id",
    )
    .execute(),
  )
  let dup_vals = osd_unwrap(
    sql
    .unsafe_(
      "SELECT doc_id AS k, doc_title AS k FROM doc_items ORDER BY doc_id",
    )
    .values(),
  )
  Json::object({
    "rows": osd_rows_to_json(rows),
    "dupVals": osd_values_to_json(dup_vals),
  })
}

///|
async fn osd_run_do_tx_basic() -> Json {
  osd_install_do(9011, true, "")
  defer osd_cleanup(9011)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9011),
  )
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE ledger (id INTEGER PRIMARY KEY, amount INTEGER NOT NULL)",
      )
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx.unsafe_("INSERT INTO ledger VALUES (1, 100)").execute()
        tx.unsafe_("INSERT INTO ledger VALUES (2, 200)").execute().map(_ => ())
      }),
    ),
  )
  let after_commit = osd_unwrap(
    sql.unsafe_("SELECT id, amount FROM ledger ORDER BY id").execute(),
  )
  let rb_out = sql.with_transaction(async fn(tx) {
    let _ = tx.unsafe_("INSERT INTO ledger VALUES (3, 300)").execute()
    (
      @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("do-abort")) :
      @Concurrent.Outcome[Unit, @Sql.SqlError])
  })
  let rb_failed = match rb_out {
    Failure(_) | FailureWithCleanup(_, _) => true
    _ => false
  }
  let after_rollback = osd_unwrap(
    sql.unsafe_("SELECT id, amount FROM ledger ORDER BY id").execute(),
  )
  Json::object({
    "afterCommit": osd_rows_to_json(after_commit),
    "rbFailed": Json::boolean(rb_failed),
    "afterRollback": osd_rows_to_json(after_rollback),
  })
}

///|
async fn osd_run_do_tx_nested() -> Json {
  osd_install_do(9012, true, "")
  defer osd_cleanup(9012)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9012),
  )
  let sql = client.sql()
  ignore(
    osd_unwrap(
      sql
      .unsafe_(
        "CREATE TABLE events (id INTEGER PRIMARY KEY, label TEXT NOT NULL)",
      )
      .execute(),
    ),
  )
  ignore(
    osd_unwrap(
      sql.with_transaction(async fn(tx) {
        let _ = tx.unsafe_("INSERT INTO events VALUES (1, 'outer-1')").execute()
        let _ = tx.with_transaction(async fn(sp1) {
          sp1
          .unsafe_("INSERT INTO events VALUES (2, 'inner-ok')")
          .execute()
          .map(_ => ())
        })
        let _ = tx.with_transaction(async fn(sp2) {
          let _ = sp2
            .unsafe_("INSERT INTO events VALUES (3, 'inner-rb')")
            .execute()
          (
            @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("inner-fail")) :
            @Concurrent.Outcome[Unit, @Sql.SqlError])
        })
        tx
        .unsafe_("INSERT INTO events VALUES (4, 'outer-2')")
        .execute()
        .map(_ => ())
      }),
    ),
  )
  let after_nested = osd_unwrap(
    sql.unsafe_("SELECT id, label FROM events ORDER BY id").execute(),
  )
  let _ = sql.with_transaction(async fn(tx) {
    let _ = tx.unsafe_("INSERT INTO events VALUES (10, 'outer-rb')").execute()
    let _ = tx.with_transaction(async fn(sp) {
      sp
      .unsafe_("INSERT INTO events VALUES (11, 'inner-then-outer-rb')")
      .execute()
      .map(_ => ())
    })
    (
      @Concurrent.Outcome::Failure(@Sql.SqlError::unknown("outer-fail")) :
      @Concurrent.Outcome[Unit, @Sql.SqlError])
  })
  let after_outer_rb = osd_unwrap(
    sql.unsafe_("SELECT id, label FROM events ORDER BY id").execute(),
  )
  Json::object({
    "afterNested": osd_rows_to_json(after_nested),
    "afterOuterRb": osd_rows_to_json(after_outer_rb),
  })
}

///|
async fn osd_run_do_tx_no_storage() -> Json {
  osd_install_do(9013, false, "")
  defer osd_cleanup(9013)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9013),
  )
  let out = client
    .sql()
    .with_transaction(async fn(tx) { tx.unsafe_("SELECT 1 AS n").execute() })
  osd_err_to_json(out)
}

///|
async fn osd_run_do_classify_error(err_spec : Json) -> Json {
  osd_install_do(9014, true, err_spec.stringify())
  defer osd_cleanup(9014)
  let client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(9014),
  )
  let out = client.sql().unsafe_("SELECT 1").execute()
  osd_err_to_json(out)
}

///|
async test "oracle sql_d1: SqlD1 matches live @effect/sql-d1 and @effect/sql-sqlite-do 4.2.0" {
  let recorded : Map[String, Json] = Map([])
  recorded["d1_crud"] = osd_run_d1_crud()
  recorded["d1_transforms"] = osd_run_d1_transforms()
  recorded["d1_values_and_raw"] = osd_run_d1_values_and_raw()
  recorded["d1_batch"] = osd_run_d1_batch()
  recorded["d1_tx_refusal"] = osd_run_d1_tx_refusal()
  for kind in ["unique", "not_null", "syntax"] {
    recorded["d1_error/" + kind] = osd_run_d1_error(kind)
  }
  recorded["do_crud_and_transforms"] = osd_run_do_crud()
  recorded["do_tx_commit_and_rollback"] = osd_run_do_tx_basic()
  recorded["do_tx_nested_savepoints"] = osd_run_do_tx_nested()
  recorded["do_tx_no_storage"] = osd_run_do_tx_no_storage()
  recorded["d1_batch_ordering"] = osd_run_d1_batch_ordering()
  recorded["d1_batch_failure_positions"] = osd_run_d1_batch_failure_positions()
  recorded["d1_batch_transforms"] = osd_run_d1_batch_transforms()
  recorded["d1_values_raw_edges"] = osd_run_d1_values_raw_edges()
  recorded["d1_helpers_params"] = osd_run_d1_helpers_params()
  for
    kind in [
      "check", "foreign_key", "missing_table", "missing_column", "too_many_values",
      "unknown_function",
    ] {
    recorded["d1_error_more/" + kind] = osd_run_d1_error_more(kind)
  }
  recorded["d1_returning_upsert"] = osd_run_d1_returning_upsert()
  recorded["d1_aggregates_joins"] = osd_run_d1_aggregates_joins()
  recorded["d1_batch_params"] = osd_run_d1_batch_params()
  recorded["do_values_raw_edges"] = osd_run_do_values_raw_edges()
  recorded["do_tx_non_sql_errors"] = osd_run_do_tx_non_sql_errors()
  recorded["do_tx_nested_three"] = osd_run_do_tx_nested_three()
  recorded["do_tx_result_reuse"] = osd_run_do_tx_result_reuse()
  recorded["do_tx_interrupt"] = osd_run_do_tx_interrupt()
  recorded["do_manual_savepoint"] = osd_run_do_manual_savepoint()
  recorded["do_errors_real"] = osd_run_do_errors_real()
  recorded["do_without_transforms"] = osd_run_do_without_transforms()
  recorded["do_helpers"] = osd_run_do_helpers()
  recorded["do_tx_sql_client"] = osd_run_do_tx_sql_client()
  recorded["do_schema_objects"] = osd_run_do_schema_objects()
  // Run all do_classify_error cases dynamically from the fixture
  if @json.parse(oracle_sql_d1_fixture) is Object(top) &&
    top.get("cases") is Some(Array(cases)) {
    for c in cases {
      if c is Object(co) &&
        co.get("op") is Some(String("do_classify_error")) &&
        co.get("in") is Some(Object(inp)) &&
        inp.get("id") is Some(String(eid)) &&
        inp.get("err") is Some(err_spec) {
        recorded["do_classify_error/" + eid] = osd_run_do_classify_error(
          err_spec,
        )
      }
    }
  }
  if @json.parse(oracle_sql_d1_fixture) is Object(root) &&
    root.get("cases") is Some(Array(cs)) {
    for c in cs {
      if c is Object(co) &&
        co.get("op") is Some(String(op)) &&
        co.get("in") is Some(inp) {
        match op {
          "d1_w22_query" =>
            if inp is Object(io) && io.get("id") is Some(String(id)) {
              recorded["d1_w22_query/" + id] = osd_run_d1_w22_query(inp)
            }
          "d1_w22_error" =>
            if inp is Object(io) && io.get("id") is Some(String(id)) {
              recorded["d1_w22_error/" + id] = osd_run_d1_w22_error(inp)
            }
          "do_w22" =>
            if inp is Object(io) && io.get("kind") is Some(String(k)) {
              recorded["do_w22/" + k] = osd_run_do_w22(k)
            }
          _ => ()
        }
      }
    }
  }
  oracle_check("sql_d1", oracle_sql_d1_fixture, oracle_sql_d1_allowlist, (
    op,
    input,
  ) => {
    let key = match op {
      "d1_error_more" =>
        match input {
          Object(o) =>
            match o.get("kind") {
              Some(String(k)) => "d1_error_more/" + k
              _ => op
            }
          _ => op
        }
      "d1_error" =>
        match input {
          Object(o) =>
            match o.get("kind") {
              Some(String(k)) => "d1_error/" + k
              _ => op
            }
          _ => op
        }
      "do_classify_error" =>
        match input {
          Object(o) =>
            match o.get("id") {
              Some(String(eid)) => "do_classify_error/" + eid
              _ => op
            }
          _ => op
        }
      "d1_w22_query" | "d1_w22_error" =>
        match input {
          Object(o) =>
            match o.get("id") {
              Some(String(id)) => op + "/" + id
              _ => op
            }
          _ => op
        }
      "do_w22" =>
        match input {
          Object(o) =>
            match o.get("kind") {
              Some(String(k)) => op + "/" + k
              _ => op
            }
          _ => op
        }
      _ => op
    }
    recorded.get(key).unwrap_or(Json::string("missing " + key))
  })
}
