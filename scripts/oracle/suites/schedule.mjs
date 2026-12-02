// Schedule: delay sequences of constructors and combinators, stepped with an
// explicit clock (TestClock style: now advances by each delay plus a per-step
// work time). MoonBit schedules carry whole-millisecond Int64 delays, so every
// Effect schedule node is wrapped in a modifyDelay that floors its delay to a
// whole millisecond: combinators are then compared at equal precision (Effect
// would otherwise carry sub-millisecond fractions between stages), and the
// clock advances by the same whole-millisecond delays on both sides.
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
    const D = await load("Duration")
    const Random = await load("Random")
    const floorMs = (sched) => S.modifyDelay(sched, ({ duration }) => Effect.succeed(D.millis(Math.floor(D.toMillis(duration)))))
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
        case "during": return S.during(D.millis(s.d))
        case "upToTimes": return S.upTo(build(s.s), { times: s.n })
        case "upToDuration": return S.upTo(build(s.s), { duration: D.millis(s.d) })
        case "max": return S.max(s.of.map(build))
        case "min": return S.min(s.of.map(build))
        case "concat": return S.concat(build(s.a), build(s.b))
        case "addDelay": return S.addDelay(build(s.s), () => Effect.succeed(D.millis(s.ms)))
        case "modifyDelay": return S.modifyDelay(build(s.s), ({ duration }) => Effect.succeed(D.times(duration, s.mul)))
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
    const out = []
    const add = (id, spec, opts = {}) => {
      const input = { s: spec, steps: opts.steps ?? 12, work: opts.work ?? [0], start: opts.start ?? 0, seed: opts.seed ?? 1 }
      out.push({ id, op: "delays", in: input, out: attempt(() => run(spec, input.steps, input.work, input.start, input.seed)) })
    }
    for (const base of [1, 10, 100, 250]) {
      for (const factor of [2, 1.5, 3, 1]) add(`exponential/${base}x${factor}`, { t: "exponential", base, factor })
      add(`fibonacci/${base}`, { t: "fibonacci", base })
    }
    for (const d of [0, 50, 1000]) add(`spaced/${d}`, { t: "spaced", d })
    const works = [[0], [10], [150, 0, 40], [999, 1, 0, 2500], [0, 0, 1000]]
    for (const d of [0, 100, 1000]) {
      for (const [i, work] of works.entries()) {
        add(`fixed/${d}/w${i}`, { t: "fixed", d }, { work })
        add(`windowed/${d}/w${i}`, { t: "windowed", d }, { work })
        add(`during/${d}/w${i}`, { t: "max", of: [{ t: "during", d: d * 5 }, { t: "spaced", d: 100 }] }, { work })
        add(`upToDuration/${d}/w${i}`, { t: "upToDuration", s: { t: "spaced", d: 100 }, d: d * 4 }, { work })
      }
    }
    for (const n of [0, 1, 3, 10]) {
      add(`recurs/${n}`, { t: "recurs", n })
      add(`upToTimes/${n}`, { t: "upToTimes", s: { t: "exponential", base: 10, factor: 2 }, n })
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
      add(`jittered/exp/${seed}`, { t: "jittered", s: e100 }, { seed })
      add(`jittered/spaced/${seed}`, { t: "jittered", s: { t: "spaced", d: 1000 } }, { seed })
      add(`jittered/fib/${seed}`, { t: "jittered", s: f10 }, { seed })
    }
    // Random compositions (depth <= 3) under random work patterns.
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
      add(`random/${i}`, gen(3), { work, seed: i + 1, steps: 16 })
    }
    const jan1 = Date.UTC(2024, 0, 1, 0, 0, 0)
    for (const expr of ["* * * * *", "*/15 * * * *", "0 9 * * 1-5", "30 2 1 * *", "*/10 * * * * *"]) {
      for (const [i, work] of [[0], [7000], [61000, 0]].entries()) {
        add(`cron/${expr}/w${i}`, { t: "cron", expr }, { work, start: jan1 + 12345, steps: 8 })
      }
    }
    return out
  }
}