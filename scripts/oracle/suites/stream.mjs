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
        case "chunkList": return s.chunks.length ? S.fromArrays(...s.chunks.map((c) => c.slice())) : S.empty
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

    // ---- Extended non-clock Stream operators (op: "ext") --------------------
    const runExt = async (spec) => {
      const mkArr = (xs) => S.fromIterable(xs)
      let stream
      switch (spec.kind) {
        case "splitLines":
          stream = S.splitLines(S.fromIterable(spec.chunks))
          break
        case "buffer":
          stream = S.buffer(
            spec.fail ? S.concat(mkArr(spec.xs), S.fail(spec.fail)) : mkArr(spec.xs),
            { capacity: spec.cap }
          )
          break
        case "mergeAll": {
          const streams = spec.streams.map((st) =>
            st.fail ? S.concat(mkArr(st.xs), S.fail(st.fail)) : mkArr(st.xs)
          )
          stream = S.mergeAll(streams, { concurrency: "unbounded" })
          break
        }
        case "groupByKey":
          stream = S.groupByKey(mkArr(spec.xs), (x) => x % spec.mod).pipe(
            S.flatMap(([k, g]) =>
              spec.agg === "sum"
                ? S.fromEffect(Effect.map(S.runSum(g), (sum) => [k, sum]))
                : S.fromEffect(Effect.map(S.runCollect(g), (vs) => [k, vs]))
            , { concurrency: "unbounded" })
          )
          break
        case "aggregate": {
          const sink = spec.sink === "take2" ? Sink.take(2)
            : spec.sink === "collect" ? Sink.collect()
            : Sink.fold(() => 0, (s) => s < 6, (s, x) => Effect.succeed(s + x))
          stream = S.aggregate(mkArr(spec.xs), sink)
          break
        }
        default:
          throw new Error("unknown ext kind " + spec.kind)
      }
      const exit = await Effect.runPromise(Effect.exit(S.runCollect(stream)))
      if (Exit.isSuccess(exit)) {
        let vals = exit.value
        if (spec.sorted) vals = [...vals].sort((a, b) => Array.isArray(a) ? a[0] - b[0] : a - b)
        return { ok: vals }
      }
      const err = Cause.findErrorOption(exit.cause)
      return err._tag === "Some" ? { err: err.value } : { die: true }
    }
    const addExt = async (id, spec) => {
      out.push({ id: "ext/" + id, op: "ext", in: spec, out: await runExt(spec) })
    }
    await addExt("splitLines/mixed", { kind: "splitLines", chunks: ["a\nb", "\r\nc\n", "d"] })
    await addExt("splitLines/trailing-nl", { kind: "splitLines", chunks: ["hello\nworld\n"] })
    await addExt("splitLines/crlf-boundary", { kind: "splitLines", chunks: ["a\r", "\nb\r\n", "c"] })
    await addExt("splitLines/empty-lines", { kind: "splitLines", chunks: ["", "\n", "\n\n"] })
    await addExt("splitLines/empty", { kind: "splitLines", chunks: [] })
    await addExt("splitLines/single", { kind: "splitLines", chunks: ["no-newline"] })
    await addExt("buffer/bounded", { kind: "buffer", xs: [1, 2, 3, 4, 5, 6], cap: 2 })
    await addExt("buffer/empty", { kind: "buffer", xs: [], cap: 2 })
    await addExt("buffer/fail", { kind: "buffer", xs: [1, 2, 3], fail: "boom", cap: 2 })
    await addExt("mergeAll/three", { kind: "mergeAll", streams: [{ xs: [1, 3, 5] }, { xs: [2, 4] }, { xs: [6, 7] }], sorted: true })
    await addExt("mergeAll/with-empty", { kind: "mergeAll", streams: [{ xs: [] }, { xs: [1, 2] }, { xs: [] }], sorted: true })
    await addExt("mergeAll/all-empty", { kind: "mergeAll", streams: [{ xs: [] }, { xs: [] }], sorted: true })
    await addExt("mergeAll/fail", { kind: "mergeAll", streams: [{ xs: [1, 2] }, { xs: [3], fail: "boom" }], sorted: true })
    await addExt("groupByKey/mod2-sum", { kind: "groupByKey", xs: [1, 2, 3, 4, 5, 6], mod: 2, agg: "sum", sorted: true })
    await addExt("groupByKey/mod3-collect", { kind: "groupByKey", xs: [1, 2, 3, 4, 5, 6, 7], mod: 3, agg: "collect", sorted: true })
    await addExt("groupByKey/empty", { kind: "groupByKey", xs: [], mod: 2, agg: "sum", sorted: true })
    await addExt("aggregate/take2", { kind: "aggregate", xs: [1, 2, 3, 4, 5], sink: "take2" })
    await addExt("aggregate/fold", { kind: "aggregate", xs: [1, 2, 3, 4, 5], sink: "fold" })
    await addExt("aggregate/collect", { kind: "aggregate", xs: [1, 2, 3], sink: "collect" })
    await addExt("aggregate/empty", { kind: "aggregate", xs: [], sink: "take2" })

    // ---- Timed Stream operators on TestClock (op: "timed") ------------------
    const Duration = await load("Duration")
    const TestClock = await load("testing/TestClock")
    const Deferred = await load("Deferred")
    const Fiber = await load("Fiber")
    const mkTimed = (events) => S.suspend(() => {
      let prev = 0
      return S.fromIterable(events).pipe(
        S.mapEffect(([t, v]) => Effect.gen(function*() {
          const dt = t - prev
          prev = t
          if (dt > 0) yield* Effect.sleep(Duration.millis(dt))
          return v
        }))
      )
    })
    const runTimedSpec = (spec) => Effect.runPromise(Effect.gen(function*() {
      let stream
      switch (spec.kind) {
        case "debounce":
          stream = S.debounce(mkTimed(spec.events), Duration.millis(spec.ms))
          break
        case "throttle":
          stream = S.throttle(mkTimed(spec.events), {
            cost: () => 1,
            units: spec.units,
            duration: Duration.millis(spec.ms),
            burst: spec.burst ?? 0,
            strategy: spec.strategy
          })
          break
        case "groupedWithin":
          stream = S.groupedWithin(mkTimed(spec.events), spec.size, Duration.millis(spec.ms))
          break
        case "schedule":
          stream = S.schedule(
            S.fromIterable(spec.xs),
            spec.sched === "recurs" ? Schedule.recurs(spec.n) : Schedule.spaced(Duration.millis(spec.ms))
          )
          break
        case "timeout":
          stream = S.timeout(mkTimed(spec.events), Duration.millis(spec.ms))
          break
        case "zipLatest":
          stream = S.zipLatest(mkTimed(spec.left), mkTimed(spec.right))
          break
        case "zipLatestWith":
          stream = S.zipLatestWith(mkTimed(spec.left), mkTimed(spec.right), (a, b) => a + b)
          break
        case "switchMap":
          stream = S.switchMap(mkTimed(spec.outer), (x) =>
            mkTimed(spec.inner.map(([t, mul, add]) => [t, x * mul + add]))
          )
          break
        case "aggregateWithin": {
          const sink = spec.sink === "sum" ? Sink.sum : Sink.collect()
          stream = S.aggregateWithin(mkTimed(spec.events), sink, Schedule.spaced(Duration.millis(spec.ms)))
          break
        }
        case "haltWhen":
        case "interruptWhen": {
          const d = yield* Deferred.make()
          yield* Effect.forkChild(Effect.andThen(Effect.sleep(Duration.millis(spec.gateAt)), Deferred.succeed(d, undefined)))
          stream = spec.kind === "haltWhen"
            ? S.haltWhen(mkTimed(spec.events), Deferred.await(d))
            : S.interruptWhen(mkTimed(spec.events), Deferred.await(d))
          break
        }
        default:
          throw new Error("unknown timed kind " + spec.kind)
      }
      const f = yield* Effect.forkChild(Effect.exit(S.runCollect(stream)))
      const ticks = spec.ticks ?? 40
      for (let i = 0; i < ticks; i++) yield* TestClock.adjust(Duration.millis(10))
      const ex = yield* Fiber.join(f)
      if (Exit.isSuccess(ex)) return { ok: ex.value }
      const err = Cause.findErrorOption(ex.cause)
      return err._tag === "Some" ? { err: err.value } : { die: true }
    }).pipe(Effect.provide(TestClock.layer())))
    const addTimed = async (id, spec) => {
      out.push({ id: "timed/" + id, op: "timed", in: spec, out: await runTimedSpec(spec) })
    }
    await addTimed("debounce/bursts", { kind: "debounce", events: [[0, 1], [10, 2], [20, 3], [100, 4], [110, 5]], ms: 50 })
    await addTimed("debounce/single", { kind: "debounce", events: [[10, 42]], ms: 50 })
    await addTimed("debounce/spaced", { kind: "debounce", events: [[0, 1], [60, 2], [120, 3]], ms: 30 })
    await addTimed("debounce/empty", { kind: "debounce", events: [], ms: 50 })
    await addTimed("throttle/enforce", { kind: "throttle", events: [[0, 1], [10, 2], [20, 3], [100, 4], [110, 5]], units: 1, ms: 50, burst: 0, strategy: "enforce" })
    await addTimed("throttle/enforce-burst", { kind: "throttle", events: [[0, 1], [5, 2], [10, 3], [15, 4], [100, 5]], units: 1, ms: 50, burst: 1, strategy: "enforce" })
    await addTimed("throttle/shape", { kind: "throttle", events: [[0, 1], [10, 2], [20, 3]], units: 1, ms: 50, burst: 0, strategy: "shape" })
    await addTimed("groupedWithin/mixed", { kind: "groupedWithin", events: [[0, 1], [10, 2], [100, 3], [110, 4], [120, 5]], size: 2, ms: 50 })
    await addTimed("groupedWithin/window-first", { kind: "groupedWithin", events: [[0, 1], [10, 2], [100, 3], [110, 4]], size: 5, ms: 40 })
    await addTimed("groupedWithin/empty", { kind: "groupedWithin", events: [], size: 2, ms: 50 })
    await addTimed("schedule/spaced", { kind: "schedule", xs: [1, 2, 3], sched: "spaced", ms: 50 })
    await addTimed("schedule/recurs", { kind: "schedule", xs: [1, 2, 3, 4, 5], sched: "recurs", n: 2 })
    await addTimed("schedule/empty", { kind: "schedule", xs: [], sched: "spaced", ms: 50 })
    await addTimed("timeout/ok", { kind: "timeout", events: [[0, 1], [20, 2], [40, 3]], ms: 50 })
    await addTimed("timeout/mid-stream", { kind: "timeout", events: [[0, 1], [100, 2]], ms: 50 })
    await addTimed("timeout/before-first", { kind: "timeout", events: [[100, 1]], ms: 50 })
    await addTimed("zipLatest/staggered", { kind: "zipLatest", left: [[0, 1], [30, 2]], right: [[10, 10], [50, 20]] })
    await addTimed("zipLatestWith/staggered", { kind: "zipLatestWith", left: [[0, 1], [40, 2], [80, 3]], right: [[20, 10], [60, 20]] })
    await addTimed("zipLatest/empty-right", { kind: "zipLatest", left: [[0, 1], [20, 2]], right: [] })
    await addTimed("switchMap/cancel-inner", { kind: "switchMap", outer: [[0, 1], [50, 2]], inner: [[0, 10, 0], [30, 10, 1], [60, 10, 2]] })
    await addTimed("switchMap/fast-outer", { kind: "switchMap", outer: [[0, 1], [10, 2], [20, 3]], inner: [[30, 1, 0]] })
    await addTimed("switchMap/empty", { kind: "switchMap", outer: [], inner: [[0, 1, 0]] })
    await addTimed("aggregateWithin/collect", { kind: "aggregateWithin", events: [[0, 1], [10, 2], [100, 3], [110, 4]], sink: "collect", ms: 50 })
    await addTimed("aggregateWithin/sum", { kind: "aggregateWithin", events: [[0, 1], [10, 2], [100, 3], [110, 4]], sink: "sum", ms: 50 })
    await addTimed("aggregateWithin/empty", { kind: "aggregateWithin", events: [], sink: "collect", ms: 50 })
    await addTimed("haltWhen/mid-pull", { kind: "haltWhen", events: [[0, 1], [30, 2], [60, 3], [90, 4]], gateAt: 45 })
    await addTimed("haltWhen/after-end", { kind: "haltWhen", events: [[0, 1], [20, 2]], gateAt: 100 })
    await addTimed("interruptWhen/mid-pull", { kind: "interruptWhen", events: [[0, 1], [30, 2], [60, 3], [90, 4]], gateAt: 45 })
    await addTimed("interruptWhen/before-first", { kind: "interruptWhen", events: [[30, 1], [60, 2]], gateAt: 10 })

    // ---- Sink combinators (op: "sinkComb") ----------------------------------
    const runSinkComb = async (spec) => {
      const log = []
      const build = (k) => {
        switch (k.t) {
          case "sum": return Sink.sum
          case "collect": return Sink.collect()
          case "take": return Sink.take(k.n)
          case "succeed": return Sink.succeed(k.v)
          case "fail": return Sink.fail(k.e)
          case "fold": return Sink.fold(() => k.init, (s) => s < k.lim, (s, x) => Effect.succeed(s + x))
          case "foldUntil": return Sink.foldUntil(() => k.init, k.max, (s, x) => Effect.succeed(s + x))
          case "map": return Sink.map(build(k.inner), (x) => x * k.mul + k.add)
          case "as": return Sink.as(build(k.inner), k.v)
          case "mapInput": return Sink.mapInput(build(k.inner), (x) => x * k.mul + k.add)
          case "ignoreLeftover": return Sink.ignoreLeftover(build(k.inner))
          case "flatMapPair": return Sink.flatMap(build(k.first), (a) => Sink.map(build(k.second), (b) => [a, b]))
          case "orElse": return Sink.orElse(build(k.first), () => build(k.second))
          case "mapError": return Sink.mapError(build(k.inner), (e) => "E:" + e)
          case "ensuring": return Sink.ensuring(build(k.inner), Effect.sync(() => { log.push(k.tag) }))
          default: throw new Error("unknown sinkComb " + k.t)
        }
      }
      const exit = await Effect.runPromise(Effect.exit(S.run(S.fromIterable(spec.xs), build(spec.sink))))
      if (Exit.isSuccess(exit)) return { ok: exit.value, log }
      const err = Cause.findErrorOption(exit.cause)
      return err._tag === "Some" ? { err: err.value, log } : { die: true, log }
    }
    const addSinkComb = async (id, spec) => {
      out.push({ id: "sinkComb/" + id, op: "sinkComb", in: spec, out: await runSinkComb(spec) })
    }
    await addSinkComb("map", { xs: [1, 2, 3, 4], sink: { t: "map", inner: { t: "sum" }, mul: 2, add: 1 } })
    await addSinkComb("as", { xs: [1, 2, 3], sink: { t: "as", inner: { t: "sum" }, v: "done" } })
    await addSinkComb("mapInput", { xs: [1, 2, 3, 4], sink: { t: "mapInput", inner: { t: "sum" }, mul: 10, add: 1 } })
    await addSinkComb("flatMap-leftovers", { xs: [1, 2, 3, 4, 5], sink: { t: "flatMapPair", first: { t: "take", n: 2 }, second: { t: "sum" } } })
    await addSinkComb("ignoreLeftover-flatMap", { xs: [1, 2, 3, 4], sink: { t: "flatMapPair", first: { t: "ignoreLeftover", inner: { t: "take", n: 2 } }, second: { t: "collect" } } })
    await addSinkComb("orElse-fallback", { xs: [1, 2, 3], sink: { t: "orElse", first: { t: "fail", e: "bad" }, second: { t: "sum" } } })
    await addSinkComb("orElse-ok", { xs: [1, 2, 3], sink: { t: "orElse", first: { t: "sum" }, second: { t: "succeed", v: 99 } } })
    await addSinkComb("mapError", { xs: [1, 2], sink: { t: "mapError", inner: { t: "fail", e: "boom" } } })
    await addSinkComb("ensuring-ok", { xs: [1, 2, 3], sink: { t: "ensuring", inner: { t: "take", n: 2 }, tag: "fin" } })
    await addSinkComb("ensuring-fail", { xs: [1, 2], sink: { t: "ensuring", inner: { t: "fail", e: "boom" }, tag: "fin" } })
    await addSinkComb("succeed", { xs: [1, 2, 3], sink: { t: "succeed", v: 42 } })
    await addSinkComb("fold", { xs: [1, 2, 3, 4, 5], sink: { t: "fold", init: 0, lim: 6 } })
    await addSinkComb("foldUntil", { xs: [1, 2, 3, 4, 5], sink: { t: "foldUntil", init: 10, max: 3 } })
    await addSinkComb("collect-empty", { xs: [], sink: { t: "collect" } })
    await addSinkComb("collect", { xs: [3, 1, 2], sink: { t: "collect" } })
    await addSinkComb("take-0", { xs: [1, 2, 3], sink: { t: "take", n: 0 } })
    await addSinkComb("take-1", { xs: [1, 2, 3], sink: { t: "take", n: 1 } })
    await addSinkComb("take-beyond-end", { xs: [1, 2], sink: { t: "take", n: 5 } })
    await addSinkComb("take-empty", { xs: [], sink: { t: "take", n: 2 } })
    await addSinkComb("mapInput-take", { xs: [1, 2, 3, 4], sink: { t: "mapInput", inner: { t: "take", n: 3 }, mul: 2, add: 0 } })
    await addSinkComb("foldUntil-0", { xs: [1, 2, 3], sink: { t: "foldUntil", init: 5, max: 0 } })
    await addSinkComb("foldUntil-1", { xs: [1, 2, 3], sink: { t: "foldUntil", init: 0, max: 1 } })
    await addSinkComb("foldUntil-beyond", { xs: [1, 2], sink: { t: "foldUntil", init: 0, max: 7 } })
    await addSinkComb("foldUntil-empty", { xs: [], sink: { t: "foldUntil", init: 9, max: 3 } })

    // ---- Channel operations (op: "channel") ---------------------------------
    const Channel = await load("Channel")
    const runChannel = async (spec) => {
      const log = []
      const build = (c) => {
        switch (c.t) {
          case "fromIterable": return Channel.fromIterable(c.xs)
          case "end": return Channel.end(c.v)
          case "fail": return Channel.fail(c.e)
          case "map": return Channel.map(build(c.inner), (x) => x * c.mul + c.add)
          case "filter": return Channel.filter(build(c.inner), (x) => x % 2 === 0)
          case "concat": return Channel.concat(build(c.left), build(c.right))
          case "flatMap": return Channel.flatMap(build(c.inner), (x) => Channel.fromIterable([x, x * 10]))
          case "pipeToMul": return Channel.pipeTo(build(c.inner), Channel.fromTransform((pull) => Effect.succeed(Effect.map(pull, (x) => x * c.mul))))
          case "catch": return Channel.catch(build(c.inner), () => build(c.recover))
          case "mapError": return Channel.mapError(build(c.inner), (e) => "E:" + e)
          case "mapDone": return Channel.mapDone(build(c.inner), (d) => d + c.add)
          case "ensuring": return Channel.ensuring(build(c.inner), Effect.sync(() => { log.push(c.tag) }))
          default: throw new Error("unknown channel " + c.t)
        }
      }
      const ch = build(spec.ch)
      const eff = spec.run === "drain" ? Channel.runDrain(ch)
        : spec.run === "fold" ? Channel.runFold(ch, () => 0, (a, b) => a + b)
        : spec.run === "head" ? Effect.map(Channel.runHead(ch), (o) => Option.isSome(o) ? o.value : null)
        : spec.run === "last" ? Effect.map(Channel.runLast(ch), (o) => Option.isSome(o) ? o.value : null)
        : Channel.runCollect(ch)
      const exit = await Effect.runPromise(Effect.exit(eff))
      if (Exit.isSuccess(exit)) return { ok: exit.value, log }
      const err = Cause.findErrorOption(exit.cause)
      return err._tag === "Some" ? { err: err.value, log } : { die: true, log }
    }
    const addChan = async (id, spec) => {
      out.push({ id: "channel/" + id, op: "channel", in: spec, out: await runChannel(spec) })
    }
    await addChan("collect/basic", { ch: { t: "fromIterable", xs: [1, 2, 3, 4] }, run: "collect" })
    await addChan("collect/empty", { ch: { t: "fromIterable", xs: [] }, run: "collect" })
    await addChan("map", { ch: { t: "map", inner: { t: "fromIterable", xs: [1, 2, 3] }, mul: 2, add: 1 }, run: "collect" })
    await addChan("filter", { ch: { t: "filter", inner: { t: "fromIterable", xs: [1, 2, 3, 4, 5, 6] } }, run: "collect" })
    await addChan("concat", { ch: { t: "concat", left: { t: "fromIterable", xs: [1, 2] }, right: { t: "fromIterable", xs: [3, 4] } }, run: "collect" })
    await addChan("flatMap", { ch: { t: "flatMap", inner: { t: "fromIterable", xs: [1, 2, 3] } }, run: "collect" })
    await addChan("pipeTo/ok", { ch: { t: "pipeToMul", inner: { t: "fromIterable", xs: [1, 2, 3, 4] }, mul: 10 }, run: "collect" })
    await addChan("pipeTo/fail", { ch: { t: "pipeToMul", inner: { t: "concat", left: { t: "fromIterable", xs: [1, 2] }, right: { t: "fail", e: "up" } }, mul: 10 }, run: "collect" })
    await addChan("catch/recover", { ch: { t: "catch", inner: { t: "concat", left: { t: "fromIterable", xs: [1, 2] }, right: { t: "fail", e: "e" } }, recover: { t: "fromIterable", xs: [9, 10] } }, run: "collect" })
    await addChan("catch/no-err", { ch: { t: "catch", inner: { t: "fromIterable", xs: [1, 2] }, recover: { t: "fromIterable", xs: [9] } }, run: "collect" })
    await addChan("mapError", { ch: { t: "mapError", inner: { t: "fail", e: "boom" } }, run: "collect" })
    await addChan("ensuring/ok", { ch: { t: "ensuring", inner: { t: "fromIterable", xs: [1, 2] }, tag: "fin" }, run: "collect" })
    await addChan("ensuring/fail", { ch: { t: "ensuring", inner: { t: "fail", e: "boom" }, tag: "fin" }, run: "collect" })
    await addChan("runFold", { ch: { t: "fromIterable", xs: [1, 2, 3, 4] }, run: "fold" })
    await addChan("runHead/some", { ch: { t: "fromIterable", xs: [10, 20, 30] }, run: "head" })
    await addChan("runHead/none", { ch: { t: "fromIterable", xs: [] }, run: "head" })
    await addChan("runLast/some", { ch: { t: "fromIterable", xs: [10, 20, 30] }, run: "last" })
    await addChan("runLast/none", { ch: { t: "fromIterable", xs: [] }, run: "last" })
    await addChan("end-mapDone-drain", { ch: { t: "mapDone", inner: { t: "end", v: 42 }, add: 8 }, run: "drain" })
    await addChan("pipeTo/downstream-after-fail", { ch: { t: "pipeToMul", inner: { t: "fail", e: "up" }, mul: 3 }, run: "collect" })
    await addChan("concat/left-fail", { ch: { t: "concat", left: { t: "fail", e: "L" }, right: { t: "fromIterable", xs: [1] } }, run: "collect" })
    await addChan("concat/right-fail-drain", { ch: { t: "concat", left: { t: "fromIterable", xs: [1, 2] }, right: { t: "fail", e: "R" } }, run: "drain" })
    await addChan("ensuring/drain-ok", { ch: { t: "ensuring", inner: { t: "fromIterable", xs: [1, 2, 3] }, tag: "fin" }, run: "drain" })
    await addChan("ensuring/head", { ch: { t: "ensuring", inner: { t: "fromIterable", xs: [5, 6] }, tag: "fin" }, run: "head" })
    await addChan("flatMap/fail-after", { ch: { t: "flatMap", inner: { t: "concat", left: { t: "fromIterable", xs: [1, 2] }, right: { t: "fail", e: "fm" } } }, run: "collect" })
    await addChan("catch/fail-recover-fail", { ch: { t: "catch", inner: { t: "fail", e: "a" }, recover: { t: "fail", e: "b" } }, run: "collect" })
    await addChan("mapDone/collect", { ch: { t: "mapDone", inner: { t: "fromIterable", xs: [1, 2] }, add: 1 }, run: "collect" })
    await addChan("runFold/empty", { ch: { t: "fromIterable", xs: [] }, run: "fold" })
    await addChan("filter-map-concat", { ch: { t: "map", inner: { t: "filter", inner: { t: "concat", left: { t: "fromIterable", xs: [1, 2, 3] }, right: { t: "fromIterable", xs: [4, 5, 6] } } }, mul: 1, add: 100 }, run: "fold" })


    // ---- Wave 21 runtime: text codecs, lines, chunking, bridges (op: "w21") --
    const Queue = await load("Queue")
    const PubSub = await load("PubSub")
    const U8 = (xs) => Uint8Array.from(xs)
    const bytesList = (chunks) => Array.from(chunks, (c) => Array.from(c))
    const stringsOf = (chunks) => Array.from(chunks, (c) => typeof c === "string" ? c : String(c))
    const exitJson = (exit, map = (v) => v) => {
      if (Exit.isSuccess(exit)) return { ok: map(exit.value) }
      const err = Cause.findErrorOption(exit.cause)
      return err._tag === "Some" ? { err: err.value } : { die: true }
    }
    const bytesSource = (spec) => {
      let s = S.fromIterable(spec.chunks.map(U8)).pipe(S.rechunk(1))
      if (spec.fail) s = S.concat(s, S.fail(spec.fail))
      return s
    }
    // A string chunk may be given as { units: [...] } (UTF-16 code units) so
    // lone surrogates can be recorded: MoonBit's JSON parser rejects lone-surrogate escapes.
    const strChunk = (c) => typeof c === "string" ? c : String.fromCharCode(...c.units)
    const stringChunksSource = (spec) => {
      let s = S.fromIterable(spec.chunks.map(strChunk)).pipe(S.rechunk(1))
      if (spec.fail) s = S.concat(s, S.fail(spec.fail))
      return s
    }
    const chunkListSource = (spec) => {
      let s = S.fromArrays(...spec.chunks.map((c) => c.slice()))
      if (spec.chunks.length === 0) s = S.empty
      if (spec.fail) s = S.concat(s, S.fail(spec.fail))
      return s
    }
    const collectChunks = async (stream) => {
      const chunks = []
      const exit = await Effect.runPromise(Effect.exit(S.runForEach(S.chunks(stream), (c) => Effect.sync(() => { chunks.push(Array.from(c)) }))))
      return exitJson(exit, () => chunks)
    }
    const channelBytesSource = (spec) => {
      let c = Channel.fromIterableArray(spec.chunks.map(U8))
      if (spec.fail) c = Channel.concat(c, Channel.fail(spec.fail))
      return c
    }
    const channelStringsSource = (spec) => {
      let c = Channel.fromIterableArray(spec.chunks.map(strChunk))
      if (spec.fail) c = Channel.concat(c, Channel.fail(spec.fail))
      return c
    }
    const runW21 = async (spec) => {
      switch (spec.kind) {
        case "encodeText": {
          const exit = await Effect.runPromise(Effect.exit(S.runCollect(S.encodeText(stringChunksSource(spec)))))
          return exitJson(exit, bytesList)
        }
        case "decodeText": {
          const exit = await Effect.runPromise(Effect.exit(S.runCollect(S.decodeText(bytesSource(spec)))))
          return exitJson(exit, stringsOf)
        }
        case "decodeTextChunks": {
          return await collectChunks(S.decodeText(bytesSource(spec)))
        }
        case "roundtripText": {
          const exit = await Effect.runPromise(Effect.exit(S.runCollect(S.decodeText(S.encodeText(stringChunksSource(spec))))))
          return exitJson(exit, stringsOf)
        }
        case "channelEncodeText": {
          const ch = Channel.pipeTo(channelStringsSource(spec), Channel.encodeText())
          const exit = await Effect.runPromise(Effect.exit(Channel.runCollect(ch)))
          return exitJson(exit, (chunks) => bytesList(chunks.flat()))
        }
        case "channelDecodeText": {
          const ch = Channel.pipeTo(channelBytesSource(spec), Channel.decodeText())
          const exit = await Effect.runPromise(Effect.exit(Channel.runCollect(ch)))
          return exitJson(exit, (chunks) => stringsOf(chunks.flat()))
        }
        case "channelSplitLines": {
          const ch = Channel.pipeTo(channelStringsSource(spec), Channel.splitLines())
          const exit = await Effect.runPromise(Effect.exit(Channel.runCollect(ch)))
          return exitJson(exit, (chunks) => stringsOf(chunks.flat()))
        }
        case "splitLines": {
          const exit = await Effect.runPromise(Effect.exit(S.runCollect(S.splitLines(stringChunksSource(spec)))))
          return exitJson(exit, stringsOf)
        }
        case "rechunkChunks":
          return await collectChunks(S.rechunk(chunkListSource(spec), spec.n))
        case "grouped": {
          const exit = await Effect.runPromise(Effect.exit(S.runCollect(S.grouped(chunkListSource(spec), spec.n))))
          return exitJson(exit, (vs) => vs.map((g) => Array.from(g)))
        }
        case "chunks":
          return await collectChunks(chunkListSource(spec))
        case "mapArray": {
          const f = (arr) => {
            switch (spec.f) {
              case "double": return arr.map((x) => x * 2)
              case "even": return arr.filter((x) => x % 2 === 0)
              case "dropAll": return []
              case "len": return arr.length === 0 ? [] : [arr.length]
              case "reverse": return [...arr].reverse()
              case "sum": return [arr.reduce((a, b) => a + b, 0)]
              default: throw new Error("unknown mapArray f " + spec.f)
            }
          }
          return await collectChunks(S.mapArray(chunkListSource(spec), f))
        }
        case "broadcast": {
          return await Effect.runPromise(Effect.scoped(Effect.gen(function* () {
            let src = S.fromIterable(spec.xs)
            if (spec.fail) src = S.concat(src, S.fail(spec.fail))
            const b = yield* S.broadcast(src, { capacity: spec.cap ?? 16 })
            const exits = yield* Effect.all(Array.from({ length: spec.n }, () => Effect.exit(S.runCollect(b))), { concurrency: "unbounded" })
            return exits.map((ex) => exitJson(ex, (vs) => Array.from(vs)))
          })))
        }
        case "fromQueue": {
          const q = await Effect.runPromise(Queue.bounded(64))
          for (const x of spec.xs) await Effect.runPromise(Queue.offer(q, x))
          if (spec.fail) await Effect.runPromise(Queue.fail(q, spec.fail))
          else if (!spec.open) await Effect.runPromise(Queue.end(q))
          const s = spec.open ? S.take(S.fromQueue(q), spec.xs.length) : S.fromQueue(q)
          const exit = await Effect.runPromise(Effect.exit(S.runCollect(s)))
          return exitJson(exit, (vs) => Array.from(vs))
        }
        case "toQueue": {
          const q = await Effect.runPromise(Queue.unbounded())
          let src = S.fromIterable(spec.xs)
          if (spec.fail) src = S.concat(src, S.fail(spec.fail))
          const exit = await Effect.runPromise(Effect.scoped(Effect.exit(S.runIntoQueue(src, q))))
          const items = []
          let end = null
          for (;;) {
            const ex = await Effect.runPromise(Effect.exit(Queue.take(q)))
            if (Exit.isSuccess(ex)) { items.push(ex.value); continue }
            const done = ex.cause.reasons.find((r) => r._tag === "Fail" && Cause.isDone(r.error))
            if (done) { end = "done"; break }
            const err = Cause.findErrorOption(ex.cause)
            end = err._tag === "Some" ? { err: err.value } : { die: true }
            break
          }
          return { run: exitJson(exit, () => null), items, end }
        }
        case "fromPubSub": {
          const ps = await Effect.runPromise(PubSub.unbounded({ replay: 64 }))
          for (const x of spec.xs) await Effect.runPromise(PubSub.publish(ps, x))
          const exit = await Effect.runPromise(Effect.scoped(Effect.exit(S.runCollect(S.take(S.fromPubSub(ps), spec.xs.length)))))
          return exitJson(exit, (vs) => Array.from(vs))
        }
        default:
          throw new Error("unknown w21 kind " + spec.kind)
      }
    }
    const addW21 = async (id, spec) => {
      out.push({ id: "w21/" + id, op: "w21", in: spec, out: await runW21(spec) })
    }
    const enc = (s) => Array.from(new TextEncoder().encode(s))
    // encodeText / decodeText / Channel codecs
    await addW21("encode/ascii", { kind: "encodeText", chunks: ["Hello", " ", "World"] })
    await addW21("encode/multibyte", { kind: "encodeText", chunks: ["héllo", "世界", "🎉"] })
    await addW21("encode/empty-strings", { kind: "encodeText", chunks: ["", "a", ""] })
    await addW21("encode/empty", { kind: "encodeText", chunks: [] })
    await addW21("encode/lone-surrogate", { kind: "encodeText", chunks: [{ units: [0xd800, 0x78] }] })
    await addW21("decode/ascii", { kind: "decodeText", chunks: [enc("hello")] })
    await addW21("decode/multibyte-split-2", { kind: "decodeText", chunks: [[0xc3], [0xa9, 0x21]] })
    await addW21("decode/multibyte-split-3", { kind: "decodeText", chunks: [[0xe4, 0xb8], [0x96], [0xe7, 0x95, 0x8c]] })
    await addW21("decode/multibyte-split-4", { kind: "decodeText", chunks: [[0xf0, 0x9f], [0x8e], [0x89, 0x21]] })
    await addW21("decode/byte-by-byte", { kind: "decodeText", chunks: enc("aé世🎉b").map((b) => [b]) })
    await addW21("decode/bom", { kind: "decodeText", chunks: [[0xef, 0xbb, 0xbf, 0x61]] })
    await addW21("decode/bom-split", { kind: "decodeText", chunks: [[0xef], [0xbb], [0xbf, 0x61, 0x62]] })
    await addW21("decode/bom-split-2-1", { kind: "decodeText", chunks: [[0xef, 0xbb], [0xbf], [0x63]] })
    await addW21("decode/bom-only", { kind: "decodeText", chunks: [[0xef, 0xbb, 0xbf]] })
    await addW21("decode/bom-mid", { kind: "decodeText", chunks: [[0x61], [0xef, 0xbb, 0xbf, 0x62]] })
    await addW21("decode/truncated-bom-1", { kind: "decodeText", chunks: [[0xef]] })
    await addW21("decode/truncated-bom-2", { kind: "decodeText", chunks: [[0xef], [0xbb]] })
    await addW21("decode/partial-bom-then-ascii", { kind: "decodeText", chunks: [[0xef, 0xbb, 0x41]] })
    await addW21("decode/invalid-byte", { kind: "decodeText", chunks: [[0x61, 0xff, 0x62]] })
    await addW21("decode/invalid-continuation", { kind: "decodeText", chunks: [[0xc3, 0x28, 0x63]] })
    await addW21("decode/overlong", { kind: "decodeText", chunks: [[0xc0, 0xaf, 0xe0, 0x80, 0xaf]] })
    await addW21("decode/surrogate", { kind: "decodeText", chunks: [[0xed, 0xa0, 0x80]] })
    await addW21("decode/truncated-seq-end", { kind: "decodeText", chunks: [[0x61, 0xe4, 0xb8]] })
    await addW21("decode/truncated-seq-then-ascii", { kind: "decodeText", chunks: [[0xe4], [0x62]] })
    await addW21("decode/empty-chunks", { kind: "decodeText", chunks: [[], enc("ab"), [], [0xc3], [], [0xa9]] })
    await addW21("decode/empty", { kind: "decodeText", chunks: [] })
    await addW21("decode/chunks-shape", { kind: "decodeTextChunks", chunks: [[0xef], [0xbb, 0xbf], [], [0x61, 0xc3], [0xa9]] })
    await addW21("decode/fail-after", { kind: "decodeText", chunks: [[0x61, 0xc3], [0xa9]], fail: "boom" })
    await addW21("roundtrip/multibyte", { kind: "roundtripText", chunks: ["aé", "世界", "🎉!"] })
    await addW21("channel/encode", { kind: "channelEncodeText", chunks: ["héllo", "", "🎉"] })
    await addW21("channel/decode-split", { kind: "channelDecodeText", chunks: [[0xf0, 0x9f], [0x8e, 0x89], [0xef], [0xbb]] })
    await addW21("channel/decode-bom-invalid", { kind: "channelDecodeText", chunks: [[0xef, 0xbb, 0xbf], [0xff, 0x61], [0xe4, 0xb8]] })
    await addW21("channel/decode-empty-chunks", { kind: "channelDecodeText", chunks: [[], [0x62], []] })
    await addW21("channel/decode-fail-after", { kind: "channelDecodeText", chunks: [[0x61]], fail: "up" })
    // splitLines
    await addW21("lines/lf", { kind: "splitLines", chunks: ["a\nb\nc"] })
    await addW21("lines/crlf", { kind: "splitLines", chunks: ["a\r\nb\r\nc"] })
    await addW21("lines/bare-cr", { kind: "splitLines", chunks: ["a\rb\rc"] })
    await addW21("lines/mixed", { kind: "splitLines", chunks: ["a\rb\nc\r\nd"] })
    await addW21("lines/crlf-split", { kind: "splitLines", chunks: ["a\r", "\nb\r", "\nc"] })
    await addW21("lines/cr-split-not-lf", { kind: "splitLines", chunks: ["a\r", "b\r", "\r\nc"] })
    await addW21("lines/cr-then-empty-then-lf", { kind: "splitLines", chunks: ["a\r", "", "\nb"] })
    await addW21("lines/trailing-cr", { kind: "splitLines", chunks: ["a\rb\r"] })
    await addW21("lines/trailing-lf", { kind: "splitLines", chunks: ["a\nb\n"] })
    await addW21("lines/trailing-crlf", { kind: "splitLines", chunks: ["a\r\n"] })
    await addW21("lines/only-breaks", { kind: "splitLines", chunks: ["\r\n\r\n"] })
    await addW21("lines/empty-chunks", { kind: "splitLines", chunks: ["", "a\n", "", "b", ""] })
    await addW21("lines/empty", { kind: "splitLines", chunks: [] })
    await addW21("lines/fail-after", { kind: "splitLines", chunks: ["a\nb"], fail: "boom" })
    await addW21("channel/lines-crlf-split", { kind: "channelSplitLines", chunks: ["x\r", "\ny\r", "z"] })
    await addW21("channel/lines-bare-cr-trailing", { kind: "channelSplitLines", chunks: ["p\rq\r"] })
    await addW21("channel/lines-empty-chunks", { kind: "channelSplitLines", chunks: ["", "\n", "", "m"] })
    await addW21("channel/lines-fail-after", { kind: "channelSplitLines", chunks: ["a\nb"], fail: "up" })
    // chunking & grouping
    await addW21("rechunk/3to2", { kind: "rechunkChunks", chunks: [[1, 2, 3], [4, 5, 6], [7]], n: 2 })
    await addW21("rechunk/1to4", { kind: "rechunkChunks", chunks: [[1], [2], [3], [4], [5]], n: 4 })
    await addW21("rechunk/big-to-small", { kind: "rechunkChunks", chunks: [[1, 2, 3, 4, 5, 6, 7]], n: 3 })
    await addW21("rechunk/empty", { kind: "rechunkChunks", chunks: [], n: 3 })
    await addW21("rechunk/fail", { kind: "rechunkChunks", chunks: [[1, 2, 3], [4]], n: 2, fail: "boom" })
    await addW21("grouped/across", { kind: "grouped", chunks: [[1, 2, 3], [4, 5], [6, 7, 8]], n: 4 })
    await addW21("grouped/1", { kind: "grouped", chunks: [[1, 2], [3]], n: 1 })
    await addW21("grouped/exact", { kind: "grouped", chunks: [[1, 2], [3, 4]], n: 2 })
    await addW21("grouped/empty", { kind: "grouped", chunks: [], n: 2 })
    await addW21("chunks/preserve", { kind: "chunks", chunks: [[1, 2], [3], [4, 5, 6]] })
    await addW21("chunks/empty", { kind: "chunks", chunks: [] })
    await addW21("mapArray/double", { kind: "mapArray", chunks: [[1, 2], [3]], f: "double" })
    await addW21("mapArray/even-empty-out", { kind: "mapArray", chunks: [[1, 3], [2, 4], [5]], f: "even" })
    await addW21("mapArray/dropAll", { kind: "mapArray", chunks: [[1, 2], [3]], f: "dropAll" })
    await addW21("mapArray/len", { kind: "mapArray", chunks: [[1, 2, 3], [4]], f: "len" })
    await addW21("mapArray/reverse", { kind: "mapArray", chunks: [[1, 2, 3], [4, 5]], f: "reverse" })
    await addW21("mapArray/sum-fail", { kind: "mapArray", chunks: [[1, 2], [3]], f: "sum", fail: "boom" })
    // broadcast & bridges
    await addW21("broadcast/two", { kind: "broadcast", xs: [1, 2, 3, 4, 5], n: 2 })
    await addW21("broadcast/three-small-buffer", { kind: "broadcast", xs: [1, 2, 3, 4, 5, 6, 7], n: 3, cap: 2 })
    await addW21("broadcast/empty", { kind: "broadcast", xs: [], n: 2 })
    await addW21("broadcast/fail", { kind: "broadcast", xs: [1, 2], n: 2, fail: "boom" })
    await addW21("fromQueue/ended", { kind: "fromQueue", xs: [1, 2, 3] })
    await addW21("fromQueue/empty-ended", { kind: "fromQueue", xs: [] })
    await addW21("fromQueue/failed", { kind: "fromQueue", xs: [4, 5], fail: "qfail" })
    await addW21("fromQueue/open-take", { kind: "fromQueue", xs: [7, 8, 9], open: true })
    await addW21("toQueue/ok", { kind: "toQueue", xs: [1, 2, 3] })
    await addW21("toQueue/empty", { kind: "toQueue", xs: [] })
    await addW21("toQueue/fail", { kind: "toQueue", xs: [1, 2], fail: "boom" })
    await addW21("fromPubSub/take", { kind: "fromPubSub", xs: [1, 2, 3] })
    await addW21("fromPubSub/empty-take0", { kind: "fromPubSub", xs: [] })


    // ---- Wave 25: deeper pipelines (existing interpreter) ------------------
    // Source given as explicit chunks (S.fromArrays), so operators are checked
    // against uneven chunk boundaries, single-element chunks and empty chunks.
    const chunkListOps = [
      { t: "take", n: 1 }, { t: "take", n: 3 }, { t: "take", n: 4 }, { t: "take", n: 7 },
      { t: "drop", n: 1 }, { t: "drop", n: 3 }, { t: "drop", n: 4 }, { t: "drop", n: 11 },
      { t: "takeWhile", k: 6 }, { t: "dropWhile", k: 6 }, { t: "takeUntil", k: 7 }, { t: "dropUntil", k: 7 },
      { t: "takeRight", n: 2 }, { t: "dropRight", n: 2 }, { t: "takeRight", n: 5 },
      { t: "grouped", n: 2 }, { t: "grouped", n: 3 }, { t: "grouped", n: 5 },
      { t: "sliding", n: 3, step: 1 }, { t: "sliding", n: 2, step: 3 }, { t: "sliding", n: 4, step: 2 },
      { t: "scan", init: 0 }, { t: "mapAccum", init: 1 }, { t: "intersperse", sep: 0 },
      { t: "changes" }, { t: "rechunk", n: 3 }, { t: "zipWithIndex" }, { t: "zipWithNext" },
      { t: "zipWithPrevious" }, { t: "flatMap", k: 2 }, { t: "split", k: 3 }, { t: "groupAdjacentBy", k: 2 },
      { t: "filter", mod: 2, rem: 0 }, { t: "intersperseAffixes", start: -1, middle: 0, end: -2 }
    ]
    const chunkLists = [
      ["chunked", [[1, 2, 3], [4], [5, 6, 7, 8], [], [9, 10]]],
      ["chunkedDup", [[1, 1], [1, 2, 2], [2], [3, 3, 3]]],
      ["chunkedEmpty", [[], []]]
    ]
    for (const [name, chunks] of chunkLists) {
      for (const o of chunkListOps) {
        await add("w25|" + name + "|" + JSON.stringify(o), { src: { t: "chunkList", chunks }, ops: [o] })
      }
    }
    // Failures in the other operand of binary operators, and failures followed
    // by structural operators or recovery.
    const failRight = { t: "failAfter", xs: [7, 8], chunk: 1, e: "right" }
    const failRightEmpty = { t: "fail", e: "right" }
    for (const other of [failRight, failRightEmpty]) {
      for (const t of ["zip", "zipWith", "zipLeft", "zipRight", "concat", "interleave", "cross"]) {
        for (const [name, input] of [["ten-c3", arr(base, 3)], ["empty", arr([])], ["one", arr([7])]]) {
          await add("w25|failRight|" + t + "|" + name + "|" + JSON.stringify(other), { src: input, ops: [{ t, other }] })
        }
      }
      await add("w25|failRight|merge|" + JSON.stringify(other), { src: arr([1, 2, 3], 2), ops: [{ t: "merge", other }], sorted: true })
    }
    const failingChunked = { t: "failAfter", xs: [1, 2, 3, 4, 5, 6], chunk: 64, e: "boom" }
    for (const ops of [
      [{ t: "grouped", n: 4 }], [{ t: "sliding", n: 2, step: 1 }], [{ t: "mapAccum", init: 0 }],
      [{ t: "drop", n: 2 }, { t: "catchAll", xs: [-1] }], [{ t: "drop", n: 6 }, { t: "catchAll", xs: [-1] }],
      [{ t: "drop", n: 7 }, { t: "catchAll", xs: [-1] }], [{ t: "filter", mod: 2, rem: 1 }, { t: "result" }],
      [{ t: "take", n: 6 }, { t: "catchAll", xs: [-1] }], [{ t: "takeRight", n: 6 }, { t: "orElseSucceed", v: -1 }],
      [{ t: "dropRight", n: 1 }, { t: "catchAll", xs: [-1] }], [{ t: "changes" }, { t: "ignore" }],
      [{ t: "flatMap", k: 2 }, { t: "catchAll", xs: [-1] }], [{ t: "scan", init: 0 }, { t: "result" }],
      [{ t: "intersperse", sep: 0 }, { t: "catchIf", e: "boom", xs: [-2] }],
      [{ t: "zipWithIndex" }, { t: "catchAll", xs: [[-1, -1]] }],
      [{ t: "rechunk", n: 2 }, { t: "grouped", n: 3 }, { t: "catchAll", xs: [[-1]] }],
      [{ t: "repeat", n: 1 }, { t: "catchAll", xs: [-1] }], [{ t: "retry", n: 2 }, { t: "take", n: 20 }],
      [{ t: "mapEffectFail", k: 3 }, { t: "grouped", n: 2 }, { t: "catchAll", xs: [[-1]] }],
      [{ t: "mapEffectFail", k: 3 }, { t: "sliding", n: 2, step: 1 }, { t: "result" }],
      [{ t: "scanEffectFail", init: 0, k: 2 }, { t: "drop", n: 1 }, { t: "orElseSucceed", v: -1 }],
      [{ t: "mapAccumEffectFail", k: 5 }, { t: "takeRight", n: 3 }, { t: "ignore" }]
    ]) {
      await add("w25|failChunked|" + JSON.stringify(ops), { src: failingChunked, ops })
    }
    // Composed structural operators.
    for (const [name, input] of inputs) {
      for (const ops of [
        [{ t: "grouped", n: 2 }, { t: "sliding", n: 2, step: 1 }],
        [{ t: "grouped", n: 3 }, { t: "zipWithIndex" }],
        [{ t: "sliding", n: 2, step: 1 }, { t: "changes" }],
        [{ t: "scan", init: 0 }, { t: "grouped", n: 2 }],
        [{ t: "mapAccum", init: 0 }, { t: "sliding", n: 2, step: 2 }],
        [{ t: "zipWithPreviousAndNext" }, { t: "take", n: 3 }],
        [{ t: "split", k: 2 }, { t: "grouped", n: 2 }],
        [{ t: "intersperse", sep: 0 }, { t: "split", k: 1 }],
        [{ t: "rechunk", n: 3 }, { t: "sliding", n: 3, step: 3 }],
        [{ t: "drop", n: 2 }, { t: "takeRight", n: 3 }, { t: "dropRight", n: 1 }],
        [{ t: "prepend", v: 5 }, { t: "changes" }, { t: "zipWithPrevious" }],
        [{ t: "groupAdjacentBy", k: 2 }, { t: "zipWithNext" }]
      ]) {
        await add("w25|composed|" + name + "|" + JSON.stringify(ops), { src: input, ops })
      }
    }
    // Second random batch, with occasional failing sources and sinks.
    const r25 = rng(25)
    const pick25 = (xs) => xs[Math.floor(r25() * xs.length)]
    const int25 = (lo, hi) => lo + Math.floor(r25() * (hi - lo + 1))
    const scalar25 = () => pick25([
      () => ({ t: "map", mul: int25(-2, 3), add: int25(-3, 3) }), () => ({ t: "filter", mod: int25(2, 4), rem: int25(0, 1) }),
      () => ({ t: "take", n: int25(0, 8) }), () => ({ t: "drop", n: int25(0, 5) }), () => ({ t: "takeRight", n: int25(0, 6) }),
      () => ({ t: "dropRight", n: int25(0, 4) }), () => ({ t: "takeWhile", k: int25(-2, 8) }), () => ({ t: "dropWhile", k: int25(-2, 8) }),
      () => ({ t: "takeUntil", k: int25(-2, 8) }), () => ({ t: "dropUntil", k: int25(-2, 8) }), () => ({ t: "scan", init: int25(0, 3) }),
      () => ({ t: "intersperse", sep: 0 }), () => ({ t: "concat", other: arr([int25(0, 9), int25(0, 9)], int25(1, 2)) }),
      () => ({ t: "prepend", v: int25(0, 9) }), () => ({ t: "flatMap", k: int25(0, 3) }), () => ({ t: "changes" }),
      () => ({ t: "changesWith", k: int25(2, 3) }), () => ({ t: "rechunk", n: int25(1, 4) }),
      () => ({ t: "interleave", other: arr([50, 60, 70], int25(1, 3)) }),
      () => ({ t: "zipWith", other: arr([1, 2, 3, 4, 5, 6], int25(1, 4)) }), () => ({ t: "repeat", n: int25(0, 2) }),
      () => ({ t: "zipLeft", other: arr([9, 9, 9], int25(1, 3)) }), () => ({ t: "zipRight", other: arr([4, 5, 6, 7], int25(1, 2)) }),
      () => ({ t: "filterMap", mod: int25(2, 3), rem: 0 })
    ])()
    const structural25 = () => pick25([
      () => ({ t: "grouped", n: int25(1, 4) }), () => ({ t: "sliding", n: int25(1, 4), step: int25(1, 3) }),
      () => ({ t: "zipWithIndex" }), () => ({ t: "zipWithPreviousAndNext" }), () => ({ t: "zipWithPrevious" }),
      () => ({ t: "split", k: int25(2, 4) }), () => ({ t: "groupAdjacentBy", k: int25(1, 3) }),
      () => ({ t: "mapAccum", init: 0 }), () => ({ t: "cross", other: arr([1, 2], 1) })
    ])()
    for (let i = 0; i < 90; i++) {
      const xs = Array.from({ length: int25(0, 10) }, () => int25(-3, 9))
      const ops = Array.from({ length: int25(1, 4) }, scalar25)
      if (r25() < 0.5) ops.push(structural25())
      const failing = r25() < 0.25
      const srcSpec = failing ? { t: "failAfter", xs, chunk: int25(1, 4), e: "boom" } : arr(xs, int25(1, 4))
      if (failing && r25() < 0.6) ops.push(pick25([() => ({ t: "catchAll", xs: [-1] }), () => ({ t: "result" }), () => ({ t: "orElseSucceed", v: -1 })])())
      await add("w25|random/" + i, { src: srcSpec, ops })
    }
    return out
  }
}