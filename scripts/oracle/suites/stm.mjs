// Stm: Effect 4.2.0's transactional data structures (TxRef, TxQueue,
// TxHashMap, TxHashSet, TxChunk, TxPriorityQueue, TxSemaphore, TxDeferred).
// A case is a sequence of transactions on one structure; each transaction
// runs its operations atomically and may abort at the end (its writes must
// then be rolled back). Results are recorded per operation (maps and sets
// as sorted arrays, since their iteration order is an implementation detail).
// The "blocking" cases run each transaction on a fiber and record when
// retried (blocked) transactions wake and complete. The MoonBit side replays
// the scripts in Stm/oracle_stm_test.mbt.

export const suite = {
  name: "stm",
  pkg: "Stm",
  async cases({ load, rng }) {
    const Effect = await load("Effect")
    const Option = await load("Option")
    const Chunk = await load("Chunk")
    const HashSet = await load("HashSet")
    const Order = await load("Order")
    const Exit = await load("Exit")
    const Result = await load("Result")
    const TxRef = await load("TxRef")
    const TxQueue = await load("TxQueue")
    const TxHashMap = await load("TxHashMap")
    const TxHashSet = await load("TxHashSet")
    const TxChunk = await load("TxChunk")
    const TxPriorityQueue = await load("TxPriorityQueue")
    const TxSemaphore = await load("TxSemaphore")
    const TxDeferred = await load("TxDeferred")
    const opt = (o) => (Option.isSome(o) ? o.value : null)
    const sorted = (xs) => [...xs].sort((a, b) => (JSON.stringify(a) < JSON.stringify(b) ? -1 : JSON.stringify(a) > JSON.stringify(b) ? 1 : 0))
    const arr = (c) => Array.from(c)
    const setOf = (s) => Effect.map(TxHashSet.toHashSet(s), (h) => sorted(arr(h)))

    const makers = {
      ref: (spec) => TxRef.make(spec.init),
      queue: (spec) => spec.strategy === "dropping" ? TxQueue.dropping(spec.cap) : spec.strategy === "sliding" ? TxQueue.sliding(spec.cap) : spec.strategy === "unbounded" ? TxQueue.unbounded() : TxQueue.bounded(spec.cap),
      map: (spec) => TxHashMap.make(...spec.init),
      set: (spec) => TxHashSet.make(...spec.init),
      chunk: (spec) => TxChunk.fromIterable(spec.init),
      pq: (spec) => TxPriorityQueue.fromIterable(Order.Number, spec.init),
      sem: (spec) => TxSemaphore.make(spec.permits),
      deferred: () => TxDeferred.make(),
      pair: (spec) => Effect.all([TxRef.make(spec.init[0]), TxRef.make(spec.init[1])])
    }
    const run = (kind, s, o) => {
      const a = o.args ?? []
      switch (kind + "." + o.o) {
        case "ref.get": return TxRef.get(s)
        case "ref.set": return Effect.as(TxRef.set(s, a[0]), null)
        case "ref.update": return Effect.as(TxRef.update(s, (x) => x + a[0]), null)
        case "ref.modify": return TxRef.modify(s, (x) => [x, x + a[0]])
        case "queue.offer": return TxQueue.offer(s, a[0])
        case "queue.offerAll": return Effect.map(TxQueue.offerAll(s, a[0]), arr)
        case "queue.poll": return Effect.map(TxQueue.poll(s), opt)
        case "queue.takeAll": return Effect.map(TxQueue.takeAll(s), arr)
        case "queue.peek": return TxQueue.peek(s)
        case "queue.size": return TxQueue.size(s)
        case "queue.isFull": return TxQueue.isFull(s)
        case "queue.isEmpty": return TxQueue.isEmpty(s)
        case "queue.isNonEmpty": return TxQueue.isNonEmpty(s)
        case "queue.clear": return Effect.map(TxQueue.clear(s), arr)
        case "map.set": return Effect.as(TxHashMap.set(s, a[0], a[1]), null)
        case "map.get": return Effect.map(TxHashMap.get(s, a[0]), opt)
        case "map.has": return TxHashMap.has(s, a[0])
        case "map.remove": return TxHashMap.remove(s, a[0])
        case "map.modify": return Effect.map(TxHashMap.modify(s, a[0], (v) => v + a[1]), opt)
        case "map.size": return TxHashMap.size(s)
        case "map.isEmpty": return TxHashMap.isEmpty(s)
        case "map.clear": return Effect.as(TxHashMap.clear(s), null)
        case "map.entries": return Effect.map(TxHashMap.entries(s), (e) => sorted(arr(e)))
        case "map.removeMany": return Effect.as(TxHashMap.removeMany(s, a[0]), null)
        case "map.setMany": return Effect.as(TxHashMap.setMany(s, a[0]), null)
        case "map.isNonEmpty": return TxHashMap.isNonEmpty(s)
        case "map.keys": return Effect.map(TxHashMap.keys(s), (ks) => sorted(arr(ks)))
        case "map.values": return Effect.map(TxHashMap.values(s), (vs) => arr(vs).sort((a, b) => a - b))
        case "map.everyGt": return TxHashMap.every(s, (v) => v > a[0])
        case "map.someGt": return TxHashMap.some(s, (v) => v > a[0])
        case "map.filterGt": return Effect.flatMap(TxHashMap.filter(s, (v) => v > a[0]), (m) => Effect.map(TxHashMap.entries(m), (e) => sorted(arr(e))))
        case "map.mapAdd": return Effect.flatMap(TxHashMap.map(s, (v) => v + a[0]), (m) => Effect.map(TxHashMap.entries(m), (e) => sorted(arr(e))))
        case "map.reduceSum": return TxHashMap.reduce(s, 0, (acc, v) => acc + v)
        case "set.add": return Effect.as(TxHashSet.add(s, a[0]), null)
        case "set.remove": return TxHashSet.remove(s, a[0])
        case "set.has": return TxHashSet.has(s, a[0])
        case "set.size": return TxHashSet.size(s)
        case "set.clear": return Effect.as(TxHashSet.clear(s), null)
        case "set.values": return setOf(s)
        case "set.union": return Effect.flatMap(Effect.flatMap(TxHashSet.make(...a[0]), (o) => TxHashSet.union(s, o)), setOf)
        case "set.intersection": return Effect.flatMap(Effect.flatMap(TxHashSet.make(...a[0]), (o) => TxHashSet.intersection(s, o)), setOf)
        case "set.difference": return Effect.flatMap(Effect.flatMap(TxHashSet.make(...a[0]), (o) => TxHashSet.difference(s, o)), setOf)
        case "set.isSubset": return Effect.flatMap(TxHashSet.make(...a[0]), (o) => TxHashSet.isSubset(s, o))
        case "set.isEmpty": return TxHashSet.isEmpty(s)
        case "set.isNonEmpty": return TxHashSet.isNonEmpty(s)
        case "set.everyGt": return TxHashSet.every(s, (v) => v > a[0])
        case "set.someGt": return TxHashSet.some(s, (v) => v > a[0])
        case "set.filterEven": return Effect.flatMap(TxHashSet.filter(s, (v) => v % 2 === 0), setOf)
        case "set.mapDouble": return Effect.flatMap(TxHashSet.map(s, (v) => v * 2), setOf)
        case "set.reduceSum": return TxHashSet.reduce(s, 0, (acc, v) => acc + v)
        case "chunk.get": return Effect.map(TxChunk.get(s), arr)
        case "chunk.append": return Effect.as(TxChunk.append(s, a[0]), null)
        case "chunk.prepend": return Effect.as(TxChunk.prepend(s, a[0]), null)
        case "chunk.appendAll": return Effect.as(TxChunk.appendAll(s, Chunk.fromIterable(a[0])), null)
        case "chunk.prependAll": return Effect.as(TxChunk.prependAll(s, Chunk.fromIterable(a[0])), null)
        case "chunk.take": return Effect.as(TxChunk.take(s, a[0]), null)
        case "chunk.drop": return Effect.as(TxChunk.drop(s, a[0]), null)
        case "chunk.slice": return Effect.as(TxChunk.slice(s, a[0], a[1]), null)
        case "chunk.size": return TxChunk.size(s)
        case "chunk.isEmpty": return TxChunk.isEmpty(s)
        case "chunk.isNonEmpty": return TxChunk.isNonEmpty(s)
        case "chunk.filterEven": return Effect.as(TxChunk.filter(s, (x) => x % 2 === 0), null)
        case "chunk.mapDouble": return Effect.as(TxChunk.map(s, (x) => x * 2), null)
        case "pq.offer": return Effect.as(TxPriorityQueue.offer(s, a[0]), null)
        case "pq.offerAll": return Effect.as(TxPriorityQueue.offerAll(s, a[0]), null)
        case "pq.takeOption": return Effect.map(TxPriorityQueue.takeOption(s), opt)
        case "pq.peekOption": return Effect.map(TxPriorityQueue.peekOption(s), opt)
        case "pq.takeUpTo": return Effect.map(TxPriorityQueue.takeUpTo(s, a[0]), arr)
        case "pq.takeAll": return Effect.map(TxPriorityQueue.takeAll(s), arr)
        case "pq.removeIfEven": return Effect.as(TxPriorityQueue.removeIf(s, (x) => x % 2 === 0), null)
        case "pq.retainIfLess": return Effect.as(TxPriorityQueue.retainIf(s, (x) => x < a[0]), null)
        case "pq.size": return TxPriorityQueue.size(s)
        case "pq.toArray": return Effect.map(TxPriorityQueue.toArray(s), arr)
        case "pq.isEmpty": return TxPriorityQueue.isEmpty(s)
        case "pq.isNonEmpty": return TxPriorityQueue.isNonEmpty(s)
        case "sem.available": return TxSemaphore.available(s)
        case "sem.capacity": return TxSemaphore.capacity(s)
        case "sem.tryAcquire": return TxSemaphore.tryAcquire(s)
        case "sem.tryAcquireN": return TxSemaphore.tryAcquireN(s, a[0])
        case "sem.release": return Effect.as(TxSemaphore.release(s), null)
        case "sem.releaseN": return Effect.as(TxSemaphore.releaseN(s, a[0]), null)
        case "deferred.succeed": return TxDeferred.succeed(s, a[0])
        case "deferred.fail": return TxDeferred.fail(s, a[0])
        case "deferred.poll": return Effect.map(TxDeferred.poll(s), (o) => Option.isSome(o) ? (Result.isSuccess(o.value) ? { ok: o.value.success } : { err: o.value.failure }) : null)
        case "pair.get": return Effect.all([TxRef.get(s[0]), TxRef.get(s[1])])
        case "pair.set": return Effect.as(Effect.all([TxRef.set(s[0], a[0]), TxRef.set(s[1], a[1])]), null)
        case "pair.swap": return Effect.gen(function*() { const x = yield* TxRef.get(s[0]); const y = yield* TxRef.get(s[1]); yield* TxRef.set(s[0], y); yield* TxRef.set(s[1], x); return [y, x] })
        case "pair.transferOrFail": return Effect.gen(function*() { const x = yield* TxRef.get(s[0]); if (x < a[0]) return yield* Effect.fail("insufficient"); yield* TxRef.set(s[0], x - a[0]); yield* TxRef.update(s[1], (y) => y + a[0]); return [x - a[0], yield* TxRef.get(s[1])] })
      }
      throw new Error("unknown op " + kind + "." + o.o)
    }
    const runCase = async (spec) => Effect.runPromise(Effect.gen(function*() {
      const s = yield* makers[spec.kind](spec)
      const results = []
      for (const step of spec.steps) {
        const body = Effect.gen(function*() {
          const rs = []
          for (const o of step.ops) rs.push(yield* run(spec.kind, s, o))
          if (step.abort) return yield* Effect.fail("abort")
          return rs
        })
        const exit = yield* Effect.exit(Effect.tx(body))
        results.push(Exit.isSuccess(exit) ? exit.value : { aborted: true })
      }
      return results
    }))
    const out = []
    const add = async (id, spec) => {
      let res
      try { res = await runCase(spec) } catch (e) { res = { raised: true } }
      out.push({ id: spec.kind + "/" + id, op: "script", in: spec, out: res })
    }
    const op = (o, ...args) => (args.length ? { o, args } : { o })
    const tx = (...ops) => ({ ops })
    const abort = (...ops) => ({ ops, abort: true })

    await add("basic", { kind: "ref", init: 1, steps: [tx(op("get")), tx(op("set", 5), op("get")), tx(op("update", 3), op("modify", 10), op("get"))] })
    await add("rollback", { kind: "ref", init: 1, steps: [abort(op("set", 99), op("get")), tx(op("get")), abort(op("update", 5)), tx(op("modify", 1), op("get"))] })

    for (const strategy of ["bounded", "dropping", "sliding", "unbounded"]) {
      // A bounded queue blocks (retries) when full, so its capacities leave room.
      await add(strategy + "-offers", { kind: "queue", strategy, cap: strategy === "bounded" ? 5 : 3, steps: [tx(op("offer", 1), op("offer", 2)), tx(op("offerAll", [3, 4, 5])), tx(op("size"), op("isFull"), op("peek")), tx(op("poll"), op("poll")), tx(op("offer", 6), op("takeAll")), tx(op("poll"), op("isEmpty"))] })
      await add(strategy + "-rollback", { kind: "queue", strategy, cap: strategy === "bounded" ? 3 : 2, steps: [tx(op("offer", 1)), abort(op("offer", 2), op("poll")), tx(op("size"), op("takeAll")), abort(op("offerAll", [7, 8, 9])), tx(op("clear"), op("size"))] })
    }
    await add("bounded-full", { kind: "queue", strategy: "bounded", cap: 2, steps: [tx(op("offer", 1), op("offer", 2), op("isFull")), tx(op("offerAll", [])), tx(op("clear"), op("isFull"))] })

    await add("basic", { kind: "map", init: [["a", 1], ["b", 2]], steps: [tx(op("get", "a"), op("get", "z"), op("has", "b"), op("size")), tx(op("set", "c", 3), op("set", "a", 10), op("entries")), tx(op("remove", "b"), op("remove", "b"), op("modify", "a", 5), op("modify", "q", 1), op("entries"))] })
    await add("bulk", { kind: "map", init: [], steps: [tx(op("setMany", [["x", 1], ["y", 2], ["z", 3]]), op("size")), tx(op("removeMany", ["x", "q"]), op("entries")), tx(op("clear"), op("isEmpty"), op("size"))] })
    await add("rollback", { kind: "map", init: [["a", 1]], steps: [abort(op("set", "b", 2), op("remove", "a")), tx(op("entries")), abort(op("clear")), tx(op("modify", "a", 1), op("entries"))] })

    await add("basic", { kind: "set", init: [1, 2, 3], steps: [tx(op("has", 2), op("has", 9), op("size")), tx(op("add", 4), op("add", 2), op("remove", 1), op("remove", 1), op("values")), tx(op("union", [3, 9]), op("intersection", [3, 4, 9]), op("difference", [2]), op("isSubset", [2, 3, 4, 5]), op("isSubset", [2]))] })
    await add("rollback", { kind: "set", init: [1], steps: [abort(op("add", 2), op("remove", 1)), tx(op("values")), abort(op("clear")), tx(op("size"))] })

    await add("basic", { kind: "chunk", init: [1, 2, 3], steps: [tx(op("get"), op("size")), tx(op("append", 4), op("prepend", 0), op("get")), tx(op("appendAll", [5, 6]), op("prependAll", [-2, -1]), op("get")), tx(op("take", 7), op("get")), tx(op("drop", 2), op("get")), tx(op("slice", 1, 3), op("get"), op("size"))] })
    await add("transform", { kind: "chunk", init: [1, 2, 3, 4, 5, 6], steps: [tx(op("filterEven"), op("get")), tx(op("mapDouble"), op("get")), tx(op("take", 0), op("isEmpty")), tx(op("drop", 5), op("get"))] })
    await add("edges", { kind: "chunk", init: [1, 2, 3], steps: [tx(op("take", -1), op("get")), tx(op("appendAll", [4, 5])), tx(op("drop", -2), op("get")), tx(op("slice", 3, 1), op("get")), tx(op("take", 100), op("get"))] })
    await add("rollback", { kind: "chunk", init: [1], steps: [abort(op("append", 2), op("prepend", 0)), tx(op("get")), abort(op("take", 0)), tx(op("get"))] })

    await add("basic", { kind: "pq", init: [5, 1, 3], steps: [tx(op("peekOption"), op("size")), tx(op("offer", 0), op("offerAll", [4, 2, 2]), op("toArray")), tx(op("takeOption"), op("takeOption"), op("takeUpTo", 2)), tx(op("takeAll"), op("takeOption"), op("peekOption"))] })
    await add("filters", { kind: "pq", init: [6, 1, 4, 3, 2, 5], steps: [tx(op("removeIfEven"), op("toArray")), tx(op("offerAll", [10, 0])), tx(op("retainIfLess", 5), op("toArray"), op("size"))] })
    await add("rollback", { kind: "pq", init: [2, 1], steps: [abort(op("takeOption"), op("offer", 0)), tx(op("toArray")), abort(op("takeAll")), tx(op("size"))] })

    await add("basic", { kind: "sem", permits: 3, steps: [tx(op("available"), op("capacity")), tx(op("tryAcquire"), op("tryAcquireN", 2), op("available")), tx(op("tryAcquire")), tx(op("release"), op("available")), tx(op("releaseN", 2), op("available")), tx(op("tryAcquireN", 4), op("tryAcquireN", 3), op("available"))] })
    await add("rollback", { kind: "sem", permits: 2, steps: [abort(op("tryAcquireN", 2)), tx(op("available")), tx(op("tryAcquire")), abort(op("release")), tx(op("available"))] })

    await add("succeed", { kind: "deferred", steps: [tx(op("poll")), tx(op("succeed", 1), op("poll")), tx(op("succeed", 2), op("fail", "e"), op("poll"))] })
    await add("fail", { kind: "deferred", steps: [tx(op("fail", "boom"), op("poll")), tx(op("succeed", 1), op("poll"))] })
    await add("rollback", { kind: "deferred", steps: [abort(op("succeed", 1)), tx(op("poll")), tx(op("fail", "x")), tx(op("poll"))] })

    // Sampled scripts over queue / map / chunk / pq.
    const r = rng(0x57a)
    const pick = (xs) => xs[Math.floor(r() * xs.length)]
    const int = (lo, hi) => lo + Math.floor(r() * (hi - lo + 1))
    const gen = {
      queue: () => pick([() => op("offer", int(0, 9)), () => op("offerAll", [int(0, 9), int(0, 9)]), () => op("poll"), () => op("size"), () => op("isFull"), () => op("clear")])(),
      map: () => pick([() => op("set", pick(["a", "b", "c", "d"]), int(0, 9)), () => op("get", pick(["a", "b", "c", "d"])), () => op("remove", pick(["a", "b", "c", "d"])), () => op("modify", pick(["a", "b", "c"]), int(1, 3)), () => op("size"), () => op("entries")])(),
      chunk: () => pick([() => op("append", int(0, 9)), () => op("prepend", int(0, 9)), () => op("take", int(0, 5)), () => op("drop", int(0, 3)), () => op("slice", int(0, 3), int(0, 5)), () => op("get"), () => op("size")])(),
      pq: () => pick([() => op("offer", int(0, 9)), () => op("takeOption"), () => op("peekOption"), () => op("takeUpTo", int(0, 3)), () => op("size"), () => op("toArray")])()
    }
    for (let n = 0; n < 80; n++) {
      const kind = pick(["queue", "map", "chunk", "pq"])
      const steps = Array.from({ length: int(2, 6) }, () => ({ ops: Array.from({ length: int(1, 4) }, gen[kind]), ...(r() < 0.25 ? { abort: true } : {}) }))
      const spec = { kind, steps }
      if (kind === "queue") Object.assign(spec, { strategy: pick(["dropping", "sliding", "unbounded"]), cap: int(1, 4) })
      if (kind === "map") spec.init = [["a", 1]]
      if (kind === "chunk" || kind === "pq") spec.init = [int(0, 9), int(0, 9)]
      spec.steps.push({ ops: [kind === "map" ? op("entries") : kind === "queue" ? op("size") : kind === "chunk" ? op("get") : op("toArray")] })
      await add("sampled-" + n, spec)
    }

    // ---- Blocking transactions (op "blocking") ----
    // Every step runs as its own transaction on a fiber (steps that name an
    // owner with "as" run one after the other on that owner's fiber, which is
    // the lock's identity for TxReentrantLock). A step that retries waits until
    // a TxRef it read is written by a later commit. Each step records the
    // transactions that completed while it ran, in completion order, as
    // [stepIndex, result]; failures are {aborted}, {done: "end"}, {failed: e},
    // {interrupted: true} or {died: message}.
    const Cause = await load("Cause")
    const Queue = await load("Queue")
    const TxReentrantLock = await load("TxReentrantLock")
    const TxPubSub = await load("TxPubSub")
    const TxSubscriptionRef = await load("TxSubscriptionRef")
    const classify = (exit) => {
      if (Exit.isSuccess(exit)) return exit.value
      const rs = exit.cause.reasons
      const f = rs.find(Cause.isFailReason)
      if (f) {
        if (f.error === "abort") return { aborted: true }
        if (Cause.isDone(f.error)) return { done: "end" }
        return { failed: f.error }
      }
      const d = rs.find(Cause.isDieReason)
      if (d) return { died: d.defect instanceof Error ? d.defect.message : String(d.defect) }
      return { interrupted: true }
    }
    const bmakers = {
      ...makers,
      lock: () => TxReentrantLock.make(),
      pubsub: (spec) => spec.strategy === "dropping" ? TxPubSub.dropping(spec.cap) : spec.strategy === "sliding" ? TxPubSub.sliding(spec.cap) : spec.strategy === "unbounded" ? TxPubSub.unbounded() : TxPubSub.bounded(spec.cap),
      subref: (spec) => TxSubscriptionRef.make(spec.init)
    }
    const nul = (e) => Effect.as(e, null)
    const brun = (kind, s, subs, o) => {
      const a = o.args ?? []
      const sub = () => subs[a[0]]
      switch (kind + "." + o.o) {
        case "ref.awaitAtLeast": return Effect.flatMap(TxRef.get(s), (v) => v >= a[0] ? Effect.succeed(v) : Effect.txRetry)
        case "queue.take": return TxQueue.take(s)
        case "queue.peek": return TxQueue.peek(s)
        case "queue.takeAll": return Effect.map(TxQueue.takeAll(s), arr)
        case "queue.takeN": return TxQueue.takeN(s, a[0])
        case "queue.takeBetween": return TxQueue.takeBetween(s, a[0], a[1])
        case "queue.clear": return TxQueue.clear(s)
        case "queue.end": return TxQueue.end(s)
        case "queue.fail": return TxQueue.fail(s, a[0])
        case "queue.interrupt": return TxQueue.interrupt(s)
        case "queue.shutdown": return TxQueue.shutdown(s)
        case "queue.isOpen": return TxQueue.isOpen(s)
        case "queue.isClosing": return TxQueue.isClosing(s)
        case "queue.isDone": return TxQueue.isDone(s)
        case "queue.isShutdown": return TxQueue.isShutdown(s)
        case "queue.awaitCompletion": return nul(TxQueue.awaitCompletion(s))
        case "sem.acquire": return nul(TxSemaphore.acquire(s))
        case "sem.acquireN": return nul(TxSemaphore.acquireN(s, a[0]))
        case "deferred.await": return TxDeferred.await(s)
        case "pq.take": return TxPriorityQueue.take(s)
        case "pair.transfer": return Effect.gen(function*() { const x = yield* TxRef.get(s[0]); if (x < a[0]) return yield* Effect.txRetry; yield* TxRef.set(s[0], x - a[0]); yield* TxRef.update(s[1], (y) => y + a[0]); return [x - a[0], yield* TxRef.get(s[1])] })
        case "pair.awaitSumAtLeast": return Effect.gen(function*() { const sum = (yield* TxRef.get(s[0])) + (yield* TxRef.get(s[1])); if (sum < a[0]) return yield* Effect.txRetry; return sum })
        case "lock.acquireRead": return TxReentrantLock.acquireRead(s)
        case "lock.acquireWrite": return TxReentrantLock.acquireWrite(s)
        case "lock.releaseRead": return TxReentrantLock.releaseRead(s)
        case "lock.releaseWrite": return TxReentrantLock.releaseWrite(s)
        case "lock.readLocks": return TxReentrantLock.readLocks(s)
        case "lock.writeLocks": return TxReentrantLock.writeLocks(s)
        case "lock.locked": return TxReentrantLock.locked(s)
        case "lock.readLocked": return TxReentrantLock.readLocked(s)
        case "lock.writeLocked": return TxReentrantLock.writeLocked(s)
        case "pubsub.subscribe": return Effect.map(TxPubSub.acquireSubscriber(s), (q) => subs.push(q) - 1)
        case "pubsub.unsubscribe": return nul(TxPubSub.releaseSubscriber(s, sub()))
        case "pubsub.publish": return TxPubSub.publish(s, a[0])
        case "pubsub.publishAll": return TxPubSub.publishAll(s, a[0])
        case "pubsub.size": return TxPubSub.size(s)
        case "pubsub.capacity": return Effect.succeed(TxPubSub.capacity(s))
        case "pubsub.isEmpty": return TxPubSub.isEmpty(s)
        case "pubsub.isFull": return TxPubSub.isFull(s)
        case "pubsub.isShutdown": return TxPubSub.isShutdown(s)
        case "pubsub.shutdown": return nul(TxPubSub.shutdown(s))
        case "pubsub.awaitShutdown": return nul(TxPubSub.awaitShutdown(s))
        case "subref.get": return TxSubscriptionRef.get(s)
        case "subref.set": return nul(TxSubscriptionRef.set(s, a[0]))
        case "subref.update": return nul(TxSubscriptionRef.update(s, (x) => x + a[0]))
        case "subref.modify": return TxSubscriptionRef.modify(s, (x) => [x, x + a[0]])
        case "subref.getAndSet": return TxSubscriptionRef.getAndSet(s, a[0])
        case "subref.getAndUpdate": return TxSubscriptionRef.getAndUpdate(s, (x) => x + a[0])
        case "subref.updateAndGet": return TxSubscriptionRef.updateAndGet(s, (x) => x + a[0])
        // TxSubscriptionRef.changes without its Scope: subscribe, then offer the current value.
        case "subref.subscribe": return Effect.gen(function*() {
          const q = yield* TxPubSub.acquireSubscriber(s.pubsub)
          yield* TxQueue.offer(q, yield* TxSubscriptionRef.get(s))
          return subs.push(q) - 1
        })
        case "subref.unsubscribe": return nul(TxPubSub.releaseSubscriber(s.pubsub, sub()))
      }
      if (kind === "pubsub" || kind === "subref") {
        switch (o.o) {
          case "take": return TxQueue.take(sub())
          case "poll": return Effect.map(TxQueue.poll(sub()), opt)
          case "takeAll": return Effect.map(TxQueue.takeAll(sub()), arr)
          case "subSize": return TxQueue.size(sub())
        }
      }
      return run(kind, s, o)
    }
    const runBlocking = (spec) => Effect.runPromise(Effect.gen(function*() {
      const made = yield* Effect.exit(bmakers[spec.kind](spec))
      if (Exit.isFailure(made)) return { make: classify(made) }
      const s = made.value
      const subs = []
      const log = []
      const out = []
      const workers = new Map()
      for (let i = 0; i < spec.steps.length; i++) {
        const step = spec.steps[i]
        const owner = step.as ?? "#" + i
        if (!workers.has(owner)) {
          const q = yield* Queue.unbounded()
          yield* Effect.forkChild(Effect.forever(Effect.flatMap(Queue.take(q), (job) => job)))
          workers.set(owner, q)
        }
        const body = Effect.gen(function*() {
          const rs = []
          for (const o of step.ops) rs.push(yield* brun(spec.kind, s, subs, o))
          if (step.abort) return yield* Effect.fail("abort")
          return rs
        })
        const job = Effect.flatMap(Effect.exit(Effect.tx(body)), (exit) => Effect.sync(() => log.push([i, classify(exit)])))
        yield* Queue.offer(workers.get(owner), job)
        for (let k = 0; k < 100; k++) yield* Effect.yieldNow
        out.push(log.splice(0))
      }
      return out
    }))
    const addB = async (id, spec, tags) => {
      out.push({ id: "blocking/" + spec.kind + "/" + id, op: "blocking", in: spec, out: await runBlocking(spec), ...(tags ? { tags } : {}) })
    }
    const st = (...ops) => ({ ops })
    const as = (owner, ...ops) => ({ ops, as: owner })
    const ab = (...ops) => ({ ops, abort: true })

    // TxQueue
    await addB("take-wakes", { kind: "queue", strategy: "unbounded", steps: [st(op("take")), st(op("offer", 1)), st(op("take"), op("take")), st(op("offer", 2)), st(op("offer", 3)), st(op("size"))] })
    await addB("two-takers", { kind: "queue", strategy: "unbounded", steps: [st(op("take")), st(op("take")), st(op("offerAll", [1, 2])), st(op("take")), st(op("take")), st(op("offer", 5)), st(op("offer", 6)), st(op("size"))] })
    await addB("peek", { kind: "queue", strategy: "bounded", cap: 2, steps: [st(op("peek")), st(op("offer", 7)), st(op("size"), op("peek"))] })
    await addB("take-all", { kind: "queue", strategy: "bounded", cap: 3, steps: [st(op("takeAll")), st(op("offer", 4)), st(op("offerAll", [5, 6])), st(op("takeAll")), st(op("isEmpty"))] })
    await addB("take-n", { kind: "queue", strategy: "bounded", cap: 3, steps: [st(op("offer", 1)), st(op("takeN", 2)), st(op("offer", 2)), st(op("takeN", 0), op("takeN", -1)), st(op("takeN", 5)), st(op("offerAll", [3, 4])), st(op("offer", 5)), st(op("size"))] })
    await addB("take-between", { kind: "queue", strategy: "unbounded", steps: [st(op("offer", 1)), st(op("takeBetween", 2, 4)), st(op("offerAll", [2, 3, 4, 5, 6])), st(op("takeBetween", 0, 3), op("takeBetween", 3, 1), op("takeBetween", 1, 2)), st(op("size"))] })
    await addB("bounded-offer", { kind: "queue", strategy: "bounded", cap: 2, steps: [st(op("offer", 1), op("offer", 2)), st(op("offer", 3)), st(op("offerAll", [4])), st(op("poll")), st(op("size")), st(op("takeAll")), st(op("size"))] })
    await addB("zero-capacity", { kind: "queue", strategy: "bounded", cap: 0, steps: [st(op("isFull"), op("size")), st(op("offer", 1)), st(op("poll"))] })
    await addB("zero-capacity-dropping", { kind: "queue", strategy: "dropping", cap: 0, steps: [st(op("offer", 1), op("size"), op("isFull"))] })
    await addB("zero-capacity-sliding", { kind: "queue", strategy: "sliding", cap: 0, steps: [st(op("offer", 1), op("offer", 2), op("size"), op("isFull"))] })
    await addB("end", { kind: "queue", strategy: "unbounded", steps: [st(op("offerAll", [1, 2])), st(op("end"), op("end")), st(op("isOpen"), op("isClosing"), op("isDone"), op("isShutdown")), st(op("offer", 3), op("offerAll", [4])), st(op("take")), st(op("take")), st(op("isClosing"), op("isDone"), op("isShutdown")), st(op("take")), st(op("clear")), st(op("poll"), op("size"))] })
    await addB("end-wakes-taker", { kind: "queue", strategy: "unbounded", steps: [st(op("take")), st(op("takeAll")), st(op("peek")), st(op("end")), st(op("isDone"))] })
    await addB("fail", { kind: "queue", strategy: "unbounded", steps: [st(op("offerAll", [1, 2])), st(op("fail", "boom"), op("fail", "again")), st(op("size"), op("isDone")), st(op("take")), st(op("poll")), st(op("clear")), st(op("takeN", 1)), st(op("offer", 1)), st(op("end"))] })
    await addB("fail-wakes-taker", { kind: "queue", strategy: "unbounded", steps: [st(op("takeBetween", 2, 3)), st(op("offer", 1)), st(op("fail", "x")), st(op("size"))] })
    await addB("shutdown", { kind: "queue", strategy: "bounded", cap: 4, steps: [st(op("offerAll", [1, 2])), st(op("takeN", 3)), st(op("shutdown")), st(op("isShutdown"), op("isDone"), op("size")), st(op("take")), st(op("shutdown"), op("end"), op("clear"))] })
    await addB("interrupt-closing", { kind: "queue", strategy: "unbounded", steps: [st(op("offerAll", [1, 2])), st(op("interrupt")), st(op("isClosing"), op("isDone")), st(op("poll")), st(op("take")), st(op("isDone")), st(op("take")), st(op("clear"))] })
    await addB("closing-take-between", { kind: "queue", strategy: "unbounded", steps: [st(op("offer", 1)), st(op("end")), st(op("takeBetween", 2, 3)), st(op("isDone")), st(op("takeBetween", 1, 1))] })
    await addB("closing-take-n", { kind: "queue", strategy: "unbounded", steps: [st(op("offerAll", [1, 2, 3])), st(op("end")), st(op("takeN", 2)), st(op("isDone")), st(op("takeN", 2)), st(op("isDone"))] })
    await addB("closing-clear", { kind: "queue", strategy: "unbounded", steps: [st(op("offerAll", [1, 2])), st(op("end")), st(op("clear")), st(op("isDone")), st(op("clear"))] })
    await addB("await-completion", { kind: "queue", strategy: "unbounded", steps: [st(op("awaitCompletion")), st(op("offer", 1)), st(op("end")), st(op("isDone")), st(op("take")), st(op("awaitCompletion"))] })
    await addB("retry-rolls-back", { kind: "queue", strategy: "unbounded", steps: [st(op("offer", 1), op("take"), op("take")), st(op("size")), st(op("offer", 9)), st(op("size"))] })
    await addB("abort-after-wake", { kind: "queue", strategy: "unbounded", steps: [ab(op("take")), st(op("offer", 1)), st(op("size"))] })

    // TxSemaphore
    await addB("acquire", { kind: "sem", permits: 1, steps: [st(op("acquire")), st(op("acquire")), st(op("available")), st(op("release")), st(op("available")), st(op("release"), op("available"))] })
    await addB("acquire-n", { kind: "sem", permits: 3, steps: [st(op("acquireN", 2)), st(op("acquireN", 2)), st(op("acquireN", 1)), st(op("available")), st(op("releaseN", 1)), st(op("available")), st(op("releaseN", 3)), st(op("available"))] })
    await addB("acquire-n-over-capacity", { kind: "sem", permits: 2, steps: [st(op("acquireN", 3)), st(op("releaseN", 5)), st(op("available"), op("capacity"))] })
    await addB("zero-permits", { kind: "sem", permits: 0, steps: [st(op("acquire")), st(op("release")), st(op("tryAcquire"), op("available"), op("capacity"))] })
    await addB("release-clamps", { kind: "sem", permits: 2, steps: [st(op("release"), op("releaseN", 5), op("available")), st(op("tryAcquireN", 2), op("releaseN", 1), op("available"))] })
    await addB("die-try-acquire-n", { kind: "sem", permits: 2, steps: [st(op("tryAcquire"), op("tryAcquireN", 0)), st(op("available"))] }, ["die"])
    await addB("die-try-acquire-negative", { kind: "sem", permits: 2, steps: [st(op("tryAcquireN", -1)), st(op("available"))] }, ["die"])
    await addB("die-acquire-n", { kind: "sem", permits: 2, steps: [st(op("acquireN", 0)), st(op("available"))] }, ["die"])
    await addB("die-release-n", { kind: "sem", permits: 2, steps: [st(op("tryAcquire")), st(op("releaseN", 0)), st(op("available"))] }, ["die"])
    await addB("die-make", { kind: "sem", permits: -1, steps: [st(op("available"))] }, ["die"])

    // TxDeferred
    await addB("await-succeed", { kind: "deferred", steps: [st(op("await")), st(op("await")), st(op("poll")), st(op("succeed", 1)), st(op("await"))] })
    await addB("await-fail", { kind: "deferred", steps: [st(op("await")), st(op("fail", "x")), st(op("await")), st(op("succeed", 2))] })

    // TxRef with a custom retry
    await addB("await-at-least", { kind: "ref", init: 0, steps: [st(op("awaitAtLeast", 3)), st(op("awaitAtLeast", 1)), st(op("set", 1)), st(op("set", 1)), st(op("update", 4)), st(op("get"))] })

    // TxReentrantLock: owners A, B, C are fibers
    await addB("readers-writer", { kind: "lock", steps: [as("A", op("acquireRead")), as("A", op("acquireRead")), as("B", op("acquireRead")), st(op("readLocks"), op("readLocked"), op("writeLocked"), op("locked")), as("C", op("acquireWrite")), as("A", op("releaseRead")), as("A", op("releaseRead")), as("B", op("releaseRead")), st(op("writeLocks"), op("writeLocked"), op("readLocked")), as("B", op("acquireRead")), as("C", op("acquireWrite")), as("C", op("releaseWrite")), as("C", op("releaseWrite")), st(op("readLocks"), op("writeLocks"))] })
    await addB("upgrade", { kind: "lock", steps: [as("A", op("acquireRead")), as("A", op("acquireWrite")), st(op("readLocks"), op("writeLocks")), as("B", op("acquireRead")), as("A", op("acquireRead"), op("readLocks")), as("A", op("releaseWrite")), as("A", op("releaseRead"), op("releaseRead")), st(op("readLocks"), op("locked"))] })
    await addB("waiting-writer", { kind: "lock", steps: [as("A", op("acquireRead")), as("B", op("acquireWrite")), as("C", op("acquireRead")), as("A", op("releaseRead")), as("C", op("releaseRead")), st(op("writeLocks"), op("readLocks"))] })
    await addB("release-not-held", { kind: "lock", steps: [as("A", op("releaseRead"), op("releaseWrite")), as("B", op("acquireWrite"), op("acquireRead")), as("A", op("releaseWrite"), op("releaseRead")), st(op("locked"), op("readLocks"), op("writeLocks")), as("B", op("releaseRead"), op("releaseWrite"), op("locked"))] })
    await addB("rollback", { kind: "lock", steps: [{ ops: [op("acquireWrite"), op("acquireRead")], as: "A", abort: true }, st(op("locked")), as("B", op("acquireWrite"))] })
    await addB("two-writers", { kind: "lock", steps: [as("A", op("acquireWrite")), as("B", op("acquireWrite")), as("C", op("acquireWrite")), as("A", op("releaseWrite")), as("B", op("releaseWrite")), as("C", op("writeLocks"), op("releaseWrite")), st(op("locked"))] })

    // TxPubSub
    await addB("unbounded", { kind: "pubsub", strategy: "unbounded", steps: [st(op("publish", 0), op("size"), op("isEmpty")), st(op("subscribe")), st(op("subscribe")), st(op("publish", 1)), st(op("publishAll", [2, 3])), st(op("size"), op("isFull"), op("capacity")), st(op("take", 0), op("poll", 1)), st(op("size"), op("subSize", 0), op("subSize", 1)), st(op("unsubscribe", 1)), st(op("publish", 4), op("size"), op("subSize", 0), op("subSize", 1)), st(op("takeAll", 0))] })
    await addB("bounded-blocks", { kind: "pubsub", strategy: "bounded", cap: 2, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publishAll", [1, 2]), op("isFull")), st(op("publish", 3)), st(op("take", 0)), st(op("take", 1)), st(op("subSize", 0), op("subSize", 1)), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("dropping", { kind: "pubsub", strategy: "dropping", cap: 1, steps: [st(op("subscribe")), st(op("publish", 1), op("publish", 2), op("publishAll", [3, 4])), st(op("subSize", 0), op("isFull"), op("capacity")), st(op("take", 0))] })
    await addB("sliding", { kind: "pubsub", strategy: "sliding", cap: 2, steps: [st(op("subscribe")), st(op("publishAll", [1, 2, 3])), st(op("takeAll", 0))] })
    await addB("subscriber-waits", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), st(op("take", 0)), st(op("publish", 7)), st(op("subSize", 0))] })
    await addB("shutdown", { kind: "pubsub", strategy: "bounded", cap: 2, steps: [st(op("subscribe")), st(op("take", 0)), st(op("awaitShutdown")), st(op("shutdown")), st(op("isShutdown"), op("publish", 1), op("publishAll", [2]), op("size")), st(op("subscribe")), st(op("poll", 1), op("subSize", 1), op("publish", 3)), st(op("take", 1)), st(op("shutdown"), op("awaitShutdown"))] })
    await addB("rollback", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), ab(op("publish", 1)), st(op("subSize", 0)), ab(op("unsubscribe", 0)), st(op("publish", 2), op("take", 0))] })
    await addB("bounded-unsubscribe-unblocks", { kind: "pubsub", strategy: "bounded", cap: 2, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publishAll", [1, 2])), st(op("publish", 3)), st(op("take", 0)), st(op("unsubscribe", 1)), st(op("takeAll", 0))] })
    await addB("bounded-publishAll-atomic", { kind: "pubsub", strategy: "bounded", cap: 2, steps: [st(op("subscribe")), st(op("publish", 1)), st(op("publishAll", [2, 3])), st(op("take", 0)), st(op("take", 0)), st(op("takeAll", 0))] })
    await addB("dropping-multi-sub", { kind: "pubsub", strategy: "dropping", cap: 2, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publishAll", [1, 2])), st(op("take", 0)), st(op("publish", 3), op("publish", 4)), st(op("subSize", 0), op("subSize", 1), op("size"), op("isFull")), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("sliding-multi-sub", { kind: "pubsub", strategy: "sliding", cap: 2, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publishAll", [1, 2])), st(op("take", 0)), st(op("publish", 3), op("publish", 4)), st(op("subSize", 0), op("subSize", 1), op("size"), op("isFull")), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("late-subscriber", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), st(op("publishAll", [1, 2])), st(op("subscribe")), st(op("publish", 3)), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("zero-subs-bounded", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("publish", 1), op("publishAll", [2, 3]), op("size"), op("isEmpty"), op("isFull"), op("capacity"))] })
    await addB("zero-subs-dropping", { kind: "pubsub", strategy: "dropping", cap: 1, steps: [st(op("publish", 1), op("publishAll", [2, 3]), op("size"), op("isEmpty"), op("isFull"), op("capacity"))] })
    await addB("zero-subs-sliding", { kind: "pubsub", strategy: "sliding", cap: 1, steps: [st(op("publish", 1), op("publishAll", [2, 3]), op("size"), op("isEmpty"), op("isFull"), op("capacity"))] })
    await addB("shutdown-unblocks-publisher", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("subscribe")), st(op("publish", 1)), st(op("publish", 2)), st(op("shutdown")), st(op("isShutdown"), op("subSize", 0)), st(op("take", 0))] })
    await addB("rollback-multi-ops", { kind: "pubsub", strategy: "bounded", cap: 2, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publish", 1)), ab(op("publish", 2), op("take", 0), op("unsubscribe", 1)), st(op("subSize", 0), op("subSize", 1), op("isFull")), st(op("publish", 2)), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("rollback-subscribe", { kind: "pubsub", strategy: "unbounded", steps: [ab(op("subscribe")), st(op("publish", 1), op("size"), op("isEmpty"))] })
    await addB("rollback-shutdown", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), ab(op("shutdown")), st(op("isShutdown"), op("publish", 1)), st(op("take", 0))] })
    await addB("multi-publisher-wait", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publish", 1)), st(op("publish", 2)), st(op("publish", 3)), st(op("take", 0), op("take", 1)), st(op("take", 0), op("take", 1)), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("bounded-metrics", { kind: "pubsub", strategy: "bounded", cap: 2, steps: [st(op("subscribe")), st(op("subscribe")), st(op("size"), op("isEmpty"), op("isFull")), st(op("publish", 1)), st(op("size"), op("isEmpty"), op("isFull")), st(op("publish", 2)), st(op("size"), op("isEmpty"), op("isFull")), st(op("take", 0)), st(op("size"), op("isEmpty"), op("isFull")), st(op("take", 0)), st(op("size"), op("isEmpty"), op("isFull")), st(op("takeAll", 1)), st(op("size"), op("isEmpty"), op("isFull"))] })
    await addB("publishAll-empty-when-full", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("subscribe")), st(op("publish", 1)), st(op("publishAll", [])), st(op("take", 0))] })
    await addB("unsubscribe-twice", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), st(op("publish", 1)), st(op("unsubscribe", 0)), st(op("unsubscribe", 0)), st(op("publish", 2)), st(op("poll", 0))] })

    // TxSubscriptionRef
    await addB("updates", { kind: "subref", init: 0, steps: [st(op("subscribe")), st(op("take", 0)), st(op("set", 5), op("update", 1), op("modify", 2), op("getAndSet", 10), op("getAndUpdate", 1), op("updateAndGet", 1), op("get")), st(op("takeAll", 0)), st(op("subscribe")), st(op("take", 1)), st(op("take", 1)), st(op("set", 20)), st(op("unsubscribe", 0)), st(op("set", 21), op("subSize", 0), op("subSize", 1)), st(op("take", 0))] })
    await addB("rollback", { kind: "subref", init: 1, steps: [st(op("subscribe")), ab(op("set", 3)), st(op("get"), op("subSize", 0)), st(op("takeAll", 0)), st(op("takeAll", 0)), st(op("set", 4))] })


    // ---- Wave 22 expanded Stm cases -----------------------------------------
    // Multi-ref atomic pair transactions
    await add("basic-swap", { kind: "pair", init: [10, 20], steps: [tx(op("get")), tx(op("swap")), tx(op("get")), abort(op("set", 99, 88), op("swap")), tx(op("get"))] })
    await add("transfer-ok-and-fail-rollback", { kind: "pair", init: [10, 5], steps: [tx(op("transferOrFail", 4)), tx(op("set", 3, 100), op("transferOrFail", 5)), tx(op("get")), tx(op("transferOrFail", 6)), tx(op("get"))] })
    await add("transfer-zero", { kind: "pair", init: [0, 0], steps: [tx(op("transferOrFail", 0)), tx(op("transferOrFail", 1)), tx(op("get"))] })

    // TxHashMap extended ops & edge cases
    await add("queries-and-transforms", { kind: "map", init: [["a", 1], ["b", 5], ["c", 10]], steps: [tx(op("isNonEmpty"), op("keys"), op("values"), op("reduceSum")), tx(op("everyGt", 0), op("everyGt", 5), op("someGt", 9), op("someGt", 10)), tx(op("filterGt", 3), op("mapAdd", 100)), tx(op("clear"), op("isEmpty"), op("isNonEmpty"), op("keys"), op("values"), op("reduceSum"), op("everyGt", 100), op("someGt", 0))] })
    await add("overwrite-and-rollback", { kind: "map", init: [["k", 1]], steps: [tx(op("setMany", [["k", 2], ["k", 3], ["m", 4]]), op("entries")), abort(op("removeMany", ["k", "m", "missing"]), op("set", "z", 9)), tx(op("entries")), abort(op("clear")), tx(op("size"), op("entries"))] })
    await add("empty-ops", { kind: "map", init: [], steps: [tx(op("isEmpty"), op("isNonEmpty"), op("get", "x"), op("remove", "x"), op("modify", "x", 5), op("filterGt", 0), op("mapAdd", 1))] })

    // TxHashSet extended ops & edge cases
    await add("predicates-and-transforms", { kind: "set", init: [1, 2, 3, 4], steps: [tx(op("isEmpty"), op("isNonEmpty"), op("everyGt", 0), op("everyGt", 2), op("someGt", 3), op("someGt", 4)), tx(op("filterEven"), op("mapDouble"), op("reduceSum")), tx(op("clear"), op("isEmpty"), op("isNonEmpty"), op("everyGt", 99), op("someGt", -99), op("reduceSum"))] })
    await add("set-algebra-edges", { kind: "set", init: [1, 2, 3], steps: [tx(op("union", []), op("intersection", []), op("difference", []), op("isSubset", [])), tx(op("union", [1, 2, 3]), op("intersection", [1, 2, 3]), op("difference", [1, 2, 3]), op("isSubset", [1, 2, 3])), tx(op("union", [4, 5]), op("intersection", [4, 5]), op("difference", [4, 5]), op("isSubset", [1, 2, 3, 4]))] })
    await add("empty-set-algebra", { kind: "set", init: [], steps: [tx(op("isEmpty"), op("union", [1, 2]), op("intersection", [1, 2]), op("difference", [1, 2]), op("isSubset", []), op("isSubset", [1]))] })
    await add("rollback-set", { kind: "set", init: [10, 20], steps: [abort(op("add", 30), op("remove", 10)), tx(op("values")), abort(op("clear")), tx(op("size"), op("values"))] })

    // TxChunk extended ops & edge cases
    await add("non-empty-and-transforms", { kind: "chunk", init: [], steps: [tx(op("isEmpty"), op("isNonEmpty"), op("mapDouble"), op("filterEven"), op("get")), tx(op("append", 3), op("isNonEmpty"), op("filterEven"), op("isEmpty"), op("get"))] })
    await add("slice-and-drop-edges", { kind: "chunk", init: [10, 20, 30, 40, 50], steps: [tx(op("slice", 1, 4), op("get")), tx(op("slice", 0, 0), op("get")), tx(op("appendAll", [1, 2, 3]), op("drop", 0), op("take", 0), op("get")), tx(op("prependAll", [7, 8, 9]), op("drop", 100), op("get"))] })
    await add("rollback-transforms", { kind: "chunk", init: [1, 2, 3, 4], steps: [abort(op("mapDouble"), op("filterEven")), tx(op("get")), abort(op("slice", 1, 2)), tx(op("get"))] })

    // TxPriorityQueue extended ops & edge cases
    await add("dupes-and-negatives", { kind: "pq", init: [-5, 0, -5, 3, 0, -10], steps: [tx(op("isEmpty"), op("isNonEmpty"), op("size"), op("toArray")), tx(op("takeUpTo", 0), op("takeUpTo", -1), op("takeUpTo", 3)), tx(op("takeUpTo", 100), op("isEmpty"), op("isNonEmpty"))] })
    await add("filter-all-and-none", { kind: "pq", init: [2, 4, 6], steps: [tx(op("removeIfEven"), op("isEmpty"), op("toArray")), tx(op("offerAll", []), op("offerAll", [1, 3, 5]), op("removeIfEven"), op("toArray")), tx(op("retainIfLess", 0), op("isEmpty")), tx(op("offerAll", [1, 2, 3]), op("retainIfLess", 100), op("toArray"))] })

    // TxQueue extended script edge cases
    await add("cap1-dropping", { kind: "queue", strategy: "dropping", cap: 1, steps: [tx(op("isEmpty"), op("isNonEmpty"), op("offer", 1), op("isFull"), op("isNonEmpty"), op("offer", 2), op("offerAll", [3, 4]), op("takeAll"), op("isEmpty"))] })
    await add("cap1-sliding", { kind: "queue", strategy: "sliding", cap: 1, steps: [tx(op("offer", 1), op("offer", 2), op("offer", 3), op("peek"), op("offerAll", [4, 5]), op("takeAll"))] })
    await add("unbounded-bulk", { kind: "queue", strategy: "unbounded", cap: 0, steps: [tx(op("offerAll", [1, 2, 3, 4, 5]), op("size"), op("isFull"), op("isNonEmpty")), tx(op("clear"), op("isEmpty"), op("isNonEmpty"))] })

    // TxSemaphore extended script edge cases
    await add("exact-boundary", { kind: "sem", permits: 4, steps: [tx(op("tryAcquireN", 4), op("available"), op("tryAcquire")), tx(op("releaseN", 2), op("tryAcquireN", 3), op("tryAcquireN", 2), op("available")), tx(op("releaseN", 10), op("available"))] })

    // TxDeferred extended script edge cases
    await add("idempotent-after-fail", { kind: "deferred", steps: [tx(op("fail", "e1"), op("fail", "e2"), op("succeed", 1), op("poll"))] })
    await add("rollback-fail", { kind: "deferred", steps: [abort(op("fail", "nope")), tx(op("poll")), tx(op("succeed", 42)), tx(op("poll"))] })

    // ---- Wave 22 expanded blocking Stm cases --------------------------------
    // Pair blocking transfer & sum wait
    await addB("transfer-wakes", { kind: "pair", init: [5, 0], steps: [st(op("transfer", 10)), st(op("get")), st(op("set", 12, 0)), st(op("get"))] })
    await addB("transfer-two-waiters", { kind: "pair", init: [0, 0], steps: [st(op("transfer", 5)), st(op("transfer", 3)), st(op("set", 4, 0)), st(op("set", 10, 0)), st(op("get"))] })
    await addB("await-sum-wakes", { kind: "pair", init: [1, 2], steps: [st(op("awaitSumAtLeast", 10)), st(op("set", 5, 2)), st(op("set", 5, 6)), st(op("get"))] })
    await addB("transfer-rollback-keeps-blocked", { kind: "pair", init: [2, 0], steps: [st(op("transfer", 5)), ab(op("set", 10, 0)), st(op("get")), st(op("set", 6, 0)), st(op("get"))] })

    // TxPriorityQueue blocking take
    await addB("take-wakes", { kind: "pq", init: [], steps: [st(op("take")), st(op("offer", 5)), st(op("size"))] })
    await addB("take-picks-min-after-offerAll", { kind: "pq", init: [], steps: [st(op("take")), st(op("take")), st(op("offerAll", [9, 2, 7])), st(op("toArray"))] })
    await addB("take-rollback-stays-blocked", { kind: "pq", init: [], steps: [st(op("take")), ab(op("offer", 1)), st(op("isEmpty")), st(op("offer", 3)), st(op("isEmpty"))] })

    // TxQueue blocking edge cases
    await addB("bounded-cap1-ping-pong", { kind: "queue", strategy: "bounded", cap: 1, steps: [st(op("offer", 1)), st(op("offer", 2)), st(op("take")), st(op("take")), st(op("size"))] })
    await addB("bounded-offerAll-blocks-until-space", { kind: "queue", strategy: "bounded", cap: 2, steps: [st(op("offer", 1)), st(op("offerAll", [2, 3])), st(op("take")), st(op("takeAll"))] })
    await addB("interrupt-wakes-takers", { kind: "queue", strategy: "unbounded", steps: [st(op("take")), st(op("peek")), st(op("interrupt")), st(op("isDone"), op("isShutdown"))] })
    await addB("end-empty-queue", { kind: "queue", strategy: "unbounded", steps: [st(op("end")), st(op("isDone"), op("isClosing"), op("isOpen")), st(op("take")), st(op("offer", 1))] })
    await addB("await-completion-on-fail", { kind: "queue", strategy: "unbounded", steps: [st(op("awaitCompletion")), st(op("awaitCompletion")), st(op("fail", "err")), st(op("awaitCompletion"))] })
    await addB("await-completion-on-shutdown", { kind: "queue", strategy: "bounded", cap: 2, steps: [st(op("awaitCompletion")), st(op("shutdown")), st(op("awaitCompletion"))] })
    await addB("take-between-exact-min", { kind: "queue", strategy: "unbounded", steps: [st(op("takeBetween", 3, 3)), st(op("offerAll", [1, 2])), st(op("offer", 3)), st(op("size"))] })
    await addB("closing-take-between-wide", { kind: "queue", strategy: "unbounded", steps: [st(op("offerAll", [1, 2])), st(op("end")), st(op("takeBetween", 1, 5)), st(op("isDone"))] })

    // TxSemaphore blocking edge cases
    await addB("incremental-releases-wake-acquireN", { kind: "sem", permits: 3, steps: [st(op("acquireN", 3)), st(op("acquireN", 3)), st(op("release")), st(op("release")), st(op("available")), st(op("release")), st(op("available"))] })
    await addB("rollback-acquire-keeps-available", { kind: "sem", permits: 1, steps: [ab(op("acquire")), st(op("available")), st(op("acquire")), st(op("available"))] })
    await addB("two-waiters-one-permit", { kind: "sem", permits: 1, steps: [st(op("acquire")), st(op("acquire")), st(op("acquire")), st(op("release")), st(op("release")), st(op("release")), st(op("available"))] })

    // TxDeferred blocking edge cases
    await addB("two-waiters-fail", { kind: "deferred", steps: [st(op("await")), st(op("await")), st(op("fail", "boom")), st(op("await"))] })
    await addB("rollback-succeed-keeps-waiter-blocked", { kind: "deferred", steps: [st(op("await")), ab(op("succeed", 1)), st(op("poll")), st(op("succeed", 2)), st(op("poll"))] })
    await addB("rollback-fail-keeps-waiter-blocked", { kind: "deferred", steps: [st(op("await")), ab(op("fail", "no")), st(op("poll")), st(op("fail", "yes")), st(op("poll"))] })

    // TxReentrantLock blocking edge cases
    await addB("reentrant-write-3x", { kind: "lock", steps: [as("A", op("acquireWrite")), as("A", op("acquireWrite")), as("A", op("acquireWrite")), st(op("writeLocks"), op("writeLocked")), as("B", op("acquireWrite")), as("A", op("releaseWrite")), as("A", op("releaseWrite")), st(op("writeLocks")), as("A", op("releaseWrite")), st(op("writeLocks"))] })
    await addB("write-owner-reads", { kind: "lock", steps: [as("A", op("acquireWrite")), as("A", op("acquireRead")), st(op("writeLocks"), op("readLocks"), op("locked")), as("B", op("acquireRead")), as("A", op("releaseRead")), as("A", op("releaseWrite")), st(op("writeLocks"), op("readLocks"))] })
    await addB("writer-blocks-readers-and-writers", { kind: "lock", steps: [as("A", op("acquireWrite")), as("B", op("acquireRead")), as("C", op("acquireWrite")), as("A", op("releaseWrite")), st(op("readLocks"), op("writeLocks"))] })
    await addB("rollback-write-lock", { kind: "lock", steps: [as("A", op("acquireWrite")), as("B", op("acquireWrite")), { ops: [op("releaseWrite")], as: "A", abort: true }, st(op("writeLocks")), as("A", op("releaseWrite")), st(op("writeLocks"))] })

    // TxPubSub blocking edge cases
    await addB("unsubscribe-wakes-bounded-publisher", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publish", 1)), st(op("publish", 2)), st(op("unsubscribe", 0)), st(op("take", 1)), st(op("takeAll", 1))] })
    await addB("dropping-multi-sub-asymmetric", { kind: "pubsub", strategy: "dropping", cap: 2, steps: [st(op("subscribe")), st(op("subscribe")), st(op("publishAll", [1, 2])), st(op("take", 0)), st(op("publish", 3), op("publish", 4)), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("await-shutdown-two-waiters", { kind: "pubsub", strategy: "unbounded", steps: [st(op("awaitShutdown")), st(op("awaitShutdown")), st(op("shutdown")), st(op("publish", 1)), st(op("isShutdown"))] })

    // TxSubscriptionRef blocking edge cases
    await addB("multi-sub-updates-and-rollback", { kind: "subref", init: 10, steps: [st(op("subscribe")), st(op("subscribe")), st(op("getAndSet", 20), op("getAndUpdate", 5), op("updateAndGet", 3)), ab(op("set", 999), op("update", 1)), st(op("modify", 2)), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("late-sub-gets-latest", { kind: "subref", init: 1, steps: [st(op("set", 2)), st(op("set", 3)), st(op("subscribe")), st(op("set", 4)), st(op("takeAll", 0))] })

    // TxRef multiple waiters
    await addB("ref-multi-waiters", { kind: "ref", init: 0, steps: [st(op("awaitAtLeast", 5)), st(op("awaitAtLeast", 2)), st(op("awaitAtLeast", 5)), st(op("update", 2)), st(op("update", 3)), st(op("get"))] })

    // ---- Wave 26: deeper STM script parity cases (+55)
    await add("w26/ref-chained-modify-update-rollback", {
      kind: "ref", init: 10,
      steps: [
        tx(op("modify", 5), op("update", 3), op("get")),
        abort(op("set", 999), op("modify", -100)),
        tx(op("get"), op("update", -18), op("get"))
      ]
    })
    await add("w26/ref-negative-and-zero-ops", {
      kind: "ref", init: 0,
      steps: [
        tx(op("update", 0), op("modify", 0), op("get")),
        tx(op("update", -5), op("modify", 5), op("get")),
        abort(op("set", -42)),
        tx(op("get"))
      ]
    })
    await add("w26/queue-bounded-fill-clear-refill", {
      kind: "queue", strategy: "bounded", cap: 4,
      steps: [
        tx(op("offerAll", [1, 2, 3, 4]), op("isFull"), op("size"), op("peek")),
        abort(op("clear"), op("offer", 99)),
        tx(op("size"), op("peek"), op("clear"), op("isEmpty"), op("poll")),
        tx(op("offer", 7), op("offer", 8), op("takeAll"), op("isEmpty"))
      ]
    })
    await add("w26/queue-dropping-overflow-and-rollback", {
      kind: "queue", strategy: "dropping", cap: 2,
      steps: [
        tx(op("offer", 1), op("offer", 2), op("offer", 3), op("isFull"), op("peek")),
        abort(op("poll"), op("offer", 4)),
        tx(op("takeAll"), op("isEmpty"))
      ]
    })
    await add("w26/queue-sliding-overflow-and-rollback", {
      kind: "queue", strategy: "sliding", cap: 2,
      steps: [
        tx(op("offerAll", [1, 2, 3, 4]), op("size"), op("peek"), op("isFull")),
        abort(op("offer", 5), op("offer", 6)),
        tx(op("poll"), op("poll"), op("poll"), op("isEmpty"))
      ]
    })
    await add("w26/queue-unbounded-empty-ops", {
      kind: "queue", strategy: "unbounded",
      steps: [
        tx(op("isEmpty"), op("isNonEmpty"), op("isFull"), op("size"), op("poll")),
        tx(op("offerAll", []), op("isEmpty"), op("offerAll", [10, 20, 30]), op("isNonEmpty"), op("size")),
        tx(op("clear"), op("isEmpty"), op("size"))
      ]
    })
    await add("w26/queue-bounded-cap-1", {
      kind: "queue", strategy: "bounded", cap: 1,
      steps: [
        tx(op("offer", 1), op("isFull"), op("poll"), op("isEmpty"), op("offer", 2), op("peek"))
      ]
    })
    await add("w26/queue-sliding-cap-1", {
      kind: "queue", strategy: "sliding", cap: 1,
      steps: [
        tx(op("offer", 1), op("offer", 2), op("offer", 3), op("size"), op("peek"), op("takeAll"))
      ]
    })
    await add("w26/map-setMany-removeMany-rollback", {
      kind: "map", init: [],
      steps: [
        tx(op("setMany", [["a", 1], ["b", 2], ["c", 3], ["d", 4]]), op("size"), op("keys"), op("values")),
        abort(op("removeMany", ["a", "c"]), op("set", "e", 5)),
        tx(op("removeMany", ["b", "z", "d"]), op("entries"), op("isNonEmpty")),
        tx(op("clear"), op("isEmpty"), op("isNonEmpty"), op("size"))
      ]
    })
    await add("w26/map-predicates-and-transforms", {
      kind: "map", init: [],
      steps: [
        tx(op("setMany", [["a", 2], ["b", 5], ["c", 8], ["d", 1]]), op("everyGt", 0), op("everyGt", 2), op("someGt", 7), op("someGt", 9)),
        tx(op("reduceSum"), op("mapAdd", 10), op("entries"), op("reduceSum")),
        tx(op("filterGt", 12), op("entries"), op("size"))
      ]
    })
    await add("w26/map-empty-predicates-and-transforms", {
      kind: "map", init: [],
      steps: [
        tx(op("isEmpty"), op("isNonEmpty"), op("everyGt", 100), op("someGt", -100), op("reduceSum"), op("filterGt", 0), op("mapAdd", 5), op("keys"), op("values"), op("entries"))
      ]
    })
    await add("w26/map-modify-insert-update-delete", {
      kind: "map", init: [],
      steps: [
        tx(op("modify", "a", 10), op("get", "a"), op("has", "a")),
        tx(op("set", "a", 3), op("modify", "a", 7), op("get", "a")),
        tx(op("modify", "a", -10), op("get", "a"), op("has", "a")),
        abort(op("set", "a", 50), op("modify", "a", 5)),
        tx(op("get", "a"), op("size"))
      ]
    })
    await add("w26/map-overwrite-keys-order", {
      kind: "map", init: [],
      steps: [
        tx(op("set", "k1", 1), op("set", "k2", 2), op("set", "k1", 10), op("remove", "k1"), op("remove", "k1"), op("set", "k1", 100), op("entries"))
      ]
    })
    await add("w26/set-algebra-disjoint-and-identical", {
      kind: "set", init: [],
      steps: [
        tx(op("add", 1), op("add", 2), op("add", 3), op("isSubset", [1, 2, 3]), op("isSubset", [1, 2]), op("isSubset", [1, 2, 3, 4])),
        tx(op("intersection", [4, 5]), op("isEmpty"), op("isNonEmpty")),
        tx(op("union", [2, 3, 4]), op("difference", [3, 9]), op("values"), op("size"))
      ]
    })
    await add("w26/set-predicates-filter-map-reduce", {
      kind: "set", init: [],
      steps: [
        tx(op("union", [1, 2, 3, 4, 5, 6]), op("everyGt", 0), op("everyGt", 1), op("someGt", 5), op("someGt", 6), op("reduceSum")),
        tx(op("filterEven"), op("values"), op("mapDouble"), op("values"), op("reduceSum")),
        abort(op("clear")),
        tx(op("size"), op("has", 4), op("remove", 4), op("remove", 4), op("values"))
      ]
    })
    await add("w26/set-empty-ops", {
      kind: "set", init: [],
      steps: [
        tx(op("isEmpty"), op("isNonEmpty"), op("everyGt", 10), op("someGt", -10), op("reduceSum"), op("filterEven"), op("mapDouble"), op("isSubset", []), op("isSubset", [1]), op("difference", [1, 2]), op("intersection", [1, 2]), op("values"))
      ]
    })
    await add("w26/chunk-prepend-append-slice-edges", {
      kind: "chunk", init: [],
      steps: [
        tx(op("isEmpty"), op("isNonEmpty"), op("size"), op("get")),
        tx(op("appendAll", [3, 4]), op("prependAll", [1, 2]), op("prepend", 0), op("append", 5), op("size"), op("get")),
        tx(op("slice", 1, 5), op("size"), op("get"))
      ]
    })
    await add("w26/chunk-take-drop-bounds-and-rollback", {
      kind: "chunk", init: [10, 20, 30, 40, 50],
      steps: [
        abort(op("take", 2), op("drop", 1)),
        tx(op("drop", 0), op("take", 100), op("size"), op("get")),
        tx(op("drop", 2), op("take", 2), op("get"), op("size")),
        tx(op("drop", 10), op("isEmpty"), op("take", 0), op("slice", 3, 1), op("size"))
      ]
    })
    await add("w26/chunk-filter-map-chain", {
      kind: "chunk", init: [1, 2, 3, 4, 5, 6],
      steps: [
        tx(op("filterEven"), op("mapDouble"), op("size"), op("get")),
        abort(op("mapDouble")),
        tx(op("get"))
      ]
    })
    await add("w26/pq-ordering-duplicates-negatives", {
      kind: "pq", init: [],
      steps: [
        tx(op("isEmpty"), op("isNonEmpty"), op("peekOption"), op("takeOption"), op("takeUpTo", 2), op("takeAll")),
        tx(op("offerAll", [5, -2, 3, -2, 0, 5, 1]), op("size"), op("isNonEmpty"), op("peekOption"), op("toArray")),
        tx(op("takeUpTo", 0), op("takeUpTo", 3), op("size"), op("toArray")),
        tx(op("takeAll"), op("isEmpty"))
      ]
    })
    await add("w26/pq-removeIfEven-retainIfLess-rollback", {
      kind: "pq", init: [1, 2, 3, 4, 5, 6, 7, 8],
      steps: [
        tx(op("removeIfEven"), op("toArray")),
        abort(op("retainIfLess", 4)),
        tx(op("retainIfLess", 6), op("toArray"), op("takeUpTo", 10), op("isEmpty"))
      ]
    })
    await add("w26/sem-tryAcquire-release-cap-and-rollback", {
      kind: "sem", permits: 3,
      steps: [
        tx(op("capacity"), op("available"), op("tryAcquireN", 4), op("tryAcquire"), op("available")),
        abort(op("tryAcquireN", 2), op("available")),
        tx(op("available"), op("tryAcquireN", 2), op("tryAcquire"), op("available")),
        tx(op("release"), op("releaseN", 2), op("available"), op("releaseN", 5), op("available"))
      ]
    })
    await add("w26/deferred-succeed-fail-rollback", {
      kind: "deferred",
      steps: [
        tx(op("poll")),
        abort(op("succeed", 42), op("poll")),
        tx(op("poll"), op("succeed", 7), op("succeed", 8), op("fail", "e"), op("poll"))
      ]
    })
    await add("w26/deferred-fail-then-succeed", {
      kind: "deferred",
      steps: [
        abort(op("fail", "tmp")),
        tx(op("poll"), op("fail", "boom"), op("fail", "boom2"), op("succeed", 1), op("poll"))
      ]
    })
    await add("w26/pair-swap-transferOrFail-rollback", {
      kind: "pair", init: [100, 20],
      steps: [
        tx(op("swap"), op("get")),
        tx(op("transferOrFail", 25), op("get")),
        tx(op("transferOrFail", 20), op("get")),
        abort(op("set", 1, 2), op("swap")),
        tx(op("get"))
      ]
    })
    await add("w26/pair-transferOrFail-zero-and-exact", {
      kind: "pair", init: [15, 5],
      steps: [
        tx(op("transferOrFail", 0), op("get"), op("transferOrFail", 15), op("get")),
        tx(op("transferOrFail", 1)),
        tx(op("get"))
      ]
    })
    await add("w26/queue-bounded-offerAll-rollback", {
      kind: "queue", strategy: "bounded", cap: 5,
      steps: [
        tx(op("offer", 1)),
        abort(op("offerAll", [2, 3, 4])),
        tx(op("size"), op("takeAll"))
      ]
    })
    await add("w26/queue-dropping-offerAll-cap-3", {
      kind: "queue", strategy: "dropping", cap: 3,
      steps: [
        tx(op("offerAll", [1, 2, 3, 4, 5]), op("size"), op("takeAll")),
        tx(op("offerAll", [10, 20]), op("offerAll", [30, 40, 50]), op("takeAll"))
      ]
    })
    await add("w26/queue-sliding-offerAll-cap-3", {
      kind: "queue", strategy: "sliding", cap: 3,
      steps: [
        tx(op("offerAll", [1, 2, 3, 4, 5]), op("size"), op("takeAll")),
        tx(op("offerAll", [10, 20]), op("offerAll", [30, 40, 50]), op("takeAll"))
      ]
    })
    await add("w26/map-filterGt-all-removed", {
      kind: "map", init: [["a", 1], ["b", 2], ["c", 3]],
      steps: [
        tx(op("filterGt", 10), op("isEmpty"), op("size"), op("entries"))
      ]
    })
    await add("w26/map-mapAdd-negative", {
      kind: "map", init: [["a", 5], ["b", 10]],
      steps: [
        tx(op("mapAdd", -7), op("entries"), op("everyGt", -3), op("someGt", 2), op("reduceSum"))
      ]
    })
    await add("w26/set-union-duplicates-and-difference-all", {
      kind: "set", init: [],
      steps: [
        tx(op("union", [3, 1, 2, 1, 3]), op("size"), op("values")),
        tx(op("difference", [1, 2, 3, 4]), op("isEmpty"), op("size"))
      ]
    })
    await add("w26/set-rollback-union-and-filter", {
      kind: "set", init: [1, 2, 3, 4],
      steps: [
        abort(op("union", [5, 6]), op("filterEven")),
        tx(op("values"), op("reduceSum"))
      ]
    })
    await add("w26/chunk-slice-negative-and-oob", {
      kind: "chunk", init: [1, 2, 3, 4],
      steps: [
        tx(op("slice", 0, 10), op("size"), op("slice", 2, 2), op("isEmpty"))
      ]
    })
    await add("w26/chunk-prependAll-empty-and-single", {
      kind: "chunk", init: [],
      steps: [
        tx(op("prependAll", []), op("isEmpty"), op("prependAll", [9]), op("appendAll", []), op("size"), op("get"))
      ]
    })
    await add("w26/pq-takeUpTo-negative-and-more-than-size", {
      kind: "pq", init: [30, 10, 20],
      steps: [
        tx(op("takeUpTo", -1), op("takeUpTo", 2), op("takeUpTo", 5), op("isEmpty"))
      ]
    })
    await add("w26/pq-removeIfEven-all-even", {
      kind: "pq", init: [2, 4, 6, 8],
      steps: [
        tx(op("removeIfEven"), op("isEmpty"), op("peekOption"))
      ]
    })
    await add("w26/pq-retainIfLess-none", {
      kind: "pq", init: [10, 20, 30],
      steps: [
        tx(op("retainIfLess", 10), op("isEmpty"), op("size"))
      ]
    })
    await add("w26/sem-cap-1-ping-pong", {
      kind: "sem", permits: 1,
      steps: [
        tx(op("tryAcquire"), op("tryAcquire"), op("available"), op("release"), op("tryAcquire"), op("release"), op("available"))
      ]
    })
    await add("w26/sem-releaseN-clamped", {
      kind: "sem", permits: 2,
      steps: [
        tx(op("tryAcquire"), op("releaseN", 1), op("available"), op("releaseN", 10), op("available"))
      ]
    })
    await add("w26/ref-multi-step-interleaved-aborts", {
      kind: "ref", init: 1,
      steps: [
        tx(op("update", 2)),
        abort(op("update", 100)),
        tx(op("modify", 4)),
        abort(op("set", -1)),
        tx(op("get"))
      ]
    })
    await add("w26/queue-unbounded-poll-and-peek-sequence", {
      kind: "queue", strategy: "unbounded",
      steps: [
        tx(op("offer", 1), op("offer", 2), op("peek"), op("poll"), op("peek"), op("poll"), op("poll"))
      ]
    })
    await add("w26/queue-bounded-clear-then-offerAll", {
      kind: "queue", strategy: "bounded", cap: 3,
      steps: [
        tx(op("offer", 1), op("offer", 2), op("clear"), op("isEmpty"), op("offerAll", [3, 4, 5]), op("takeAll"))
      ]
    })
    await add("w26/map-removeMany-empty-and-duplicates", {
      kind: "map", init: [["a", 1], ["b", 2]],
      steps: [
        tx(op("removeMany", []), op("removeMany", ["a", "a", "missing"]), op("entries"))
      ]
    })
    await add("w26/map-setMany-overwrite-same-key", {
      kind: "map", init: [],
      steps: [
        tx(op("setMany", [["a", 1], ["a", 2], ["b", 3], ["a", 4]]), op("size"), op("entries"))
      ]
    })
    await add("w26/set-intersection-subset-chain", {
      kind: "set", init: [1, 2, 3, 4, 5],
      steps: [
        tx(op("intersection", [2, 3, 4, 6]), op("isSubset", [2, 3, 4]), op("isSubset", [2, 3]), op("values"))
      ]
    })
    await add("w26/set-mapDouble-negative-and-zero", {
      kind: "set", init: [-2, 0, 3],
      steps: [
        tx(op("mapDouble"), op("values"), op("reduceSum"))
      ]
    })
    await add("w26/chunk-empty-filter-map", {
      kind: "chunk", init: [],
      steps: [
        tx(op("filterEven"), op("mapDouble"), op("take", 5), op("drop", 5), op("isEmpty"))
      ]
    })
    await add("w26/chunk-filterEven-none-match", {
      kind: "chunk", init: [1, 3, 5, 7],
      steps: [
        tx(op("filterEven"), op("isEmpty"), op("size"))
      ]
    })
    await add("w26/pq-single-element-ops", {
      kind: "pq", init: [],
      steps: [
        tx(op("offer", 42), op("peekOption"), op("size"), op("takeOption"), op("peekOption"), op("isEmpty"))
      ]
    })
    await add("w26/pq-rollback-takeAll", {
      kind: "pq", init: [3, 1, 2],
      steps: [
        abort(op("takeAll")),
        tx(op("size"), op("toArray"))
      ]
    })
    await add("w26/pair-set-and-swap-twice", {
      kind: "pair", init: [1, 2],
      steps: [
        tx(op("set", 10, 20), op("swap"), op("swap"), op("get"))
      ]
    })
    await add("w26/deferred-poll-idempotent", {
      kind: "deferred",
      steps: [
        tx(op("succeed", 99), op("poll"), op("poll"))
      ]
    })
    await add("w26/queue-dropping-clear-and-reuse", {
      kind: "queue", strategy: "dropping", cap: 2,
      steps: [
        tx(op("offerAll", [1, 2, 3]), op("clear"), op("isEmpty"), op("offer", 9), op("takeAll"))
      ]
    })
    await add("w26/queue-sliding-clear-and-reuse", {
      kind: "queue", strategy: "sliding", cap: 2,
      steps: [
        tx(op("offerAll", [1, 2, 3]), op("clear"), op("isEmpty"), op("offer", 9), op("takeAll"))
      ]
    })

    // ---- Wave 26: deeper STM blocking parity cases (+50)
    await addB("w26/takeBetween-zero-and-inverted", { kind: "queue", strategy: "bounded", cap: 4, steps: [st(op("offerAll", [1, 2, 3])), st(op("takeBetween", 0, 2)), st(op("takeBetween", 3, 1)), st(op("takeBetween", 2, 2)), st(op("takeAll"))] })
    await addB("w26/takeBetween-blocks-then-wakes", { kind: "queue", strategy: "bounded", cap: 4, steps: [st(op("takeBetween", 2, 3)), st(op("offer", 1)), st(op("offerAll", [2, 3, 4])), st(op("takeAll"))] })
    await addB("w26/end-drains-then-done", { kind: "queue", strategy: "bounded", cap: 3, steps: [st(op("offerAll", [1, 2])), st(op("end")), st(op("isOpen"), op("isClosing"), op("isDone")), st(op("offer", 3)), st(op("take")), st(op("take")), st(op("isDone")), st(op("take"))] })
    await addB("w26/end-wakes-awaitCompletion", { kind: "queue", strategy: "unbounded", steps: [st(op("awaitCompletion")), st(op("offer", 1)), st(op("end")), st(op("take")), st(op("isDone"))] })
    await addB("w26/fail-wakes-parked-taker", { kind: "queue", strategy: "bounded", cap: 2, steps: [st(op("take")), st(op("awaitCompletion")), st(op("fail", "boom")), st(op("isDone")), st(op("take"))] })
    await addB("w26/interrupt-wakes-parked-taker", { kind: "queue", strategy: "bounded", cap: 2, steps: [st(op("take")), st(op("interrupt")), st(op("isDone")), st(op("isShutdown"))] })
    await addB("w26/shutdown-wakes-offerer-and-taker", { kind: "queue", strategy: "bounded", cap: 1, steps: [st(op("offer", 1)), st(op("offer", 2)), st(op("shutdown")), st(op("isShutdown")), st(op("take"))] })
    await addB("w26/bounded-cap1-offer-take-pingpong", { kind: "queue", strategy: "bounded", cap: 1, steps: [st(op("offer", 1)), st(op("offer", 2)), st(op("take")), st(op("offer", 3)), st(op("take")), st(op("take")), st(op("isEmpty"))] })
    await addB("w26/aborted-offer-does-not-wake-taker", { kind: "queue", strategy: "unbounded", steps: [st(op("take")), ab(op("offer", 1)), st(op("isEmpty")), st(op("offer", 2))] })
    await addB("w26/aborted-take-keeps-item", { kind: "queue", strategy: "bounded", cap: 2, steps: [st(op("offer", 10)), ab(op("take")), st(op("size"), op("take"))] })
    await addB("w26/dropping-taker-blocks-until-offer", { kind: "queue", strategy: "dropping", cap: 2, steps: [st(op("take")), st(op("offerAll", [1, 2, 3])), st(op("takeAll"))] })
    await addB("w26/sliding-taker-blocks-until-offer", { kind: "queue", strategy: "sliding", cap: 2, steps: [st(op("take")), st(op("offerAll", [1, 2, 3])), st(op("takeAll"))] })
    await addB("w26/takeN-on-ending-queue", { kind: "queue", strategy: "bounded", cap: 4, steps: [st(op("offer", 1)), st(op("takeN", 3)), st(op("end")), st(op("isDone"))] })
    await addB("w26/takeBetween-on-ending-queue", { kind: "queue", strategy: "bounded", cap: 4, steps: [st(op("offer", 1)), st(op("takeBetween", 2, 4)), st(op("end")), st(op("isDone"))] })
    await addB("w26/end-wakes-blocked-offerer", { kind: "queue", strategy: "bounded", cap: 1, steps: [st(op("offer", 1)), st(op("offer", 2)), st(op("end")), st(op("take")), st(op("isDone"))] })

    // TxSemaphore blocking
    await addB("w26/sem-acquireN-exact-and-release", { kind: "sem", permits: 3, steps: [st(op("acquireN", 2)), st(op("acquireN", 2)), st(op("releaseN", 1)), st(op("available")), st(op("releaseN", 2)), st(op("available"))] })
    await addB("w26/sem-small-waiter-behind-large", { kind: "sem", permits: 3, steps: [st(op("acquireN", 3)), st(op("acquireN", 3)), st(op("acquireN", 1)), st(op("releaseN", 1)), st(op("releaseN", 2)), st(op("available"))] })
    await addB("w26/sem-aborted-release-does-not-wake", { kind: "sem", permits: 1, steps: [st(op("acquire")), st(op("acquire")), ab(op("release")), st(op("available")), st(op("release")), st(op("available"))] })
    await addB("w26/sem-aborted-acquire-restores-permits", { kind: "sem", permits: 2, steps: [ab(op("acquireN", 2)), st(op("available")), st(op("acquireN", 2)), st(op("available"))] })
    await addB("w26/sem-two-single-waiters-woken-together", { kind: "sem", permits: 2, steps: [st(op("acquireN", 2)), st(op("acquire")), st(op("acquire")), st(op("releaseN", 2)), st(op("available"))] })

    // TxDeferred blocking
    await addB("w26/deferred-three-awaiters-succeed", { kind: "deferred", steps: [st(op("await")), st(op("await")), st(op("await")), st(op("succeed", 77)), st(op("await"))] })
    await addB("w26/deferred-two-awaiters-fail", { kind: "deferred", steps: [st(op("await")), st(op("await")), st(op("fail", "err1")), st(op("await"))] })
    await addB("w26/deferred-aborted-succeed-does-not-wake", { kind: "deferred", steps: [st(op("await")), ab(op("succeed", 1)), st(op("poll")), st(op("succeed", 2))] })
    await addB("w26/deferred-aborted-fail-does-not-wake", { kind: "deferred", steps: [st(op("await")), ab(op("fail", "x")), st(op("poll")), st(op("fail", "y"))] })

    // TxPriorityQueue blocking
    await addB("w26/pq-blocked-take-gets-min-from-offerAll", { kind: "pq", init: [], steps: [st(op("take")), st(op("offerAll", [50, 10, 30])), st(op("toArray"))] })
    await addB("w26/pq-two-blocked-takers-get-sorted", { kind: "pq", init: [], steps: [st(op("take")), st(op("take")), st(op("offerAll", [4, 1, 3])), st(op("take"))] })
    await addB("w26/pq-aborted-offer-does-not-wake", { kind: "pq", init: [], steps: [st(op("take")), ab(op("offer", 1)), st(op("isEmpty")), st(op("offer", 2))] })
    await addB("w26/pq-aborted-take-preserves-min", { kind: "pq", init: [5, 2], steps: [ab(op("take")), st(op("take")), st(op("take"))] })

    // Pair (multi-TxRef) blocking
    await addB("w26/pair-transfer-blocks-until-funded", { kind: "pair", init: [5, 0], steps: [st(op("transfer", 10)), st(op("set", 12, 0)), st(op("get"))] })
    await addB("w26/pair-awaitSumAtLeast-wakes", { kind: "pair", init: [1, 2], steps: [st(op("awaitSumAtLeast", 10)), st(op("set", 4, 5)), st(op("set", 5, 5)), st(op("get"))] })
    await addB("w26/pair-aborted-set-does-not-wake-transfer", { kind: "pair", init: [0, 0], steps: [st(op("transfer", 5)), ab(op("set", 10, 0)), st(op("set", 6, 1)), st(op("get"))] })

    // TxLock blocking
    await addB("w26/lock-multi-readers-then-writer", { kind: "lock", steps: [as("A", op("acquireRead")), as("B", op("acquireRead")), st(op("readLocks"), op("readLocked"), op("writeLocked"), op("locked")), as("C", op("acquireWrite")), as("A", op("releaseRead")), st(op("readLocks"), op("writeLocks")), as("B", op("releaseRead")), st(op("readLocks"), op("writeLocks"), op("writeLocked")), as("C", op("releaseWrite")), st(op("locked"))] })
    await addB("w26/lock-writer-blocks-two-readers", { kind: "lock", steps: [as("W", op("acquireWrite")), as("R1", op("acquireRead")), as("R2", op("acquireRead")), st(op("writeLocked"), op("readLocks")), as("W", op("releaseWrite")), st(op("readLocks"), op("writeLocked")), as("R1", op("releaseRead")), as("R2", op("releaseRead")), st(op("locked"))] })
    await addB("w26/lock-rollback-acquireRead", { kind: "lock", steps: [{ ops: [op("acquireRead")], as: "A", abort: true }, st(op("readLocks"), op("locked")), as("B", op("acquireWrite")), st(op("writeLocks")), as("B", op("releaseWrite"))] })
    await addB("w26/lock-rollback-releaseRead", { kind: "lock", steps: [as("A", op("acquireRead")), as("W", op("acquireWrite")), { ops: [op("releaseRead")], as: "A", abort: true }, st(op("readLocks"), op("writeLocks")), as("A", op("releaseRead")), st(op("writeLocks")), as("W", op("releaseWrite"))] })
    await addB("w26/lock-two-writers-fifo", { kind: "lock", steps: [as("W1", op("acquireWrite")), as("W2", op("acquireWrite")), st(op("writeLocks")), as("W1", op("releaseWrite")), st(op("writeLocks")), as("W2", op("releaseWrite")), st(op("locked"))] })

    // TxPubSub blocking
    await addB("w26/pubsub-unbounded-two-subs-broadcast", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), st(op("subscribe")), st(op("publishAll", [1, 2, 3])), st(op("subSize", 0), op("subSize", 1)), st(op("take", 0), op("poll", 1)), st(op("takeAll", 0), op("takeAll", 1))] })
    await addB("w26/pubsub-publish-no-subs-drops", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("publish", 1), op("publish", 2), op("isEmpty"), op("size")), st(op("subscribe")), st(op("poll", 0))] })
    await addB("w26/pubsub-sliding-overflow", { kind: "pubsub", strategy: "sliding", cap: 2, steps: [st(op("subscribe")), st(op("publishAll", [1, 2, 3, 4])), st(op("takeAll", 0))] })
    await addB("w26/pubsub-bounded-publisher-blocks-then-wakes", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("subscribe")), st(op("publish", 1)), st(op("publish", 2)), st(op("take", 0)), st(op("take", 0))] })
    await addB("w26/pubsub-shutdown-wakes-blocked-sub", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), st(op("take", 0)), st(op("shutdown")), st(op("isShutdown"))] })
    await addB("w26/pubsub-shutdown-wakes-blocked-pub", { kind: "pubsub", strategy: "bounded", cap: 1, steps: [st(op("subscribe")), st(op("publish", 1)), st(op("publish", 2)), st(op("shutdown")), st(op("isShutdown"))] })
    await addB("w26/pubsub-aborted-publish-not-seen", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), ab(op("publish", 99)), st(op("poll", 0)), st(op("publish", 5)), st(op("take", 0))] })
    await addB("w26/pubsub-late-sub-misses-old-messages", { kind: "pubsub", strategy: "unbounded", steps: [st(op("subscribe")), st(op("publish", 1)), st(op("subscribe")), st(op("publish", 2)), st(op("takeAll", 0), op("takeAll", 1))] })

    // TxSubscriptionRef blocking
    await addB("w26/subref-initial-value-and-poll", { kind: "subref", init: 42, steps: [st(op("subscribe")), st(op("poll", 0)), st(op("poll", 0)), st(op("set", 43)), st(op("take", 0))] })
    await addB("w26/subref-blocked-take-wakes-on-update", { kind: "subref", init: 1, steps: [st(op("subscribe")), st(op("take", 0)), st(op("take", 0)), st(op("update", 9)), st(op("get"))] })
    await addB("w26/subref-unsubscribe-stops-delivery", { kind: "subref", init: 0, steps: [st(op("subscribe")), st(op("subscribe")), st(op("set", 1)), st(op("unsubscribe", 0)), st(op("set", 2)), st(op("takeAll", 1))] })
    await addB("w26/subref-aborted-set-does-not-wake-sub", { kind: "subref", init: 5, steps: [st(op("subscribe")), st(op("take", 0)), st(op("take", 0)), ab(op("set", 99)), st(op("set", 6))] })
    await addB("w26/subref-subSize-tracking", { kind: "subref", init: 1, steps: [st(op("subscribe")), st(op("subSize", 0)), st(op("set", 2), op("set", 3)), st(op("subSize", 0)), st(op("takeAll", 0)), st(op("subSize", 0))] })

    // TxRef blocking
    await addB("w26/ref-aborted-update-does-not-wake-waiter", { kind: "ref", init: 0, steps: [st(op("awaitAtLeast", 5)), ab(op("update", 10)), st(op("get")), st(op("update", 5))] })

    return out
  }
}