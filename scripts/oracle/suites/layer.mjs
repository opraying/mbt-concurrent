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
    await add("memo-diamond-4-level", {
      shared: { a: L("A"), b: { t: "provide", self: L("B", ["A"]), that: ref("a") }, c: { t: "provide", self: L("C", ["A"]), that: ref("a") } },
      layer: { t: "provide", self: L("D", ["B", "C"]), that: { t: "merge", a: ref("b"), b: ref("c") } }
    })
    await add("memo-shared-in-provideMerge-and-provide", {
      shared: { a: L("A") },
      layer: { t: "merge", a: { t: "provideMerge", self: L("B", ["A"]), that: ref("a") }, b: { t: "provide", self: L("C", ["A"]), that: ref("a") } }
    })
    await add("fresh-inside-provide-that", {
      shared: { a: L("A") },
      layer: { t: "merge", a: { t: "provide", self: L("B", ["A"]), that: { t: "fresh", l: ref("a") } }, b: { t: "provide", self: L("C", ["A"]), that: ref("a") } }
    })
    await add("fresh-wrapping-provide-chain", {
      shared: { a: L("A"), p: { t: "provide", self: L("B", ["A"]), that: ref("a") } },
      layer: { t: "merge", a: ref("p"), b: { t: "fresh", l: ref("p") } }
    })
    await add("fresh-inside-orElse-fallback", {
      shared: { a: L("A") },
      layer: { t: "merge", a: ref("a"), b: { t: "orElse", self: L("X", [], { fail: true }), fallback: { t: "fresh", l: ref("a") } } }
    })
    await add("fresh-inside-catchAll-fallback", {
      shared: { a: L("A") },
      layer: { t: "merge", a: ref("a"), b: { t: "catchAll", self: L("X", [], { fail: true }), fallback: { t: "fresh", l: ref("a") } } }
    })
    await add("provideMerge-deep-4", {
      layer: { t: "provideMerge", self: L("D", ["A", "B", "C"]), that: { t: "provideMerge", self: L("C", ["A", "B"]), that: { t: "provideMerge", self: L("B", ["A"]), that: L("A") } } }
    })
    await add("provideMerge-overrides-earlier-service", {
      layer: { t: "provideMerge", self: L("A", ["A"]), that: L("A") }
    })
    await add("catchAll-recovers-provide-dep-fail", {
      layer: { t: "catchAll", self: { t: "provide", self: L("B", ["A"]), that: L("A", [], { fail: true }) }, fallback: L("C") }
    })
    await add("catchAll-recovers-provide-self-fail-releases-dep", {
      layer: { t: "catchAll", self: { t: "provide", self: L("B", ["A"], { fail: true }), that: L("A") }, fallback: L("C") }
    })
    await add("catchAll-recovers-merge-right-fail", {
      layer: { t: "catchAll", self: { t: "merge", a: L("A"), b: L("B", [], { fail: true }) }, fallback: L("C") }
    })
    await add("catchAll-recovers-mergeAll-mid-fail", {
      layer: { t: "catchAll", self: { t: "mergeAll", xs: [L("A"), L("B", [], { fail: true }), L("C")] }, fallback: L("D") }
    })
    await add("orElse-with-provideMerge-fallback", {
      layer: { t: "orElse", self: L("A", [], { fail: true }), fallback: { t: "provideMerge", self: L("C", ["B"]), that: L("B") } }
    })
    await add("retry-inside-merge-right", {
      layer: { t: "merge", a: L("A"), b: { t: "retry", l: L("B", [], { failTimes: 2 }), times: 3 } }
    })
    await add("retry-inside-provideMerge", {
      layer: { t: "provideMerge", self: { t: "retry", l: L("B", ["A"], { failTimes: 1 }), times: 2 }, that: L("A") }
    })
    await add("retry-exhausted-releases-dep", {
      layer: { t: "provide", self: { t: "retry", l: L("B", ["A"], { failTimes: 3 }), times: 1 }, that: L("A") }
    })
    await add("retry-then-catchAll", {
      layer: { t: "catchAll", self: { t: "retry", l: L("A", [], { failTimes: 4 }), times: 2 }, fallback: L("B") }
    })
    await add("updateService-on-diamond-dep", {
      shared: { a: L("A") },
      layer: { t: "merge", a: { t: "provide", self: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":b" }, that: ref("a") }, b: { t: "provide", self: L("C", ["A"]), that: ref("a") } }
    })
    await add("updateService-triple-chain", {
      layer: { t: "provide", self: { t: "updateService", l: { t: "updateService", l: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":1" }, name: "A", suffix: ":2" }, name: "A", suffix: ":3" }, that: L("A") }
    })
    await add("updateService-after-orElse", {
      layer: { t: "provide", self: { t: "updateService", l: { t: "orElse", self: L("B", ["A"], { fail: true }), fallback: L("C", ["A"]) }, name: "A", suffix: ":fb" }, that: L("A") }
    })
    await add("mergeAll-fail-first", { layer: { t: "mergeAll", xs: [L("A", [], { fail: true }), L("B"), L("C")] } })
    await add("mergeAll-fail-last", { layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C", [], { fail: true })] } })
    await add("mergeAll-5-layers", { layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C"), L("D"), L("E")] } })
    await add("mergeAll-shared-and-fresh-mix", {
      shared: { a: L("A") },
      layer: { t: "mergeAll", xs: [ref("a"), { t: "fresh", l: ref("a") }, ref("a")] }
    })
    await add("provide-merge-deps-both-used", {
      layer: { t: "provide", self: L("D", ["A", "B", "C"]), that: { t: "mergeAll", xs: [L("A"), L("B"), L("C")] } }
    })
    await add("provide-chain-4-levels", {
      layer: { t: "provide", self: L("D", ["C"]), that: { t: "provide", self: L("C", ["B"]), that: { t: "provide", self: L("B", ["A"]), that: L("A") } } }
    })
    await add("fail-provide-chain-4-at-3", {
      layer: { t: "provide", self: L("D", ["C"]), that: { t: "provide", self: L("C", ["B"], { fail: true }), that: { t: "provide", self: L("B", ["A"]), that: L("A") } } }
    })
    await add("orElse-with-shared-failing-dep", {
      shared: { a: L("A", [], { fail: true }) },
      layer: { t: "orElse", self: { t: "provide", self: L("B", ["A"]), that: ref("a") }, fallback: L("C") }
    })
    await add("catchAll-inside-provide-that", {
      layer: { t: "provide", self: L("C", ["A"]), that: { t: "catchAll", self: L("A", [], { fail: true }), fallback: L("A") } }
    })
    await add("retry-shared-ref-succeeds", {
      shared: { a: L("A", [], { failTimes: 1 }) },
      layer: { t: "retry", l: ref("a"), times: 2 }
    })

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
    addCtx("mergeAll-empty-list", { base: [["A", 1]], ops: [{ t: "mergeAll", with: [] }], get: ["A"] })
    addCtx("mergeAll-all-empty-ctxs", { base: [], ops: [{ t: "mergeAll", with: [[], [], []] }], get: ["A"] })
    addCtx("mergeLeft-chained", { base: [["A", 1]], ops: [{ t: "mergeLeft", with: [["A", 2], ["B", 20]] }, { t: "mergeLeft", with: [["B", 30], ["C", 300]] }], get: ["A", "B", "C"] })
    addCtx("merge-then-mergeLeft", { base: [["A", 1]], ops: [{ t: "merge", with: [["A", 2], ["B", 3]] }, { t: "mergeLeft", with: [["A", 9], ["C", 4]] }], get: ["A", "B", "C"] })
    addCtx("pick-duplicates", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "pick", keys: ["A", "A", "C", "A"] }], get: ["A", "B", "C"] })
    addCtx("omit-duplicates", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "omit", keys: ["B", "B", "Z"] }], get: ["A", "B", "C"] })
    addCtx("add-multiple-overwrites", { base: [], ops: [{ t: "add", k: "A", v: 1 }, { t: "add", k: "A", v: 2 }, { t: "add", k: "A", v: 3 }], get: ["A"] })
    addCtx("merge-omit-pick", { base: [["A", 1]], ops: [{ t: "merge", with: [["B", 2], ["C", 3], ["D", 4]] }, { t: "omit", keys: ["B"] }, { t: "pick", keys: ["C", "D"] }], get: ["A", "B", "C", "D"] })
    addCtx("omit-empty-keys", { base: [["A", 1], ["B", 2]], ops: [{ t: "omit", keys: [] }], get: ["A", "B"] })
    addCtx("pick-from-empty", { base: [], ops: [{ t: "pick", keys: ["A", "B"] }], get: ["A", "B"] })
    addCtx("omit-from-empty", { base: [], ops: [{ t: "omit", keys: ["A"] }], get: ["A"] })
    addCtx("mergeLeft-empty-base", { base: [], ops: [{ t: "mergeLeft", with: [["A", 10], ["B", 20]] }], get: ["A", "B"] })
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
    await addLM("per-key-ttl-interleaved-expiry", { ttlFn: { fast: 100, mid: 300, "*": 1000 }, steps: [get("s1", "fast"), get("s2", "mid"), get("s3", "slow"), close("s1"), close("s2"), close("s3"), adjust(100), adjust(200), adjust(700)] })
    await addLM("invalidate-twice-idempotent", { ttl: 5000, steps: [get("s1", "a"), close("s1"), invalidate("a"), invalidate("a"), get("s2", "a"), close("s2")] })
    await addLM("invalidate-then-adjust", { ttl: 1000, steps: [get("s1", "a"), close("s1"), invalidate("a"), adjust(1000), get("s2", "a"), close("s2")] })
    await addLM("from-record-getOption-missing", { record: ["x"], ttl: 1000, steps: [getOption("o1", "missing"), get("s1", "x"), getOption("o2", "x"), close("s1"), close("o2")] })
    await addLM("from-record-invalidate", { record: ["x", "y"], ttl: 5000, steps: [get("s1", "x"), close("s1"), invalidate("x"), get("s2", "x"), close("s2")] })
    await addLM("dep-with-ttl-and-invalidate", { dep: true, ttl: 1000, steps: [get("s1", "k1"), get("s2", "k2"), close("s1"), invalidate("k1"), adjust(1000), close("s2"), adjust(1000)] })
    await addLM("reborrow-resets-idle-ttl", { ttl: 1000, steps: [get("s1", "a"), close("s1"), adjust(600), get("s2", "a"), close("s2"), adjust(600), get("s3", "a"), close("s3"), adjust(1000)] })
    await addLM("close-reverse-order", { ttl: 1000, steps: [get("s1", "a"), get("s2", "a"), get("s3", "a"), close("s3"), close("s2"), close("s1"), adjust(999), adjust(1)] })
    await addLM("fail-then-invalidate-then-getOption", { ttl: 5000, steps: [get("s1", "fail1"), close("s1"), invalidate("fail1"), getOption("o1", "fail1"), close("o1")] })
    await addLM("die-invalidate-retry", { ttl: 5000, steps: [get("s1", "die1"), close("s1"), invalidate("die1"), get("s2", "die1"), close("s2")] })
    await addLM("multi-keys-independent-invalidation", { ttl: 5000, steps: [get("s1", "a"), get("s2", "b"), close("s1"), close("s2"), invalidate("a"), get("s3", "a"), get("s4", "b"), close("s3"), close("s4")] })
    await addLM("zero-ttl-multiple-borrows", { ttl: 0, steps: [get("s1", "a"), get("s2", "a"), close("s1"), get("s3", "a"), close("s2"), close("s3")] })
    await addLM("getOption-before-any-get", { ttl: 1000, steps: [getOption("o1", "a"), getOption("o2", "b"), close("o1"), close("o2")] })
    await addLM("invalidate-held-then-reborrow", { ttl: 5000, steps: [get("s1", "a"), invalidate("a"), get("s2", "a"), get("s3", "a"), close("s1"), close("s2"), close("s3")] })
    await addLM("ttl-exact-minus-1", { ttl: 1000, steps: [get("s1", "a"), close("s1"), adjust(999), get("s2", "a"), close("s2"), adjust(1000)] })
    await addLM("no-ttl-multiple-keys", { steps: [get("s1", "a"), get("s2", "b"), close("s1"), get("s3", "a"), close("s2"), close("s3")] })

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
    await addLR("failOnce-refresh-recovers", { kind: "failOnce", ttl: 1000, steps: [rget("s1"), rclose("s1"), rrefresh, rget("s2"), rclose("s2")] })
    await addLR("failOnce-preload-fails", { kind: "failOnce", ttl: 1000, preload: true, steps: [rget("s1")] })
    await addLR("invalidate-twice-idle", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rinval, rinval, rget("s2"), rclose("s2")] })
    await addLR("refresh-twice-idle", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rrefresh, rrefresh, rget("s2"), rclose("s2")] })
    await addLR("refresh-then-invalidate", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rrefresh, rinval, rget("s2"), rclose("s2")] })
    await addLR("invalidate-then-refresh", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rinval, rrefresh, rget("s2"), rclose("s2")] })
    await addLR("preload-invalidate-before-get", { ttl: 5000, preload: true, steps: [rinval, rget("s1"), rclose("s1")] })
    await addLR("preload-refresh-before-get", { ttl: 5000, preload: true, steps: [rrefresh, rget("s1"), rclose("s1")] })
    await addLR("die-refresh-still-dies", { kind: "die", ttl: 1000, steps: [rget("s1"), rclose("s1"), rrefresh] })
    await addLR("context-multiple-borrows-ttl", { ttl: 1000, steps: [rctx("c1"), rctx("c2"), rclose("c1"), radj(5000), rclose("c2"), radj(999), rctx("c3"), rclose("c3"), radj(1000)] })
    await addLR("owner-close-after-preload", { ttl: 5000, preload: true, steps: [rcloseOwner, rget("s1")] })
    await addLR("owner-close-then-invalidate-refresh", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rcloseOwner, rinval, rrefresh] })
    await addLR("zero-ttl-refresh", { ttl: 0, steps: [rget("s1"), rclose("s1"), rrefresh, rget("s2"), rclose("s2")] })
    await addLR("zero-ttl-invalidate-held", { ttl: 0, steps: [rget("s1"), rinval, rget("s2"), rclose("s1"), rclose("s2")] })
    await addLR("no-ttl-context-borrow", { steps: [rctx("c1"), rget("s1"), rclose("c1"), rclose("s1"), rctx("c2"), rclose("c2")] })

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
    await addMR("memo-shared-three-runtimes", { steps: [make("r1", "a", true), make("r2", "a", true), make("r3", "a", true), run("r1"), run("r2"), run("r3"), dispose("r1"), run("r2"), dispose("r2"), run("r3"), dispose("r3")] })
    await addMR("memo-shared-dispose-first-before-second-runs", { steps: [make("r1", "a", true), make("r2", "a", true), run("r1"), dispose("r1"), run("r2"), dispose("r2")] })
    await addMR("runSync-after-run", { steps: [make("r1", "a"), run("r1"), runSync("r1"), runSync("r1", "fail"), dispose("r1")] })
    await addMR("runSync-on-failed-layer", { steps: [make("r1", "bad"), runSync("r1"), run("r1"), dispose("r1")] })
    await addMR("runSync-on-defect-layer", { steps: [make("r1", "die"), runSync("r1"), run("r1"), dispose("r1")] })
    await addMR("dispose-before-runSync", { steps: [make("r1", "a"), dispose("r1"), runSync("r1")] })
    await addMR("merged-run-both-services", { steps: [make("r1", "merged"), run("r1"), run("r1", "b"), runSync("r1"), dispose("r1")] })
    await addMR("effect-fail-then-die-then-ok", { steps: [make("r1", "a"), run("r1", "fail"), run("r1", "die"), run("r1"), runSync("r1"), dispose("r1")] })
    await addMR("dispose-unbuilt-failed-layer", { steps: [make("r1", "bad"), dispose("r1"), run("r1")] })
    await addMR("dispose-unbuilt-finfail", { steps: [make("r1", "finfail"), dispose("r1"), run("r1")] })
    await addMR("two-independent-runtimes-interleaved", { steps: [make("r1", "a"), make("r2", "a2"), run("r1"), dispose("r1"), run("r2"), dispose("r2")] })
    await addMR("merged-run-after-dispose", { steps: [make("r1", "merged"), run("r1", "b"), dispose("r1"), run("r1", "b"), run("r1")] })

    // ---- Wave 26: deeper Layer graph parity cases (+35)
    await add("w26/retry-exhausted-then-catchAll", {
      layer: { t: "catchAll", self: { t: "retry", l: L("A", [], { failTimes: 5 }), times: 2 }, fallback: L("B") }
    })
    await add("w26/retry-exhausted-then-orElse", {
      layer: { t: "orElse", self: { t: "retry", l: L("A", [], { failTimes: 3 }), times: 1 }, fallback: L("B") }
    })
    await add("w26/retry-zero-times-fails", {
      layer: { t: "retry", l: L("A", [], { failTimes: 1 }), times: 0 }
    })
    await add("w26/retry-exact-times-succeeds", {
      layer: { t: "retry", l: L("A", [], { failTimes: 3 }), times: 3 }
    })
    await add("w26/retry-inside-provide-self", {
      layer: { t: "provide", self: { t: "retry", l: L("B", ["A"], { failTimes: 2 }), times: 2 }, that: L("A") }
    })
    await add("w26/retry-inside-provide-that", {
      layer: { t: "provide", self: L("B", ["A"]), that: { t: "retry", l: L("A", [], { failTimes: 2 }), times: 2 } }
    })
    await add("w26/retry-inside-provideMerge-self", {
      layer: { t: "provideMerge", self: { t: "retry", l: L("B", ["A"], { failTimes: 1 }), times: 2 }, that: L("A") }
    })
    await add("w26/retry-of-merge-releases-left-each-attempt", {
      layer: { t: "retry", l: { t: "merge", a: L("A"), b: L("B", [], { failTimes: 2 }) }, times: 2 }
    })
    await add("w26/retry-of-fresh-shared", {
      shared: { a: L("A", [], { failTimes: 1 }) },
      layer: { t: "merge", a: { t: "retry", l: { t: "fresh", l: ref("a") }, times: 2 }, b: { t: "retry", l: ref("a"), times: 2 } }
    })
    await add("w26/updateService-chained-3", {
      layer: { t: "provide", self: { t: "updateService", l: { t: "updateService", l: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":1" }, name: "A", suffix: ":2" }, name: "A", suffix: ":3" }, that: L("A") }
    })
    await add("w26/updateService-on-merged-consumers", {
      layer: { t: "provide", self: { t: "updateService", l: { t: "merge", a: L("B", ["A"]), b: L("C", ["A"]) }, name: "A", suffix: "!" }, that: L("A") }
    })
    await add("w26/updateService-on-provideMerge-input", {
      layer: { t: "provideMerge", self: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: "#a" }, that: L("A") }
    })
    await add("w26/updateService-two-distinct-inputs", {
      layer: { t: "provide", self: { t: "updateService", l: { t: "updateService", l: L("C", ["A", "B"]), name: "A", suffix: "+a" }, name: "B", suffix: "+b" }, that: { t: "merge", a: L("A"), b: L("B") } }
    })
    await add("w26/updateService-with-catchAll-consumer", {
      layer: { t: "provide", self: { t: "updateService", l: { t: "catchAll", self: L("B", ["A"], { fail: true }), fallback: L("C", ["A"]) }, name: "A", suffix: ":rec" }, that: L("A") }
    })
    await add("w26/updateService-with-orElse-primary-ok", {
      layer: { t: "provide", self: { t: "updateService", l: { t: "orElse", self: L("B", ["A"]), fallback: L("C", ["A"]) }, name: "A", suffix: ":ok" }, that: L("A") }
    })
    await add("w26/updateService-shared-dep-memo", {
      shared: { a: L("A") },
      layer: { t: "merge", a: { t: "provide", self: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":1" }, that: ref("a") }, b: { t: "provide", self: { t: "updateService", l: L("C", ["A"]), name: "A", suffix: ":2" }, that: ref("a") } }
    })
    await add("w26/updateService-fresh-vs-shared-dep", {
      shared: { a: L("A") },
      layer: { t: "merge", a: { t: "provide", self: { t: "updateService", l: L("B", ["A"]), name: "A", suffix: ":1" }, that: ref("a") }, b: { t: "provide", self: { t: "updateService", l: L("C", ["A"]), name: "A", suffix: ":2" }, that: { t: "fresh", l: ref("a") } } }
    })
    await add("w26/catchAll-fallback-fails-caught-by-orElse", {
      layer: { t: "orElse", self: { t: "catchAll", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) }, fallback: L("C") }
    })
    await add("w26/orElse-nested-3-levels", {
      layer: { t: "orElse", self: { t: "orElse", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) }, fallback: L("C") }
    })
    await add("w26/catchAll-nested-both-fail", {
      layer: { t: "catchAll", self: { t: "catchAll", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) }, fallback: L("C", [], { fail: true }) }
    })
    await add("w26/orElse-inside-merge-left-fallback-fails", {
      layer: { t: "merge", a: { t: "orElse", self: L("A", [], { fail: true }), fallback: L("B", [], { fail: true }) }, b: L("C") }
    })
    await add("w26/orElse-inside-merge-right-fallback-fails", {
      layer: { t: "merge", a: L("A"), b: { t: "orElse", self: L("B", [], { fail: true }), fallback: L("C", [], { fail: true }) } }
    })
    await add("w26/provide-orElse-on-self-succeeds", {
      layer: { t: "provide", self: { t: "orElse", self: L("B", ["A"], { fail: true }), fallback: L("C", ["A"]) }, that: L("A") }
    })
    await add("w26/provideMerge-catchAll-on-self", {
      layer: { t: "provideMerge", self: { t: "catchAll", self: L("B", ["A"], { fail: true }), fallback: L("C", ["A"]) }, that: L("A") }
    })
    await add("w26/provideMerge-catchAll-on-that", {
      layer: { t: "provideMerge", self: L("B", ["A"]), that: { t: "catchAll", self: L("A", [], { fail: true }), fallback: L("A") } }
    })
    await add("w26/mergeAll-5-layers-fail-4th", {
      layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C"), L("D", [], { fail: true }), L("E")] }
    })
    await add("w26/mergeAll-5-layers-fail-1st", {
      layer: { t: "mergeAll", xs: [L("A", [], { fail: true }), L("B"), L("C"), L("D"), L("E")] }
    })
    await add("w26/mergeAll-5-layers-all-ok", {
      layer: { t: "mergeAll", xs: [L("A"), L("B"), L("C"), L("D"), L("E")] }
    })
    await add("w26/mergeAll-shared-ref-3-times", {
      shared: { a: L("A") },
      layer: { t: "mergeAll", xs: [ref("a"), ref("a"), ref("a")] }
    })
    await add("w26/mergeAll-mixed-shared-and-fresh", {
      shared: { a: L("A") },
      layer: { t: "mergeAll", xs: [ref("a"), { t: "fresh", l: ref("a") }, ref("a")] }
    })
    await add("w26/deep-chain-5-provide", {
      layer: {
        t: "provide",
        self: L("E", ["D"]),
        that: {
          t: "provide",
          self: L("D", ["C"]),
          that: {
            t: "provide",
            self: L("C", ["B"]),
            that: { t: "provide", self: L("B", ["A"]), that: L("A") }
          }
        }
      }
    })
    await add("w26/deep-chain-5-provideMerge", {
      layer: {
        t: "provideMerge",
        self: L("E", ["D"]),
        that: {
          t: "provideMerge",
          self: L("D", ["C"]),
          that: {
            t: "provideMerge",
            self: L("C", ["B"]),
            that: { t: "provideMerge", self: L("B", ["A"]), that: L("A") }
          }
        }
      }
    })
    await add("w26/diamond-with-fresh-branch", {
      shared: { a: L("A") },
      layer: {
        t: "provide",
        self: L("D", ["B", "C"]),
        that: {
          t: "merge",
          a: { t: "provide", self: L("B", ["A"]), that: ref("a") },
          b: { t: "provide", self: L("C", ["A"]), that: { t: "fresh", l: ref("a") } }
        }
      }
    })
    await add("w26/diamond-fail-in-top-releases-shared-once", {
      shared: { a: L("A") },
      layer: {
        t: "provide",
        self: L("D", ["B", "C"], { fail: true }),
        that: {
          t: "merge",
          a: { t: "provide", self: L("B", ["A"]), that: ref("a") },
          b: { t: "provide", self: L("C", ["A"]), that: ref("a") }
        }
      }
    })
    await add("w26/shared-fail-memoized-across-merge", {
      shared: { a: L("A", [], { fail: true }) },
      layer: { t: "merge", a: { t: "orElse", self: ref("a"), fallback: L("B") }, b: { t: "orElse", self: ref("a"), fallback: L("C") } }
    })

    // ---- Wave 26: deeper Context parity cases (+18)
    addCtx("w26/add-multiple-overwrite-order", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "add", k: "B", v: 20 }, { t: "add", k: "D", v: 4 }, { t: "add", k: "A", v: 10 }], get: ["A", "B", "C", "D"] })
    addCtx("w26/merge-right-wins-preserves-order", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "merge", with: [["B", 20], ["D", 4], ["A", 10]] }], get: ["A", "B", "C", "D"] })
    addCtx("w26/mergeLeft-self-wins", { base: [["A", 1], ["B", 2]], ops: [{ t: "mergeLeft", with: [["A", 99], ["C", 3], ["B", 88]] }], get: ["A", "B", "C"] })
    addCtx("w26/mergeLeft-into-empty", { base: [], ops: [{ t: "mergeLeft", with: [["X", 1], ["Y", 2]] }], get: ["X", "Y"] })
    addCtx("w26/mergeLeft-with-empty", { base: [["X", 1]], ops: [{ t: "mergeLeft", with: [] }], get: ["X"] })
    addCtx("w26/mergeAll-empty-list", { base: [["A", 1]], ops: [{ t: "mergeAll", with: [] }], get: ["A"] })
    addCtx("w26/mergeAll-5-maps-overwrite-chain", { base: [["A", 1]], ops: [{ t: "mergeAll", with: [[["A", 2], ["B", 1]], [["B", 2], ["C", 1]], [["C", 2], ["D", 1]], [["D", 2], ["A", 99]]] }], get: ["A", "B", "C", "D"] })
    addCtx("w26/pick-duplicate-keys", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "pick", keys: ["C", "A", "C", "A"] }], get: ["A", "B", "C"] })
    addCtx("w26/pick-on-empty", { base: [], ops: [{ t: "pick", keys: ["A", "B"] }], get: ["A", "B"] })
    addCtx("w26/omit-on-empty", { base: [], ops: [{ t: "omit", keys: ["A", "B"] }], get: ["A", "B"] })
    addCtx("w26/omit-duplicate-keys", { base: [["A", 1], ["B", 2], ["C", 3]], ops: [{ t: "omit", keys: ["B", "B", "Z"] }], get: ["A", "B", "C"] })
    addCtx("w26/omit-empty-keys", { base: [["A", 1], ["B", 2]], ops: [{ t: "omit", keys: [] }], get: ["A", "B"] })
    addCtx("w26/pick-omit-roundtrip", { base: [["A", 1], ["B", 2], ["C", 3], ["D", 4]], ops: [{ t: "pick", keys: ["A", "B", "C"] }, { t: "omit", keys: ["B"] }, { t: "add", k: "E", v: 5 }], get: ["A", "B", "C", "D", "E"] })
    addCtx("w26/omit-then-mergeLeft", { base: [["A", 1], ["B", 2]], ops: [{ t: "omit", keys: ["A"] }, { t: "mergeLeft", with: [["A", 10], ["B", 20]] }], get: ["A", "B"] })
    addCtx("w26/merge-then-omit-then-merge", { base: [["A", 1]], ops: [{ t: "merge", with: [["B", 2], ["C", 3]] }, { t: "omit", keys: ["B"] }, { t: "merge", with: [["B", 22]] }], get: ["A", "B", "C"] })
    addCtx("w26/pick-single-from-many", { base: [["A", 1], ["B", 2], ["C", 3], ["D", 4], ["E", 5]], ops: [{ t: "pick", keys: ["D"] }], get: ["A", "D", "E"] })
    addCtx("w26/add-same-key-4-times", { base: [], ops: [{ t: "add", k: "K", v: 1 }, { t: "add", k: "K", v: 2 }, { t: "add", k: "K", v: 3 }, { t: "add", k: "K", v: 4 }], get: ["K"] })
    addCtx("w26/mergeAll-with-empty-gaps", { base: [], ops: [{ t: "mergeAll", with: [[], [["A", 1]], [], [["B", 2], ["A", 3]], []] }], get: ["A", "B"] })

    // ---- Wave 26: deeper LayerMap parity cases (+20)
    await addLM("w26/ttlFn-zero-and-positive", { ttlFn: { z: 0, "*": 1000 }, steps: [get("s1", "z"), get("s2", "p"), close("s1"), close("s2"), get("s3", "z"), get("s4", "p"), close("s3"), close("s4"), adjust(1000)] })
    await addLM("w26/ttlFn-reborrow-short-vs-long", { ttlFn: { s: 200, "*": 1000 }, steps: [get("s1", "s"), get("s2", "l"), close("s1"), close("s2"), adjust(150), get("s3", "s"), close("s3"), adjust(150), get("s4", "s"), close("s4"), adjust(700)] })
    await addLM("w26/getOption-while-held-after-invalidate", { ttl: 5000, steps: [get("s1", "a"), invalidate("a"), getOption("o1", "a"), get("s2", "a"), getOption("o2", "a"), close("s1"), close("o1"), close("o2"), close("s2")] })
    await addLM("w26/getOption-extends-idle-ttl", { ttl: 1000, steps: [get("s1", "a"), close("s1"), adjust(600), getOption("o1", "a"), close("o1"), adjust(600), getOption("o2", "a"), close("o2"), adjust(1000)] })
    await addLM("w26/getOption-zero-ttl-while-held", { ttl: 0, steps: [get("s1", "a"), getOption("o1", "a"), close("s1"), getOption("o2", "a"), close("o1"), close("o2")] })
    await addLM("w26/fail-zero-ttl-not-retained", { ttl: 0, steps: [get("s1", "fail1"), close("s1"), get("s2", "fail1"), close("s2")] })
    await addLM("w26/die-no-ttl-retries-each-time", { steps: [get("s1", "die1"), close("s1"), get("s2", "die1"), close("s2")] })
    await addLM("w26/die-with-ttl-expires", { ttl: 500, steps: [get("s1", "die1"), close("s1"), adjust(499), get("s2", "die1"), close("s2"), adjust(500), get("s3", "die1"), close("s3")] })
    await addLM("w26/fail-getOption-after-expiry", { ttl: 500, steps: [get("s1", "fail1"), close("s1"), adjust(500), getOption("o1", "fail1"), close("o1")] })
    await addLM("w26/from-record-3-keys-interleaved", { record: ["a", "b", "c"], ttl: 1000, steps: [get("s1", "a"), get("s2", "b"), get("s3", "c"), close("s1"), adjust(500), close("s2"), adjust(500), close("s3"), adjust(1000)] })
    await addLM("w26/from-record-zero-ttl", { record: ["x", "y"], ttl: 0, steps: [get("s1", "x"), close("s1"), get("s2", "x"), close("s2")] })
    await addLM("w26/from-record-invalidate-held", { record: ["x", "y"], ttl: 5000, steps: [get("s1", "x"), invalidate("x"), get("s2", "x"), close("s1"), close("s2")] })
    await addLM("w26/dep-shared-across-3-keys-no-ttl", { dep: true, steps: [get("s1", "k1"), get("s2", "k2"), get("s3", "k3"), close("s1"), close("s2"), close("s3")] })
    await addLM("w26/dep-with-fail-and-ok", { dep: true, ttl: 1000, steps: [get("s1", "fail1"), get("s2", "k1"), close("s1"), close("s2"), adjust(1000)] })
    await addLM("w26/dep-invalidate-and-rebuild", { dep: true, ttl: 5000, steps: [get("s1", "k1"), close("s1"), invalidate("k1"), get("s2", "k1"), close("s2")] })
    await addLM("w26/multiple-invalidations-while-held", { ttl: 5000, steps: [get("s1", "a"), invalidate("a"), get("s2", "a"), invalidate("a"), get("s3", "a"), close("s1"), close("s2"), close("s3")] })
    await addLM("w26/stepped-adjust-across-expiry", { ttl: 1000, steps: [get("s1", "a"), close("s1"), adjust(300), adjust(300), adjust(399), get("s2", "a"), close("s2"), adjust(1000)] })
    await addLM("w26/three-borrows-staggered-close", { ttl: 1000, steps: [get("s1", "a"), adjust(500), get("s2", "a"), close("s1"), adjust(700), get("s3", "a"), close("s2"), adjust(700), close("s3"), adjust(1000)] })
    await addLM("w26/invalidate-missing-then-getOption", { ttl: 1000, steps: [invalidate("a"), getOption("o1", "a"), close("o1"), get("s1", "a"), close("s1")] })
    await addLM("w26/no-ttl-invalidate-held", { steps: [get("s1", "a"), invalidate("a"), get("s2", "a"), close("s1"), close("s2")] })

    // ---- Wave 26: deeper LayerRef parity cases (+15)
    await addLR("w26/zero-ttl-basic", { ttl: 0, steps: [rget("s1"), rclose("s1"), rget("s2"), rclose("s2")] })
    await addLR("w26/zero-ttl-shared-while-held", { ttl: 0, steps: [rget("s1"), rget("s2"), rclose("s1"), rget("s3"), rclose("s2"), rclose("s3")] })
    await addLR("w26/zero-ttl-refresh-and-invalidate", { ttl: 0, steps: [rget("s1"), rrefresh, rget("s2"), rinval, rclose("s1"), rclose("s2")] })
    await addLR("w26/preload-with-context-borrow", { ttl: 1000, preload: true, steps: [rctx("c1"), radj(2000), rget("s1"), rclose("c1"), rclose("s1"), radj(1000)] })
    await addLR("w26/preload-owner-close-before-get", { ttl: 5000, preload: true, steps: [rcloseOwner, rget("s1")] })
    await addLR("w26/invalidate-while-two-held", { ttl: 5000, steps: [rget("s1"), rget("s2"), rinval, rget("s3"), rclose("s1"), rclose("s2"), rclose("s3")] })
    await addLR("w26/refresh-while-two-held", { ttl: 5000, steps: [rget("s1"), rget("s2"), rrefresh, rget("s3"), rclose("s1"), rclose("s2"), rclose("s3")] })
    await addLR("w26/refresh-twice-while-held", { ttl: 5000, steps: [rget("s1"), rrefresh, rget("s2"), rrefresh, rget("s3"), rclose("s1"), rclose("s2"), rclose("s3")] })
    await addLR("w26/failOnce-with-context-borrow", { kind: "failOnce", ttl: 1000, steps: [rctx("c1"), rclose("c1"), rctx("c2"), rget("s1"), rclose("c2"), rclose("s1")] })
    await addLR("w26/failOnce-invalidate-then-get", { kind: "failOnce", ttl: 1000, steps: [rget("s1"), rclose("s1"), rinval, rget("s2"), rclose("s2")] })
    await addLR("w26/owner-close-after-expiry", { ttl: 500, steps: [rget("s1"), rclose("s1"), radj(500), rcloseOwner, rget("s2")] })
    await addLR("w26/owner-close-twice-idempotent", { ttl: 5000, steps: [rget("s1"), rclose("s1"), rcloseOwner, rcloseOwner, rget("s2")] })
    await addLR("w26/no-ttl-invalidate-held", { steps: [rget("s1"), rinval, rget("s2"), rclose("s1"), rclose("s2")] })
    await addLR("w26/no-ttl-context-borrow", { steps: [rctx("c1"), rget("s1"), rclose("c1"), rclose("s1"), rctx("c2"), rclose("c2")] })
    await addLR("w26/stepped-ttl-reborrow-then-refresh", { ttl: 1000, steps: [rget("s1"), rclose("s1"), radj(800), rrefresh, radj(800), rget("s2"), rclose("s2"), radj(1000)] })

    // ---- Wave 26: deeper ManagedRuntime parity cases (+15)
    await addMR("w26/memo-shared-merged-and-a", { steps: [make("r1", "merged", true), make("r2", "a", true), run("r1", "b"), run("r2"), dispose("r1"), run("r2"), dispose("r2")] })
    await addMR("w26/memo-shared-bad-layer", { steps: [make("r1", "bad", true), make("r2", "bad", true), run("r1"), run("r2"), dispose("r1"), dispose("r2")] })
    await addMR("w26/memo-shared-die-layer", { steps: [make("r1", "die", true), make("r2", "die", true), run("r1"), run("r2"), dispose("r1"), dispose("r2")] })
    await addMR("w26/memo-shared-finfail", { steps: [make("r1", "finfail", true), make("r2", "finfail", true), run("r1"), run("r2"), dispose("r1"), dispose("r2")] })
    await addMR("w26/memo-mixed-shared-and-unshared", { steps: [make("r1", "a", true), make("r2", "a", true), make("r3", "a"), run("r1"), run("r2"), run("r3"), dispose("r1"), dispose("r3"), run("r2"), dispose("r2")] })
    await addMR("w26/runSync-builds-merged", { steps: [make("r1", "merged"), runSync("r1"), run("r1", "b"), dispose("r1")] })
    await addMR("w26/runSync-builds-finfail", { steps: [make("r1", "finfail"), runSync("r1"), dispose("r1")] })
    await addMR("w26/dispose-twice-on-bad", { steps: [make("r1", "bad"), run("r1"), dispose("r1"), dispose("r1")] })
    await addMR("w26/dispose-twice-on-die", { steps: [make("r1", "die"), run("r1"), dispose("r1"), dispose("r1")] })
    await addMR("w26/dispose-unbuilt-merged", { steps: [make("r1", "merged"), dispose("r1"), run("r1", "b"), runSync("r1")] })
    await addMR("w26/dispose-unbuilt-die", { steps: [make("r1", "die"), dispose("r1"), run("r1")] })
    await addMR("w26/memo-shared-dispose-all-unbuilt", { steps: [make("r1", "a", true), make("r2", "a", true), dispose("r1"), dispose("r2"), run("r1"), run("r2")] })
    await addMR("w26/run-fail-then-runSync-ok", { steps: [make("r1", "a"), run("r1", "fail"), runSync("r1"), dispose("r1")] })
    await addMR("w26/run-die-then-runSync-fail", { steps: [make("r1", "a"), run("r1", "die"), runSync("r1", "fail"), run("r1"), dispose("r1")] })
    await addMR("w26/three-unshared-runtimes-reverse-dispose", { steps: [make("r1", "a"), make("r2", "a2"), make("r3", "merged"), run("r1"), run("r2"), run("r3", "b"), dispose("r3"), dispose("r2"), dispose("r1")] })

    return out
  }
}