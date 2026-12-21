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
    return out
  }
}