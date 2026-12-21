// Differential oracle for Effect 4.2.0 @effect/sql-sqlite-node against live :memory: SQLite:
//   - CRUD (CREATE, INSERT, SELECT, UPDATE, DELETE, RETURNING, empty results)
//   - Statement helpers: insert (single + multi), update (with omit), in
//   - values & raw (including duplicate column names and DML changes)
//   - transformQueryNames (camelToSnake) & transformResultNames (snakeToCamel)
//   - withTransaction commit/rollback & nested savepoints (2-level & 3-level)
//   - ConstraintError / UniqueViolation / ForeignKey / Check / NotNull / UnknownError mapping
//   - Types: NULL, integers (32-bit + safe 53-bit), doubles, text (unicode/quotes), blobs (empty + binary)
//   - SqliteMigrator.run (initial run, idempotent re-run, failed migration rollback, custom table)

import { existsSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"

function findEffectNodeModules() {
  const here = dirname(fileURLToPath(import.meta.url))
  const root = resolve(here, "..", "..", "..")
  const candidates = [
    process.env.EFFECT_DIR ? dirname(resolve(process.env.EFFECT_DIR)) : null,
    join(root, "..", "mbt-effect", "node_modules"),
    join(root, "node_modules"),
  ].filter(Boolean)
  for (const c of candidates) {
    if (existsSync(join(c, "@effect", "sql-sqlite-node", "dist", "SqliteClient.js"))) {
      return c
    }
  }
  throw new Error("oracle sql_sqlite: @effect/sql-sqlite-node not found in node_modules")
}

function normVal(v) {
  if (v === null || v === undefined) return null
  if (v instanceof Uint8Array) return { bytes: Array.from(v) }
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

export const suite = {
  name: "sql_sqlite",
  pkg: "SqlSqlite",
  async cases({ load }) {
    const nm = findEffectNodeModules()
    const loadPkg = (subpath) => import(pathToFileURL(join(nm, subpath)).href)

    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Fiber = await load("Fiber")
    const Cause = await load("Cause")
    const Reactivity = await load("reactivity/Reactivity")
    const StringMod = await load("String")
    const SqlClientMod = await load("sql/SqlClient")
    const SqliteClient = await loadPkg("@effect/sql-sqlite-node/dist/SqliteClient.js")
    const SqliteMigrator = await loadPkg("@effect/sql-sqlite-node/dist/SqliteMigrator.js")

    const run = (eff) =>
      Effect.runPromise(Effect.scoped(eff).pipe(Effect.provide(Reactivity.layer)))

    const cases = []
    const add = (id, op, input, out) => cases.push({ id, op, in: input, out })

    // 1. CRUD lifecycle
    add(
      "crud/basic",
      "crud_basic",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, qty INTEGER NOT NULL)`
        const ins1 = yield* sql`INSERT INTO items (id, name, qty) VALUES (${1}, ${"apple"}, ${10})`.raw
        const ins2 = yield* sql`INSERT INTO items (id, name, qty) VALUES (${2}, ${"banana"}, ${20})`.raw
        const all1 = yield* sql`SELECT id, name, qty FROM items ORDER BY id`
        const upd = yield* sql`UPDATE items SET qty = ${25} WHERE id = ${2}`.raw
        const afterUpd = yield* sql`SELECT id, name, qty FROM items WHERE id = ${2}`
        const del = yield* sql`DELETE FROM items WHERE id = ${1}`.raw
        const remaining = yield* sql`SELECT id, name, qty FROM items ORDER BY id`
        const empty = yield* sql`SELECT id, name FROM items WHERE id = ${999}`
        return {
          ins1Changes: Number(ins1.changes),
          ins2Changes: Number(ins2.changes),
          all1: normVal(all1),
          updChanges: Number(upd.changes),
          afterUpd: normVal(afterUpd),
          delChanges: Number(del.changes),
          remaining: normVal(remaining),
          empty: normVal(empty),
        }
      })),
    )

    // 2. RETURNING clause
    add(
      "crud/returning",
      "crud_returning",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT NOT NULL)`
        const r1 = yield* sql`INSERT INTO notes (body) VALUES (${"first"}) RETURNING id, body`
        const r2 = yield* sql`INSERT INTO notes (body) VALUES (${"second"}) RETURNING id, body`
        const r3 = yield* sql`UPDATE notes SET body = ${"updated"} WHERE id = ${1} RETURNING id, body`
        const r4 = yield* sql`DELETE FROM notes WHERE id = ${2} RETURNING id, body`
        return {
          r1: normVal(r1),
          r2: normVal(r2),
          r3: normVal(r3),
          r4: normVal(r4),
        }
      })),
    )

    // 3. insert / update / in helpers
    add(
      "helpers/insert_update_in",
      "helpers_insert_update_in",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE products (id INTEGER PRIMARY KEY, title TEXT NOT NULL, price INTEGER NOT NULL, tag TEXT)`
        yield* sql`INSERT INTO products ${sql.insert({ id: 1, title: "pen", price: 100, tag: "office" })}`
        yield* sql`INSERT INTO products ${sql.insert([
          { id: 2, title: "book", price: 500, tag: "read" },
          { id: 3, title: "lamp", price: 1200, tag: "home" },
          { id: 4, title: "mug", price: 300, tag: "home" },
        ])}`
        yield* sql`UPDATE products SET ${sql.update({ id: 99, title: "fountain pen", price: 250, tag: "office" }, ["id"])} WHERE id = ${1}`
        const inIds = yield* sql`SELECT id, title, price FROM products WHERE ${sql.in("id", [1, 3, 4])} ORDER BY id`
        const inTags = yield* sql`SELECT id, title FROM products WHERE tag IN ${sql.in(["home", "read"])} ORDER BY id`
        const inSingle = yield* sql`SELECT id, title FROM products WHERE ${sql.in("id", [2])}`
        return {
          inIds: normVal(inIds),
          inTags: normVal(inTags),
          inSingle: normVal(inSingle),
        }
      })),
    )

    // 4. values & raw including duplicate column names
    add(
      "values/duplicate_columns",
      "values_duplicate_columns",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE a (id INTEGER, label TEXT)`
        yield* sql`CREATE TABLE b (id INTEGER, label TEXT)`
        yield* sql`INSERT INTO a VALUES (1, 'left1'), (2, 'left2')`
        yield* sql`INSERT INTO b VALUES (10, 'right1'), (20, 'right2')`
        const vals = yield* sql`SELECT a.id AS id, b.id AS id, a.label AS tag, b.label AS tag FROM a JOIN b ON b.id = a.id * 10 ORDER BY a.id`.values
        const objs = yield* sql`SELECT a.id AS id, b.id AS id, a.label AS tag, b.label AS tag FROM a JOIN b ON b.id = a.id * 10 ORDER BY a.id`
        const rawSel = yield* sql`SELECT id, label FROM a ORDER BY id`.raw
        const rawDml = yield* sql`UPDATE a SET label = 'changed' WHERE id = 1`.raw
        return {
          vals: normVal(vals),
          objs: normVal(objs),
          rawSel: normVal(rawSel),
          rawDmlChanges: Number(rawDml.changes),
        }
      })),
    )

    // 5. transformQueryNames (camelToSnake) & transformResultNames (snakeToCamel)
    add(
      "transforms/camel_snake",
      "transforms_camel_snake",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({
          filename: ":memory:",
          transformQueryNames: StringMod.camelToSnake,
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE user_profiles (user_id INTEGER PRIMARY KEY, first_name TEXT NOT NULL, last_name TEXT NOT NULL, is_active INTEGER NOT NULL)`
        yield* sql`INSERT INTO user_profiles ${sql.insert({ userId: 1, firstName: "Ada", lastName: "Lovelace", isActive: 1 })}`
        yield* sql`INSERT INTO user_profiles ${sql.insert([
          { userId: 2, firstName: "Grace", lastName: "Hopper", isActive: 1 },
          { userId: 3, firstName: "Alan", lastName: "Turing", isActive: 0 },
        ])}`
        yield* sql`UPDATE user_profiles SET ${sql.update({ userId: 99, firstName: "Ada Augusta", isActive: 0 }, ["userId"])} WHERE user_id = ${1}`
        const rows = yield* sql`SELECT user_id, first_name, last_name, is_active FROM user_profiles WHERE ${sql.in("userId", [1, 2, 3])} ORDER BY user_id`
        const plain = yield* sql.withoutTransforms()`SELECT user_id, first_name FROM user_profiles WHERE user_id = ${2}`
        return {
          rows: normVal(rows),
          plain: normVal(plain),
        }
      })),
    )

    // 6. withTransaction commit & rollback
    add(
      "tx/commit_and_rollback",
      "tx_commit_and_rollback",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE ledger (id INTEGER PRIMARY KEY, amount INTEGER NOT NULL)`
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO ledger VALUES (1, 100)`
          yield* sql`INSERT INTO ledger VALUES (2, 200)`
        }))
        const afterCommit = yield* sql`SELECT id, amount FROM ledger ORDER BY id`
        const rbExit = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO ledger VALUES (3, 300)`
          return yield* Effect.fail("abort-tx")
        })))
        const afterRollback = yield* sql`SELECT id, amount FROM ledger ORDER BY id`
        return {
          afterCommit: normVal(afterCommit),
          rbFailed: Exit.isFailure(rbExit),
          afterRollback: normVal(afterRollback),
        }
      })),
    )

    // 7. Nested savepoints (2-level and 3-level)
    add(
      "tx/nested_savepoints",
      "tx_nested_savepoints",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE events (id INTEGER PRIMARY KEY, name TEXT NOT NULL)`
        // Outer commits, inner 1 commits, inner 2 fails & caught, inner 3 has 3rd-level fail & caught
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO events VALUES (1, 'outer-start')`
          yield* sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO events VALUES (2, 'inner1-ok')`
          }))
          yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO events VALUES (3, 'inner2-rb')`
            return yield* Effect.fail("sp-fail")
          })))
          yield* sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO events VALUES (4, 'inner3-ok')`
            yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
              yield* sql`INSERT INTO events VALUES (5, 'level3-rb')`
              return yield* Effect.fail("sp3-fail")
            })))
          }))
          yield* sql`INSERT INTO events VALUES (6, 'outer-end')`
        }))
        const afterNestedCommit = yield* sql`SELECT id, name FROM events ORDER BY id`

        // Inner commits, then outer rolls back -> neither persists
        yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO events VALUES (10, 'outer-rb')`
          yield* sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO events VALUES (11, 'inner-committed-then-outer-rb')`
          }))
          return yield* Effect.fail("outer-abort")
        })))
        const afterOuterRollback = yield* sql`SELECT id, name FROM events ORDER BY id`
        return {
          afterNestedCommit: normVal(afterNestedCommit),
          afterOuterRollback: normVal(afterOuterRollback),
        }
      })),
    )

    // 8. Error classification (UniqueViolation, NOT NULL, CHECK, FOREIGN KEY, PRIMARY KEY, syntax/missing table)
    const errorScenarios = [
      "unique",
      "primary_key",
      "not_null",
      "check",
      "foreign_key",
      "syntax",
      "missing_table",
    ]
    for (const kind of errorScenarios) {
      add(
        `errors/${kind}`,
        "error_mapping",
        { kind },
        await run(Effect.gen(function*() {
          const sql = yield* SqliteClient.make({ filename: ":memory:" })
          yield* sql`PRAGMA foreign_keys = ON`
          yield* sql`CREATE TABLE parents (id INTEGER PRIMARY KEY)`
          yield* sql`INSERT INTO parents VALUES (1)`
          yield* sql`CREATE TABLE children (
            id INTEGER PRIMARY KEY,
            email TEXT NOT NULL UNIQUE,
            age INTEGER CHECK (age >= 0),
            parent_id INTEGER REFERENCES parents(id)
          )`
          yield* sql`INSERT INTO children (id, email, age, parent_id) VALUES (1, 'a@b.com', 20, 1)`
          let ex
          if (kind === "unique") {
            ex = yield* Effect.exit(sql`INSERT INTO children (id, email, age, parent_id) VALUES (2, 'a@b.com', 25, 1)`)
          } else if (kind === "primary_key") {
            ex = yield* Effect.exit(sql`INSERT INTO children (id, email, age, parent_id) VALUES (1, 'c@d.com', 25, 1)`)
          } else if (kind === "not_null") {
            ex = yield* Effect.exit(sql`INSERT INTO children (id, email, age, parent_id) VALUES (2, NULL, 25, 1)`)
          } else if (kind === "check") {
            ex = yield* Effect.exit(sql`INSERT INTO children (id, email, age, parent_id) VALUES (2, 'e@f.com', -5, 1)`)
          } else if (kind === "foreign_key") {
            ex = yield* Effect.exit(sql`INSERT INTO children (id, email, age, parent_id) VALUES (2, 'g@h.com', 30, 999)`)
          } else if (kind === "syntax") {
            ex = yield* Effect.exit(sql`SELEC FROM broken`)
          } else {
            ex = yield* Effect.exit(sql`SELECT * FROM does_not_exist`)
          }
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    // 9. Data types: blobs, integers, doubles, nulls, unicode text
    add(
      "types/roundtrip",
      "types_roundtrip",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE types_t (
          id INTEGER PRIMARY KEY,
          i INTEGER,
          f REAL,
          t TEXT,
          b BLOB
        )`
        const casesData = [
          { id: 1, i: 0, f: 0.0, t: "", b: new Uint8Array([]) },
          { id: 2, i: -1, f: -0.25, t: "hello\nworld", b: new Uint8Array([0, 1, 127, 128, 255]) },
          { id: 3, i: 2147483647, f: 3.5, t: "你好🚀 'quotes' \"double\"", b: new Uint8Array([10, 20, 30]) },
          { id: 4, i: -2147483648, f: 123.75, t: null, b: null },
          { id: 5, i: 9007199254740991, f: null, t: "max-safe", b: new Uint8Array([255]) },
          { id: 6, i: -9007199254740991, f: -99.5, t: "min-safe", b: new Uint8Array([0]) },
          { id: 7, i: null, f: null, t: null, b: null },
        ]
        for (const row of casesData) {
          yield* sql`INSERT INTO types_t (id, i, f, t, b) VALUES (${row.id}, ${row.i}, ${row.f}, ${row.t}, ${row.b})`
        }
        const rows = yield* sql`SELECT id, i, f, t, b FROM types_t ORDER BY id`
        return normVal(rows)
      })),
    )

    // 10. Migrator table queries: initial run, idempotent re-run, failed migration rollback
    add(
      "migrator/run_and_idempotent",
      "migrator_run_and_idempotent",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        const loader = SqliteMigrator.fromRecord({
          "0001_create_widgets": Effect.gen(function*() {
            yield* sql`CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT NOT NULL)`
            yield* sql`INSERT INTO widgets VALUES (1, 'gear')`
          }),
          "0002_add_second_widget": Effect.gen(function*() {
            yield* sql`INSERT INTO widgets VALUES (2, 'spring')`
          }),
        })
        const first = yield* SqliteMigrator.run({ loader }).pipe(
          Effect.provideService(SqliteClient.SqliteClient, sql),
          Effect.provideService(SqlClientMod.SqlClient, sql),
        )
        const second = yield* SqliteMigrator.run({ loader }).pipe(
          Effect.provideService(SqliteClient.SqliteClient, sql),
          Effect.provideService(SqlClientMod.SqlClient, sql),
        )
        const migRows = yield* sql`SELECT migration_id, name FROM effect_sql_migrations ORDER BY migration_id`
        const widgets = yield* sql`SELECT id, name FROM widgets ORDER BY id`
        return {
          first: first.map(([id, name]) => [id, name]),
          second: second.map(([id, name]) => [id, name]),
          migRows: normVal(migRows),
          widgets: normVal(widgets),
        }
      })),
    )

    add(
      "migrator/failure_rolls_back",
      "migrator_failure_rolls_back",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        const loader = SqliteMigrator.fromRecord({
          "0001_ok": Effect.gen(function*() {
            yield* sql`CREATE TABLE things (id INTEGER PRIMARY KEY)`
            yield* sql`INSERT INTO things VALUES (1)`
          }),
          "0002_boom": Effect.gen(function*() {
            yield* sql`INSERT INTO things VALUES (1)` // PK violation
          }),
        })
        const ex = yield* Effect.exit(
          SqliteMigrator.run({ loader, table: "custom_migrations" }).pipe(
            Effect.provideService(SqliteClient.SqliteClient, sql),
            Effect.provideService(SqlClientMod.SqlClient, sql),
          ),
        )
        const migRows = yield* sql`SELECT migration_id, name FROM custom_migrations ORDER BY migration_id`
        const tableCheck = yield* sql`SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'things'`
        return {
          failed: Exit.isFailure(ex),
          migRows: normVal(migRows),
          tableExists: tableCheck.length > 0,
        }
      })),
    )

    
    // -----------------------------------------------------------------------
    // Wave 20: prepared-statement reuse & cache sizes
    // -----------------------------------------------------------------------
    const isFail = (ex) => Exit.isFailure(ex)
    for (const size of [0, 1, 2, 200]) {
      add(
        "prepared/cache_size_" + size,
        "prepared_reuse",
        { cacheSize: size },
        await run(Effect.gen(function*() {
          const sql = yield* SqliteClient.make({ filename: ":memory:", prepareCacheSize: size })
          yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL)`
          yield* sql`INSERT INTO t VALUES (1, 'a'), (2, 'b'), (3, 'c')`
          const r1 = yield* sql`SELECT v FROM t WHERE id = ${1}`
          const r2 = yield* sql`SELECT v FROM t WHERE id = ${2}`
          const r3 = yield* sql`SELECT v FROM t WHERE id = ${3}`
          const r1b = yield* sql`SELECT v FROM t WHERE id = ${1}`
          yield* sql`UPDATE t SET v = ${"B"} WHERE id = ${2}`
          const r2b = yield* sql`SELECT v FROM t WHERE id = ${2}`
          const other1 = yield* sql`SELECT id FROM t WHERE v = ${"a"}`
          const other2 = yield* sql`SELECT id FROM t WHERE v = ${"B"}`
          const other1b = yield* sql`SELECT id FROM t WHERE v = ${"a"}`
          const unp = yield* sql`SELECT v FROM t WHERE id = ${3}`.unprepared
          const vals = yield* sql`SELECT id, v FROM t WHERE id >= ${2} ORDER BY id`.values
          const again = yield* sql`SELECT v FROM t WHERE id = ${1}`
          return {
            r1: normVal(r1), r2: normVal(r2), r3: normVal(r3), r1b: normVal(r1b), r2b: normVal(r2b),
            other1: normVal(other1), other2: normVal(other2), other1b: normVal(other1b),
            unp: normVal(unp), vals: normVal(vals), again: normVal(again),
          }
        })),
      )
    }

    add(
      "prepared/schema_change",
      "prepared_schema_change",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)`
        yield* sql`INSERT INTO t VALUES (1, 'a')`
        const before = yield* sql`SELECT * FROM t WHERE id = ${1}`
        yield* sql`ALTER TABLE t ADD COLUMN w INTEGER DEFAULT 5`
        const after = yield* sql`SELECT * FROM t WHERE id = ${1}`
        const afterUnprepared = yield* sql`SELECT * FROM t WHERE id = ${1}`.unprepared
        yield* sql`DROP TABLE t`
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, z TEXT)`
        yield* sql`INSERT INTO t VALUES (1, 'zz')`
        const recreated = yield* sql`SELECT * FROM t WHERE id = ${1}`
        const missing = yield* Effect.exit(sql`SELECT v FROM t WHERE id = ${1}`)
        const missingAgain = yield* Effect.exit(sql`SELECT v FROM t WHERE id = ${1}`)
        const ok = yield* sql`SELECT z FROM t WHERE id = ${1}`
        return {
          before: normVal(before),
          after: normVal(after),
          afterUnprepared: normVal(afterUnprepared),
          recreated: normVal(recreated),
          missing: normErr(Exit, Cause, missing),
          missingAgain: normErr(Exit, Cause, missingAgain),
          ok: normVal(ok),
        }
      })),
    )

    add(
      "prepared/error_then_reuse",
      "prepared_error_reuse",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL UNIQUE)`
        yield* sql`INSERT INTO t VALUES (1, 'a')`
        const okBefore = yield* sql`INSERT INTO t VALUES (${2}, ${"b"})`.raw
        const dup = yield* Effect.exit(sql`INSERT INTO t VALUES (${1}, ${"c"})`.raw)
        const dup2 = yield* Effect.exit(sql`INSERT INTO t VALUES (${3}, ${"a"})`.raw)
        const okAfter = yield* sql`INSERT INTO t VALUES (${4}, ${"d"})`.raw
        const badSyntax1 = yield* Effect.exit(sql.unsafe("SELEC 1"))
        const badSyntax2 = yield* Effect.exit(sql.unsafe("SELEC 1"))
        const rows = yield* sql`SELECT id, v FROM t ORDER BY id`
        return {
          okBefore: Number(okBefore.changes),
          dup: normErr(Exit, Cause, dup),
          dup2: normErr(Exit, Cause, dup2),
          okAfter: Number(okAfter.changes),
          badSyntax1: normErr(Exit, Cause, badSyntax1),
          badSyntax2: normErr(Exit, Cause, badSyntax2),
          rows: normVal(rows),
        }
      })),
    )

    // -----------------------------------------------------------------------
    // Wave 20: helpers
    // -----------------------------------------------------------------------
    add(
      "helpers/in_empty_null",
      "helpers_in_empty_null",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)`
        yield* sql`INSERT INTO t VALUES (1, 'x'), (2, NULL), (3, 'z')`
        const empty = yield* Effect.exit(sql`SELECT id FROM t WHERE ${sql.in("id", [])} ORDER BY id`)
        const emptyIn = yield* Effect.exit(sql`SELECT id FROM t WHERE id IN ${sql.in([])} ORDER BY id`)
        const withNull = yield* sql`SELECT id FROM t WHERE ${sql.in("v", ["x", null])} ORDER BY id`
        const notIn = yield* sql`SELECT id FROM t WHERE id NOT IN (SELECT id FROM t WHERE ${sql.in("id", [2])}) ORDER BY id`
        const strings = yield* sql`SELECT id FROM t WHERE ${sql.in("v", ["z", "x"])} ORDER BY id`
        const update = yield* sql`UPDATE t SET v = 'u' WHERE ${sql.in("id", [1, 3])}`.raw
        const after = yield* sql`SELECT id, v FROM t ORDER BY id`
        const summarize = (ex) => Exit.isSuccess(ex) ? { ok: true, rows: normVal(ex.value) } : normErr(Exit, Cause, ex)
        return {
          empty: summarize(empty),
          emptyIn: summarize(emptyIn),
          withNull: normVal(withNull),
          notIn: normVal(notIn),
          strings: normVal(strings),
          updateChanges: Number(update.changes),
          after: normVal(after),
        }
      })),
    )

    add(
      "helpers/multirow_insert_returning",
      "helpers_multirow_insert_returning",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT, n INTEGER)`
        const ret = yield* sql`INSERT INTO t ${sql.insert([
          { id: 1, v: "a", n: 10 },
          { id: 2, v: "b", n: null },
          { id: 3, v: null, n: 30 },
        ])} RETURNING id, v, n`
        const raw = yield* sql`INSERT INTO t ${sql.insert([
          { id: 4, v: "d", n: 40 },
          { id: 5, v: "e", n: 50 },
        ])}`.raw
        const conflict = yield* Effect.exit(sql`INSERT INTO t ${sql.insert([
          { id: 6, v: "f", n: 60 },
          { id: 1, v: "dup", n: 0 },
        ])}`)
        const rows = yield* sql`SELECT id, v, n FROM t ORDER BY id`
        return {
          ret: normVal(ret),
          rawChanges: Number(raw.changes),
          rawLastId: Number(raw.lastInsertRowid),
          conflict: normErr(Exit, Cause, conflict),
          rows: normVal(rows),
        }
      })),
    )

    add(
      "helpers/update_values_unsupported",
      "helpers_update_values",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)`
        yield* sql`INSERT INTO t VALUES (1, 'a'), (2, 'b')`
        const stmt = sql`UPDATE t SET v = u.v FROM ${sql.updateValues([{ id: 2, v: "y" }], "u")} WHERE t.id = u.id`
        const compiled = stmt.compile()
        const ex = yield* Effect.exit(stmt)
        const rows = yield* sql`SELECT id, v FROM t ORDER BY id`
        return {
          compiledSql: compiled[0],
          compiledParams: normVal(compiled[1]),
          result: normErr(Exit, Cause, ex),
          rows: normVal(rows),
        }
      })),
    )

    add(
      "transforms/without_transforms_variants",
      "transforms_without",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({
          filename: ":memory:",
          transformQueryNames: StringMod.camelToSnake,
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE user_profiles (user_id INTEGER PRIMARY KEY, first_name TEXT NOT NULL)`
        yield* sql`INSERT INTO user_profiles ${sql.insert([{ userId: 1, firstName: "Ada" }, { userId: 2, firstName: "Bob" }])}`
        const transformed = yield* sql`SELECT user_id, first_name FROM user_profiles ORDER BY user_id`
        const clientPlain = yield* sql.withoutTransforms()`SELECT user_id, first_name FROM user_profiles ORDER BY user_id`
        const stmtPlain = yield* sql`SELECT user_id, first_name FROM user_profiles ORDER BY user_id`.withoutTransform
        const plainValues = yield* sql.withoutTransforms()`SELECT user_id, first_name FROM user_profiles ORDER BY user_id`.values
        const plainInsert = yield* sql.withoutTransforms()`INSERT INTO user_profiles ${sql.insert({ user_id: 3, first_name: "Cy" })}`.raw
        const where = yield* sql`SELECT first_name FROM user_profiles WHERE user_id = ${3}`
        const plainUnprepared = yield* sql.withoutTransforms()`SELECT user_id FROM user_profiles ORDER BY user_id`.unprepared
        return {
          transformed: normVal(transformed),
          clientPlain: normVal(clientPlain),
          stmtPlain: normVal(stmtPlain),
          plainValues: normVal(plainValues),
          plainInsertChanges: Number(plainInsert.changes),
          where: normVal(where),
          plainUnprepared: normVal(plainUnprepared),
        }
      })),
    )

    add(
      "transforms/result_only",
      "transforms_result_only",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({
          filename: ":memory:",
          transformResultNames: StringMod.snakeToCamel,
        })
        yield* sql`CREATE TABLE t (some_col TEXT, other_col_name INTEGER)`
        yield* sql`INSERT INTO t VALUES ('x', 1)`
        const rows = yield* sql`SELECT some_col, other_col_name FROM t`
        const plain = yield* sql`SELECT some_col, other_col_name FROM t`.withoutTransform
        return { rows: normVal(rows), plain: normVal(plain) }
      })),
    )

    // -----------------------------------------------------------------------
    // Wave 20: transaction / savepoint error edges
    // -----------------------------------------------------------------------
    add(
      "tx/sql_error_inside_rolls_back",
      "tx_sql_error_inside",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL)`
        yield* sql`INSERT INTO t VALUES (1, 'a')`
        const ex = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (2, 'b')`
          yield* sql`INSERT INTO t VALUES (1, 'dup')`
          yield* sql`INSERT INTO t VALUES (3, 'c')`
        })))
        const after = yield* sql`SELECT id, v FROM t ORDER BY id`
        const committed = yield* sql.withTransaction(sql`INSERT INTO t VALUES (4, 'd') RETURNING id`)
        const afterNext = yield* sql`SELECT id FROM t ORDER BY id`
        return {
          failed: isFail(ex),
          error: normErr(Exit, Cause, ex),
          after: normVal(after),
          committed: normVal(committed),
          afterNext: normVal(afterNext),
        }
      })),
    )

    add(
      "tx/defect_inside_rolls_back",
      "tx_defect_inside",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        const ex = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* Effect.die("boom")
        })))
        const after = yield* sql`SELECT id FROM t ORDER BY id`
        const next = yield* sql.withTransaction(sql`INSERT INTO t VALUES (2)`.pipe(Effect.as("ok")))
        const afterNext = yield* sql`SELECT id FROM t ORDER BY id`
        return { died: isFail(ex), after: normVal(after), next, afterNext: normVal(afterNext) }
      })),
    )

    add(
      "tx/nested_error_propagates",
      "tx_nested_propagate",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        const ex = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO t VALUES (2)`
            yield* sql`INSERT INTO t VALUES (1)`
          }))
          yield* sql`INSERT INTO t VALUES (3)`
        })))
        const after = yield* sql`SELECT id FROM t ORDER BY id`
        // inner SQL error caught inside inner tx: inner rolled back, outer continues
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (10)`
          yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
            yield* sql`INSERT INTO t VALUES (11)`
            yield* sql`INSERT INTO t VALUES (10)`
          })))
          yield* sql`INSERT INTO t VALUES (12)`
        }))
        const afterCaught = yield* sql`SELECT id FROM t ORDER BY id`
        return {
          failed: isFail(ex),
          error: normErr(Exit, Cause, ex),
          after: normVal(after),
          afterCaught: normVal(afterCaught),
        }
      })),
    )

    add(
      "tx/interrupt_inside_rolls_back",
      "tx_interrupt_inside",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        const fiber = yield* Effect.forkChild(sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* Effect.sleep("10 seconds")
          yield* sql`INSERT INTO t VALUES (2)`
        })))
        yield* Effect.sleep("20 millis")
        yield* Fiber.interrupt(fiber); const ex = yield* Fiber.join(fiber).pipe(Effect.exit)
        const after = yield* sql`SELECT id FROM t ORDER BY id`
        const next = yield* sql`INSERT INTO t VALUES (3) RETURNING id`
        return { interrupted: isFail(ex), after: normVal(after), next: normVal(next) }
      })),
    )

    // -----------------------------------------------------------------------
    // Wave 20: PRAGMA, types, raw metadata
    // -----------------------------------------------------------------------
    add(
      "schema/introspection_functions",
      "schema_introspection",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT DEFAULT 'anon')`
        yield* sql`CREATE INDEX t_name ON t (name)`
        yield* sql`CREATE VIEW tv AS SELECT id FROM t`
        const objects = yield* sql`SELECT type, name, tbl_name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name`
        const ddl = yield* sql`SELECT sql FROM sqlite_master WHERE name = 't'`.values
        const cols = yield* sql`SELECT name FROM pragma_table_xinfo('t')`
        return { objects: normVal(objects), ddl: normVal(ddl) }
      })),
    )

    add(
      "types/booleans_and_params",
      "types_params",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        const b = yield* sql`SELECT ${true} AS b, ${false} AS c`
        const u = yield* sql.unsafe("SELECT ? AS u, ? AS n", [undefined, null])
        const neg = yield* Effect.exit(sql`SELECT ${-5n} AS n`)
        const safeBig = yield* sql`SELECT ${42n} AS s, ${-42n} AS t`
        const multi = yield* sql.unsafe("SELECT ? AS a, ? AS b, ? AS c", [1, "two", 3.5])
        return {
          b: normVal(b),
          u: normVal(u),
          neg: normErr(Exit, Cause, neg),
          safeBig: normVal(safeBig),
          multi: normVal(multi),
        }
      })),
    )

    add(
      "raw/metadata_and_values_empty",
      "raw_metadata",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)`
        const i1 = yield* sql`INSERT INTO t (v) VALUES ('a'), ('b')`.raw
        const i2 = yield* sql`INSERT INTO t (v) VALUES ('c')`.raw
        const upd = yield* sql`UPDATE t SET v = 'z' WHERE id > 10`.raw
        const del = yield* sql`DELETE FROM t WHERE id = 1`.raw
        const emptyValues = yield* sql`SELECT id, v FROM t WHERE id = 99`.values
        const emptyRaw = yield* sql`SELECT id, v FROM t WHERE id = 99`.raw
        const emptyUnprepValues = yield* sql`SELECT id, v FROM t WHERE id = 99`.valuesUnprepared
        const blobRaw = yield* sql`SELECT x'00ff10' AS b, NULL AS n`.raw
        return {
          i1: { changes: Number(i1.changes), lastInsertRowid: Number(i1.lastInsertRowid) },
          i2: { changes: Number(i2.changes), lastInsertRowid: Number(i2.lastInsertRowid) },
          upd: { changes: Number(upd.changes) },
          del: { changes: Number(del.changes) },
          emptyValues: normVal(emptyValues),
          emptyRaw: normVal(emptyRaw),
          emptyUnprepValues: normVal(emptyUnprepValues),
          blobRaw: normVal(blobRaw),
        }
      })),
    )

    // -----------------------------------------------------------------------
    // Wave 20: migrator ordering, duplicates, later runs
    // -----------------------------------------------------------------------
    add(
      "migrator/out_of_order_sorted",
      "migrator_ordering",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        const loader = SqliteMigrator.fromRecord({
          "0003_c": Effect.gen(function*() { yield* sql`CREATE TABLE IF NOT EXISTS log (seq INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT)`; yield* sql`INSERT INTO log (name) VALUES ('c')` }),
          "0001_a": Effect.gen(function*() { yield* sql`CREATE TABLE IF NOT EXISTS log (seq INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT)`; yield* sql`INSERT INTO log (name) VALUES ('a')` }),
          "0002_b": Effect.gen(function*() { yield* sql`CREATE TABLE IF NOT EXISTS log (seq INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT)`; yield* sql`INSERT INTO log (name) VALUES ('b')` }),
        })
        const applied = yield* SqliteMigrator.run({ loader }).pipe(
          Effect.provideService(SqliteClient.SqliteClient, sql),
          Effect.provideService(SqlClientMod.SqlClient, sql),
        )
        const log = yield* sql`SELECT seq, name FROM log ORDER BY seq`
        return { applied: applied.map(([id, name]) => [id, name]), log: normVal(log) }
      })),
    )

    add(
      "migrator/duplicates",
      "migrator_duplicates",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        const loader = Effect.succeed([
          [1, "x", sql`CREATE TABLE x (id INTEGER)`],
          [1, "y", sql`CREATE TABLE y (id INTEGER)`],
        ])
        const ex = yield* Effect.exit(SqliteMigrator.run({ loader }).pipe(
          Effect.provideService(SqliteClient.SqliteClient, sql),
          Effect.provideService(SqlClientMod.SqlClient, sql),
        ))
        const err = Exit.isFailure(ex) ? Cause.squash(ex.cause) : null
        const tables = yield* sql`SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('x', 'y') ORDER BY name`
        return {
          failed: isFail(ex),
          kind: err?.kind ?? null,
          tables: normVal(tables),
        }
      })),
    )

    add(
      "migrator/incremental_runs",
      "migrator_incremental",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        const provide = (eff) => eff.pipe(
          Effect.provideService(SqliteClient.SqliteClient, sql),
          Effect.provideService(SqlClientMod.SqlClient, sql),
        )
        const first = yield* provide(SqliteMigrator.run({ loader: SqliteMigrator.fromRecord({
          "0001_a": sql`CREATE TABLE a (id INTEGER)`,
          "0002_b": sql`CREATE TABLE b (id INTEGER)`,
        }) }))
        const latest1 = yield* provide(SqliteMigrator.latestMigration ? SqliteMigrator.latestMigration() : Effect.succeed(null)).pipe(Effect.catchCause(() => Effect.succeed(null)))
        const second = yield* provide(SqliteMigrator.run({ loader: SqliteMigrator.fromRecord({
          "0001_a": sql`CREATE TABLE a (id INTEGER)`,
          "0002_b": sql`CREATE TABLE b (id INTEGER)`,
          "0003_c": sql`CREATE TABLE c (id INTEGER)`,
        }) }))
        // applied migration missing from the loader (skipped silently by Effect)
        const third = yield* provide(SqliteMigrator.run({ loader: SqliteMigrator.fromRecord({
          "0001_a": sql`CREATE TABLE a (id INTEGER)`,
          "0004_d": sql`CREATE TABLE d (id INTEGER)`,
        }) }))
        // new migration with an id lower than the latest applied
        const fourth = yield* provide(SqliteMigrator.run({ loader: SqliteMigrator.fromRecord({
          "0000_early": sql`CREATE TABLE e (id INTEGER)`,
          "0005_e": sql`CREATE TABLE ee (id INTEGER)`,
        }) }))
        const migRows = yield* sql`SELECT migration_id, name FROM effect_sql_migrations ORDER BY migration_id`
        const tables = yield* sql`SELECT name FROM sqlite_master WHERE type = 'table' AND name <> 'effect_sql_migrations' ORDER BY name`
        return {
          first: first.map(([id, name]) => [id, name]),
          second: second.map(([id, name]) => [id, name]),
          third: third.map(([id, name]) => [id, name]),
          fourth: fourth.map(([id, name]) => [id, name]),
          migRows: normVal(migRows),
          tables: normVal(tables),
        }
      })),
    )

    
    // Wave 20: additional edges to reach 45+
    add(
      "crud/upsert_and_returning_empty",
      "crud_upsert",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE kv (k TEXT PRIMARY KEY, v INTEGER NOT NULL, hits INTEGER NOT NULL DEFAULT 0)`
        const a = yield* sql`INSERT INTO kv (k, v) VALUES (${"a"}, ${1}) ON CONFLICT (k) DO UPDATE SET v = v + excluded.v, hits = hits + 1 RETURNING k, v, hits`
        const b = yield* sql`INSERT INTO kv (k, v) VALUES (${"a"}, ${5}) ON CONFLICT (k) DO UPDATE SET v = v + excluded.v, hits = hits + 1 RETURNING k, v, hits`
        const c = yield* sql`INSERT INTO kv (k, v) VALUES (${"a"}, ${5}) ON CONFLICT (k) DO NOTHING RETURNING k, v, hits`
        const d = yield* sql`UPDATE kv SET v = 0 WHERE k = ${"missing"} RETURNING k`
        const ign = yield* sql`INSERT OR IGNORE INTO kv (k, v) VALUES (${"a"}, ${9})`.raw
        const rows = yield* sql`SELECT k, v, hits FROM kv ORDER BY k`
        return { a: normVal(a), b: normVal(b), c: normVal(c), d: normVal(d), ignChanges: Number(ign.changes), rows: normVal(rows) }
      })),
    )

    add(
      "query/aggregates_and_expressions",
      "query_aggregates",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE s (g TEXT, n INTEGER)`
        yield* sql`INSERT INTO s VALUES ('a', 1), ('a', 2), ('b', 5), ('b', NULL), ('c', 7)`
        const agg = yield* sql`SELECT g, COUNT(*) AS cnt, SUM(n) AS total, AVG(n) AS avg, MAX(n) AS mx FROM s GROUP BY g ORDER BY g`
        const emptyAgg = yield* sql`SELECT COUNT(*) AS cnt, SUM(n) AS total FROM s WHERE g = ${"zz"}`
        const expr = yield* sql`SELECT typeof(n) AS t, COALESCE(n, -1) AS c, n / 2 AS half, CAST(n AS TEXT) AS txt FROM s ORDER BY rowid`
        const cte = yield* sql`WITH big AS (SELECT * FROM s WHERE n > ${2}) SELECT g, n FROM big ORDER BY n DESC`
        const win = yield* sql`SELECT g, n, ROW_NUMBER() OVER (ORDER BY rowid) AS rn FROM s ORDER BY rn`
        return { agg: normVal(agg), emptyAgg: normVal(emptyAgg), expr: normVal(expr), cte: normVal(cte), win: normVal(win) }
      })),
    )

    add(
      "query/joins_and_subqueries",
      "query_joins",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE u (id INTEGER PRIMARY KEY, name TEXT)`
        yield* sql`CREATE TABLE o (id INTEGER PRIMARY KEY, uid INTEGER, amount REAL)`
        yield* sql`INSERT INTO u VALUES (1, 'ann'), (2, 'bob'), (3, 'cy')`
        yield* sql`INSERT INTO o VALUES (1, 1, 10.5), (2, 1, 2.25), (3, 2, 7.0)`
        const left = yield* sql`SELECT u.name, SUM(o.amount) AS total FROM u LEFT JOIN o ON o.uid = u.id GROUP BY u.id ORDER BY u.id`
        const sub = yield* sql`SELECT name FROM u WHERE id IN (SELECT uid FROM o WHERE amount > ${5}) ORDER BY id`
        const exists = yield* sql`SELECT name, EXISTS (SELECT 1 FROM o WHERE o.uid = u.id) AS has_orders FROM u ORDER BY id`
        const scalar = yield* sql`SELECT (SELECT COUNT(*) FROM o) AS orders, (SELECT name FROM u WHERE id = ${3}) AS third`
        return { left: normVal(left), sub: normVal(sub), exists: normVal(exists), scalar: normVal(scalar) }
      })),
    )

    add(
      "schema/views_triggers_indexes",
      "schema_objects",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)`
        yield* sql`CREATE TABLE audit (msg TEXT)`
        yield* sql`CREATE INDEX t_v ON t (v)`
        yield* sql`CREATE VIEW tv AS SELECT id, upper(v) AS uv FROM t`
        yield* sql`CREATE TRIGGER t_ai AFTER INSERT ON t BEGIN INSERT INTO audit VALUES ('ins:' || NEW.v); END`
        yield* sql`INSERT INTO t VALUES (1, 'a'), (2, 'b')`
        const view = yield* sql`SELECT * FROM tv ORDER BY id`
        const audit = yield* sql`SELECT msg FROM audit ORDER BY rowid`
        const objs = yield* sql`SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name`
        const plan = yield* sql`EXPLAIN QUERY PLAN SELECT id FROM t WHERE v = ${"a"}`.values
        return { view: normVal(view), audit: normVal(audit), objs: normVal(objs), planUsesIndex: JSON.stringify(plan).includes("t_v") }
      })),
    )

    add(
      "tx/manual_savepoint",
      "tx_manual_savepoint",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        yield* sql.withTransaction(Effect.gen(function*() {
          yield* sql`INSERT INTO t VALUES (1)`
          yield* sql`SAVEPOINT manual`
          yield* sql`INSERT INTO t VALUES (2)`
          yield* sql`ROLLBACK TO SAVEPOINT manual`
          yield* sql`RELEASE SAVEPOINT manual`
          yield* sql`INSERT INTO t VALUES (3)`
        }))
        const after = yield* sql`SELECT id FROM t ORDER BY id`
        const outside = yield* Effect.exit(sql`RELEASE SAVEPOINT nope`)
        return { after: normVal(after), outsideErr: normErr(Exit, Cause, outside) }
      })),
    )

    add(
      "tx/begin_modes",
      "tx_begin_modes",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`CREATE TABLE t (id INTEGER PRIMARY KEY)`
        const results = {}
        for (const mode of ["BEGIN", "BEGIN IMMEDIATE", "BEGIN EXCLUSIVE", "BEGIN DEFERRED"]) {
          const ex = yield* Effect.exit(sql.withTransaction(sql`INSERT INTO t DEFAULT VALUES RETURNING id`).pipe(Effect.provideService(SqlClientMod.BeginTransaction, mode)))
          results[mode] = Exit.isSuccess(ex) ? normVal(ex.value) : normErr(Exit, Cause, ex)
        }
        const bad = yield* Effect.exit(sql.withTransaction(sql`INSERT INTO t DEFAULT VALUES`).pipe(Effect.provideService(SqlClientMod.BeginTransaction, "BEGIN NONSENSE")))
        results.bad = normErr(Exit, Cause, bad)
        results.rows = normVal(yield* sql`SELECT id FROM t ORDER BY id`)
        return results
      })),
    )

    add(
      "errors/constraint_variants",
      "errors_variants",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        yield* sql`PRAGMA foreign_keys = ON`
        yield* sql`CREATE TABLE p (id INTEGER PRIMARY KEY)`
        yield* sql`CREATE TABLE c (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES p(id), code TEXT UNIQUE)`
        yield* sql`INSERT INTO p VALUES (1)`
        yield* sql`INSERT INTO c VALUES (1, 1, 'x')`
        const restrict = yield* Effect.exit(sql`DELETE FROM p WHERE id = 1`)
        yield* sql`INSERT INTO c VALUES (2, 1, 'y')`
        const uniqUpdate = yield* Effect.exit(sql`UPDATE c SET code = 'x' WHERE id = 2`)
        const missingBind = yield* Effect.exit(sql.unsafe("SELECT ? AS a", []))
        const missingCol = yield* Effect.exit(sql`SELECT nope FROM c`)
        const tooManyCols = yield* Effect.exit(sql.unsafe("INSERT INTO c VALUES (3, 1)"))
        const badFn = yield* Effect.exit(sql.unsafe("SELECT no_such_fn(1)"))
        const rows = yield* sql`SELECT id, pid, code FROM c ORDER BY id`
        return {
          restrict: normErr(Exit, Cause, restrict),
          uniqUpdate: normErr(Exit, Cause, uniqUpdate),
          missingBind: normErr(Exit, Cause, missingBind),
          missingCol: normErr(Exit, Cause, missingCol),
          tooManyCols: normErr(Exit, Cause, tooManyCols),
          badFn: normErr(Exit, Cause, badFn),
          rows: normVal(rows),
        }
      })),
    )

    add(
      "types/dates_and_numeric",
      "types_misc",
      {},
      await run(Effect.gen(function*() {
        const sql = yield* SqliteClient.make({ filename: ":memory:" })
        const d = new Date("2024-01-02T03:04:05.000Z")
        const date = yield* Effect.exit(sql`SELECT ${d} AS d`)
        const numeric = yield* sql`SELECT 1.0 AS f, 1 AS i, '1' AS t, x'31' AS b, NULL AS n`
        const inf = yield* sql`SELECT 1e308 * 10 AS inf, -1e308 * 10 AS ninf`
        const normInf = (rows) => normVal(rows).map((r) => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, typeof v === "number" && !Number.isFinite(v) ? String(v) : v])))
        return {
          date: Exit.isSuccess(date) ? { ok: true, rows: normVal(date.value) } : normErr(Exit, Cause, date),
          numeric: normVal(numeric),
          inf: normInf(inf),
        }
      })),
    )


    // === Wave 22: 46 additional live SQLite cases (query/params, errors, transforms, transactions) ===
    const w22Queries = [
      { id: "cte_recursive", setup: [], query: "WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM cnt WHERE x < 5) SELECT x FROM cnt ORDER BY x", params: [], mode: "rows" },
      { id: "window_row_number", setup: ["CREATE TABLE s (dept TEXT, amt INTEGER)", "INSERT INTO s VALUES ('a',10),('a',30),('a',20),('b',5),('b',15)"], query: "SELECT dept, amt, ROW_NUMBER() OVER (PARTITION BY dept ORDER BY amt DESC) AS rn, SUM(amt) OVER (PARTITION BY dept) AS tot FROM s ORDER BY dept, rn", params: [], mode: "rows" },
      { id: "case_coalesce_nullif", setup: [], query: "SELECT COALESCE(NULL, NULL, 'ok') AS c, NULLIF(5, 5) AS n1, NULLIF(5, 6) AS n2, IFNULL(NULL, 42) AS i, IIF(1 < 2, 'yes', 'no') AS b, CASE 2 WHEN 1 THEN 'one' WHEN 2 THEN 'two' ELSE 'other' END AS k", params: [], mode: "rows" },
      { id: "json_functions", setup: [], query: "SELECT json_object('a', 1, 'b', 'hi') AS obj, json_array(1, 'x', NULL) AS arr, json_extract('{\"k\":[10,20]}', '$.k[1]') AS ex, json_type('{\"a\":true}', '$.a') AS jt", params: [], mode: "rows" },
      { id: "string_functions", setup: [], query: "SELECT substr('abcdef', 2, 3) AS sub, instr('hello world', 'world') AS pos, replace('foo-bar-foo', 'foo', 'baz') AS rep, trim('  hi  ') AS tr, lower('AbC') AS lo, upper('AbC') AS up, length('hello') AS len, hex(x'0a1bff') AS hx, unicode('A') AS uni", params: [], mode: "rows" },
      { id: "math_typeof", setup: [], query: "SELECT abs(-42) AS a, round(3.14159, 2) AS r, max(3, 9, 1) AS mx, min(3, 9, 1) AS mn, typeof(1) AS ti, typeof(1.5) AS tf, typeof('x') AS tt, typeof(x'00') AS tb, typeof(NULL) AS tn", params: [], mode: "rows" },
      { id: "set_ops_union_intersect_except", setup: ["CREATE TABLE a (v INTEGER)", "CREATE TABLE b (v INTEGER)", "INSERT INTO a VALUES (1),(2),(3)", "INSERT INTO b VALUES (2),(3),(4)"], query: "SELECT v, 'u' AS k FROM (SELECT v FROM a UNION SELECT v FROM b) UNION ALL SELECT v, 'i' AS k FROM (SELECT v FROM a INTERSECT SELECT v FROM b) UNION ALL SELECT v, 'e' AS k FROM (SELECT v FROM a EXCEPT SELECT v FROM b) ORDER BY k, v", params: [], mode: "rows" },
      { id: "like_glob_nocase", setup: ["CREATE TABLE w (s TEXT)", "INSERT INTO w VALUES ('Alpha'),('beta'),('100%'),('1000'),('a_b')"], query: "SELECT s FROM w WHERE s LIKE '100!%' ESCAPE '!' OR s COLLATE NOCASE = 'alpha' OR s GLOB 'a?b' ORDER BY s", params: [], mode: "rows" },
      { id: "order_nulls_first_last", setup: ["CREATE TABLE n (id INTEGER, v INTEGER)", "INSERT INTO n VALUES (1, NULL),(2, 20),(3, 10),(4, NULL)"], query: "SELECT id, v FROM n ORDER BY v ASC NULLS LAST, id ASC LIMIT 3 OFFSET 1", params: [], mode: "rows" },
      { id: "group_concat_having", setup: ["CREATE TABLE g (grp TEXT, tag TEXT)", "INSERT INTO g VALUES ('x','b'),('x','a'),('x','a'),('y','c')"], query: "SELECT grp, COUNT(DISTINCT tag) AS dc, GROUP_CONCAT(tag, ',') AS joined FROM (SELECT grp, tag FROM g ORDER BY grp, tag) GROUP BY grp HAVING COUNT(*) >= 2", params: [], mode: "rows" },
      { id: "param_edge_ints", setup: [], query: "SELECT ? AS z, ? AS neg, ? AS i32max, ? AS i32min, ? AS i53max, ? AS i53min", params: [0, -1, 2147483647, -2147483648, 9007199254740991, -9007199254740991], mode: "rows" },
      { id: "param_edge_floats", setup: [], query: "SELECT ? AS z, ? AS neg, ? AS pi, ? AS big, ? AS tiny", params: [0.0, -0.5, 3.141592653589793, 1e100, -1e-10], mode: "rows" },
      { id: "param_edge_strings", setup: [], query: "SELECT ? AS emp, ? AS q, ? AS ws, ? AS uni", params: ["", "'\"\\", "a\nb\tc", "你好🚀世界"], mode: "rows" },
      { id: "param_edge_blobs", setup: [], query: "SELECT ? AS emp, ? AS bin, length(?) AS blen", params: [{ bytes: [] }, { bytes: [0, 1, 127, 128, 254, 255] }, { bytes: [0, 1, 127, 128, 254, 255] }], mode: "rows" },
      { id: "values_mode_multi", setup: ["CREATE TABLE vm (a INTEGER, b TEXT, c REAL)", "INSERT INTO vm VALUES (1, 'x', 1.5),(2, NULL, -2.5),(NULL, '', 0.0)"], query: "SELECT a, b, c FROM vm ORDER BY rowid", params: [], mode: "values" },
      { id: "raw_dml_update_multi", setup: ["CREATE TABLE rd (id INTEGER PRIMARY KEY, v INTEGER)", "INSERT INTO rd VALUES (1, 10),(2, 20),(3, 30)"], query: "UPDATE rd SET v = v + 1 WHERE v >= ?", params: [20], mode: "raw" },
      { id: "exists_and_scalar_subquery", setup: ["CREATE TABLE p (id INTEGER PRIMARY KEY, name TEXT)", "CREATE TABLE c (pid INTEGER, score INTEGER)", "INSERT INTO p VALUES (1,'a'),(2,'b')", "INSERT INTO c VALUES (1,10),(1,25)"], query: "SELECT p.name, EXISTS(SELECT 1 FROM c WHERE c.pid = p.id) AS has_c, (SELECT MAX(score) FROM c WHERE c.pid = p.id) AS max_s FROM p ORDER BY p.id", params: [], mode: "rows" },
      { id: "generated_columns", setup: ["CREATE TABLE gc (a INTEGER, b INTEGER, s INTEGER GENERATED ALWAYS AS (a + b) STORED, v INTEGER GENERATED ALWAYS AS (a * b) VIRTUAL)", "INSERT INTO gc(a, b) VALUES (3, 4),(5, 6)"], query: "SELECT a, b, s, v FROM gc ORDER BY a", params: [], mode: "rows" },
      { id: "returning_update_delete", setup: ["CREATE TABLE ret (id INTEGER PRIMARY KEY, name TEXT)", "INSERT INTO ret VALUES (1,'a'),(2,'b'),(3,'c')"], query: "DELETE FROM ret WHERE id >= ? RETURNING id, name", params: [2], mode: "rows" },
      { id: "upsert_where_clause", setup: ["CREATE TABLE up (k TEXT PRIMARY KEY, v INTEGER)", "INSERT INTO up VALUES ('a', 10),('b', 20)"], query: "INSERT INTO up VALUES ('a', 5),('b', 25),('c', 1) ON CONFLICT(k) DO UPDATE SET v = excluded.v WHERE excluded.v > up.v RETURNING k, v", params: [], mode: "rows" },
    ]
    const decodeParam = (p) => (p && typeof p === "object" && Array.isArray(p.bytes) ? new Uint8Array(p.bytes) : p)
    for (const q of w22Queries) {
      add(
        "query/" + q.id,
        "w22_query",
        q,
        await run(Effect.gen(function*() {
          const sql = yield* SqliteClient.make({ filename: ":memory:" })
          for (const st of q.setup) yield* sql.unsafe(st)
          const stmt = sql.unsafe(q.query, q.params.map(decodeParam))
          if (q.mode === "values") return normVal(yield* stmt.values)
          if (q.mode === "raw") {
            const r = yield* stmt.raw
            return { changes: Number(r.changes ?? 0) }
          }
          return normVal(yield* stmt)
        })),
      )
    }

    const w22Errors = [
      { id: "unique_composite", setup: ["CREATE TABLE uc (a INT, b INT, UNIQUE(a, b))", "INSERT INTO uc VALUES (1, 2)"], query: "INSERT INTO uc VALUES (1, 2)" },
      { id: "unique_index", setup: ["CREATE TABLE ui (k TEXT)", "CREATE UNIQUE INDEX idx_ui_k ON ui(k)", "INSERT INTO ui VALUES ('dup')"], query: "INSERT INTO ui VALUES ('dup')" },
      { id: "not_null_update", setup: ["CREATE TABLE nn (id INT PRIMARY KEY, v TEXT NOT NULL)", "INSERT INTO nn VALUES (1, 'ok')"], query: "UPDATE nn SET v = NULL WHERE id = 1" },
      { id: "check_update", setup: ["CREATE TABLE ck (id INT PRIMARY KEY, n INT CHECK(n > 0))", "INSERT INTO ck VALUES (1, 5)"], query: "UPDATE ck SET n = -1 WHERE id = 1" },
      { id: "fk_delete_restrict", setup: ["PRAGMA foreign_keys = ON", "CREATE TABLE par (id INT PRIMARY KEY)", "CREATE TABLE ch (pid INT REFERENCES par(id))", "INSERT INTO par VALUES (1)", "INSERT INTO ch VALUES (1)"], query: "DELETE FROM par WHERE id = 1" },
      { id: "fk_update_restrict", setup: ["PRAGMA foreign_keys = ON", "CREATE TABLE par (id INT PRIMARY KEY)", "CREATE TABLE ch (pid INT REFERENCES par(id))", "INSERT INTO par VALUES (1)", "INSERT INTO ch VALUES (1)"], query: "UPDATE par SET id = 2 WHERE id = 1" },
      { id: "missing_column", setup: ["CREATE TABLE mc (id INT)"], query: "SELECT nope FROM mc" },
      { id: "ambiguous_column", setup: ["CREATE TABLE t1 (id INT)", "CREATE TABLE t2 (id INT)"], query: "SELECT id FROM t1 JOIN t2" },
      { id: "strict_datatype", setup: ["CREATE TABLE st (id INT PRIMARY KEY, n INTEGER) STRICT"], query: "INSERT INTO st VALUES (1, 'not_an_int')" },
      { id: "trigger_abort", setup: ["CREATE TABLE tr (v INT)", "CREATE TRIGGER tr_bi BEFORE INSERT ON tr BEGIN SELECT RAISE(ABORT, 'blocked'); END"], query: "INSERT INTO tr VALUES (1)" },
    ]
    for (const e of w22Errors) {
      add(
        "errors/w22_" + e.id,
        "w22_error",
        e,
        await run(Effect.gen(function*() {
          const sql = yield* SqliteClient.make({ filename: ":memory:" })
          for (const st of e.setup) yield* sql.unsafe(st)
          const ex = yield* Effect.exit(sql.unsafe(e.query))
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    const w22Transforms = [
      "insert_camel_snake",
      "update_camel_snake",
      "nested_acronyms",
      "empty_result",
      "values_ignores_result_transform",
      "raw_with_transforms",
      "without_transforms_preserves_snake",
      "query_only_transform",
    ]
    for (const kind of w22Transforms) {
      add(
        "transforms/w22_" + kind,
        "w22_transform",
        { kind },
        await run(Effect.gen(function*() {
          const opts = kind === "query_only_transform"
            ? { filename: ":memory:", transformQueryNames: StringMod.camelToSnake }
            : { filename: ":memory:", transformQueryNames: StringMod.camelToSnake, transformResultNames: StringMod.snakeToCamel }
          const sql = yield* SqliteClient.make(opts)
          yield* sql.unsafe("CREATE TABLE users (user_id INTEGER PRIMARY KEY, first_name TEXT, last_name TEXT, http_url TEXT)")
          if (kind === "insert_camel_snake") {
            yield* sql`INSERT INTO users ${sql.insert({ userId: 1, firstName: "Ada", lastName: "Lovelace", httpUrl: "https://ex" })}`
            return normVal(yield* sql.unsafe("SELECT user_id, first_name, last_name, http_url FROM users"))
          }
          if (kind === "update_camel_snake") {
            yield* sql.unsafe("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'https://a')")
            yield* sql`UPDATE users SET ${sql.update({ firstName: "Grace", httpUrl: "https://b" })} WHERE user_id = 1`
            return normVal(yield* sql.unsafe("SELECT user_id, first_name, last_name, http_url FROM users"))
          }
          if (kind === "nested_acronyms") {
            return normVal(yield* sql.unsafe("SELECT 1 AS user_id, 2 AS http_url, 3 AS created_at_ms, 4 AS _leading, 5 AS alreadyCamel"))
          }
          if (kind === "empty_result") {
            return normVal(yield* sql.unsafe("SELECT user_id, first_name FROM users WHERE user_id = 999"))
          }
          if (kind === "values_ignores_result_transform") {
            yield* sql.unsafe("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'u')")
            return normVal(yield* sql.unsafe("SELECT user_id, first_name FROM users").values)
          }
          if (kind === "raw_with_transforms") {
            yield* sql.unsafe("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'u')")
            return normVal(yield* sql.unsafe("SELECT user_id, first_name FROM users").raw)
          }
          if (kind === "without_transforms_preserves_snake") {
            yield* sql.unsafe("INSERT INTO users VALUES (1, 'Ada', 'Lovelace', 'u')")
            const plain = sql.withoutTransforms()
            return normVal(yield* plain.unsafe("SELECT user_id, first_name FROM users"))
          }
          yield* sql`INSERT INTO users ${sql.insert({ userId: 2, firstName: "Alan", lastName: "Turing", httpUrl: "https://t" })}`
          return normVal(yield* sql.unsafe("SELECT user_id, first_name FROM users"))
        })),
      )
    }

    const w22Txs = [
      "empty_commit",
      "readonly_select",
      "deep_savepoints_4",
      "savepoint_sequential",
      "outer_rollback_undoes_committed_inner",
      "foreign_key_deferred",
      "reuse_after_rollback",
      "returning_inside_tx",
    ]
    for (const kind of w22Txs) {
      add(
        "tx/w22_" + kind,
        "w22_tx",
        { kind },
        await run(Effect.gen(function*() {
          const sql = yield* SqliteClient.make({ filename: ":memory:" })
          yield* sql.unsafe("CREATE TABLE log (id INTEGER PRIMARY KEY, tag TEXT)")
          if (kind === "empty_commit") {
            const res = yield* sql.withTransaction(Effect.succeed("ok"))
            return { res, rows: normVal(yield* sql.unsafe("SELECT * FROM log")) }
          }
          if (kind === "readonly_select") {
            yield* sql.unsafe("INSERT INTO log VALUES (1, 'init')")
            const rows = yield* sql.withTransaction(sql.unsafe("SELECT id, tag FROM log"))
            return normVal(rows)
          }
          if (kind === "deep_savepoints_4") {
            yield* sql.withTransaction(Effect.gen(function*() {
              yield* sql.unsafe("INSERT INTO log VALUES (1, 'l1')")
              yield* sql.withTransaction(Effect.gen(function*() {
                yield* sql.unsafe("INSERT INTO log VALUES (2, 'l2')")
                const ex3 = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
                  yield* sql.unsafe("INSERT INTO log VALUES (3, 'l3')")
                  yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (4, 'l4')"))
                  return yield* Effect.fail("rollback_l3")
                })))
                if (Exit.isSuccess(ex3)) throw new Error("expected fail")
                yield* sql.unsafe("INSERT INTO log VALUES (5, 'after_l3')")
              }))
            }))
            return normVal(yield* sql.unsafe("SELECT id, tag FROM log ORDER BY id"))
          }
          if (kind === "savepoint_sequential") {
            yield* sql.withTransaction(Effect.gen(function*() {
              yield* sql.unsafe("INSERT INTO log VALUES (1, 'outer')")
              yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
                yield* sql.unsafe("INSERT INTO log VALUES (2, 'bad')")
                return yield* Effect.fail("nope")
              })))
              yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (3, 'good')"))
            }))
            return normVal(yield* sql.unsafe("SELECT id, tag FROM log ORDER BY id"))
          }
          if (kind === "outer_rollback_undoes_committed_inner") {
            const ex = yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
              yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (1, 'inner_ok')"))
              return yield* Effect.fail("outer_fail")
            })))
            return { ok: Exit.isSuccess(ex), rows: normVal(yield* sql.unsafe("SELECT id, tag FROM log")) }
          }
          if (kind === "foreign_key_deferred") {
            yield* sql.unsafe("PRAGMA foreign_keys = ON")
            yield* sql.unsafe("CREATE TABLE p (id INTEGER PRIMARY KEY)")
            yield* sql.unsafe("CREATE TABLE c (pid INTEGER REFERENCES p(id) DEFERRABLE INITIALLY DEFERRED)")
            const exBad = yield* Effect.exit(sql.withTransaction(sql.unsafe("INSERT INTO c VALUES (99)")))
            yield* sql.withTransaction(Effect.gen(function*() {
              yield* sql.unsafe("INSERT INTO c VALUES (1)")
              yield* sql.unsafe("INSERT INTO p VALUES (1)")
            }))
            return { bad: normErr(Exit, Cause, exBad), cRows: normVal(yield* sql.unsafe("SELECT pid FROM c")) }
          }
          if (kind === "reuse_after_rollback") {
            yield* Effect.exit(sql.withTransaction(Effect.gen(function*() {
              yield* sql.unsafe("INSERT INTO log VALUES (1, 'rolled')")
              return yield* Effect.fail("boom")
            })))
            yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (2, 'committed')"))
            return normVal(yield* sql.unsafe("SELECT id, tag FROM log ORDER BY id"))
          }
          const ret = yield* sql.withTransaction(sql.unsafe("INSERT INTO log VALUES (10, 'ret') RETURNING id, tag"))
          return { ret: normVal(ret), rows: normVal(yield* sql.unsafe("SELECT id, tag FROM log")) }
        })),
      )
    }


    // === Wave 26: more live SQLite query/params and error-classification cases ===
    const w26Queries = [
      { id: "w26_insert_returning_multi", setup: ["CREATE TABLE ir (id INTEGER PRIMARY KEY, v TEXT)"], query: "INSERT INTO ir (v) VALUES (?), (?), (?) RETURNING id, v", params: ["a", "b", "c"], mode: "rows" },
      { id: "w26_update_returning_param", setup: ["CREATE TABLE ur (id INTEGER PRIMARY KEY, n INTEGER)", "INSERT INTO ur VALUES (1, 1),(2, 2),(3, 3)"], query: "UPDATE ur SET n = n * ? WHERE id <> ? RETURNING id, n", params: [10, 2], mode: "rows" },
      { id: "w26_returning_no_match", setup: ["CREATE TABLE rn (id INTEGER PRIMARY KEY)"], query: "DELETE FROM rn WHERE id = ? RETURNING id", params: [5], mode: "rows" },
      { id: "w26_raw_insert_changes", setup: ["CREATE TABLE rc (id INTEGER PRIMARY KEY, v TEXT)"], query: "INSERT INTO rc (v) VALUES (?), (?)", params: ["x", "y"], mode: "raw" },
      { id: "w26_raw_delete_none", setup: ["CREATE TABLE rdn (id INTEGER PRIMARY KEY)"], query: "DELETE FROM rdn WHERE id = ?", params: [1], mode: "raw" },
      { id: "w26_raw_update_all", setup: ["CREATE TABLE rua (v INTEGER)", "INSERT INTO rua VALUES (1),(2),(3),(4)"], query: "UPDATE rua SET v = v + ?", params: [1], mode: "raw" },
      { id: "w26_values_empty", setup: ["CREATE TABLE ve (a INTEGER)"], query: "SELECT a FROM ve", params: [], mode: "values" },
      { id: "w26_values_mixed_types", setup: [], query: "SELECT NULL, 1, 2.5, 'txt', x'00ff', ?", params: [{ bytes: [1, 2] }], mode: "values" },
      { id: "w26_values_duplicate_columns", setup: [], query: "SELECT 1 AS a, 2 AS a, 3 AS b", params: [], mode: "values" },
      { id: "w26_rows_duplicate_columns", setup: [], query: "SELECT 1 AS a, 2 AS a, 3 AS b", params: [], mode: "rows" },
      { id: "w26_left_join_nulls", setup: ["CREATE TABLE lj (id INTEGER)", "CREATE TABLE ljc (lid INTEGER, v TEXT)", "INSERT INTO lj VALUES (1),(2)", "INSERT INTO ljc VALUES (1, 'c')"], query: "SELECT lj.id, ljc.v FROM lj LEFT JOIN ljc ON ljc.lid = lj.id ORDER BY lj.id", params: [], mode: "rows" },
      { id: "w26_full_outer_join", setup: ["CREATE TABLE fa (id INTEGER)", "CREATE TABLE fb (id INTEGER)", "INSERT INTO fa VALUES (1),(2)", "INSERT INTO fb VALUES (2),(3)"], query: "SELECT fa.id AS a, fb.id AS b FROM fa FULL OUTER JOIN fb ON fa.id = fb.id ORDER BY COALESCE(fa.id, fb.id)", params: [], mode: "rows" },
      { id: "w26_aggregates_null", setup: ["CREATE TABLE ag (v INTEGER)", "INSERT INTO ag VALUES (NULL),(NULL)"], query: "SELECT COUNT(*) AS c, COUNT(v) AS cv, SUM(v) AS s, AVG(v) AS a, MIN(v) AS mn, MAX(v) AS mx, TOTAL(v) AS t FROM ag", params: [], mode: "rows" },
      { id: "w26_aggregates_empty_table", setup: ["CREATE TABLE ae (v INTEGER)"], query: "SELECT COUNT(*) AS c, SUM(v) AS s, GROUP_CONCAT(v) AS g FROM ae", params: [], mode: "rows" },
      { id: "w26_window_rank_lag_lead", setup: ["CREATE TABLE wr (v INTEGER)", "INSERT INTO wr VALUES (3),(1),(3),(2)"], query: "SELECT v, RANK() OVER o AS r, DENSE_RANK() OVER o AS d, LAG(v) OVER o AS lg, LEAD(v) OVER o AS ld FROM wr WINDOW o AS (ORDER BY v) ORDER BY v", params: [], mode: "rows" },
      { id: "w26_window_frame_rows", setup: ["CREATE TABLE wf (v INTEGER)", "INSERT INTO wf VALUES (1),(2),(3),(4)"], query: "SELECT v, SUM(v) OVER (ORDER BY v ROWS BETWEEN 1 PRECEDING AND 1 FOLLOWING) AS s FROM wf ORDER BY v", params: [], mode: "rows" },
      { id: "w26_cte_multi", setup: [], query: "WITH a(x) AS (SELECT 1), b(y) AS (SELECT x + 1 FROM a) SELECT a.x, b.y FROM a, b", params: [], mode: "rows" },
      { id: "w26_recursive_fib", setup: [], query: "WITH RECURSIVE fib(n, a, b) AS (SELECT 0, 0, 1 UNION ALL SELECT n + 1, b, a + b FROM fib WHERE n < 10) SELECT n, a FROM fib ORDER BY n", params: [], mode: "rows" },
      { id: "w26_json_each", setup: [], query: "SELECT key, value, type FROM json_each('[10, ' || char(34) || 'x' || char(34) || ', null, true]') ORDER BY key", params: [], mode: "rows" },
      { id: "w26_json_agg", setup: ["CREATE TABLE ja (g TEXT, v INTEGER)", "INSERT INTO ja VALUES ('a', 1),('a', 2),('b', 3)"], query: "SELECT g, json_group_array(v) AS arr, json_group_object(v, g) AS obj FROM (SELECT g, v FROM ja ORDER BY g, v) GROUP BY g ORDER BY g", params: [], mode: "rows" },
      { id: "w26_json_set_patch", setup: [], query: "SELECT json_set(json_object('a', 1), '$.b', 2) AS s, json_patch(json_object('a', 1, 'b', 2), json_object('b', null, 'c', 3)) AS p, json_remove('[1,2,3]', '$[1]') AS r, json_array_length('[1,2,3]') AS l", params: [], mode: "rows" },
      { id: "w26_date_functions", setup: [], query: "SELECT date('2024-02-29') AS d, date('2024-02-29', '+1 day') AS d2, strftime('%Y-%m', '2023-07-15 12:00:00') AS ym, julianday('2000-01-01') AS j, unixepoch('1970-01-02') AS u, time('12:34:56.789') AS t", params: [], mode: "rows" },
      { id: "w26_printf_format", setup: [], query: "SELECT printf('%05d|%s|%.2f|%x', 42, 'ab', 3.14159, 255) AS p, format('%.*f', 3, 2.5) AS f, quote('it''s') AS q, quote(x'01') AS qb, quote(NULL) AS qn", params: [], mode: "rows" },
      { id: "w26_unicode_text", setup: ["CREATE TABLE ut (s TEXT)", "INSERT INTO ut VALUES ('你好'),('🚀'),('é'),('')"], query: "SELECT s, length(s) AS l, octet_length(?) AS o FROM ut ORDER BY rowid", params: ["é🚀"], mode: "rows" },
      { id: "w26_blob_compare", setup: [], query: "SELECT x'00' < x'01' AS lt, length(zeroblob(5)) AS z, typeof(zeroblob(0)) AS tz, hex(zeroblob(2)) AS rb, length(randomblob(3)) AS rl", params: [], mode: "rows" },
      { id: "w26_cast", setup: [], query: "SELECT CAST('123abc' AS INTEGER) AS i, CAST('1.5e2' AS REAL) AS r, CAST(1.9 AS INTEGER) AS t, CAST(255 AS TEXT) AS s, CAST('abc' AS BLOB) AS b, CAST(NULL AS INTEGER) AS n", params: [], mode: "rows" },
      { id: "w26_division_modulo", setup: [], query: "SELECT 7 / 2 AS idiv, 7 / 2.0 AS fdiv, 7 % 3 AS m, -7 % 3 AS nm, 1 / 0 AS dz, 1.0 / 0 AS fdz", params: [], mode: "rows" },
      { id: "w26_bitwise", setup: [], query: "SELECT 12 & 10 AS a, 12 | 10 AS o, (12 & ~10) | (~12 & 10) AS x, ~0 AS n, 1 << 40 AS l, -16 >> 2 AS r", params: [], mode: "rows" },
      { id: "w26_null_comparisons", setup: [], query: "SELECT NULL = NULL AS eq, NULL IS NULL AS isn, NULL IS NOT NULL AS inn, NULL OR 1 AS o, NULL AND 0 AS a, 1 IN (NULL) AS i, 2 NOT IN (1, NULL) AS ni", params: [], mode: "rows" },
      { id: "w26_between_in_params", setup: ["CREATE TABLE bp (v INTEGER)", "INSERT INTO bp VALUES (1),(2),(3),(4),(5)"], query: "SELECT v FROM bp WHERE v BETWEEN ? AND ? AND v NOT IN (?, ?) ORDER BY v", params: [2, 5, 3, 9], mode: "rows" },
      { id: "w26_limit_param", setup: ["CREATE TABLE lp (v INTEGER)", "INSERT INTO lp VALUES (1),(2),(3),(4)"], query: "SELECT v FROM lp ORDER BY v DESC LIMIT ? OFFSET ?", params: [2, 1], mode: "rows" },
      { id: "w26_numbered_params", setup: [], query: "SELECT ?1 AS a, ?2 AS b, ?1 AS c", params: ["x", "y"], mode: "rows" },
      { id: "w26_named_params", setup: [], query: "SELECT :a AS a, :b AS b", params: [], mode: "rows" },
      { id: "w26_upsert_do_nothing", setup: ["CREATE TABLE un (k TEXT PRIMARY KEY, v INTEGER)", "INSERT INTO un VALUES ('a', 1)"], query: "INSERT INTO un VALUES ('a', 2),('b', 3) ON CONFLICT DO NOTHING RETURNING k, v", params: [], mode: "rows" },
      { id: "w26_insert_or_replace", setup: ["CREATE TABLE orr (k TEXT PRIMARY KEY, v INTEGER)", "INSERT INTO orr VALUES ('a', 1)"], query: "INSERT OR REPLACE INTO orr VALUES ('a', 2)", params: [], mode: "raw" },
      { id: "w26_update_from", setup: ["CREATE TABLE uf (id INTEGER PRIMARY KEY, v INTEGER)", "CREATE TABLE ufs (id INTEGER, v INTEGER)", "INSERT INTO uf VALUES (1, 0),(2, 0)", "INSERT INTO ufs VALUES (2, 20),(3, 30)"], query: "UPDATE uf SET v = ufs.v FROM ufs WHERE ufs.id = uf.id RETURNING uf.id, uf.v", params: [], mode: "rows" },
      { id: "w26_delete_limit_order", setup: ["CREATE TABLE dl (id INTEGER PRIMARY KEY, v INTEGER)", "INSERT INTO dl VALUES (1, 3),(2, 1),(3, 2)"], query: "DELETE FROM dl WHERE id IN (SELECT id FROM dl ORDER BY v LIMIT 2) RETURNING id", params: [], mode: "values" },
      { id: "w26_autoincrement_rowid", setup: ["CREATE TABLE ai (id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)", "INSERT INTO ai (v) VALUES ('a')", "DELETE FROM ai", "INSERT INTO ai (v) VALUES ('b')"], query: "SELECT id, v, rowid FROM ai", params: [], mode: "rows" },
      { id: "w26_without_rowid", setup: ["CREATE TABLE wr2 (k TEXT PRIMARY KEY, v INTEGER) WITHOUT ROWID", "INSERT INTO wr2 VALUES ('b', 2),('a', 1)"], query: "SELECT k, v FROM wr2 ORDER BY k", params: [], mode: "rows" },
      { id: "w26_strict_types", setup: ["CREATE TABLE st2 (i INTEGER, r REAL, t TEXT, b BLOB, a ANY) STRICT", "INSERT INTO st2 VALUES (1, 2, '3', x'04', NULL)"], query: "SELECT i, r, t, b, a, typeof(r) AS tr FROM st2", params: [], mode: "rows" },
      { id: "w26_view_query", setup: ["CREATE TABLE vt (a INTEGER, b INTEGER)", "INSERT INTO vt VALUES (1, 2),(3, 4)", "CREATE VIEW vv AS SELECT a + b AS s FROM vt"], query: "SELECT s FROM vv ORDER BY s", params: [], mode: "rows" },
      { id: "w26_temp_table", setup: ["CREATE TEMP TABLE tt (v INTEGER)", "INSERT INTO tt VALUES (9)"], query: "SELECT v FROM tt", params: [], mode: "rows" },
      // moonrun's wasm SQLite host denies PRAGMA / pragma_* table-valued functions (SQLITE_AUTH), so inspect the schema catalog instead.
      { id: "w26_schema_catalog", setup: ["CREATE TABLE pi (id INTEGER PRIMARY KEY, name TEXT NOT NULL DEFAULT 'x')", "CREATE INDEX pi_name ON pi(name)", "CREATE VIEW pi_v AS SELECT name FROM pi"], query: "SELECT type, name, tbl_name, sql FROM sqlite_master WHERE tbl_name = 'pi' ORDER BY type, name", params: [], mode: "rows" },
      { id: 'w26_quoted_identifiers', setup: ['CREATE TABLE ' + String.fromCharCode(34) + 'we ird' + String.fromCharCode(34) + ' (c INTEGER, [br] TEXT)', 'INSERT INTO ' + String.fromCharCode(34) + 'we ird' + String.fromCharCode(34) + " VALUES (1, 'b')"], query: 'SELECT c, br FROM ' + String.fromCharCode(34) + 'we ird' + String.fromCharCode(34), params: [], mode: 'rows' },
      { id: "w26_collation", setup: ["CREATE TABLE co (s TEXT)", "INSERT INTO co VALUES ('B'),('a'),('C'),('b')"], query: "SELECT s FROM co ORDER BY s COLLATE NOCASE, s", params: [], mode: "rows" },
      { id: "w26_nulls_order_desc", setup: ["CREATE TABLE no2 (v INTEGER)", "INSERT INTO no2 VALUES (1),(NULL),(2)"], query: "SELECT v FROM no2 ORDER BY v DESC", params: [], mode: "rows" },
      { id: "w26_distinct_order", setup: ["CREATE TABLE di (v TEXT)", "INSERT INTO di VALUES ('b'),('a'),('b'),(NULL)"], query: "SELECT DISTINCT v FROM di ORDER BY v", params: [], mode: "rows" },
      { id: "w26_group_by_expr", setup: ["CREATE TABLE ge (v INTEGER)", "INSERT INTO ge VALUES (1),(2),(3),(4),(5)"], query: "SELECT v % 2 AS odd, COUNT(*) AS c, SUM(v) AS s FROM ge GROUP BY v % 2 ORDER BY odd", params: [], mode: "rows" },
      { id: "w26_scalar_subquery_none", setup: [], query: "SELECT (SELECT 1 WHERE 0) AS s, EXISTS(SELECT 1 WHERE 0) AS e", params: [], mode: "rows" },
      { id: "w26_correlated_update", setup: ["CREATE TABLE cu (id INTEGER, n INTEGER)", "INSERT INTO cu VALUES (1, 0),(2, 0)"], query: "UPDATE cu SET n = (SELECT id * 10 FROM (SELECT 1) WHERE 1) RETURNING id, n", params: [], mode: "rows" },
      { id: "w26_int64_boundary", setup: [], query: "SELECT CAST(9223372036854775807 AS TEXT) AS mx, CAST(-9223372036854775808 AS TEXT) AS mn, CAST(9223372036854775807 - 1 AS TEXT) AS m1, typeof(9223372036854775807) AS t", params: [], mode: "rows" },
      { id: "w26_real_precision", setup: [], query: "SELECT 0.1 + 0.2 AS s, 1.0 / 3 AS t, 1e308 AS big, -0.0 AS nz", params: [], mode: "rows" },
      { id: "w26_bool_storage", setup: ["CREATE TABLE bs (v)", "INSERT INTO bs VALUES (TRUE),(FALSE)"], query: "SELECT v, typeof(v) AS t FROM bs ORDER BY v", params: [], mode: "rows" },
      { id: "w26_param_null", setup: [], query: "SELECT ? AS a, ? IS NULL AS b, COALESCE(?, 'd') AS c", params: [null, null, null], mode: "rows" },
      { id: "w26_param_blob_in_where", setup: ["CREATE TABLE pb (b BLOB)", "INSERT INTO pb VALUES (x'0102'),(x'03')"], query: "SELECT hex(b) AS h FROM pb WHERE b = ?", params: [{ bytes: [1, 2] }], mode: "rows" },
      { id: "w26_like_escape_unicode", setup: ["CREATE TABLE lu (s TEXT)", "INSERT INTO lu VALUES ('你好a'),('你x好'),('abc')"], query: "SELECT s FROM lu WHERE s LIKE '你%' ORDER BY s", params: [], mode: "rows" },
      { id: "w26_changes_total", setup: ["CREATE TABLE ct (v INTEGER)", "INSERT INTO ct VALUES (1),(2)"], query: "SELECT changes() AS c, total_changes() AS t", params: [], mode: "rows" },
      { id: "w26_multi_statement_error_free", setup: [], query: "SELECT 'a;b' AS s, ';' AS semi", params: [], mode: "rows" },
      { id: "w26_empty_result_values", setup: [], query: "SELECT 1 WHERE 0", params: [], mode: "rows" },
      { id: "w26_select_star_join_dup", setup: ["CREATE TABLE sa (id INTEGER, x TEXT)", "CREATE TABLE sb (id INTEGER, y TEXT)", "INSERT INTO sa VALUES (1, 'a')", "INSERT INTO sb VALUES (1, 'b')"], query: "SELECT * FROM sa JOIN sb ON sa.id = sb.id", params: [], mode: "rows" },
    ]
    for (const q of w26Queries) {
      add(
        "query/" + q.id,
        "w22_query",
        q,
        await run(Effect.gen(function*() {
          const sql = yield* SqliteClient.make({ filename: ":memory:" })
          for (const st of q.setup) yield* sql.unsafe(st)
          const stmt = sql.unsafe(q.query, q.params.map(decodeParam))
          if (q.mode === "values") return normVal(yield* stmt.values)
          if (q.mode === "raw") {
            const r = yield* stmt.raw
            return { changes: Number(r.changes ?? 0) }
          }
          return normVal(yield* stmt)
        })),
      )
    }

    const w26Errors = [
      { id: "w26_pk_duplicate", setup: ["CREATE TABLE pk2 (id INTEGER PRIMARY KEY)", "INSERT INTO pk2 VALUES (1)"], query: "INSERT INTO pk2 VALUES (1)" },
      { id: "w26_not_null_insert", setup: ["CREATE TABLE nn2 (v TEXT NOT NULL)"], query: "INSERT INTO nn2 VALUES (NULL)" },
      { id: "w26_check_insert", setup: ["CREATE TABLE ck2 (n INT CHECK(n < 10))"], query: "INSERT INTO ck2 VALUES (11)" },
      { id: "w26_fk_insert", setup: ["PRAGMA foreign_keys = ON", "CREATE TABLE fp (id INT PRIMARY KEY)", "CREATE TABLE fc (pid INT REFERENCES fp(id))"], query: "INSERT INTO fc VALUES (42)" },
      { id: "w26_fk_off_insert_ok", setup: ["CREATE TABLE fp2 (id INT PRIMARY KEY)", "CREATE TABLE fc2 (pid INT REFERENCES fp2(id))"], query: "SELECT 1" },
      { id: "w26_syntax_error", setup: [], query: "SELEC 1" },
      { id: "w26_missing_table", setup: [], query: "SELECT * FROM does_not_exist" },
      { id: "w26_duplicate_column_create", setup: [], query: "CREATE TABLE dc (a INT, a INT)" },
      { id: "w26_table_exists", setup: ["CREATE TABLE te (a INT)"], query: "CREATE TABLE te (a INT)" },
      { id: "w26_drop_missing_table", setup: [], query: "DROP TABLE nope" },
      { id: "w26_too_many_values", setup: ["CREATE TABLE tm (a INT)"], query: "INSERT INTO tm VALUES (1, 2)" },
      { id: "w26_readonly_view_insert", setup: ["CREATE TABLE rv (a INT)", "CREATE VIEW rvv AS SELECT a FROM rv"], query: "INSERT INTO rvv VALUES (1)" },
      { id: "w26_raise_fail_trigger", setup: ["CREATE TABLE rf (v INT)", "CREATE TRIGGER rf_t BEFORE INSERT ON rf BEGIN SELECT RAISE(FAIL, 'fail msg'); END"], query: "INSERT INTO rf VALUES (1)" },
      { id: "w26_raise_rollback_trigger", setup: ["CREATE TABLE rr (v INT)", "CREATE TRIGGER rr_t BEFORE INSERT ON rr BEGIN SELECT RAISE(ROLLBACK, 'rb'); END"], query: "INSERT INTO rr VALUES (1)" },
      { id: "w26_unique_expression_index", setup: ["CREATE TABLE ue (a INT, b INT)", "CREATE UNIQUE INDEX ue_i ON ue(a + b)", "INSERT INTO ue VALUES (1, 2)"], query: "INSERT INTO ue VALUES (2, 1)" },
      { id: "w26_unique_partial_index", setup: ["CREATE TABLE up2 (a INT, active INT)", "CREATE UNIQUE INDEX up2_i ON up2(a) WHERE active = 1", "INSERT INTO up2 VALUES (1, 1)"], query: "INSERT INTO up2 VALUES (1, 1)" },
      { id: "w26_datatype_mismatch_rowid", setup: ["CREATE TABLE dm (id INTEGER PRIMARY KEY)"], query: "INSERT INTO dm VALUES ('abc')" },
      { id: "w26_generated_insert", setup: ["CREATE TABLE gi (a INT, b INT GENERATED ALWAYS AS (a + 1))"], query: "INSERT INTO gi VALUES (1, 2)" },
      { id: "w26_division_by_zero_strict", setup: [], query: "SELECT json_extract('bad', '$')" },
      { id: "w26_no_such_function", setup: [], query: "SELECT definitely_missing_fn()" },
      { id: "w26_misuse_aggregate", setup: [], query: "SELECT * FROM (SELECT 1) WHERE COUNT(*) > 0" },
      { id: "w26_conflict_abort", setup: ["CREATE TABLE ca (a INT UNIQUE ON CONFLICT ABORT)", "INSERT INTO ca VALUES (1)"], query: "INSERT OR ABORT INTO ca VALUES (1)" },
    ]
    for (const e of w26Errors) {
      add(
        "errors/" + e.id,
        "w22_error",
        e,
        await run(Effect.gen(function*() {
          const sql = yield* SqliteClient.make({ filename: ":memory:" })
          for (const st of e.setup) yield* sql.unsafe(st)
          const ex = yield* Effect.exit(sql.unsafe(e.query))
          return normErr(Exit, Cause, ex)
        })),
      )
    }

    return cases
  },
}
