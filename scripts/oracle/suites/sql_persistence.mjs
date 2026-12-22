// Differential oracle for Effect 4.2.0 SQL Persistence layers:
// KeyValueStore.layerSql, Persistence.layerBackingSql (single-table), and
// Persistence.layerBackingSqlMultiTable (multi-table) across all 4 SQL
// dialects (pg, mysql, mssql, sqlite). Records the exact normalized SQL and
// bound parameters emitted by Effect 4.2.0 on a recording SqlClient.

export const suite = {
  name: "sql_persistence",
  pkg: "Sql",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Duration = await load("Duration")
    const Reactivity = await load("reactivity/Reactivity")
    const Statement = await load("sql/Statement")
    const SqlClient = await load("sql/SqlClient")
    const KeyValueStore = await load("persistence/KeyValueStore")
    const Persistence = await load("persistence/Persistence")
    const TestClock = await load("testing/TestClock")

    const normalize = (sql) => sql.replace(/\s+/g, " ").trim()
    const paramJson = (p) => p instanceof Uint8Array ? Buffer.from(p).toString("base64") : p

    const pgEscape = Statement.defaultEscape('"')
    const mysqlEscape = Statement.defaultEscape(String.fromCharCode(96))
    const mssqlEscape = (s) => "[" + s.replace(/\]/g, "]]") + "]"
    const none = () => ["", []]
    const compilers = {
      pg: () => Statement.makeCompiler({ dialect: "pg", placeholder: (i) => "$" + i, onIdentifier: pgEscape, onRecordUpdate: none, onCustom: none }),
      mysql: () => Statement.makeCompiler({ dialect: "mysql", placeholder: () => "?", onIdentifier: mysqlEscape, onRecordUpdate: none, onCustom: none }),
      mssql: () => Statement.makeCompiler({ dialect: "mssql", placeholder: (i) => "@p" + i, onIdentifier: mssqlEscape, onRecordUpdate: none, onCustom: none }),
      sqlite: () => Statement.makeCompilerSqlite()
    }

    const makeRecorder = (dialect) => {
      const log = []
      const run = (sql, params) =>
        Effect.sync(() => {
          log.push({ sql: normalize(sql), params: [...params].map(paramJson) })
          return []
        })
      const conn = {
        execute: run,
        executeRaw: run,
        executeUnprepared: run,
        executeValues: run,
        executeValuesUnprepared: run,
        executeStream: () => { throw new Error("oracle: no streams") }
      }
      return {
        log,
        makeClient: SqlClient.make({ acquirer: Effect.succeed(conn), compiler: compilers[dialect](), driver: "oracle", spanAttributes: [] })
      }
    }

    const longKey = "k_" + "x".repeat(120)
    const specialKey = "a'b\"c;d--e\nf"

    const cases = []
    for (const dialect of ["pg", "mysql", "mssql", "sqlite"]) {
      // 1. KeyValueStore.layerSql
      {
        const rec = makeRecorder(dialect)
        const program = Effect.scoped(Effect.gen(function*() {
          const client = yield* rec.makeClient
          const ctx = yield* Layer.build(
            KeyValueStore.layerSql({ table: "kv_oracle" }).pipe(
              Layer.provide(Layer.succeed(SqlClient.SqlClient, client))
            )
          )
          const ddl = rec.log.splice(0)
          const kv = ctx.mapUnsafe.get(KeyValueStore.KeyValueStore.key)

          const runOp = (eff) => Effect.gen(function*() {
            rec.log.length = 0
            yield* eff
            return rec.log.slice()
          })

          // Default table DDL
          const ddl_default_table = yield* runOp(
            Layer.build(
              KeyValueStore.layerSql().pipe(
                Layer.provide(Layer.succeed(SqlClient.SqlClient, client))
              )
            )
          )

          return {
            ddl,
            set_str: yield* runOp(kv.set("k1", "hello")),
            set_bytes: yield* runOp(kv.set("k2", new Uint8Array([0, 255, 128]))),
            get: yield* runOp(kv.get("k1")),
            get_bytes: yield* runOp(kv.getUint8Array("k2")),
            remove: yield* runOp(kv.remove("k1")),
            keys: yield* runOp(kv.keys),
            clear: yield* runOp(kv.clear),
            clear_prefix: yield* runOp(kv.clearPrefix("app:")),
            clear_prefix_special: yield* runOp(kv.clearPrefix("a%b_c!d[e]")),
            set_empty_str: yield* runOp(kv.set("k_empty", "")),
            set_empty_bytes: yield* runOp(kv.set("k_empty_b", new Uint8Array([]))),
            has: yield* runOp(kv.has("k1")),
            clear_prefix_unicode: yield* runOp(kv.clearPrefix("前缀:")),
            clear_prefix_backslash: yield* runOp(kv.clearPrefix("dir\\sub_100%")),
            // Wave 27 additions
            size: yield* runOp(kv.size),
            is_empty: yield* runOp(kv.isEmpty),
            ddl_default_table,
            clear_prefix_empty: yield* runOp(kv.clearPrefix("")),
            clear_prefix_all_meta: yield* runOp(kv.clearPrefix("!%_[]")),
            clear_prefix_quotes: yield* runOp(kv.clearPrefix("o'brien\"x")),
            set_unicode_str: yield* runOp(kv.set("k_uni", "你好🚀世界")),
            set_binary_edges: yield* runOp(kv.set("k_bin", new Uint8Array([0, 1, 127, 128, 254, 255]))),
            set_special_key: yield* runOp(kv.set(specialKey, "val")),
            get_special_key: yield* runOp(kv.get(specialKey)),
            get_bytes_special_key: yield* runOp(kv.getUint8Array(specialKey)),
            remove_special_key: yield* runOp(kv.remove(specialKey)),
            has_special_key: yield* runOp(kv.has(specialKey)),
            set_long_key: yield* runOp(kv.set(longKey, "long_val")),
            modify_missing: yield* runOp(kv.modify("missing", (v) => v + "!"))
          }
        })).pipe(Effect.provide(Reactivity.layer))

        const out = await Effect.runPromise(program)
        for (const [opName, stmts] of Object.entries(out)) {
          cases.push({
            id: dialect + "/kv/" + opName,
            op: "kv",
            in: { dialect, table: "kv_oracle", op: opName },
            out: stmts
          })
        }
      }

      // 2. Persistence.layerBackingSql (single-table)
      {
        const rec = makeRecorder(dialect)
        const program = Effect.scoped(Effect.gen(function*() {
          yield* TestClock.setTime(10000)
          const client = yield* rec.makeClient
          const ctx = yield* Layer.build(
            Persistence.layerBackingSql.pipe(
              Layer.provide(Layer.succeed(SqlClient.SqlClient, client))
            )
          )
          const init = rec.log.splice(0)
          const backing = ctx.mapUnsafe.get(Persistence.BackingPersistence.key)
          const store = yield* backing.make("users")

          const runOp = (eff) => Effect.gen(function*() {
            rec.log.length = 0
            yield* eff
            return rec.log.slice()
          })

          const failExit = { _tag: "Failure", cause: [{ _tag: "Fail", error: "not_found" }] }

          const base = {
            init,
            get: yield* runOp(store.get("u1")),
            get_many: yield* runOp(store.getMany(["u1", "u2"])),
            set_ttl: yield* runOp(store.set("u1", { _tag: "Success", value: "alice" }, Duration.millis(5000))),
            set_inf: yield* runOp(store.set("u2", { _tag: "Success", value: "bob" }, undefined)),
            set_many: yield* runOp(store.setMany([
              ["u1", { _tag: "Success", value: "alice" }, Duration.millis(5000)],
              ["u2", { _tag: "Success", value: "bob" }, undefined]
            ])),
            remove: yield* runOp(store.remove("u1")),
            clear: yield* runOp(store.clear),
            get_many_single: yield* runOp(store.getMany(["u1"])),
            set_many_single: yield* runOp(store.setMany([["u1", { _tag: "Success", value: "solo" }, Duration.millis(1000)]])),
            set_many_all_inf: yield* runOp(store.setMany([["u1", { _tag: "Success", value: "a" }, undefined], ["u2", { _tag: "Success", value: "b" }, undefined]])),
            set_1ms_ttl: yield* runOp(store.set("u3", { _tag: "Success", value: "carol" }, Duration.millis(1))),
            get_many_three: yield* runOp(store.getMany(["u1", "u2", "u3"])),
            // Wave 27 additions
            set_10s_ttl: yield* runOp(store.set("u_10s", { _tag: "Success", value: "z" }, Duration.seconds(10))),
            set_large_ttl: yield* runOp(store.set("u_day", { _tag: "Success", value: "d" }, Duration.days(30))),
            set_failure_exit: yield* runOp(store.set("u_err", failExit, Duration.millis(5000))),
            set_unicode_val: yield* runOp(store.set("u_uni", { _tag: "Success", value: "你好\"\\world\n" }, Duration.millis(2000))),
            set_special_key: yield* runOp(store.set("u'1\"2;3", { _tag: "Success", value: "sp" }, Duration.millis(1000))),
            get_special_key: yield* runOp(store.get("u'1\"2;3")),
            remove_special_key: yield* runOp(store.remove("u'1\"2;3")),
            get_many_duplicates: yield* runOp(store.getMany(["u1", "u1", "u2"])),
            get_many_four: yield* runOp(store.getMany(["u1", "u2", "u3", "u4"])),
            set_many_three_mixed: yield* runOp(store.setMany([
              ["u1", { _tag: "Success", value: "one" }, Duration.millis(1000)],
              ["u2", failExit, undefined],
              ["u3", { _tag: "Success", value: "three" }, Duration.millis(500)]
            ])),
            set_many_four_all_ttl: yield* runOp(store.setMany([
              ["u1", { _tag: "Success", value: "1" }, Duration.millis(100)],
              ["u2", { _tag: "Success", value: "2" }, Duration.millis(200)],
              ["u3", { _tag: "Success", value: "3" }, Duration.millis(300)],
              ["u4", { _tag: "Success", value: "4" }, Duration.millis(400)]
            ])),
            set_many_special_keys: yield* runOp(store.setMany([
              ["k'a", { _tag: "Success", value: "va" }, Duration.millis(500)],
              ["键:b", { _tag: "Success", value: "vb" }, undefined]
            ]))
          }

          // Advance clock by +7500ms (now = 17500)
          yield* TestClock.setTime(17500)
          base.get_after_clock = yield* runOp(store.get("u1"))
          base.set_after_clock = yield* runOp(store.set("u1", { _tag: "Success", value: "later" }, Duration.millis(5000)))
          base.get_many_after_clock = yield* runOp(store.getMany(["u1", "u2"]))

          return base
        })).pipe(Effect.provide(Reactivity.layer), Effect.provide(TestClock.layer()))

        const out = await Effect.runPromise(program)
        for (const [opName, stmts] of Object.entries(out)) {
          cases.push({
            id: dialect + "/rp_single/" + opName,
            op: "rp_single",
            in: { dialect, store_id: "users", now_ms: 10000, op: opName },
            out: stmts
          })
        }
      }

      // 3. Persistence.layerBackingSqlMultiTable (multi-table)
      {
        const rec = makeRecorder(dialect)
        const program = Effect.scoped(Effect.gen(function*() {
          yield* TestClock.setTime(20000)
          const client = yield* rec.makeClient
          const ctx = yield* Layer.build(
            Persistence.layerBackingSqlMultiTable.pipe(
              Layer.provide(Layer.succeed(SqlClient.SqlClient, client))
            )
          )
          const backing = ctx.mapUnsafe.get(Persistence.BackingPersistence.key)
          rec.log.length = 0
          const store = yield* backing.make("orders")
          const init = rec.log.splice(0)

          const runOp = (eff) => Effect.gen(function*() {
            rec.log.length = 0
            yield* eff
            return rec.log.slice()
          })

          const failExit = { _tag: "Failure", cause: [{ _tag: "Fail", error: "declined" }] }

          const init_alt_store = yield* runOp(backing.make("billing_v2"))

          const base = {
            init,
            get: yield* runOp(store.get("o1")),
            get_many: yield* runOp(store.getMany(["o1", "o2"])),
            set_ttl: yield* runOp(store.set("o1", { _tag: "Success", value: "ok" }, Duration.millis(3000))),
            set_inf: yield* runOp(store.set("o2", { _tag: "Success", value: "done" }, undefined)),
            set_many: yield* runOp(store.setMany([
              ["o1", { _tag: "Success", value: "ok" }, Duration.millis(3000)],
              ["o2", { _tag: "Success", value: "done" }, undefined]
            ])),
            remove: yield* runOp(store.remove("o1")),
            clear: yield* runOp(store.clear),
            get_many_single: yield* runOp(store.getMany(["o1"])),
            set_many_single: yield* runOp(store.setMany([["o1", { _tag: "Success", value: "solo" }, Duration.millis(1000)]])),
            set_many_all_inf: yield* runOp(store.setMany([["o1", { _tag: "Success", value: "a" }, undefined], ["o2", { _tag: "Success", value: "b" }, undefined]])),
            set_1ms_ttl: yield* runOp(store.set("o3", { _tag: "Success", value: "one" }, Duration.millis(1))),
            get_many_three: yield* runOp(store.getMany(["o1", "o2", "o3"])),
            // Wave 27 additions
            init_alt_store,
            set_10s_ttl: yield* runOp(store.set("o_10s", { _tag: "Success", value: "z" }, Duration.seconds(10))),
            set_large_ttl: yield* runOp(store.set("o_day", { _tag: "Success", value: "d" }, Duration.days(30))),
            set_failure_exit: yield* runOp(store.set("o_err", failExit, Duration.millis(3000))),
            set_unicode_val: yield* runOp(store.set("o_uni", { _tag: "Success", value: "你好\"\\world\n" }, Duration.millis(2000))),
            set_special_key: yield* runOp(store.set("o'1\"2;3", { _tag: "Success", value: "sp" }, Duration.millis(1000))),
            get_special_key: yield* runOp(store.get("o'1\"2;3")),
            remove_special_key: yield* runOp(store.remove("o'1\"2;3")),
            get_many_duplicates: yield* runOp(store.getMany(["o1", "o1", "o2"])),
            get_many_four: yield* runOp(store.getMany(["o1", "o2", "o3", "o4"])),
            set_many_three_mixed: yield* runOp(store.setMany([
              ["o1", { _tag: "Success", value: "one" }, Duration.millis(1000)],
              ["o2", failExit, undefined],
              ["o3", { _tag: "Success", value: "three" }, Duration.millis(500)]
            ])),
            set_many_four_all_ttl: yield* runOp(store.setMany([
              ["o1", { _tag: "Success", value: "1" }, Duration.millis(100)],
              ["o2", { _tag: "Success", value: "2" }, Duration.millis(200)],
              ["o3", { _tag: "Success", value: "3" }, Duration.millis(300)],
              ["o4", { _tag: "Success", value: "4" }, Duration.millis(400)]
            ])),
            set_many_special_keys: yield* runOp(store.setMany([
              ["k'a", { _tag: "Success", value: "va" }, Duration.millis(500)],
              ["键:b", { _tag: "Success", value: "vb" }, undefined]
            ]))
          }

          // Advance clock by +7500ms (now = 27500)
          yield* TestClock.setTime(27500)
          base.get_after_clock = yield* runOp(store.get("o1"))
          base.set_after_clock = yield* runOp(store.set("o1", { _tag: "Success", value: "later" }, Duration.millis(3000)))
          base.get_many_after_clock = yield* runOp(store.getMany(["o1", "o2"]))

          return base
        })).pipe(Effect.provide(Reactivity.layer), Effect.provide(TestClock.layer()))

        const out = await Effect.runPromise(program)
        for (const [opName, stmts] of Object.entries(out)) {
          cases.push({
            id: dialect + "/rp_multi/" + opName,
            op: "rp_multi",
            in: { dialect, store_id: "orders", now_ms: 20000, op: opName },
            out: stmts
          })
        }
      }
    }
    return cases
  }
}

