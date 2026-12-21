// SchemaBinary (Effect 4.2 wire format v2): byte-exact frames in default and
// fingerprint mode for every layout our Schema model can express, plus
// decoding of Effect's bytes, cross-schema decoding (unknown fields and
// members), the streaming parser (framing, maxFrameSize, errors) and the
// connection string dictionary.
//
// Malformed decode cases run with `reportInput: true` and record SchemaError
// messages (`Expected …, got undefined` / `…, got <value>`). Encode-side
// codec failures record SchemaError messages without `reportInput` (Effect's
// encodeUnknownSync default). Parser and cross-decode failures are recorded
// with `reportInput: true`. Non-SchemaError throws (e.g. mixed-union layout
// errors) stay `{raised: true}`.
//
// Schemas are written in a small JSON DSL that both sides build: a primitive
// name ("string", "number", "int", "boolean", "null", "undefined", "bigint",
// "bytes", "json", "never", "int32", "uint32", "int64", "uint64") or
// {literal}, {literals}, {struct: [[name, spec, optional?, fieldId?]], rest?},
// {record}, {array}, {nonEmptyArray}, {tuple, optionalFrom?, rest?}, {union},
// {nullable}, {exit: [success, failure, defect]}. Values use our JSON side:
// bigints and 64-bit integers as decimal strings, bytes as base64, undefined as
// null, non-finite numbers as "NaN" / "Infinity" / "-Infinity", exits as
// Effect's encoded exit JSON.

export const suite = {
  name: "schema_binary",
  pkg: "Encoding",
  async cases() {
    const { load } = arguments[0]
    const S = await load("Schema")
    const SB = await load("encoding/SchemaBinary")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const hex = (b) => Buffer.from(b).toString("hex")
    const unhex = (h) => new Uint8Array(Buffer.from(h, "hex"))

    const prim = {
      string: S.String, number: S.Number, int: S.Int, boolean: S.Boolean, null: S.Null,
      undefined: S.Undefined, bigint: S.BigInt, bytes: S.Uint8Array, json: S.Unknown, never: S.Never,
      int32: SB.int32, uint32: SB.uint32, int64: SB.int64, uint64: SB.uint64
    }
    const build = (spec) => {
      if (typeof spec === "string") return prim[spec]
      if ("literal" in spec) return S.Literal(spec.literal)
      if ("literals" in spec) return S.Literals(spec.literals)
      if ("struct" in spec) {
        const fields = {}
        for (const [name, f, optional, id] of spec.struct) {
          let s = build(f)
          if (id !== undefined) s = s.pipe(SB.fieldId(id))
          fields[name] = optional ? S.optionalKey(s) : s
        }
        const st = S.Struct(fields)
        return spec.rest === undefined ? st : S.StructWithRest(st, [S.Record(S.String, build(spec.rest))])
      }
      if ("record" in spec) return S.Record(S.String, build(spec.record))
      if ("array" in spec) return S.Array(build(spec.array))
      if ("nonEmptyArray" in spec) return S.NonEmptyArray(build(spec.nonEmptyArray))
      if ("tuple" in spec) {
        const cut = spec.optionalFrom ?? spec.tuple.length
        const t = S.Tuple(spec.tuple.map((e, i) => (i >= cut ? S.optionalKey(build(e)) : build(e))))
        return spec.rest === undefined ? t : S.TupleWithRest(t, [build(spec.rest)])
      }
      if ("union" in spec) return S.Union(spec.union.map(build))
      if ("nullable" in spec) return S.NullOr(build(spec.nullable))
      if ("exit" in spec) return S.Exit(build(spec.exit[0]), build(spec.exit[1]), build(spec.exit[2]))
      throw new Error("bad spec " + JSON.stringify(spec))
    }

    // Our JSON side -> Effect's value.
    const fits = (spec, v) => {
      if (typeof spec === "string") {
        switch (spec) {
          case "string": if (v !== null && typeof v === "object" && Array.isArray(v.codeUnits)) return true
          // falls through
          case "bigint": case "bytes": case "int64": case "uint64": return typeof v === "string"
          case "number": return typeof v === "number" || (v !== null && typeof v === "object" && v.negativeZero === true) || v === "NaN" || v === "Infinity" || v === "-Infinity"
          case "int": case "int32": case "uint32": return typeof v === "number"
          case "boolean": return typeof v === "boolean"
          case "null": case "undefined": return v === null
          case "json": return true
          default: return false
        }
      }
      if ("literal" in spec) return v === spec.literal
      if ("literals" in spec) return spec.literals.includes(v)
      if ("struct" in spec || "record" in spec || "exit" in spec) return v !== null && typeof v === "object" && !Array.isArray(v)
      if ("array" in spec || "nonEmptyArray" in spec || "tuple" in spec) return Array.isArray(v)
      if ("union" in spec) return spec.union.some((m) => fits(m, v))
      if ("nullable" in spec) return v === null || fits(spec.nullable, v)
      return false
    }
    const toEffect = (spec, v) => {
      if (spec === undefined || spec === null) return v
      if (v !== null && typeof v === "object" && Array.isArray(v.codeUnits)) return String.fromCharCode(...v.codeUnits)
      if (v !== null && typeof v === "object" && v.negativeZero === true) return -0
      if (typeof spec === "string") {
        switch (spec) {
          case "bigint": case "int64": case "uint64": return typeof v === "string" ? BigInt(v) : v
          case "bytes": return typeof v === "string" ? new Uint8Array(Buffer.from(v, "base64")) : v
          case "undefined": return v === null ? undefined : v
          case "number":
            return v === "NaN" ? NaN : v === "Infinity" ? Infinity : v === "-Infinity" ? -Infinity : v
          default: return v
        }
      }
      if ("struct" in spec) {
        if (v === null || typeof v !== "object") return v
        const out = {}
        for (const k of Object.keys(v)) {
          const f = spec.struct.find((x) => x[0] === k)
          out[k] = f ? toEffect(f[1], v[k]) : spec.rest !== undefined ? toEffect(spec.rest, v[k]) : v[k]
        }
        return out
      }
      if ("record" in spec) {
        if (v === null || typeof v !== "object") return v
        return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, toEffect(spec.record, x)]))
      }
      if ("array" in spec) return Array.isArray(v) ? v.map((x) => toEffect(spec.array, x)) : v
      if ("nonEmptyArray" in spec) return Array.isArray(v) ? v.map((x) => toEffect(spec.nonEmptyArray, x)) : v
      if ("tuple" in spec) {
        return Array.isArray(v)
          ? v.map((x, i) => toEffect(i < spec.tuple.length ? spec.tuple[i] : spec.rest, x))
          : v
      }
      if ("union" in spec) {
        const m = spec.union.find((m) => fits(m, v))
        return m === undefined ? v : toEffect(m, v)
      }
      if ("nullable" in spec) return v === null ? null : toEffect(spec.nullable, v)
      if ("exit" in spec) {
        if (v._tag === "Success") return Exit.succeed(toEffect(spec.exit[0], v.value))
        return Exit.failCause(Cause.fromReasons(v.cause.map((r) =>
          r._tag === "Fail" ? Cause.makeFailReason(toEffect(spec.exit[1], r.error))
            : r._tag === "Die" ? Cause.makeDieReason(toEffect(spec.exit[2], r.defect))
            : Cause.makeInterruptReason(r.fiberId ?? undefined)
        )))
      }
      return v
    }
    // Effect's value -> our JSON side.
    const fromEffect = (v) => {
      if (v === undefined) return null
      if (typeof v === "bigint") return v.toString()
      if (v instanceof Uint8Array) return Buffer.from(v).toString("base64")
      if (Exit.isExit(v)) {
        if (Exit.isSuccess(v)) return { _tag: "Success", value: fromEffect(v.value) }
        return {
          _tag: "Failure",
          cause: v.cause.reasons.map((r) =>
            r._tag === "Fail" ? { _tag: "Fail", error: fromEffect(r.error) }
              : r._tag === "Die" ? { _tag: "Die", defect: fromEffect(r.defect) }
              : { _tag: "Interrupt", fiberId: r.fiberId ?? null }
          )
        }
      }
      if (Array.isArray(v)) return v.map(fromEffect)
      if (v !== null && typeof v === "object") {
        const out = {}
        for (const k of Object.keys(v)) out[k] = fromEffect(v[k])
        return out
      }
      return v
    }
    const schemaErrorOut = (e) => e && e.issue !== undefined ? { error: String(e.message) } : { raised: true }
    const attempt = (fn) => { try { return fn() } catch (e) { return schemaErrorOut(e) } }

    const out = []
    const codec = (id, spec, value, tags = []) => {
      for (const fingerprint of [false, true]) {
        const r = attempt(() => {
          const schema = build(spec)
          const bytes = SB.encodeUnknownSync(schema, { fingerprint })(toEffect(spec, value))
          const decoded = fromEffect(S.decodeUnknownSync(SB.toCodec(schema, { fingerprint }))(bytes))
          return { hex: hex(bytes), decoded }
        })
        out.push({ id: (fingerprint ? "fp/" : "default/") + id, op: "codec", tags, in: { spec, value, fingerprint }, out: r })
      }
    }
    const cross = (id, encSpec, decSpec, value, fingerprint = false) => {
      const r = attempt(() => {
        const bytes = SB.encodeUnknownSync(build(encSpec), { fingerprint })(toEffect(encSpec, value))
        return { hex: hex(bytes), decoded: fromEffect(S.decodeUnknownSync(SB.toCodec(build(decSpec), { fingerprint }), { reportInput: true })(bytes)) }
      })
      out.push({ id: "cross/" + id, op: "cross", tags: [], in: { encSpec, decSpec, value, fingerprint }, out: r })
    }
    const decode = (id, spec, h, fingerprint = false) => {
      let r
      try {
        r = fromEffect(S.decodeUnknownSync(SB.toCodec(build(spec), { fingerprint }), { reportInput: true })(unhex(h)))
      } catch (e) {
        // SchemaBinary surfaces SchemaError / SchemaIssue; keep non-schema
        // throws (Effect bugs such as exit-bad-tag) as {raised: true}.
        r = e && e.issue !== undefined
          ? { error: String(e.message) }
          : { raised: true }
      }
      out.push({ id: "decode/" + id, op: "decode", tags: [], in: { spec, hex: h, fingerprint }, out: r })
    }

    // ---- primitives -----------------------------------------------------------
    const numbers = [0, { negativeZero: true }, 1, -1, 63, 64, -64, 127, 128, 300, 2 ** 31, 2 ** 48 - 1, 2 ** 48, -(2 ** 48), 2 ** 53 - 1,
      -(2 ** 53), 2 ** 60, 1.5, -1.5, 0.1, 0.25, 3.14159, 1e-7, 1e-8, 2.5e-8, 123.456, 0.30000000000000004,
      1234567.891, 99999999.99999999, 21990232.55551, 21990232.55552, 1e21, 1.7976931348623157e308, 5e-324,
      "NaN", "Infinity", "-Infinity", 0.005, -0.005, 1.005, 2.675]
    numbers.forEach((n, i) => codec("number/" + i, "number", n))
    ;[0, 1, -1, 127, 128, 2 ** 53 - 1, -(2 ** 53 - 1), 2 ** 53, 1.5].forEach((n, i) => codec("int/" + i, "int", n))
    const strings = ["", "a", "héllo", "日本語", "😀 emoji", { codeUnits: [0xd800] }, { codeUnits: [97, 0xdc00, 98] }, { codeUnits: [0xdbff, 0xdbff, 0xdfff] }, "x".repeat(127), "y".repeat(128),
"\u0000\u007f\u0080߿ࠀ￿"]
    strings.forEach((s, i) => codec("string/" + i, "string", s))
    codec("boolean/true", "boolean", true)
    codec("boolean/false", "boolean", false)
    codec("boolean/bad", "boolean", 1)
    codec("null", "null", null)
    codec("undefined", "undefined", null)
    codec("never", "never", 1)
    ;["0", "1", "-1", "63", "64", "-65", "123456789012345678901234567890", "-9223372036854775808"].forEach((b, i) =>
      codec("bigint/" + i, "bigint", b))
    ;["", "AAEC/w==", Buffer.alloc(200, 7).toString("base64")].forEach((b, i) => codec("bytes/" + i, "bytes", b))
    ;[{ a: [1, "x", null, true] }, "str", 1.5, null, [], { "é": { k: 1e21 } }].forEach((j, i) => codec("json/" + i, "json", j))
    ;[0, -1, 2147483647, -2147483648, 2147483648].forEach((n, i) => codec("int32/" + i, "int32", n))
    ;[0, 4294967295, -1].forEach((n, i) => codec("uint32/" + i, "uint32", n))
    ;["0", "-9223372036854775808", "9223372036854775807", "9223372036854775808"].forEach((n, i) => codec("int64/" + i, "int64", n))
    ;["0", "18446744073709551615", "-1"].forEach((n, i) => codec("uint64/" + i, "uint64", n))

    // ---- literals ---------------------------------------------------------------
    codec("literal/string", { literal: "a" }, "a")
    codec("literal/string-bad", { literal: "a" }, "b")
    codec("literal/number", { literal: 1.5 }, 1.5)
    codec("literal/int", { literal: 7 }, 7)
    codec("literal/true", { literal: true }, true)
    codec("literals/strings", { literals: ["a", "b", "c"] }, "b")
    codec("literals/mixed-a", { literals: [1, 2, "x", true] }, "x")
    codec("literals/mixed-2", { literals: [1, 2, "x", true] }, 2)
    codec("literals/mixed-true", { literals: [1, 2, "x", true] }, true)
    codec("literals/numbers-sorted", { literals: [10, 9, 100, 1.5] }, 100)

    // ---- structs ----------------------------------------------------------------
    const s1 = { struct: [["a", "string"], ["b", "number", true]] }
    codec("struct/required-only", s1, { a: "x" })
    codec("struct/with-optional", s1, { a: "x", b: 1.5 })
    codec("struct/missing", s1, { b: 1 })
    codec("struct/excess-key", s1, { a: "x", z: 1 })
    codec("struct/empty", { struct: [] }, {})
    const sMixed = {
      struct: [["flag", "boolean"], ["count", "int"], ["n", "number"], ["i32", "int32"], ["u32", "uint32"],
        ["i64", "int64"], ["nul", "null"], ["lit", { literal: "k" }], ["name", "string"], ["big", "bigint"],
        ["raw", "bytes"], ["any", "json"], ["nested", { struct: [["x", "number"]] }], ["list", { array: "number" }],
        ["dec", "number"], ["f", "number"], ["off", "boolean"]]
    }
    codec("struct/mixed", sMixed, {
      flag: true, count: -5, n: 300, i32: -2, u32: 7, i64: "-3", nul: null, lit: "k", name: "nm", big: "99",
      raw: "AQID", any: { q: [1] }, nested: { x: 2 }, list: [1, 2], dec: 0.75, f: 1e300, off: false
    })
    const sOpt = { struct: Array.from({ length: 10 }, (_, i) => ["o" + i, i % 2 ? "string" : "int", true]) }
    codec("struct/ten-optional-none", sOpt, {})
    codec("struct/ten-optional-some", sOpt, { o0: 1, o3: "c", o8: 8, o9: "z" })
    codec("struct/ten-optional-all", sOpt, Object.fromEntries(Array.from({ length: 10 }, (_, i) => ["o" + i, i % 2 ? "s" + i : i])))
    const sIds = { struct: [["a", "string", false, 5], ["b", "number", false, 1000], ["c", "boolean", true, 2 ** 31 + 5]] }
    codec("struct/field-ids", sIds, { a: "x", b: 2, c: true })
    const sRest = { struct: [["a", "string"]], rest: "number" }
    codec("struct/rest-none", sRest, { a: "x" })
    codec("struct/rest-some", sRest, { a: "x", z: 1, b: 2.5, "é": 3, "ab": 1e300, "": 0 })
    codec("struct/big-string", { struct: [["s", "string"], ["t", "string"]] }, { s: "q".repeat(300), t: "r".repeat(9000) })
    // Values past 16 KiB (3-byte sizes) are compared by size, head and tail.
    const big = (id, spec, unit, count) => {
      for (const fingerprint of [false, true]) {
        const r = attempt(() => {
          const schema = build(spec)
          const s = unit.repeat(count)
          const value = typeof spec === "string" ? s : { s }
          const bytes = SB.encodeUnknownSync(schema, { fingerprint })(value)
          const h = hex(bytes)
          const back = S.decodeUnknownSync(SB.toCodec(schema, { fingerprint }))(bytes)
          return { head: h.slice(0, 64), tail: h.slice(-64), length: bytes.length, roundtrip: JSON.stringify(back) === JSON.stringify(value) }
        })
        out.push({ id: (fingerprint ? "fp/" : "default/") + "big/" + id, op: "big", tags: [], in: { spec, unit, count, fingerprint }, out: r })
      }
    }
    big("string-20000", "string", "z", 20000)
    big("string-2mb", "string", "abcdefgh", 300000)
    big("struct-field-17000", { struct: [["s", "string"]] }, "é", 17000)
    big("json-text", { struct: [["s", "json"]] }, "w", 70000)
    codec("struct/nested-optional", { struct: [["inner", { struct: [["v", "int", true]] }, true]] }, { inner: {} })

    // ---- records ------------------------------------------------------------------
    codec("record/numbers", { record: "number" }, { x: 1, y: 2.5, z: -1e300 })
    codec("record/empty", { record: "number" }, {})
    codec("record/strings-unicode-keys", { record: "string" }, { "é": "1", b: "2", "日": "3", A: "4", "😀": "5" })
    codec("record/bools", { record: "boolean" }, { t: true, f: false })
    codec("record/structs", { record: { struct: [["n", "int"]] } }, { a: { n: 1 }, b: { n: 2 } })
    codec("record/int32", { record: "int32" }, { a: 1, b: -1 })

    // ---- arrays -------------------------------------------------------------------
    codec("array/empty", { array: "number" }, [])
    codec("array/numbers-varint", { array: "number" }, [1, 2, 3, -4, 0, { negativeZero: true }])
    codec("array/numbers-decimal", { array: "number" }, [1.5, 2.25, -0.125, 3, 0.1])
    codec("array/numbers-f64", { array: "number" }, [1, 1e300, NaN === NaN ? 0 : 0.5, "NaN"])
    codec("array/numbers-big-int", { array: "number" }, [1.5, 2 ** 45])
    codec("array/numbers-varint-big", { array: "number" }, [1, 2 ** 45, -(2 ** 48 - 1)])
    codec("array/numbers-decimal-int-big", { array: "number" }, [0.5, 2 ** 41 - 1])
    codec("array/strings", { array: "string" }, ["a", "", "b".repeat(130), "a"])
    codec("array/ints", { array: "int" }, [1, -1, 300])
    codec("array/bools", { array: "boolean" }, [true, false, true])
    codec("array/int32", { array: "int32" }, [1, -1])
    codec("array/nulls", { array: "null" }, [null, null])
    codec("array/nested", { array: { array: "int" } }, [[1], [], [2, 3]])
    codec("array/json", { array: "json" }, [1, "a", { b: null }])
    const row = { struct: [["id", "int"], ["name", "string"], ["score", "number", true], ["tag", "string", true]] }
    codec("rows/basic", { array: row }, [
      { id: 1, name: "a", score: 1.5 }, { id: 2, name: "b" }, { id: 3, name: "a", score: 2 }, { id: 4, name: "b", tag: "t" },
      { id: 5, name: "a", tag: "t", score: 0 }
    ])
    codec("rows/one", { array: row }, [{ id: 1, name: "a" }])
    codec("rows/missing-required", { array: row }, [{ id: 1 }])
    codec("rows/intern-map", { array: row }, Array.from({ length: 40 }, (_, i) => ({ id: i, name: "n" + (i % 20) })))
    codec("rows/intern-disabled", { array: row }, Array.from({ length: 80 }, (_, i) => ({ id: i, name: "u" + i })))
    codec("rows/intern-late-hit", { array: row }, Array.from({ length: 80 }, (_, i) => ({ id: i, name: i === 70 ? "u3" : "u" + i })))
    const rowEl = { struct: [["tags", { array: "string" }], ["m", { record: "int" }]] }
    codec("rows/intern-elements-keys", { array: rowEl }, [
      { tags: ["x", "y"], m: { a: 1, b: 2 } }, { tags: ["y", "z", "x"], m: { b: 3, c: 4 } }, { tags: [], m: {} }
    ])
    const rowRest = { struct: [["k", "string"]], rest: "number" }
    codec("rows/with-rest", { array: rowRest }, [{ k: "a" }, { k: "b", x: 1 }, { k: "c", x: 2, y: 3 }, { k: "d", x: 9 }])
    const wide = { struct: Array.from({ length: 33 }, (_, i) => ["f" + i, "int", i > 2]) }
    codec("rows/wide", { array: wide }, [{ f0: 0, f1: 1, f2: 2 }, { f0: 0, f1: 1, f2: 2, f20: 20, f32: 32 }])
    codec("nonEmpty/rows", { nonEmptyArray: row }, [{ id: 1, name: "a" }, { id: 2, name: "a" }])
    codec("nonEmpty/numbers", { nonEmptyArray: "number" }, [1, 1.5, 1e300])
    codec("nonEmpty/empty", { nonEmptyArray: "number" }, [])
    codec("nonEmpty/strings", { nonEmptyArray: "string" }, ["a", "b"])

    // ---- tuples -------------------------------------------------------------------
    codec("tuple/pair", { tuple: ["string", "number"] }, ["a", 1.5])
    codec("tuple/inline", { tuple: ["int", "boolean", "null", "int32"] }, [5, true, null, 9])
    codec("tuple/optional-omitted", { tuple: ["string", "number"], optionalFrom: 1 }, ["a"])
    codec("tuple/optional-present", { tuple: ["string", "number"], optionalFrom: 1 }, ["a", 2])
    codec("tuple/rest", { tuple: ["string"], rest: "int" }, ["a", 1, 2, 3])
    codec("tuple/too-long", { tuple: ["string"] }, ["a", "b"])
    codec("tuple/too-short", { tuple: ["string", "int"] }, ["a"])

    // ---- unions -------------------------------------------------------------------
    const sn = { union: ["string", "number"] }
    codec("union/string-number/s", sn, "x")
    codec("union/string-number/n", sn, 1.5)
    codec("union/string-number/bad", sn, true)
    codec("nullable/string/null", { nullable: "string" }, null)
    codec("nullable/string/s", { nullable: "string" }, "s")
    codec("nullable/struct", { nullable: { struct: [["a", "int"]] } }, { a: 1 })
    const tagged = {
      union: [
        { struct: [["_tag", { literal: "A" }], ["a", "string"]] },
        { struct: [["_tag", { literal: "B" }], ["b", "number"], ["c", "boolean", true]] },
        { struct: [["_tag", { literal: "C" }]] }
      ]
    }
    codec("tagged/A", tagged, { _tag: "A", a: "x" })
    codec("tagged/B", tagged, { _tag: "B", b: 2, c: true })
    codec("tagged/C", tagged, { _tag: "C" })
    codec("tagged/unknown", tagged, { _tag: "D" })
    codec("tagged/array", { array: tagged }, [{ _tag: "A", a: "x" }, { _tag: "C" }, { _tag: "B", b: 1 }])
    const numTag = {
      union: [
        { struct: [["type", { literal: 1 }], ["v", "string"]] },
        { struct: [["type", { literal: 2 }], ["v", "int"]] }
      ]
    }
    codec("tagged-number/1", numTag, { type: 1, v: "s" })
    codec("tagged-number/2", numTag, { type: 2, v: 3 })
    const multi = {
      union: [
        { struct: [["kind", { literal: "x" }], ["ver", { literal: 1 }], ["a", "string"]] },
        { struct: [["kind", { literal: "x" }], ["ver", { literal: 2 }], ["b", "string"]] }
      ]
    }
    codec("multi-sentinel/1", multi, { kind: "x", ver: 1, a: "q" })
    codec("multi-sentinel/2", multi, { kind: "x", ver: 2, b: "q" })
    const noDisc = {
      union: [
        { struct: [["kind", { literal: "x" }], ["a", "string"]] },
        { struct: [["type", { literal: "y" }], ["b", "string"]] }
      ]
    }
    codec("no-discriminator/x", noDisc, { kind: "x", a: "1" })
    codec("no-discriminator/y", noDisc, { type: "y", b: "2" })
    const tupleVariants = { union: [{ tuple: [{ literal: "a" }, "number"] }, { tuple: [{ literal: "b" }, "string"] }] }
    codec("tuple-variants/a", tupleVariants, ["a", 1])
    codec("tuple-variants/b", tupleVariants, ["b", "s"])
    const mixedU = { union: ["json", { struct: [["a", "int"]] }, "string", { array: "int" }, "null", { literals: ["p", "q"] }] }
    codec("mixed/conflict", mixedU, "s")
    const mixed2 = { union: [{ struct: [["a", "int"]] }, { array: "int" }, "null", "boolean", { literals: [1, 2] }, "bigint"] }
    codec("mixed/struct", mixed2, { a: 1 })
    codec("mixed/array", mixed2, [1, 2])
    codec("mixed/null", mixed2, null)
    codec("mixed/bool", mixed2, false)
    codec("mixed/lit", mixed2, 2)
    codec("mixed/bigint", mixed2, "5")
    const withJson = { union: ["json", { struct: [["a", "int"]] }, "number"] }
    codec("json-last/struct", withJson, { a: 1 })
    codec("json-last/number", withJson, 3)
    codec("json-last/other", withJson, "s")
    codec("nested-union", { union: [{ union: ["string", "never"] }, { union: ["int", "null"] }] }, 4)
    codec("single-member-union", { union: ["string"] }, "x")
    codec("never-union", { union: ["never"] }, "x")
    codec("variant-with-rest", {
      union: [
        { struct: [["_tag", { literal: "R" }]], rest: "number" },
        { struct: [["_tag", { literal: "S" }], ["s", "string"]] }
      ]
    }, { _tag: "R", x: 1, y: 2 })

    // ---- exits --------------------------------------------------------------------
    const ex = { exit: ["string", { union: ["string", { struct: [["code", "int"]] }] }, "json"] }
    codec("exit/success", ex, { _tag: "Success", value: "ok" })
    codec("exit/fail", ex, { _tag: "Failure", cause: [{ _tag: "Fail", error: "boom" }] })
    codec("exit/fail-struct", ex, { _tag: "Failure", cause: [{ _tag: "Fail", error: { code: 4 } }] })
    codec("exit/die", ex, { _tag: "Failure", cause: [{ _tag: "Die", defect: { name: "Error", message: "x" } }] })
    codec("exit/interrupt", ex, { _tag: "Failure", cause: [{ _tag: "Interrupt", fiberId: null }] })
    codec("exit/interrupt-fiber", ex, { _tag: "Failure", cause: [{ _tag: "Interrupt", fiberId: 12 }] })
    codec("exit/all", ex, {
      _tag: "Failure",
      cause: [{ _tag: "Fail", error: "e" }, { _tag: "Die", defect: "d" }, { _tag: "Interrupt", fiberId: 3 }]
    })
    codec("exit/void-success", { exit: ["undefined", "never", "json"] }, { _tag: "Success", value: null })
    codec("exit/never-die", { exit: ["never", "never", "json"] }, { _tag: "Failure", cause: [{ _tag: "Die", defect: "Unknown" }] })
    codec("exit/never-fail", { exit: ["never", "never", "json"] }, { _tag: "Failure", cause: [{ _tag: "Fail", error: "x" }] })
    codec("exit/in-struct", { struct: [["e", { exit: ["int", "string", "json"] }]] }, { e: { _tag: "Success", value: 1 } })

    // ---- layouts derived from our Schema's JSON Schema documents ---------------
    // The MoonBit side builds each named schema with @Schema combinators and
    // derives its layout through BinaryLayout::from_schema.
    const named = {
      "struct-optional": S.Struct({ a: S.String, b: S.optionalKey(S.Number) }),
      "tagged-union": S.Union([S.Struct({ _tag: S.tag("A"), a: S.String }), S.Struct({ _tag: S.tag("B"), b: S.String })]),
      "nullable-int": S.NullOr(S.Int),
      "record-number": S.Record(S.String, S.Number),
      "array-struct": S.Array(S.Struct({ id: S.Int, name: S.optionalKey(S.String) })),
      "non-empty-double": S.NonEmptyArray(S.Number),
      "tuple": S.Tuple([S.String, S.Int]),
      "literals": S.Literals(["a", "b"]),
      "bigint": S.BigInt,
      "fixed": S.Struct({ i: SB.int32, u: SB.uint64, b: S.Uint8Array }),
      "field-id": S.Struct({ a: S.String.pipe(SB.fieldId(7)), b: S.Int }),
      "bytes-base64": S.Struct({ raw: S.Uint8ArrayFromBase64 }),
      "json": S.Unknown,
      "number": S.Number,
      "nested-identifier": S.Array(S.String)
    }
    const namedValues = [
      ["struct-optional", { a: "x" }], ["struct-optional", { a: "x", b: 2.5 }],
      ["tagged-union", { _tag: "A", a: "1" }], ["tagged-union", { _tag: "B", b: "2" }],
      ["nullable-int", null], ["nullable-int", 5],
      ["record-number", { k: 1, j: 0.5 }],
      ["array-struct", [{ id: 1, name: "a" }, { id: 2 }, { id: 3, name: "a" }]],
      ["non-empty-double", [1.5, 2]],
      ["tuple", ["s", 3]],
      ["literals", "b"],
      ["bigint", "-12345678901234567890"],
      ["fixed", { i: -7, u: "18446744073709551615", b: "AQID" }],
      ["field-id", { a: "x", b: 1 }],
      ["bytes-base64", { raw: "AQID" }],
      ["json", { any: [1, "two"] }],
      ["number", "NaN"], ["number", 0.1],
      ["nested-identifier", ["p", "q"]]
    ]
    const conv = (v, name) => {
      if (name === "bigint") return BigInt(v)
      if (name === "fixed") return { i: v.i, u: BigInt(v.u), b: new Uint8Array(Buffer.from(v.b, "base64")) }
      if (name === "number" && v === "NaN") return NaN
      if (name === "bytes-base64") return { raw: new Uint8Array(Buffer.from(v.raw, "base64")) }
      return v
    }
    namedValues.forEach(([name, value], i) => {
      for (const fingerprint of [false, true]) {
        const r = attempt(() => {
          const bytes = SB.encodeUnknownSync(named[name], { fingerprint })(conv(value, name))
          return { hex: hex(bytes), decoded: fromEffect(S.decodeUnknownSync(SB.toCodec(named[name], { fingerprint }))(bytes)) }
        })
        out.push({ id: (fingerprint ? "fp/" : "default/") + "schema/" + name + "/" + i, op: "schema", tags: [], in: { name, value, fingerprint }, out: r })
      }
    })

    // ---- cross-schema decoding (schema evolution) ---------------------------------
    const v2 = { struct: [["a", "string"], ["b", "number", true], ["c", "boolean"], ["d", { array: "int" }]] }
    const v1 = { struct: [["a", "string"], ["b", "number", true]] }
    cross("unknown-fields", v2, v1, { a: "x", b: 1, c: true, d: [1] })
    cross("missing-required", v1, v2, { a: "x" })
    cross("wire-kind-mismatch", { struct: [["a", "string"]] }, { struct: [["a", "int"]] }, { a: "x" })
    cross("number-to-int", { struct: [["a", "number"]] }, { struct: [["a", "int"]] }, { a: 1.5 })
    cross("int-to-number", { struct: [["a", "int"]] }, { struct: [["a", "number"]] }, { a: 7 })
    cross("unknown-member", { union: ["string", "number"] }, { union: ["number", "boolean"] }, "s")
    cross("unknown-variant", tagged, { union: [tagged.union[0], tagged.union[2]] }, { _tag: "B", b: 1 })
    cross("unknown-member-in-array", { array: { union: ["string", "number"] } }, { array: { union: ["number", "boolean"] } }, [1, "s"])
    cross("rows-unknown-field", { array: v2 }, { array: v1 }, [{ a: "x", c: true, d: [] }, { a: "y", b: 2, c: false, d: [3] }])
    cross("rest-to-closed", sRest, { struct: [["a", "string"]] }, { a: "x", q: 1 })
    cross("fp-mismatch", v2, v1, { a: "x", c: true, d: [] }, true)
    cross("fp-same", v1, v1, { a: "x" }, true)

    // ---- malformed input ----------------------------------------------------------
    const good = hex(SB.encodeUnknownSync(build(v1))({ a: "x", b: 1 }))
    decode("good", v1, good)
    decode("truncated", v1, good.slice(0, -2))
    decode("trailing", v1, good + "00")
    decode("zero-length", v1, "00")
    decode("bad-envelope", v1, "0221" + "00")
    decode("fp-envelope-in-default", v1, hex(SB.encodeUnknownSync(build(v1), { fingerprint: true })({ a: "x" })))
    decode("default-in-fp", v1, good, true)
    decode("bad-utf8", "string", "0320ff80")
    decode("bool-2", "boolean", "022002")
    decode("number-9-bytes", "number", "0a20000000000000000000")
    decode("number-bad-scale", "number", "04200a0a")
    decode("number-scale-0", "number", "04200a00")
    decode("dup-field", v1, "0c20" + good.slice(4) + good.slice(4))
    decode("array-count-bomb", { array: "int" }, "0620ffffffff0f")
    decode("json-bad", "json", "03207b7b")
    decode("exit-bad-tag", ex, "022002")
    decode("exit-unknown-reason", ex, "06200101020905")
    decode("literal-mismatch", { literal: "a" }, "032062")

    const runParser = (id, chunks, opts = {}) => {
      const { fingerprint = false, dictionary, maxFrameSize, spec } = opts
      const p = SB.parser(build(spec), { fingerprint, reportInput: true, dictionary, maxFrameSize })
      const steps = []
      for (const c of chunks) {
        try { steps.push(p.feedSync(unhex(c)).map(fromEffect)) } catch (e) { steps.push(schemaErrorOut(e)) }
      }
      try { p.endSync(); steps.push("end") } catch (e) { steps.push(schemaErrorOut(e)) }
      const prefix = dictionary ? (fingerprint ? "dict-fp/" : "dict/") : (fingerprint ? "parser-fp/" : "parser/")
      out.push({
        id: prefix + id, op: "parser", tags: [],
        in: {
          spec, fingerprint, chunks,
          ...(maxFrameSize !== undefined ? { maxFrameSize } : {}),
          ...(dictionary ? { dictionary: true } : {})
        },
        out: steps
      })
    }

    // ---- streaming parser ---------------------------------------------------------
    const pspec = { struct: [["n", "int"], ["s", "string"]] }
    const frames = [{ n: 1, s: "a" }, { n: 2, s: "b".repeat(200) }, { n: 3, s: "" }]
    for (const fingerprint of [false, true]) {
      const all = SB.encodeManyUnknownSync(build(pspec), { fingerprint })(frames)
      const allHex = hex(all)
      out.push({ id: (fingerprint ? "fp/" : "default/") + "encodeMany", op: "encodeMany", tags: [], in: { spec: pspec, values: frames, fingerprint }, out: allHex })
      out.push({ id: (fingerprint ? "fp/" : "default/") + "encodeMany-empty", op: "encodeMany", tags: [], in: { spec: pspec, values: [], fingerprint }, out: hex(SB.encodeManyUnknownSync(build(pspec), { fingerprint })([])) })
      runParser("whole", [allHex], { fingerprint, spec: pspec })
      runParser("bytewise", allHex.match(/../g), { fingerprint, spec: pspec })
      for (const cut of [1, 2, 3, 10, 13, 50]) runParser("split-" + cut, [allHex.slice(0, cut * 2), allHex.slice(cut * 2)], { fingerprint, spec: pspec })
      runParser("partial-end", [allHex.slice(0, 20)], { fingerprint, spec: pspec })
      runParser("max-frame-ok", [allHex], { fingerprint, spec: pspec, maxFrameSize: 300 })
      runParser("max-frame-exceeded", [allHex], { fingerprint, spec: pspec, maxFrameSize: 100 })
      runParser("max-frame-header-only", [allHex.slice(0, 2 * 17)], { fingerprint, spec: pspec, maxFrameSize: 100 })
      runParser("zero-frame", ["00"], { fingerprint, spec: pspec })
      runParser("good-then-zero", [allHex.slice(0, 2 * (1 + parseInt(allHex.slice(0, 2), 16))) + "00", "00"], { fingerprint, spec: pspec })
      runParser("good-then-bad", [allHex.slice(0, 2 * (1 + parseInt(allHex.slice(0, 2), 16))) + "0120"], { fingerprint, spec: pspec })
      runParser("varint-overflow", ["ffffffffffffffffffff01"], { fingerprint, spec: pspec })
      runParser("empty-chunks", ["", allHex, ""], { fingerprint, spec: pspec })
    }

    // ---- connection dictionary ----------------------------------------------------
    const dspec = { struct: [["a", "string"], ["b", { array: "string" }], ["c", { nullable: "string" }]] }
    const dvalues = [
      { a: "alpha", b: ["x", "y"], c: "alpha" }, { a: "alpha", b: ["x"], c: null }, { a: "beta", b: ["y", "alpha"], c: "beta" },
      ...Array.from({ length: 70 }, (_, i) => ({ a: "v" + (i % 5), b: ["w" + i], c: "c" + i }))
    ]
    for (const fingerprint of [false, true]) {
      const enc = SB.encoder(build(dspec), { fingerprint, dictionary: true })
      const hexes = dvalues.map((v) => hex(enc.encode(v)))
      const batch = hex(enc.encodeMany(dvalues.slice(0, 3)))
      const p = SB.parser(build(dspec), { fingerprint, dictionary: true })
      const decoded = [...hexes, batch].map((h) => p.feedSync(unhex(h)).map(fromEffect))
      out.push({ id: (fingerprint ? "fp/" : "default/") + "dictionary", op: "dictionary", tags: [], in: { spec: dspec, values: dvalues, fingerprint }, out: { hexes, batch, decoded } })
      const d0 = hexes[0]
      runParser("dict-whole", [d0], { fingerprint, spec: dspec, dictionary: true })
      runParser("dict-truncated", [d0.slice(0, 8)], { fingerprint, spec: dspec, dictionary: true })
      runParser("dict-zero-frame", ["00"], { fingerprint, spec: dspec, dictionary: true })
      runParser("dict-varint-overflow", ["ffffffffffffffffffff01"], { fingerprint, spec: dspec, dictionary: true })
      runParser("dict-good-then-zero", [d0 + "00"], { fingerprint, spec: dspec, dictionary: true })
      runParser("dict-good-then-bad", [d0 + "0120"], { fingerprint, spec: dspec, dictionary: true })
    }

    // ---- deeper SchemaBinary codec, evolution, malformed & parser edge cases ----
    codec("fixed/int32-bounds", { struct: [["a", "int32"], ["b", "int32"], ["c", "uint32"]] }, { a: -2147483648, b: 2147483647, c: 4294967295 })
    codec("fixed/int64-bounds", { struct: [["a", "int64"], ["b", "int64"], ["c", "uint64"]] }, { a: "-9223372036854775808", b: "9223372036854775807", c: "18446744073709551615" })
    codec("nested/record-of-arrays", { record: { array: "int" } }, { a: [1, -2, 300], b: [], "日本語": [0] })
    codec("nested/array-of-tuples", { array: { tuple: ["string", "int", "boolean"] } }, [["a", 1, true], ["b", -5, false], ["", 0, true]])
    codec("nested/tuple-of-structs", { tuple: [{ struct: [["k", "string"]] }, { struct: [["v", "number", true]] }] }, [{ k: "x" }, { v: 2.5 }])
    codec("nested/nullable-array", { nullable: { array: "string" } }, ["p", "q"])
    codec("nested/nullable-array-null", { nullable: { array: "string" } }, null)
    codec("nested/nullable-union", { nullable: { union: ["string", "int"] } }, 42)
    codec("struct/empty-collections", { struct: [["a", { array: "int" }], ["r", { record: "string" }], ["b", "bytes"]] }, { a: [], r: {}, b: "" })
    codec("struct/sparse-field-ids", { struct: [["x", "int", false, 1], ["y", "string", true, 500], ["z", "bytes", false, 99999]] }, { x: -7, z: "AQID" })
    codec("union/bytes-or-string", { union: ["bytes", "string"] }, "AQID")
    codec("union/exit-or-null", { nullable: { exit: ["int", "string", "json"] } }, { _tag: "Success", value: 9 })

    // More cross-schema evolution
    const v1Opt = { struct: [["a", "string"], ["b", "int", true]] }
    const v2Opt = { struct: [["a", "string"], ["b", "int", true], ["c", "string", true]] }
    cross("optional-added", v1Opt, v2Opt, { a: "hi", b: 3 })
    cross("optional-removed", v2Opt, v1Opt, { a: "hi", b: 3, c: "extra" })
    const reordA = { struct: [["a", "string", false, 10], ["b", "int", false, 20]] }
    const reordB = { struct: [["b", "int", false, 20], ["a", "string", false, 10]] }
    cross("field-id-reordered", reordA, reordB, { a: "hello", b: 42 })
    cross("record-int-to-number", { record: "int" }, { record: "number" }, { x: 1, y: -9 })
    cross("union-widened", { union: [tagged.union[0], tagged.union[2]] }, tagged, { _tag: "A", a: "ok" })

    // More malformed binary decode cases
    decode("empty-buffer", "int", "")
    decode("truncated-varint", "int", "80")
    decode("bad-utf8-key", { record: "int" }, "06200102ff8001")
    decode("bytes-length-bomb", "bytes", "0620ffffffff0f")
    decode("record-count-bomb", { record: "int" }, "0620ffffffff0f")
    decode("trailing-on-int", "int", hex(SB.encodeUnknownSync(build("int"))(1)) + "00")
    decode("bad-tuple-len", { tuple: ["string", "int"] }, "03200161")
    decode("bad-union-tag", { union: ["string", "int"] }, "03200900")
    decode("bad-int32-short", "int32", "03200102")
    decode("bad-int64-short", "int64", "052001020304")

    // More parser edge cases (empty chunks, maxFrameSize exact vs +1, truncated on end)
    {
      const frame = hex(SB.encodeUnknownSync(build(pspec))({ n: 7, s: "hello" }))
      runParser("w24-empty-chunks", ["", frame.slice(0, 4), "", frame.slice(4), ""], { spec: pspec })
      runParser("w24-truncated-on-end", [frame.slice(0, -2)], { spec: pspec })
      const byteLen = frame.length / 2
      runParser("w24-maxFrameSize-exact", [frame], { spec: pspec, maxFrameSize: byteLen })
      runParser("w24-maxFrameSize-over-by-1", [frame], { spec: pspec, maxFrameSize: byteLen - 1 })
    }

    // ---- Schema binary transforms & codecs (Uint8ArrayFrom*/StringFrom*/isBase64*) ----
    const btDecode = (id, schemaName, schema, input) => {
      const r = attempt(() => {
        const v = S.decodeUnknownSync(schema)(input)
        return v instanceof Uint8Array ? { ok: hex(v) } : { ok: v }
      })
      out.push({ id: "bt/decode/" + schemaName + "/" + id, op: "bt.decode", tags: [], in: { schema: schemaName, input }, out: r })
    }
    const btEncode = (id, schemaName, schema, input, isBytes) => {
      const r = attempt(() => {
        const v = isBytes ? unhex(input) : input
        return { ok: S.encodeUnknownSync(schema)(v) }
      })
      out.push({ id: "bt/encode/" + schemaName + "/" + id, op: "bt.encode", tags: [], in: { schema: schemaName, input }, out: r })
    }

    const bytesSchemas = [
      ["Uint8ArrayFromBase64", S.Uint8ArrayFromBase64],
      ["Uint8ArrayFromBase64Url", S.Uint8ArrayFromBase64Url],
      ["Uint8ArrayFromHex", S.Uint8ArrayFromHex]
    ]
    const bytesDecodeInputs = [
      ["empty", ""],
      ["hi-b64", "aGk="],
      ["hi-b64-unpadded", "aGk"],
      ["trailing-bits-padded", "QR=="],
      ["trailing-bits-unpadded", "QR"],
      ["crlf-lf", "YQ==\n"],
      ["crlf-mid", "YWJj\r\nZGVm"],
      ["std-plus", "AQL+"],
      ["std-slash", "AQL/"],
      ["url-dash", "AQL-"],
      ["url-under", "AQL_"],
      ["bom-b64", "77u/aGk="],
      ["bom-hex", "efbbbf6869"],
      ["hex-lower", "00ff6869"],
      ["hex-upper", "00FF6869"],
      ["hex-odd", "abc"],
      ["hex-bad", "zz"],
      ["bad-pad", "===="],
      ["bad-chars", "!!!"],
      ["leading-space", " YQ=="],
      ["num", 123],
      ["null", null],
      ["bool", true],
      ["arr", []],
      ["obj", {}]
    ]
    for (const [sname, schema] of bytesSchemas) {
      for (const [id, inp] of bytesDecodeInputs) {
        btDecode(id, sname, schema, inp)
      }
      for (const [id, h] of [
        ["empty", ""],
        ["zero", "00"],
        ["ff", "ff"],
        ["123", "010203"],
        ["url-chars", "fbffbf"],
        ["bom-hi", "efbbbf6869"],
        ["all-16", "000102030405060708090a0b0c0d0e0f"]
      ]) {
        btEncode(id, sname, schema, h, true)
      }
    }

    const stringSchemas = [
      ["StringFromBase64", S.StringFromBase64],
      ["StringFromBase64Url", S.StringFromBase64Url],
      ["StringFromHex", S.StringFromHex],
      ["StringFromUriComponent", S.StringFromUriComponent]
    ]
    const stringDecodeInputs = [
      ["empty", ""],
      ["hi-b64", "aGk="],
      ["hi-b64-unpadded", "aGk"],
      ["utf8-b64", "w6k="],
      ["utf8-b64-unpadded", "w6k"],
      ["emoji-b64", "8J+YgA=="],
      ["emoji-b64url", "8J-YgA"],
      ["bom-b64", "77u/aGk="],
      ["bom-b64url", "77u_aGk"],
      ["bom-hex", "efbbbf6869"],
      ["invalid-utf8-b64", "//8="],
      ["invalid-utf8-b64url", "__8"],
      ["invalid-utf8-hex", "fffe"],
      ["trailing-bits", "QR=="],
      ["crlf-b64", "YWJj\r\nZGVm"],
      ["hex-hi", "6869"],
      ["hex-euro", "e282ac"],
      ["hex-odd", "abc"],
      ["uri-space", "hello%20world"],
      ["uri-utf8", "%E2%9C%93"],
      ["uri-plus", "a+b"],
      ["uri-bad-hex", "%ZZ"],
      ["uri-dangling", "%"],
      ["uri-bad-utf8", "%E0%A4%A"],
      ["num", 42],
      ["null", null]
    ]
    for (const [sname, schema] of stringSchemas) {
      for (const [id, inp] of stringDecodeInputs) {
        btDecode(id, sname, schema, inp)
      }
      for (const [id, s] of [
        ["empty", ""],
        ["hi", "hi"],
        ["latin", "hé"],
        ["emoji", "😀"],
        ["nul", "a\u0000b"],
        ["bom", "\uFEFFhi"],
        ["uri-chars", "hello world?a=1&b=2/c"],
        ["cjk", "日本語"]
      ]) {
        btEncode(id, sname, schema, s, false)
      }
    }

    // Nested struct with binary transforms (tests issue paths!)
    const btStruct = S.Struct({
      payload: S.Uint8ArrayFromBase64,
      token: S.Uint8ArrayFromBase64Url,
      digest: S.Uint8ArrayFromHex,
      note: S.StringFromBase64,
      items: S.Array(S.StringFromHex)
    })
    const btStructInputs = [
      ["valid", { payload: "aGk=", token: "AQL-", digest: "00ff", note: "w6k=", items: ["6869", "e282ac"] }],
      ["valid-crlf-bits", { payload: "QR==\n", token: "QR", digest: "AABB", note: "77u/aGk=", items: [] }],
      ["bad-payload", { payload: "!!!", token: "AQL-", digest: "00ff", note: "aGk=", items: [] }],
      ["bad-token", { payload: "aGk=", token: "AQL+", digest: "00ff", note: "aGk=", items: [] }],
      ["bad-digest", { payload: "aGk=", token: "AQL-", digest: "abc", note: "aGk=", items: [] }],
      ["bad-note", { payload: "aGk=", token: "AQL-", digest: "00ff", note: "aGk", items: [] }],
      ["bad-item-1", { payload: "aGk=", token: "AQL-", digest: "00ff", note: "aGk=", items: ["6869", "zz"] }],
      ["bad-item-type", { payload: "aGk=", token: "AQL-", digest: "00ff", note: "aGk=", items: [123] }],
      ["missing-digest", { payload: "aGk=", token: "AQL-", note: "aGk=", items: [] }]
    ]
    for (const [id, inp] of btStructInputs) {
      const r = attempt(() => {
        const v = S.decodeUnknownSync(btStruct)(inp)
        return {
          ok: {
            payload: hex(v.payload),
            token: hex(v.token),
            digest: hex(v.digest),
            note: v.note,
            items: v.items
          }
        }
      })
      out.push({ id: "bt/struct/" + id, op: "bt.struct", tags: [], in: inp, out: r })
    }

    // Schema.isBase64 / Schema.isBase64Url checks
    for (const [cname, check] of [["isBase64", S.isBase64], ["isBase64Url", S.isBase64Url]]) {
      const sch = S.String.check(check())
      for (const [id, inp] of [
        ["empty", ""], ["valid-pad", "YQ=="], ["valid-unpad", "YQ"], ["crlf", "YQ==\n"],
        ["trailing-bits", "QR=="], ["url-dash", "AQL-"], ["std-plus", "AQL+"],
        ["bad-pad", "===="], ["bad-chars", "!!!"], ["num", 123]
      ]) {
        btDecode(id, cname, sch, inp)
      }
    }

    return out
  }
}