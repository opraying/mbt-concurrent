// Stm: Effect 4.2.0's transactional data structures (TxRef, TxQueue,
// TxHashMap, TxHashSet, TxChunk, TxPriorityQueue, TxSemaphore, TxDeferred).
// A case is a sequence of transactions on one structure; each transaction
// runs its operations atomically and may abort at the end (its writes must
// then be rolled back). Results are recorded per operation (maps and sets
// as sorted arrays, since their iteration order is an implementation detail).
// Only non-blocking operations are used, so every case is deterministic. The
// MoonBit side replays the scripts in Stm/oracle_stm_test.mbt.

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
      deferred: () => TxDeferred.make()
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
        case "sem.available": return TxSemaphore.available(s)
        case "sem.capacity": return TxSemaphore.capacity(s)
        case "sem.tryAcquire": return TxSemaphore.tryAcquire(s)
        case "sem.tryAcquireN": return TxSemaphore.tryAcquireN(s, a[0])
        case "sem.release": return Effect.as(TxSemaphore.release(s), null)
        case "sem.releaseN": return Effect.as(TxSemaphore.releaseN(s, a[0]), null)
        case "deferred.succeed": return TxDeferred.succeed(s, a[0])
        case "deferred.fail": return TxDeferred.fail(s, a[0])
        case "deferred.poll": return Effect.map(TxDeferred.poll(s), (o) => Option.isSome(o) ? (Result.isSuccess(o.value) ? { ok: o.value.success } : { err: o.value.failure }) : null)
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
    for (let n = 0; n < 40; n++) {
      const kind = pick(["queue", "map", "chunk", "pq"])
      const steps = Array.from({ length: int(2, 6) }, () => ({ ops: Array.from({ length: int(1, 4) }, gen[kind]), ...(r() < 0.25 ? { abort: true } : {}) }))
      const spec = { kind, steps }
      if (kind === "queue") Object.assign(spec, { strategy: pick(["dropping", "sliding", "unbounded"]), cap: int(1, 4) })
      if (kind === "map") spec.init = [["a", 1]]
      if (kind === "chunk" || kind === "pq") spec.init = [int(0, 9), int(0, 9)]
      spec.steps.push({ ops: [kind === "map" ? op("entries") : kind === "queue" ? op("size") : kind === "chunk" ? op("get") : op("toArray")] })
      await add("sampled-" + n, spec)
    }
    return out
  }
}