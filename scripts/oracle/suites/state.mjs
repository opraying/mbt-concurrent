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
      const extraRefs = [
        ["set-get-modify-chain", 0, [op("set", 10), op("modify", 5), op("get"), op("modify", -3), op("get")], [0, 2]],
        ["updateSome-hits-and-misses", 2, [op("updateSome", 1), op("get"), op("updateSome", 4), op("get"), op("updateSomeAndGet", 2), op("set", 8), op("updateSomeAndGet", 1)], [0, 3]],
        ["modifySome-branches", 3, [op("modifySome", 2), op("get"), op("set", 4), op("modifySome", 3), op("get"), op("modifySome", 5)], [0, 2, 5]],
        ["getAndSet-getAndUpdate-interleaved", 5, [op("getAndSet", 10), op("getAndUpdate", -4), op("getAndUpdateSome", 3), op("getAndUpdateSome", 2), op("setAndGet", 0), op("updateAndGet", 7)], [0, 1, 4]]
      ]
      for (const [eid, einit, eops, esub] of extraRefs) {
        out.push({ id: k + "/" + eid, op: "ref", in: { kind: k, init: einit, ops: eops, subscribeAt: esub }, out: await runRef(kind, einit, eops, esub) })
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
      await addCache("ttl-exact-boundary-ok", { ...s, capacity: 10, ttl: 100, ops: [op("get", "a"), op("sleep", 99), op("has", "a"), op("get", "a"), op("sleep", 1), op("has", "a"), op("get", "a")] })
      await addCache("ttl-exact-boundary-err", { ...s, capacity: 10, ttl: { ok: 500, err: 50 }, ops: [op("get", "e1"), op("sleep", 49), op("has", "e1"), op("get", "e1"), op("sleep", 1), op("has", "e1"), op("get", "e1")] })
      await addCache("invalidateWhen-no-match", { ...s, capacity: 10, ops: [op("get", "a"), op("get", "b"), op("invalidateWhen", "a", "nope"), op("invalidateWhen", "missing", ":1"), op("keys"), op("size")] })
      await addCache("refresh-error-then-invalidate", { ...s, capacity: 10, ops: [op("get", "e1"), op("refresh", "e1"), op("getOption", "e1"), op("invalidate", "e1"), op("has", "e1"), op("get", "e1")] })
      await addCache("capacity-1-eviction", { ...s, capacity: 1, ops: [op("get", "a"), op("get", "b"), op("has", "a"), op("has", "b"), op("size"), op("get", "a"), op("keys")] })
      await addCache("set-then-invalidateAll", { ...s, capacity: 5, ops: [op("set", "a", "1"), op("set", "b", "2"), op("size"), op("invalidateAll"), op("size"), op("has", "a"), op("get", "a")] })
      await addCache("getOption-after-ttl-expiry", { ...s, capacity: 5, ttl: 50, ops: [op("get", "a"), op("getOption", "a"), op("sleep", 50), op("getOption", "a"), op("size")] })
      await addCache("getSuccess-on-ok-and-missing", { ...s, capacity: 5, ops: [op("getSuccess", "a"), op("get", "a"), op("getSuccess", "a"), op("get", "e1"), op("getSuccess", "e1"), op("entries")] })
      await addCache("ttl-zero-set-and-has", { ...s, capacity: 5, ttl: 0, ops: [op("set", "a", "X"), op("has", "a"), op("getOption", "a"), op("size")] })
      await addCache("invalidate-multiple-and-reuse", { ...s, capacity: 5, ops: [op("get", "a"), op("get", "b"), op("get", "c"), op("invalidate", "a"), op("invalidate", "c"), op("keys"), op("get", "a"), op("get", "b"), op("keys")] })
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

    // ---- Queue --------------------------------------------------------------
    const Queue = await load("Queue")
    const Cause = await load("Cause")
    const queueExit = (exit) => {
      if (Exit.isSuccess(exit)) return { ok: exit.value }
      const rs = exit.cause.reasons
      const f = rs.find(Cause.isFailReason)
      if (f) {
        if (Cause.isDone(f.error)) return { done: true }
        return { err: f.error }
      }
      if (rs.some(Cause.isInterruptReason)) return { interrupted: true }
      return { die: true }
    }
    const runQueue = (spec) => Effect.runPromise(Effect.gen(function*() {
      const q = spec.strategy === "unbounded" ? yield* Queue.unbounded()
        : spec.strategy === "dropping" ? yield* Queue.dropping(spec.cap)
        : spec.strategy === "sliding" ? yield* Queue.sliding(spec.cap)
        : yield* Queue.bounded(spec.cap)
      const fibers = new Map()
      const results = []
      const runQOp = (s) => {
        switch (s[0]) {
          case "offer": return Queue.offer(q, s[1])
          case "offerAll": return Queue.offerAll(q, s[1])
          case "take": return Effect.map(Effect.exit(Queue.take(q)), queueExit)
          case "takeAll": return Effect.map(Effect.exit(Queue.takeAll(q)), queueExit)
          case "takeBetween": return Effect.map(Effect.exit(Queue.takeBetween(q, s[1], s[2])), queueExit)
          case "takeN": return Effect.map(Effect.exit(Queue.takeN(q, s[1])), queueExit)
          case "await": return Effect.map(Effect.exit(Queue.await(q)), (e) => Exit.isSuccess(e) ? { ok: true } : queueExit(e))
          default: throw new Error("unknown queue fork op " + s[0])
        }
      }
      for (const s of spec.steps) {
        let r = null
        switch (s[0]) {
          case "offer": r = yield* Queue.offer(q, s[1]); break
          case "offerAll": r = yield* Queue.offerAll(q, s[1]); break
          case "take": r = queueExit(yield* Effect.exit(Queue.take(q))); break
          case "takeAll": r = queueExit(yield* Effect.exit(Queue.takeAll(q))); break
          case "takeBetween": r = queueExit(yield* Effect.exit(Queue.takeBetween(q, s[1], s[2]))); break
          case "takeN": r = queueExit(yield* Effect.exit(Queue.takeN(q, s[1]))); break
          case "clear": r = yield* Queue.clear(q); break
          case "size": r = yield* Queue.size(q); break
          case "isFull": r = yield* Queue.isFull(q); break
          case "end": r = yield* Queue.end(q); break
          case "fail": r = yield* Queue.fail(q, s[1]); break
          case "interrupt": r = yield* Queue.interrupt(q); break
          case "shutdown": r = yield* Queue.shutdown(q); break
          case "fork": fibers.set(s[1], yield* Effect.forkChild(runQOp(s.slice(2)))); break
          case "settle": for (let i = 0; i < 30; i++) yield* Effect.yieldNow; break
          case "join": r = yield* Fiber.join(fibers.get(s[1])); break
          default: throw new Error("unknown queue step " + s[0])
        }
        results.push(r)
      }
      return { results }
    }))
    const addQ = async (id, spec) => {
      out.push({ id: "queue/" + id, op: "queue", in: spec, out: await runQueue(spec) })
    }
    await addQ("bounded/basic", { strategy: "bounded", cap: 3, steps: [["size"], ["isFull"], ["offer", 1], ["offerAll", [2, 3]], ["size"], ["isFull"], ["take"], ["size"], ["isFull"], ["takeAll"], ["size"]] })
    await addQ("bounded/backpressure", { strategy: "bounded", cap: 2, steps: [["offer", 1], ["offer", 2], ["fork", "f1", "offer", 3], ["fork", "f2", "offer", 4], ["settle"], ["size"], ["isFull"], ["take"], ["settle"], ["join", "f1"], ["take"], ["settle"], ["join", "f2"], ["takeAll"]] })
    await addQ("bounded/take-waits", { strategy: "bounded", cap: 2, steps: [["fork", "t1", "take"], ["fork", "t2", "take"], ["settle"], ["offer", 10], ["settle"], ["join", "t1"], ["offer", 20], ["settle"], ["join", "t2"]] })
    await addQ("unbounded/basic", { strategy: "unbounded", steps: [["offer", 1], ["offerAll", [2, 3, 4, 5]], ["size"], ["isFull"], ["take"], ["takeN", 2], ["takeBetween", 1, 3], ["size"]] })
    await addQ("dropping/overflow", { strategy: "dropping", cap: 2, steps: [["offer", 1], ["offer", 2], ["offer", 3], ["offerAll", [4, 5]], ["size"], ["isFull"], ["takeAll"]] })
    await addQ("sliding/overflow", { strategy: "sliding", cap: 2, steps: [["offer", 1], ["offer", 2], ["offer", 3], ["offerAll", [4, 5]], ["size"], ["isFull"], ["takeAll"]] })
    await addQ("takeBetween/waits", { strategy: "bounded", cap: 4, steps: [["offer", 1], ["fork", "tb", "takeBetween", 2, 3], ["settle"], ["offer", 2], ["settle"], ["join", "tb"]] })
    await addQ("takeBetween/drains-partial-on-end", { strategy: "bounded", cap: 4, steps: [["offer", 1], ["fork", "tb", "takeBetween", 3, 4], ["settle"], ["end"], ["settle"], ["join", "tb"], ["take"]] })
    await addQ("takeN/basic-and-end", { strategy: "bounded", cap: 4, steps: [["offerAll", [1, 2, 3]], ["takeN", 2], ["offer", 4], ["end"], ["takeN", 5], ["take"]] })
    await addQ("end/drains-then-done", { strategy: "bounded", cap: 4, steps: [["offerAll", [1, 2]], ["end"], ["end"], ["offer", 3], ["take"], ["take"], ["take"]] })
    await addQ("end/unblocks-offerer", { strategy: "bounded", cap: 1, steps: [["offer", 1], ["fork", "fo", "offer", 2], ["settle"], ["end"], ["settle"], ["take"], ["settle"], ["join", "fo"], ["take"], ["take"]] })
    await addQ("fail/drains-then-err", { strategy: "bounded", cap: 4, steps: [["offerAll", [1, 2]], ["fail", "boom"], ["offer", 3], ["take"], ["take"], ["take"]] })
    await addQ("fail/unblocks-taker", { strategy: "bounded", cap: 4, steps: [["fork", "t1", "take"], ["settle"], ["fail", "boom"], ["settle"], ["join", "t1"]] })
    await addQ("shutdown/clears-and-unblocks", { strategy: "bounded", cap: 2, steps: [["offerAll", [1, 2]], ["fork", "fo", "offer", 3], ["settle"], ["shutdown"], ["settle"], ["join", "fo"], ["size"], ["take"]] })
    await addQ("clear/drains-and-unblocks", { strategy: "bounded", cap: 2, steps: [["offerAll", [1, 2]], ["fork", "fo", "offer", 3], ["settle"], ["clear"], ["settle"], ["join", "fo"], ["takeAll"]] })
    await addQ("await/completion", { strategy: "bounded", cap: 2, steps: [["fork", "aw", "await"], ["settle"], ["offer", 1], ["end"], ["settle"], ["take"], ["settle"], ["join", "aw"]] })
    await addQ("bounded/cap-1-ping-pong", { strategy: "bounded", cap: 1, steps: [["offer", 1], ["isFull"], ["take"], ["isFull"], ["offer", 2], ["take"], ["size"]] })
    await addQ("unbounded/takeAll-waits-until-offer", { strategy: "unbounded", steps: [["size"], ["fork", "ta", "takeAll"], ["settle"], ["offer", 1], ["settle"], ["join", "ta"], ["size"]] })
    await addQ("dropping/offerAll-partial", { strategy: "dropping", cap: 3, steps: [["offer", 1], ["offerAll", [2, 3, 4, 5]], ["size"], ["isFull"], ["takeAll"]] })
    await addQ("sliding/cap-1-latest-wins", { strategy: "sliding", cap: 1, steps: [["offer", 1], ["offer", 2], ["offer", 3], ["size"], ["take"], ["size"]] })
    await addQ("takeBetween/exact-min", { strategy: "bounded", cap: 5, steps: [["offerAll", [1, 2, 3]], ["takeBetween", 2, 2], ["size"], ["takeAll"]] })
    await addQ("takeBetween/max-cap", { strategy: "bounded", cap: 5, steps: [["offerAll", [1, 2, 3, 4, 5]], ["takeBetween", 1, 3], ["size"], ["takeAll"]] })
    await addQ("takeN/zero", { strategy: "bounded", cap: 4, steps: [["offerAll", [1, 2]], ["takeN", 0], ["size"], ["takeAll"]] })
    await addQ("end/twice-idempotent", { strategy: "bounded", cap: 4, steps: [["offer", 1], ["end"], ["end"], ["take"], ["take"]] })
    await addQ("fail/after-end-ignored", { strategy: "bounded", cap: 4, steps: [["offer", 1], ["end"], ["fail", "boom"], ["take"], ["take"]] })
    await addQ("end/after-fail-ignored", { strategy: "bounded", cap: 4, steps: [["offer", 1], ["fail", "boom"], ["end"], ["take"], ["take"]] })
    await addQ("clear/empty-queue", { strategy: "bounded", cap: 3, steps: [["clear"], ["size"], ["offer", 1], ["clear"], ["size"]] })
    await addQ("shutdown/twice-idempotent", { strategy: "bounded", cap: 3, steps: [["offer", 1], ["shutdown"], ["shutdown"], ["offer", 2], ["take"]] })
    await addQ("bounded/multiple-waiters-fifo", { strategy: "bounded", cap: 1, steps: [["fork", "t1", "take"], ["fork", "t2", "take"], ["fork", "t3", "take"], ["settle"], ["offer", 10], ["settle"], ["offer", 20], ["settle"], ["offer", 30], ["settle"], ["join", "t1"], ["join", "t2"], ["join", "t3"]] })
    await addQ("unbounded/offer-after-shutdown", { strategy: "unbounded", steps: [["offer", 1], ["shutdown"], ["offer", 2], ["size"], ["take"]] })
    await addQ("await/after-fail", { strategy: "bounded", cap: 2, steps: [["fork", "aw", "await"], ["settle"], ["fail", "err1"], ["settle"], ["join", "aw"]] })

    // ---- PubSub -------------------------------------------------------------
    const runPubSub = (spec) => Effect.runPromise(Effect.gen(function*() {
      const p = spec.strategy === "unbounded" ? yield* PubSub.unbounded()
        : spec.strategy === "dropping" ? yield* PubSub.dropping(spec.cap)
        : spec.strategy === "sliding" ? yield* PubSub.sliding(spec.cap)
        : yield* PubSub.bounded(spec.cap)
      const subs = []
      const scopes = []
      const fibers = new Map()
      const results = []
      const runPOp = (s) => {
        switch (s[0]) {
          case "publish": return PubSub.publish(p, s[1])
          case "publishAll": return PubSub.publishAll(p, s[1])
          case "take": return PubSub.take(subs[s[1]])
          case "takeAll": return PubSub.takeAll(subs[s[1]])
          case "takeBetween": return PubSub.takeBetween(subs[s[1]], s[2], s[3])
          case "awaitShutdown": return Effect.as(PubSub.awaitShutdown(p), true)
          default: throw new Error("unknown pubsub fork op " + s[0])
        }
      }
      for (const s of spec.steps) {
        let r = null
        switch (s[0]) {
          case "subscribe": {
            const sc = yield* Scope.make()
            const sub = yield* Scope.provide(PubSub.subscribe(p), sc)
            scopes.push(sc)
            subs.push(sub)
            r = subs.length - 1
            break
          }
          case "unsubscribe": yield* Scope.close(scopes[s[1]], Exit.void); break
          case "publish": r = yield* PubSub.publish(p, s[1]); break
          case "publishAll": r = yield* PubSub.publishAll(p, s[1]); break
          case "take": r = yield* PubSub.take(subs[s[1]]); break
          case "takeAll": r = yield* PubSub.takeAll(subs[s[1]]); break
          case "takeBetween": r = yield* PubSub.takeBetween(subs[s[1]], s[2], s[3]); break
          case "takeUpTo": r = yield* PubSub.takeUpTo(subs[s[1]], s[2]); break
          case "size": r = yield* PubSub.size(p); break
          case "isEmpty": r = yield* PubSub.isEmpty(p); break
          case "isFull": r = yield* PubSub.isFull(p); break
          case "isShutdown": r = yield* PubSub.isShutdown(p); break
          case "shutdown": yield* PubSub.shutdown(p); break
          case "end": r = yield* PubSub.end(p, s[1]); break
          case "fork": fibers.set(s[1], yield* Effect.forkChild(runPOp(s.slice(2)))); break
          case "settle": for (let i = 0; i < 30; i++) yield* Effect.yieldNow; break
          case "join": r = yield* Fiber.join(fibers.get(s[1])); break
          default: throw new Error("unknown pubsub step " + s[0])
        }
        results.push(r)
      }
      for (const sc of scopes) yield* Scope.close(sc, Exit.void)
      return { results }
    }))
    const addPS = async (id, spec) => {
      out.push({ id: "pubsub/" + id, op: "pubsub", in: spec, out: await runPubSub(spec) })
    }
    await addPS("unbounded/multi-sub", { strategy: "unbounded", steps: [["subscribe"], ["subscribe"], ["publish", 1], ["publishAll", [2, 3]], ["size"], ["isEmpty"], ["isFull"], ["take", 0], ["takeAll", 1], ["publish", 4], ["takeAll", 0]] })
    await addPS("bounded/backpressure", { strategy: "bounded", cap: 2, steps: [["subscribe"], ["subscribe"], ["publishAll", [1, 2]], ["isFull"], ["fork", "fp", "publish", 3], ["settle"], ["take", 0], ["settle"], ["take", 1], ["settle"], ["join", "fp"], ["takeAll", 0], ["takeAll", 1]] })
    await addPS("bounded/unsubscribe-unblocks", { strategy: "bounded", cap: 2, steps: [["subscribe"], ["subscribe"], ["publishAll", [1, 2]], ["fork", "fp", "publish", 3], ["settle"], ["take", 0], ["unsubscribe", 1], ["settle"], ["join", "fp"], ["takeAll", 0]] })
    await addPS("dropping/overflow", { strategy: "dropping", cap: 2, steps: [["subscribe"], ["subscribe"], ["publish", 1], ["publish", 2], ["publish", 3], ["publishAll", [4, 5]], ["size"], ["isFull"], ["takeAll", 0], ["takeAll", 1]] })
    await addPS("dropping/diverging-subs", { strategy: "dropping", cap: 2, steps: [["subscribe"], ["subscribe"], ["publishAll", [1, 2]], ["take", 0], ["publish", 3], ["takeAll", 0], ["takeAll", 1]] })
    await addPS("sliding/overflow", { strategy: "sliding", cap: 2, steps: [["subscribe"], ["subscribe"], ["publish", 1], ["publish", 2], ["publish", 3], ["publishAll", [4, 5]], ["size"], ["takeAll", 0], ["takeAll", 1]] })
    await addPS("sliding/diverging-subs", { strategy: "sliding", cap: 2, steps: [["subscribe"], ["subscribe"], ["publishAll", [1, 2]], ["take", 0], ["publish", 3], ["takeAll", 0], ["takeAll", 1]] })
    await addPS("late-subscriber", { strategy: "unbounded", steps: [["subscribe"], ["publishAll", [1, 2]], ["subscribe"], ["publish", 3], ["takeAll", 0], ["takeAll", 1]] })
    await addPS("subscriber-waits", { strategy: "unbounded", steps: [["subscribe"], ["fork", "t0", "take", 0], ["settle"], ["publish", 7], ["settle"], ["join", "t0"]] })
    await addPS("takeBetween-and-takeUpTo", { strategy: "unbounded", steps: [["subscribe"], ["publishAll", [1, 2, 3, 4, 5]], ["takeUpTo", 0, 2], ["takeBetween", 0, 1, 2], ["takeAll", 0]] })
    await addPS("zero-subs", { strategy: "bounded", cap: 2, steps: [["publish", 1], ["publishAll", [2, 3]], ["size"], ["isEmpty"], ["isFull"]] })
    await addPS("shutdown/basic", { strategy: "bounded", cap: 2, steps: [["subscribe"], ["fork", "aw", "awaitShutdown"], ["publish", 1], ["settle"], ["shutdown"], ["settle"], ["isShutdown"], ["join", "aw"], ["publish", 3], ["size"]] })
    await addPS("end/drains-and-unblocks", { strategy: "bounded", cap: 1, steps: [["subscribe"], ["publish", 1], ["fork", "fp", "publish", 2], ["settle"], ["end", 99], ["settle"], ["join", "fp"], ["publish", 3], ["take", 0], ["take", 0], ["take", 0]] })
    await addPS("bounded/cap-1-backpressure", { strategy: "bounded", cap: 1, steps: [["subscribe"], ["publish", 1], ["fork", "fp", "publish", 2], ["settle"], ["take", 0], ["settle"], ["join", "fp"], ["take", 0]] })
    await addPS("unbounded/unsubscribe-middle", { strategy: "unbounded", steps: [["subscribe"], ["subscribe"], ["subscribe"], ["publish", 1], ["unsubscribe", 1], ["publish", 2], ["takeAll", 0], ["takeAll", 2]] })
    await addPS("dropping/cap-1-overflow", { strategy: "dropping", cap: 1, steps: [["subscribe"], ["publish", 1], ["publish", 2], ["publish", 3], ["takeAll", 0]] })
    await addPS("sliding/cap-1-overflow", { strategy: "sliding", cap: 1, steps: [["subscribe"], ["publish", 1], ["publish", 2], ["publish", 3], ["takeAll", 0]] })
    await addPS("takeUpTo/more-than-available", { strategy: "unbounded", steps: [["subscribe"], ["publishAll", [1, 2]], ["takeUpTo", 0, 10], ["size"]] })
    await addPS("takeBetween/exact", { strategy: "unbounded", steps: [["subscribe"], ["publishAll", [1, 2, 3, 4]], ["takeBetween", 0, 2, 2], ["takeAll", 0]] })
    await addPS("late-subscriber-after-drain", { strategy: "unbounded", steps: [["subscribe"], ["publishAll", [1, 2]], ["takeAll", 0], ["subscribe"], ["publish", 3], ["takeAll", 0], ["takeAll", 1]] })
    await addPS("multi-subs-independent-rates", { strategy: "unbounded", steps: [["subscribe"], ["subscribe"], ["publishAll", [1, 2, 3]], ["take", 0], ["publish", 4], ["take", 0], ["takeAll", 1], ["takeAll", 0]] })
    await addPS("shutdown/twice-and-publish", { strategy: "unbounded", steps: [["subscribe"], ["publish", 1], ["shutdown"], ["shutdown"], ["isShutdown"], ["publish", 2], ["publishAll", [3, 4]], ["size"]] })
    await addPS("end/multiple-subs-drain", { strategy: "unbounded", steps: [["subscribe"], ["subscribe"], ["publishAll", [1, 2]], ["end", 42], ["take", 0], ["take", 0], ["take", 0], ["take", 1], ["take", 1], ["take", 1]] })
    await addPS("zero-subs-unbounded", { strategy: "unbounded", steps: [["publish", 1], ["publishAll", [2, 3]], ["size"], ["isEmpty"]] })
    await addPS("unsubscribe-twice", { strategy: "unbounded", steps: [["subscribe"], ["publish", 1], ["unsubscribe", 0], ["unsubscribe", 0], ["publish", 2], ["size"]] })
    const O = Option
    const encExit = (exit) => {
      if (Exit.isSuccess(exit)) return { ok: exit.value === undefined ? null : exit.value }
      if (Exit.hasInterruptsOnly ? Exit.hasInterruptsOnly(exit) : false) return { interrupted: true }
      const reasons = exit.cause.reasons
      if (reasons.some((x) => x._tag === "Interrupt")) return { interrupted: true }
      const f = reasons.find((x) => x._tag === "Fail")
      if (f) return { err: typeof f.error === "string" ? f.error : String(f.error) }
      return { die: true }
    }

    // ---- PartitionedSemaphore (wave 20) -----------------------------------
    // Effect's PartitionedSemaphore shares one permit pool across keys and
    // groups waiters by partition key, serving released permits round-robin
    // across partitions. Scripts fork takes / withPermits bodies, release,
    // interrupt waiters, and snapshot which fibers have settled.
    const PS = await load("PartitionedSemaphore")
    const FiberS = await load("Fiber")
    const runPS = (spec) =>
      Effect.gen(function*() {
        const s = yield* PS.make({ permits: spec.permits })
        const fibers = {}
        const gates = {}
        const log = []
        const settle = function*() {
          for (let i = 0; i < 4; i++) yield* Effect.yieldNow
        }
        const status = (id) => {
          const o = fibers[id].pollUnsafe()
          return o === undefined ? "pending" : encExit(o)
        }
        for (const st of spec.steps) {
          const [t] = st
          switch (t) {
            case "take": {
              const [, id, key, n] = st
              fibers[id] = yield* Effect.forkChild(Effect.as(PS.take(s, key, n), id))
              yield* settle()
              break
            }
            case "with": {
              // withPermits whose body logs "start:id" and then waits on a gate
              // unless st[4] === "now" (body completes immediately).
              const [, id, key, n, mode] = st
              gates[id] = yield* Deferred.make()
              const body = Effect.suspend(() => {
                log.push("start:" + id)
                return mode === "now" ? Effect.succeed(id) : Effect.as(Deferred.await(gates[id]), id)
              })
              fibers[id] = yield* Effect.forkChild(PS.withPermits(s, key, n)(body))
              yield* settle()
              break
            }
            case "open":
              yield* Deferred.succeed(gates[st[1]], true)
              yield* settle()
              break
            case "release":
              log.push(["release", st[1], yield* PS.release(s, st[1])])
              yield* settle()
              break
            case "available":
              log.push(["available", yield* PS.available(s)])
              break
            case "ifAvail": {
              const [, n, label] = st
              const r = yield* PS.withPermitsIfAvailable(s, n)(Effect.sync(() => {
                log.push("ran:" + label)
                return label
              }))
              log.push(["ifAvail", n, O.isSome(r) ? r.value : null])
              break
            }
            case "interrupt":
              yield* FiberS.interrupt(fibers[st[1]])
              yield* settle()
              break
            case "settle":
              yield* settle()
              break
            case "status": {
              yield* settle()
              const snap = {}
              for (const id of Object.keys(fibers).sort()) snap[id] = status(id)
              log.push(["status", snap])
              break
            }
            default:
              throw new Error("state oracle: unknown partitioned semaphore step " + t)
          }
        }
        yield* settle()
        const fin = {}
        for (const id of Object.keys(fibers).sort()) fin[id] = status(id)
        return { log, final: fin, available: yield* PS.available(s), capacity: s.capacity }
      }).pipe(Effect.runPromise)

    const psScripts = [
      { id: "psem/fresh", permits: 2, steps: [["available"]] },
      { id: "psem/shared-pool", permits: 2, steps: [["take", "a", "k1", 2], ["available"], ["take", "b", "k2", 1], ["status"], ["release", 1], ["status"], ["available"]] },
      { id: "psem/release-saturates", permits: 2, steps: [["take", "a", "k", 1], ["release", 5], ["available"], ["release", 2147483647], ["available"]] },
      { id: "psem/zero-permits-take", permits: 1, steps: [["take", "a", "k", 1], ["take", "z", "k", 0], ["status"], ["release", 1]] },
      { id: "psem/oversized-waits", permits: 2, steps: [["take", "big", "k", 3], ["status"], ["ifAvail", 1, "x"], ["release", 2], ["status"], ["interrupt", "big"], ["status"], ["available"]] },
      { id: "psem/fifo-same-key", permits: 1, steps: [["take", "h", "k", 1], ["take", "w1", "k", 1], ["take", "w2", "k", 1], ["settle"], ["release", 1], ["status"], ["release", 1], ["status"]] },
      { id: "psem/round-robin", permits: 1, steps: [["take", "h", "a", 1], ["take", "a1", "a", 1], ["take", "a2", "a", 1], ["take", "b1", "b", 1], ["settle"], ["release", 1], ["status"], ["release", 1], ["status"], ["release", 1], ["status"]] },
      { id: "psem/round-robin-3keys", permits: 1, steps: [["take", "h", "a", 1], ["take", "a1", "a", 1], ["take", "b1", "b", 1], ["take", "c1", "c", 1], ["take", "a2", "a", 1], ["take", "b2", "b", 1], ["settle"], ["release", 1], ["status"], ["release", 1], ["status"], ["release", 1], ["status"], ["release", 1], ["status"], ["release", 1], ["status"]] },
      { id: "psem/partial-grant", permits: 3, steps: [["take", "h", "a", 3], ["take", "w", "b", 3], ["settle"], ["release", 1], ["status"], ["available"], ["release", 1], ["status"], ["release", 1], ["status"], ["available"]] },
      { id: "psem/partial-then-other", permits: 2, steps: [["take", "h", "a", 2], ["take", "w", "a", 2], ["take", "x", "b", 1], ["settle"], ["release", 1], ["status"], ["release", 1], ["status"], ["release", 1], ["status"]] },
      { id: "psem/cancel-waiter", permits: 1, steps: [["take", "h", "k", 1], ["take", "w", "k", 1], ["settle"], ["interrupt", "w"], ["status"], ["release", 1], ["status"], ["available"], ["take", "n", "k", 1], ["status"]] },
      { id: "psem/cancel-partial", permits: 3, steps: [["take", "h", "a", 3], ["take", "w", "b", 3], ["settle"], ["release", 2], ["status"], ["interrupt", "w"], ["status"], ["available"]] },
      { id: "psem/cancel-middle", permits: 1, steps: [["take", "h", "a", 1], ["take", "a1", "a", 1], ["take", "b1", "b", 1], ["take", "a2", "a", 1], ["settle"], ["interrupt", "a1"], ["release", 1], ["status"], ["release", 1], ["status"]] },
      { id: "psem/with-permits", permits: 2, steps: [["with", "a", "k", 2, "gate"], ["status"], ["available"], ["with", "b", "j", 1, "now"], ["status"], ["open", "a"], ["status"], ["available"]] },
      { id: "psem/with-permits-queued", permits: 1, steps: [["with", "a", "k", 1, "gate"], ["with", "b", "k", 1, "now"], ["with", "c", "j", 1, "now"], ["status"], ["open", "a"], ["status"], ["available"]] },
      { id: "psem/with-permits-interrupt-body", permits: 1, steps: [["with", "a", "k", 1, "gate"], ["settle"], ["interrupt", "a"], ["status"], ["available"], ["with", "b", "k", 1, "now"], ["status"]] },
      { id: "psem/with-permits-interrupt-waiter", permits: 1, steps: [["with", "a", "k", 1, "gate"], ["with", "b", "j", 1, "now"], ["status"], ["interrupt", "b"], ["status"], ["open", "a"], ["status"], ["available"]] },
      { id: "psem/if-available", permits: 2, steps: [["ifAvail", 1, "p"], ["available"], ["take", "h", "k", 1], ["ifAvail", 2, "q"], ["ifAvail", 1, "r"], ["available"], ["ifAvail", 0, "z"], ["ifAvail", 3, "big"]] },
      { id: "psem/zero-capacity", permits: 0, steps: [["available"], ["take", "w", "k", 1], ["status"], ["ifAvail", 1, "x"], ["take", "z", "k", 0], ["status"], ["interrupt", "w"], ["status"]] },
      { id: "psem/release-zero", permits: 2, steps: [["take", "h", "k", 2], ["release", 0], ["available"], ["release", -1], ["available"]] }
    ]
    for (const spec of psScripts) {
      out.push({ id: spec.id, op: "psem", in: { permits: spec.permits, steps: spec.steps }, out: await runPS(spec) })
    }

    // ---- Pool / Resource (Wave 21 Stage 2A) --------------------------------
    // Scripted Pool scenarios. Items are "i<n>" in acquisition order; the acquire
    // logs "acq<n>" and the release "rel:i<n>". failOn lists acquisition numbers
    // that fail with "acqfail<n>". Every step records the exit (when it has one),
    // Pool.stats and the log. MoonBit replays on AsyncPool (State/oracle_state_test.mbt).
    const Pool = await load("Pool")
    const Resource = await load("Resource")
    const Schedule = await load("Schedule")
    const showExit = (ex) => {
      if (Exit.isSuccess(ex)) return { ok: ex.value ?? null }
      const rs = ex.cause.reasons
      if (rs.every(Cause.isInterruptReason)) return { interrupted: true }
      return {
        fail: rs.map((x) => [x._tag, x._tag === "Die" ? String(x.defect instanceof Error ? x.defect.message : x.defect) : typeof x.error === "string" ? x.error : (x.error?._tag ?? String(x.error))])
      }
    }
    const runPool = (spec) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const log = []
      let n = 0
      const failOn = spec.failOn ?? []
      const acquire = Effect.acquireRelease(Effect.suspend(() => {
        n++
        const id = n
        log.push("acq" + id)
        return failOn.includes(id) ? Effect.fail("acqfail" + id) : Effect.succeed("i" + id)
      }), (v) => Effect.sync(() => log.push("rel:" + v)))
      const ps = yield* Scope.make()
      const pool = yield* Scope.provide(ps)(spec.ttl !== undefined
        ? Pool.makeWithTTL({ acquire, min: spec.min, max: spec.max, timeToLive: spec.ttl, ...(spec.concurrency ? { concurrency: spec.concurrency } : {}) })
        : Pool.make({ acquire, size: spec.size, ...(spec.concurrency ? { concurrency: spec.concurrency } : {}) }))
      const settle = function*() { for (let i = 0; i < 20; i++) yield* Effect.yieldNow }
      yield* settle()
      const steps = [{ t: ["init"], log: log.slice(), stats: yield* Pool.stats(pool) }]
      const scopes = {}
      const fibers = {}
      for (const s of spec.steps) {
        const e = { t: s }
        switch (s[0]) {
          case "use": e.r = showExit(yield* Effect.exit(Pool.use(pool, (x) => Effect.succeed(x)))); break
          case "useFail": e.r = showExit(yield* Effect.exit(Pool.use(pool, () => Effect.fail("body")))); break
          case "get": scopes[s[1]] ??= yield* Scope.make(); e.r = showExit(yield* Effect.exit(Scope.provide(scopes[s[1]])(Pool.get(pool)))); break
          case "close": if (scopes[s[1]]) { yield* Scope.close(scopes[s[1]], Exit.void); delete scopes[s[1]] } break
          case "invalidate": yield* Pool.invalidate(pool, s[1]); break
          case "adjust": yield* TestClock.adjust(s[1]); break
          case "forkUse": fibers[s[1]] = yield* Effect.forkChild(Effect.exit(Pool.use(pool, (x) => Effect.succeed(x)))); break
          case "forkGet": scopes[s[2]] ??= yield* Scope.make(); fibers[s[1]] = yield* Effect.forkChild(Effect.exit(Scope.provide(scopes[s[2]])(Pool.get(pool)))); break
          case "interrupt": yield* Fiber.interrupt(fibers[s[1]]); break
          case "join": { const j = yield* Effect.exit(Fiber.join(fibers[s[1]])); e.r = Exit.isSuccess(j) && j.value === undefined ? { ok: null } : showExit(Exit.isSuccess(j) ? j.value : j) } break
          case "poll": { const p = fibers[s[1]].pollUnsafe(); e.r = p === undefined ? "pending" : showExit(Exit.isSuccess(p) && Exit.isExit(p.value) ? p.value : p) } break
          case "shutdown": fibers.shutdown = yield* Effect.forkChild(Scope.close(ps, Exit.void)); break
          case "settle": break
          default: throw new Error("state oracle: unknown pool step " + s[0])
        }
        yield* settle()
        e.stats = yield* Pool.stats(pool)
        e.log = log.slice()
        steps.push(e)
      }
      for (const k of Object.keys(scopes)) yield* Scope.close(scopes[k], Exit.void)
      yield* Scope.close(ps, Exit.void)
      yield* settle()
      return { steps, end: log.slice() }
    }).pipe(Effect.provide(TestClock.layer()))))
    const addPool = async (id, spec) => out.push({ id: "pool/" + id, op: "pool", in: spec, out: await runPool(spec) })
    await addPool("preallocate-min", { size: 3, steps: [["use"]] })
    await addPool("preallocate-min-lt-max", { min: 2, max: 4, ttl: 100000, steps: [["get", "a"], ["get", "b"], ["get", "c"]] })
    await addPool("get-release-reuse", { size: 1, steps: [["get", "a"], ["close", "a"], ["get", "b"], ["close", "b"], ["use"], ["use"]] })
    await addPool("reuse-lifo-idle", { size: 2, steps: [["get", "a"], ["get", "b"], ["close", "a"], ["close", "b"], ["use"], ["use"], ["get", "c"], ["get", "d"]] })
    await addPool("max-capacity-blocks", { min: 0, max: 2, ttl: 100000, steps: [["get", "a"], ["get", "b"], ["forkUse", "f"], ["poll", "f"], ["close", "a"], ["join", "f"], ["close", "b"]] })
    await addPool("max-capacity-two-waiters-fifo", { size: 1, steps: [["get", "a"], ["forkUse", "f1"], ["forkUse", "f2"], ["poll", "f1"], ["poll", "f2"], ["close", "a"], ["join", "f1"], ["join", "f2"]] })
    await addPool("invalidate-idle-rebuilds", { size: 2, steps: [["use"], ["invalidate", "i1"], ["use"], ["use"], ["get", "a"], ["get", "b"]] })
    await addPool("invalidate-idle-min-lt-max", { min: 2, max: 3, ttl: 100000, steps: [["invalidate", "i2"], ["use"], ["use"], ["use"]] })
    await addPool("invalidate-in-use", { size: 2, steps: [["get", "a"], ["invalidate", "i1"], ["use"], ["use"], ["close", "a"], ["use"], ["use"]] })
    await addPool("invalidate-in-use-size1", { size: 1, steps: [["get", "a"], ["forkUse", "f"], ["invalidate", "i1"], ["poll", "f"], ["close", "a"], ["join", "f"]] })
    await addPool("invalidate-unknown", { size: 2, steps: [["use"], ["invalidate", "i99"], ["invalidate", "i1"], ["invalidate", "i1"], ["use"]] })
    await addPool("invalidate-then-release-order", { size: 2, steps: [["get", "a"], ["get", "b"], ["invalidate", "i1"], ["invalidate", "i2"], ["close", "b"], ["close", "a"], ["use"], ["use"]] })
    await addPool("stats-used-counts-items", { size: 1, concurrency: 2, steps: [["get", "a"], ["get", "b"], ["forkGet", "f", "c"], ["poll", "f"], ["close", "a"], ["join", "f"], ["close", "b"], ["close", "c"]] })
    await addPool("concurrency-shared-item", { size: 1, concurrency: 2, steps: [["get", "a"], ["get", "b"], ["forkGet", "f", "c"], ["poll", "f"], ["close", "a"], ["join", "f"], ["close", "b"], ["close", "c"]] })
    await addPool("concurrent-gets", { size: 2, steps: [["forkGet", "f1", "a"], ["forkGet", "f2", "b"], ["forkGet", "f3", "c"], ["poll", "f3"], ["close", "a"], ["join", "f3"], ["close", "b"], ["close", "c"]] })
    await addPool("failed-acquire", { min: 0, max: 1, ttl: 100000, failOn: [1, 2], steps: [["use"], ["use"], ["use"], ["use"]] })
    await addPool("failed-preallocate", { size: 1, failOn: [1], steps: [["use"], ["use"]] })
    await addPool("failed-acquire-with-waiter", { size: 1, failOn: [2], steps: [["get", "a"], ["invalidate", "i1"], ["close", "a"], ["use"], ["use"]] })
    await addPool("body-failure-returns-item", { size: 1, steps: [["useFail"], ["use"], ["useFail"], ["use"]] })
    await addPool("min-equals-max", { min: 2, max: 2, ttl: 1000, steps: [["get", "a"], ["get", "b"], ["close", "a"], ["close", "b"], ["adjust", 5000], ["use"], ["use"]] })
    await addPool("ttl-reaps-excess", { min: 1, max: 3, ttl: 1000, steps: [["get", "a"], ["get", "b"], ["get", "c"], ["close", "a"], ["close", "b"], ["close", "c"], ["adjust", 999], ["adjust", 1], ["adjust", 5000], ["use"]] })
    await addPool("ttl-min-zero", { min: 0, max: 2, ttl: 1000, steps: [["use"], ["get", "a"], ["close", "a"], ["adjust", 1000], ["use"]] })
    await addPool("cancel-waiter", { size: 1, steps: [["get", "a"], ["forkUse", "f"], ["interrupt", "f"], ["poll", "f"], ["close", "a"], ["use"]] })
    await addPool("shutdown-waits-for-in-use", { size: 2, steps: [["get", "a"], ["forkUse", "f"], ["shutdown"], ["poll", "shutdown"], ["use"], ["close", "a"], ["poll", "shutdown"], ["join", "shutdown"]] })
    await addPool("shutdown-idle", { size: 2, steps: [["use"], ["shutdown"], ["poll", "shutdown"], ["use"]] })
    await addPool("shutdown-interrupts-waiter", { size: 1, steps: [["get", "a"], ["forkUse", "f"], ["shutdown"], ["poll", "f"], ["poll", "shutdown"], ["close", "a"], ["poll", "shutdown"]] })
    await addPool("min-0-max-1-reuse", { min: 0, max: 1, ttl: 100000, steps: [["use"], ["use"], ["get", "a"], ["close", "a"], ["use"]] })
    await addPool("min-1-max-3-grow-and-reap", { min: 1, max: 3, ttl: 500, steps: [["get", "a"], ["get", "b"], ["get", "c"], ["close", "a"], ["close", "b"], ["close", "c"], ["adjust", 500], ["use"]] })
    await addPool("invalidate-all-in-use-size3", { size: 3, steps: [["get", "a"], ["get", "b"], ["get", "c"], ["invalidate", "i1"], ["invalidate", "i2"], ["invalidate", "i3"], ["close", "a"], ["close", "b"], ["close", "c"], ["use"]] })
    await addPool("concurrency-3-shared-item", { size: 1, concurrency: 3, steps: [["get", "a"], ["get", "b"], ["get", "c"], ["forkGet", "f", "d"], ["poll", "f"], ["close", "b"], ["join", "f"], ["close", "a"], ["close", "c"], ["close", "d"]] })
    await addPool("cancel-middle-waiter-fifo", { size: 1, steps: [["get", "a"], ["forkUse", "f1"], ["forkUse", "f2"], ["forkUse", "f3"], ["interrupt", "f2"], ["poll", "f2"], ["close", "a"], ["join", "f1"], ["join", "f3"]] })
    await addPool("failed-acquire-recovers", { min: 0, max: 2, ttl: 100000, failOn: [1], steps: [["use"], ["use"], ["get", "a"], ["close", "a"]] })
    await addPool("body-failure-with-waiter", { size: 1, steps: [["get", "a"], ["forkUse", "f"], ["close", "a"], ["join", "f"], ["useFail"], ["use"]] })
    await addPool("ttl-reap-resets-on-use", { min: 0, max: 2, ttl: 1000, steps: [["get", "a"], ["close", "a"], ["adjust", 600], ["use"], ["adjust", 600], ["use"], ["adjust", 1000], ["use"]] })
    await addPool("shutdown-twice-idempotent", { size: 1, steps: [["use"], ["shutdown"], ["shutdown"], ["use"]] })
    await addPool("preallocate-size-1", { size: 1, steps: [["get", "a"], ["close", "a"], ["use"]] })
    await addPool("get-close-interleaved-3", { size: 3, steps: [["get", "a"], ["get", "b"], ["close", "a"], ["get", "c"], ["close", "b"], ["close", "c"], ["use"]] })
    await addPool("invalidate-idle-twice", { size: 1, steps: [["use"], ["invalidate", "i1"], ["invalidate", "i1"], ["use"]] })
    await addPool("failed-acquire-multiple-in-a-row", { min: 0, max: 1, ttl: 100000, failOn: [1, 2, 3], steps: [["use"], ["use"], ["use"], ["use"]] })
    await addPool("min-0-max-3-ttl-reap-all", { min: 0, max: 3, ttl: 200, steps: [["get", "a"], ["get", "b"], ["close", "a"], ["close", "b"], ["adjust", 200], ["use"]] })
    await addPool("useFail-then-invalidate", { size: 1, steps: [["useFail"], ["invalidate", "i1"], ["use"], ["use"]] })
    await addPool("concurrent-gets-all-close-reverse", { size: 3, steps: [["get", "a"], ["get", "b"], ["get", "c"], ["close", "c"], ["close", "b"], ["close", "a"], ["use"], ["use"], ["use"]] })

    // Resource scenarios. acquire logs "acq<n>" / "rel:<v>"; mode switches between
    // ok, fail and die through "mode" steps.
    const runResource = (spec) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
      const log = []
      let n = 0
      let mode = spec.mode ?? "ok"
      const acq = Effect.acquireRelease(Effect.suspend(() => {
        n++
        log.push("acq" + n)
        const id = n
        if (mode === "fail") return Effect.fail("bad" + id)
        if (mode === "die") return Effect.die("die" + id)
        return Effect.succeed("r" + id)
      }), (v) => Effect.sync(() => log.push("rel:" + v)))
      const outer = yield* Scope.make()
      const madeRaw = yield* Effect.exit(Scope.provide(outer)(spec.auto !== undefined ? Resource.auto(acq, Schedule.spaced(spec.auto)) : Resource.manual(acq)))
      const settle = function*() { for (let i = 0; i < 20; i++) yield* Effect.yieldNow }
      yield* settle()
      const made = Exit.isSuccess(madeRaw) ? Exit.succeed(null) : madeRaw
      const steps = [{ t: ["init"], r: showExit(made), log: log.slice() }]
      if (Exit.isSuccess(madeRaw)) {
        const res = madeRaw.value
        for (const s of spec.steps) {
          const e = { t: s }
          switch (s[0]) {
            case "get": e.r = showExit(yield* Effect.exit(Resource.get(res))); break
            case "refresh": e.r = showExit(yield* Effect.exit(Resource.refresh(res))); break
            case "mode": mode = s[1]; break
            case "adjust": yield* TestClock.adjust(s[1]); break
            case "closeScope": yield* Scope.close(outer, Exit.void); break
            case "settle": break
            default: throw new Error("state oracle: unknown resource step " + s[0])
          }
          yield* settle()
          e.log = log.slice()
          steps.push(e)
        }
      }
      yield* Scope.close(outer, Exit.void)
      yield* settle()
      return { steps, end: log.slice() }
    }).pipe(Effect.provide(TestClock.layer()))))
    const addRes = async (id, spec) => out.push({ id: "resource/" + id, op: "resource", in: spec, out: await runResource(spec) })
    await addRes("manual-caches", { steps: [["get"], ["get"], ["get"]] })
    await addRes("manual-refresh", { steps: [["get"], ["refresh"], ["get"], ["refresh"], ["get"]] })
    await addRes("manual-refresh-failure-keeps-old", { steps: [["mode", "fail"], ["refresh"], ["get"], ["mode", "ok"], ["refresh"], ["get"]] })
    await addRes("manual-refresh-defect-keeps-old", { steps: [["mode", "die"], ["refresh"], ["get"], ["mode", "ok"], ["get"]] })
    // Replaces an initial-acquire-failure case: Effect's Resource.manual stores a failed
    // initial acquisition and surfaces it from `get`, while Resource::manual returns the
    // initial failure to its caller, so that scenario is not replayable on the public API.
    await addRes("manual-refresh-failure-then-defect", { steps: [["mode", "fail"], ["refresh"], ["mode", "die"], ["refresh"], ["get"], ["mode", "ok"], ["refresh"], ["get"]] })
    await addRes("manual-close-scope", { steps: [["refresh"], ["closeScope"], ["refresh"]] })
    await addRes("auto-scheduled", { auto: 100, steps: [["get"], ["adjust", 99], ["get"], ["adjust", 1], ["get"], ["adjust", 100], ["get"], ["adjust", 250], ["get"]] })
    await addRes("auto-failed-refresh-keeps-old", { auto: 100, steps: [["mode", "fail"], ["adjust", 100], ["get"], ["adjust", 100], ["get"], ["mode", "ok"], ["adjust", 100], ["get"]] })
    await addRes("auto-close-stops-refresh", { auto: 100, steps: [["adjust", 100], ["get"], ["closeScope"], ["adjust", 500], ["get"]] })
    await addRes("auto-manual-refresh-between", { auto: 100, steps: [["refresh"], ["get"], ["adjust", 100], ["get"], ["closeScope"]] })
    await addRes("manual-multiple-refreshes", { steps: [["get"], ["refresh"], ["refresh"], ["refresh"], ["get"]] })
    await addRes("manual-fail-fail-ok", { steps: [["mode", "fail"], ["refresh"], ["refresh"], ["get"], ["mode", "ok"], ["refresh"], ["get"]] })
    await addRes("manual-die-then-ok", { steps: [["mode", "die"], ["refresh"], ["get"], ["mode", "ok"], ["refresh"], ["get"]] })
    await addRes("manual-get-after-closeScope", { steps: [["get"], ["closeScope"], ["get"]] })
    await addRes("auto-multiple-cycles", { auto: 50, steps: [["get"], ["adjust", 50], ["get"], ["adjust", 50], ["get"], ["adjust", 50], ["get"]] })
    await addRes("auto-die-keeps-old", { auto: 100, steps: [["mode", "die"], ["adjust", 100], ["get"], ["mode", "ok"], ["adjust", 100], ["get"]] })
    await addRes("auto-fail-die-ok-recovery", { auto: 100, steps: [["mode", "fail"], ["adjust", 100], ["mode", "die"], ["adjust", 100], ["get"], ["mode", "ok"], ["adjust", 100], ["get"]] })
    await addRes("auto-zero-adjust-no-refresh", { auto: 100, steps: [["get"], ["adjust", 0], ["get"], ["adjust", 50], ["get"]] })
    await addRes("auto-manual-refresh-fails-keeps-old", { auto: 100, steps: [["mode", "fail"], ["refresh"], ["get"], ["mode", "ok"], ["adjust", 100], ["get"]] })
    await addRes("auto-close-immediately", { auto: 100, steps: [["closeScope"], ["adjust", 300], ["get"]] })
    return out
  }
}