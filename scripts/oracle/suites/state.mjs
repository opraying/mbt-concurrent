// State: Effect 4.2.0's Ref / SynchronizedRef / SubscriptionRef operation
// scripts and Cache / ScopedCache behaviour (capacity eviction, TTL on the
// TestClock, failure caching, invalidation, refresh, singleflight leader
// cancel, refresh/get races, scoped resource lifetimes). The MoonBit side replays the scripts in
// State/oracle_state_test.mbt (SynchronizedRef lives in the Async package).

export const suite = {
  name: "state",
  pkg: "State",
  async cases({ load, rng }) {
    const Effect = await load("Effect")
    const Option = await load("Option")
    const Exit = await load("Exit")
    const Scope = await load("Scope")
    const PubSub = await load("PubSub")
    const Duration = await load("Duration")
    const Ref = await load("Ref")
    const SynchronizedRef = await load("SynchronizedRef")
    const SubscriptionRef = await load("SubscriptionRef")
    const Cache = await load("Cache")
    const Deferred = await load("Deferred")
    const Fiber = await load("Fiber")
    const ScopedCache = await load("ScopedCache")
    const TestClock = await load("testing/TestClock")
    const out = []

    // ---- refs -------------------------------------------------------------
    const mods = { Ref, synchronized: SynchronizedRef, subscription: SubscriptionRef }
    const even = (x) => x % 2 === 0
    const refOp = (M, r, o) => {
      const a = o.args ?? []
      switch (o.o) {
        case "get": return M.get(r)
        case "set": return Effect.as(M.set(r, a[0]), null)
        case "getAndSet": return M.getAndSet(r, a[0])
        case "setAndGet": return M.setAndGet(r, a[0])
        case "getAndUpdate": return M.getAndUpdate(r, (x) => x + a[0])
        case "getAndUpdateSome": return M.getAndUpdateSome(r, (x) => (even(x) ? Option.some(x + a[0]) : Option.none()))
        case "update": return Effect.as(M.update(r, (x) => x + a[0]), null)
        case "updateAndGet": return M.updateAndGet(r, (x) => x * a[0])
        case "updateSome": return Effect.as(M.updateSome(r, (x) => (even(x) ? Option.some(x + a[0]) : Option.none())), null)
        case "updateSomeAndGet": return M.updateSomeAndGet(r, (x) => (even(x) ? Option.some(x + a[0]) : Option.none()))
        case "modify": return M.modify(r, (x) => [x * 10, x + a[0]])
        case "modifySome": return M.modifySome(r, (x) => [x * 10, even(x) ? Option.some(x + a[0]) : Option.none()])
      }
      throw new Error("unknown ref op " + o.o)
    }
    const runRef = (kind, init, ops, subscribeAt) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const M = mods[kind]
      const r = yield* M.make(init)
      const results = []
      const subs = []
      for (let i = 0; i <= ops.length; i++) {
        if (kind === "subscription" && subscribeAt.includes(i)) subs.push(yield* PubSub.subscribe(r.pubsub))
        if (i < ops.length) results.push(yield* refOp(M, r, ops[i]))
      }
      const res = { results, final: yield* M.get(r) }
      if (kind === "subscription") {
        res.seen = []
        for (const s of subs) res.seen.push(Array.from(yield* PubSub.takeAll(s)))
      }
      return res
    })))
    const op = (o, ...args) => (args.length ? { o, args } : { o })
    const allOps = [op("get"), op("set", 4), op("getAndSet", 6), op("setAndGet", 3), op("getAndUpdate", 2), op("getAndUpdateSome", 1), op("update", 5), op("updateAndGet", 2), op("updateSome", 1), op("updateSomeAndGet", 3), op("modify", 1), op("modifySome", 2), op("get")]
    for (const kind of ["Ref", "synchronized", "subscription"]) {
      const k = kind === "Ref" ? "ref" : kind
      out.push({ id: k + "/all-ops", op: "ref", in: { kind: k, init: 1, ops: allOps, subscribeAt: [0, 5, 13] }, out: await runRef(kind, 1, allOps, [0, 5, 13]) })
      const r = rng(k.length * 101)
      for (let n = 0; n < 8; n++) {
        const ops = Array.from({ length: 3 + Math.floor(r() * 6) }, () => {
          const t = allOps[Math.floor(r() * allOps.length)]
          return t.args ? op(t.o, Math.floor(r() * 7) - 2) : op(t.o)
        })
        const init = Math.floor(r() * 6)
        const subscribeAt = [0, Math.floor(r() * (ops.length + 1))]
        out.push({ id: k + "/sampled-" + n, op: "ref", in: { kind: k, init, ops, subscribeAt }, out: await runRef(kind, init, ops, subscribeAt) })
      }
    }

    // ---- Cache / ScopedCache ---------------------------------------------
    // Keys are strings; the lookup of key k (n-th call overall) succeeds with
    // k + ":" + n, or fails with "E" + k when k starts with "e". ttl: a fixed
    // milliseconds TTL, or {ok, err} for makeWith (per-exit TTLs).
    const exitJson = (exit) => (Exit.isSuccess(exit) ? { ok: exit.value } : Exit.hasFails(exit) ? { err: exit.cause.reasons.find((r) => r._tag === "Fail").error } : { die: true })
    // getOption fails with the cached error; getSuccess gives none for it.
    const optExit = (exit) => (Exit.isSuccess(exit) ? Option.getOrNull(exit.value) : exitJson(exit))
    const runCache = (spec) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const log = []
      let calls = 0
      const scoped = spec.scoped === true
      const lookup = (key) => Effect.suspend(() => {
        const n = ++calls
        log.push("lookup:" + key)
        if (key.startsWith("e")) return Effect.fail("E" + key)
        const v = key + ":" + n
        if (!scoped) return Effect.succeed(v)
        return Effect.acquireRelease(Effect.sync(() => { log.push("acquire:" + v); return v }), () => Effect.sync(() => log.push("release:" + v)))
      })
      const M = scoped ? ScopedCache : Cache
      const ttl = spec.ttl
      const ttlOf = (exit) => Duration.millis(Exit.isSuccess(exit) ? ttl.ok : ttl.err)
      const cache = typeof ttl === "object" && ttl !== null
        ? yield* (scoped
          ? ScopedCache.makeWith({ lookup, capacity: spec.capacity, timeToLive: ttlOf })
          : Cache.makeWith(lookup, { capacity: spec.capacity, timeToLive: ttlOf }))
        : yield* M.make({ lookup, capacity: spec.capacity, ...(ttl === undefined ? {} : { timeToLive: Duration.millis(ttl) }) })
      const results = []
      for (const o of spec.ops) {
        const a = o.args ?? []
        let r
        switch (o.o) {
          case "get": r = exitJson(yield* Effect.exit(M.get(cache, a[0]))); break
          case "getOption": r = optExit(yield* Effect.exit(M.getOption(cache, a[0]))); break
          case "getSuccess": r = optExit(yield* Effect.exit(M.getSuccess(cache, a[0]))); break
          case "set": yield* M.set(cache, a[0], a[1]); r = null; break
          case "has": r = yield* M.has(cache, a[0]); break
          case "invalidate": yield* M.invalidate(cache, a[0]); r = null; break
          case "invalidateWhen": r = yield* M.invalidateWhen(cache, a[0], (v) => v.endsWith(a[1])); break
          case "refresh": r = exitJson(yield* Effect.exit(M.refresh(cache, a[0]))); break
          case "invalidateAll": yield* M.invalidateAll(cache); r = null; break
          case "size": r = yield* M.size(cache); break
          case "keys": r = Array.from(yield* M.keys(cache)).sort(); break
          case "values": r = Array.from(yield* M.values(cache)).sort(); break
          case "entries": r = Array.from(yield* M.entries(cache)).sort(); break
          case "sleep": yield* TestClock.adjust(Duration.millis(a[0])); r = null; break
          default: throw new Error("unknown cache op " + o.o)
        }
        results.push(r)
      }
      return { results, log }
    }).pipe(Effect.provide(TestClock.layer()))))
    const addCache = async (id, spec) => {
      let res
      try { res = await runCache(spec) } catch (e) { res = { raised: String(e) } }
      out.push({ id: (spec.scoped ? "scopedCache/" : "cache/") + id, op: "cache", in: spec, out: res })
    }
    for (const scoped of [false, true]) {
      const s = scoped ? { scoped: true } : {}
      await addCache("basic", { ...s, capacity: 10, ops: [op("get", "a"), op("get", "a"), op("getOption", "b"), op("has", "a"), op("has", "b"), op("get", "b"), op("size"), op("keys"), op("values"), op("entries")] })
      await addCache("failures", { ...s, capacity: 10, ops: [op("get", "e1"), op("get", "e1"), op("has", "e1"), op("getOption", "e1"), op("getSuccess", "e1"), op("size"), op("invalidate", "e1"), op("get", "e1"), op("keys")] })
      await addCache("capacity", { ...s, capacity: 2, ops: [op("get", "a"), op("get", "b"), op("get", "a"), op("get", "c"), op("has", "a"), op("has", "b"), op("has", "c"), op("size"), op("get", "b"), op("keys")] })
      await addCache("capacity-set", { ...s, capacity: 2, ops: [op("set", "a", "A"), op("set", "b", "B"), op("set", "c", "C"), op("keys"), op("get", "a"), op("keys"), op("getOption", "c")] })
      await addCache("ttl", { ...s, capacity: 10, ttl: 100, ops: [op("get", "a"), op("sleep", 50), op("get", "a"), op("has", "a"), op("sleep", 50), op("has", "a"), op("getOption", "a"), op("get", "a"), op("sleep", 99), op("getSuccess", "a"), op("size")] })
      await addCache("ttl-set", { ...s, capacity: 10, ttl: 100, ops: [op("set", "a", "A"), op("sleep", 60), op("get", "a"), op("sleep", 60), op("get", "a"), op("keys"), op("size")] })
      await addCache("ttl-zero", { ...s, capacity: 10, ttl: 0, ops: [op("get", "a"), op("get", "a"), op("has", "a"), op("size")] })
      await addCache("ttl-exit", { ...s, capacity: 10, ttl: { ok: 1000, err: 10 }, ops: [op("get", "a"), op("get", "e1"), op("sleep", 20), op("has", "a"), op("has", "e1"), op("get", "e1"), op("sleep", 1000), op("has", "a"), op("size")] })
      await addCache("invalidate", { ...s, capacity: 10, ops: [op("get", "a"), op("get", "b"), op("get", "c"), op("invalidate", "b"), op("invalidate", "zz"), op("keys"), op("invalidateWhen", "a", ":1"), op("invalidateWhen", "c", ":1"), op("keys"), op("invalidateAll"), op("size"), op("get", "a")] })
      await addCache("refresh", { ...s, capacity: 10, ops: [op("get", "a"), op("refresh", "a"), op("get", "a"), op("refresh", "b"), op("getOption", "b"), op("refresh", "e1"), op("has", "e1"), op("keys")] })
      await addCache("set-override", { ...s, capacity: 10, ops: [op("get", "a"), op("set", "a", "X"), op("get", "a"), op("getOption", "a"), op("set", "e1", "Y"), op("get", "e1"), op("values")] })
      const r = rng(scoped ? 77 : 66)
      const keys = ["a", "b", "c", "d", "e1"]
      const gens = [() => op("get", keys[Math.floor(r() * keys.length)]), () => op("getOption", keys[Math.floor(r() * keys.length)]), () => op("has", keys[Math.floor(r() * keys.length)]), () => op("set", keys[Math.floor(r() * 4)], "S" + Math.floor(r() * 9)), () => op("invalidate", keys[Math.floor(r() * keys.length)]), () => op("refresh", keys[Math.floor(r() * 4)]), () => op("size"), () => op("keys"), () => op("sleep", 25 * Math.floor(r() * 5))]
      for (let n = 0; n < 12; n++) {
        const ops = Array.from({ length: 6 + Math.floor(r() * 10) }, () => gens[Math.floor(r() * gens.length)]())
        const spec = { ...s, capacity: 1 + Math.floor(r() * 4), ops }
        if (r() < 0.6) spec.ttl = 50 + 25 * Math.floor(r() * 4)
        await addCache("sampled-" + n, spec)
      }
    }

    // ---- Cache / ScopedCache concurrency -----------------------------------
    // Deterministic interleavings: the lookup of a "gated" key counts as started
    // (calls + 1, value key + ":" + calls) and then waits until the script opens
    // the key's gate. "fork" starts a get in a child fiber, "settle" lets every
    // runnable fiber run until it blocks, "join" waits for a forked get.
    const runConc = (spec) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      let calls = 0
      const scoped = spec.scoped === true
      const gates = new Map()
      for (const k of spec.gated) gates.set(k, yield* Deferred.make())
      const lookup = (key) => Effect.gen(function*() {
        const n = ++calls
        const gate = gates.get(key)
        if (gate !== undefined) yield* Deferred.await(gate)
        if (key.startsWith("e")) return yield* Effect.fail("E" + key)
        return key + ":" + n
      })
      const M = scoped ? ScopedCache : Cache
      const cache = yield* M.make({ lookup, capacity: spec.capacity, ...(spec.ttl === undefined ? {} : { timeToLive: Duration.millis(spec.ttl) }) })
      const fibers = new Map()
      const results = []
      for (const s of spec.steps) {
        let r = null
        switch (s[0]) {
          case "fork": fibers.set(s[1], yield* Effect.forkChild(M.get(cache, s[2]))); break
          case "forkRefresh": fibers.set(s[1], yield* Effect.forkChild(M.refresh(cache, s[2]))); break
          case "cancel": yield* Fiber.interrupt(fibers.get(s[1])); break
          case "settle": for (let i = 0; i < 25; i++) yield* Effect.yieldNow; break
          case "open": yield* Deferred.succeed(gates.get(s[1]), undefined); break
          case "join": r = exitJson(yield* Effect.exit(Fiber.join(fibers.get(s[1])))); break
          case "calls": r = calls; break
          case "get": r = exitJson(yield* Effect.exit(M.get(cache, s[1]))); break
          case "refresh": r = exitJson(yield* Effect.exit(M.refresh(cache, s[1]))); break
          case "has": r = yield* M.has(cache, s[1]); break
          case "set": yield* M.set(cache, s[1], s[2]); break
          case "invalidate": yield* M.invalidate(cache, s[1]); break
          case "invalidateAll": yield* M.invalidateAll(cache); break
          case "size": r = yield* M.size(cache); break
          case "keys": r = Array.from(yield* M.keys(cache)).sort(); break
          case "sleep": yield* TestClock.adjust(Duration.millis(s[1])); break
          default: throw new Error("unknown conc step " + s[0])
        }
        results.push(r)
      }
      return { results }
    }).pipe(Effect.provide(TestClock.layer()))))
    const addConc = async (id, spec) => {
      let res
      try { res = await runConc(spec) } catch (e) { res = { raised: String(e) } }
      out.push({ id: (spec.scoped ? "scopedCacheConc/" : "cacheConc/") + id, op: "cacheConc", in: spec, out: res })
    }
    for (const scoped of [false, true]) {
      const s = scoped ? { scoped: true } : {}
      await addConc("dedup", { ...s, capacity: 10, gated: ["a"], steps: [["fork", "f1", "a"], ["fork", "f2", "a"], ["settle"], ["calls"], ["size"], ["has", "a"], ["keys"], ["open", "a"], ["join", "f1"], ["join", "f2"], ["calls"], ["get", "a"], ["calls"], ["size"]] })
      await addConc("dedup-failure", { ...s, capacity: 10, gated: ["e1"], steps: [["fork", "f1", "e1"], ["fork", "f2", "e1"], ["settle"], ["calls"], ["open", "e1"], ["join", "f1"], ["join", "f2"], ["calls"], ["get", "e1"], ["calls"]] })
      await addConc("invalidate-during-lookup", { ...s, capacity: 10, gated: ["a"], steps: [["fork", "f1", "a"], ["settle"], ["invalidate", "a"], ["size"], ["open", "a"], ["join", "f1"], ["size"], ["get", "a"], ["calls"]] })
      await addConc("invalidate-all-during-lookup", { ...s, capacity: 10, gated: ["a", "b"], steps: [["fork", "fa", "a"], ["fork", "fb", "b"], ["settle"], ["invalidateAll"], ["size"], ["open", "a"], ["open", "b"], ["join", "fa"], ["join", "fb"], ["size"], ["calls"]] })
      await addConc("ttl-from-completion", { ...s, capacity: 10, ttl: 100, gated: ["a"], steps: [["fork", "f1", "a"], ["settle"], ["sleep", 150], ["open", "a"], ["join", "f1"], ["sleep", 50], ["has", "a"], ["get", "a"], ["sleep", 60], ["has", "a"], ["get", "a"], ["calls"]] })
      await addConc("distinct-keys", { ...s, capacity: 10, gated: ["a", "b"], steps: [["fork", "fa", "a"], ["fork", "fb", "b"], ["settle"], ["calls"], ["open", "b"], ["join", "fb"], ["open", "a"], ["join", "fa"], ["keys"], ["calls"]] })
      await addConc("waiter-after-start", { ...s, capacity: 10, gated: ["a"], steps: [["fork", "f1", "a"], ["settle"], ["fork", "f2", "a"], ["settle"], ["calls"], ["open", "a"], ["join", "f2"], ["join", "f1"], ["calls"]] })
      // Leader cancel: interrupt the first waiter; followers keep the shared lookup.
      await addConc("leader-cancel", { ...s, capacity: 10, gated: ["a"], steps: [["fork", "f1", "a"], ["settle"], ["fork", "f2", "a"], ["fork", "f3", "a"], ["settle"], ["calls"], ["size"], ["has", "a"], ["cancel", "f1"], ["settle"], ["calls"], ["size"], ["open", "a"], ["join", "f1"], ["join", "f2"], ["join", "f3"], ["calls"], ["get", "a"], ["calls"], ["size"]] })
      // Last waiter cancel: interrupting every awaiter abandons the lookup.
      await addConc("all-cancel", { ...s, capacity: 10, gated: ["a"], steps: [["fork", "f1", "a"], ["fork", "f2", "a"], ["settle"], ["calls"], ["cancel", "f1"], ["cancel", "f2"], ["settle"], ["calls"], ["size"], ["has", "a"], ["open", "a"], ["join", "f1"], ["join", "f2"], ["settle"], ["calls"], ["size"], ["has", "a"]] })
    }
    // refresh racing get / invalidate. Cache and ScopedCache both keep Effect's
    // start-of-refresh existing check: missing → get/singleflight; existing →
    // independent lookup that still writes back after invalidate.
    for (const scoped of [false, true]) {
      const s = scoped ? { scoped: true } : {}
      await addConc("refresh-get-existing", { ...s, capacity: 10, gated: ["a"], steps: [["set", "a", "old"], ["forkRefresh", "r1", "a"], ["settle"], ["calls"], ["get", "a"], ["has", "a"], ["size"], ["open", "a"], ["join", "r1"], ["get", "a"], ["calls"], ["keys"]] })
      await addConc("refresh-get-missing", { ...s, capacity: 10, gated: ["a"], steps: [["forkRefresh", "r1", "a"], ["settle"], ["calls"], ["has", "a"], ["size"], ["fork", "f1", "a"], ["settle"], ["calls"], ["open", "a"], ["join", "r1"], ["join", "f1"], ["calls"], ["size"]] })
      await addConc("get-then-refresh", { ...s, capacity: 10, gated: ["a"], steps: [["fork", "f1", "a"], ["settle"], ["calls"], ["forkRefresh", "r1", "a"], ["settle"], ["calls"], ["open", "a"], ["join", "f1"], ["join", "r1"], ["get", "a"], ["calls"], ["keys"]] })
      await addConc("invalidate-during-refresh", { ...s, capacity: 10, gated: ["a"], steps: [["set", "a", "old"], ["forkRefresh", "r1", "a"], ["settle"], ["calls"], ["invalidate", "a"], ["has", "a"], ["size"], ["open", "a"], ["join", "r1"], ["has", "a"], ["get", "a"], ["calls"], ["size"]] })
      await addConc("invalidate-all-during-refresh", { ...s, capacity: 10, gated: ["a"], steps: [["set", "a", "old"], ["forkRefresh", "r1", "a"], ["settle"], ["invalidateAll"], ["has", "a"], ["size"], ["open", "a"], ["join", "r1"], ["has", "a"], ["get", "a"], ["calls"], ["size"]] })
    }
    return out
  }
}