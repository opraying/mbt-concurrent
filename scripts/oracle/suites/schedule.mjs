// Schedule: delay sequences, typed outputs, and step metadata of constructors
// and combinators, stepped with an explicit clock (TestClock style: now
// advances by each delay plus a per-step work time). MoonBit schedules carry
// whole-millisecond Int64 delays, so every Effect schedule node is wrapped in
// a modifyDelay that floors its delay to a whole millisecond: combinators are
// then compared at equal precision (Effect would otherwise carry
// sub-millisecond fractions between stages), and the clock advances by the same
// whole-millisecond delays on both sides.
// Jitter draws come from a SplitMix64 stream identical to @Concurrent.SimRng.
import { attempt } from "../lib.mjs"

const MASK = (1n << 64n) - 1n
export function splitmix(seed) {
  let state = BigInt.asUintN(64, BigInt(seed))
  return () => {
    state = (state + 0x9e3779b97f4a7c15n) & MASK
    let z = state
    z = ((z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n) & MASK
    z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & MASK
    z = z ^ (z >> 31n)
    return Number(z >> 11n) / 9007199254740992
  }
}

export const suite = {
  name: "schedule",
  pkg: "Schedule",
  async cases({ load, rng }) {
    const S = await load("Schedule")
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Clock = await load("Clock")
    const D = await load("Duration")
    const Random = await load("Random")
    const Result = await load("Result")

    const normOut = (v) => {
      if (v === undefined || v === null) return null
      if (D.isDuration(v)) return Math.floor(D.toMillis(v))
      if (Result.isResult(v)) {
        return Result.isSuccess(v)
          ? { ok: normOut(v.success) }
          : { err: normOut(v.failure) }
      }
      return v
    }

    const evalPred = (pred, meta) => {
      const n = normOut(meta.output)
      const outNum = typeof n === "number" ? n : 0
      const durMs = Math.floor(D.toMillis(meta.duration))
      switch (pred.p) {
        case "inputLt": return meta.input < pred.v
        case "inputLe": return meta.input <= pred.v
        case "inputNe": return meta.input !== pred.v
        case "outputLt": return outNum < pred.v
        case "outputLe": return outNum <= pred.v
        case "attemptLe": return meta.attempt <= pred.v
        case "elapsedLt": return meta.elapsed < pred.v
        case "elapsedLe": return meta.elapsed <= pred.v
        case "elapsedSincePrevLt": return meta.elapsedSincePrevious < pred.v
        case "delayLt": return durMs < pred.v
        case "delayLe": return durMs <= pred.v
        default: throw new Error("unknown pred " + pred.p)
      }
    }

    const floorMs = (sched) =>
      S.modifyDelay(sched, ({ duration }) => Effect.succeed(D.millis(Math.floor(D.toMillis(duration)))))
    const build = (s) => floorMs(buildNode(s))
    const buildNode = (s) => {
      switch (s.t) {
        case "exponential": return S.exponential(D.millis(s.base), s.factor)
        case "fibonacci": return S.fibonacci(D.millis(s.base))
        case "spaced": return S.spaced(D.millis(s.d))
        case "fixed": return S.fixed(D.millis(s.d))
        case "windowed": return S.windowed(D.millis(s.d))
        case "recurs": return S.recurs(s.n)
        case "forever": return S.forever
        case "once": return S.once
        case "duration": return S.duration(D.millis(s.d))
        case "during": return S.during(D.millis(s.d))
        case "upToTimes": return S.upTo(build(s.s), { times: s.n })
        case "upToDuration": return S.upTo(build(s.s), { duration: D.millis(s.d) })
        case "max": return S.max(s.of.map(build))
        case "min": return S.min(s.of.map(build))
        case "concat": return S.concat(build(s.a), build(s.b))
        case "concatResult": return S.concatResult(build(s.a), build(s.b))
        case "passthrough": return S.passthrough(build(s.s))
        case "mapAdd": return S.map(build(s.s), ({ output }) => {
          const n = normOut(output)
          return Effect.succeed((typeof n === "number" ? n : 0) + s.k)
        })
        case "mapMul": return S.map(build(s.s), ({ output }) => {
          const n = normOut(output)
          return Effect.succeed((typeof n === "number" ? n : 0) * s.k)
        })
        case "while": return S.while(build(s.s), (meta) => Effect.succeed(evalPred(s.pred, meta)))
        case "addDelay": return S.addDelay(build(s.s), () => Effect.succeed(D.millis(s.ms)))
        case "addDelayFromOut": return S.addDelay(build(s.s), ({ output }) => {
          const n = normOut(output)
          return Effect.succeed(D.millis((typeof n === "number" ? n : 0) * s.mul + s.add))
        })
        case "modifyDelay": return S.modifyDelay(build(s.s), ({ duration }) => Effect.succeed(D.times(duration, s.mul)))
        case "modifyDelayMeta": return S.modifyDelay(build(s.s), (meta) => {
          const cur = Math.floor(D.toMillis(meta.duration))
          if (s.mode === "cap") return Effect.succeed(D.millis(Math.min(cur, s.v)))
          if (s.mode === "floor") return Effect.succeed(D.millis(Math.max(cur, s.v)))
          if (s.mode === "addAttempt") return Effect.succeed(D.millis(cur + meta.attempt * s.v))
          if (s.mode === "addElapsed") return Effect.succeed(D.millis(cur + Math.floor(meta.elapsed / s.v)))
          throw new Error("unknown modifyDelayMeta mode " + s.mode)
        })
        case "jittered": return S.jittered(build(s.s))
        case "cron": return S.cron(s.expr, "UTC")
        default: throw new Error("unknown schedule " + s.t)
      }
    }

    const run = (spec, steps, work, start, seed) => {
      const next = splitmix(seed)
      const random = { nextDoubleUnsafe: next, nextIntUnsafe: () => Math.floor(next() * 2 ** 53) }
      const program = Effect.gen(function*() {
        const step = yield* S.toStep(build(spec))
        const delays = []
        let now = start
        for (let i = 0; i < steps; i++) {
          const exit = yield* Effect.exit(step(now, i))
          if (Exit.isFailure(exit)) {
            delays.push("done")
            break
          }
          const ms = Math.floor(D.toMillis(exit.value[1]))
          delays.push(ms)
          now += ms + work[i % work.length]
        }
        return delays
      })
      return Effect.runSync(Effect.provideService(program, Random.Random, random))
    }

    const runSteps = (spec, inputs, work, start, seed) => {
      const next = splitmix(seed)
      const random = { nextDoubleUnsafe: next, nextIntUnsafe: () => Math.floor(next() * 2 ** 53) }
      const program = Effect.gen(function*() {
        const step = yield* S.toStep(build(spec))
        const res = []
        let now = start
        for (let i = 0; i < inputs.length; i++) {
          const exit = yield* Effect.exit(step(now, inputs[i]))
          if (Exit.isFailure(exit)) {
            const err = Cause.findErrorOption(exit.cause)
            const val = err._tag === "Some" ? err.value?.value : null
            res.push({ done: true, out: normOut(val) })
            break
          }
          const [o, dur] = exit.value
          const ms = Math.floor(D.toMillis(dur))
          res.push({ out: normOut(o), ms })
          now += ms + work[i % work.length]
        }
        return res
      })
      return Effect.runSync(Effect.provideService(program, Random.Random, random))
    }

    const runMetadata = (spec, inputs, work, start, seed) => {
      const next = splitmix(seed)
      const random = { nextDoubleUnsafe: next, nextIntUnsafe: () => Math.floor(next() * 2 ** 53) }
      let now = start
      const clock = {
        currentTimeMillis: Effect.sync(() => now),
        currentTimeMillisUnsafe: () => now,
        currentTimeNanos: Effect.sync(() => BigInt(now) * 1000000n),
        currentTimeNanosUnsafe: () => BigInt(now) * 1000000n,
        sleep: () => Effect.void,
      }
      const program = Effect.gen(function*() {
        const step = yield* S.toStepWithMetadata(build(spec))
        const res = []
        for (let i = 0; i < inputs.length; i++) {
          const exit = yield* Effect.exit(step(inputs[i]))
          if (Exit.isFailure(exit)) {
            const err = Cause.findErrorOption(exit.cause)
            const val = err._tag === "Some" ? err.value?.value : null
            res.push({ done: true, out: normOut(val) })
            break
          }
          const m = exit.value
          const ms = Math.floor(D.toMillis(m.duration))
          res.push({
            attempt: m.attempt,
            start: m.start,
            now: m.now,
            elapsed: m.elapsed,
            elapsedSincePrevious: m.elapsedSincePrevious,
            ms,
            out: normOut(m.output),
            input: m.input,
          })
          now += ms + work[i % work.length]
        }
        return res
      })
      return Effect.runSync(
        Effect.provideService(
          Effect.provideService(program, Random.Random, random),
          Clock.Clock,
          clock,
        ),
      )
    }

    const out = []
    const add = (id, spec, opts = {}) => {
      const input = { s: spec, steps: opts.steps ?? 12, work: opts.work ?? [0], start: opts.start ?? 0, seed: opts.seed ?? 1 }
      out.push({ id, op: "delays", in: input, out: attempt(() => run(spec, input.steps, input.work, input.start, input.seed)) })
    }
    const addSteps = (id, spec, opts = {}) => {
      const inputs = opts.inputs ?? Array.from({ length: opts.steps ?? 8 }, (_, i) => i)
      const input = { s: spec, inputs, work: opts.work ?? [0], start: opts.start ?? 0, seed: opts.seed ?? 1 }
      out.push({ id, op: "steps", in: input, out: attempt(() => runSteps(spec, input.inputs, input.work, input.start, input.seed)) })
    }
    const addMeta = (id, spec, opts = {}) => {
      const inputs = opts.inputs ?? Array.from({ length: opts.steps ?? 6 }, (_, i) => i * 10)
      const input = { s: spec, inputs, work: opts.work ?? [0], start: opts.start ?? 1000, seed: opts.seed ?? 1 }
      out.push({ id, op: "metadata", in: input, out: attempt(() => runMetadata(spec, input.inputs, input.work, input.start, input.seed)) })
    }

    for (const base of [1, 10, 100, 250]) {
      for (const factor of [2, 1.5, 3, 1]) add("exponential/" + base + "x" + factor, { t: "exponential", base, factor })
      add("fibonacci/" + base, { t: "fibonacci", base })
    }
    for (const d of [0, 50, 1000]) add("spaced/" + d, { t: "spaced", d })
    const works = [[0], [10], [150, 0, 40], [999, 1, 0, 2500], [0, 0, 1000]]
    for (const d of [0, 100, 1000]) {
      for (const [i, work] of works.entries()) {
        add("fixed/" + d + "/w" + i, { t: "fixed", d }, { work })
        add("windowed/" + d + "/w" + i, { t: "windowed", d }, { work })
        add("during/" + d + "/w" + i, { t: "max", of: [{ t: "during", d: d * 5 }, { t: "spaced", d: 100 }] }, { work })
        add("upToDuration/" + d + "/w" + i, { t: "upToDuration", s: { t: "spaced", d: 100 }, d: d * 4 }, { work })
      }
    }
    for (const n of [0, 1, 3, 10]) {
      add("recurs/" + n, { t: "recurs", n })
      add("upToTimes/" + n, { t: "upToTimes", s: { t: "exponential", base: 10, factor: 2 }, n })
    }
    add("forever", { t: "forever" })
    add("once", { t: "once" })
    const e100 = { t: "exponential", base: 100, factor: 2 }
    const f10 = { t: "fibonacci", base: 10 }
    const sp300 = { t: "spaced", d: 300 }
    add("max/exp-spaced", { t: "max", of: [e100, sp300] })
    add("max/exp-recurs", { t: "max", of: [e100, { t: "recurs", n: 4 }] })
    add("max/three", { t: "max", of: [f10, sp300, { t: "recurs", n: 7 }] })
    add("min/exp-spaced", { t: "min", of: [e100, sp300] })
    add("min/recurs-recurs", { t: "min", of: [{ t: "recurs", n: 2 }, { t: "upToTimes", s: sp300, n: 5 }] })
    add("min/exp-fib", { t: "min", of: [e100, f10] })
    add("concat/recurs-spaced", { t: "concat", a: { t: "upToTimes", s: e100, n: 3 }, b: sp300 })
    add("concat/once-once", { t: "concat", a: { t: "once" }, b: { t: "upToTimes", s: f10, n: 4 } })
    add("addDelay/spaced", { t: "addDelay", s: sp300, ms: 50 })
    add("addDelay/exp", { t: "addDelay", s: e100, ms: 7 })
    add("modifyDelay/x2", { t: "modifyDelay", s: f10, mul: 2 })
    add("modifyDelay/x0.5", { t: "modifyDelay", s: e100, mul: 0.5 })
    add("modifyDelay/x1.5", { t: "modifyDelay", s: { t: "spaced", d: 333 }, mul: 1.5 })
    for (const seed of [1, 2, 42, 1234567, 0xdeadbeef]) {
      add("jittered/exp/" + seed, { t: "jittered", s: e100 }, { seed })
      add("jittered/spaced/" + seed, { t: "jittered", s: { t: "spaced", d: 1000 } }, { seed })
      add("jittered/fib/" + seed, { t: "jittered", s: f10 }, { seed })
    }
    const r = rng(20241202)
    const pick = (xs) => xs[Math.floor(r() * xs.length)]
    const leaf = () =>
      pick([
        () => ({ t: "exponential", base: pick([1, 5, 20, 100]), factor: pick([2, 1.5, 3]) }),
        () => ({ t: "fibonacci", base: pick([1, 7, 50]) }),
        () => ({ t: "spaced", d: pick([0, 25, 300]) }),
        () => ({ t: "fixed", d: pick([50, 200]) }),
        () => ({ t: "windowed", d: pick([50, 200]) }),
        () => ({ t: "recurs", n: pick([0, 2, 5]) }),
        () => ({ t: "during", d: pick([100, 1000]) }),
        () => ({ t: "once" }),
        () => ({ t: "forever" })
      ])()
    const gen = (depth) => {
      if (depth === 0 || r() < 0.3) return leaf()
      return pick([
        () => ({ t: "max", of: [gen(depth - 1), gen(depth - 1)] }),
        () => ({ t: "min", of: [gen(depth - 1), gen(depth - 1)] }),
        () => ({ t: "concat", a: { t: "upToTimes", s: gen(depth - 1), n: pick([1, 3]) }, b: gen(depth - 1) }),
        () => ({ t: "upToTimes", s: gen(depth - 1), n: pick([0, 1, 4, 8]) }),
        () => ({ t: "upToDuration", s: gen(depth - 1), d: pick([0, 150, 2000]) }),
        () => ({ t: "addDelay", s: gen(depth - 1), ms: pick([1, 30]) }),
        () => ({ t: "modifyDelay", s: gen(depth - 1), mul: pick([0.5, 2, 1.25]) }),
        () => ({ t: "jittered", s: gen(depth - 1) })
      ])()
    }
    for (let i = 0; i < 300; i++) {
      const work = Array.from({ length: 1 + Math.floor(r() * 4) }, () => pick([0, 0, 5, 60, 250, 1500]))
      add("random/" + i, gen(3), { work, seed: i + 1, steps: 16 })
    }
    const jan1 = Date.UTC(2024, 0, 1, 0, 0, 0)
    for (const expr of ["* * * * *", "*/15 * * * *", "0 9 * * 1-5", "30 2 1 * *", "*/10 * * * * *"]) {
      for (const [i, work] of [[0], [7000], [61000, 0]].entries()) {
        add("cron/" + expr + "/w" + i, { t: "cron", expr }, { work, start: jan1 + 12345, steps: 8 })
      }
    }

    // === Wave 24: Edge delays, typed outputs (steps), and toStepWithMetadata (metadata) ===
    for (const base of [0, 5]) {
      for (const factor of [0, 0.5, 2.5]) {
        addSteps("steps/exp-edge/" + base + "x" + factor, { t: "exponential", base, factor }, { steps: 6 })
      }
    }
    addSteps("steps/fib-zero", { t: "fibonacci", base: 0 }, { steps: 6 })
    addSteps("steps/fib-25", { t: "fibonacci", base: 25 }, { steps: 7 })
    for (const n of [-1, 0, 1, 4]) {
      addSteps("steps/recurs/" + n, { t: "recurs", n }, { steps: 6 })
    }
    for (const d of [0, 1, 75]) {
      addSteps("steps/duration/" + d, { t: "duration", d }, { steps: 4 })
      addSteps("steps/spaced/" + d, { t: "spaced", d }, { steps: 5, work: [10, 0] })
      addSteps("steps/fixed/" + d, { t: "fixed", d }, { steps: 6, work: [15, 0, 90] })
      addSteps("steps/windowed/" + d, { t: "windowed", d }, { steps: 6, work: [15, 0, 90] })
      addSteps("steps/during/" + d, { t: "during", d }, { steps: 6, work: [25] })
    }
    addSteps("steps/forever", { t: "forever" }, { steps: 5 })
    addSteps("steps/once", { t: "once" }, { steps: 4 })

    addSteps("steps/passthrough/recurs3", { t: "passthrough", s: { t: "recurs", n: 3 } }, { inputs: [10, 20, 30, 40, 50] })
    addSteps("steps/passthrough/recurs0", { t: "passthrough", s: { t: "recurs", n: 0 } }, { inputs: [99, 100] })
    addSteps("steps/passthrough/exp", { t: "passthrough", s: { t: "upToTimes", s: e100, n: 3 } }, { inputs: [7, 14, 21, 28] })
    addSteps("steps/mapAdd/recurs", { t: "mapAdd", s: { t: "recurs", n: 3 }, k: 10 }, { steps: 5 })
    addSteps("steps/mapMul/fib", { t: "mapMul", s: f10, k: 3 }, { steps: 6 })
    addSteps("steps/mapAdd/duration", { t: "mapAdd", s: { t: "duration", d: 40 }, k: 5 }, { steps: 4 })
    addSteps("steps/concat/recurs2-recurs2", { t: "concat", a: { t: "recurs", n: 2 }, b: { t: "recurs", n: 2 } }, { steps: 7 })
    addSteps("steps/concat/recurs0-spaced", { t: "concat", a: { t: "recurs", n: 0 }, b: { t: "upToTimes", s: { t: "spaced", d: 50 }, n: 3 } }, { steps: 6 })
    addSteps("steps/concat/duration-duration", { t: "concat", a: { t: "duration", d: 20 }, b: { t: "duration", d: 50 } }, { steps: 5 })
    addSteps("steps/concatResult/recurs2-recurs2", { t: "concatResult", a: { t: "recurs", n: 2 }, b: { t: "recurs", n: 2 } }, { steps: 7 })
    addSteps("steps/concatResult/recurs0-recurs2", { t: "concatResult", a: { t: "recurs", n: 0 }, b: { t: "recurs", n: 2 } }, { steps: 5 })
    addSteps("steps/concatResult/exp-fib", { t: "concatResult", a: { t: "upToTimes", s: { t: "exponential", base: 10, factor: 2 }, n: 2 }, b: { t: "upToTimes", s: f10, n: 3 } }, { steps: 8 })
    addSteps("steps/concatResult/once-duration", { t: "concatResult", a: { t: "once" }, b: { t: "duration", d: 30 } }, { steps: 5 })

    addSteps("steps/max/single", { t: "max", of: [e100] }, { steps: 5 })
    addSteps("steps/min/single", { t: "min", of: [e100] }, { steps: 5 })
    addSteps("steps/max/exp-spaced", { t: "max", of: [{ t: "exponential", base: 10, factor: 2 }, { t: "spaced", d: 35 }] }, { steps: 6 })
    addSteps("steps/min/exp-spaced", { t: "min", of: [{ t: "exponential", base: 10, factor: 2 }, { t: "spaced", d: 35 }] }, { steps: 6 })
    addSteps("steps/max/recurs0-forever", { t: "max", of: [{ t: "recurs", n: 0 }, { t: "forever" }] }, { steps: 4 })
    addSteps("steps/min/recurs0-recurs2", { t: "min", of: [{ t: "recurs", n: 0 }, { t: "recurs", n: 2 }] }, { steps: 5 })
    addSteps("steps/max/duration-recurs3", { t: "max", of: [{ t: "duration", d: 80 }, { t: "recurs", n: 3 }] }, { steps: 5 })
    addSteps("steps/min/duration-recurs3", { t: "min", of: [{ t: "duration", d: 80 }, { t: "recurs", n: 3 }] }, { steps: 5 })
    addSteps("steps/max/three-mixed", { t: "max", of: [{ t: "fibonacci", base: 15 }, { t: "spaced", d: 40 }, { t: "recurs", n: 4 }] }, { steps: 7 })
    addSteps("steps/min/three-mixed", { t: "min", of: [{ t: "upToTimes", s: { t: "fibonacci", base: 15 }, n: 2 }, { t: "upToTimes", s: { t: "spaced", d: 40 }, n: 4 }, { t: "duration", d: 10 }] }, { steps: 7 })

    const whileCases = [
      ["inputLt", { p: "inputLt", v: 30 }, [10, 20, 30, 40], [0]],
      ["inputLe", { p: "inputLe", v: 20 }, [10, 20, 30, 40], [0]],
      ["inputNe", { p: "inputNe", v: 20 }, [10, 15, 20, 25], [0]],
      ["outputLt", { p: "outputLt", v: 3 }, [0, 1, 2, 3, 4], [0]],
      ["outputLe", { p: "outputLe", v: 2 }, [0, 1, 2, 3, 4], [0]],
      ["attemptLe", { p: "attemptLe", v: 3 }, [0, 1, 2, 3, 4], [0]],
      ["attemptLe0", { p: "attemptLe", v: 0 }, [0, 1], [0]],
      ["elapsedLt", { p: "elapsedLt", v: 100 }, [0, 1, 2, 3, 4, 5], [20]],
      ["elapsedLe", { p: "elapsedLe", v: 100 }, [0, 1, 2, 3, 4, 5], [20]],
      ["elapsedSincePrevLt", { p: "elapsedSincePrevLt", v: 70 }, [0, 1, 2, 3, 4, 5], [10, 10, 50, 10]],
      ["delayLt", { p: "delayLt", v: 80 }, [0, 1, 2, 3, 4, 5], [0]],
      ["delayLe", { p: "delayLe", v: 40 }, [0, 1, 2, 3, 4, 5], [0]],
    ]
    for (const [label, pred, inputs, work] of whileCases) {
      const base = label.startsWith("delay")
        ? { t: "exponential", base: 10, factor: 2 }
        : { t: "spaced", d: 30 }
      addSteps("steps/while/" + label, { t: "while", s: base, pred }, { inputs, work })
    }
    addSteps("steps/while/passthrough-inputLt", {
      t: "while",
      s: { t: "passthrough", s: { t: "spaced", d: 25 } },
      pred: { p: "outputLt", v: 100 },
    }, { inputs: [10, 50, 100, 150] })
    addSteps("steps/while/concat-after-while", {
      t: "concat",
      a: { t: "while", s: { t: "spaced", d: 20 }, pred: { p: "inputLt", v: 2 } },
      b: { t: "upToTimes", s: { t: "exponential", base: 5, factor: 2 }, n: 2 },
    }, { inputs: [0, 1, 2, 3, 4, 5] })

    addSteps("steps/addDelayFromOut/recurs", { t: "addDelayFromOut", s: { t: "recurs", n: 4 }, mul: 15, add: 5 }, { steps: 6 })
    addSteps("steps/addDelayFromOut/exp", { t: "addDelayFromOut", s: { t: "exponential", base: 10, factor: 2 }, mul: 1, add: 3 }, { steps: 5 })
    for (const [label, mode, v] of [["cap50", "cap", 50], ["floor25", "floor", 25], ["addAttempt10", "addAttempt", 10], ["addElapsed2", "addElapsed", 2]]) {
      addSteps("steps/modifyDelayMeta/" + label, { t: "modifyDelayMeta", s: { t: "exponential", base: 10, factor: 2 }, mode, v }, { steps: 6, work: [5, 15] })
    }

    for (const n of [0, 1, 3]) {
      addSteps("steps/upToTimes/" + n, { t: "upToTimes", s: { t: "fibonacci", base: 10 }, n }, { steps: 6 })
    }
    for (const d of [0, 50, 180]) {
      addSteps("steps/upToDuration/" + d, { t: "upToDuration", s: { t: "spaced", d: 40 }, d }, { steps: 8, work: [15] })
    }

    const leapStart = Date.UTC(2024, 1, 28, 23, 50, 0)
    const yearEnd = Date.UTC(2024, 11, 31, 23, 58, 0)
    const cronEdges = [
      ["leap-day", "0 0 29 2 *", leapStart, [0], 4],
      ["leap-hourly", "0 * 28-29 2 *", leapStart, [0], 6],
      ["year-rollover", "*/2 * * * *", yearEnd, [0], 6],
      ["new-year-day", "0 0 1 1 *", yearEnd, [0], 4],
      ["sec-every-5", "*/5 * * * * *", jan1 + 500, [0, 1200], 6],
      ["sec-range", "10-20/5 * * * * *", jan1, [0], 6],
      ["weekday-sun", "0 12 * * 0", jan1, [0], 5],
      ["month-range", "0 0 1 1-6/2 *", jan1, [0], 5],
      ["multi-list", "5,15,45 * * * *", jan1 + 30000, [10000], 6],
    ]
    for (const [label, expr, start, work, steps] of cronEdges) {
      addSteps("steps/cron/" + label, { t: "cron", expr }, { start, work, steps })
    }

    const metaSpecs = [
      ["spaced50", { t: "spaced", d: 50 }, [10, 25, 0], 1000],
      ["exp10x2", { t: "exponential", base: 10, factor: 2 }, [5, 0, 15], 5000],
      ["fib10", { t: "fibonacci", base: 10 }, [0, 30], 0],
      ["fixed100", { t: "fixed", d: 100 }, [20, 120, 10], 2000],
      ["windowed100", { t: "windowed", d: 100 }, [20, 120, 10], 2000],
      ["recurs3", { t: "recurs", n: 3 }, [15, 35], 100],
      ["recurs0", { t: "recurs", n: 0 }, [10], 100],
      ["once", { t: "once" }, [10], 500],
      ["duration40", { t: "duration", d: 40 }, [10], 500],
      ["during120", { t: "during", d: 120 }, [50], 1000],
      ["passthrough", { t: "passthrough", s: { t: "recurs", n: 3 } }, [7], 1000],
      ["whileAttempt", { t: "while", s: { t: "spaced", d: 25 }, pred: { p: "attemptLe", v: 3 } }, [10], 1000],
      ["whileElapsed", { t: "while", s: { t: "spaced", d: 30 }, pred: { p: "elapsedLt", v: 90 } }, [15], 1000],
      ["concat", { t: "concat", a: { t: "recurs", n: 2 }, b: { t: "spaced", d: 40 } }, [10, 20], 1000],
      ["concatResult", { t: "concatResult", a: { t: "recurs", n: 2 }, b: { t: "recurs", n: 2 } }, [10], 1000],
      ["upToDuration", { t: "upToDuration", s: { t: "spaced", d: 30 }, d: 100 }, [15], 1000],
      ["max", { t: "max", of: [{ t: "exponential", base: 10, factor: 2 }, { t: "spaced", d: 35 }] }, [10], 1000],
      ["min", { t: "min", of: [{ t: "upToTimes", s: { t: "exponential", base: 10, factor: 2 }, n: 2 }, { t: "spaced", d: 35 }] }, [10], 1000],
      ["modifyDelayMeta", { t: "modifyDelayMeta", s: { t: "spaced", d: 20 }, mode: "addAttempt", v: 10 }, [5], 1000],
      ["cron", { t: "cron", expr: "*/15 * * * *" }, [5000], jan1 + 1000],
    ]
    for (const [label, spec, work, start] of metaSpecs) {
      addMeta("meta/" + label, spec, { work, start, steps: 6 })
    }

    const r2 = rng(20261221)
    const pick2 = (xs) => xs[Math.floor(r2() * xs.length)]
    const leaf2 = () =>
      pick2([
        () => ({ t: "exponential", base: pick2([1, 10, 50]), factor: pick2([2, 1.5]) }),
        () => ({ t: "fibonacci", base: pick2([1, 10]) }),
        () => ({ t: "spaced", d: pick2([0, 20, 80]) }),
        () => ({ t: "fixed", d: pick2([40, 100]) }),
        () => ({ t: "windowed", d: pick2([40, 100]) }),
        () => ({ t: "recurs", n: pick2([0, 2, 4]) }),
        () => ({ t: "duration", d: pick2([0, 30]) }),
        () => ({ t: "during", d: pick2([60, 200]) }),
      ])()
    const gen2 = (depth) => {
      if (depth === 0 || r2() < 0.35) return leaf2()
      return pick2([
        () => ({ t: "max", of: [gen2(depth - 1), gen2(depth - 1)] }),
        () => ({ t: "min", of: [gen2(depth - 1), gen2(depth - 1)] }),
        () => ({ t: "passthrough", s: gen2(depth - 1) }),
        () => ({ t: "mapAdd", s: gen2(depth - 1), k: pick2([1, 5, -2]) }),
        () => ({ t: "while", s: gen2(depth - 1), pred: pick2([
          { p: "attemptLe", v: pick2([1, 3, 5]) },
          { p: "inputLt", v: pick2([2, 4]) },
          { p: "elapsedLt", v: pick2([50, 200]) },
          { p: "delayLe", v: pick2([50, 150]) },
        ]) }),
        () => ({ t: "upToTimes", s: gen2(depth - 1), n: pick2([1, 3, 5]) }),
        () => ({ t: "upToDuration", s: gen2(depth - 1), d: pick2([50, 250]) }),
        () => ({ t: "concatResult", a: { t: "upToTimes", s: gen2(depth - 1), n: pick2([0, 2]) }, b: gen2(depth - 1) }),
        () => ({ t: "modifyDelayMeta", s: gen2(depth - 1), mode: pick2(["cap", "floor", "addAttempt"]), v: pick2([10, 40]) }),
      ])()
    }
    for (let i = 0; i < 40; i++) {
      const work = Array.from({ length: 1 + Math.floor(r2() * 3) }, () => pick2([0, 5, 25, 100]))
      addSteps("steps/random/" + i, gen2(2), { work, seed: i + 100, steps: 8 })
    }

    return out
  }
}
