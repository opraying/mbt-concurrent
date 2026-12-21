// Differential oracle for Effect 4.2.0 sql/SqlSchema (findAll, findNonEmpty,
// findOne, findOneOption, void), sql/SqlResolver (ordered, grouped, findById,
// void), sql/Statement builders/compilers/helpers, and sql/SqlError reasons &
// SQLite error classification. The MoonBit side replays the same spec in
// Sql/oracle_sql_test.mbt.

export const suite = {
  name: "sql",
  pkg: "Sql",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Option = await load("Option")
    const Schema = await load("Schema")
    const SqlSchema = await load("sql/SqlSchema")
    const SqlResolver = await load("sql/SqlResolver")
    const SqlError = await load("sql/SqlError")
    const Statement = await load("sql/Statement")

    const User = Schema.Struct({ id: Schema.Int, name: Schema.String })
    const PosUser = Schema.Struct({ id: Schema.Int.check(Schema.isGreaterThan(0)), name: Schema.String })
    const Pos = Schema.Int.check(Schema.isGreaterThan(0))
    const Name = Schema.String.check(Schema.isMinLength(2))
    const schemas = { pos: Pos, user: User, posUser: PosUser, name: Name }
    const reqSchema = (n) => schemas[n ?? "pos"]
    const resSchema = (n) => schemas[n ?? "user"]

    const normError = (e) => {
      const tag = e && typeof e === "object" ? e._tag : undefined
      if (tag === "SchemaError") return { error: "SchemaError", message: e.message }
      if (tag === "NoSuchElementError") return { error: "NoSuchElement" }
      if (tag === "ResultLengthMismatch") return { error: "ResultLengthMismatch", expected: e.expected, actual: e.actual }
      if (tag === "SqlError") return { error: "SqlError", reason: e.reason?._tag, message: e.message }
      return { error: tag ?? String(e) }
    }
    const normExit = (exit, mapValue = (v) => (v === undefined ? null : v)) => {
      if (Exit.isSuccess(exit)) return { ok: mapValue(exit.value) }
      const reasons = exit.cause.reasons
      if (reasons.length === 1 && reasons[0]._tag === "Fail") return { fail: normError(reasons[0].error) }
      return { cause: reasons.map((r) => r._tag === "Fail" ? normError(r.error) : r._tag === "Die" ? { die: String(r.defect) } : { interrupt: true }) }
    }
    const optionValue = (o) => Option.isSome(o) ? { some: o.value } : null

    const sqlFailure = () => Effect.fail(new SqlError.SqlError({ reason: new SqlError.UnknownError({ cause: undefined, message: "db down" }) }))

    const rowsFor = (spec, inputs) => {
      const ex = spec.execute ?? {}
      if (ex.fail) return sqlFailure()
      if (ex.rowsFrom === "users") {
        return Effect.succeed(inputs.filter((i) => i !== ex.missing).map((i) => ({ id: i, name: "u" + i })))
      }
      if (ex.rowsFrom === "ordered") {
        return Effect.succeed(inputs.map((i, k) => ({ id: k + 100, name: typeof i === "object" && i !== null ? String(i.name) : "r" + i })))
      }
      if (ex.rowsFrom === "orderedShort") {
        return Effect.succeed(inputs.slice(1).map((i, k) => ({ id: k + 100, name: "r" + i })))
      }
      return Effect.succeed(ex.rows ?? [])
    }

    const out = []

    const runSchema = async (spec) => {
      const calls = []
      const execute = (encoded) => {
        calls.push([encoded])
        return rowsFor(spec, [encoded])
      }
      const options = { Request: reqSchema(spec.request), Result: resSchema(spec.result), execute }
      let eff
      let mapValue
      switch (spec.fn) {
        case "findAll": eff = SqlSchema.findAll(options)(spec.req); break
        case "findNonEmpty": eff = SqlSchema.findNonEmpty(options)(spec.req); break
        case "findOne": eff = SqlSchema.findOne(options)(spec.req); break
        case "findOneOption": eff = SqlSchema.findOneOption(options)(spec.req); mapValue = optionValue; break
        case "void": eff = SqlSchema.void({ Request: options.Request, execute })(spec.req); break
        default: throw new Error("unknown SqlSchema fn " + spec.fn)
      }
      const exit = await Effect.runPromise(Effect.exit(eff))
      return { result: normExit(exit, mapValue), calls }
    }

    const runResolver = async (spec) => {
      const calls = []
      const execute = (inputs) => {
        calls.push(inputs)
        return rowsFor(spec, inputs)
      }
      let resolver
      let mapValue
      const Request = reqSchema(spec.request)
      const Result = resSchema(spec.result)
      switch (spec.fn) {
        case "ordered": resolver = SqlResolver.ordered({ Request, Result, execute }); break
        case "grouped": resolver = SqlResolver.grouped({ Request, RequestGroupKey: (k) => k, Result, ResultGroupKey: (u) => u.id, execute }); break
        case "findById": resolver = SqlResolver.findById({ Id: Request, Result, ResultId: (u) => u.id, execute }); break
        case "void": resolver = SqlResolver.void({ Request, execute }); break
        default: throw new Error("unknown SqlResolver fn " + spec.fn)
      }
      const exits = await Effect.runPromise(Effect.forEach(spec.reqs, (q) => Effect.exit(SqlResolver.request(q, resolver)), { concurrency: "unbounded" }))
      return { results: exits.map((e) => normExit(e, mapValue)), calls }
    }

    const snake = (s) => s.replace(/[A-Z]/g, (c) => "_" + c.toLowerCase())
    const pgEscape = Statement.defaultEscape('"')
    const mysqlEscape = Statement.defaultEscape("`")
    const mssqlEscape = (s) => "[" + s.replace(/\]/g, "]]").replace(/\./g, "].[") + "]"

    const makeCompilerFor = (dialect, useTransform) => {
      const t = useTransform ? snake : undefined
      if (dialect === "sqlite") return Statement.makeCompilerSqlite(t)
      if (dialect === "pg") {
        return Statement.makeCompiler({
          dialect: "pg",
          placeholder: (i) => "$" + i,
          onIdentifier: t ? (v, wt) => pgEscape(wt ? v : t(v)) : pgEscape,
          onRecordUpdate: (placeholders, valueAlias, valueColumns, values, returning) => [
            "(values " + placeholders + ") AS " + valueAlias + valueColumns + (returning ? " RETURNING " + returning[0] : ""),
            returning ? values.flat().concat(returning[1]) : values.flat(),
          ],
          onCustom: () => ["", []],
        })
      }
      if (dialect === "mysql") {
        return Statement.makeCompiler({
          dialect: "mysql",
          placeholder: () => "?",
          onIdentifier: t ? (v, wt) => mysqlEscape(wt ? v : t(v)) : mysqlEscape,
          onRecordUpdate: () => ["", []],
          onCustom: () => ["", []],
        })
      }
      if (dialect === "mssql") {
        return Statement.makeCompiler({
          dialect: "mssql",
          placeholder: (i) => "@p" + i,
          onIdentifier: t ? (v, wt) => mssqlEscape(wt ? v : t(v)) : mssqlEscape,
          onRecordUpdate: (placeholders, valueAlias, valueColumns, values) => [
            "(values " + placeholders + ") AS " + valueAlias + valueColumns,
            values.flat(),
          ],
          onCustom: () => ["", []],
        })
      }
      throw new Error("unknown dialect " + dialect)
    }

    const tpl = (a) => Object.assign(a.slice(), { raw: a.slice() })
    const buildFragment = (sql, expr) => {
      switch (expr.kind) {
        case "selectBasic":
          return sql(tpl(["SELECT * FROM ", " WHERE id = ", " AND name = ", ""]), sql(expr.table), expr.id, expr.name)
        case "insert":
          return sql(tpl(["INSERT INTO ", " ", ""]), sql(expr.table), sql.insert(expr.rows))
        case "insertReturning": {
          const ins = sql.insert(expr.rows)
          return sql(tpl(["INSERT INTO ", " ", ""]), sql(expr.table), ins.returning(expr.returning))
        }
        case "update": {
          const upd = expr.omit ? sql.update(expr.row, expr.omit) : sql.update(expr.row)
          return sql(tpl(["UPDATE ", " SET ", " WHERE id = ", ""]), sql(expr.table), upd, expr.id)
        }
        case "updateValues":
          return sql(tpl(["UPDATE ", " SET name = d.name FROM ", " WHERE ", ".id = d.id"]), sql(expr.table), sql.updateValues(expr.rows, expr.alias), sql(expr.table))
        case "inList":
          return sql(tpl(["SELECT * FROM t WHERE id ", "IN ", ""]), expr.not ? sql.literal("NOT ") : sql.literal(""), sql.in(expr.values))
        case "inColumn":
          return sql(tpl(["SELECT * FROM t WHERE ", ""]), sql.in(expr.column, expr.values))
        case "and":
          return sql(tpl(["SELECT * FROM t WHERE ", ""]), sql.and(expr.conds.map((c) => sql(tpl(["", " = ", ""]), sql(c.col), c.val))))
        case "or":
          return sql(tpl(["SELECT * FROM t WHERE ", ""]), sql.or(expr.conds.map((c) => sql(tpl(["", " = ", ""]), sql(c.col), c.val))))
        case "csv": {
          const frags = expr.cols.map((c) => sql(tpl(["", ""]), sql(c)))
          const part = expr.prefix !== undefined ? sql.csv(expr.prefix, frags) : sql.csv(frags)
          return sql(tpl(["SELECT ", " FROM t"]), part)
        }
        case "literal":
          return sql(tpl(["SELECT ", ""]), sql.literal(expr.sql))
        case "unsafe":
          return sql.unsafe(expr.sql, expr.params ?? [])
        case "nested": {
          const inner = sql.and([
            sql(tpl(["", " > ", ""]), sql("userAge"), expr.minAge),
            sql.or([
              sql(tpl(["", " = ", ""]), sql("isActive"), true),
              sql(tpl(["", " = ", ""]), sql("role"), expr.role),
            ]),
          ])
          return sql(
            tpl(["SELECT ", " FROM ", " WHERE ", ""]),
            sql.csv([sql(tpl(["", ""]), sql("userId")), sql(tpl(["", ""]), sql("userName"))]),
            sql("public.userAccounts"),
            inner,
          )
        }
        case "join": {
          const j = Statement.join(expr.sep, expr.addParens ?? true, expr.fallback ?? "")
          const frags = expr.items.map((x) => sql(tpl(["", " = ", ""]), sql(x.col), x.val))
          return sql(tpl(["SELECT * FROM t WHERE ", ""]), j(frags))
        }
        default:
          throw new Error("unknown expr kind " + expr.kind)
      }
    }

    const runStatement = (spec) => {
      if (spec.op === "compile") {
        const compiler = makeCompilerFor(spec.dialect, !!spec.transform)
        const sql = Statement.make(compiler)
        const frag = buildFragment(sql, spec.expr)
        const [query, params] = compiler.compile(frag, !!spec.withoutTransform)
        return { sql: query, params }
      }
      if (spec.op === "defaultEscape") {
        return { escaped: Statement.defaultEscape(spec.char)(spec.input) }
      }
      if (spec.op === "defaultTransforms") {
        const tr = Statement.defaultTransforms(snake, spec.nested)
        if (spec.target === "object") return { out: tr.object(spec.value) }
        if (spec.target === "array") return { out: tr.array(spec.value) }
        if (spec.target === "value") return { out: tr.value(spec.value) }
      }
      if (spec.op === "span") {
        return {
          name: Statement.spanName(spec.attrs),
          target: Statement.spanTarget(spec.attrs) ?? null,
        }
      }
      if (spec.op === "primitiveKind") {
        const v = spec.kind === "bytes" ? new Uint8Array(spec.value) : spec.value
        return { kind: Statement.primitiveKind(v) }
      }
      throw new Error("unknown statement op " + spec.op)
    }

    const reasonCtors = {
      ConnectionError: SqlError.ConnectionError,
      AuthenticationError: SqlError.AuthenticationError,
      AuthorizationError: SqlError.AuthorizationError,
      SqlSyntaxError: SqlError.SqlSyntaxError,
      UniqueViolation: SqlError.UniqueViolation,
      ConstraintError: SqlError.ConstraintError,
      DeadlockError: SqlError.DeadlockError,
      SerializationError: SqlError.SerializationError,
      LockTimeoutError: SqlError.LockTimeoutError,
      StatementTimeoutError: SqlError.StatementTimeoutError,
      UnknownError: SqlError.UnknownError,
    }

    const runSqlError = (spec) => {
      if (spec.op === "reason") {
        const Ctor = reasonCtors[spec.tag]
        const props = { cause: undefined }
        if (spec.message !== undefined) props.message = spec.message
        if (spec.operation !== undefined) props.operation = spec.operation
        if (spec.tag === "UniqueViolation") props.constraint = spec.constraint ?? "unknown"
        const reason = new Ctor(props)
        const err = new SqlError.SqlError({ reason })
        const res = {
          tag: reason._tag,
          isRetryable: err.isRetryable,
          reasonRetryable: reason.isRetryable,
          message: err.message,
          reasonMessage: reason.message,
        }
        if (spec.tag === "UniqueViolation") res.constraint = reason.constraint
        return res
      }
      if (spec.op === "classifySqlite") {
        const cause = {}
        if (spec.code !== undefined) cause.code = spec.code
        if (spec.errno !== undefined) cause.errno = spec.errno
        if (spec.message !== undefined) cause.message = spec.message
        const r = SqlError.classifySqliteError(cause, spec.operation)
        const res = {
          tag: r._tag,
          isRetryable: r.isRetryable,
        }
        if (r._tag === "UniqueViolation") res.constraint = r.constraint
        return res
      }
      throw new Error("unknown sqlError op " + spec.op)
    }

    const S = async (id, spec) => out.push({ id: "schema/" + id, op: "schema", in: spec, out: await runSchema(spec) })
    const R = async (id, spec) => out.push({ id: "resolver/" + id, op: "resolver", in: spec, out: await runResolver(spec) })
    const T = (id, spec) => out.push({ id: "statement/" + id, op: "statement", in: spec, out: runStatement(spec) })
    const E = (id, spec) => out.push({ id: "sqlError/" + id, op: "sqlError", in: spec, out: runSqlError(spec) })

    const ann = { id: 1, name: "ann" }
    const bob = { id: 2, name: "bob" }
    const carol = { id: 3, name: "carol" }
    const bad = { id: "x", name: "bad" }

    // ---- SqlSchema
    await S("findAll-valid", { fn: "findAll", req: 1, execute: { rows: [ann, bob] } })
    await S("findAll-empty", { fn: "findAll", req: 1, execute: { rows: [] } })
    await S("findAll-decode-error", { fn: "findAll", req: 1, execute: { rows: [ann, bad] } })
    await S("findAll-encode-error", { fn: "findAll", req: -1, execute: { rows: [ann] } })
    await S("findAll-sql-error", { fn: "findAll", req: 1, execute: { fail: true } })
    await S("findNonEmpty-valid-one", { fn: "findNonEmpty", req: 1, execute: { rows: [ann] } })
    await S("findNonEmpty-valid-many", { fn: "findNonEmpty", req: 1, execute: { rows: [ann, bob, carol] } })
    await S("findNonEmpty-empty", { fn: "findNonEmpty", req: 2, execute: { rows: [] } })
    await S("findNonEmpty-decode-error", { fn: "findNonEmpty", req: 2, execute: { rows: [bad] } })
    await S("findNonEmpty-encode-error", { fn: "findNonEmpty", req: 0, execute: { rows: [ann] } })
    await S("findNonEmpty-sql-error", { fn: "findNonEmpty", req: 2, execute: { fail: true } })
    await S("findOne-valid", { fn: "findOne", req: 1, execute: { rows: [ann] } })
    await S("findOne-multiple-takes-first", { fn: "findOne", req: 1, execute: { rows: [ann, bob] } })
    await S("findOne-empty", { fn: "findOne", req: 1, execute: { rows: [] } })
    await S("findOne-decode-error", { fn: "findOne", req: 1, execute: { rows: [bad, ann] } })
    await S("findOne-encode-error", { fn: "findOne", request: "name", req: "a", execute: { rows: [ann] } })
    await S("findOne-sql-error", { fn: "findOne", req: 1, execute: { fail: true } })
    await S("findOne-name-valid", { fn: "findOne", request: "name", req: "ann", execute: { rows: [ann] } })
    await S("findOneOption-valid", { fn: "findOneOption", req: 1, execute: { rows: [bob, ann] } })
    await S("findOneOption-empty", { fn: "findOneOption", req: 1, execute: { rows: [] } })
    await S("findOneOption-decode-error", { fn: "findOneOption", req: 1, execute: { rows: [{ id: 1 }] } })
    await S("findOneOption-object-encode-error", { fn: "findOneOption", request: "posUser", req: { id: -3, name: "neg" }, execute: { rows: [ann] } })
    await S("findOneOption-object-valid", { fn: "findOneOption", request: "posUser", req: { id: 5, name: "ok" }, execute: { rows: [ann] } })
    await S("findOneOption-sql-error", { fn: "findOneOption", req: 1, execute: { fail: true } })
    await S("void-ok", { fn: "void", req: 3, execute: { rows: [ann] } })
    await S("void-encode-error", { fn: "void", req: 0, execute: { rows: [] } })
    await S("void-sql-error", { fn: "void", req: 3, execute: { fail: true } })
    await S("findAll-posUser-decode-error", { fn: "findAll", result: "posUser", req: 1, execute: { rows: [{ id: 0, name: "zero" }] } })
    await S("findAll-posUser-valid", { fn: "findAll", result: "posUser", req: 1, execute: { rows: [ann, bob] } })

    // ---- SqlResolver
    await R("ordered-batch", { fn: "ordered", reqs: [1, 2, 3], execute: { rowsFrom: "ordered" } })
    await R("ordered-empty-batch", { fn: "ordered", reqs: [], execute: { rowsFrom: "ordered" } })
    await R("ordered-length-mismatch", { fn: "ordered", reqs: [1, 2, 3], execute: { rowsFrom: "orderedShort" } })
    await R("ordered-length-too-many", { fn: "ordered", reqs: [1], execute: { rows: [ann, bob] } })
    await R("ordered-encode-error", { fn: "ordered", reqs: [1, -2, 3], execute: { rowsFrom: "ordered" } })
    await R("ordered-decode-error", { fn: "ordered", reqs: [1, 2], execute: { rows: [ann, bad] } })
    await R("ordered-sql-error", { fn: "ordered", reqs: [1, 2], execute: { fail: true } })
    await R("grouped-batch", { fn: "grouped", reqs: [1, 2, 3], execute: { rows: [ann, { id: 1, name: "a2" }, bob] } })
    await R("grouped-empty", { fn: "grouped", reqs: [1, 2], execute: { rows: [] } })
    await R("grouped-dup-keys", { fn: "grouped", reqs: [1, 1, 2], execute: { rows: [ann, bob] } })
    await R("grouped-encode-error", { fn: "grouped", reqs: [1, 0], execute: { rows: [ann] } })
    await R("grouped-decode-error", { fn: "grouped", reqs: [1], execute: { rows: [bad] } })
    await R("grouped-sql-error", { fn: "grouped", reqs: [1, 2], execute: { fail: true } })
    await R("findById-batch", { fn: "findById", reqs: [1, 2], execute: { rowsFrom: "users" } })
    await R("findById-dedup", { fn: "findById", reqs: [1, 2, 1], execute: { rowsFrom: "users" } })
    await R("findById-missing", { fn: "findById", reqs: [1, 2, 3], execute: { rowsFrom: "users", missing: 2 } })
    await R("findById-all-missing", { fn: "findById", reqs: [1, 2], execute: { rows: [] } })
    await R("findById-encode-error", { fn: "findById", reqs: [1, -1], execute: { rowsFrom: "users" } })
    await R("findById-decode-error", { fn: "findById", reqs: [1], execute: { rows: [bad] } })
    await R("findById-sql-error", { fn: "findById", reqs: [1, 2], execute: { fail: true } })
    await R("void-batch", { fn: "void", reqs: [1, 2, 3], execute: { rows: [] } })
    await R("void-dup", { fn: "void", reqs: [1, 1], execute: { rows: [] } })
    await R("void-encode-error", { fn: "void", reqs: [1, -5], execute: { rows: [] } })
    await R("void-sql-error", { fn: "void", reqs: [1, 2], execute: { fail: true } })

    // ---- Statement builders, compilers & quoting across pg/mysql/mssql/sqlite
    for (const dialect of ["sqlite", "pg", "mysql", "mssql"]) {
      T("basic-" + dialect, { op: "compile", dialect, expr: { kind: "selectBasic", table: "users", id: 42, name: "ann" } })
      T("dotted-id-" + dialect, { op: "compile", dialect, expr: { kind: "selectBasic", table: "public.userAccounts", id: 1, name: "x" } })
      T("transform-id-" + dialect, { op: "compile", dialect, transform: true, expr: { kind: "selectBasic", table: "public.userAccounts", id: 1, name: "x" } })
      T("without-transform-" + dialect, { op: "compile", dialect, transform: true, withoutTransform: true, expr: { kind: "selectBasic", table: "public.userAccounts", id: 1, name: "x" } })
      T("insert-one-" + dialect, { op: "compile", dialect, expr: { kind: "insert", table: "users", rows: [{ userName: "ann", age: 30, active: true }] } })
      T("insert-many-" + dialect, { op: "compile", dialect, transform: true, expr: { kind: "insert", table: "userAccounts", rows: [{ userName: "ann", age: 30 }, { userName: "bob", age: null }] } })
      T("update-omit-" + dialect, { op: "compile", dialect, transform: true, expr: { kind: "update", table: "userAccounts", row: { id: 1, userName: "ann", age: 31 }, omit: ["id"], id: 1 } })
      T("in-list-" + dialect, { op: "compile", dialect, expr: { kind: "inList", values: [1, 2, 3] } })
      T("in-column-" + dialect, { op: "compile", dialect, transform: true, expr: { kind: "inColumn", column: "userId", values: [10, 20] } })
      T("nested-" + dialect, { op: "compile", dialect, transform: true, expr: { kind: "nested", minAge: 18, role: "admin" } })
    }
    T("in-empty-sqlite", { op: "compile", dialect: "sqlite", expr: { kind: "inList", values: [] } })
    T("not-in-empty-sqlite", { op: "compile", dialect: "sqlite", expr: { kind: "inList", not: true, values: [] } })
    T("in-column-empty-pg", { op: "compile", dialect: "pg", expr: { kind: "inColumn", column: "id", values: [] } })
    T("insert-returning-pg", { op: "compile", dialect: "pg", expr: { kind: "insertReturning", table: "users", rows: [{ name: "ann" }], returning: "*" } })
    T("update-values-pg", { op: "compile", dialect: "pg", expr: { kind: "updateValues", table: "users", rows: [{ id: 1, name: "a" }, { id: 2, name: "b" }], alias: "d" } })
    T("and-empty", { op: "compile", dialect: "sqlite", expr: { kind: "and", conds: [] } })
    T("and-single", { op: "compile", dialect: "sqlite", expr: { kind: "and", conds: [{ col: "a", val: 1 }] } })
    T("and-multi", { op: "compile", dialect: "pg", expr: { kind: "and", conds: [{ col: "a", val: 1 }, { col: "b", val: "x" }, { col: "c", val: true }] } })
    T("or-empty", { op: "compile", dialect: "sqlite", expr: { kind: "or", conds: [] } })
    T("or-single", { op: "compile", dialect: "sqlite", expr: { kind: "or", conds: [{ col: "a", val: 1 }] } })
    T("or-multi", { op: "compile", dialect: "pg", expr: { kind: "or", conds: [{ col: "a", val: 1 }, { col: "b", val: 2 }] } })
    T("csv-empty", { op: "compile", dialect: "sqlite", expr: { kind: "csv", cols: [] } })
    T("csv-no-prefix", { op: "compile", dialect: "sqlite", expr: { kind: "csv", cols: ["a", "b", "c"] } })
    T("csv-with-prefix", { op: "compile", dialect: "pg", expr: { kind: "csv", prefix: "DISTINCT", cols: ["a", "b"] } })
    T("csv-empty-with-prefix", { op: "compile", dialect: "pg", expr: { kind: "csv", prefix: "DISTINCT", cols: [] } })
    T("literal-simple", { op: "compile", dialect: "sqlite", expr: { kind: "literal", sql: "NOW()" } })
    T("unsafe-no-params", { op: "compile", dialect: "sqlite", expr: { kind: "unsafe", sql: "SELECT 1" } })
    T("unsafe-with-params", { op: "compile", dialect: "pg", expr: { kind: "unsafe", sql: "SELECT $1, $2", params: [1, "two"] } })
    T("join-empty-fallback", { op: "compile", dialect: "sqlite", expr: { kind: "join", sep: " AND ", addParens: true, fallback: "1=1", items: [] } })
    T("join-no-parens", { op: "compile", dialect: "pg", expr: { kind: "join", sep: ", ", addParens: false, fallback: "", items: [{ col: "a", val: 1 }, { col: "b", val: 2 }] } })
    T("escape-dq-simple", { op: "defaultEscape", char: '"', input: "users" })
    T("escape-dq-dotted", { op: "defaultEscape", char: '"', input: 'pub."a"b.col' })
    T("escape-bt-dotted", { op: "defaultEscape", char: "`", input: "db.a`b" })
    T("transforms-object-nested", { op: "defaultTransforms", nested: true, target: "object", value: { userName: "ann", profileInfo: { firstName: "Ann", itemList: [{ createdAt: 1 }] } } })
    T("transforms-object-flat", { op: "defaultTransforms", nested: false, target: "object", value: { userName: "ann", profileInfo: { firstName: "Ann" } } })
    T("transforms-array", { op: "defaultTransforms", nested: true, target: "array", value: [{ userId: 1 }, { userId: 2 }] })
    T("span-namespace", { op: "span", attrs: [["db.namespace", "mydb"], ["server.address", "db.local"]] })
    T("span-address-port", { op: "span", attrs: [["server.address", "db.local"], ["server.port", "5432"]] })
    T("span-address-only", { op: "span", attrs: [["server.address", "db.local"]] })
    T("span-system-only", { op: "span", attrs: [["db.system.name", "postgresql"]] })
    T("span-empty", { op: "span", attrs: [] })
    T("prim-number", { op: "primitiveKind", value: 42 })
    T("prim-string", { op: "primitiveKind", value: "hi" })
    T("prim-null", { op: "primitiveKind", value: null })
    T("prim-bool", { op: "primitiveKind", value: true })
    T("prim-bytes", { op: "primitiveKind", kind: "bytes", value: [1, 2, 3] })

    // ---- SqlError reasons & classifySqliteError
    for (const tag of [
      "ConnectionError",
      "AuthenticationError",
      "AuthorizationError",
      "SqlSyntaxError",
      "UniqueViolation",
      "ConstraintError",
      "DeadlockError",
      "SerializationError",
      "LockTimeoutError",
      "StatementTimeoutError",
      "UnknownError",
    ]) {
      E("reason-default-" + tag, { op: "reason", tag })
      E("reason-msg-" + tag, { op: "reason", tag, message: "custom " + tag, operation: "execute", constraint: tag === "UniqueViolation" ? "users_email_key" : undefined })
    }
    E("reason-empty-msg", { op: "reason", tag: "ConnectionError", message: "" })
    E("sqlite-busy", { op: "classifySqlite", code: "SQLITE_BUSY" })
    E("sqlite-locked", { op: "classifySqlite", code: "SQLITE_LOCKED" })
    E("sqlite-unique", { op: "classifySqlite", code: "SQLITE_CONSTRAINT_UNIQUE", message: "UNIQUE constraint failed: users.email" })
    E("sqlite-pk", { op: "classifySqlite", code: "SQLITE_CONSTRAINT_PRIMARYKEY", message: "UNIQUE constraint failed: users.id" })
    E("sqlite-fk", { op: "classifySqlite", code: "SQLITE_CONSTRAINT_FOREIGNKEY", message: "FOREIGN KEY constraint failed" })
    E("sqlite-check", { op: "classifySqlite", code: "SQLITE_CONSTRAINT_CHECK" })
    E("sqlite-notnull", { op: "classifySqlite", code: "SQLITE_CONSTRAINT_NOTNULL" })
    E("sqlite-error-syntax", { op: "classifySqlite", code: "SQLITE_ERROR", message: 'near "FROM": syntax error' })
    E("sqlite-cantopen", { op: "classifySqlite", code: "SQLITE_CANTOPEN" })
    E("sqlite-auth", { op: "classifySqlite", code: "SQLITE_AUTH" })
    E("sqlite-perm", { op: "classifySqlite", code: "SQLITE_PERM" })
    E("sqlite-interrupt", { op: "classifySqlite", code: "SQLITE_INTERRUPT" })
    E("sqlite-ioerr", { op: "classifySqlite", code: "SQLITE_IOERR" })
    E("sqlite-msg-unique", { op: "classifySqlite", message: "UNIQUE constraint failed: orders.code" })
    E("sqlite-msg-locked", { op: "classifySqlite", message: "database is locked" })
    E("sqlite-msg-syntax", { op: "classifySqlite", message: "no such table: missing" })
    E("sqlite-unknown", { op: "classifySqlite", code: "SQLITE_OTHER", message: "something weird" })

    return out
  },
}
