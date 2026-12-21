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

    return cases
  },
}
