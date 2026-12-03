// PersistedQueue SQL migrations: the statements (whitespace-normalized SQL
// and parameters) that each migration of PersistedQueue.migrationsSql runs, per
// dialect and table name. Effect runs them against a recording connection with
// a compiler per dialect (pg: "x" and $n, mysql: `x` and ?, mssql: [x] and
// @pN, sqlite: makeCompilerSqlite); Sql/oracle_persisted_queue_sql_test.mbt
// runs PersistedQueueSql::migrations_sql the same way on a RecordingDriver.

const normalize = (sql) => sql.replace(/\s+/g, " ").trim()

export const suite = {
  name: "persisted_queue_sql",
  pkg: "Sql",
  async cases({ load }) {
    const Effect = await load("Effect")
    const SqlClient = await load("sql/SqlClient")
    const Statement = await load("sql/Statement")
    const Reactivity = await load("reactivity/Reactivity")
    const PQ = await load("persistence/PersistedQueue")
    const none = () => ["", []]
    const mssqlEscape = (s) => "[" + s.replace(/\]/g, "]]").replace(/\./g, "].[") + "]"
    const compilers = {
      pg: () => Statement.makeCompiler({ dialect: "pg", placeholder: (i) => "$" + i, onIdentifier: Statement.defaultEscape('"'), onRecordUpdate: none, onCustom: none }),
      mysql: () => Statement.makeCompiler({ dialect: "mysql", placeholder: () => "?", onIdentifier: Statement.defaultEscape("`"), onRecordUpdate: none, onCustom: none }),
      mssql: () => Statement.makeCompiler({ dialect: "mssql", placeholder: (i) => "@p" + i, onIdentifier: mssqlEscape, onRecordUpdate: none, onCustom: none }),
      sqlite: () => Statement.makeCompilerSqlite()
    }
    const cases = []
    for (const dialect of ["pg", "mysql", "mssql", "sqlite"]) {
      for (const table of ["effect_queue", "jobs_q"]) {
        const log = []
        const run = (sql, params) =>
          Effect.sync(() => {
            log.push({ sql: normalize(sql), params: [...params] })
            // the pg widen_sequence migration reads the serial sequence name
            return sql.includes("pg_get_serial_sequence") ? [{ sequence: "public." + table + "_sequence_seq" }] : []
          })
        const conn = {
          execute: run,
          executeRaw: run,
          executeUnprepared: run,
          executeValues: run,
          executeValuesUnprepared: run,
          executeStream: () => {
            throw new Error("oracle: no streams")
          }
        }
        const program = Effect.gen(function*() {
          const client = yield* SqlClient.make({ acquirer: Effect.succeed(conn), compiler: compilers[dialect](), driver: "oracle", spanAttributes: [] })
          const migrations = yield* Effect.provideService(PQ.migrationsSql({ tableName: table }), SqlClient.SqlClient, client)
          const out = []
          for (const [id, name, loadMigration] of migrations) {
            log.length = 0
            const body = yield* loadMigration
            yield* Effect.provideService(body, SqlClient.SqlClient, client)
            out.push({ id, name, statements: log.slice() })
          }
          return out
        })
        const migrations = await Effect.runPromise(program.pipe(Effect.provide(Reactivity.layer)))
        cases.push({
          id: `${dialect}/${table}/ids`,
          op: "migration_ids",
          in: { dialect, table },
          out: migrations.map((m) => [m.id, m.name])
        })
        for (const m of migrations) {
          cases.push({
            id: `${dialect}/${table}/${m.id}_${m.name}`,
            op: "migration",
            in: { dialect, table, id: m.id },
            out: m.statements
          })
        }
      }
    }
    return cases
  }
}
