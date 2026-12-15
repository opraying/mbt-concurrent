///|
extern "js" fn test_install_mock_d1_and_do(id : Int32, do_id : Int32) -> Unit =
  #| (id, doId) => {
  #|   const rows = new Map();
  #|   const mockD1 = {
  #|     prepare(sql) {
  #|       let bound = [];
  #|       const stmt = {
  #|         bind(...args) { bound = args; return stmt; },
  #|         async all() {
  #|           if (sql.includes("UNIQUE_FAIL")) {
  #|             const err = new Error("UNIQUE constraint failed: items.name");
  #|             err.cause = { message: "UNIQUE constraint failed: items.name", code: "SQLITE_CONSTRAINT" };
  #|             throw err;
  #|           }
  #|           if (sql.startsWith("INSERT")) {
  #|             rows.set(bound[0], { id: bound[0], name: bound[1], blob: bound[2] });
  #|             return { results: [], meta: { changes: 1 } };
  #|           }
  #|           if (sql.startsWith("SELECT")) {
  #|             return { results: Array.from(rows.values()), meta: { changes: 0 } };
  #|           }
  #|           return { results: [], meta: { changes: 0 } };
  #|         },
  #|       };
  #|       return stmt;
  #|     },
  #|     async batch(stmts) {
  #|       const out = [];
  #|       for (const s of stmts) out.push(await s.all());
  #|       return out;
  #|     },
  #|   };
  #|   const doStore = [];
  #|   const mockDoSql = {
  #|     exec(query, ...params) {
  #|       if (query.startsWith("INSERT")) {
  #|         doStore.push({ k: params[0], v: params[1] });
  #|         return { columnNames: [], rowsWritten: 1, toArray: () => [] };
  #|       }
  #|       return { columnNames: ["k", "v"], rowsWritten: 0, toArray: () => doStore.slice() };
  #|     },
  #|   };
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) {
  #|     globalThis.__mbtCfBridge = new Map();
  #|   }
  #|   globalThis.__mbtCfBridge.set(id, mockD1);
  #|   globalThis.__mbtCfBridge.set(doId, mockDoSql);
  #| }

///|
async test "SqlD1 executes queries, batch, bytes roundtrip and error classification on JS" {
  test_install_mock_d1_and_do(501, 502)
  let handle = @SqlD1.D1Handle::from_handle_id(501)
  let client = @SqlD1.D1Client::make(handle)
  assert_true(client.connection().is_open())
  let payload = b"hello-d1"
  match
    client
    .sql()
    .batch([
      client
      .sql()
      .unsafe_("INSERT INTO items VALUES (?, ?, ?)", params=[
        @Sql.SqlValue::Int(1L),
        @Sql.SqlValue::Text("alpha"),
        @Sql.SqlValue::Bytes(payload),
      ]),
      client
      .sql()
      .unsafe_("INSERT INTO items VALUES (?, ?, ?)", params=[
        @Sql.SqlValue::Int(2L),
        @Sql.SqlValue::Text("beta"),
        @Sql.SqlValue::Bytes(b"world"),
      ]),
    ]) {
    Success(batch_res) => assert_eq(batch_res.length(), 2)
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("D1 batch unexpected failure: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      fail("D1 batch interrupted")
  }
  match client.sql().unsafe_("SELECT id, name, blob FROM items").raw() {
    Success(res) => {
      assert_eq(res.rows.length(), 2)
      assert_eq(res.rows[0].get("name"), Some(@Sql.SqlValue::Text("alpha")))
      assert_eq(res.rows[0].get("blob"), Some(@Sql.SqlValue::Bytes(payload)))
    }
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("D1 select unexpected failure: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      fail("D1 select interrupted")
  }
  match client.sql().unsafe_("UNIQUE_FAIL").raw() {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(
        e.reason() is @Sql.SqlErrorReason::UniqueViolation(_, ..) ||
        e.message().contains("UNIQUE"),
      )
    Success(_) | Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      fail("expected unique violation error")
  }
  let do_client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(502),
  )
  match
    do_client
    .sql()
    .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
      @Sql.SqlValue::Text("k1"),
      @Sql.SqlValue::Int(42L),
    ])
    .raw() {
    Success(res) => assert_eq(res.rows_affected, 1L)
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("DO SQLite insert failure: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      fail("DO SQLite insert interrupted")
  }
  match do_client.sql().unsafe_("SELECT k, v FROM kv").raw() {
    Success(res) => {
      assert_eq(res.rows.length(), 1)
      assert_eq(res.rows[0].get("v"), Some(@Sql.SqlValue::Int(42L)))
    }
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("DO SQLite select failure: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      fail("DO SQLite select interrupted")
  }
}
