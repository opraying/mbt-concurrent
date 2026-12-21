// PersistedQueue SQL migrations and SQL store: the statements
// (whitespace-normalized SQL and parameters) that each migration of
// PersistedQueue.migrationsSql runs, per dialect and table name, and the
// statements that the makeStorageSql store runs for offer (plain, delayed,
// untilExecuted, re-offer of a finished id), take (claim) and each settlement
// (complete, retry, fail, interrupt), cleanup, the lock refresh and the
// expired-lock recovery, per dialect. Random claim locks are recorded as <lock>. Effect runs them against a recording connection with
// a compiler per dialect (pg: "x" and $n, mysql: `x` and ?, mssql: [x] and
// @pN, sqlite: makeCompilerSqlite); Sql/oracle_persisted_queue_sql_test.mbt
// runs PersistedQueueSql::migrations_sql and a PersistedQueueSqlStore the same
// way on a RecordingDriver.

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
    cases.push(...(await storeCases({ load, compilers })))
    return cases
  }
}

const uuid = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g
const scrub = (s) => (typeof s === "string" ? s.replace(uuid, "<lock>") : s)

// Run the SQL store of PersistedQueue.makeStorageSql against a recording
// connection. Claim queries return the row queued in `pending`; the
// untilExecuted lookup finds a finished row when `finished` is set.
async function recordStore({ load, compilers, dialect, background }) {
  const Effect = await load("Effect")
  const SqlClient = await load("sql/SqlClient")
  const Reactivity = await load("reactivity/Reactivity")
  const PQ = await load("persistence/PersistedQueue")
  const Scope = await load("Scope")
  const Exit = await load("Exit")
  const Duration = await load("Duration")
  const log = []
  const pending = []
  let finished = false
  const isClaim = (s) =>
    /^WITH cte AS/.test(s) || /^SELECT sequence, id, element, attempts FROM/.test(s) ||
    /^UPDATE \S+ SET acquired_at = \S+, acquired_by = \S+, attempts = attempts \+ 1 WHERE sequence IN \( SELECT/.test(s)
  const rowsFor = (s) => {
    if (s.includes("AS count")) return [{ count: 0 }]
    if (/^SELECT sequence FROM/.test(s)) return finished ? [{ sequence: 5 }] : []
    return pending.length > 0 && isClaim(s) ? [pending.shift()] : []
  }
  const run = (sql, params) =>
    Effect.sync(() => {
      const s = normalize(sql)
      log.push({ sql: scrub(s), params: params.map(scrub) })
      return rowsFor(s)
    })
  const conn = {
    execute: run,
    executeRaw: run,
    executeUnprepared: run,
    executeValues: (sql, params) =>
      Effect.sync(() => {
        log.push({ sql: scrub(normalize(sql)), params: params.map(scrub) })
        return [[1]]
      }),
    executeValuesUnprepared: run,
    executeStream: () => {
      throw new Error("oracle: no streams")
    }
  }
  const phases = {}
  const phase = (name) => Effect.sync(() => {
    log.length = 0
    phases[name] = log
  })
  const program = Effect.gen(function*() {
    const client = yield* SqlClient.make({ acquirer: Effect.succeed(conn), compiler: compilers[dialect](), driver: "oracle", spanAttributes: [] })
    const options = background ? { tableName: "jobs_q", lockRefreshInterval: 20 } : { tableName: "jobs_q" }
    const store = yield* Effect.provideService(PQ.makeStorageSql(options), SqlClient.SqlClient, client)
    const at = (name, effect) => Effect.andThen(Effect.sync(() => { phases[name] = []; log.length = 0 }), Effect.tap(effect, () => Effect.sync(() => { phases[name] = log.slice() })))
    const takeOptions = { name: "emails", maxAttempts: 3, retryDelay: () => Effect.succeed(Duration.millis(1500)) }
    if (background) {
      pending.push({ sequence: 7, id: "job-1", element: "1", attempts: 3 })
      const scope = yield* Scope.make()
      yield* Effect.provideService(store.take(takeOptions), Scope.Scope, scope)
      log.length = 0
      yield* Effect.sleep(Duration.millis(150))
      const seen = log.slice()
      yield* Scope.close(scope, Exit.void)
      return seen
    }
    yield* at("offer", store.offer({ name: "emails", id: "job-1", element: { n: 1 }, isCustomId: true }))
    yield* at("offer_delayed", store.offer({ name: "emails", id: "job-2", element: { n: 2 }, isCustomId: false, delay: Duration.millis(1500) }))
    yield* at("offer_until_executed", store.offer({ name: "emails", id: "job-3", element: "x", isCustomId: true, deduplicate: "untilExecuted" }))
    finished = true
    yield* at("offer_until_executed_finished", store.offer({ name: "emails", id: "job-5", element: [1, "a"], isCustomId: true, deduplicate: "untilExecuted" }))
    finished = false
    yield* at("offer_zero_delay", store.offer({ name: "emails", id: "job-zd", element: { n: 0 }, isCustomId: false, delay: Duration.zero }))
    yield* at("offer_unicode", store.offer({ name: "emails", id: "job-u", element: { msg: "你好'world\\" }, isCustomId: true }))
    yield* at("offer_delayed_until_executed", store.offer({ name: "emails", id: "job-du", element: true, isCustomId: true, delay: Duration.millis(2500), deduplicate: "untilExecuted" }))
    finished = true
    yield* at("offer_delayed_until_executed_finished", store.offer({ name: "emails", id: "job-duf", element: null, isCustomId: true, delay: Duration.millis(2500), deduplicate: "untilExecuted" }))
    finished = false
    const takeWith = (label, exit, row, opts = takeOptions) =>
      Effect.gen(function*() {
        pending.push(row)
        const scope = yield* Scope.make()
        const took = yield* at("take_" + label, Effect.provideService(store.take(opts), Scope.Scope, scope))
        phases["took_" + label] = took
        yield* at("settle_" + label, Scope.close(scope, exit))
      })
    yield* takeWith("complete", Exit.void, { sequence: 7, id: "job-1", element: JSON.stringify({ n: 1 }), attempts: 1 })
    yield* takeWith("retry", Exit.fail("boom"), { sequence: 8, id: "job-2", element: "2", attempts: 1 })
    yield* takeWith("fail", Exit.fail("boom"), { sequence: 9, id: "job-3", element: "\"x\"", attempts: 3 })
    yield* takeWith("interrupt", Exit.interrupt(), { sequence: 10, id: "job-4", element: "null", attempts: 2 })
    yield* takeWith("retry_zero_delay", Exit.fail("transient"), { sequence: 11, id: "job-5", element: "5", attempts: 1 }, { name: "emails", maxAttempts: 3, retryDelay: () => Effect.succeed(Duration.zero) })
    yield* takeWith("die", Exit.die("defect_boom"), { sequence: 12, id: "job-6", element: "6", attempts: 1 })
    yield* takeWith("max1", Exit.fail("once"), { sequence: 13, id: "job-7", element: "7", attempts: 1 }, { name: "emails_max1", maxAttempts: 1, retryDelay: () => Effect.succeed(Duration.millis(1500)) })
    yield* at("cleanup", store.cleanup({ timeToLive: Duration.millis(60000), failedTimeToLive: Duration.millis(120500) }))
    yield* at("cleanup_completed_only", store.cleanup({ timeToLive: Duration.seconds(0), failedTimeToLive: undefined }))
    yield* at("cleanup_failed_zero", store.cleanup({ timeToLive: Duration.millis(5000), failedTimeToLive: Duration.zero }))
    yield* at("cleanup_both_zero", store.cleanup({ timeToLive: Duration.zero, failedTimeToLive: Duration.zero }))
    return phases
  })
  return Effect.runPromise(Effect.scoped(program).pipe(Effect.provide(Reactivity.layer)))
}

async function storeCases({ load, compilers }) {
  const cases = []
  for (const dialect of ["pg", "mysql", "mssql", "sqlite"]) {
    const phases = await recordStore({ load, compilers, dialect, background: false })
    for (const [name, out] of Object.entries(phases)) {
      cases.push({ id: `store/${dialect}/${name}`, op: "store", in: { dialect, phase: name }, out })
    }
    const seen = await recordStore({ load, compilers, dialect, background: true })
    const refresh = seen.find((st) => /^UPDATE \S+ SET acquired_at = \S+ WHERE sequence IN/.test(st.sql))
    const expired = seen.find((st) => /SET state = 'failed'/.test(st.sql))
    if (!refresh || !expired) throw new Error("oracle persisted_queue_sql: background statements not seen for " + dialect)
    cases.push({ id: `store/${dialect}/refresh_locks`, op: "store", in: { dialect, phase: "refresh_locks" }, out: [refresh] })
    cases.push({ id: `store/${dialect}/fail_expired`, op: "store", in: { dialect, phase: "fail_expired" }, out: [expired] })
  }
  return cases
}