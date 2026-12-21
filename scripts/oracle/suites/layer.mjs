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
    const tags = {}
    const tag = (name) => (tags[name] ??= Context.Service(name))
    // The CurrentMemoMap service Effect adds to every built context is internal.
    const valuesOf = (ctx) => Array.from(ctx.mapUnsafe.entries()).filter(([k]) => k !== "effect/Layer/CurrentMemoMap").map(([k, v]) => [k, v])
    const out = []

    // ---- Layer graphs
    const runGraph = async (spec) => {
      const log = []
      const shared = {}
      const leaf = (l) => Layer.effect(tag(l.name), Effect.gen(function*() {
        const deps = []
        for (const n of l.needs ?? []) deps.push(yield* tag(n))
        if (l.fail) {
          log.push("fail:" + l.name)
          return yield* Effect.fail("err:" + l.name)
        }
        log.push("build:" + l.name)
        yield* Effect.addFinalizer(() => Effect.sync(() => log.push("release:" + l.name)))
        return l.name + "(" + deps.join(",") + ")"
      }))
      const toLayer = (n) => {
        switch (n.t) {
          case "leaf": return leaf(n)
          case "ref": return (shared[n.id] ??= toLayer(spec.shared[n.id]))
          case "merge": return Layer.merge(toLayer(n.a), toLayer(n.b))
          case "mergeAll": return Layer.mergeAll(...n.xs.map(toLayer))
          case "provide": return Layer.provide(toLayer(n.self), toLayer(n.that))
          case "provideMerge": return Layer.provideMerge(toLayer(n.self), toLayer(n.that))
          case "fresh": return Layer.fresh(toLayer(n.l))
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
    await add("mergeAll-single", { layer: { t: "mergeAll", xs: [L("A")] } })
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