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

    return out
  }
}