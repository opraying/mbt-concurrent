///|
extern "js" fn test_install_mock_d1_and_do(id : Int32, do_id : Int32) -> Unit =
  #| (id, doId) => {
  #|   const rows = new Map();
  #|   const seenBegin = { d1: false, doSqlite: false, emptyBatchCalled: false };
  #|   const mockD1 = {
  #|     prepare(sql) {
  #|       let bound = [];
  #|       const stmt = {
  #|         bind(...args) { bound = args; return stmt; },
  #|         async all() {
  #|           if (/^\s*(BEGIN|COMMIT|ROLLBACK)\b/i.test(sql)) {
  #|             seenBegin.d1 = true;
  #|             throw new Error("D1_ERROR: SQL transaction control is forbidden");
  #|           }
  #|           if (sql.includes("UNIQUE_FAIL")) {
  #|             const err = new Error("UNIQUE constraint failed: items.name");
  #|             err.cause = { message: "UNIQUE constraint failed: items.name", code: "SQLITE_CONSTRAINT" };
  #|             throw err;
  #|           }
  #|           if (sql.trimStart().toUpperCase().startsWith("INSERT")) {
  #|             // Real Cloudflare D1 returns BLOB columns as Array<number> and supports BIGINT
  #|             const blobArr = bound[2] instanceof Uint8Array ? Array.from(bound[2]) : bound[2];
  #|             rows.set(bound[0], {
  #|               id: bound[0],
  #|               name: bound[1],
  #|               blob: blobArr,
  #|               big: 9223372036854775000n,
  #|             });
  #|             return { results: [], meta: { changes: 1 } };
  #|           }
  #|           if (sql.trimStart().toUpperCase().startsWith("SELECT")) {
  #|             return { results: Array.from(rows.values()), meta: { changes: 0 } };
  #|           }
  #|           return { results: [], meta: { changes: 0 } };
  #|         },
  #|       };
  #|       return stmt;
  #|     },
  #|     async batch(stmts) {
  #|       if (stmts.length === 0) {
  #|         seenBegin.emptyBatchCalled = true;
  #|         throw new Error("D1 batch() rejects empty statement array");
  #|       }
  #|       const out = [];
  #|       for (const s of stmts) out.push(await s.all());
  #|       return out;
  #|     },
  #|   };
  #|   let doStore = [];
  #|   const mockDoStorage = {
  #|     sql: {
  #|       exec(query, ...params) {
  #|         if (/^\s*(BEGIN|COMMIT|ROLLBACK)\b/i.test(query)) {
  #|           seenBegin.doSqlite = true;
  #|           throw new Error("DO storage.sql.exec() forbids SQL BEGIN/COMMIT");
  #|         }
  #|         if (query.trimStart().toUpperCase().startsWith("INSERT")) {
  #|           doStore.push({ k: params[0], v: params[1] });
  #|           return { columnNames: [], rowsWritten: 1, toArray: () => [] };
  #|         }
  #|         return { columnNames: ["k", "v"], rowsWritten: 0, toArray: () => doStore.slice() };
  #|       },
  #|     },
  #|     transactionSync(fn) {
  #|       const snap = doStore.slice();
  #|       try {
  #|         return fn();
  #|       } catch (e) {
  #|         doStore = snap;
  #|         throw e;
  #|       }
  #|     },
  #|   };
  #|   globalThis.__mbtD1TestFlags = seenBegin;
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) {
  #|     globalThis.__mbtCfBridge = new Map();
  #|   }
  #|   globalThis.__mbtCfBridge.set(id, mockD1);
  #|   globalThis.__mbtCfBridge.set(doId, mockDoStorage);
  #| }

///|
extern "js" fn test_d1_flags_ok() -> Bool =
  #| () => {
  #|   const f = globalThis.__mbtD1TestFlags;
  #|   return Boolean(f && !f.d1 && !f.doSqlite && !f.emptyBatchCalled);
  #| }

///|
async test "SqlD1 executes queries, real Array<number> BLOB, lossless BigInt, empty batch, transactionSync and rejects BEGIN on JS" {
  test_install_mock_d1_and_do(501, 502)
  let handle = @SqlD1.D1Handle::from_handle_id(501)
  let client = @SqlD1.D1Client::make(handle)
  assert_true(client.connection().is_open())

  // Empty batch must short-circuit without calling db.batch([])
  match client.sql().batch([]) {
    Success(items) => assert_eq(items.length(), 0)
    _ => fail("empty D1 batch must return Success([])")
  }

  let payload = b"\x00\x01hello-d1\xff"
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
  match
    client.sql().unsafe_("\n\tselect\n  id, name, blob, big FROM items").raw() {
    Success(res) => {
      assert_eq(res.command, "SELECT")
      assert_eq(res.rows.length(), 2)
      assert_eq(res.rows[0].get("name"), Some(@Sql.SqlValue::Text("alpha")))
      // Real D1 Array<number> BLOB decodes losslessly back to Bytes
      assert_eq(res.rows[0].get("blob"), Some(@Sql.SqlValue::Bytes(payload)))
      // BigInt decodes losslessly without Float64 truncation
      assert_eq(
        res.rows[0].get("big"),
        Some(@Sql.SqlValue::Int(9223372036854775000L)),
      )
      // Prototype keys (e.g. toString) must not leak Object.prototype properties
      assert_eq(res.rows[0].get("toString"), None)
    }
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("D1 select unexpected failure: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      fail("D1 select interrupted")
  }
  match
    client
    .sql()
    .with_transaction(async fn(tx) {
      tx.unsafe_("SELECT 1").execute().map(_ => ())
    }) {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(e.message().contains("batch"))
    _ => fail("D1 with_transaction must fail cleanly without issuing BEGIN")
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
    .with_transaction(async fn(tx) {
      tx.unsafe_("SELECT 1").execute().map(_ => ())
    }) {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(e.message().contains("transaction_sync"))
    _ => fail("DO with_transaction must fail cleanly without issuing BEGIN")
  }
  let committed = do_client.transaction_sync(() => {
    ignore(
      do_client.exec_sync("INSERT INTO kv VALUES (?, ?)", params=[
        @Sql.SqlValue::Text("k1"),
        @Sql.SqlValue::Int(42L),
      ]),
    )
    123
  })
  assert_eq(committed, 123)
  let rolled_back = try {
    do_client.transaction_sync(() => {
      ignore(
        do_client.exec_sync("INSERT INTO kv VALUES (?, ?)", params=[
          @Sql.SqlValue::Text("k_rolled_back"),
          @Sql.SqlValue::Int(99L),
        ]),
      )
      raise @Sql.SqlError::unknown("abort tx", operation="test")
    })
    false
  } catch {
    _ => true
  }
  assert_true(rolled_back)
  match do_client.sql().unsafe_("SELECT k, v FROM kv").raw() {
    Success(res) => {
      assert_eq(res.rows.length(), 1)
      assert_eq(res.rows[0].get("k"), Some(@Sql.SqlValue::Text("k1")))
      assert_eq(res.rows[0].get("v"), Some(@Sql.SqlValue::Int(42L)))
    }
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("DO SQLite select failure: " + e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      fail("DO SQLite select interrupted")
  }
  assert_true(test_d1_flags_ok())
}

///|
extern "js" fn test_install_d1_error_and_slow_mock(id : Int32) -> Unit =
  #| (id) => {
  #|   const mockD1 = {
  #|     prepare(sql) {
  #|       const stmt = {
  #|         bind() { return stmt; },
  #|         async all() {
  #|           if (sql.includes("SOFT_ERR")) {
  #|             return { success: false, error: "D1 soft error from response", results: [] };
  #|           }
  #|           if (sql.includes("SLOW_QUERY")) {
  #|             return await new Promise((resolve) => setTimeout(() => resolve({ success: true, results: [], meta: {} }), 500));
  #|           }
  #|           return { success: true, results: [], meta: { changes: 0 } };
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
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) {
  #|     globalThis.__mbtCfBridge = new Map();
  #|   }
  #|   globalThis.__mbtCfBridge.set(id, mockD1);
  #| }

///|
async test "SqlD1 surfaces response.error / success=false in execute and batch and propagates cancellation" {
  test_install_d1_error_and_slow_mock(503)
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(503))

  // Single query returning { success: false, error: ... } must surface Failure
  match client.sql().unsafe_("SELECT SOFT_ERR").raw() {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(e.message().contains("D1 soft error from response"))
    _ => fail("expected Failure on D1 success=false response")
  }

  // Batch containing a { success: false, error: ... } element must surface Failure
  match
    client
    .sql()
    .batch([
      client.sql().unsafe_("SELECT 1"),
      client.sql().unsafe_("SELECT SOFT_ERR"),
    ]) {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(e.message().contains("D1 soft error from response"))
    _ => fail("expected Failure on D1 batch item success=false")
  }

  // Cancelling a pending D1 query must yield Interrupted, not Failure(SqlError)
  let observed : Ref[String] = { val: "", }
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      match client.sql().unsafe_("SELECT SLOW_QUERY").raw() {
        Interrupted(_) | InterruptedWithCleanup(_, _) =>
          observed.val = "interrupted"
        Failure(e) | FailureWithCleanup(e, _) =>
          observed.val = "failure:" + e.message()
        Success(_) => observed.val = "success"
        Defect(d) => observed.val = "defect:" + d.to_string()
      }
    })
    @async.sleep(20)
    task.cancel()
  })
  assert_eq(observed.val, "interrupted")
}
