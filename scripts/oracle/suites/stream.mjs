// Stream: outputs of operator pipelines on small integer inputs. A pipeline is
// a source plus a list of operators, interpreted identically on both sides;
// elements are JSON values (numbers, arrays for grouping/zipping, null for an
// absent neighbour). The result is the emitted elements plus the terminal
// error (string) if the stream failed. Sources are chunked explicitly so the
// comparison covers several chunkings; merge outputs are compared sorted
// (their interleaving is scheduling dependent).
import { attempt } from "../lib.mjs"

export const suite = {
  name: "stream",
  pkg: "Stream",
  async cases({ load, rng }) {
    const S = await load("Stream")
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Option = await load("Option")
    const Schedule = await load("Schedule")
    const Result = await load("Result")
    const Sink = await load("Sink")
    // Sinks map their result to JSON (Option as value or null).
    const sinkOf = (k) => {
      const opt = (s) => Sink.map(s, Option.getOrNull)
      switch (k.t) {
        case "take": return Sink.take(k.n)
        case "head": return opt(Sink.head())
        case "last": return opt(Sink.last())
        case "count": return Sink.count
        case "sum": return Sink.sum
        case "collect": return Sink.collect()
        case "fold": return Sink.fold(() => k.init, (s) => s < k.lim, (s, x) => Effect.succeed(s + x))
        case "foldUntil": return Sink.foldUntil(() => k.init, k.max, (s, x) => Effect.succeed(s + x))
        case "reduceWhile": return Sink.reduceWhile(() => k.init, (s) => s < k.lim, (s, x) => s + x)
        case "takeWhile": return Sink.takeWhile((x) => x < k.k)
        case "takeWhileFilter": return Sink.takeWhileFilter((x) => x < k.k ? Result.succeed(x * 10) : Result.fail(x))
        case "takeUntil": return Sink.takeUntil((x) => x >= k.k)
        case "every": return Sink.every((x) => x < k.k)
        case "some": return Sink.some((x) => x >= k.k)
        case "find": return opt(Sink.find((x) => x >= k.k))
        case "drain": return Sink.map(Sink.drain, () => null)
        default: throw new Error("unknown sink " + k.t)
      }
    }
    const src = (s) => {
      switch (s.t) {
        case "array": return S.fromIterable(s.xs).pipe(S.rechunk(s.chunk))
        case "range": return S.range(s.lo, s.hi)
        case "iterate": return S.iterate(s.start, (x) => x * s.mul + s.add)
        case "unfold": return S.unfold(0, (n) => Effect.succeed(n < s.n ? [n * n, n + 1] : undefined))
        case "paginate": return S.paginate(0, (n) => Effect.succeed([[n, n + 100], n + 1 < s.n ? Option.some(n + 1) : Option.none()]))
        case "fail": return S.fail(s.e)
        case "failAfter": return S.concat(S.fromIterable(s.xs).pipe(S.rechunk(s.chunk)), S.fail(s.e))
        case "iterFailAfter": return S.concat(S.fromIterable(s.xs), S.fail(s.e))
        case "empty": return S.empty
        case "succeed": return S.succeed(s.v)
        default: throw new Error("unknown source " + s.t)
      }
    }
    const op = (stream, o) => {
      switch (o.t) {
        case "map": return S.map(stream, (x) => x * o.mul + o.add)
        case "filter": return S.filter(stream, (x) => ((x % o.mod) + o.mod) % o.mod === o.rem)
        case "take": return S.take(stream, o.n)
        case "drop": return S.drop(stream, o.n)
        case "takeRight": return S.takeRight(stream, o.n)
        case "dropRight": return S.dropRight(stream, o.n)
        case "takeWhile": return S.takeWhile(stream, (x) => x < o.k)
        case "dropWhile": return S.dropWhile(stream, (x) => x < o.k)
        case "takeUntil": return S.takeUntil(stream, (x) => x >= o.k)
        case "dropUntil": return S.dropUntil(stream, (x) => x >= o.k)
        case "scan": return S.scan(stream, () => o.init, (s, x) => s + x)
        case "mapAccum": return S.mapAccum(stream, () => o.init, (s, x) => [s + x, [[s, x]]])
        case "grouped": return S.grouped(stream, o.n)
        case "sliding": return o.step === 1 ? S.sliding(stream, o.n) : S.slidingSize(stream, o.n, o.step)
        case "zipWithIndex": return S.zipWithIndex(stream)
        case "zipWithNext": return S.map(S.zipWithNext(stream), ([a, b]) => [a, Option.getOrNull(b)])
        case "zipWithPrevious": return S.map(S.zipWithPrevious(stream), ([a, b]) => [Option.getOrNull(a), b])
        case "zipWithPreviousAndNext": return S.map(S.zipWithPreviousAndNext(stream), ([a, b, c]) => [Option.getOrNull(a), b, Option.getOrNull(c)])
        case "intersperse": return S.intersperse(stream, o.sep)
        case "intersperseAffixes": return S.intersperseAffixes(stream, { start: o.start, middle: o.middle, end: o.end })
        case "concat": return S.concat(stream, src(o.other))
        case "prepend": return S.prepend(stream, [o.v])
        case "flatMap": return S.flatMap(stream, (x) => S.fromIterable(Array.from({ length: o.k }, (_, i) => x * 10 + i)))
        case "changes": return S.changes(stream)
        case "changesWith": return S.changesWith(stream, (a, b) => Math.floor(a / o.k) === Math.floor(b / o.k))
        case "split": return S.split(stream, (x) => x % o.k === 0)
        case "groupAdjacentBy": return S.map(S.groupAdjacentBy(stream, (x) => Math.floor(x / o.k)), ([k, xs]) => [k, xs])
        case "rechunk": return S.rechunk(stream, o.n)
        case "zip": return S.zip(stream, src(o.other))
        case "zipWith": return S.zipWith(stream, src(o.other), (a, b) => a * 100 + b)
        case "zipLeft": return S.zipLeft(stream, src(o.other))
        case "zipRight": return S.zipRight(stream, src(o.other))
        case "cross": return S.cross(stream, src(o.other))
        case "interleave": return S.interleave(stream, src(o.other))
        case "interleaveWith": return S.interleaveWith(stream, src(o.other), S.fromIterable(o.decider))
        case "merge": return S.merge(stream, src(o.other))
        case "orElseIfEmpty": return S.orElseIfEmpty(stream, () => S.fromIterable(o.xs))
        case "catchAll": return S.catchCause(stream, () => S.fromIterable(o.xs))
        case "mapError": return S.mapError(stream, (e) => e + "!")
        case "orElseSucceed": return S.orElseSucceed(stream, () => o.v)
        case "drain": return S.drain(stream)
        case "repeat": return S.repeat(stream, Schedule.recurs(o.n))
        case "forever": return S.forever(stream)
        case "flattenArrays": return S.flattenIterable(stream)
        case "mapEffectFail": return S.mapEffect(stream, (x) => x === o.k ? Effect.fail("boom") : Effect.succeed(x))
        case "scanEffectFail": return S.scanEffect(stream, () => o.init, (s, x) => x === o.k ? Effect.fail("boom") : Effect.succeed(s + x))
        case "mapAccumEffectFail": return S.mapAccumEffect(stream, () => 0, (s, x) => x === o.k ? Effect.fail("boom") : Effect.succeed([s + x, [s]]))
        case "tapError": return S.tapError(stream, () => Effect.void)
        case "catchIf": return S.catchIf(stream, (e) => e === o.e, () => S.fromIterable(o.xs))
        case "ignore": return S.ignore(stream)
        case "result": return S.map(S.result(stream), (r) => Result.isSuccess(r) ? r.success : "E:" + r.failure)
        case "retry": return S.retry(stream, Schedule.recurs(o.n))
        case "transduce": return S.transduce(stream, sinkOf(o.sink))
        case "filterMap": return S.filterMap(stream, (x) => ((x % o.mod) + o.mod) % o.mod === o.rem ? Result.succeed(x * 2) : Result.fail(x))
        default: throw new Error("unknown op " + o.t)
      }
    }
    const run = async (spec) => {
      let s = src(spec.src)
      for (const o of spec.ops) s = op(s, o)
      const values = []
      if (spec.sink) {
        const exit = await Effect.runPromiseExit(S.run(s, sinkOf(spec.sink)))
        if (Exit.isSuccess(exit)) return { sink: exit.value, error: null }
        const failure = exit.cause.reasons.find(Cause.isFailReason)
        if (!failure) throw new Error("defect in pipeline " + JSON.stringify(spec))
        return { sink: null, error: failure.error }
      }
      // twice: run the same stream value once first (a Stream is a
      // re-runnable description) and record the second run
      if (spec.twice) await Effect.runPromiseExit(S.runDrain(s))
      const exit = await Effect.runPromiseExit(S.runForEach(s, (x) => Effect.sync(() => values.push(x))))
      let error = null
      if (Exit.isFailure(exit)) {
        const failure = exit.cause.reasons.find(Cause.isFailReason)
        if (!failure) throw new Error("defect in pipeline " + JSON.stringify(spec))
        error = failure.error
      }
      if (spec.sorted) values.sort((a, b) => a - b)
      return { values, error }
    }
    const out = []
    const add = async (id, spec) => {
      let res
      try {
        res = await run(spec)
      } catch (e) {
        if (String(e).includes("defect in pipeline")) throw e
        res = { raised: true }
      }
      out.push({ id, op: "pipeline", in: spec, out: res })
    }
    const arr = (xs, chunk = 1) => ({ t: "array", xs, chunk })
    const base = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    const dup = [1, 1, 2, 2, 2, 3, 1, 1, 4, 4]
    const inputs = [
      ["empty", arr([])], ["one", arr([7])], ["ten-c1", arr(base, 1)], ["ten-c3", arr(base, 3)], ["ten-c64", arr(base, 64)],
      ["dup-c2", arr(dup, 2)], ["neg-c4", arr([-3, -2, -1, 0, 1, 2, 3], 4)]
    ]
    const ops = [
      { t: "map", mul: 3, add: -1 }, { t: "filter", mod: 2, rem: 0 }, { t: "filter", mod: 3, rem: 1 },
      { t: "take", n: 0 }, { t: "take", n: 3 }, { t: "take", n: 100 }, { t: "drop", n: 0 }, { t: "drop", n: 4 }, { t: "drop", n: 100 },
      { t: "takeRight", n: 3 }, { t: "takeRight", n: 0 }, { t: "dropRight", n: 3 }, { t: "dropRight", n: 50 },
      { t: "takeWhile", k: 4 }, { t: "dropWhile", k: 4 }, { t: "takeUntil", k: 4 }, { t: "dropUntil", k: 4 },
      { t: "scan", init: 0 }, { t: "scan", init: 100 }, { t: "mapAccum", init: 0 },
      { t: "grouped", n: 1 }, { t: "grouped", n: 3 }, { t: "grouped", n: 20 },
      { t: "sliding", n: 1, step: 1 }, { t: "sliding", n: 3, step: 1 }, { t: "sliding", n: 3, step: 2 }, { t: "sliding", n: 2, step: 4 }, { t: "sliding", n: 20, step: 1 },
      { t: "zipWithIndex" }, { t: "zipWithNext" }, { t: "zipWithPrevious" }, { t: "zipWithPreviousAndNext" },
      { t: "intersperse", sep: 0 }, { t: "intersperseAffixes", start: -1, middle: 0, end: -2 },
      { t: "concat", other: arr([100, 200], 1) }, { t: "concat", other: { t: "empty" } }, { t: "prepend", v: 99 },
      { t: "flatMap", k: 0 }, { t: "flatMap", k: 2 }, { t: "changes" }, { t: "changesWith", k: 2 },
      { t: "split", k: 3 }, { t: "split", k: 1 }, { t: "groupAdjacentBy", k: 3 }, { t: "rechunk", n: 2 },
      { t: "zip", other: arr([10, 20, 30, 40], 2) }, { t: "zip", other: { t: "range", lo: 1, hi: 100 } },
      { t: "zipWith", other: arr([5, 6, 7], 1) }, { t: "zipLeft", other: arr([0, 0, 0, 0, 0], 3) }, { t: "zipRight", other: arr([9, 8, 7], 1) },
      { t: "cross", other: arr([0, 1], 1) }, { t: "interleave", other: arr([100, 200, 300], 2) },
      { t: "interleaveWith", other: arr([100, 200, 300], 1), decider: [true, false, false, true, true, false] },
      { t: "orElseIfEmpty", xs: [42] }, { t: "drain" }, { t: "repeat", n: 2 }
    ]
    for (const [name, input] of inputs) {
      for (const o of ops) {
        await add(`${name}|${JSON.stringify(o)}`, { src: input, ops: [o] })
      }
    }
    // Sources.
    for (const [lo, hi] of [[1, 5], [5, 1], [3, 3], [-2, 2], [0, 4097]]) {
      await add(`range|${lo}|${hi}`, { src: { t: "range", lo, hi }, ops: [{ t: "take", n: 12 }] })
    }
    await add("iterate|take", { src: { t: "iterate", start: 1, mul: 2, add: 0 }, ops: [{ t: "take", n: 10 }] })
    await add("iterate|takeWhile", { src: { t: "iterate", start: 1, mul: 3, add: 1 }, ops: [{ t: "takeWhile", k: 1000 }] })
    for (const n of [0, 1, 5]) {
      await add(`unfold|${n}`, { src: { t: "unfold", n }, ops: [] })
      await add(`paginate|${n}`, { src: { t: "paginate", n: n + 1 }, ops: [] })
    }
    await add("succeed", { src: { t: "succeed", v: 5 }, ops: [{ t: "repeat", n: 3 }] })
    await add("forever|take", { src: arr([1, 2, 3], 2), ops: [{ t: "forever" }, { t: "take", n: 8 }] })
    // Failure handling.
    const failing = { t: "failAfter", xs: [1, 2, 3], chunk: 2, e: "boom" }
    for (const o of [
      { t: "map", mul: 2, add: 0 }, { t: "catchAll", xs: [7, 8] }, { t: "mapError" }, { t: "orElseSucceed", v: 0 },
      { t: "take", n: 2 }, { t: "take", n: 3 }, { t: "take", n: 4 }, { t: "takeRight", n: 2 }, { t: "grouped", n: 2 },
      { t: "scan", init: 0 }, { t: "zip", other: arr([1, 2, 3, 4, 5], 1) }, { t: "concat", other: arr([9], 1) },
      { t: "drain" }, { t: "takeWhile", k: 3 }, { t: "orElseIfEmpty", xs: [1] }, { t: "intersperse", sep: 0 }
    ]) {
      await add(`failAfter|${JSON.stringify(o)}`, { src: failing, ops: [o] })
    }
    await add("fail|catchAll", { src: { t: "fail", e: "x" }, ops: [{ t: "catchAll", xs: [1] }] })
    // Failure partway through a chunk, then recovery: elements before the
    // failure are kept (by per-element operators) and recovery sees them.
    const one = arr([1, 2, 3, 4, 5, 6], 64)
    const recover = [
      { t: "catchAll", xs: [-1] }, { t: "catchIf", e: "boom", xs: [-1] }, { t: "orElseSucceed", v: -1 },
      { t: "ignore" }, { t: "result" }, { t: "mapError" }, { t: "tapError" }
    ]
    for (const stage of [{ t: "mapEffectFail", k: 4 }, { t: "scanEffectFail", init: 0, k: 4 }, { t: "mapAccumEffectFail", k: 4 }]) {
      for (const rec of recover) {
        await add(`midChunk|${JSON.stringify(stage)}|${JSON.stringify(rec)}`, { src: one, ops: [stage, rec] })
      }
    }
    for (const chunk of [1, 2, 64]) {
      await add(`midChunk|c${chunk}|retry`, { src: arr([1, 2, 3, 4, 5, 6], chunk), ops: [{ t: "mapEffectFail", k: 4 }, { t: "retry", n: 1 }, { t: "take", n: 8 }] })
    }
    // The same stream value run twice (fromIterable re-iterates its input).
    const iterFail = { t: "iterFailAfter", xs: [1, 2, 3], e: "e" }
    for (const rec of [{ t: "catchAll", xs: [-1] }, { t: "orElseSucceed", v: -1 }, { t: "result" }]) {
      await add(`twice|iterFailAfter|${JSON.stringify(rec)}`, { src: iterFail, ops: [rec], twice: true })
    }
    await add("twice|iterFailAfter", { src: iterFail, ops: [], twice: true })
    await add("iterFailAfter|retry", { src: iterFail, ops: [{ t: "retry", n: 2 }, { t: "take", n: 7 }] })
    await add("fail|orElseIfEmpty", { src: { t: "fail", e: "x" }, ops: [{ t: "orElseIfEmpty", xs: [1] }] })
    await add("zip|failRight", { src: arr(base, 2), ops: [{ t: "zip", other: failing }] })
    await add("concat|failRight", { src: arr([1], 1), ops: [{ t: "concat", other: failing }] })
    // Merge (compared sorted).
    for (const [a, b] of [[[1, 3, 5], [2, 4]], [[], [1]], [[1, 2, 3, 4, 5, 6], [10, 20, 30]]]) {
      await add(`merge|${a}|${b}`, { src: arr(a, 2), ops: [{ t: "merge", other: arr(b, 1) }], sorted: true })
    }
    // Sinks: run to a single result, and transduce (repeated application with
    // leftovers carried over). Sinks that may stop without consuming input
    // are not transduced (that would never end).
    const sinks = [
      { t: "take", n: 0 }, { t: "take", n: 2 }, { t: "take", n: 5 }, { t: "take", n: 100 }, { t: "head" }, { t: "last" },
      { t: "count" }, { t: "sum" }, { t: "collect" }, { t: "fold", init: 0, lim: 6 }, { t: "fold", init: 10, lim: 6 },
      { t: "foldUntil", init: 0, max: 3 }, { t: "foldUntil", init: 0, max: 0 }, { t: "reduceWhile", init: 0, lim: 6 },
      { t: "reduceWhile", init: 10, lim: 6 }, { t: "takeWhile", k: 4 }, { t: "takeWhileFilter", k: 4 }, { t: "takeUntil", k: 4 },
      { t: "every", k: 4 }, { t: "every", k: 100 }, { t: "some", k: 4 }, { t: "some", k: 100 }, { t: "find", k: 4 },
      { t: "find", k: 100 }, { t: "drain" }
    ]
    const progress = (k) => !((k.t === "take" && k.n === 0) || (k.t === "foldUntil" && k.max === 0) || (k.t === "reduceWhile" && k.init >= k.lim))
    const sinkInputs = [["empty", arr([])], ["ten-c1", arr(base, 1)], ["ten-c3", arr(base, 3)], ["ten-c64", arr(base, 64)], ["dup-c2", arr(dup, 2)]]
    for (const k of sinks) {
      for (const [name, input] of sinkInputs) {
        await add(`sink|${name}|${JSON.stringify(k)}`, { src: input, ops: [], sink: k })
        if (progress(k)) await add(`transduce|${name}|${JSON.stringify(k)}`, { src: input, ops: [{ t: "transduce", sink: k }] })
      }
      await add(`sink|failAfter|${JSON.stringify(k)}`, { src: failing, ops: [], sink: k })
      if (progress(k)) await add(`transduce|failAfter|${JSON.stringify(k)}`, { src: failing, ops: [{ t: "transduce", sink: k }] })
    }
    for (const [name, input] of inputs) {
      await add(`${name}|filterMap`, { src: input, ops: [{ t: "filterMap", mod: 2, rem: 1 }] })
    }

    // Random scalar pipelines (1-4 element-preserving ops) ending in an
    // optional structural op.
    const r = rng(7)
    const pick = (xs) => xs[Math.floor(r() * xs.length)]
    const int = (lo, hi) => lo + Math.floor(r() * (hi - lo + 1))
    const scalar = () => pick([
      () => ({ t: "map", mul: int(-2, 3), add: int(-3, 3) }), () => ({ t: "filter", mod: int(2, 4), rem: int(0, 1) }),
      () => ({ t: "take", n: int(0, 8) }), () => ({ t: "drop", n: int(0, 5) }), () => ({ t: "takeRight", n: int(0, 6) }),
      () => ({ t: "dropRight", n: int(0, 4) }), () => ({ t: "takeWhile", k: int(-2, 8) }), () => ({ t: "dropWhile", k: int(-2, 8) }),
      () => ({ t: "takeUntil", k: int(-2, 8) }), () => ({ t: "dropUntil", k: int(-2, 8) }), () => ({ t: "scan", init: int(0, 3) }),
      () => ({ t: "intersperse", sep: 0 }), () => ({ t: "concat", other: arr([int(0, 9), int(0, 9)], int(1, 2)) }),
      () => ({ t: "prepend", v: int(0, 9) }), () => ({ t: "flatMap", k: int(0, 2) }), () => ({ t: "changes" }),
      () => ({ t: "rechunk", n: int(1, 4) }), () => ({ t: "interleave", other: arr([50, 60, 70], int(1, 3)) }),
      () => ({ t: "zipWith", other: arr([1, 2, 3, 4, 5, 6], int(1, 4)) }), () => ({ t: "repeat", n: int(0, 2) })
    ])()
    const structural = () => pick([
      () => ({ t: "grouped", n: int(1, 4) }), () => ({ t: "sliding", n: int(1, 4), step: int(1, 3) }),
      () => ({ t: "zipWithIndex" }), () => ({ t: "zipWithPreviousAndNext" }), () => ({ t: "split", k: int(2, 4) }),
      () => ({ t: "groupAdjacentBy", k: int(1, 3) }), () => ({ t: "mapAccum", init: 0 }), () => ({ t: "cross", other: arr([1, 2], 1) })
    ])()
    for (let i = 0; i < 260; i++) {
      const xs = Array.from({ length: int(0, 9) }, () => int(-3, 9))
      const ops = Array.from({ length: int(1, 4) }, scalar)
      if (r() < 0.4) ops.push(structural())
      await add(`random/${i}`, { src: arr(xs, int(1, 4)), ops })
    }

    // Stream.withExecutionPlan: step selection (attempts / while / recurs
    // schedules), a rerun per attempt, the step layer built and released per
    // attempt, preventFallbackOnPartialStream and the attempt events.
    const EP = await load("ExecutionPlan")
    const Layer = await load("Layer")
    const Context = await load("Context")
    class EpSvc extends Context.Service()("oracle/EpSvc") {}
    const runEp = async (spec) => {
      let n = 0
      const log = []
      const events = []
      const layerOf = (st, i) => st.layerFail !== undefined
        ? Layer.effectDiscard(Effect.fail(st.layerFail))
        : Layer.effect(EpSvc, Effect.acquireRelease(
          Effect.sync(() => { log.push("acquire" + i); return "s" + i }),
          () => Effect.sync(() => { log.push("release" + i) })
        ))
      const plan = EP.make(...spec.steps.map((st, i) => ({
        provide: layerOf(st, i),
        attempts: st.attempts,
        schedule: st.recurs === undefined ? undefined : Schedule.recurs(st.recurs),
        while: st.while === undefined ? undefined : (e) => st.while.includes(e)
      })))
      const body = S.unwrap(Effect.gen(function*() {
        const meta = yield* EP.CurrentMetadata
        const svc = yield* EpSvc
        const r = spec.script[Math.min(n, spec.script.length - 1)]
        n++
        log.push("use" + meta.stepIndex + ":" + meta.attempt + ":" + svc)
        let s = S.fromIterable(r.xs ?? [])
        if (r.e !== undefined) s = S.concat(s, S.fail(r.e))
        if (r.die) s = S.concat(s, S.die("defect"))
        return s
      }))
      const values = []
      const exit = await Effect.runPromise(Effect.exit(S.runForEach(
        S.withExecutionPlan(body, plan, {
          preventFallbackOnPartialStream: spec.prevent,
          onEvent: (ev) => Effect.sync(() => events.push([ev._tag, ev.stepIndex, ev.attempt, ev.stepAttempt]))
        }),
        (x) => Effect.sync(() => { values.push(x) })
      )))
      let result
      if (Exit.isSuccess(exit)) result = { ok: true }
      else {
        const err = Cause.findErrorOption(exit.cause)
        result = err._tag === "Some" ? { err: err.value } : Cause.hasDies(exit.cause) ? { die: true } : { interrupted: true }
      }
      return { values, log, events, result }
    }
    const addEp = async (id, spec) => out.push({ id: "ep/" + id, op: "executionPlan", in: spec, out: await runEp(spec) })
    const ok = (...xs) => ({ xs })
    const bad = (e, ...xs) => ({ xs, e })
    await addEp("first-succeeds", { steps: [{}, {}], script: [ok(1, 2, 3)] })
    await addEp("fallback", { steps: [{}, {}], script: [bad("a"), ok(7, 8)] })
    await addEp("fallback-partial", { steps: [{}, {}], script: [bad("a", 1, 2), ok(7, 8)] })
    await addEp("prevent-partial", { steps: [{}, {}], prevent: true, script: [bad("a", 1, 2), ok(7, 8)] })
    await addEp("prevent-empty-falls-back", { steps: [{}, {}], prevent: true, script: [bad("a"), ok(7, 8)] })
    await addEp("prevent-partial-retries-in-step", { steps: [{ attempts: 3 }, {}], prevent: true, script: [bad("a", 1), bad("b", 2), ok(3)] })
    await addEp("prevent-partial-exhausted", { steps: [{ attempts: 2 }, {}], prevent: true, script: [bad("a", 1), bad("b", 2), ok(3)] })
    await addEp("attempts-rerun", { steps: [{ attempts: 3 }], script: [bad("a", 1), bad("a", 1, 2), ok(1, 2, 3)] })
    await addEp("attempts-exhausted", { steps: [{ attempts: 2 }, { attempts: 2 }], script: [bad("a"), bad("b"), bad("c"), bad("d"), ok(1)] })
    await addEp("while-gates-next", { steps: [{}, { while: ["a"] }], script: [bad("b"), ok(1)] })
    await addEp("while-admits-next", { steps: [{}, { while: ["a"] }], script: [bad("a"), ok(1)] })
    await addEp("while-skips-to-third", { steps: [{}, { while: ["a"], attempts: 3 }, {}], script: [bad("b"), ok(5)] })
    await addEp("while-stops-retrying", { steps: [{ attempts: 5, while: ["a"] }, {}], script: [bad("a"), bad("a"), bad("b"), ok(9)] })
    await addEp("while-without-attempts-later", { steps: [{}, { while: ["a"] }], script: [bad("a"), bad("a"), bad("a"), bad("b"), ok(1)] })
    await addEp("recurs-first", { steps: [{ recurs: 2 }, {}], script: [bad("a"), bad("a"), bad("a"), ok(4)] })
    await addEp("recurs-later", { steps: [{}, { recurs: 2 }], script: [bad("a"), bad("b"), bad("c"), ok(4)] })
    await addEp("recurs-zero-later", { steps: [{}, { recurs: 0 }, {}], script: [bad("a"), ok(1)] })
    await addEp("die-stops", { steps: [{ attempts: 3 }, {}], script: [bad("a"), { xs: [1], die: true }, ok(2)] })
    await addEp("layer-fails", { steps: [{ layerFail: "L" }, {}], script: [ok(1)] })
    await addEp("layer-fails-attempts", { steps: [{ layerFail: "L", attempts: 3 }, {}], script: [ok(1)] })
    await addEp("layer-fails-gate", { steps: [{}, { layerFail: "L" }, { while: ["L"] }], script: [bad("a"), ok(1)] })
    await addEp("all-fail", { steps: [{}, { attempts: 2 }, {}], script: [bad("a", 1), bad("b"), bad("c", 2), bad("d")] })
    return out
  }
}