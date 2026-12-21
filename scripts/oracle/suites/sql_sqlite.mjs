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

    return cases
  },
}
