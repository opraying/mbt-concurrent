///|
extern "js" fn test_install_mock_d1_and_do(id : Int32, do_id : Int32) -> Unit =
  #| (id, doId) => {
  #|   const rows = new Map();
  #|   const seenBegin = {
  #|     d1: false,
  #|     doSqlite: false,
  #|     emptyBatchCalled: false,
  #|     d1RawUsed: false,
  #|     doRawUsed: false,
  #|   };
  #|   const mockD1 = {
  #|     prepare(sql) {
  #|       let bound = [];
  #|       const stmt = {
  #|         bind(...args) { bound = args; return stmt; },
  #|         async raw(opts) {
  #|           seenBegin.d1RawUsed = true;
  #|           if (/^\s*(BEGIN|COMMIT|ROLLBACK)\b/i.test(sql)) {
  #|             seenBegin.d1 = true;
  #|             throw new Error("D1_ERROR: SQL transaction control is forbidden");
  #|           }
  #|           if (sql.includes("UNIQUE_FAIL")) {
  #|             const err = new Error("UNIQUE constraint failed: items.name");
  #|             err.cause = { message: "UNIQUE constraint failed: items.name", code: "SQLITE_CONSTRAINT" };
  #|             throw err;
  #|           }
  #|           if (sql.includes("DUP_COLS")) {
  #|             const out = [
  #|               [1, 2, "first", "second"],
  #|               [10, 20, "third", "fourth"],
  #|             ];
  #|             if (opts && opts.columnNames) {
  #|               return [["id", "id", "tag", "tag"], ...out];
  #|             }
  #|             return out;
  #|           }
  #|           if (sql.trimStart().toUpperCase().startsWith("SELECT")) {
  #|             const vals = Array.from(rows.values());
  #|             if (vals.length === 0) return [];
  #|             const rawRows = vals.map((r) => [r.id, r.name, r.blob, r.big]);
  #|             if (opts && opts.columnNames) {
  #|               return [["id", "name", "blob", "big"], ...rawRows];
  #|             }
  #|             return rawRows;
  #|           }
  #|           return [];
  #|         },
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
  #|         if (query.includes("DUP_COLS")) {
  #|           return {
  #|             columnNames: ["id", "id", "tag", "tag"],
  #|             rowsWritten: 0,
  #|             raw() {
  #|               seenBegin.doRawUsed = true;
  #|               return [
  #|                 [1, 2, "first", "second"],
  #|                 [10, 20, "third", "fourth"],
  #|               ][Symbol.iterator]();
  #|             },
  #|             toArray() {
  #|               return [
  #|                 { id: 2, tag: "second" },
  #|                 { id: 20, tag: "fourth" },
  #|               ];
  #|             },
  #|           };
  #|         }
  #|         if (query.trimStart().toUpperCase().startsWith("INSERT")) {
  #|           doStore.push([params[0], params[1]]);
  #|           return {
  #|             columnNames: [],
  #|             rowsWritten: 1,
  #|             raw() {
  #|               seenBegin.doRawUsed = true;
  #|               return [][Symbol.iterator]();
  #|             },
  #|             toArray: () => [],
  #|           };
  #|         }
  #|         return {
  #|           columnNames: ["k", "v"],
  #|           rowsWritten: 0,
  #|           raw() {
  #|             seenBegin.doRawUsed = true;
  #|             return doStore.slice()[Symbol.iterator]();
  #|           },
  #|           toArray: () => doStore.map((r) => ({ k: r[0], v: r[1] })),
  #|         };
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
  #|     async transaction(fn) {
  #|       const snap = doStore.slice();
  #|       let rolledBack = false;
  #|       const txn = {
  #|         rollback() {
  #|           rolledBack = true;
  #|         },
  #|       };
  #|       try {
  #|         const out = await fn(txn);
  #|         if (rolledBack) {
  #|           doStore = snap;
  #|         }
  #|         return out;
  #|       } catch (e) {
  #|         doStore = snap;
  #|         throw e;
  #|       }
  #|     },
  #|   };
  #|   if (!globalThis.__mbtD1TestFlags) globalThis.__mbtD1TestFlags = {};
  #|   globalThis.__mbtD1TestFlags[id] = seenBegin;
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) {
  #|     globalThis.__mbtCfBridge = new Map();
  #|   }
  #|   globalThis.__mbtCfBridge.set(id, mockD1);
  #|   globalThis.__mbtCfBridge.set(doId, mockDoStorage);
  #| }

///|
extern "js" fn test_d1_flags_ok(id : Int32) -> Bool =
  #| (id) => {
  #|   const f = globalThis.__mbtD1TestFlags && globalThis.__mbtD1TestFlags[id];
  #|   return Boolean(f && !f.d1 && !f.doSqlite && !f.emptyBatchCalled && f.d1RawUsed && f.doRawUsed);
  #| }

///|
extern "js" fn test_do_no_begin_flag(id : Int32) -> Bool =
  #| (id) => {
  #|   const f = globalThis.__mbtD1TestFlags && globalThis.__mbtD1TestFlags[id];
  #|   return Boolean(f && !f.doSqlite && f.doRawUsed);
  #| }

///|
async test "SqlD1 executes queries, raw duplicate columns, BLOB, lossless BigInt, empty batch, transactionSync and rejects D1 BEGIN on JS" {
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
  // Duplicate column names on D1 must preserve all columns in positional order via stmt.raw({ columnNames: true })
  match client.sql().unsafe_("SELECT 1 AS id, 2 AS id -- DUP_COLS").raw() {
    Success(res) => {
      assert_eq(res.columns.length(), 4)
      assert_eq(res.columns[0].name, "id")
      assert_eq(res.columns[1].name, "id")
      assert_eq(res.columns[2].name, "tag")
      assert_eq(res.columns[3].name, "tag")
      assert_eq(res.rows.length(), 2)
      assert_eq(res.rows[0].length(), 4)
      assert_eq(res.rows[0].columns(), ["id", "id", "tag", "tag"])
      assert_eq(res.rows[0].at(0), Some(@Sql.SqlValue::Int(1L)))
      assert_eq(res.rows[0].at(1), Some(@Sql.SqlValue::Int(2L)))
      assert_eq(res.rows[0].at(2), Some(@Sql.SqlValue::Text("first")))
      assert_eq(res.rows[0].at(3), Some(@Sql.SqlValue::Text("second")))
      assert_eq(res.rows[0].get("id"), Some(@Sql.SqlValue::Int(2L)))
      assert_eq(res.rows[0].to_pairs(), [
        ("id", @Sql.SqlValue::Int(1L)),
        ("id", @Sql.SqlValue::Int(2L)),
        ("tag", @Sql.SqlValue::Text("first")),
        ("tag", @Sql.SqlValue::Text("second")),
      ])
      assert_eq(res.rows[1].at(0), Some(@Sql.SqlValue::Int(10L)))
      assert_eq(res.rows[1].at(1), Some(@Sql.SqlValue::Int(20L)))
    }
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("D1 duplicate-column select failed: " + e.message())
    _ => fail("D1 duplicate-column select interrupted")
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
  // Duplicate column names on DO SQLite must preserve all columns in positional order via cursor.raw()
  match do_client.sql().unsafe_("SELECT 1 AS id, 2 AS id -- DUP_COLS").raw() {
    Success(res) => {
      assert_eq(res.columns.length(), 4)
      assert_eq(res.columns[0].name, "id")
      assert_eq(res.columns[1].name, "id")
      assert_eq(res.rows.length(), 2)
      assert_eq(res.rows[0].length(), 4)
      assert_eq(res.rows[0].at(0), Some(@Sql.SqlValue::Int(1L)))
      assert_eq(res.rows[0].at(1), Some(@Sql.SqlValue::Int(2L)))
      assert_eq(res.rows[0].at(2), Some(@Sql.SqlValue::Text("first")))
      assert_eq(res.rows[0].at(3), Some(@Sql.SqlValue::Text("second")))
      assert_eq(res.rows[0].get("id"), Some(@Sql.SqlValue::Int(2L)))
      assert_eq(res.rows[1].at(0), Some(@Sql.SqlValue::Int(10L)))
      assert_eq(res.rows[1].at(1), Some(@Sql.SqlValue::Int(20L)))
    }
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("DO duplicate-column select failed: " + e.message())
    _ => fail("DO duplicate-column select interrupted")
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
  assert_true(test_d1_flags_ok(501))
}

///|
async test "DoSqliteClient async with_transaction commits, rolls back on failure/defect/interruption, and supports nested transactions" {
  test_install_mock_d1_and_do(504, 505)
  let do_client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(505),
  )

  // 1. Commit via do_client.with_transaction + after_commit + in_transaction
  let after_commit_count : Ref[Int32] = { val: 0, }
  let seen_in_tx : Ref[Bool] = { val: false, }
  assert_eq(do_client.in_transaction(), false)
  match
    do_client.with_transaction(async fn(tx) {
      seen_in_tx.val = tx.in_transaction()
      let _ = tx.after_commit(() => {
        after_commit_count.val = after_commit_count.val + 1
      })
      tx
      .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
        @Sql.SqlValue::Text("async_ok"),
        @Sql.SqlValue::Int(100L),
      ])
      .execute()
      .map(_ => 777)
    }) {
    Success(v) => assert_eq(v, 777)
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("DO async tx commit failed: " + e.message())
    _ => fail("DO async tx commit unexpected outcome")
  }
  assert_true(seen_in_tx.val)
  assert_eq(after_commit_count.val, 1)
  assert_eq(do_client.in_transaction(), false)

  // 2. Rollback on Failure(SqlError) via sql().with_transaction
  let err_out : @Concurrent.Outcome[Unit, @Sql.SqlError] = do_client
    .sql()
    .with_transaction(async fn(tx) {
      let _ = tx.after_commit(() => {
        after_commit_count.val = after_commit_count.val + 100
      })
      let _ = tx
        .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
          @Sql.SqlValue::Text("rolled_back_err"),
          @Sql.SqlValue::Int(200L),
        ])
        .execute()
      Failure(@Sql.SqlError::unknown("boom", operation="test"))
    })
  match err_out {
    Failure(e) | FailureWithCleanup(e, _) => assert_eq(e.message(), "boom")
    _ => fail("expected Failure on DO async tx error rollback")
  }
  assert_eq(after_commit_count.val, 1)

  // 3. Rollback on Defect
  let defect_out : @Concurrent.Outcome[Unit, @Sql.SqlError] = do_client.with_transaction(async fn(
      tx,
    ) {
      let _ = tx.after_commit(() => {
        after_commit_count.val = after_commit_count.val + 100
      })
      let _ = tx
        .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
          @Sql.SqlValue::Text("rolled_back_defect"),
          @Sql.SqlValue::Int(300L),
        ])
        .execute()
      Defect({ message: "fatal defect", location: "test", })
    },
  )
  match defect_out {
    Defect(d) => assert_true(d.message.contains("fatal defect"))
    _ => fail("expected Defect preserved on DO async tx rollback")
  }
  assert_eq(after_commit_count.val, 1)

  // 4. Rollback on Interruption (task cancellation during async work inside tx)
  let cancel_outcome : Ref[String] = { val: "", }
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      let out : @Concurrent.Outcome[Unit, @Sql.SqlError] = do_client.with_transaction(async fn(
          tx,
        ) {
          let _ = tx.after_commit(() => {
            after_commit_count.val = after_commit_count.val + 100
          })
          let _ = tx
            .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
              @Sql.SqlValue::Text("rolled_back_cancel"),
              @Sql.SqlValue::Int(400L),
            ])
            .execute()
          @async.sleep(500)
          Success(())
        },
      )
      match out {
        Interrupted(_) | InterruptedWithCleanup(_, _) =>
          cancel_outcome.val = "interrupted"
        Failure(e) | FailureWithCleanup(e, _) =>
          cancel_outcome.val = "failure:" + e.message()
        Success(_) => cancel_outcome.val = "success"
        Defect(d) => cancel_outcome.val = "defect:" + d.message
      }
    })
    @async.sleep(20)
    task.cancel()
  })
  assert_eq(cancel_outcome.val, "interrupted")
  assert_eq(after_commit_count.val, 1)

  // 5. Nested transaction: inner rollback caught by outer, inner commit preserved by outer
  match
    do_client.with_transaction(async fn(outer) {
      let _ = outer
        .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
          @Sql.SqlValue::Text("outer_kept"),
          @Sql.SqlValue::Int(500L),
        ])
        .execute()
      let inner_fail : @Concurrent.Outcome[Unit, @Sql.SqlError] = outer.with_transaction(async fn(
          inner,
        ) {
          let _ = inner.after_commit(() => {
            after_commit_count.val = after_commit_count.val + 100
          })
          let _ = inner
            .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
              @Sql.SqlValue::Text("inner_rolled_back"),
              @Sql.SqlValue::Int(501L),
            ])
            .execute()
          Failure(@Sql.SqlError::unknown("inner fail", operation="test"))
        },
      )
      assert_true(inner_fail is Failure(_))
      let inner_ok : @Concurrent.Outcome[Unit, @Sql.SqlError] = outer.with_transaction(async fn(
          inner,
        ) {
          let _ = inner.after_commit(() => {
            after_commit_count.val = after_commit_count.val + 1
          })
          inner
          .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
            @Sql.SqlValue::Text("inner_kept"),
            @Sql.SqlValue::Int(502L),
          ])
          .execute()
          .map(_ => ())
        },
      )
      inner_ok
    }) {
    Success(_) => ()
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("nested DO tx failed: " + e.message())
    _ => fail("nested DO tx unexpected outcome")
  }
  assert_eq(after_commit_count.val, 2)

  // 6. Nested commit inside outer rollback -> both rolled back
  let outer_abort_out : @Concurrent.Outcome[Unit, @Sql.SqlError] = do_client.with_transaction(async fn(
      outer,
    ) {
      let _ = outer
        .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
          @Sql.SqlValue::Text("outer_aborted"),
          @Sql.SqlValue::Int(600L),
        ])
        .execute()
      let _ = outer.with_transaction(async fn(inner) {
        inner
        .unsafe_("INSERT INTO kv VALUES (?, ?)", params=[
          @Sql.SqlValue::Text("inner_also_aborted"),
          @Sql.SqlValue::Int(601L),
        ])
        .execute()
        .map(_ => ())
      })
      Failure(@Sql.SqlError::unknown("abort outer", operation="test"))
    },
  )
  match outer_abort_out {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_eq(e.message(), "abort outer")
    _ => fail("expected Failure on outer abort")
  }

  // Final state must contain ONLY async_ok, outer_kept, inner_kept
  match do_client.sql().unsafe_("SELECT k, v FROM kv").raw() {
    Success(res) => {
      assert_eq(res.rows.length(), 3)
      assert_eq(res.rows[0].get("k"), Some(@Sql.SqlValue::Text("async_ok")))
      assert_eq(res.rows[1].get("k"), Some(@Sql.SqlValue::Text("outer_kept")))
      assert_eq(res.rows[2].get("k"), Some(@Sql.SqlValue::Text("inner_kept")))
    }
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("DO SQLite final select failed: " + e.message())
    _ => fail("DO SQLite final select interrupted")
  }
  assert_true(test_do_no_begin_flag(504))
}

///|
extern "js" fn test_install_sql_only_do_and_legacy_cursor(
  do_sql_only_id : Int32,
) -> Unit =
  #| (doSqlOnlyId) => {
  #|   // Pass only storage.sql (no storage.transaction) and cursor without .raw() to test fallback + error msg
  #|   const sqlOnly = {
  #|     exec(_query) {
  #|       return {
  #|         columnNames: ["a", "b"],
  #|         rowsWritten: 0,
  #|         toArray: () => [{ a: 7, b: "legacy" }],
  #|       };
  #|     },
  #|   };
  #|   if (!(globalThis.__mbtCfBridge instanceof Map)) {
  #|     globalThis.__mbtCfBridge = new Map();
  #|   }
  #|   globalThis.__mbtCfBridge.set(doSqlOnlyId, sqlOnly);
  #| }

///|
async test "DoSqliteClient rejects with_transaction without ctx.storage and falls back cleanly when cursor.raw is absent" {
  test_install_sql_only_do_and_legacy_cursor(506)
  let do_client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(506),
  )
  match do_client.sql().unsafe_("SELECT a, b FROM t").raw() {
    Success(res) => {
      assert_eq(res.rows.length(), 1)
      assert_eq(res.rows[0].get("a"), Some(@Sql.SqlValue::Int(7L)))
      assert_eq(res.rows[0].get("b"), Some(@Sql.SqlValue::Text("legacy")))
    }
    _ => fail("expected legacy cursor fallback to succeed")
  }
  match
    do_client.with_transaction(async fn(tx) {
      tx.unsafe_("SELECT 1").execute().map(_ => ())
    }) {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(
        e.message().contains("Transactions require Durable Object storage"),
      )
    _ => fail("expected Failure when ctx.storage is missing")
  }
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
