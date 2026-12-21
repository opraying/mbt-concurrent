// Layer / Context: deterministic layer graphs built with Effect's Layer
// (merge, mergeAll, provide, provideMerge, fresh, shared instances memoized by
// identity, failures) and Context operations (add, merge, mergeAll, pick,
// omit, get). Every leaf layer logs its build and its release, so a case
// records the build order, the release order when the scope closes, the
// output context (service keys in order and values) and the exit. The MoonBit
// side replays the same graph in Layer/oracle_layer_test.mbt.

export const suite = {
  name: "layer",
  pkg: "Layer",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Context = await load("Context")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Scope = await load("Scope")
    const Schedule = await load("Schedule")
    const tags = {}
    const tag = (name) => (tags[name] ??= Context.Service(name))
    // The CurrentMemoMap service Effect adds to every built context is internal.
    const valuesOf = (ctx) => Array.from(ctx.mapUnsafe.entries()).filter(([k]) => k !== "effect/Layer/CurrentMemoMap").map(([k, v]) => [k, v])
    const out = []

    // ---- Layer graphs
    const runGraph = async (spec) => {
      const log = []
      const shared = {}
      const leaf = (l) => {
        let attempts = 0
        return Layer.effect(tag(l.name), Effect.gen(function*() {
          const deps = []
          for (const n of l.needs ?? []) deps.push(yield* tag(n))
          attempts += 1
          if (l.fail || (l.failTimes !== undefined && attempts <= l.failTimes)) {
            log.push("fail:" + l.name)
            return yield* Effect.fail("err:" + l.name)
          }
          log.push("build:" + l.name)
          yield* Effect.addFinalizer(() => Effect.sync(() => log.push("release:" + l.name)))
          return l.name + "(" + deps.join(",") + ")"
        }))
      }
      const toLayer = (n) => {
        switch (n.t) {
          case "leaf": return leaf(n)
          case "ref": return (shared[n.id] ??= toLayer(spec.shared[n.id]))
          case "merge": return Layer.merge(toLayer(n.a), toLayer(n.b))
          case "mergeAll": return Layer.mergeAll(...n.xs.map(toLayer))
          case "provide": return Layer.provide(toLayer(n.self), toLayer(n.that))
          case "provideMerge": return Layer.provideMerge(toLayer(n.self), toLayer(n.that))
          case "fresh": return Layer.fresh(toLayer(n.l))
          case "orElse": return Layer.catch(toLayer(n.self), () => toLayer(n.fallback))
          case "catchAll": return Layer.catch(toLayer(n.self), (e) => { log.push("caught:" + e); return toLayer(n.fallback) })
          case "retry": { const inner = toLayer(n.l); return Layer.fromBuild((memoMap, scope) => Effect.retry(Layer.buildWithMemoMap(inner, memoMap, scope), Schedule.recurs(n.times))) }
          case "updateService": return Layer.updateService(toLayer(n.l), tag(n.name), (v) => v + n.suffix)
        }
        throw new Error("unknown node " + n.t)
      }
      const layer = toLayer(spec.layer)
      const exit = await Effect.runPromise(Effect.exit(Effect.gen(function*() {
        const scope = yield* Scope.make()
        const ctx = yield* Effect.exit(Layer.buildWithScope(layer, scope))
        log.push("closing")
        yield* Scope.close(scope, Exit.void)
        return ctx
      })))
      const inner = exit.value
      if (Exit.isSuccess(inner)) return { log, services: valuesOf(inner.value) }
      const err = Cause.findErrorOption(inner.cause)
      return { log, err: err._tag === "Some" ? err.value : null }
    }
    const add = async (id, spec) => out.push({ id: "graph/" + id, op: "graph", in: spec, out: await runGraph(spec) })
    const L = (name, needs, extra = {}) => ({ t: "leaf", name, ...(needs ? { needs } : {}), ...extra })
    const ref = (id) => ({ t: "ref", id })
    await add("leaf", { layer: L("A") })
    await add("merge", { layer: { t: "merge", a: L("A"), b: L("B") } })
    await add("merge-same-key", { layer: { t: "merge", a: L("A"), b: { t: "leaf", name: "A", needs: [] } } })
    await add("mergeAll", { layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C")] } })
    await add("provide", { layer: { t: "provide", self: L("B", ["A"]), that: L("A") } })
    await add("provideMerge", { layer: { t: "provideMerge", self: L("B", ["A"]), that: L("A") } })
    await add("provide-chain", { layer: { t: "provide", self: { t: "provide", self: L("C", ["B"]), that: L("B", ["A"]) }, that: L("A") } })
    await add("provideMerge-chain", { layer: { t: "provideMerge", self: L("C", ["B", "A"]), that: { t: "provideMerge", self: L("B", ["A"]), that: L("A") } } })
    await add("provide-mergeAll", { layer: { t: "provide", self: { t: "mergeAll", xs: [L("B", ["A"]), L("C", ["A"])] }, that: L("A") } })
    await add("shared-memoized", { shared: { a: L("A") }, layer: { t: "merge", a: { t: "provide", self: L("B", ["A"]), that: ref("a") }, b: { t: "provide", self: L("C", ["A"]), that: ref("a") } } })
    await add("shared-mergeAll", { shared: { a: L("A") }, layer: { t: "mergeAll", xs: [ref("a"), ref("a"), L("B")] } })
    await add("shared-fresh", { shared: { a: L("A") }, layer: { t: "merge", a: { t: "provide", self: L("B", ["A"]), that: ref("a") }, b: { t: "provide", self: L("C", ["A"]), that: { t: "fresh", l: ref("a") } } } })
    await add("fresh-twice", { shared: { a: L("A") }, layer: { t: "mergeAll", xs: [{ t: "fresh", l: ref("a") }, { t: "fresh", l: ref("a") }] } })
    await add("diamond", { shared: { a: L("A") }, layer: { t: "provideMerge", self: L("D", ["B", "C"]), that: { t: "mergeAll", xs: [{ t: "provide", self: L("B", ["A"]), that: ref("a") }, { t: "provide", self: L("C", ["A"]), that: ref("a") }] } } })
    await add("fail-leaf", { layer: L("A", [], { fail: true }) })
    await add("fail-provide-dep", { layer: { t: "provide", self: L("B", ["A"]), that: L("A", [], { fail: true }) } })
    await add("fail-after-build", { layer: { t: "provide", self: L("B", ["A"], { fail: true }), that: L("A") } })
    await add("fail-in-merge", { layer: { t: "mergeAll", xs: [L("A"), L("B", [], { fail: true }), L("C")] } })
    await add("nested-merge", { layer: { t: "merge", a: { t: "merge", a: L("A"), b: L("B") }, b: { t: "merge", a: L("C"), b: L("D") } } })
    await add("provide-merge-overrides", { layer: { t: "provideMerge", self: L("A", ["B"]), that: { t: "merge", a: L("A"), b: L("B") } } })
    await add("mergeAll-empty", { layer: { t: "mergeAll", xs: [] } })
    await add("mergeAll-single-leaf", { layer: { t: "mergeAll", xs: [L("A")] } })
    await add("mergeAll-four", { layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C"), L("D")] } })
    await add("provide-chain-4", { layer: { t: "provide", self: L("D", ["C"]), that: { t: "provide", self: L("C", ["B"]), that: { t: "provide", self: L("B", ["A"]), that: L("A") } } } })
    await add("provideMerge-chain-4", { layer: { t: "provideMerge", self: L("D", ["C", "B", "A"]), that: { t: "provideMerge", self: L("C", ["B", "A"]), that: { t: "provideMerge", self: L("B", ["A"]), that: L("A") } } } })
    await add("deep-diamond", { shared: { a: L("A"), b: { t: "provide", self: L("B", ["A"]), that: ref("a") }, c: { t: "provide", self: L("C", ["A"]), that: ref("a") } }, layer: { t: "provideMerge", self: L("E", ["B", "C", "D"]), that: { t: "mergeAll", xs: [ref("b"), ref("c"), { t: "provide", self: L("D", ["B", "C"]), that: { t: "merge", a: ref("b"), b: ref("c") } }] } } })
    await add("shared-three-consumers", { shared: { a: L("A") }, layer: { t: "mergeAll", xs: [{ t: "provide", self: L("B", ["A"]), that: ref("a") }, { t: "provide", self: L("C", ["A"]), that: ref("a") }, { t: "provide", self: L("D", ["A"]), that: ref("a") }] } })
    await add("fresh-in-provideMerge", { shared: { a: L("A") }, layer: { t: "merge", a: { t: "provideMerge", self: L("B", ["A"]), that: ref("a") }, b: { t: "provideMerge", self: L("C", ["A"]), that: { t: "fresh", l: ref("a") } } } })
    await add("fresh-nested", { shared: { a: L("A") }, layer: { t: "merge", a: { t: "fresh", l: { t: "fresh", l: ref("a") } }, b: ref("a") } })
    await add("fail-deep-chain-end", { layer: { t: "provide", self: L("C", ["B"], { fail: true }), that: { t: "provide", self: L("B", ["A"]), that: L("A") } } })
    await add("fail-deep-chain-mid", { layer: { t: "provide", self: L("C", ["B"]), that: { t: "provide", self: L("B", ["A"], { fail: true }), that: L("A") } } })
    await add("fail-provideMerge-self", { layer: { t: "provideMerge", self: L("B", ["A"], { fail: true }), that: L("A") } })
    await add("fail-provideMerge-that", { layer: { t: "provideMerge", self: L("B", ["A"]), that: L("A", [], { fail: true }) } })
    await add("fail-diamond-right", { shared: { a: L("A") }, layer: { t: "merge", a: { t: "provide", self: L("B", ["A"]), that: ref("a") }, b: { t: "provide", self: L("C", ["A"], { fail: true }), that: ref("a") } } })
    await add("fail-shared-once", { shared: { a: L("A", [], { fail: true }) }, layer: { t: "merge", a: ref("a"), b: ref("a") } })
    await add("fail-fresh-twice", { shared: { a: L("A", [], { fail: true }) }, layer: { t: "merge", a: { t: "fresh", l: ref("a") }, b: { t: "fresh", l: ref("a") } } })
    await add("merge-override-provide", { layer: { t: "provide", self: L("C", ["A"]), that: { t: "merge", a: L("A"), b: L("A") } } })

    // Wave 19: orElse, catchAll, retry, updateService, memoMap/fresh, scoped finalizer ordering
    await add("orElse-succeeds-no-fallback", { layer: { t: "orElse", self: L("A"), fallback: L("B") } })
    await add("orElse-fails-uses-fallback", { layer: { t: "orElse", self: L("A", [], { fail: true }), fallback: L("B") } })
    await add("orElse-both-fail", { layer: { t: "orElse", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) } })
    await add("orElse-chained-3", { layer: { t: "orElse", self: { t: "orElse", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) }, fallback: L("C") } })
    await add("orElse-releases-partial-dep", { layer: { t: "orElse", self: { t: "provide", self: L("B", ["A"], { fail: true }), that: L("A") }, fallback: L("C") } })
    await add("orElse-with-shared-dep", {
      shared: { a: L("A") },
      layer: { t: "provide", self: { t: "orElse", self: L("B", ["A"], { fail: true }), fallback: L("C", ["A"]) }, that: ref("a") }
    })
    await add("orElse-inside-merge", { layer: { t: "merge", a: { t: "orElse", self: L("A", [], { fail: true }), fallback: L("A2") }, b: L("B") } })
    await add("orElse-inside-provide", { layer: { t: "provide", self: L("C", ["B"]), that: { t: "orElse", self: L("B", [], { fail: true }), fallback: L("B") } } })
    await add("catchAll-succeeds", { layer: { t: "catchAll", self: L("A"), fallback: L("B") } })
    await add("catchAll-recovers", { layer: { t: "catchAll", self: L("A", [], { fail: true }), fallback: L("B") } })
    await add("catchAll-fallback-fails", { layer: { t: "catchAll", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) } })
    await add("catchAll-nested", { layer: { t: "catchAll", self: { t: "catchAll", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) }, fallback: L("C") } })
    await add("catchAll-with-dep", { layer: { t: "provide", self: { t: "catchAll", self: L("B", ["A"], { fail: true }), fallback: L("C", ["A"]) }, that: L("A") } })
    await add("retry-0-succeeds", { layer: { t: "retry", l: L("A"), times: 2 } })
    await add("retry-1-then-succeeds", { layer: { t: "retry", l: L("A", [], { failTimes: 1 }), times: 2 } })
    await add("retry-2-then-succeeds", { layer: { t: "retry", l: L("A", [], { failTimes: 2 }), times: 2 } })
    await add("retry-exhausted", { layer: { t: "retry", l: L("A", [], { failTimes: 3 }), times: 2 } })
    await add("retry-zero-times-fails", { layer: { t: "retry", l: L("A", [], { failTimes: 1 }), times: 0 } })
    await add("retry-with-dep-provides-once", {
      shared: { a: L("A") },
      layer: { t: "provide", self: { t: "retry", l: L("B", ["A"], { failTimes: 1 }), times: 2 }, that: ref("a") }
    })
    await add("retry-then-orElse", { layer: { t: "orElse", self: { t: "retry", l: L("A", [], { failTimes: 3 }), times: 1 }, fallback: L("B") } })
    await add("updateService-basic", { layer: { t: "provide", self: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":updated" }, that: L("A") } })
    await add("updateService-chained", { layer: { t: "provide", self: { t: "updateService", l: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":1" }, name: "A", suffix: ":2" }, that: L("A") } })
    await add("updateService-in-provideMerge", { layer: { t: "provideMerge", self: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: "!" }, that: L("A") } })
    await add("updateService-two-consumers", {
      shared: { a: L("A") },
      layer: {
        t: "merge",
        a: { t: "provide", self: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":b" }, that: ref("a") },
        b: { t: "provide", self: L("C", ["A"]), that: ref("a") }
      }
    })
    await add("fresh-breaks-memo-in-merge", {
      shared: { a: L("A") },
      layer: { t: "merge", a: ref("a"), b: { t: "fresh", l: ref("a") } }
    })
    await add("fresh-both-sides", {
      shared: { a: L("A") },
      layer: { t: "merge", a: { t: "fresh", l: ref("a") }, b: { t: "fresh", l: ref("a") } }
    })
    await add("fresh-diamond-shared-vs-fresh", {
      shared: { a: L("A") },
      layer: {
        t: "merge",
        a: { t: "provide", self: L("B", ["A"]), that: ref("a") },
        b: { t: "provide", self: L("C", ["A"]), that: { t: "fresh", l: ref("a") } }
      }
    })
    await add("memo-shared-3-way", {
      shared: { a: L("A") },
      layer: {
        t: "mergeAll",
        xs: [
          { t: "provide", self: L("B", ["A"]), that: ref("a") },
          { t: "provide", self: L("C", ["A"]), that: ref("a") },
          { t: "provide", self: L("D", ["A"]), that: ref("a") }
        ]
      }
    })
    await add("provideMerge-chain-3", {
      layer: { t: "provideMerge", self: { t: "provideMerge", self: L("C", ["B"]), that: L("B", ["A"]) }, that: L("A") }
    })
    await add("provideMerge-shared-base", {
      shared: { a: L("A") },
      layer: {
        t: "merge",
        a: { t: "provideMerge", self: L("B", ["A"]), that: ref("a") },
        b: { t: "provideMerge", self: L("C", ["A"]), that: ref("a") }
      }
    })
    await add("mergeAll-4-layers", { layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C"), L("D")] } })
    await add("mergeAll-fail-3rd-releases-1st-2nd", { layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C", [], { fail: true }), L("D")] } })
    await add("provide-fail-in-middle-chain", {
      layer: { t: "provide", self: { t: "provide", self: L("C", ["B"]), that: L("B", ["A"], { fail: true }) }, that: L("A") }
    })
    await add("provide-fail-at-top-releases-chain", {
      layer: { t: "provide", self: { t: "provide", self: L("C", ["B"], { fail: true }), that: L("B", ["A"]) }, that: L("A") }
    })
    await add("provideMerge-fail-at-self-releases-that", {
      layer: { t: "provideMerge", self: L("B", ["A"], { fail: true }), that: L("A") }
    })
    await add("provideMerge-fail-at-that", {
      layer: { t: "provideMerge", self: L("B", ["A"]), that: L("A", [], { fail: true }) }
    })
    await add("fresh-nested-twice", {
      shared: { a: L("A") },
      layer: { t: "merge", a: ref("a"), b: { t: "fresh", l: { t: "fresh", l: ref("a") } } }
    })
    await add("mergeAll-single", { layer: { t: "mergeAll", xs: [L("A")] } })

    // ---- Context operations
    const runCtx = (spec) => {
      const build = (pairs) => pairs.reduce((ctx, [k, v]) => Context.add(ctx, tag(k), v), Context.empty())
      let ctx = build(spec.base)
      for (const op of spec.ops) {
        switch (op.t) {
          case "add": ctx = Context.add(ctx, tag(op.k), op.v); break
          case "merge": ctx = Context.merge(ctx, build(op.with)); break
          case "mergeLeft": ctx = Context.merge(build(op.with), ctx); break
          case "mergeAll": ctx = Context.mergeAll(ctx, ...op.with.map(build)); break
          case "pick": ctx = Context.pick(...op.keys.map(tag))(ctx); break
          case "omit": ctx = Context.omit(...op.keys.map(tag))(ctx); break
        }
      }
      const got = (spec.get ?? []).map((k) => { const o = Context.getOption(ctx, tag(k)); return o._tag === "Some" ? o.value : null })
      return { services: valuesOf(ctx), get: got }
    }
    const addCtx = (id, spec) => out.push({ id: "context/" + id, op: "context", in: spec, out: runCtx(spec) })
    addCtx("add-order", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [], get: ["A", "C", "Z"] })
    addCtx("add-replace", { base: [["A", 1], ["B", 2]], ops: [{ t: "add", k: "A", v: 9 }], get: ["A"] })
    addCtx("merge", { base: [["A", 1], ["B", 2]], ops: [{ t: "merge", with: [["C", 3], ["A", 4]] }], get: ["A", "B", "C"] })
    addCtx("merge-left", { base: [["A", 1], ["B", 2]], ops: [{ t: "mergeLeft", with: [["C", 3], ["A", 4]] }], get: ["A"] })
    addCtx("merge-empty", { base: [], ops: [{ t: "merge", with: [["A", 1]] }, { t: "merge", with: [] }], get: ["A"] })
    addCtx("mergeAll", { base: [["A", 1]], ops: [{ t: "mergeAll", with: [[["B", 2], ["A", 5]], [["C", 3], ["B", 6]], []] }], get: ["A", "B", "C"] })
    addCtx("pick", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "pick", keys: ["C", "A", "Z"] }], get: ["A", "B", "C"] })
    addCtx("omit", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "omit", keys: ["B", "Z"] }], get: ["A", "B", "C"] })
    addCtx("pick-then-add", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "pick", keys: ["B"] }, { t: "add", k: "A", v: 7 }], get: ["A", "B"] })
    addCtx("omit-all", { base: [["A", 1], ["B", 2]], ops: [{ t: "omit", keys: ["A", "B"] }, { t: "add", k: "C", v: 0 }], get: ["A", "C"] })
    addCtx("empty", { base: [], ops: [], get: ["A"] })
    addCtx("mergeAll-3", { base: [["A", 1]], ops: [{ t: "mergeAll", with: [[["B", 2]], [["C", 3], ["A", 9]]] }], get: ["A", "B", "C"] })
    addCtx("pick-empty", { base: [["A", 1], ["B", 2]], ops: [{ t: "pick", keys: [] }], get: ["A", "B"] })
    addCtx("pick-missing", { base: [["A", 1], ["B", 2]], ops: [{ t: "pick", keys: ["B", "Z"] }], get: ["A", "B", "Z"] })
    addCtx("omit-all-check", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "omit", keys: ["A", "B", "C"] }], get: ["A", "B", "C"] })
    addCtx("omit-missing", { base: [["A", 1], ["B", 2]], ops: [{ t: "omit", keys: ["Z"] }], get: ["A", "B"] })
    addCtx("add-omit-add", { base: [["A", 1], ["B", 2]], ops: [{ t: "omit", keys: ["A"] }, { t: "add", k: "A", v: 99 }, { t: "add", k: "C", v: 3 }], get: ["A", "B", "C"] })
    addCtx("pick-then-merge", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "pick", keys: ["A", "C"] }, { t: "merge", with: [["B", 20], ["C", 30]] }], get: ["A", "B", "C"] })
    addCtx("omit-then-pick", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "omit", keys: ["B"] }, { t: "pick", keys: ["B", "C"] }], get: ["A", "B", "C"] })
    addCtx("mergeLeft-override", { base: [["A", 1], ["B", 2]], ops: [{ t: "mergeLeft", with: [["A", 99], ["C", 3]] }], get: ["A", "B", "C"] })
    // ---- LayerMap / ManagedRuntime (live Effect 4.2.0)
    const TC = await load("testing/TestClock")
    const LayerMap = await load("LayerMap")
    const ManagedRuntime = await load("ManagedRuntime")
    const tagA = Context.Service("A")
    const tagD = Context.Service("D")
    const causeOf = (cause) => cause.reasons.map((r) => {
      if (r._tag === "Fail") return ["Fail", typeof r.error === "string" ? r.error : (r.error?._tag ?? String(r.error))]
      if (r._tag === "Die") return ["Die", String(r.defect instanceof Error ? r.defect.message : r.defect)]
      return [r._tag, ""]
    })
    const runLayerMap = async (spec) => {
      const log = []
      const lookup = (k) => {
        if (k.startsWith("fail")) return Layer.effect(tagA, Effect.sync(() => log.push("build:" + k)).pipe(Effect.andThen(Effect.fail("boom:" + k))))
        if (k.startsWith("die")) return Layer.effect(tagA, Effect.sync(() => { log.push("build:" + k); throw new Error("kaput:" + k) }))
        const base = Layer.effect(tagA, Effect.acquireRelease(Effect.sync(() => { log.push("build:" + k); return "v:" + k }), () => Effect.sync(() => log.push("release:" + k))))
        if (!spec.dep) return base
        return base.pipe(Layer.provide(depLayer))
      }
      const depLayer = Layer.effect(tagD, Effect.acquireRelease(Effect.sync(() => { log.push("build:D"); return "d" }), () => Effect.sync(() => log.push("release:D"))))
      const opts = {}
      if (spec.ttl !== undefined && spec.ttl !== null) opts.idleTimeToLive = spec.ttl
      if (spec.ttlFn) opts.idleTimeToLive = (k) => spec.ttlFn[k] ?? spec.ttlFn["*"]
      const scopes = {}
      const steps = []
      const prog = Effect.gen(function*() {
        let m
        if (spec.record) {
          const rec = {}
          for (const k of spec.record) rec[k] = lookup(k)
          m = yield* LayerMap.fromRecord(rec, opts)
        } else {
          m = yield* LayerMap.make(lookup, opts)
        }
        for (const st of spec.steps) {
          const entry = { t: st.t }
          if (st.t === "get") {
            scopes[st.s] ??= yield* Scope.make()
            const ex = yield* Effect.exit(Layer.buildWithScope(m.get(st.k), scopes[st.s]))
            entry.r = Exit.isSuccess(ex) ? { ok: true, v: Context.get(ex.value, tagA) } : { ok: false, cause: causeOf(ex.cause) }
          } else if (st.t === "getOption") {
            scopes[st.s] ??= yield* Scope.make()
            const ex = yield* Effect.exit(Scope.provide(m.contextEffectOption(st.k), scopes[st.s]))
            entry.r = Exit.isSuccess(ex) ? { ok: true, v: ex.value._tag === "Some" ? Context.get(ex.value.value, tagA) : null } : { ok: false, cause: causeOf(ex.cause) }
          } else if (st.t === "close") {
            if (scopes[st.s]) { yield* Scope.close(scopes[st.s], Exit.void); delete scopes[st.s] }
          } else if (st.t === "invalidate") {
            yield* m.invalidate(st.k)
          } else if (st.t === "adjust") {
            yield* TC.adjust(st.ms)
          }
          entry.log = [...log]
          steps.push(entry)
        }
      })
      const outer = await Effect.runPromise(Effect.exit(Effect.scoped(prog).pipe(Effect.provide(TC.layer()))))
      return { steps, end: [...log], outer: Exit.isSuccess(outer) ? "ok" : causeOf(outer.cause) }
    }
    const addLM = async (id, spec) => out.push({ id: "layermap/" + id, op: "layermap", in: spec, out: await runLayerMap(spec) })
    const get = (s, k) => ({ t: "get", s, k })
    const getOption = (s, k) => ({ t: "getOption", s, k })
    const close = (s) => ({ t: "close", s })
    const invalidate = (k) => ({ t: "invalidate", k })
    const adjust = (ms) => ({ t: "adjust", ms })
    await addLM("cache-shared", { ttl: 1000, steps: [get("s1", "a"), get("s2", "a"), get("s3", "b"), close("s1"), close("s2"), close("s3")] })
    await addLM("idle-retained-within-ttl", { ttl: 1000, steps: [get("s1", "a"), close("s1"), adjust(500), get("s2", "a"), close("s2")] })
    await addLM("idle-expires", { ttl: 1000, steps: [get("s1", "a"), close("s1"), adjust(1000), get("s2", "a"), close("s2"), adjust(1000)] })
    await addLM("no-ttl-release-on-last-close", { steps: [get("s1", "a"), get("s2", "a"), close("s1"), close("s2"), get("s3", "a"), close("s3")] })
    await addLM("zero-ttl", { ttl: 0, steps: [get("s1", "a"), close("s1"), get("s2", "a"), close("s2")] })
    await addLM("per-key-ttl", { ttlFn: { short: 100, "*": 5000 }, steps: [get("s1", "short"), get("s2", "long"), close("s1"), close("s2"), adjust(100), adjust(4900)] })
    await addLM("invalidate-idle", { ttl: 5000, steps: [get("s1", "a"), close("s1"), invalidate("a"), get("s2", "a"), close("s2")] })
    await addLM("invalidate-held", { ttl: 5000, steps: [get("s1", "a"), invalidate("a"), get("s2", "a"), close("s1"), close("s2")] })
    await addLM("invalidate-missing", { ttl: 5000, steps: [invalidate("nope"), get("s1", "a"), invalidate("a"), close("s1")] })
    await addLM("failure-cached", { ttl: 1000, steps: [get("s1", "fail1"), close("s1"), get("s2", "fail1"), close("s2"), adjust(1000), get("s3", "fail1"), close("s3")] })
    await addLM("failure-invalidated", { ttl: 5000, steps: [get("s1", "fail1"), close("s1"), invalidate("fail1"), get("s2", "fail1"), close("s2"), get("s3", "ok")] })
    await addLM("failure-no-ttl", { steps: [get("s1", "fail1"), close("s1"), get("s2", "fail1"), close("s2")] })
    await addLM("defect-lookup", { ttl: 1000, steps: [get("s1", "die1"), close("s1"), get("s2", "die1"), close("s2"), get("s3", "a")] })
    await addLM("get-option", { ttl: 1000, steps: [getOption("o1", "a"), get("s1", "a"), getOption("o2", "a"), close("o2"), close("s1"), getOption("o3", "a"), close("o3"), adjust(1000), getOption("o4", "a"), close("o4")] })
    await addLM("get-option-failed", { ttl: 1000, steps: [get("s1", "fail1"), close("s1"), getOption("o1", "fail1"), close("o1")] })
    await addLM("from-record", { record: ["x", "y"], ttl: 1000, steps: [get("s1", "x"), get("s2", "y"), get("s3", "x"), close("s1"), close("s2"), close("s3"), get("s4", "zz")] })
    await addLM("shared-dep-memo", { dep: true, steps: [get("s1", "k1"), get("s2", "k2"), close("s1"), close("s2")] })
    await addLM("held-across-ttl", { ttl: 1000, steps: [get("s1", "a"), adjust(5000), get("s2", "a"), close("s1"), close("s2"), adjust(1000)] })

    // ---- LayerRef (live Effect 4.2.0): one layer-built service shared through an
    // RcRef, lazily built, kept while idle for idleTimeToLive, invalidated /
    // refreshed on demand, released when its owner scope closes. Steps are
    // recorded with the build/release log so far (builds are numbered per
    // LayerRef so a rebuild is distinguishable from a reuse).
    const LayerRef = await load("LayerRef")
    const runLayerRef = async (spec) => {
      const rlog = []
      let builds = 0
      const kind = spec.kind ?? "ok"
      const layer = Layer.effect(tagA, Effect.suspend(() => {
        builds += 1
        const name = "A" + builds
        if (kind === "fail" || (kind === "failOnce" && builds === 1)) {
          return Effect.sync(() => rlog.push("build:" + name)).pipe(Effect.andThen(Effect.fail("boom")))
        }
        if (kind === "die") return Effect.sync(() => { rlog.push("build:" + name); throw new Error("kaput") })
        return Effect.acquireRelease(Effect.sync(() => { rlog.push("build:" + name); return name }), () => Effect.sync(() => rlog.push("release:" + name)))
      }))
      const opts = {}
      if (spec.ttl !== undefined && spec.ttl !== null) opts.idleTimeToLive = spec.ttl
      if (spec.preload) opts.preload = true
      const steps = []
      const prog = Effect.gen(function*() {
        const owner = yield* Scope.make()
        const rec = (t, r) => steps.push({ t, ...(r !== undefined ? { r } : {}), log: [...rlog] })
        const refEx = yield* Effect.exit(Effect.provideService(LayerRef.make(layer, opts), Scope.Scope, owner))
        if (!Exit.isSuccess(refEx)) {
          rec("make", { ok: false, cause: causeOf(refEx.cause) })
          yield* Scope.close(owner, Exit.void)
          rec("closeOwner")
          return
        }
        const ref = refEx.value
        rec("make", { ok: true })
        const scopes = {}
        let ownerClosed = false
        for (const st of spec.steps) {
          if (st.t === "get" || st.t === "context") {
            scopes[st.s] ??= yield* Scope.make()
            const eff = st.t === "get" ? Layer.build(ref.get) : ref.contextEffect
            const ex = yield* Effect.exit(Effect.provideService(eff, Scope.Scope, scopes[st.s]))
            rec(st.t + ":" + st.s, Exit.isSuccess(ex) ? { ok: true, v: Context.get(ex.value, tagA) } : { ok: false, cause: causeOf(ex.cause) })
          } else if (st.t === "close") {
            if (scopes[st.s]) { yield* Scope.close(scopes[st.s], Exit.void); delete scopes[st.s] }
            rec("close:" + st.s)
          } else if (st.t === "adjust") {
            yield* TC.adjust(st.ms)
            yield* Effect.yieldNow
            yield* Effect.yieldNow
            rec("adjust:" + st.ms)
          } else if (st.t === "invalidate") {
            yield* ref.invalidate
            rec("invalidate")
          } else if (st.t === "refresh") {
            const ex = yield* Effect.exit(ref.refresh)
            rec("refresh", Exit.isSuccess(ex) ? { ok: true } : { ok: false, cause: causeOf(ex.cause) })
          } else if (st.t === "closeOwner") {
            yield* Scope.close(owner, Exit.void)
            ownerClosed = true
            yield* Effect.yieldNow
            rec("closeOwner")
          }
        }
        for (const s of Object.values(scopes)) yield* Scope.close(s, Exit.void)
        if (!ownerClosed) yield* Scope.close(owner, Exit.void)
      })
      const outer = await Effect.runPromise(Effect.exit(Effect.scoped(prog).pipe(Effect.provide(TC.layer()))))
      return { steps, end: [...rlog], outer: Exit.isSuccess(outer) ? "ok" : causeOf(outer.cause) }
    }
    const addLR = async (id, spec) => out.push({ id: "layerref/" + id, op: "layerref", in: spec, out: await runLayerRef(spec) })
    const rget = (s) => ({ t: "get", s })
    const rctx = (s) => ({ t: "context", s })
    const rclose = (s) => ({ t: "close", s })
    const radj = (ms) => ({ t: "adjust", ms })
    const rinval = { t: "invalidate" }
    const rrefresh = { t: "refresh" }
    const rcloseOwner = { t: "closeOwner" }
    await addLR("lazy-until-first-get", { ttl: 1000, steps: [rget("s1"), rclose("s1")] })
    await addLR("shared-sequential", { ttl: 1000, steps: [rget("s1"), rclose("s1"), rget("s2"), rclose("s2"), rget("s3"), rclose("s3")] })
    await addLR("shared-concurrent-borrows", { ttl: 1000, steps: [rget("s1"), rget("s2"), rget("s3"), rclose("s1"), rclose("s2"), rclose("s3"), radj(1000)] })
    await addLR("no-ttl-release-on-last-close", { steps: [rget("s1"), rget("s2"), rclose("s1"), rclose("s2"), rget("s3"), rclose("s3")] })
    await addLR("zero-ttl", { ttl: 0, steps: [rget("s1"), rget("s2"), rclose("s1"), rclose("s2"), rget("s3"), rclose("s3")] })
    await addLR("idle-retained-within-ttl", { ttl: 1000, steps: [rget("s1"), rclose("s1"), radj(999), rget("s2"), rclose("s2"), radj(1000)] })
    await addLR("idle-expires", { ttl: 1000, steps: [rget("s1"), rclose("s1"), radj(1000), rget("s2"), rclose("s2"), radj(1000)] })
    await addLR("idle-expires-stepped", { ttl: 1000, steps: [rget("s1"), rclose("s1"), radj(400), radj(400), radj(200), rget("s2"), rclose("s2")] })
    await addLR("held-across-ttl", { ttl: 1000, steps: [rget("s1"), radj(5000), rget("s2"), rclose("s1"), rclose("s2"), radj(999), radj(1)] })
    await addLR("reborrow-resets-idle", { ttl: 1000, steps: [rget("s1"), rclose("s1"), radj(600), rget("s2"), rclose("s2"), radj(600), rget("s3"), rclose("s3")] })
    await addLR("invalidate-idle", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rinval, rget("s2"), rclose("s2")] })
    await addLR("invalidate-held", { ttl: 5000, steps: [rget("s1"), rinval, rget("s2"), rclose("s1"), rctx("o1"), rclose("o1"), rclose("s2"), radj(5000)] })
    await addLR("invalidate-before-build", { ttl: 5000, steps: [rinval, rget("s1"), rclose("s1")] })
    await addLR("refresh-idle", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rrefresh, rget("s2"), rclose("s2"), radj(5000)] })
    await addLR("refresh-held", { ttl: 5000, steps: [rget("s1"), rrefresh, rget("s2"), rclose("s1"), rclose("s2"), radj(5000)] })
    await addLR("refresh-unbuilt", { ttl: 5000, steps: [rrefresh, rget("s2"), rclose("s2")] })
    await addLR("refresh-no-ttl", { steps: [rget("s1"), rclose("s1"), rrefresh, rget("s2"), rclose("s2")] })
    await addLR("preload", { ttl: 1000, preload: true, steps: [radj(999), rget("s1"), rclose("s1"), radj(1000)] })
    await addLR("preload-expires", { ttl: 1000, preload: true, steps: [radj(1000), rget("s1"), rclose("s1")] })
    await addLR("preload-no-ttl", { preload: true, steps: [rget("s1"), rclose("s1"), rget("s2"), rclose("s2")] })
    await addLR("failure-not-cached", { kind: "fail", ttl: 1000, steps: [rget("s1"), rclose("s1"), rget("s2"), rclose("s2"), rrefresh] })
    await addLR("failure-then-success", { kind: "failOnce", ttl: 1000, steps: [rget("s1"), rclose("s1"), rget("s2"), rclose("s2")] })
    await addLR("defect-not-cached", { kind: "die", ttl: 1000, steps: [rget("s1"), rclose("s1"), rget("s2"), rclose("s2")] })
    await addLR("failure-preload", { kind: "fail", ttl: 1000, preload: true, steps: [rget("s1")] })
    await addLR("context-effect-borrows", { ttl: 1000, steps: [rctx("o1"), rget("s1"), rclose("s1"), rclose("o1"), radj(1000)] })
    await addLR("owner-close-idle", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rcloseOwner, rget("s2")] })
    await addLR("owner-close-held", { ttl: 5000, steps: [rget("s1"), rcloseOwner, rget("s2"), rctx("o1"), rclose("s1")] })
    await addLR("owner-close-unbuilt", { ttl: 5000, steps: [rcloseOwner, rget("s2")] })

    const runRuntime = async (spec) => {
      const log = []
      const mk = (name, releaseFail) => Layer.effect(tagA, Effect.acquireRelease(Effect.sync(() => { log.push("build:" + name); return name }), () => Effect.sync(() => { log.push("release:" + name) }).pipe(releaseFail ? Effect.andThen(Effect.die("fin-boom")) : (x) => x)))
      const tagB = Context.Service("B")
      const layers = {
        a: mk("A"),
        a2: mk("A"),
        bad: Layer.effect(tagA, Effect.sync(() => log.push("build:bad")).pipe(Effect.andThen(Effect.fail("layer-bad")))),
        die: Layer.effect(tagA, Effect.sync(() => { log.push("build:die"); throw new Error("layer-kaput") })),
        merged: Layer.merge(mk("A"), Layer.effect(tagB, Effect.acquireRelease(Effect.succeed("B"), () => Effect.sync(() => log.push("release:B"))))),
        finfail: mk("F", true)
      }
      const memo = Layer.makeMemoMapUnsafe()
      const rts = {}
      const steps = []
      const exitOf = (ex) => Exit.isSuccess(ex) ? { ok: true, v: ex.value === undefined ? null : ex.value } : { ok: false, cause: causeOf(ex.cause) }
      for (const st of spec.steps) {
        const entry = { t: st.t }
        if (st.t === "make") {
          rts[st.rt] = ManagedRuntime.make(layers[st.layer], st.memo ? { memoMap: memo } : undefined)
          entry.log = [...log]
        } else if (st.t === "run") {
          const eff = st.effect === "fail" ? Effect.fail("app-fail") : st.effect === "die" ? Effect.die("app-die") : st.effect === "b" ? tagB : Effect.map(tagA, (x) => typeof x === "string" ? x + "!" : x)
          entry.r = exitOf(await rts[st.rt].runPromiseExit(eff))
        } else if (st.t === "runSync") {
          entry.r = exitOf(rts[st.rt].runSyncExit(st.effect === "fail" ? Effect.fail("app-fail") : tagA))
        } else if (st.t === "dispose") {
          try { await rts[st.rt].dispose(); entry.r = { ok: true } } catch (e) { entry.r = { ok: false, thrown: String(e instanceof Error ? e.message : e) } }
        }
        entry.log = [...log]
        steps.push(entry)
      }
      return { steps }
    }
    const addMR = async (id, spec) => out.push({ id: "runtime/" + id, op: "runtime", in: spec, out: await runRuntime(spec) })
    const make = (rt, layer, memo) => ({ t: "make", rt, layer, ...(memo ? { memo: true } : {}) })
    const run = (rt, effect) => ({ t: "run", rt, ...(effect ? { effect } : {}) })
    const runSync = (rt, effect) => ({ t: "runSync", rt, ...(effect ? { effect } : {}) })
    const dispose = (rt) => ({ t: "dispose", rt })
    await addMR("lazy-and-shared-build", { steps: [make("r1", "a"), run("r1"), run("r1"), dispose("r1")] })
    await addMR("run-sync", { steps: [make("r1", "a"), runSync("r1"), runSync("r1", "fail"), run("r1"), dispose("r1")] })
    await addMR("effect-errors", { steps: [make("r1", "a"), run("r1", "fail"), run("r1", "die"), run("r1"), dispose("r1")] })
    await addMR("dispose-idempotent", { steps: [make("r1", "a"), run("r1"), dispose("r1"), dispose("r1"), run("r1"), runSync("r1")] })
    await addMR("dispose-unbuilt", { steps: [make("r1", "a"), dispose("r1"), run("r1")] })
    await addMR("layer-failure", { steps: [make("r1", "bad"), run("r1"), run("r1"), dispose("r1"), run("r1")] })
    await addMR("layer-defect", { steps: [make("r1", "die"), run("r1"), run("r1"), dispose("r1")] })
    await addMR("memo-shared", { steps: [make("r1", "a", true), make("r2", "a", true), run("r1"), run("r2"), dispose("r1"), run("r2"), dispose("r2")] })
    await addMR("memo-not-shared", { steps: [make("r1", "a"), make("r2", "a2"), run("r1"), run("r2"), dispose("r1"), dispose("r2")] })
    await addMR("finalizer-order", { steps: [make("r1", "merged"), run("r1", "b"), dispose("r1")] })
    await addMR("finalizer-failure", { steps: [make("r1", "finfail"), run("r1"), dispose("r1"), dispose("r1")] })
    return out
  }
}