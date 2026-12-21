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
      if (v instanceof Date) return v.getTime()
      // URLs are compared by acceptance only: Effect returns a normalised URL
      // object while this port returns the validated text unchanged.
      if (v instanceof URL) return "url"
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
        case "url": return C.map(C.URL(s.name), () => "url")
        case "date": return C.Date(s.name)
        case "int64": return C.Int(s.name)
        case "mapOf": return C.Record(Schema.String, Schema.String, s.name)
        case "intRecord": return C.Record(Schema.String, Schema.Int, s.name)
        case "boolArray": return C.Array(Schema.Boolean, s.name)
        case "hashSet": return C.map(C.Array(Schema.String, s.name), (xs) => [...new Set(xs)].sort())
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
        case "unknown": return CP.fromUnknown(p.root, p.preserve ? { preserveEmptyStrings: true } : undefined)
        case "env": return CP.fromEnv({ env: p.env, ...(p.preserve ? { preserveEmptyStrings: true } : {}) })
        case "dotenv": return CP.fromDotEnvContents(p.text, { ...(p.expand ? { expandVariables: true } : {}), ...(p.preserve ? { preserveEmptyStrings: true } : {}) })
        case "nested": return CP.nested(provider(p.inner), p.name)
        case "constantCase": return CP.constantCase(provider(p.inner))
        case "orElse": return CP.orElse(provider(p.first), provider(p.second))
        case "mapUpper": return CP.mapInput(provider(p.inner), (path) => path.map((k) => typeof k === "string" ? k.toUpperCase() : k))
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
    const S0 = S
    const I0 = I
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

    // ------------------------------------------------------------------
    // Wave 25: URL and Date configs, 64-bit ints, records of non-string
    // values, boolean arrays, set-like arrays, provider combinators
    // (preserveEmptyStrings, nested, constantCase, orElse, mapInput),
    // .env contents, deeper nesting and fallbacks.
    // ------------------------------------------------------------------
    const urlValues = [
      "https://example.com", "http://a b", "example.com", "//example.com", "urn:x", "mailto:a@b", "http://[::1]:80/x",
      "HTTP://EXAMPLE.COM", " https://x.com", "https://x.com ", "", "ftp://", "http:", "a:", "1http://x", "file:///tmp/x",
      "https://xn.example", "ws://localhost:8080/socket", "data:text/plain,hi", "custom+scheme://x"
    ]
    for (const v of urlValues) {
      add("url/unknown/" + JSON.stringify(v), { config: { t: "url", name: "K" }, provider: { t: "unknown", root: { K: v } } })
    }
    for (const root of [{}, { K: 1 }, { K: null }, { K: ["https://x"] }, { K: true }]) {
      add("url/unknownJson/" + JSON.stringify(root), { config: { t: "url", name: "K" }, provider: { t: "unknown", root } })
    }
    for (const v of ["https://example.com", "nope", ""]) {
      add("url/env/" + JSON.stringify(v), { config: { t: "url", name: "K" }, provider: { t: "env", env: { K: v } } })
    }

    // Dates: only zone-independent spellings (date-only, or with Z / an
    // offset) are recorded, because a zone-less date-time is read in the host
    // local zone by JavaScript.
    const dateValues = [
      "2024-01-02", "2024-01-02T10:00:00Z", "2024-01-02T10:00:00.5Z", "2024-01-02T10:00:00+08:00", "2024-01-02T10:00:00-0530",
      "2023-02-29", "2024-02-29", "2024-04-31", "2024-13-01", "2024-00-10", "2024-01-00", "2024-01-32", "2024-01-02T25:00:00Z",
      "0001-01-01", "2024-01-02t10:00:00z", "2024-01-02T10:00Z", "2024-01-02T10:00:00.123Z",
      "2000-02-29", "1900-02-29", "2024-01-02T10:00:60Z", "2024-01-02T10:60:00Z", "1970-01-01", "1969-12-31T23:59:59Z",
      "2024-01-02T10:00:00.123456Z", "not a date", "2024-01-02T10:00:00+08", ""
    ]
    for (const v of dateValues) {
      add("date/unknown/" + JSON.stringify(v), { config: { t: "date", name: "K" }, provider: { t: "unknown", root: { K: v } } })
    }
    for (const root of [{}, { K: null }, { K: true }]) {
      add("date/unknownJson/" + JSON.stringify(root), { config: { t: "date", name: "K" }, provider: { t: "unknown", root } })
    }
    for (const v of ["2024-01-02", "2024-01-02T10:00:00Z", "x"]) {
      add("date/env/" + JSON.stringify(v), { config: { t: "date", name: "K" }, provider: { t: "env", env: { K: v } } })
    }

    // Integers beyond Int32 through Config.Int read as 64-bit.
    for (const v of ["2147483648", "-2147483649", "9007199254740991", "-9007199254740991", "9007199254740993", "1e21", "3.5", "9223372036854775807"]) {
      add("int64/unknown/" + JSON.stringify(v), { config: { t: "int64", name: "K" }, provider: { t: "unknown", root: { K: v } } })
    }

    // Records with non-string values, boolean arrays, set-like arrays.
    const recRoots = [
      {}, { K: {} }, { K: { a: "1", b: "2" } }, { K: { a: "1", b: "x" } }, { K: "a=1,b=2" }, { K: "a=1,b=x" }, { K: { a: 3 } },
      { K: { a: "1.0", b: "1e2" } }, { K: [] }, { K: "a" }, { K: { a: "2147483648" } }
    ]
    for (const root of recRoots) {
      add("intRecord/unknown/" + JSON.stringify(root), { config: { t: "intRecord", name: "K" }, provider: { t: "unknown", root } })
      add("mapOf/unknown/" + JSON.stringify(root), { config: { t: "mapOf", name: "K" }, provider: { t: "unknown", root } })
    }
    for (const env of [{}, { K_a: "1", K_b: "2" }, { K_a: "1", K_b: "x" }, { K: "a=1,b=2" }, { K_a_b: "3" }]) {
      add("intRecord/env/" + JSON.stringify(env), { config: { t: "intRecord", name: "K" }, provider: { t: "env", env } })
      add("mapOf/env/" + JSON.stringify(env), { config: { t: "mapOf", name: "K" }, provider: { t: "env", env } })
    }
    const boolRoots = [
      {}, { K: "" }, { K: "true" }, { K: "true,false" }, { K: "yes, no" }, { K: "true,maybe" }, { K: [true, false] }, { K: ["true", "0"] },
      { K: [1] }, { K: "TRUE" }, { K: "1,0,y,n" }
    ]
    for (const root of boolRoots) {
      add("boolArray/unknown/" + JSON.stringify(root), { config: { t: "boolArray", name: "K" }, provider: { t: "unknown", root } })
    }
    for (const env of [{}, { K: "true,false" }, { K_0: "yes", K_1: "off" }, { K_0: "yes", K_1: "?" }]) {
      add("boolArray/env/" + JSON.stringify(env), { config: { t: "boolArray", name: "K" }, provider: { t: "env", env } })
    }
    for (const root of [{}, { K: "" }, { K: "b,a,b" }, { K: "a,a,a" }, { K: ["c", "a", "c"] }, { K: "a, b" }]) {
      add("hashSet/unknown/" + JSON.stringify(root), { config: { t: "hashSet", name: "K" }, provider: { t: "unknown", root } })
    }

    // preserveEmptyStrings on unknown and env providers.
    for (const preserve of [false, true]) {
      for (const root of [{ K: "" }, { K: "", L: "1" }, { K: " " }]) {
        for (const c of [S0("K"), { t: "option", inner: S0("K") }, { t: "withDefault", inner: S0("K"), v: "d" }, { t: "nonEmptyString", name: "K" }]) {
          add("preserve/" + preserve + "/" + JSON.stringify(c) + "/unknown/" + JSON.stringify(root), { config: c, provider: { t: "unknown", root, preserve } })
        }
      }
      for (const env of [{ K: "" }, { K: "", L: "1" }]) {
        for (const c of [S0("K"), { t: "option", inner: S0("K") }, { t: "withDefault", inner: I0("K"), v: 3 }]) {
          add("preserve/" + preserve + "/" + JSON.stringify(c) + "/env/" + JSON.stringify(env), { config: c, provider: { t: "env", env, preserve } })
        }
      }
    }

    // Provider combinators.
    const provCombos = [
      ["nested", { t: "nested", inner: { t: "unknown", root: { APP: { K: "1", L: "x" } } }, name: "APP" }],
      ["nestedEnv", { t: "nested", inner: { t: "env", env: { APP_K: "1", APP_N_K: "2", K: "9" } }, name: "APP" }],
      ["nestedNested", { t: "nested", inner: { t: "nested", inner: { t: "unknown", root: { A: { B: { K: "deep" } } } }, name: "B" }, name: "A" }],
      ["constantCase", { t: "constantCase", inner: { t: "unknown", root: { DB: { MAX_POOL: "5", HOST: "h" }, maxPool: "7" } } }],
      ["constantCaseEnv", { t: "constantCase", inner: { t: "env", env: { DB_MAX_POOL: "5", DB_HOST: "h", MAX_POOL: "7" } } }],
      ["orElse", { t: "orElse", first: { t: "unknown", root: { K: "first" } }, second: { t: "unknown", root: { K: "second", L: "2" } } }],
      ["orElseMiss", { t: "orElse", first: { t: "unknown", root: { L: "1" } }, second: { t: "env", env: { K: "env", L: "x" } } }],
      ["mapUpper", { t: "mapUpper", inner: { t: "unknown", root: { K: "upper", N: { K: "nk" } } } }]
    ]
    const provConfigs = [
      ["str", S0("K")], ["int", I0("K")], ["nestedN", { t: "nested", inner: S0("K"), name: "N" }],
      ["nestedDb", { t: "nested", inner: S0("maxPool"), name: "db" }], ["nestedDbHost", { t: "nested", inner: S0("host"), name: "db" }],
      ["opt", { t: "option", inner: I0("L") }], ["all", { t: "all", items: [S0("K"), I0("L")] }]
    ]
    for (const [pn, p] of provCombos) {
      for (const [cn, c] of provConfigs) {
        add("provider/" + pn + "/" + cn, { config: c, provider: p })
      }
    }

    // .env contents.
    const dotenvs = [
      ["plain", "K=1\nL=two\n"],
      ["export", "export K=3\n"],
      ["quotes", "K=\"quoted value\"\nL='single'\n"],
      ["comments", "# comment\nK=4 # inline\n\nL=5\n"],
      ["nested", "N_K=deep\nN_M_K=deeper\n"],
      ["arrays", "K_0=a\nK_1=b\n"],
      ["empty", "K=\nL=1\n"],
      ["expand", "L=world\nK=hello DOLLAR{L}\n"],
      ["expandMissing", "K=DOLLAR{NOPE}!\n"],
      ["escapes", "K=\"a\\nb\"\n"],
      ["crlf", "K=1\r\nL=2\r\n"],
      ["spaces", "  K = 6  \n"]
    ]
    for (const [dn, text0] of dotenvs) {
      const text = text0.replaceAll("DOLLAR", "$")
      for (const expand of [false, true]) {
        for (const [cn, c] of [["str", S0("K")], ["int", I0("K")], ["nestedN", { t: "nested", inner: S0("K"), name: "N" }], ["arr", { t: "stringArray", name: "K" }], ["optL", { t: "option", inner: S0("L") }]]) {
          add("dotenv/" + dn + "/expand=" + expand + "/" + cn, { config: c, provider: { t: "dotenv", text, expand } })
        }
      }
    }
    add("dotenv/empty/preserve", { config: S0("K"), provider: { t: "dotenv", text: "K=\n", preserve: true } })

    // Deeper nesting, fallbacks and combinations.
    const deepConfigs = [
      ["optDefault", { t: "option", inner: { t: "withDefault", inner: I0("K"), v: 4 } }],
      ["defaultOpt", { t: "withDefault", inner: { t: "option", inner: I0("K") }, v: { some: 9 } }],
      ["orElseNested", { t: "orElse", inner: { t: "nested", inner: I0("K"), name: "N" }, other: I0("L") }],
      ["nestedOrElse", { t: "nested", inner: { t: "orElse", inner: I0("K"), other: I0("L") }, name: "N" }],
      ["allNested", { t: "all", items: [{ t: "nested", inner: S0("K"), name: "N" }, { t: "withDefault", inner: I0("L"), v: 0 }] }],
      ["nestedAll", { t: "nested", inner: { t: "all", items: [S0("K"), I0("L")] }, name: "N" }],
      ["redactedNested", { t: "nested", inner: { t: "redacted", name: "K" }, name: "N" }],
      ["durationDefault", { t: "withDefault", inner: { t: "duration", name: "K" }, v: 5 }],
      ["portOption", { t: "option", inner: { t: "port", name: "K" } }],
      ["logLevelOrElse", { t: "orElse", inner: { t: "logLevel", name: "K" }, other: { t: "succeed", v: "Info" } }],
      ["allThree", { t: "all", items: [S0("K"), I0("L"), { t: "boolean", name: "B" }] }],
      ["nestedRecord", { t: "nested", inner: { t: "record", name: "K" }, name: "N" }],
      ["arrayOption", { t: "option", inner: { t: "intArray", name: "K" } }],
      ["arrayDefault", { t: "withDefault", inner: { t: "stringArray", name: "K" }, v: ["d"] }],
      ["tripleNested", { t: "nested", inner: { t: "nested", inner: { t: "nested", inner: I0("K"), name: "P" }, name: "M" }, name: "N" }]
    ]
    const deepRoots = [
      {}, { K: "1" }, { K: "x" }, { L: "2" }, { B: "true" }, { N: { K: "5", L: "6" } }, { N: { K: "z" } }, { N: { L: "8" } },
      { N: { M: { P: { K: "3" } } } }, { N: { K: { a: "1" } } }, { K: "1,2" }, { K: "10 seconds" }, { K: "70000" }, { K: "secret" }
    ]
    for (const [cn, c] of deepConfigs) {
      for (const root of deepRoots) {
        add("deep/" + cn + "/unknown/" + JSON.stringify(root), { config: c, provider: { t: "unknown", root } })
      }
    }
    const deepEnvs = [{}, { K: "1" }, { N_K: "5", N_L: "6" }, { N_M_P_K: "3" }, { L: "2", B: "no" }, { N_K_0: "1", N_K_1: "2" }, { N_K_a: "1" }]
    for (const [cn, c] of deepConfigs) {
      for (const env of deepEnvs) {
        add("deep/" + cn + "/env/" + JSON.stringify(env), { config: c, provider: { t: "env", env } })
      }
    }

    return out
  }
}