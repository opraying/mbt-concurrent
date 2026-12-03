// Config: loading single configs and combinators from ConfigProvider.fromUnknown
// and ConfigProvider.fromEnv. A config spec is a small JSON tree interpreted
// identically on both sides (Config/oracle_config_test.mbt). The outcome is
// {ok: value} on success, {err: "missing"} when the config is absent (an outer
// withDefault would replace it) and {err: "invalid"} otherwise; messages are
// not compared. Values are mapped to JSON: durations as milliseconds, byte
// sizes as bytes, redacted values as their content.

export const suite = {
  name: "config",
  pkg: "Config",
  async cases({ load }) {
    const C = await load("Config")
    const CP = await load("ConfigProvider")
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Option = await load("Option")
    const Schema = await load("Schema")
    const D = await load("Duration")
    const Redacted = await load("Redacted")
    const toJson = (v) => {
      if (typeof v === "bigint") return Number(v)
      if (D.isDuration(v)) return D.toMillis(v)
      if (Redacted.isRedacted(v)) return Redacted.value(v)
      if (Option.isOption(v)) return Option.isSome(v) ? { some: toJson(v.value) } : { none: true }
      if (v && typeof v === "object" && typeof v.bytes === "bigint") return Number(v.bytes)
      if (Array.isArray(v)) return v.map(toJson)
      if (v && typeof v === "object") {
        const o = {}
        for (const k of Object.keys(v).sort()) o[k] = toJson(v[k])
        return o
      }
      return v
    }
    const cfg = (s) => {
      switch (s.t) {
        case "string": return C.String(s.name)
        case "nonEmptyString": return C.NonEmptyString(s.name)
        case "number": return C.Number(s.name)
        case "finite": return C.Finite(s.name)
        case "int": return C.Int(s.name)
        case "boolean": return C.Boolean(s.name)
        case "port": return C.Port(s.name)
        case "logLevel": return C.LogLevel(s.name)
        case "duration": return C.Duration(s.name)
        case "byteSize": return C.ByteSize(s.name)
        case "redacted": return C.Redacted(s.name)
        case "literals": return C.Literals(s.values, s.name)
        case "stringArray": return C.Array(Schema.String, s.name, s.sep === undefined ? undefined : { separator: s.sep })
        case "intArray": return C.Array(Schema.Int, s.name)
        case "record": return C.Record(Schema.String, Schema.String, s.name)
        case "nested": return C.nested(cfg(s.inner), s.name)
        case "withDefault": return C.withDefault(cfg(s.inner), s.v)
        case "option": return C.option(cfg(s.inner))
        case "orElse": return C.orElse(cfg(s.inner), () => cfg(s.other))
        case "all": return C.all(s.items.map(cfg))
        case "succeed": return C.succeed(s.v)
        default: throw new Error("unknown config " + s.t)
      }
    }
    const provider = (p) => {
      switch (p.t) {
        case "unknown": return CP.fromUnknown(p.root)
        case "env": return CP.fromEnv({ env: p.env })
        default: throw new Error("unknown provider " + p.t)
      }
    }
    const SENTINEL = "__oracle_absent__"
    const run = (spec) => {
      const c = cfg(spec.config)
      const p = provider(spec.provider)
      const exit = Effect.runSyncExit(c.parse(p))
      if (Exit.isSuccess(exit)) return { ok: toJson(exit.value) }
      const d = Effect.runSyncExit(C.withDefault(c, SENTINEL).parse(p))
      return Exit.isSuccess(d) && d.value === SENTINEL ? { err: "missing" } : { err: "invalid" }
    }
    const out = []
    const add = (id, spec, tags = []) => out.push({ id, op: "load", tags, in: spec, out: run(spec) })
    // Intentional leniencies (see allowlist.json): surrounding whitespace is
    // trimmed, booleans are case-insensitive, Duration/ByteSize accept a bare
    // number (milliseconds/bytes) and compact units, Int is 32-bit, separated
    // lists trim their items, and malformed record entries are rejected.
    const scalarTags = (t, v) => [
      typeof v === "string" && v.trim() !== v && "trim",
      t === "boolean" && typeof v === "string" && v !== v.toLowerCase() && "bool-case",
      (t === "duration" || t === "byteSize") && (typeof v === "number" || (typeof v === "string" && /^\s*-?[0-9.]+\s*$/.test(v))) && "bare-number",
      t === "byteSize" && typeof v === "string" && /^[0-9.]+[A-Za-z]+$/.test(v) && "byte-size-compact",
      t === "int" && v === "2147483648" && "int32"
    ]
    const scalars = [
      "string", "nonEmptyString", "number", "finite", "int", "boolean", "port", "logLevel", "duration", "byteSize", "redacted"
    ]
    const values = [
      undefined, "", "x", "0", "1", "-1", "1.5", "1e3", " 7 ", "0x10", "Infinity", "-Infinity", "NaN", "true", "false", "yes", "on",
      "TRUE", "65535", "65536", "Info", "Debug", "None", "ALL", "fatal", "10 seconds", "1 second", "5 millis", "1 minute", "100",
      "1KB", "1 KiB", "2MB", "1.5GB", "a,b", "2147483648", "-0", "Warn", "Error"
    ]
    for (const t of scalars) {
      for (const v of values) {
        const root = v === undefined ? {} : { K: v }
        add(`${t}/unknown/${JSON.stringify(v ?? null)}`, { config: { t, name: "K" }, provider: { t: "unknown", root } }, scalarTags(t, v))
      }
      // JSON scalars that are not strings.
      for (const v of [0, 1, 1.5, -2, true, false, null, [], {}, ["a"], { a: 1 }]) {
        add(`${t}/unknownJson/${JSON.stringify(v)}`, { config: { t, name: "K" }, provider: { t: "unknown", root: { K: v } } }, scalarTags(t, v))
      }
      for (const v of ["", "x", "1", "true", "65535"]) {
        add(`${t}/env/${JSON.stringify(v)}`, { config: { t, name: "K" }, provider: { t: "env", env: { K: v } } }, scalarTags(t, v))
      }
    }
    add("literals/hit", { config: { t: "literals", values: ["a", "b"], name: "K" }, provider: { t: "unknown", root: { K: "b" } } })
    add("literals/miss", { config: { t: "literals", values: ["a", "b"], name: "K" }, provider: { t: "unknown", root: { K: "c" } } })
    add("literals/absent", { config: { t: "literals", values: ["a", "b"], name: "K" }, provider: { t: "unknown", root: {} } })
    // Arrays: flat separated strings, structured arrays and indexed env keys.
    const arrayRoots = [
      {}, { K: "" }, { K: "a" }, { K: "a,b,c" }, { K: "a, b" }, { K: ",a," }, { K: "a;b" }, { K: [] }, { K: ["a", "b"] },
      { K: ["a", 1] }, { K: [["a"]] }, { K: { a: "1" } }, { K: 1 }, { K: "1,2,x" }, { K: [1, 2] }, { K: "1,2" }
    ]
    for (const root of arrayRoots) {
      for (const c of [{ t: "stringArray", name: "K" }, { t: "stringArray", name: "K", sep: ";" }, { t: "intArray", name: "K" }]) {
        add(`${JSON.stringify(c)}/unknown/${JSON.stringify(root)}`, { config: c, provider: { t: "unknown", root } }, [
          typeof root.K === "string" && / /.test(root.K) && "split-trim"
        ])
      }
    }
    const arrayEnvs = [
      {}, { K: "a,b" }, { K_0: "a", K_1: "b" }, { K_1: "b" }, { K_0: "a", K_2: "c" }, { K: "x", K_0: "a" }, { K_0: "1", K_1: "2" },
      { K_a: "1" }, { K_0: "" }
    ]
    for (const env of arrayEnvs) {
      for (const c of [{ t: "stringArray", name: "K" }, { t: "intArray", name: "K" }]) {
        add(`${JSON.stringify(c)}/env/${JSON.stringify(env)}`, { config: c, provider: { t: "env", env } })
      }
    }
    // Records.
    for (const root of [{}, { K: {} }, { K: { a: "1", b: "x" } }, { K: "a=1,b=2" }, { K: "a=1, b = 2" }, { K: "a" }, { K: { a: 1 } }, { K: { a: { b: "c" } } }, { K: [] }]) {
      add(`record/unknown/${JSON.stringify(root)}`, { config: { t: "record", name: "K" }, provider: { t: "unknown", root } }, [
        typeof root.K === "string" && / /.test(root.K) && "split-trim",
        typeof root.K === "string" && !root.K.includes("=") && "record-strict"
      ])
    }
    for (const env of [{}, { K_a: "1", K_b: "2" }, { K: "a=1,b=2" }, { K_a_b: "1" }, { K_0: "x" }]) {
      add(`record/env/${JSON.stringify(env)}`, { config: { t: "record", name: "K" }, provider: { t: "env", env } })
    }
    // Combinators.
    const S = (name) => ({ t: "string", name })
    const I = (name) => ({ t: "int", name })
    const combos = [
      ["withDefault", { t: "withDefault", inner: I("K"), v: 7 }],
      ["option", { t: "option", inner: I("K") }],
      ["orElse", { t: "orElse", inner: I("K"), other: I("L") }],
      ["orElseSucceed", { t: "orElse", inner: I("K"), other: { t: "succeed", v: 0 } }],
      ["all", { t: "all", items: [S("K"), I("L")] }],
      ["allDefault", { t: "withDefault", inner: { t: "all", items: [S("K"), I("L")] }, v: ["d", 0] }],
      ["allOption", { t: "option", inner: { t: "all", items: [S("K"), I("L")] } }],
      ["allEmpty", { t: "all", items: [] }],
      ["nested", { t: "nested", inner: I("K"), name: "N" }],
      ["nestedNested", { t: "nested", inner: { t: "nested", inner: S("K"), name: "M" }, name: "N" }],
      ["nestedDefault", { t: "nested", inner: { t: "withDefault", inner: I("K"), v: 1 }, name: "N" }],
      ["optionNested", { t: "option", inner: { t: "nested", inner: S("K"), name: "N" } }],
      ["nestedArray", { t: "nested", inner: { t: "stringArray", name: "K" }, name: "N" }]
    ]
    const comboRoots = [
      {}, { K: "1" }, { K: "x" }, { L: "2" }, { K: "x", L: "2" }, { K: "1", L: "2" }, { K: "s", L: "y" }, { K: "", L: "3" },
      { N: { K: "5" } }, { N: { K: "z" } }, { N: { M: { K: "deep" } } }, { N: "flat" }, { N: { K: ["a", "b"] } }, { N: { K: "a,b" } }
    ]
    for (const [name, c] of combos) {
      for (const root of comboRoots) {
        add(`${name}/unknown/${JSON.stringify(root)}`, { config: c, provider: { t: "unknown", root } })
      }
    }
    for (const [name, c] of combos) {
      for (const env of [{}, { K: "1" }, { N_K: "5" }, { N_M_K: "deep" }, { N_K_0: "a", N_K_1: "b" }, { K: "x", L: "2" }]) {
        add(`${name}/env/${JSON.stringify(env)}`, { config: c, provider: { t: "env", env } })
      }
    }
    return out
  }
}