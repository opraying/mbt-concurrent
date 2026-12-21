// Persistence: Effect 4.2.0's KeyValueStore operations (memory store and
// prefixed views) and the bytes a Persistence store / PersistedCache writes
// into a KeyValueStore (layerKvs: key "<escaped storeId>:<primaryKey>", value
// JSON.stringify([encodedExit, expiresAtMillis | null]) with the exit encoded by
// Schema.toCodecJson(Schema.Exit(success, error, Defect))). Every case records
// the operation results and a dump of the raw store contents, which our
// stores must reproduce byte for byte. The MoonBit side replays the scripts in
// Persistence/oracle_persistence_test.mbt.

export const suite = {
  name: "persistence",
  pkg: "Persistence",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Schema = await load("Schema")
    const Duration = await load("Duration")
    const KeyValueStore = await load("persistence/KeyValueStore")
    const Persistence = await load("persistence/Persistence")
    const Persistable = await load("persistence/Persistable")
    const PersistedCache = await load("persistence/PersistedCache")
    const TestClock = await load("testing/TestClock")
    const out = []

    // Raw contents of the memory store (insertion order, as the Map keeps it).
    const dump = (kv) => Effect.gen(function*() {
      const keys = yield* kv.keys
      const entries = []
      for (const k of keys) entries.push([k, yield* kv.get(k)])
      return entries
    })

    // ---- KeyValueStore --------------------------------------------------
    const kvOp = (kv, o) => {
      const a = o.args ?? []
      const s = o.prefix === undefined ? kv : KeyValueStore.prefix(kv, o.prefix)
      switch (o.o) {
        case "get": return Effect.map(s.get(a[0]), (v) => v ?? null)
        case "getBytes": return Effect.map(s.getUint8Array(a[0]), (v) => v === undefined ? null : Array.from(v))
        case "set": return Effect.as(s.set(a[0], a[1]), null)
        case "setBytes": return Effect.as(s.set(a[0], new Uint8Array(a[1])), null)
        case "remove": return Effect.as(s.remove(a[0]), null)
        case "has": return s.has(a[0])
        case "size": return s.size
        case "isEmpty": return s.isEmpty
        case "keys": return Effect.map(s.keys, (ks) => Array.from(ks))
        case "clear": return Effect.as(s.clear, null)
        case "clearPrefix": return Effect.as(s.clearPrefix(a[0]), null)
        case "modify": return Effect.map(s.modify(a[0], (v) => v + a[1]), (v) => v ?? null)
      }
      throw new Error("unknown kv op " + o.o)
    }
    const runKv = (ops) => Effect.runPromise(Effect.gen(function*() {
      const kv = yield* KeyValueStore.KeyValueStore
      const results = []
      for (const o of ops) results.push(yield* kvOp(kv, o))
      return { results, store: yield* dump(kv) }
    }).pipe(Effect.provide(KeyValueStore.layerMemory)))
    const op = (o, ...args) => (args.length ? { o, args } : { o })
    const pre = (p, o, ...args) => ({ ...op(o, ...args), prefix: p })
    const kvCases = {
      basic: [op("isEmpty"), op("set", "a", "1"), op("set", "b", "2"), op("get", "a"), op("get", "zz"), op("has", "b"), op("size"), op("keys"), op("set", "a", "3"), op("keys"), op("remove", "a"), op("remove", "a"), op("keys"), op("isEmpty")],
      modify: [op("modify", "a", "!"), op("set", "a", "x"), op("modify", "a", "!"), op("modify", "a", "?"), op("get", "a")],
      bytes: [op("setBytes", "b", [104, 105]), op("get", "b"), op("getBytes", "b"), op("set", "s", "hé"), op("getBytes", "s"), op("setBytes", "z", [0, 255, 128, 7]), op("get", "z")],
      clear: [op("set", "a:1", "x"), op("set", "a:2", "y"), op("set", "b:1", "z"), op("clearPrefix", "a:"), op("keys"), op("clear"), op("size")],
      prefix: [pre("p:", "set", "k", "v"), op("keys"), pre("p:", "get", "k"), op("get", "p:k"), pre("p:", "has", "k"), pre("p:", "keys"), op("set", "q", "w"), pre("p:", "size"), pre("p:", "isEmpty"), pre("p:", "modify", "k", "+"), pre("p:", "remove", "k"), op("keys")],
      "prefix-nested": [pre("a:", "set", "b:c", "1"), pre("a:b:", "get", "c"), pre("a:b:", "set", "d", "2"), op("keys"), pre("a:", "clearPrefix", "b:"), op("keys")],
      "prefix-clear": [op("set", "x", "1"), pre("p:", "set", "y", "2"), pre("p:", "clear"), op("keys")],
      "empty-key-and-val": [op("set", "", ""), op("get", ""), op("has", ""), op("size"), op("set", "", "x"), op("get", ""), op("remove", ""), op("isEmpty")],
      "empty-bytes": [op("setBytes", "e", []), op("get", "e"), op("getBytes", "e"), op("has", "e"), op("size")],
      "type-overwrite": [op("setBytes", "k", [1, 2, 3]), op("get", "k"), op("set", "k", "text"), op("get", "k"), op("getBytes", "k"), op("setBytes", "k", [255, 0]), op("get", "k")],
      "unicode": [op("set", "键:α", "值🚀é"), op("get", "键:α"), op("getBytes", "键:α"), op("keys")],
      "clearPrefix-edge": [op("set", "a%1", "1"), op("set", "a_2", "2"), op("set", "a!3", "3"), op("set", "ab4", "4"), op("clearPrefix", "a%"), op("keys"), op("clearPrefix", "nope:"), op("keys"), op("clearPrefix", ""), op("isEmpty")],
      "prefix-deep-3": [pre("a:", "set", "b:c:1", "v1"), pre("a:b:", "set", "c:2", "v2"), pre("a:b:c:", "keys"), pre("a:b:c:", "size"), pre("a:b:c:", "get", "1"), pre("a:b:c:", "remove", "1"), pre("a:b:", "keys")],
      "prefix-bytes": [pre("p:", "setBytes", "bin", [65, 66, 67]), pre("p:", "get", "bin"), pre("p:", "getBytes", "bin"), op("get", "p:bin")],
      "prefix-empty-ops": [op("set", "other", "1"), pre("p:", "isEmpty"), pre("p:", "size"), pre("p:", "keys"), pre("p:", "get", "x"), pre("p:", "modify", "x", "!"), pre("p:", "clear"), op("keys")],
      "modify-chain": [op("set", "k", "a"), op("modify", "k", "b"), op("modify", "k", "c"), op("remove", "k"), op("modify", "k", "d"), op("get", "k")]
    }
    for (const [id, ops] of Object.entries(kvCases)) out.push({ id: "kv/" + id, op: "kv", in: { ops }, out: await runKv(ops) })

    const addKv = async (id, ops) => out.push({ id: "kv/" + id, op: "kv", in: { ops }, out: await runKv(ops) })
    await addKv("bytes-empty-and-binary", [op("setBytes", "e", []), op("getBytes", "e"), op("setBytes", "b", [0, 1, 127, 128, 255]), op("getBytes", "b"), op("size")])
    await addKv("bytes-overwrite-string", [op("set", "k", "hello"), op("setBytes", "k", [65, 66]), op("getBytes", "k"), op("set", "k", "world"), op("get", "k")])
    await addKv("clearPrefix-selective", [op("set", "a/1", "1"), op("set", "a/2", "2"), op("set", "b/1", "3"), op("clearPrefix", "a/"), op("keys"), op("size")])
    await addKv("clearPrefix-empty-match", [op("set", "x", "1"), op("clearPrefix", "y/"), op("keys"), op("size")])
    await addKv("clearPrefix-all", [op("set", "p:1", "1"), op("set", "p:2", "2"), op("clearPrefix", ""), op("isEmpty"), op("size")])
    await addKv("prefix-empty-string", [op("set", "a", "1"), pre("", "get", "a"), pre("", "set", "b", "2"), pre("", "keys"), pre("", "size"), pre("", "clearPrefix", ""), op("isEmpty")])
    await addKv("prefix-clearPrefix-empty", [op("set", "x:1", "a"), op("set", "y:1", "b"), pre("x:", "clearPrefix", ""), op("keys"), pre("x:", "isEmpty"), pre("y:", "size")])
    await addKv("prefix-modify-and-remove", [pre("ns:", "set", "k", "v0"), pre("ns:", "modify", "k", "_1"), pre("ns:", "modify", "missing", "_2"), pre("ns:", "get", "k"), pre("ns:", "remove", "k"), pre("ns:", "has", "k"), op("has", "ns:k")])
    await addKv("prefix-double-clear", [pre("a:", "set", "1", "x"), pre("a:", "clear"), pre("a:", "clear"), pre("a:", "isEmpty"), pre("a:", "size")])
    await addKv("prefix-overlap-names", [op("set", "ab:1", "1"), op("set", "a:1", "2"), op("set", "a:2", "3"), pre("a:", "keys"), pre("a:", "clear"), op("keys")])
    await addKv("bytes-padding-1", [op("setBytes", "b1", [42]), op("get", "b1"), op("getBytes", "b1")])
    await addKv("bytes-padding-2", [op("setBytes", "b2", [42, 43]), op("get", "b2"), op("getBytes", "b2")])
    await addKv("bytes-padding-3", [op("setBytes", "b3", [42, 43, 44]), op("get", "b3"), op("getBytes", "b3")])
    await addKv("bytes-padding-4", [op("setBytes", "b4", [0, 1, 2, 3]), op("get", "b4"), op("getBytes", "b4")])
    await addKv("bytes-high-bits", [op("setBytes", "h", [128, 192, 224, 240, 248, 252, 254, 255]), op("get", "h"), op("getBytes", "h")])
    await addKv("string-utf8-multibyte", [op("set", "u", "a¢€𐍈"), op("get", "u"), op("getBytes", "u")])
    await addKv("special-keys-chars", [op("set", "k\n1", "v1"), op("set", "k\t2", "v2"), op("set", "k:3%4", "v3"), op("keys"), op("get", "k\n1"), op("clearPrefix", "k\n"), op("keys")])
    await addKv("clear-and-reuse", [op("set", "a", "1"), op("set", "b", "2"), op("clear"), op("isEmpty"), op("size"), op("set", "c", "3"), op("keys"), op("get", "a"), op("get", "c")])
    await addKv("remove-reinsert-order", [op("set", "a", "1"), op("set", "b", "2"), op("set", "c", "3"), op("remove", "b"), op("set", "b", "2b"), op("keys")])
    await addKv("overwrite-preserves-order", [op("set", "a", "1"), op("set", "b", "2"), op("set", "a", "1b"), op("keys"), op("size")])
    await addKv("has-after-clearPrefix", [op("set", "p:1", "1"), op("set", "q:1", "2"), op("has", "p:1"), op("clearPrefix", "p:"), op("has", "p:1"), op("has", "q:1")])
    await addKv("modify-empty-string-val", [op("set", "k", ""), op("modify", "k", "x"), op("get", "k"), op("modify", "k", ""), op("get", "k")])
    await addKv("prefix-nested-bytes", [pre("p:", "setBytes", "q:bin", [10, 20, 30]), pre("p:q:", "getBytes", "bin"), pre("p:q:", "get", "bin"), pre("p:q:", "remove", "bin"), pre("p:", "isEmpty")])
    await addKv("clearPrefix-on-empty-store", [op("clearPrefix", "a:"), op("clearPrefix", ""), op("isEmpty"), op("size"), op("keys")])
    await addKv("getBytes-missing", [op("getBytes", "missing"), pre("p:", "getBytes", "missing"), op("has", "missing")])
    await addKv("prefix-remove-and-has", [pre("p/", "set", "a", "1"), pre("p/", "set", "b", "2"), pre("p/", "has", "a"), pre("p/", "remove", "a"), pre("p/", "has", "a"), pre("p/", "keys"), pre("p/", "size")])
    await addKv("prefix-clear-isolates", [op("set", "k", "root"), pre("s/", "set", "k", "sub"), pre("s/", "clear"), op("get", "k"), pre("s/", "get", "k"), pre("s/", "isEmpty")])
    await addKv("unicode-keys-values", [op("set", "键/1", "值一"), op("set", "café", "☕"), op("get", "键/1"), op("get", "café"), op("has", "键/1"), op("keys")])
    await addKv("remove-missing-keeps-state", [op("set", "a", "1"), op("remove", "missing"), op("size"), op("isEmpty"), op("get", "a")])
    await addKv("empty-key-and-value", [op("set", "", ""), op("has", ""), op("get", ""), op("size"), op("remove", ""), op("isEmpty")])
    await addKv("overwrite-many-times", [op("set", "k", "v1"), op("set", "k", "v2"), op("set", "k", "v3"), op("get", "k"), op("size"), op("keys")])
    await addKv("prefix-bytes-roundtrip", [pre("ns/", "setBytes", "bin", [10, 20, 30]), pre("ns/", "getBytes", "bin"), pre("ns/", "has", "bin"), op("keys")])

    // ---- Persistence store bytes ------------------------------------------
    const schemas = {
      string: Schema.String,
      number: Schema.Number,
      struct: Schema.Struct({ a: Schema.String, b: Schema.Number }),
      array: Schema.Array(Schema.String),
      errString: Schema.String,
      errStruct: Schema.Struct({ code: Schema.Number, msg: Schema.String })
    }
    const requestClass = (spec) => Persistable.Class()("Req", {
      primaryKey: (p) => p.id,
      success: schemas[spec.success],
      error: schemas[spec.error]
    })
    const exitOf = (e) => e.ok !== undefined ? Exit.succeed(e.ok) : e.err !== undefined ? Exit.fail(e.err) : Exit.die(e.die)
    const exitJson = (exit) => {
      if (exit === undefined) return null
      if (Exit.isSuccess(exit)) return { ok: exit.value }
      const r = exit.cause.reasons[0]
      return r._tag === "Fail" ? { err: r.error } : { die: String(r.defect) }
    }
    const runPersistence = (spec) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const kv = yield* KeyValueStore.KeyValueStore
      const persistence = yield* Persistence.Persistence
      const Req = requestClass(spec)
      const store = yield* persistence.make({
        storeId: spec.storeId,
        timeToLive: (exit) => spec.ttl === undefined ? Duration.infinity : Duration.millis(Exit.isSuccess(exit) ? spec.ttl.ok : spec.ttl.err)
      })
      const results = []
      for (const o of spec.ops) {
        const a = o.args ?? []
        switch (o.o) {
          case "set": yield* store.set(new Req({ id: a[0] }), exitOf(a[1])); results.push(null); break
          case "get": results.push(exitJson(yield* store.get(new Req({ id: a[0] })))); break
          case "remove": yield* store.remove(new Req({ id: a[0] })); results.push(null); break
          case "clear": yield* store.clear; results.push(null); break
          case "getMany": {
            const ks = a[0].map((k) => new Req({ id: k }))
            const xs = yield* store.getMany(ks)
            results.push(xs.map(exitJson))
            break
          }
          case "setMany": {
            const pairs = a[0].map(([k, ex]) => [new Req({ id: k }), exitOf(ex)])
            yield* store.setMany(pairs)
            results.push(null)
            break
          }
          case "sleep": yield* TestClock.adjust(Duration.millis(a[0])); results.push(null); break
          case "raw": yield* kv.set(a[0], a[1]); results.push(null); break
          default: throw new Error("unknown persistence op " + o.o)
        }
      }
      return { results, store: yield* dump(kv) }
    }).pipe(
      Effect.provide(Persistence.layerKvs.pipe(Layer.provideMerge(KeyValueStore.layerMemory))),
      Effect.provide(TestClock.layer())
    )))
    const addP = async (id, spec) => {
      let res
      try { res = await runPersistence(spec) } catch (e) { res = { raised: String(e) } }
      out.push({ id: "persistence/" + id, op: "persistence", in: spec, out: res })
    }
    await addP("string", { storeId: "users", success: "string", error: "errString", ops: [op("set", "a", { ok: "hello" }), op("set", "b", { err: "nope" }), op("get", "a"), op("get", "b"), op("get", "c")] })
    await addP("number", { storeId: "n", success: "number", error: "errString", ops: [op("set", "i", { ok: 42 }), op("set", "f", { ok: 1.5 }), op("set", "neg", { ok: -0.25 }), op("set", "big", { ok: 1e21 }), op("get", "f"), op("get", "big")] })
    await addP("struct", { storeId: "s", success: "struct", error: "errStruct", ops: [op("set", "k1", { ok: { a: "x", b: 1 } }), op("set", "k2", { err: { code: 404, msg: "missing" } }), op("get", "k1"), op("get", "k2")] })
    await addP("array", { storeId: "arr", success: "array", error: "errString", ops: [op("set", "e", { ok: [] }), op("set", "xs", { ok: ["a", "b\"c", "ü"] }), op("get", "xs")] })
    await addP("die", { storeId: "d", success: "string", error: "errString", ops: [op("set", "x", { die: "boom" }), op("get", "x")] })
    await addP("ttl", { storeId: "t", success: "string", error: "errString", ttl: { ok: 100, err: 10 }, ops: [op("sleep", 1000), op("set", "a", { ok: "v" }), op("set", "b", { err: "e" }), op("sleep", 10), op("get", "b"), op("get", "a"), op("sleep", 90), op("get", "a")] })
    await addP("escape", { storeId: "a:b%c", success: "string", error: "errString", ops: [op("set", "k:1", { ok: "v" }), op("get", "k:1")] })
    await addP("remove-clear", { storeId: "rc", success: "string", error: "errString", ops: [op("raw", "other", "keep"), op("set", "a", { ok: "1" }), op("set", "b", { ok: "2" }), op("remove", "a"), op("get", "a"), op("clear"), op("get", "b")] })
    await addP("overwrite", { storeId: "o", success: "string", error: "errString", ops: [op("set", "a", { ok: "1" }), op("set", "a", { err: "2" }), op("get", "a")] })
    await addP("decode-raw", { storeId: "r", success: "number", error: "errString", ops: [op("raw", "r:a", "[{\"_tag\":\"Success\",\"value\":7},null]"), op("raw", "r:b", "[{\"_tag\":\"Success\",\"value\":7},5]"), op("raw", "r:c", "{}"), op("get", "a"), op("get", "b"), op("get", "c")] })
    await addP("zero-ttl-skips", { storeId: "z", success: "string", error: "errString", ttl: { ok: 0, err: -5 }, ops: [op("set", "a", { ok: "v" }), op("set", "b", { err: "e" }), op("get", "a"), op("get", "b")] })
    await addP("ttl-boundary-exact", { storeId: "tb", success: "string", error: "errString", ttl: { ok: 50, err: 50 }, ops: [op("sleep", 100), op("set", "a", { ok: "v" }), op("sleep", 49), op("get", "a"), op("sleep", 1), op("get", "a")] })
    await addP("ttl-overwrite-extends", { storeId: "te", success: "string", error: "errString", ttl: { ok: 100, err: 10 }, ops: [op("sleep", 100), op("set", "a", { ok: "v1" }), op("sleep", 80), op("set", "a", { ok: "v2" }), op("sleep", 50), op("get", "a"), op("sleep", 50), op("get", "a")] })
    await addP("escape-percent-colon", { storeId: "x%25:y:z%", success: "string", error: "errString", ops: [op("set", "k%1:2", { ok: "ok" }), op("get", "k%1:2"), op("remove", "k%1:2"), op("get", "k%1:2")] })
    await addP("empty-store-id", { storeId: "", success: "string", error: "errString", ops: [op("set", "k", { ok: "v" }), op("get", "k"), op("clear"), op("get", "k")] })
    await addP("struct-overwrite-fail-to-ok", { storeId: "so", success: "struct", error: "errStruct", ops: [op("set", "k", { err: { code: 500, msg: "err" } }), op("get", "k"), op("set", "k", { ok: { a: "ok", b: 42 } }), op("get", "k")] })
    await addP("array-unicode-escape", { storeId: "au", success: "array", error: "errString", ops: [op("set", "k", { ok: ["", "\n\t", "日本語", "\\"] }), op("get", "k")] })
    await addP("die-and-remove", { storeId: "dr", success: "string", error: "errString", ops: [op("set", "k", { die: "crash" }), op("get", "k"), op("remove", "k"), op("get", "k")] })
    await addP("remove-missing-idempotent", { storeId: "rm", success: "string", error: "errString", ops: [op("remove", "nope"), op("set", "a", { ok: "1" }), op("remove", "a"), op("remove", "a"), op("get", "a")] })
    await addP("clear-empty-and-reuse", { storeId: "ce", success: "string", error: "errString", ops: [op("clear"), op("set", "a", { ok: "1" }), op("clear"), op("set", "a", { ok: "2" }), op("get", "a")] })

    await addP("getMany-all-hit", { storeId: "gm1", success: "string", error: "errString", ops: [op("set", "a", { ok: "1" }), op("set", "b", { ok: "2" }), op("getMany", ["a", "b"])] })
    await addP("getMany-partial-hit", { storeId: "gm2", success: "string", error: "errString", ops: [op("set", "a", { ok: "1" }), op("getMany", ["a", "missing", "b"])] })
    await addP("getMany-empty", { storeId: "gm3", success: "string", error: "errString", ops: [op("set", "a", { ok: "1" }), op("getMany", [])] })
    await addP("getMany-duplicates", { storeId: "gm4", success: "string", error: "errString", ops: [op("set", "a", { ok: "1" }), op("getMany", ["a", "a", "z", "a"])] })
    await addP("getMany-mixed-exits", { storeId: "gm5", success: "string", error: "errString", ops: [op("set", "ok", { ok: "v" }), op("set", "er", { err: "e" }), op("set", "di", { die: "d" }), op("getMany", ["ok", "er", "di", "none"])] })
    await addP("getMany-with-ttl-expiry", { storeId: "gm6", success: "string", error: "errString", ttl: { ok: 100, err: 50 }, ops: [op("set", "a", { ok: "1" }), op("set", "e", { err: "x" }), op("sleep", 60), op("getMany", ["a", "e"]), op("sleep", 50), op("getMany", ["a", "e"])] })
    await addP("setMany-basic", { storeId: "sm1", success: "string", error: "errString", ops: [op("setMany", [["a", { ok: "1" }], ["b", { ok: "2" }]]), op("getMany", ["a", "b"])] })
    await addP("setMany-empty", { storeId: "sm2", success: "string", error: "errString", ops: [op("setMany", []), op("get", "a")] })
    await addP("setMany-overwrite", { storeId: "sm3", success: "string", error: "errString", ops: [op("set", "a", { ok: "old" }), op("setMany", [["a", { ok: "new" }], ["b", { err: "e" }]]), op("getMany", ["a", "b"])] })
    await addP("setMany-then-clear", { storeId: "sm4", success: "string", error: "errString", ops: [op("setMany", [["a", { ok: "1" }], ["b", { ok: "2" }]]), op("clear"), op("getMany", ["a", "b"])] })
    await addP("setMany-with-ttl", { storeId: "sm5", success: "string", error: "errString", ttl: { ok: 100, err: 40 }, ops: [op("setMany", [["a", { ok: "1" }], ["b", { err: "e" }]]), op("sleep", 50), op("getMany", ["a", "b"])] })
    await addP("ttl-boundary-minus-1", { storeId: "tb1", success: "string", error: "errString", ttl: { ok: 100, err: 100 }, ops: [op("set", "a", { ok: "1" }), op("sleep", 99), op("get", "a"), op("sleep", 1), op("get", "a")] })
    await addP("ttl-overwrite-extends-2", { storeId: "tb2", success: "string", error: "errString", ttl: { ok: 100, err: 100 }, ops: [op("set", "a", { ok: "1" }), op("sleep", 80), op("set", "a", { ok: "2" }), op("sleep", 80), op("get", "a"), op("sleep", 30), op("get", "a")] })
    await addP("ttl-remove-after-expiry", { storeId: "tb3", success: "string", error: "errString", ttl: { ok: 50, err: 50 }, ops: [op("set", "a", { ok: "1" }), op("sleep", 60), op("remove", "a"), op("get", "a")] })
    await addP("ttl-zero-ok", { storeId: "tb4", success: "string", error: "errString", ttl: { ok: 0, err: 100 }, ops: [op("set", "a", { ok: "1" }), op("get", "a"), op("set", "e", { err: "x" }), op("get", "e")] })
    await addP("int-and-bool-batch", { storeId: "ib1", success: "number", error: "errString", ops: [op("setMany", [["a", { ok: 0 }], ["b", { ok: -42 }], ["c", { ok: 999 }]]), op("getMany", ["a", "b", "c"])] })
    await addP("setMany-zero-and-neg-ttl-skips", { storeId: "smz", success: "string", error: "errString", ttl: { ok: 0, err: -10 }, ops: [op("setMany", [["a", { ok: "1" }], ["b", { err: "e" }]]), op("getMany", ["a", "b"])] })
    await addP("setMany-mixed-zero-pos-ttl", { storeId: "smm", success: "string", error: "errString", ttl: { ok: 100, err: 0 }, ops: [op("setMany", [["a", { ok: "1" }], ["b", { err: "e" }], ["c", { ok: "3" }]]), op("getMany", ["a", "b", "c"])] })
    await addP("setMany-mixed-neg-pos-ttl", { storeId: "smn", success: "string", error: "errString", ttl: { ok: -5, err: 100 }, ops: [op("setMany", [["a", { ok: "1" }], ["b", { err: "e" }]]), op("getMany", ["a", "b"])] })
    await addP("setMany-duplicate-keys-last-wins", { storeId: "smd", success: "string", error: "errString", ops: [op("setMany", [["a", { ok: "first" }], ["b", { ok: "mid" }], ["a", { ok: "second" }]]), op("getMany", ["a", "b"])] })
    await addP("set-zero-ttl-keeps-existing", { storeId: "szk", success: "string", error: "errString", ttl: { ok: 100, err: 0 }, ops: [op("set", "a", { ok: "keep" }), op("set", "a", { err: "skip" }), op("get", "a")] })
    await addP("set-neg-ttl-keeps-existing", { storeId: "snk", success: "string", error: "errString", ttl: { ok: 100, err: -50 }, ops: [op("set", "a", { ok: "keep" }), op("set", "a", { err: "skip" }), op("get", "a")] })
    await addP("getMany-all-missing", { storeId: "gmm", success: "string", error: "errString", ops: [op("getMany", ["x", "y", "z"])] })
    await addP("getMany-single-hit", { storeId: "gms", success: "string", error: "errString", ops: [op("set", "a", { ok: "only" }), op("getMany", ["a"])] })
    await addP("getMany-after-remove", { storeId: "gmr", success: "string", error: "errString", ops: [op("setMany", [["a", { ok: "1" }], ["b", { ok: "2" }], ["c", { ok: "3" }]]), op("remove", "b"), op("getMany", ["a", "b", "c"])] })
    await addP("getMany-exact-ttl-boundary", { storeId: "gmt", success: "string", error: "errString", ttl: { ok: 100, err: 50 }, ops: [op("setMany", [["a", { ok: "1" }], ["b", { err: "e" }]]), op("sleep", 49), op("getMany", ["a", "b"]), op("sleep", 1), op("getMany", ["a", "b"]), op("sleep", 50), op("getMany", ["a", "b"])] })
    await addP("number-special-floats", { storeId: "nf", success: "number", error: "errString", ops: [op("set", "z", { ok: 0 }), op("set", "s", { ok: 0.0001 }), op("set", "n", { ok: -999999.5 }), op("getMany", ["z", "s", "n"])] })
    await addP("struct-batch-mixed", { storeId: "sb", success: "struct", error: "errStruct", ops: [op("setMany", [["k1", { ok: { a: "", b: 0 } }], ["k2", { err: { code: 0, msg: "" } }], ["k3", { die: "oops" }]]), op("getMany", ["k1", "k2", "k3", "k4"])] })
    await addP("array-empty-and-nested", { storeId: "ae", success: "array", error: "errString", ops: [op("setMany", [["a", { ok: [] }], ["b", { ok: [""] }], ["c", { err: "bad" }]]), op("getMany", ["a", "b", "c"])] })
    await addP("escape-colon-only", { storeId: ":::", success: "string", error: "errString", ops: [op("set", ":", { ok: "v" }), op("get", ":"), op("clear"), op("get", ":")] })
    await addP("escape-percent-only", { storeId: "%%%", success: "string", error: "errString", ops: [op("set", "%", { ok: "v" }), op("get", "%"), op("remove", "%"), op("get", "%")] })
    await addP("clear-preserves-other-raw-prefix", { storeId: "app", success: "string", error: "errString", ops: [op("raw", "app2:k", "keep"), op("set", "k", { ok: "v" }), op("clear"), op("get", "k")] })
    await addP("ttl-die-uses-err-ttl", { storeId: "td", success: "string", error: "errString", ttl: { ok: 200, err: 50 }, ops: [op("set", "d", { die: "boom" }), op("sleep", 49), op("get", "d"), op("sleep", 1), op("get", "d")] })
    await addP("overwrite-ok-to-die-to-ok", { storeId: "odo", success: "string", error: "errString", ops: [op("set", "k", { ok: "1" }), op("set", "k", { die: "2" }), op("get", "k"), op("set", "k", { ok: "3" }), op("get", "k")] })
    await addP("empty-key-persistence", { storeId: "ek", success: "string", error: "errString", ops: [op("set", "", { ok: "empty-key" }), op("get", ""), op("getMany", ["", "x"]), op("remove", ""), op("get", "")] })
    await addP("unicode-store-and-key", { storeId: "商店:1", success: "string", error: "errString", ops: [op("set", "键:α", { ok: "值🚀" }), op("get", "键:α"), op("getMany", ["键:α"])] })

    // ---- PersistedCache -------------------------------------------------------
    const runCache = (spec) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const kv = yield* KeyValueStore.KeyValueStore
      const Req = requestClass({ success: "string", error: "errString" })
      const log = []
      const cache = yield* PersistedCache.make((req) => Effect.suspend(() => {
        log.push("lookup:" + req.id)
        return req.id.startsWith("e") ? Effect.fail("E" + req.id) : Effect.succeed("v-" + req.id)
      }), {
        storeId: "pc",
        timeToLive: (exit) => Duration.millis(Exit.isSuccess(exit) ? spec.ttl : spec.errTtl),
        inMemoryCapacity: spec.capacity,
        inMemoryTTL: () => Duration.millis(spec.memTtl)
      })
      const results = []
      for (const o of spec.ops) {
        const a = o.args ?? []
        switch (o.o) {
          case "get": results.push(exitJson(yield* Effect.exit(cache.get(new Req({ id: a[0] }))))); break
          case "invalidate": yield* cache.invalidate(new Req({ id: a[0] })); results.push(null); break
          case "sleep": yield* TestClock.adjust(Duration.millis(a[0])); results.push(null); break
          default: throw new Error("unknown cache op " + o.o)
        }
      }
      return { results, log, store: yield* dump(kv) }
    }).pipe(
      Effect.provide(Persistence.layerKvs.pipe(Layer.provideMerge(KeyValueStore.layerMemory))),
      Effect.provide(TestClock.layer())
    )))
    const addC = async (id, spec) => {
      let res
      try { res = await runCache(spec) } catch (e) { res = { raised: String(e) } }
      out.push({ id: "persistedCache/" + id, op: "persistedCache", in: spec, out: res })
    }
    await addC("basic", { capacity: 10, ttl: 1000, errTtl: 1000, memTtl: 100, ops: [op("get", "a"), op("get", "a"), op("get", "e1"), op("get", "e1"), op("sleep", 150), op("get", "a"), op("get", "e1")] })
    await addC("l2-expiry", { capacity: 10, ttl: 200, errTtl: 50, memTtl: 100, ops: [op("get", "a"), op("get", "e1"), op("sleep", 120), op("get", "a"), op("get", "e1"), op("sleep", 100), op("get", "a")] })
    await addC("invalidate", { capacity: 10, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("invalidate", "a"), op("get", "a"), op("invalidate", "zz")] })
    await addC("capacity", { capacity: 1, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("get", "b"), op("get", "a"), op("get", "b")] })
    await addC("zero-err-ttl", { capacity: 10, ttl: 500, errTtl: 0, memTtl: 100, ops: [op("get", "e1"), op("get", "e1"), op("get", "ok"), op("get", "ok")] })
    await addC("invalidate-then-l2-miss", { capacity: 10, ttl: 1000, errTtl: 1000, memTtl: 100, ops: [op("get", "a"), op("sleep", 150), op("invalidate", "a"), op("get", "a")] })
    await addC("capacity-2-evict-hits-l2", { capacity: 2, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("get", "b"), op("get", "c"), op("get", "a"), op("get", "b")] })
    await addC("error-invalidate-recompute", { capacity: 10, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "e1"), op("get", "e1"), op("invalidate", "e1"), op("get", "e1")] })
    await addC("lru-refresh-order", { capacity: 2, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("get", "b"), op("get", "a"), op("get", "c"), op("get", "a"), op("get", "b")] })
    await addC("mem-ttl-exact-boundary", { capacity: 10, ttl: 500, errTtl: 500, memTtl: 100, ops: [op("get", "a"), op("sleep", 99), op("get", "a"), op("sleep", 1), op("get", "a")] })
    await addC("l2-ttl-exact-boundary", { capacity: 10, ttl: 200, errTtl: 200, memTtl: 50, ops: [op("get", "a"), op("sleep", 199), op("get", "a"), op("sleep", 1), op("get", "a")] })
    await addC("err-ttl-shorter-than-mem", { capacity: 10, ttl: 500, errTtl: 50, memTtl: 200, ops: [op("get", "e1"), op("sleep", 60), op("get", "e1"), op("sleep", 150), op("get", "e1")] })
    await addC("err-ttl-longer-than-mem", { capacity: 10, ttl: 500, errTtl: 300, memTtl: 50, ops: [op("get", "e1"), op("sleep", 100), op("get", "e1"), op("sleep", 250), op("get", "e1")] })
    await addC("zero-l2-ttl", { capacity: 10, ttl: 0, errTtl: 0, memTtl: 100, ops: [op("get", "a"), op("get", "a"), op("sleep", 120), op("get", "a")] })
    await addC("zero-mem-ttl", { capacity: 10, ttl: 500, errTtl: 500, memTtl: 0, ops: [op("get", "a"), op("get", "a"), op("sleep", 10), op("get", "a")] })
    await addC("multi-keys-interleaved-invalidate", { capacity: 5, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("get", "b"), op("get", "c"), op("invalidate", "b"), op("get", "a"), op("get", "b"), op("get", "c")] })
    await addC("invalidate-twice-idempotent", { capacity: 5, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("invalidate", "a"), op("invalidate", "a"), op("get", "a")] })
    await addC("multiple-errors-isolated", { capacity: 10, ttl: 500, errTtl: 100, memTtl: 50, ops: [op("get", "e1"), op("get", "e2"), op("sleep", 60), op("get", "e1"), op("sleep", 50), op("get", "e2")] })
    await addC("recompute-refreshes-l2", { capacity: 10, ttl: 100, errTtl: 100, memTtl: 50, ops: [op("get", "a"), op("sleep", 110), op("get", "a"), op("sleep", 60), op("get", "a")] })
    await addC("capacity-3-evict", { capacity: 3, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("get", "b"), op("get", "c"), op("get", "d"), op("get", "a")] })
    await addC("negative-ttls", { capacity: 5, ttl: -10, errTtl: -10, memTtl: -10, ops: [op("get", "a"), op("get", "a"), op("get", "e1"), op("get", "e1")] })
    await addC("negative-l2-positive-mem", { capacity: 5, ttl: -10, errTtl: -10, memTtl: 100, ops: [op("get", "a"), op("get", "a"), op("sleep", 50), op("get", "a"), op("sleep", 60), op("get", "a")] })
    await addC("mem-longer-than-l2", { capacity: 5, ttl: 50, errTtl: 50, memTtl: 200, ops: [op("get", "a"), op("sleep", 60), op("get", "a"), op("sleep", 150), op("get", "a")] })
    await addC("l2-repopulates-l1", { capacity: 5, ttl: 300, errTtl: 300, memTtl: 50, ops: [op("get", "a"), op("sleep", 60), op("get", "a"), op("sleep", 30), op("get", "a"), op("sleep", 220), op("get", "a")] })
    await addC("invalidate-on-empty-cache", { capacity: 5, ttl: 500, errTtl: 500, memTtl: 100, ops: [op("invalidate", "a"), op("invalidate", "e1"), op("get", "a")] })
    await addC("invalidate-while-l1-expired-l2-alive", { capacity: 5, ttl: 500, errTtl: 500, memTtl: 50, ops: [op("get", "a"), op("sleep", 60), op("invalidate", "a"), op("get", "a")] })
    await addC("invalidate-after-l2-expired", { capacity: 5, ttl: 100, errTtl: 100, memTtl: 50, ops: [op("get", "a"), op("sleep", 120), op("invalidate", "a"), op("get", "a")] })
    await addC("capacity-1-error-and-ok", { capacity: 1, ttl: 500, errTtl: 500, memTtl: 500, ops: [op("get", "a"), op("get", "e1"), op("get", "a"), op("get", "e1")] })
    await addC("capacity-2-error-eviction", { capacity: 2, ttl: 500, errTtl: 500, memTtl: 500, ops: [op("get", "e1"), op("get", "e2"), op("get", "a"), op("get", "e1"), op("get", "e2")] })
    await addC("capacity-2-invalidate-frees-slot", { capacity: 2, ttl: 500, errTtl: 500, memTtl: 500, ops: [op("get", "a"), op("get", "b"), op("invalidate", "a"), op("get", "c"), op("get", "b"), op("get", "a")] })
    await addC("err-zero-l2-positive-mem", { capacity: 5, ttl: 500, errTtl: 0, memTtl: 100, ops: [op("get", "e1"), op("sleep", 50), op("get", "e1"), op("sleep", 60), op("get", "e1")] })
    await addC("ok-zero-l2-positive-err-l2", { capacity: 5, ttl: 0, errTtl: 500, memTtl: 50, ops: [op("get", "a"), op("get", "e1"), op("sleep", 60), op("get", "a"), op("get", "e1")] })
    await addC("mem-ttl-boundary-error", { capacity: 5, ttl: 500, errTtl: 500, memTtl: 100, ops: [op("get", "e1"), op("sleep", 99), op("get", "e1"), op("sleep", 1), op("get", "e1")] })
    await addC("l2-ttl-boundary-error", { capacity: 5, ttl: 500, errTtl: 100, memTtl: 50, ops: [op("get", "e1"), op("sleep", 99), op("get", "e1"), op("sleep", 1), op("get", "e1")] })
    await addC("recompute-after-invalidate-refreshes-ttl", { capacity: 5, ttl: 100, errTtl: 100, memTtl: 50, ops: [op("get", "a"), op("sleep", 80), op("invalidate", "a"), op("get", "a"), op("sleep", 40), op("get", "a"), op("sleep", 70), op("get", "a")] })
    await addC("many-keys-lru-4", { capacity: 3, ttl: 1000, errTtl: 1000, memTtl: 1000, ops: [op("get", "a"), op("get", "b"), op("get", "c"), op("get", "a"), op("get", "d"), op("get", "b"), op("get", "c"), op("get", "a")] })
    await addC("empty-key-cache", { capacity: 5, ttl: 500, errTtl: 500, memTtl: 100, ops: [op("get", ""), op("get", ""), op("invalidate", ""), op("get", "")] })
    await addC("unicode-key-cache", { capacity: 5, ttl: 500, errTtl: 500, memTtl: 100, ops: [op("get", "键:1"), op("get", "键:1"), op("sleep", 120), op("get", "键:1")] })
    await addC("zero-all-ttls", { capacity: 5, ttl: 0, errTtl: 0, memTtl: 0, ops: [op("get", "a"), op("get", "a"), op("get", "e1"), op("get", "e1")] })
    await addC("interleaved-sleep-two-keys", { capacity: 5, ttl: 100, errTtl: 100, memTtl: 50, ops: [op("get", "a"), op("sleep", 40), op("get", "b"), op("sleep", 20), op("get", "a"), op("get", "b"), op("sleep", 50), op("get", "a"), op("get", "b")] })

    // ---- PersistedQueue (memory store) --------------------------------------
    // Scripted offer / take sessions over Effect 4.2.0's in-memory
    // PersistedQueueStore with TestClock. Every offer uses a custom id so ids are
    // deterministic. Handlers: "ok" succeeds, "fail" fails, "die" dies, "hold"
    // waits until released (interruptible), "holdOk" / "holdFail" wait
    // uninterruptibly and then succeed / fail. Each result is the operation's
    // exit ({ok} / {err} / {die} / {interrupted}); "done" reports whether a
    // forked take has finished, and "log" lists handler calls [value, id, attempts].
    const Fiber = await load("Fiber")
    const Deferred = await load("Deferred")
    const PersistedQueue = await load("persistence/PersistedQueue")
    const pqExit = (exit) => {
      if (exit === undefined) return null
      if (Exit.isSuccess(exit)) return { ok: exit.value ?? null }
      if (Cause.hasInterruptsOnly(exit.cause)) return { interrupted: true }
      const r = exit.cause.reasons.find((x) => x._tag !== "Interrupt") ?? exit.cause.reasons[0]
      return r._tag === "Fail" ? { err: r.error } : r._tag === "Die" ? { die: String(r.defect) } : { interrupted: true }
    }
    const runQueue = (spec) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const factory = yield* PersistedQueue.makeFactory
      const options = { name: "oracle", schema: Schema.String }
      if (spec.maxAttempts !== undefined) options.maxAttempts = spec.maxAttempts
      const q = yield* factory.make(options)
      const log = []
      const fibers = new Map()
      const gates = new Map()
      const settle = Effect.forEach(Array.from({ length: 30 }), () => Effect.yieldNow, { discard: true })
      const gateOf = (fid) => Effect.gen(function*() {
        if (!gates.has(fid)) gates.set(fid, yield* Deferred.make())
        return gates.get(fid)
      })
      const handler = (mode, fid) => (value, meta) => Effect.suspend(() => {
        log.push([value, meta.id, meta.attempts])
        switch (mode) {
          case "ok": return Effect.succeed("ok:" + value)
          case "fail": return Effect.fail("E:" + value)
          case "die": return Effect.die("D:" + value)
          case "hold": return Effect.flatMap(gateOf(fid), Deferred.await).pipe(Effect.as("ok:" + value))
          case "holdOk": return Effect.flatMap(gateOf(fid), Deferred.await).pipe(Effect.as("ok:" + value), Effect.uninterruptible)
          case "holdFail": return Effect.flatMap(gateOf(fid), Deferred.await).pipe(Effect.andThen(Effect.fail("E:" + value)), Effect.uninterruptible)
        }
        throw new Error("unknown handler " + mode)
      })
      const results = []
      for (const s of spec.steps) {
        const [o, ...a] = s
        switch (o) {
          case "offer": {
            const opts = { id: a[1] }
            if (a[2] !== undefined && a[2] !== null) opts.delay = Duration.millis(a[2])
            if (a[3] !== undefined) opts.deduplicate = a[3]
            results.push(pqExit(yield* Effect.exit(q.offer(a[0], opts))))
            break
          }
          case "take": results.push(pqExit(yield* Effect.exit(q.take(handler(a[0], "main"))))); break
          case "forkTake": {
            gates.delete(a[0])
            fibers.set(a[0], yield* Effect.forkChild(q.take(handler(a[1], a[0]))))
            yield* settle
            results.push(null)
            break
          }
          case "settle": yield* settle; results.push(null); break
          // interrupt without awaiting the target (an uninterruptible handler finishes later)
          case "interrupt": yield* Effect.forkChild(Fiber.interrupt(fibers.get(a[0]))); yield* settle; results.push(null); break
          case "join": results.push(pqExit(yield* Effect.exit(Fiber.join(fibers.get(a[0]))))); break
          case "done": results.push(fibers.get(a[0]).pollUnsafe() !== undefined); break
          case "release": {
            const g = yield* gateOf(a[0])
            yield* Deferred.succeed(g, undefined)
            yield* settle
            results.push(null)
            break
          }
          case "sleep": yield* TestClock.adjust(Duration.millis(a[0])); yield* settle; results.push(null); break
          default: throw new Error("unknown queue step " + o)
        }
      }
      return { results, log }
    }).pipe(
      Effect.provide(Layer.provideMerge(PersistedQueue.layer, PersistedQueue.layerStoreMemory)),
      Effect.provide(TestClock.layer())
    )))
    const addQ = async (id, spec) => {
      let res
      try { res = await runQueue(spec) } catch (e) { res = { raised: String(e) } }
      out.push({ id: "persistedQueue/" + id, op: "persistedQueue", in: spec, out: res })
    }
    const off = (v, id, delay, dedup) => {
      const s = ["offer", v, id]
      if (delay !== undefined || dedup !== undefined) s.push(delay ?? null)
      if (dedup !== undefined) s.push(dedup)
      return s
    }
    const m3 = { maxAttempts: 3 }
    // offer: FIFO order, id deduplication
    await addQ("offer-fifo", { ...m3, steps: [off("a", "a"), off("b", "b"), off("c", "c"), ["take", "ok"], ["take", "ok"], ["take", "ok"]] })
    await addQ("offer-duplicate-id-pending", { ...m3, steps: [off("a", "x"), off("a2", "x"), off("b", "y"), ["take", "ok"], ["take", "ok"]] })
    await addQ("offer-duplicate-id-inflight", { ...m3, steps: [off("a", "x"), ["forkTake", "t1", "hold"], off("a2", "x"), ["release", "t1"], ["join", "t1"], ["forkTake", "t2", "ok"], ["settle"], ["done", "t2"], ["interrupt", "t2"]] })
    await addQ("offer-duplicate-id-completed", { ...m3, steps: [off("a", "x"), ["take", "ok"], off("a2", "x"), ["forkTake", "t1", "ok"], ["settle"], ["done", "t1"], ["interrupt", "t1"]] })
    await addQ("offer-until-executed-completed", { ...m3, steps: [off("a", "x"), ["take", "ok"], off("a2", "x", null, "untilExecuted"), ["take", "ok"], off("a3", "x", null, "untilRemoved"), ["forkTake", "t1", "ok"], ["settle"], ["done", "t1"], ["interrupt", "t1"]] })
    await addQ("offer-until-executed-pending", { ...m3, steps: [off("a", "x"), off("b", "y"), off("a2", "x", null, "untilExecuted"), ["take", "ok"], ["take", "ok"]] })
    await addQ("offer-until-executed-after-failure", { ...m3, steps: [off("a", "x"), ["take", "fail"], ["sleep", 1000], ["take", "fail"], ["sleep", 2000], ["take", "fail"], off("a2", "x"), off("a3", "x", null, "untilExecuted"), ["take", "ok"]] })
    await addQ("offer-until-executed-reorders-behind", { ...m3, steps: [off("a", "x"), ["take", "ok"], off("b", "y"), off("a2", "x", null, "untilExecuted"), ["take", "ok"], ["take", "ok"]] })
    // offer delay
    await addQ("offer-delay-visibility", { ...m3, steps: [off("a", "a", 500), ["forkTake", "t1", "ok"], ["sleep", 499], ["done", "t1"], ["sleep", 1], ["done", "t1"], ["join", "t1"]] })
    await addQ("offer-delay-skipped-by-ready", { ...m3, steps: [off("a", "a", 500), off("b", "b"), ["take", "ok"], ["sleep", 500], ["take", "ok"]] })
    await addQ("offer-delay-order-among-delayed", { ...m3, steps: [off("a", "a", 300), off("b", "b", 100), off("c", "c", 200), ["sleep", 300], ["take", "ok"], ["take", "ok"], ["take", "ok"]] })
    await addQ("offer-delay-zero-or-negative", { ...m3, steps: [off("a", "a", 0), off("b", "b", -5), ["take", "ok"], ["take", "ok"]] })
    await addQ("offer-duplicate-ignores-delay", { ...m3, steps: [off("a", "a"), off("a2", "a", 5000), ["take", "ok"]] })
    await addQ("offer-delay-duplicate-later-plain", { ...m3, steps: [off("a", "a", 500), off("a2", "a"), ["forkTake", "t1", "ok"], ["done", "t1"], ["sleep", 500], ["done", "t1"], ["join", "t1"]] })
    // multiple producers / consumers
    await addQ("multi-consumers-fifo", { ...m3, steps: [["forkTake", "t1", "hold"], ["forkTake", "t2", "hold"], ["forkTake", "t3", "hold"], off("a", "a"), off("b", "b"), off("c", "c"), ["settle"], ["release", "t2"], ["join", "t2"], ["release", "t1"], ["join", "t1"], ["release", "t3"], ["join", "t3"]] })
    await addQ("multi-consumers-parked-then-offers", { ...m3, steps: [["forkTake", "t1", "ok"], ["forkTake", "t2", "ok"], ["done", "t1"], ["done", "t2"], off("a", "a"), ["done", "t1"], ["done", "t2"], off("b", "b"), ["join", "t1"], ["join", "t2"]] })
    await addQ("multi-producers-interleaved", { ...m3, steps: [off("p1-a", "p1a"), ["forkTake", "t1", "hold"], off("p2-a", "p2a"), off("p1-b", "p1b"), ["release", "t1"], ["join", "t1"], ["take", "ok"], ["take", "ok"]] })
    await addQ("concurrent-holds-distinct-items", { ...m3, steps: [off("a", "a"), off("b", "b"), ["forkTake", "t1", "hold"], ["forkTake", "t2", "hold"], ["forkTake", "t3", "ok"], ["done", "t3"], ["interrupt", "t3"], ["release", "t1"], ["release", "t2"], ["join", "t1"], ["join", "t2"]] })
    // take(f) lifecycle: failure retries with delay up to maxAttempts
    await addQ("fail-retry-delay", { ...m3, steps: [off("a", "a"), ["take", "fail"], ["forkTake", "t1", "ok"], ["sleep", 999], ["done", "t1"], ["sleep", 1], ["done", "t1"], ["join", "t1"]] })
    await addQ("fail-retry-second-delay", { ...m3, steps: [off("a", "a"), ["take", "fail"], ["sleep", 1000], ["take", "fail"], ["forkTake", "t1", "ok"], ["sleep", 1999], ["done", "t1"], ["sleep", 1], ["done", "t1"], ["join", "t1"]] })
    await addQ("fail-exhausts-max-attempts", { ...m3, steps: [off("a", "a"), ["take", "fail"], ["sleep", 1000], ["take", "fail"], ["sleep", 2000], ["take", "fail"], off("b", "b"), ["take", "ok"], ["forkTake", "t1", "ok"], ["settle"], ["done", "t1"], ["interrupt", "t1"]] })
    await addQ("fail-max-attempts-1", { maxAttempts: 1, steps: [off("a", "a"), ["take", "fail"], off("b", "b"), ["take", "ok"], ["forkTake", "t1", "ok"], ["settle"], ["done", "t1"], ["interrupt", "t1"]] })
    await addQ("fail-then-success-on-retry", { ...m3, steps: [off("a", "a"), ["take", "fail"], ["sleep", 1000], ["take", "ok"], off("a2", "a"), ["forkTake", "t1", "ok"], ["settle"], ["done", "t1"], ["interrupt", "t1"]] })
    await addQ("die-retries-like-failure", { ...m3, steps: [off("a", "a"), ["take", "die"], ["forkTake", "t1", "ok"], ["done", "t1"], ["sleep", 1000], ["done", "t1"], ["join", "t1"]] })
    await addQ("fail-retry-behind-other-items", { ...m3, steps: [off("a", "a"), off("b", "b"), ["take", "fail"], ["take", "ok"], ["sleep", 1000], ["take", "ok"]] })
    // interruption releases without counting an attempt
    await addQ("interrupt-handler-no-attempt", { ...m3, steps: [off("a", "a"), ["forkTake", "t1", "hold"], ["interrupt", "t1"], ["join", "t1"], ["take", "ok"]] })
    await addQ("interrupt-repeated-never-exhausts", { maxAttempts: 1, steps: [off("a", "a"), ["forkTake", "t1", "hold"], ["interrupt", "t1"], ["forkTake", "t2", "hold"], ["interrupt", "t2"], ["forkTake", "t3", "hold"], ["interrupt", "t3"], ["take", "ok"]] })
    await addQ("interrupt-after-failed-attempt", { maxAttempts: 2, steps: [off("a", "a"), ["take", "fail"], ["sleep", 1000], ["forkTake", "t1", "hold"], ["interrupt", "t1"], ["take", "fail"], off("b", "b"), ["take", "ok"]] })
    await addQ("interrupt-parked-taker", { ...m3, steps: [["forkTake", "t1", "ok"], ["interrupt", "t1"], ["join", "t1"], off("a", "a"), ["take", "ok"]] })
    await addQ("interrupt-wakes-other-parked-taker", { ...m3, steps: [off("a", "a"), ["forkTake", "t1", "hold"], ["forkTake", "t2", "ok"], ["done", "t2"], ["interrupt", "t1"], ["done", "t2"], ["join", "t2"]] })
    await addQ("interrupt-uninterruptible-handler-succeeds", { ...m3, steps: [off("a", "a"), ["forkTake", "t1", "holdOk"], ["interrupt", "t1"], ["done", "t1"], ["release", "t1"], ["join", "t1"], off("a2", "a"), ["forkTake", "t2", "ok"], ["settle"], ["done", "t2"], ["interrupt", "t2"]] })
    await addQ("interrupt-requeued-behind-pending", { ...m3, steps: [off("a", "a"), ["forkTake", "t1", "hold"], off("b", "b"), ["interrupt", "t1"], ["take", "ok"], ["take", "ok"]] })
    // blocking takes and inspection
    await addQ("take-blocks-until-offer", { ...m3, steps: [["forkTake", "t1", "ok"], ["done", "t1"], ["settle"], ["done", "t1"], off("a", "a"), ["done", "t1"], ["join", "t1"]] })
    await addQ("take-blocks-until-retry-visible", { ...m3, steps: [off("a", "a"), ["take", "fail"], ["forkTake", "t1", "fail"], ["done", "t1"], ["sleep", 1000], ["done", "t1"], ["join", "t1"]] })
    await addQ("completed-item-not-redelivered", { ...m3, steps: [off("a", "a"), ["take", "ok"], ["forkTake", "t1", "ok"], ["settle"], ["done", "t1"], off("b", "b"), ["done", "t1"], ["join", "t1"]] })
    await addQ("max-attempts-2-exhaust", { maxAttempts: 2, steps: [off("a", "a"), ["take", "fail"], ["sleep", 1000], ["take", "fail"], off("b", "b"), ["take", "ok"]] })
    await addQ("max-attempts-4-third-backoff", { maxAttempts: 4, steps: [off("a", "a"), ["take", "fail"], ["sleep", 1000], ["take", "fail"], ["sleep", 2000], ["take", "fail"], ["forkTake", "t1", "ok"], ["sleep", 3999], ["done", "t1"], ["sleep", 1], ["done", "t1"], ["join", "t1"]] })
    await addQ("die-exhausts-max-attempts", { maxAttempts: 2, steps: [off("a", "a"), ["take", "die"], ["sleep", 1000], ["take", "die"], off("b", "b"), ["take", "ok"]] })
    await addQ("fail-die-ok-sequence", { ...m3, steps: [off("a", "a"), ["take", "fail"], ["sleep", 1000], ["take", "die"], ["sleep", 2000], ["take", "ok"]] })
    await addQ("interrupt-uninterruptible-handler-fails", { ...m3, steps: [off("a", "a"), ["forkTake", "t1", "holdFail"], ["interrupt", "t1"], ["done", "t1"], ["release", "t1"], ["join", "t1"], ["sleep", 1000], ["take", "ok"]] })
    await addQ("equal-delay-fifo-order", { ...m3, steps: [off("a", "a", 200), off("b", "b", 200), off("c", "c", 200), ["sleep", 200], ["take", "ok"], ["take", "ok"], ["take", "ok"]] })
    await addQ("delayed-then-until-executed-after-ok", { ...m3, steps: [off("a", "a", 100), ["sleep", 100], ["take", "ok"], off("a2", "a", 50, "untilExecuted"), ["forkTake", "t1", "ok"], ["sleep", 49], ["done", "t1"], ["sleep", 1], ["done", "t1"], ["join", "t1"]] })
    await addQ("until-removed-while-inflight", { ...m3, steps: [off("a", "a"), ["forkTake", "t1", "hold"], off("a2", "a", null, "untilRemoved"), ["release", "t1"], ["join", "t1"], off("b", "b"), ["take", "ok"]] })
    await addQ("until-executed-while-inflight", { ...m3, steps: [off("a", "a"), ["forkTake", "t1", "hold"], off("a2", "a", null, "untilExecuted"), ["release", "t1"], ["join", "t1"], off("b", "b"), ["take", "ok"]] })
    await addQ("parked-middle-taker-interrupted", { ...m3, steps: [["forkTake", "t1", "ok"], ["forkTake", "t2", "ok"], ["forkTake", "t3", "ok"], ["interrupt", "t2"], ["join", "t2"], off("a", "a"), off("b", "b"), ["join", "t1"], ["join", "t3"]] })
    await addQ("two-failing-items-interleaved-backoff", { ...m3, steps: [off("a", "a"), off("b", "b"), ["take", "fail"], ["sleep", 500], ["take", "fail"], ["sleep", 500], ["take", "ok"], ["sleep", 500], ["take", "ok"]] })
    await addQ("delayed-item-fails-then-retries", { ...m3, steps: [off("a", "a", 300), ["sleep", 300], ["take", "fail"], ["forkTake", "t1", "ok"], ["sleep", 999], ["done", "t1"], ["sleep", 1], ["done", "t1"], ["join", "t1"]] })
    await addQ("offer-empty-string-value", { ...m3, steps: [off("", "e1"), off("x", "e2"), ["take", "ok"], ["take", "ok"]] })
    await addQ("offer-unicode-value-and-id", { ...m3, steps: [off("消息🚀", "id:α"), ["take", "ok"]] })
    await addQ("multiple-delayed-partial-wake", { ...m3, steps: [off("a", "a", 100), off("b", "b", 500), ["sleep", 100], ["take", "ok"], ["forkTake", "t1", "ok"], ["sleep", 399], ["done", "t1"], ["sleep", 1], ["done", "t1"], ["join", "t1"]] })
    await addQ("interrupt-two-inflight-preserves-items", { ...m3, steps: [off("a", "a"), off("b", "b"), ["forkTake", "t1", "hold"], ["forkTake", "t2", "hold"], ["interrupt", "t1"], ["interrupt", "t2"], ["join", "t1"], ["join", "t2"], ["take", "ok"], ["take", "ok"]] })
    await addQ("fail-and-new-offer-ordering", { ...m3, steps: [off("a", "a"), ["take", "fail"], ["sleep", 500], off("b", "b"), ["take", "ok"], ["sleep", 500], ["take", "ok"]] })
    await addQ("until-executed-repeated-reuse", { ...m3, steps: [off("v1", "k"), ["take", "ok"], off("v2", "k", null, "untilExecuted"), ["take", "ok"], off("v3", "k", null, "untilExecuted"), ["take", "ok"]] })
    await addQ("parked-takers-all-interrupted-then-offer", { ...m3, steps: [["forkTake", "t1", "ok"], ["forkTake", "t2", "ok"], ["interrupt", "t1"], ["interrupt", "t2"], ["join", "t1"], ["join", "t2"], off("a", "a"), ["take", "ok"]] })
    await addQ("reoffer-failed-exhausted-until-removed-ignored", { maxAttempts: 1, steps: [off("a", "a"), ["take", "fail"], off("a2", "a", null, "untilRemoved"), off("b", "b"), ["take", "ok"]] })

    return out
  }
}
