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
    return out
  }
}