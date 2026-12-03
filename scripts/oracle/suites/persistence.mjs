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
      "prefix-clear": [op("set", "x", "1"), pre("p:", "set", "y", "2"), pre("p:", "clear"), op("keys")]
    }
    for (const [id, ops] of Object.entries(kvCases)) out.push({ id: "kv/" + id, op: "kv", in: { ops }, out: await runKv(ops) })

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
    return out
  }
}
