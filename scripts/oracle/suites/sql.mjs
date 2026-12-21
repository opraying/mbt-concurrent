// Differential oracle for Effect 4.2.0 sql/SqlSchema (findAll, findNonEmpty,
// findOne, findOneOption, void) and sql/SqlResolver (ordered, grouped,
// findById, void). Each case describes the request/result schemas, the request
// value(s), and a scripted \`execute\` (fixed rows, rows derived from the encoded
// inputs, or a SQL failure). The recorded output is the normalized exit of each
// call plus the encoded inputs each \`execute\` invocation received, so request
// encoding, batching and findById id deduplication are compared too. The
// MoonBit side replays the same spec in Sql/oracle_sql_test.mbt.

export const suite = {
  name: "sql",
  pkg: "Sql",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Option = await load("Option")
    const Schema = await load("Schema")
    const SqlSchema = await load("sql/SqlSchema")
    const SqlResolver = await load("sql/SqlResolver")
    const SqlError = await load("sql/SqlError")

    const User = Schema.Struct({ id: Schema.Int, name: Schema.String })
    const PosUser = Schema.Struct({ id: Schema.Int.check(Schema.isGreaterThan(0)), name: Schema.String })
    const Pos = Schema.Int.check(Schema.isGreaterThan(0))
    const Name = Schema.String.check(Schema.isMinLength(2))
    const schemas = { pos: Pos, user: User, posUser: PosUser, name: Name }
    const reqSchema = (n) => schemas[n ?? "pos"]
    const resSchema = (n) => schemas[n ?? "user"]

    const normError = (e) => {
      const tag = e && typeof e === "object" ? e._tag : undefined
      // Record the full default-formatted message (reportInput unset), as
      // Sql/oracle_sql_test.mbt does with issue.format(report_input=false).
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

    // Rows produced by the scripted execute.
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

    const S = async (id, spec) => out.push({ id: "schema/" + id, op: "schema", in: spec, out: await runSchema(spec) })
    const R = async (id, spec) => out.push({ id: "resolver/" + id, op: "resolver", in: spec, out: await runResolver(spec) })

    const ann = { id: 1, name: "ann" }
    const bob = { id: 2, name: "bob" }
    const bad = { id: "x", name: "bad" }

    // ---- SqlSchema
    await S("findAll-valid", { fn: "findAll", req: 1, execute: { rows: [ann, bob] } })
    await S("findAll-empty", { fn: "findAll", req: 1, execute: { rows: [] } })
    await S("findAll-decode-error", { fn: "findAll", req: 1, execute: { rows: [ann, bad] } })
    await S("findAll-encode-error", { fn: "findAll", req: -1, execute: { rows: [ann] } })
    await S("findAll-sql-error", { fn: "findAll", req: 1, execute: { fail: true } })
    await S("findNonEmpty-empty", { fn: "findNonEmpty", req: 2, execute: { rows: [] } })
    await S("findOne-valid", { fn: "findOne", req: 1, execute: { rows: [ann] } })
    await S("findOne-multiple-takes-first", { fn: "findOne", req: 1, execute: { rows: [ann, bob] } })
    await S("findOne-empty", { fn: "findOne", req: 1, execute: { rows: [] } })
    await S("findOne-decode-error", { fn: "findOne", req: 1, execute: { rows: [bad, ann] } })
    await S("findOne-encode-error", { fn: "findOne", request: "name", req: "a", execute: { rows: [ann] } })
    await S("findOneOption-valid", { fn: "findOneOption", req: 1, execute: { rows: [bob, ann] } })
    await S("findOneOption-empty", { fn: "findOneOption", req: 1, execute: { rows: [] } })
    await S("findOneOption-decode-error", { fn: "findOneOption", req: 1, execute: { rows: [{ id: 1 }] } })
    await S("findOneOption-object-encode-error", { fn: "findOneOption", request: "posUser", req: { id: -3, name: "neg" }, execute: { rows: [ann] } })
    await S("void-ok", { fn: "void", req: 3, execute: { rows: [ann] } })
    await S("void-encode-error", { fn: "void", req: -3, execute: { rows: [] } })
    await S("void-sql-error", { fn: "void", req: 3, execute: { fail: true } })

    // ---- SqlResolver
    await R("ordered-ok", { fn: "ordered", reqs: [1, 2], execute: { rowsFrom: "ordered" } })
    await R("ordered-mismatch", { fn: "ordered", reqs: [1, 2], execute: { rows: [ann] } })
    await R("ordered-mismatch-counts-encoded-only", { fn: "ordered", reqs: [1, -1, 2], execute: { rows: [ann] } })
    await R("ordered-encode-fail-keeps-count", { fn: "ordered", reqs: [1, -1, 2], execute: { rowsFrom: "ordered" } })
    await R("ordered-decode-error", { fn: "ordered", reqs: [1, 2], execute: { rows: [ann, bad] } })
    await R("ordered-sql-error", { fn: "ordered", reqs: [1, -1, 2], execute: { fail: true } })
    await R("grouped-ok-and-missing", { fn: "grouped", reqs: [1, 2, 3], execute: { rows: [ann, { id: 1, name: "ann2" }, bob] } })
    await R("grouped-encode-fail-keeps-schema-error", { fn: "grouped", reqs: [1, -1, 2], execute: { rows: [ann] } })
    await R("grouped-decode-error-keeps-schema-error", { fn: "grouped", reqs: [1, -1], execute: { rows: [bad] } })
    await R("grouped-sql-error", { fn: "grouped", reqs: [1, -1, 2], execute: { fail: true } })
    await R("findById-dedup-and-missing", { fn: "findById", reqs: [1, 2, 1, 3, 2], execute: { rowsFrom: "users", missing: 3 } })
    await R("findById-encode-fail", { fn: "findById", reqs: [1, -1, -1, 2], execute: { rowsFrom: "users" } })
    await R("findById-sql-error", { fn: "findById", reqs: [1, 1, -2], execute: { fail: true } })
    await R("void-ok", { fn: "void", reqs: [5, 6, 5], execute: { rows: [] } })
    await R("void-encode-fail-keeps-schema-error", { fn: "void", reqs: [5, -1, 6], execute: { rows: [] } })
    await R("void-sql-error", { fn: "void", reqs: [5, -1], execute: { fail: true } })

    // ---- wave 21: row-index [i] paths, multi-row failures, edge cases
    const badName = { id: 7, name: 5 }
    const missingName = { id: 8 }
    await S("findAll-row-index-0", { fn: "findAll", req: 1, execute: { rows: [bad] } })
    await S("findAll-row-index-2", { fn: "findAll", req: 1, execute: { rows: [ann, bob, badName] } })
    await S("findAll-multi-row-errors-first-only", { fn: "findAll", req: 1, execute: { rows: [bad, ann, missingName] } })
    await S("findAll-missing-key-row-index", { fn: "findAll", req: 1, execute: { rows: [ann, missingName] } })
    await S("findAll-array-name-row-index", { fn: "findAll", req: 1, execute: { rows: [ann, { id: 4, name: ["x"] }] } })
    await S("findAll-empty-object-row", { fn: "findAll", req: 1, execute: { rows: [ann, bob, {}] } })
    await S("findAll-result-pos-user-check", { fn: "findAll", req: 1, result: "posUser", execute: { rows: [ann, { id: -1, name: "neg" }] } })
    await S("findNonEmpty-row-index", { fn: "findNonEmpty", req: 2, execute: { rows: [bob, missingName] } })
    await S("findNonEmpty-multi-row-errors-first-only", { fn: "findNonEmpty", req: 2, execute: { rows: [badName, bad] } })
    await S("findNonEmpty-valid", { fn: "findNonEmpty", req: 2, execute: { rows: [bob] } })
    await S("findNonEmpty-encode-error", { fn: "findNonEmpty", req: 0, execute: { rows: [bob] } })
    await S("findOne-decode-error-missing-key", { fn: "findOne", req: 1, execute: { rows: [missingName, bad] } })
    await S("findOneOption-decode-error-type", { fn: "findOneOption", req: 1, execute: { rows: [badName] } })
    await S("findOne-encode-error-name", { fn: "findOne", request: "name", req: "a", execute: { rows: [bad] } })
    await R("ordered-decode-error-row-index", { fn: "ordered", reqs: [1, 2, 3], execute: { rows: [ann, bob, badName] } })
    await R("ordered-multi-row-errors-first-only", { fn: "ordered", reqs: [1, 2], execute: { rows: [bad, missingName] } })
    await R("grouped-decode-error-row-index", { fn: "grouped", reqs: [1, 2], execute: { rows: [ann, badName] } })
    await R("findById-decode-error-row-index", { fn: "findById", reqs: [1, 2], execute: { rows: [ann, missingName] } })
    return out
  }
}
