// Differential oracle for Effect 4.2.0 @effect/sql-d1 and @effect/sql-sqlite-do
// against node:sqlite-backed mock D1 and Durable Object SqlStorage bindings:
//   - D1 CRUD, RETURNING, empty results, values & raw (duplicate column names)
//   - D1 transformQueryNames (camelToSnake) & transformResultNames (snakeToCamel)
//   - D1 batch (empty, multi-statement, with transforms, error rollback)
//   - D1 transaction refusal (no BEGIN issued)
//   - D1 error classification (UnknownError per @effect/sql-d1 4.2.0)
//   - DO SQLite CRUD, values, duplicate columns, transforms, ArrayBuffer->Uint8Array blobs
//   - DO SQLite withTransaction (commit, rollback, nested savepoints, missing storage error)
//   - DO SQLite classifySqliteError (UniqueViolation, ConstraintError, LockTimeoutError,
//     AuthenticationError, AuthorizationError, ConnectionError, UnknownError — string & numeric codes)

import { existsSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { DatabaseSync } from "node:sqlite"

function findEffectNodeModules() {
  const here = dirname(fileURLToPath(import.meta.url))
  const root = resolve(here, "..", "..", "..")
  const candidates = [
    process.env.EFFECT_DIR ? dirname(resolve(process.env.EFFECT_DIR)) : null,
    join(root, "..", "mbt-effect", "node_modules"),
    join(root, "node_modules"),
  ].filter(Boolean)
  for (const c of candidates) {
    if (
      existsSync(join(c, "@effect", "sql-d1", "dist", "D1Client.js")) &&
      existsSync(join(c, "@effect", "sql-sqlite-do", "dist", "SqliteClient.js"))
    ) {
      return c
    }
  }
  throw new Error("oracle sql_d1: @effect/sql-d1 / @effect/sql-sqlite-do not found in node_modules")
}

function normVal(v) {
  if (v === null || v === undefined) return null
  if (v instanceof Uint8Array) return { bytes: Array.from(v) }
  if (v instanceof ArrayBuffer) return { bytes: Array.from(new Uint8Array(v)) }
  if (typeof v === "bigint") return Number(v)
  if (Array.isArray(v)) return v.map(normVal)
  if (typeof v === "object") {
    const out = {}
    for (const k of Object.keys(v)) out[k] = normVal(v[k])
    return out
  }
  return v
}

function normErr(Exit, Cause, ex) {
  if (Exit.isSuccess(ex)) return { ok: true }
  const err = Cause.squash(ex.cause)
  const reason = err?.reason
  const out = {
    ok: false,
    tag: reason?._tag ?? "UnknownError",
    retryable: Boolean(err?.isRetryable),
  }
  if (reason?._tag === "UniqueViolation") {
    out.constraint = reason.constraint ?? "unknown"
  }
  return out
}

function makeNodeSqliteD1(db) {
  const seen = { begin: false }
  function checkTx(sql) {
    if (/^\s*(BEGIN|COMMIT|ROLLBACK)\b/i.test(sql)) {
      seen.begin = true
      throw new Error("D1_ERROR: SQL transaction control is forbidden")
    }
  }
  function runAll(sql, params) {
    checkTx(sql)
    const stmt = db.prepare(sql)
    const hasCols = stmt.columns().length > 0
    if (hasCols) {
      const results = stmt.all(...params)
      return { success: true, results, meta: { changes: 0 } }
    }
    const info = stmt.run(...params)
    return {
      success: true,
      results: [],
      meta: { changes: Number(info.changes), last_row_id: Number(info.lastInsertRowid) },
    }
  }
  function runRaw(sql, params, rawOpts) {
    checkTx(sql)
    const stmt = db.prepare(sql)
    stmt.setReturnArrays(true)
    const cols = stmt.columns().map((c) => c.name)
    const rows = stmt.all(...params)
    if (rawOpts && rawOpts.columnNames) {
      return rows.length === 0 ? [] : [cols, ...rows]
    }
    return rows
  }
  const binding = {
    prepare(sql) {
      const makeStmt = (bound) => ({
        bind(...args) {
          return makeStmt(args)
        },
        async all() {
          return runAll(sql, bound)
        },
        async raw(rawOpts) {
          return runRaw(sql, bound, rawOpts)
        },
        async run() {
          return runAll(sql, bound)
        },
      })
      return makeStmt([])
    },
    async batch(stmts) {
      if (stmts.length === 0) {
        throw new Error("D1 batch() rejects empty statement array")
      }
      const out = []
      db.exec("BEGIN")
      try {
        for (const s of stmts) {
          out.push(await s.all())
        }
        db.exec("COMMIT")
        return out
      } catch (e) {
        try {
          db.exec("ROLLBACK")
        } catch (_) {}
        throw e
      }
    },
  }
  return { binding, seen }
}

function makeNodeSqliteDoStorage(db, errorHook) {
  let depth = 0
  const sql = {
    exec(query, ...params) {
      if (errorHook) errorHook(query, params)
      const stmt = db.prepare(query)
      const cols = stmt.columns().map((c) => c.name)
      if (cols.length > 0) {
        stmt.setReturnArrays(true)
        const rawRows = stmt.all(...params).map((row) =>
          row.map((v) => (v instanceof Uint8Array ? v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength) : v)),
        )
        return {
          columnNames: cols,
          rowsWritten: 0,
          raw() {
            return rawRows[Symbol.iterator]()
          },
          toArray() {
            return rawRows.map((r) => {
              const o = {}
              for (let i = 0; i < cols.length; i++) o[cols[i]] = r[i]
              return o
            })
          },
        }
      }
      const info = stmt.run(...params)
      return {
        columnNames: [],
        rowsWritten: Number(info.changes),
        raw() {
          return [][Symbol.iterator]()
        },
        toArray() {
          return []
        },
      }
    },
  }
  const storage = {
    sql,
    async transaction(fn) {
      const sp = "do_sp_" + depth++
      db.exec("SAVEPOINT " + sp)
      let rolledBack = false
      const txn = {
        rollback() {
          if (!rolledBack) {
            rolledBack = true
            db.exec("ROLLBACK TO SAVEPOINT " + sp)
          }
        },
      }
      try {
        const out = await fn(txn)
        db.exec("RELEASE SAVEPOINT " + sp)
        depth--
        return out
      } catch (e) {
        if (!rolledBack) {
          try {
            db.exec("ROLLBACK TO SAVEPOINT " + sp)
          } catch (_) {}
        }
        try {
          db.exec("RELEASE SAVEPOINT " + sp)
        } catch (_) {}
        depth--
        throw e
      }
    },
    transactionSync(fn) {
      const sp = "do_sync_sp_" + depth++
      db.exec("SAVEPOINT " + sp)
      try {
        const out = fn()
        db.exec("RELEASE SAVEPOINT " + sp)
        depth--
        return out
      } catch (e) {
        try {
          db.exec("ROLLBACK TO SAVEPOINT " + sp)
        } catch (_) {}
        try {
          db.exec("RELEASE SAVEPOINT " + sp)
        } catch (_) {}
        depth--
        throw e
      }
    },
  }
  return storage
}

export const suite = {
  name: "sql_d1",
  pkg: "SqlD1",
  async cases({ load }) {
    const nm = findEffectNodeModules()
    const loadPkg = (subpath) => import(pathToFileURL(join(nm, subpath)).href)

    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Fiber = await load("Fiber")
    const Cause = await load("Cause")
    const Reactivity = await load("reactivity/Reactivity")
    const StringMod = await load("String")
    const D1Client = await loadPkg("@effect/sql-d1/dist/D1Client.js")
    const DoSqlite = await loadPkg("@effect/sql-sqlite-do/dist/SqliteClient.js")

    const run = (eff) =>
      Effect.runPromise(Effect.scoped(eff).pipe(Effect.provide(Reactivity.layer)))

    const cases = []
    const add = (id, op, input, out) => cases.push({ id, op, in: input, out })

    // --- D1Client cases ---

    add(
      "d1/crud",
      "d1_crud",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, qty INTEGER NOT NULL)`
        yield* sql`INSERT INTO items (id, name, qty) VALUES (${1}, ${"alpha"}, ${10})`
        const ret = yield* sql`INSERT INTO items (id, name, qty) VALUES (${2}, ${"beta"}, ${20}) RETURNING id, name, qty`
        const all1 = yield* sql`SELECT id, name, qty FROM items ORDER BY id`
        yield* sql`UPDATE items SET qty = ${99} WHERE id = ${1}`
        yield* sql`DELETE FROM items WHERE id = ${2}`
        const remaining = yield* sql`SELECT id, name, qty FROM items ORDER BY id`
        const empty = yield* sql`SELECT id, name FROM items WHERE id = ${404}`
        db.close()
        return {
          ret: normVal(ret),
          all1: normVal(all1),
          remaining: normVal(remaining),
          empty: normVal(empty),
        }
      })),
    )

    add(
      "d1/transforms",
      "d1_transforms",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({
          db: binding,
          transformQueryNames: StringMod.camelToSnake,
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE user_records (user_id INTEGER PRIMARY KEY, display_name TEXT NOT NULL, is_admin INTEGER NOT NULL)`
        yield* sql`INSERT INTO user_records ${sql.insert({ userId: 1, displayName: "Ada", isAdmin: 1 })}`
        yield* sql`INSERT INTO user_records ${sql.insert({ userId: 2, displayName: "Bob", isAdmin: 0 })}`
        yield* sql`UPDATE user_records SET ${sql.update({ userId: 99, displayName: "Ada L." }, ["userId"])} WHERE user_id = ${1}`
        const transformed = yield* sql`SELECT user_id, display_name, is_admin FROM user_records ORDER BY user_id`
        const plain = yield* sql.withoutTransforms()`SELECT user_id, display_name FROM user_records WHERE user_id = ${2}`
        db.close()
        return {
          transformed: normVal(transformed),
          plain: normVal(plain),
        }
      })),
    )

    add(
      "d1/values_and_raw",
      "d1_values_and_raw",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE a (id INTEGER, tag TEXT)`
        yield* sql`CREATE TABLE b (id INTEGER, tag TEXT)`
        yield* sql`INSERT INTO a VALUES (1, 'L1'), (2, 'L2')`
        yield* sql`INSERT INTO b VALUES (10, 'R1'), (20, 'R2')`
        const vals = yield* sql`SELECT a.id AS id, b.id AS id, a.tag AS tag, b.tag AS tag FROM a JOIN b ON b.id = a.id * 10 ORDER BY a.id`.values
        const objs = yield* sql`SELECT a.id AS id, b.id AS id, a.tag AS tag, b.tag AS tag FROM a JOIN b ON b.id = a.id * 10 ORDER BY a.id`
        const rawSel = yield* sql`SELECT id, tag FROM a ORDER BY id`.raw
        db.close()
        return {
          vals: normVal(vals),
          objs: normVal(objs),
          rawSelRows: normVal(rawSel.results),
        }
      })),
    )

    add(
      "d1/batch",
      "d1_batch",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({
          db: binding,
          transformQueryNames: StringMod.camelToSnake,
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE batch_t (item_id INTEGER PRIMARY KEY, item_name TEXT NOT NULL UNIQUE)`
        const emptyBatch = yield* sql.batch([])
        const okBatch = yield* sql.batch([
          sql`INSERT INTO batch_t (item_id, item_name) VALUES (${1}, ${"one"})`,
          sql`INSERT INTO batch_t (item_id, item_name) VALUES (${2}, ${"two"})`,
          sql`SELECT item_id, item_name FROM batch_t ORDER BY item_id`,
        ])
        const failBatch = yield* Effect.exit(
          sql.batch([
            sql`INSERT INTO batch_t (item_id, item_name) VALUES (${3}, ${"three"})`,
            sql`INSERT INTO batch_t (item_id, item_name) VALUES (${4}, ${"one"})`,
          ]),
        )
        const afterFail = yield* sql`SELECT item_id, item_name FROM batch_t ORDER BY item_id`
        db.close()
        return {
          emptyLen: emptyBatch.length,
          okBatch: normVal(okBatch),
          failErr: normErr(Exit, Cause, failBatch),
          afterFail: normVal(afterFail),
        }
      })),
    )

    add(
      "d1/tx_refusal",
      "d1_tx_refusal",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding, seen } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        const ex = yield* Effect.exit(sql.withTransaction(sql`SELECT 1 AS n`))
        db.close()
        return {
          failed: Exit.isFailure(ex),
          beginIssued: seen.begin,
        }
      })),
    )

    for (const kind of ["unique", "not_null", "syntax"]) {
      add(
        "d1/error/" + kind,
        "d1_error",
        { kind },
        await run(Effect.gen(function*() {
          const db = new DatabaseSync(":memory:")
          const { binding } = makeNodeSqliteD1(db)
          const sql = yield* D1Client.make({ db: binding })
          yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE)`
          yield* sql`INSERT INTO t VALUES (1, 'a@b.com')`
          let ex
          if (kind === "unique") {
            ex = yield* Effect.exit(sql`INSERT INTO t VALUES (2, 'a@b.com')`)
          } else if (kind === "not_null") {
            ex = yield* Effect.exit(sql`INSERT INTO t VALUES (2, NULL)`)
          } else {
            ex = yield* Effect.exit(sql`SELEC FROM broken`)
          }
          db.close()
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    // --- DoSqliteClient (@effect/sql-sqlite-do) cases ---

    add(
      "do/crud_and_transforms",
      "do_crud_and_transforms",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({
          storage,
          transformQueryNames: StringMod.camelToSnake,
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE doc_items (doc_id INTEGER PRIMARY KEY, doc_title TEXT NOT NULL, raw_blob BLOB)`
        yield* sql`INSERT INTO doc_items ${sql.insert({ docId: 1, docTitle: "first", rawBlob: new Uint8Array([0, 1, 128, 255]) })}`
        yield* sql`INSERT INTO doc_items ${sql.insert({ docId: 2, docTitle: "second", rawBlob: null })}`
        const rows = yield* sql`SELECT doc_id, doc_title, raw_blob FROM doc_items ORDER BY doc_id`
        const dupVals = yield* sql`SELECT doc_id AS k, doc_title AS k FROM doc_items ORDER BY doc_id`.values
        db.close()
        return {
          rows: normVal(rows),
          dupVals: normVal(dupVals),
        }
      })),
    )

    add(
      "do/tx_commit_and_rollback",
      "do_tx_commit_and_rollback",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE ledger (id INTEGER PRIMARY KEY, amount INTEGER NOT NULL)`
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO ledger VALUES (1, 100)`
          yield* sql`INSERT INTO ledger VALUES (2, 200)`
        }))
        const afterCommit = yield* sql`SELECT id, amount FROM ledger ORDER BY id`
        const rbExit = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO ledger VALUES (3, 300)`
          return yield* Effect.fail("do-abort")
        })))
        const afterRollback = yield* sql`SELECT id, amount FROM ledger ORDER BY id`
        db.close()
        return {
          afterCommit: normVal(afterCommit),
          rbFailed: Exit.isFailure(rbExit),
          afterRollback: normVal(afterRollback),
        }
      })),
    )

    add(
      "do/tx_nested_savepoints",
      "do_tx_nested_savepoints",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE events (id INTEGER PRIMARY KEY, label TEXT NOT NULL)`
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO events VALUES (1, 'outer-1')`
          yield* sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO events VALUES (2, 'inner-ok')`
          }))
          yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO events VALUES (3, 'inner-rb')`
            return yield* Effect.fail("inner-fail")
          })))
          yield* sql`INSERT INTO events VALUES (4, 'outer-2')`
        }))
        const afterNested = yield* sql`SELECT id, label FROM events ORDER BY id`
        yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO events VALUES (10, 'outer-rb')`
          yield* sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO events VALUES (11, 'inner-then-outer-rb')`
          }))
          return yield* Effect.fail("outer-fail")
        })))
        const afterOuterRb = yield* sql`SELECT id, label FROM events ORDER BY id`
        db.close()
        return {
          afterNested: normVal(afterNested),
          afterOuterRb: normVal(afterOuterRb),
        }
      })),
    )

    add(
      "do/tx_no_storage",
      "do_tx_no_storage",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ db: storage.sql })
        const ex = yield* Effect.exit(sql.withTransaction(sql`SELECT 1 AS n`))
        db.close()
        return normErr(Exit, Cause, ex)
      })),
    )

    const doErrorInputs = [
      { id: "unique_str", err: { code: "SQLITE_CONSTRAINT_UNIQUE", message: "UNIQUE constraint failed: users.email" } },
      { id: "unique_num_code", err: { code: 2067, message: "UNIQUE constraint failed: users.handle" } },
      { id: "unique_errno", err: { errno: 2067, message: "UNIQUE constraint failed: accounts.slug" } },
      { id: "unique_explicit_constraint", err: { code: "SQLITE_CONSTRAINT_UNIQUE", constraint: "idx_email", message: "duplicate" } },
      { id: "constraint_notnull_str", err: { code: "SQLITE_CONSTRAINT_NOTNULL", message: "NOT NULL constraint failed: users.name" } },
      { id: "constraint_fk_errno", err: { errno: 787, message: "FOREIGN KEY constraint failed" } },
      { id: "constraint_generic_num", err: { code: 19, message: "CHECK constraint failed" } },
      { id: "busy_str", err: { code: "SQLITE_BUSY", message: "database is locked" } },
      { id: "locked_errno", err: { errno: 6, message: "database table is locked" } },
      { id: "auth_str", err: { code: "SQLITE_AUTH", message: "not authorized" } },
      { id: "perm_errno", err: { errno: 3, message: "access permission denied" } },
      { id: "cantopen_str", err: { code: "SQLITE_CANTOPEN", message: "unable to open database file" } },
      { id: "plain_message_no_code", err: { message: "UNIQUE constraint failed: no_code.col" } },
      { id: "syntax_error_num", err: { errno: 1, message: "near \"SELEC\": syntax error" } },
    ]
    for (const item of doErrorInputs) {
      add(
        "do/classify_error/" + item.id,
        "do_classify_error",
        item,
        await run(Effect.gen(function*() {
          const db = new DatabaseSync(":memory:")
          const storage = makeNodeSqliteDoStorage(db, () => {
            const e = new Error(item.err.message)
            if (item.err.code !== undefined) e.code = item.err.code
            if (item.err.errno !== undefined) e.errno = item.err.errno
            if (item.err.constraint !== undefined) e.constraint = item.err.constraint
            throw e
          })
          const sql = yield* DoSqlite.make({ storage })
          const ex = yield* Effect.exit(sql`SELECT 1`)
          db.close()
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    
    // -----------------------------------------------------------------------
    // Wave 20: D1 batch ordering / partial failure, values & raw edges
    // -----------------------------------------------------------------------
    const summarize = (ex) => Exit.isSuccess(ex) ? { ok: true, value: normVal(ex.value) } : normErr(Exit, Cause, ex)

    add(
      "d1/batch_ordering_mixed",
      "d1_batch_ordering",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)`
        const res = yield* sql.batch([
          sql`INSERT INTO t VALUES (1, 'a')`,
          sql`SELECT id, v FROM t ORDER BY id`,
          sql`INSERT INTO t VALUES (2, 'b'), (3, 'c')`,
          sql`UPDATE t SET v = 'B' WHERE id = 2 RETURNING id, v`,
          sql`SELECT id, v FROM t ORDER BY id`,
          sql`DELETE FROM t WHERE id = 1 RETURNING id`,
          sql`SELECT COUNT(*) AS n FROM t`,
          sql`SELECT id FROM t WHERE id = 99`,
        ])
        const single = yield* sql.batch([sql`SELECT v FROM t WHERE id = 3`])
        db.close()
        return { res: normVal(res), single: normVal(single) }
      })),
    )

    add(
      "d1/batch_failure_positions",
      "d1_batch_failure_positions",
      {},
      await run(Effect.gen(function*() {
        const out = {}
        for (const pos of [0, 1, 2]) {
          const db = new DatabaseSync(":memory:")
          const { binding } = makeNodeSqliteD1(db)
          const sql = yield* D1Client.make({ db: binding })
          yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL UNIQUE)`
          yield* sql`INSERT INTO t VALUES (1, 'a')`
          const stmts = [
            sql`INSERT INTO t VALUES (2, 'b')`,
            sql`INSERT INTO t VALUES (3, 'c')`,
            sql`INSERT INTO t VALUES (4, 'd')`,
          ]
          stmts[pos] = pos === 1 ? sql`INSERT INTO t VALUES (9, NULL)` : sql`INSERT INTO t VALUES (1, 'dup')`
          const ex = yield* Effect.exit(sql.batch(stmts))
          const rows = yield* sql`SELECT id, v FROM t ORDER BY id`
          const after = yield* sql`INSERT INTO t VALUES (5, 'e') RETURNING id`
          out["pos" + pos] = { err: normErr(Exit, Cause, ex), rows: normVal(rows), after: normVal(after) }
          db.close()
        }
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        const ex = yield* Effect.exit(sql.batch([sql`SELECT 1 AS n`, sql`SELEC bad`]))
        out.syntax = normErr(Exit, Cause, ex)
        const missing = yield* Effect.exit(sql.batch([sql`SELECT * FROM nope`]))
        out.missing = normErr(Exit, Cause, missing)
        db.close()
        return out
      })),
    )

    add(
      "d1/batch_transforms",
      "d1_batch_transforms",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({
          db: binding,
          transformQueryNames: StringMod.camelToSnake,
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE user_records (user_id INTEGER PRIMARY KEY, display_name TEXT)`
        const res = yield* sql.batch([
          sql`INSERT INTO user_records ${sql.insert({ userId: 1, displayName: "Ada" })}`,
          sql`SELECT user_id, display_name FROM user_records`,
          sql.withoutTransforms()`SELECT user_id, display_name FROM user_records`,
        ])
        db.close()
        return { res: normVal(res) }
      })),
    )

    add(
      "d1/values_raw_edges",
      "d1_values_raw_edges",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, txt TEXT, b BLOB, f REAL)`
        const emptyValues = yield* sql`SELECT id, txt FROM t WHERE id = 5`.values
        const emptyRaw = yield* sql`SELECT id, txt FROM t WHERE id = 5`.raw
        const emptyRows = yield* sql`SELECT id, txt FROM t WHERE id = 5`
        yield* sql`INSERT INTO t VALUES (1, NULL, NULL, NULL)`
        yield* sql`INSERT INTO t VALUES (2, '你好🚀 "q"', x'00ff10', 2.5)`
        yield* sql`INSERT INTO t VALUES (3, '', x'', -0.25)`
        const vals = yield* sql`SELECT id, txt, b, f FROM t ORDER BY id`.values
        const raw = yield* sql`SELECT id, txt, b, f FROM t ORDER BY id`.raw
        const rows = yield* sql`SELECT id, txt, b, f FROM t ORDER BY id`
        const dupRaw = yield* sql`SELECT id AS x, txt AS x FROM t ORDER BY id`.raw
        const dupVals = yield* sql`SELECT id AS x, txt AS x FROM t ORDER BY id`.values
        const dmlRaw = yield* sql`UPDATE t SET f = 1 WHERE id = 1`.raw
        const dmlRows = yield* sql`DELETE FROM t WHERE id = 3`.raw
        const valuesUnprepared = yield* sql`SELECT id, txt FROM t ORDER BY id`.valuesUnprepared
        db.close()
        return {
          emptyValues: normVal(emptyValues),
          emptyRaw: normVal(emptyRaw.results ?? emptyRaw),
          emptyRows: normVal(emptyRows),
          vals: normVal(vals),
          raw: normVal(raw.results ?? raw),
          rows: normVal(rows),
          dupRaw: normVal(dupRaw.results ?? dupRaw),
          dupVals: normVal(dupVals),
          dmlRawChanges: Number(dmlRaw.meta.changes),
          dmlDeleteChanges: Number(dmlRows.meta.changes),
          valuesUnprepared: normVal(valuesUnprepared),
        }
      })),
    )

    add(
      "d1/helpers_and_params",
      "d1_helpers_params",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE p (id INTEGER PRIMARY KEY, title TEXT, tag TEXT)`
        yield* sql`INSERT INTO p ${sql.insert([{ id: 1, title: "pen", tag: "a" }, { id: 2, title: "book", tag: null }, { id: 3, title: "lamp", tag: "b" }])}`
        yield* sql`UPDATE p SET ${sql.update({ id: 0, title: "PEN", tag: "a" }, ["id"])} WHERE id = 1`
        const inIds = yield* sql`SELECT id, title FROM p WHERE ${sql.in("id", [1, 3])} ORDER BY id`
        const inEmpty = yield* Effect.exit(sql`SELECT id FROM p WHERE ${sql.in("id", [])}`)
        const inTags = yield* sql`SELECT id FROM p WHERE tag IN ${sql.in(["b"])}`
        const params = yield* sql`SELECT ${true} AS b, ${null} AS n, ${-7} AS i, ${1.5} AS f, ${"txt"} AS t, ${new Uint8Array([1, 2])} AS blob`
        const safeBig = yield* sql`SELECT ${9007199254740991n} AS big, ${-42n} AS neg`
        const rows = yield* sql`SELECT id, title, tag FROM p ORDER BY id`
        db.close()
        return {
          inIds: normVal(inIds),
          inEmpty: summarize(inEmpty),
          inTags: normVal(inTags),
          params: normVal(params),
          safeBig: normVal(safeBig),
          rows: normVal(rows),
        }
      })),
    )

    for (const kind of ["check", "foreign_key", "missing_table", "missing_column", "too_many_values", "unknown_function"]) {
      add(
        "d1/error/" + kind,
        "d1_error_more",
        { kind },
        await run(Effect.gen(function*() {
          const db = new DatabaseSync(":memory:")
          const { binding } = makeNodeSqliteD1(db)
          const sql = yield* D1Client.make({ db: binding })
          yield* sql`PRAGMA foreign_keys = ON`
          yield* sql`CREATE TABLE p (id INTEGER PRIMARY KEY)`
          yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES p(id), age INTEGER CHECK (age >= 0))`
          let ex
          if (kind === "check") ex = yield* Effect.exit(sql`INSERT INTO t VALUES (1, NULL, -1)`)
          else if (kind === "foreign_key") ex = yield* Effect.exit(sql`INSERT INTO t VALUES (1, 42, 1)`)
          else if (kind === "missing_table") ex = yield* Effect.exit(sql`SELECT * FROM missing`)
          else if (kind === "missing_column") ex = yield* Effect.exit(sql`SELECT nope FROM t`)
          else if (kind === "too_many_values") ex = yield* Effect.exit(sql`INSERT INTO t VALUES (1, 2, 3, 4)`)
          else ex = yield* Effect.exit(sql`SELECT no_such_fn(1)`)
          db.close()
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    add(
      "d1/returning_and_upsert",
      "d1_returning_upsert",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE kv (k TEXT PRIMARY KEY, v INTEGER NOT NULL)`
        const a = yield* sql`INSERT INTO kv VALUES ('a', 1) ON CONFLICT (k) DO UPDATE SET v = v + excluded.v RETURNING k, v`
        const b = yield* sql`INSERT INTO kv VALUES ('a', 4) ON CONFLICT (k) DO UPDATE SET v = v + excluded.v RETURNING k, v`
        const c = yield* sql`INSERT INTO kv VALUES ('a', 4) ON CONFLICT (k) DO NOTHING RETURNING k, v`
        const d = yield* sql`UPDATE kv SET v = 0 WHERE k = 'zz' RETURNING k`
        const e = yield* sql`DELETE FROM kv WHERE k = 'a' RETURNING k, v`
        const rows = yield* sql`SELECT k, v FROM kv`
        db.close()
        return { a: normVal(a), b: normVal(b), c: normVal(c), d: normVal(d), e: normVal(e), rows: normVal(rows) }
      })),
    )

    // -----------------------------------------------------------------------
    // Wave 20: Durable Object SQLite deeper transaction & data edges
    // -----------------------------------------------------------------------
    add(
      "do/values_raw_edges",
      "do_values_raw_edges",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, txt TEXT, b BLOB, f REAL)`
        const emptyValues = yield* sql`SELECT id, txt FROM t WHERE id = 5`.values
        const emptyRaw = yield* sql`SELECT id, txt FROM t WHERE id = 5`.raw
        yield* sql`INSERT INTO t VALUES (1, NULL, NULL, NULL)`
        yield* sql`INSERT INTO t VALUES (2, '你好🚀', ${new Uint8Array([0, 255, 16])}, 2.5)`
        yield* sql`INSERT INTO t VALUES (3, '', ${new Uint8Array([])}, -0.25)`
        const vals = yield* sql`SELECT id, txt, b, f FROM t ORDER BY id`.values
        const raw = yield* sql`SELECT id, txt, b, f FROM t ORDER BY id`.raw
        const rows = yield* sql`SELECT id, txt, b, f FROM t ORDER BY id`
        const dupVals = yield* sql`SELECT id AS x, txt AS x, b AS x FROM t ORDER BY id`.values
        db.close()
        return {
          emptyValues: normVal(emptyValues),
          emptyRaw: normVal(emptyRaw.results ?? emptyRaw),
          vals: normVal(vals),
          raw: normVal(raw),
          rows: normVal(rows),
          dupVals: normVal(dupVals),
        }
      })),
    )

    add(
      "do/tx_non_sql_errors",
      "do_tx_non_sql_errors",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        const die = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* Effect.die("boom")
        })))
        const afterDie = yield* sql`SELECT id FROM t ORDER BY id`
        const sqlErr = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (2)`
          yield* sql`INSERT INTO t VALUES (2)`
        })))
        const afterSqlErr = yield* sql`SELECT id FROM t ORDER BY id`
        const strFail = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (3)`
          return yield* Effect.fail("plain-string")
        })))
        const afterStr = yield* sql`SELECT id FROM t ORDER BY id`
        const ok = yield* sql.withTransaction(sql`INSERT INTO t VALUES (4) RETURNING id`)
        db.close()
        return {
          die: Exit.isFailure(die),
          afterDie: normVal(afterDie),
          sqlErr: normErr(Exit, Cause, sqlErr),
          afterSqlErr: normVal(afterSqlErr),
          strFail: Exit.isFailure(strFail),
          afterStr: normVal(afterStr),
          ok: normVal(ok),
        }
      })),
    )

    add(
      "do/tx_nested_three_levels",
      "do_tx_nested_three",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO t VALUES (2)`
            yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
              yield* sql`INSERT INTO t VALUES (3)`
              yield* sql.withTransaction(sql`INSERT INTO t VALUES (4)`)
              return yield* Effect.fail("l3")
            })))
            yield* sql.withTransaction(Effect.gen(function*() {
              yield* sql`INSERT INTO t VALUES (5)`
              yield* Effect.exit(sql.withTransaction(Effect.die("l4")))
            }))
          }))
          yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO t VALUES (6)`
            yield* sql.withTransaction(sql`INSERT INTO t VALUES (7)`)
            return yield* Effect.fail("l2")
          })))
          yield* sql`INSERT INTO t VALUES (8)`
        }))
        const rows = yield* sql`SELECT id FROM t ORDER BY id`
        const prop = yield* Effect.exit(sql.withTransaction(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (20)`
          yield* sql`INSERT INTO t VALUES (1)`
        }))))
        const afterProp = yield* sql`SELECT id FROM t ORDER BY id`
        db.close()
        return { rows: normVal(rows), prop: normErr(Exit, Cause, prop), afterProp: normVal(afterProp) }
      })),
    )

    add(
      "do/tx_result_and_reuse",
      "do_tx_result_reuse",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)`
        const r1 = yield* sql.withTransaction(sql`INSERT INTO t VALUES (1, 'a') RETURNING id, v`)
        const r2 = yield* sql.withTransaction(Effect.succeed(42))
        const r3 = yield* Effect.exit(sql.withTransaction(Effect.fail("x")))
        const r4 = yield* sql.withTransaction(sql`SELECT id, v FROM t`)
        const seq = []
        for (let i = 10; i < 13; i++) {
          const ex = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO t VALUES (${i}, 'loop')`
            if (i === 11) return yield* Effect.fail("skip")
            return i
          })))
          seq.push(Exit.isSuccess(ex) ? ex.value : "failed")
        }
        const rows = yield* sql`SELECT id, v FROM t ORDER BY id`
        db.close()
        return { r1: normVal(r1), r2, r3: Exit.isFailure(r3), r4: normVal(r4), seq, rows: normVal(rows) }
      })),
    )

    add(
      "do/tx_interrupt",
      "do_tx_interrupt",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        const fiber = yield* Effect.forkChild(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* Effect.sleep("10 seconds")
          yield* sql`INSERT INTO t VALUES (2)`
        })))
        yield* Effect.sleep("20 millis")
        yield* Fiber.interrupt(fiber)
        const ex = yield* Fiber.join(fiber).pipe(Effect.exit)
        const after = yield* sql`SELECT id FROM t ORDER BY id`
        const next = yield* sql.withTransaction(sql`INSERT INTO t VALUES (3) RETURNING id`)
        db.close()
        return { interrupted: Exit.isFailure(ex), after: normVal(after), next: normVal(next) }
      })),
    )

    add(
      "do/manual_savepoint",
      "do_manual_savepoint",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* sql`SAVEPOINT manual`
          yield* sql`INSERT INTO t VALUES (2)`
          yield* sql`ROLLBACK TO SAVEPOINT manual`
          yield* sql`RELEASE SAVEPOINT manual`
          yield* sql`INSERT INTO t VALUES (3)`
        }))
        const rows = yield* sql`SELECT id FROM t ORDER BY id`
        const outside = yield* Effect.exit(sql`RELEASE SAVEPOINT nope`)
        db.close()
        return { rows: normVal(rows), outside: normErr(Exit, Cause, outside) }
      })),
    )

    add(
      "do/errors_real",
      "do_errors_real",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, e TEXT NOT NULL UNIQUE, age INTEGER CHECK (age > 0))`
        yield* sql`INSERT INTO t VALUES (1, 'a', 1)`
        const uniq = yield* Effect.exit(sql`INSERT INTO t VALUES (2, 'a', 1)`)
        const pk = yield* Effect.exit(sql`INSERT INTO t VALUES (1, 'b', 1)`)
        const nn = yield* Effect.exit(sql`INSERT INTO t VALUES (3, NULL, 1)`)
        const ck = yield* Effect.exit(sql`INSERT INTO t VALUES (3, 'c', -1)`)
        const syn = yield* Effect.exit(sql`SELEC 1`)
        const missing = yield* Effect.exit(sql`SELECT * FROM nope`)
        const rows = yield* sql`SELECT id, e, age FROM t`
        db.close()
        return {
          uniq: normErr(Exit, Cause, uniq),
          pk: normErr(Exit, Cause, pk),
          nn: normErr(Exit, Cause, nn),
          ck: normErr(Exit, Cause, ck),
          syn: normErr(Exit, Cause, syn),
          missing: normErr(Exit, Cause, missing),
          rows: normVal(rows),
        }
      })),
    )

    add(
      "do/without_transforms_and_unprepared",
      "do_without_transforms",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({
          storage,
          transformQueryNames: StringMod.camelToSnake,
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE user_records (user_id INTEGER PRIMARY KEY, display_name TEXT)`
        yield* sql`INSERT INTO user_records ${sql.insert([{ userId: 1, displayName: "Ada" }, { userId: 2, displayName: "Bob" }])}`
        const transformed = yield* sql`SELECT user_id, display_name FROM user_records ORDER BY user_id`
        const plain = yield* sql.withoutTransforms()`SELECT user_id, display_name FROM user_records ORDER BY user_id`
        const stmtPlain = yield* sql`SELECT user_id, display_name FROM user_records ORDER BY user_id`.withoutTransform
        const unprepared = yield* sql`SELECT user_id, display_name FROM user_records WHERE user_id = ${2}`.unprepared
        const inIds = yield* sql`SELECT user_id FROM user_records WHERE ${sql.in("userId", [2, 1])} ORDER BY user_id`
        db.close()
        return {
          transformed: normVal(transformed),
          plain: normVal(plain),
          stmtPlain: normVal(stmtPlain),
          unprepared: normVal(unprepared),
          inIds: normVal(inIds),
        }
      })),
    )

    
    add(
      "d1/aggregates_joins",
      "d1_aggregates_joins",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE u (id INTEGER PRIMARY KEY, name TEXT)`
        yield* sql`CREATE TABLE o (id INTEGER PRIMARY KEY, uid INTEGER, amount REAL)`
        yield* sql`INSERT INTO u VALUES (1, 'ann'), (2, 'bob'), (3, 'cy')`
        yield* sql`INSERT INTO o VALUES (1, 1, 10.5), (2, 1, 2.25), (3, 2, 7)`
        const left = yield* sql`SELECT u.name, COUNT(o.id) AS n, SUM(o.amount) AS total FROM u LEFT JOIN o ON o.uid = u.id GROUP BY u.id ORDER BY u.id`
        const empty = yield* sql`SELECT COUNT(*) AS n, SUM(amount) AS total, AVG(amount) AS avg FROM o WHERE uid = 99`
        const sub = yield* sql`SELECT name FROM u WHERE id IN (SELECT uid FROM o WHERE amount > ${5}) ORDER BY id`
        const win = yield* sql`SELECT uid, amount, ROW_NUMBER() OVER (ORDER BY id) AS rn FROM o ORDER BY rn`
        db.close()
        return { left: normVal(left), empty: normVal(empty), sub: normVal(sub), win: normVal(win) }
      })),
    )

    add(
      "d1/batch_params_and_values",
      "d1_batch_params",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const { binding } = makeNodeSqliteD1(db)
        const sql = yield* D1Client.make({ db: binding })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT, b BLOB)`
        const res = yield* sql.batch([
          sql`INSERT INTO t VALUES (${1}, ${"你好"}, ${new Uint8Array([0, 128, 255])})`,
          sql`INSERT INTO t VALUES (${2}, ${null}, ${null})`,
          sql`SELECT id, v, b FROM t ORDER BY id`,
          sql`SELECT id, v FROM t WHERE v = ${"missing"}`,
        ])
        const again = yield* sql.batch([sql`SELECT COUNT(*) AS n FROM t`, sql`SELECT COUNT(*) AS n FROM t`])
        db.close()
        return { res: normVal(res), again: normVal(again) }
      })),
    )

    add(
      "do/helpers_multi_insert",
      "do_helpers",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE p (id INTEGER PRIMARY KEY, title TEXT, tag TEXT)`
        const ret = yield* sql`INSERT INTO p ${sql.insert([{ id: 1, title: "pen", tag: "a" }, { id: 2, title: "book", tag: null }])} RETURNING id, title, tag`
        yield* sql`UPDATE p SET ${sql.update({ id: 0, title: "BOOK", tag: "b" }, ["id"])} WHERE id = 2`
        const inEmpty = yield* Effect.exit(sql`SELECT id FROM p WHERE ${sql.in("id", [])}`)
        const rows = yield* sql`SELECT id, title, tag FROM p ORDER BY id`
        const params = yield* sql`SELECT ${true} AS b, ${-7} AS i, ${1.5} AS f, ${"txt"} AS t`
        db.close()
        return { ret: normVal(ret), inEmpty: Exit.isSuccess(inEmpty) ? { ok: true, value: normVal(inEmpty.value) } : normErr(Exit, Cause, inEmpty), rows: normVal(rows), params: normVal(params) }
      })),
    )

    add(
      "do/tx_client_with_transaction",
      "do_tx_sql_client",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const client = yield* DoSqlite.make({ storage })
        const sql = client
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          const inner = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO t VALUES (2)`
            return yield* Effect.fail("inner")
          })))
          if (Exit.isSuccess(inner)) yield* sql`INSERT INTO t VALUES (99)`
        }))
        const rows = yield* sql`SELECT id FROM t ORDER BY id`
        const ex = yield* Effect.exit(client.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (3)`
          return yield* Effect.fail("client-level")
        })))
        const after = yield* sql`SELECT id FROM t ORDER BY id`
        db.close()
        return { rows: normVal(rows), clientFailed: Exit.isFailure(ex), after: normVal(after) }
      })),
    )

    add(
      "do/schema_objects",
      "do_schema_objects",
      {},
      await run(Effect.gen(function*() {
        const db = new DatabaseSync(":memory:")
        const storage = makeNodeSqliteDoStorage(db)
        const sql = yield* DoSqlite.make({ storage })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)`
        yield* sql`CREATE TABLE audit (msg TEXT)`
        yield* sql`CREATE TRIGGER t_ai AFTER INSERT ON t BEGIN INSERT INTO audit VALUES ('ins:' || NEW.v); END`
        yield* sql`CREATE VIEW tv AS SELECT upper(v) AS uv FROM t`
        yield* sql`INSERT INTO t VALUES (1, 'a'), (2, 'b')`
        const view = yield* sql`SELECT uv FROM tv ORDER BY uv`
        const audit = yield* sql`SELECT msg FROM audit ORDER BY rowid`
        const objs = yield* sql`SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name`
        db.close()
        return { view: normVal(view), audit: normVal(audit), objs: normVal(objs) }
      })),
    )


    // === Wave 22: 36 additional live D1 & DO SQLite cases ===
    const d1Queries = [
      { id: "cte_recursive", setup: [], query: "WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM cnt WHERE x < 5) SELECT x FROM cnt ORDER BY x", params: [], mode: "rows" },
      { id: "window_row_number", setup: ["CREATE TABLE s (dept TEXT, amt INTEGER)", "INSERT INTO s VALUES ('a',10),('a',30),('a',20),('b',5),('b',15)"], query: "SELECT dept, amt, ROW_NUMBER() OVER (PARTITION BY dept ORDER BY amt DESC) AS rn, SUM(amt) OVER (PARTITION BY dept) AS tot FROM s ORDER BY dept, rn", params: [], mode: "rows" },
      { id: "case_coalesce_nullif", setup: [], query: "SELECT COALESCE(NULL, NULL, 'ok') AS c, NULLIF(5, 5) AS n1, NULLIF(5, 6) AS n2, IFNULL(NULL, 42) AS i, IIF(1 < 2, 'yes', 'no') AS b", params: [], mode: "rows" },
      { id: "json_functions", setup: [], query: "SELECT json_object('a', 1, 'b', 'hi') AS obj, json_array(1, 'x', NULL) AS arr, json_extract('{\"k\":[10,20]}', '$.k[1]') AS ex", params: [], mode: "rows" },
      { id: "string_functions", setup: [], query: "SELECT substr('abcdef', 2, 3) AS sub, instr('hello world', 'world') AS pos, replace('foo-bar-foo', 'foo', 'baz') AS rep, trim('  hi  ') AS tr, lower('AbC') AS lo, upper('AbC') AS up, length('hello') AS len", params: [], mode: "rows" },
      { id: "math_typeof", setup: [], query: "SELECT abs(-42) AS a, round(3.14159, 2) AS r, max(3, 9, 1) AS mx, min(3, 9, 1) AS mn, typeof(1) AS ti, typeof(1.5) AS tf, typeof('x') AS tt, typeof(NULL) AS tn", params: [], mode: "rows" },
      { id: "set_ops", setup: ["CREATE TABLE a (v INTEGER)", "CREATE TABLE b (v INTEGER)", "INSERT INTO a VALUES (1),(2),(3)", "INSERT INTO b VALUES (2),(3),(4)"], query: "SELECT v, 'u' AS k FROM (SELECT v FROM a UNION SELECT v FROM b) UNION ALL SELECT v, 'e' AS k FROM (SELECT v FROM a EXCEPT SELECT v FROM b) ORDER BY k, v", params: [], mode: "rows" },
      { id: "order_nulls_last", setup: ["CREATE TABLE n (id INTEGER, v INTEGER)", "INSERT INTO n VALUES (1, NULL),(2, 20),(3, 10),(4, NULL)"], query: "SELECT id, v FROM n ORDER BY v ASC NULLS LAST, id ASC LIMIT 3 OFFSET 1", params: [], mode: "rows" },
      { id: "group_concat_having", setup: ["CREATE TABLE g (grp TEXT, tag TEXT)", "INSERT INTO g VALUES ('x','b'),('x','a'),('x','a'),('y','c')"], query: "SELECT grp, COUNT(DISTINCT tag) AS dc, GROUP_CONCAT(tag, ',') AS joined FROM (SELECT grp, tag FROM g ORDER BY grp, tag) GROUP BY grp HAVING COUNT(*) >= 2", params: [], mode: "rows" },
      { id: "param_edge_ints", setup: [], query: "SELECT ? AS z, ? AS neg, ? AS i32max, ? AS i32min, ? AS i53max, ? AS i53min", params: [0, -1, 2147483647, -2147483648, 9007199254740991, -9007199254740991], mode: "rows" },
      { id: "param_edge_floats", setup: [], query: "SELECT ? AS z, ? AS neg, ? AS pi, ? AS big, ? AS tiny", params: [0.0, -0.5, 3.141592653589793, 1e100, -1e-10], mode: "rows" },
      { id: "param_edge_strings", setup: [], query: "SELECT ? AS emp, ? AS q, ? AS ws, ? AS uni", params: ["", "'\"\\", "a\nb\tc", "你好🚀世界"], mode: "rows" },
      { id: "returning_delete", setup: ["CREATE TABLE ret (id INTEGER PRIMARY KEY, name TEXT)", "INSERT INTO ret VALUES (1,'a'),(2,'b'),(3,'c')"], query: "DELETE FROM ret WHERE id >= ? RETURNING id, name", params: [2], mode: "rows" },
      { id: "upsert_where", setup: ["CREATE TABLE up (k TEXT PRIMARY KEY, v INTEGER)", "INSERT INTO up VALUES ('a', 10),('b', 20)"], query: "INSERT INTO up VALUES ('a', 5),('b', 25),('c', 1) ON CONFLICT(k) DO UPDATE SET v = excluded.v WHERE excluded.v > up.v RETURNING k, v", params: [], mode: "rows" },
    ]
    for (const q of d1Queries) {
      add(
        "d1/w22_query/" + q.id,
        "d1_w22_query",
        q,
        await run(Effect.gen(function*() {
          const db = new DatabaseSync(":memory:")
          const { binding } = makeNodeSqliteD1(db)
          const sql = yield* D1Client.make({ db: binding })
          for (const st of q.setup) yield* sql.unsafe(st)
          const rows = yield* sql.unsafe(q.query, q.params)
          db.close()
          return normVal(rows)
        })),
      )
    }

    const d1Errors = [
      { id: "unique_composite", setup: ["CREATE TABLE uc (a INT, b INT, UNIQUE(a, b))", "INSERT INTO uc VALUES (1, 2)"], query: "INSERT INTO uc VALUES (1, 2)" },
      { id: "unique_index", setup: ["CREATE TABLE ui (k TEXT)", "CREATE UNIQUE INDEX idx_ui_k ON ui(k)", "INSERT INTO ui VALUES ('dup')"], query: "INSERT INTO ui VALUES ('dup')" },
      { id: "strict_datatype", setup: ["CREATE TABLE st (id INT PRIMARY KEY, n INTEGER) STRICT"], query: "INSERT INTO st VALUES (1, 'bad')" },
      { id: "trigger_abort", setup: ["CREATE TABLE tr (v INT)", "CREATE TRIGGER tr_bi BEFORE INSERT ON tr BEGIN SELECT RAISE(ABORT, 'blocked'); END"], query: "INSERT INTO tr VALUES (1)" },
      { id: "ambiguous_column", setup: ["CREATE TABLE t1 (id INT)", "CREATE TABLE t2 (id INT)"], query: "SELECT id FROM t1 JOIN t2" },
      { id: "fk_delete_restrict", setup: ["PRAGMA foreign_keys = ON", "CREATE TABLE par (id INT PRIMARY KEY)", "CREATE TABLE ch (pid INT REFERENCES par(id))", "INSERT INTO par VALUES (1)", "INSERT INTO ch VALUES (1)"], query: "DELETE FROM par WHERE id = 1" },
    ]
    for (const e of d1Errors) {
      add(
        "d1/w22_error/" + e.id,
        "d1_w22_error",
        e,
        await run(Effect.gen(function*() {
          const db = new DatabaseSync(":memory:")
          const { binding } = makeNodeSqliteD1(db)
          const sql = yield* D1Client.make({ db: binding })
          for (const st of e.setup) yield* sql.unsafe(st)
          const ex = yield* Effect.exit(sql.unsafe(e.query))
          db.close()
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    const doMoreErrors = [
      ["pk_constraint_str", { code: "SQLITE_CONSTRAINT_PRIMARYKEY", message: "UNIQUE constraint failed: t.id" }],
      ["check_constraint_str", { code: "SQLITE_CONSTRAINT_CHECK", message: "CHECK constraint failed: n > 0" }],
      ["trigger_constraint_str", { code: "SQLITE_CONSTRAINT_TRIGGER", message: "trigger aborted" }],
      ["datatype_constraint_str", { code: "SQLITE_CONSTRAINT_DATATYPE", message: "cannot store TEXT value in INT column" }],
      ["busy_timeout_num", { code: 517, message: "database is busy" }],
      ["locked_sharedcache_num", { errno: 262, message: "database table is locked" }],
      ["corrupt_num", { code: 11, message: "database disk image is malformed" }],
      ["readonly_num", { code: 8, message: "attempt to write a readonly database" }],
    ]
    for (const [eid, spec] of doMoreErrors) {
      add(
        "do/classify_error/" + eid,
        "do_classify_error",
        { id: eid, err: spec },
        await run(Effect.gen(function*() {
          const db = new DatabaseSync(":memory:")
          const storage = makeNodeSqliteDoStorage(db, () => { const e = new Error(spec.message); if (spec.code !== undefined) e.code = spec.code; if (spec.errno !== undefined) e.errno = spec.errno; throw e })
          const sql = yield* DoSqlite.make({ storage })
          const ex = yield* Effect.exit(sql.unsafe("SELECT 1"))
          db.close()
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    const doW22 = [
      "cte_window_json",
      "param_edge_values",
      "empty_tx_commit",
      "savepoint_sequential",
      "outer_rollback_undoes_inner",
      "returning_in_tx",
      "reuse_after_rollback",
      "upsert_returning",
    ]
    for (const kind of doW22) {
      add(
        "do/w22/" + kind,
        "do_w22",
        { kind },
        await run(Effect.gen(function*() {
          const db = new DatabaseSync(":memory:")
          const storage = makeNodeSqliteDoStorage(db)
          const sql = yield* DoSqlite.make({ storage })
          yield* sql.unsafe("CREATE TABLE log (id INTEGER PRIMARY KEY, tag TEXT)")
          let out
          if (kind === "cte_window_json") {
            out = normVal(yield* sql.unsafe("WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 4) SELECT x, json_array(x, x*2) AS j FROM c ORDER BY x"))
          } else if (kind === "param_edge_values") {
            out = normVal(yield* sql.unsafe("SELECT ? AS i, ? AS f, ? AS s, ? AS n", [9007199254740991, 1e100, "你好🚀", null]))
          } else if (kind === "empty_tx_commit") {
            const r = yield* sql.withTransaction(Effect.succeed("ok"))
            out = { r, rows: normVal(yield* sql.unsafe("SELECT * FROM log")) }
          } else if (kind === "savepoint_sequential") {
            yield* sql.withTransaction(Effect.gen(function*() {
              yield* sql.unsafe("INSERT INTO log VALUES (1, 'outer')")
              yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
                yield* sql.unsafe("INSERT INTO log VALUES (2, 'bad')")
                return yield* Effect.fail("nope")
              })))
              yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (3, 'good')"))
            }))
            out = normVal(yield* sql.unsafe("SELECT id, tag FROM log ORDER BY id"))
          } else if (kind === "outer_rollback_undoes_inner") {
            const ex = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
              yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (1, 'inner')"))
              return yield* Effect.fail("outer")
            })))
            out = { ok: Exit.isSuccess(ex), rows: normVal(yield* sql.unsafe("SELECT id, tag FROM log")) }
          } else if (kind === "returning_in_tx") {
            const ret = yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (7, 'ret') RETURNING id, tag"))
            out = { ret: normVal(ret), rows: normVal(yield* sql.unsafe("SELECT id, tag FROM log")) }
          } else if (kind === "reuse_after_rollback") {
            yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
              yield* sql.unsafe("INSERT INTO log VALUES (1, 'rolled')")
              return yield* Effect.fail("boom")
            })))
            yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (2, 'ok')"))
            out = normVal(yield* sql.unsafe("SELECT id, tag FROM log ORDER BY id"))
          } else {
            yield* sql.unsafe("INSERT INTO log VALUES (1, 'a')")
            out = normVal(yield* sql.unsafe("INSERT INTO log VALUES (1, 'b'),(2, 'c') ON CONFLICT(id) DO UPDATE SET tag = excluded.tag RETURNING id, tag"))
          }
          db.close()
          return out
        })),
      )
    }

    return cases
  },
}
