// Resilience: Effect's persistence/RateLimiter (in-memory store: fixed-window
// and token-bucket consume in fail and delay modes, sleep, adaptive
// consume/feedback), persistence/CircuitBreaker (in-memory store: trip
// policies, open durations, probes, Retry-After hints, classification) and
// ExecutionPlan (step selection with attempts / schedule / while). Every case
// is a scripted sequence driven by a virtual clock; the MoonBit side replays it
// in Resilience/oracle_resilience_test.mbt. Durations are recorded as integer
// nanoseconds ("Infinity" when infinite).

const ns = (D, d) => {
  const ms = D.toMillis(d)
  return Number.isFinite(ms) ? Math.round(ms * 1e6) : "Infinity"
}

// A clock whose time only moves when the script says so. sleep() either never
// completes (so background sweeps stay parked) or advances the clock at once.
function makeClock(Effect, D, state, sleepMode) {
  const nanos = () => BigInt(Math.round(state.now * 1e6))
  return {
    currentTimeMillisUnsafe: () => state.now,
    currentTimeMillis: Effect.sync(() => state.now),
    currentTimeNanosUnsafe: nanos,
    currentTimeNanos: Effect.sync(nanos),
    monotonicTimeNanosUnsafe: nanos,
    monotonicTimeNanos: Effect.sync(nanos),
    sleep: (d) => {
      const ms = D.toMillis(d)
      if (sleepMode === "never" || ms >= 60000) return Effect.never
      return Effect.sync(() => { state.now += ms })
    }
  }
}

export const suite = {
  name: "resilience",
  pkg: "Resilience",
  async cases({ load, rng }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Clock = await load("Clock")
    const D = await load("Duration")
    const RL = await load("persistence/RateLimiter")
    const out = []

    // ---------------------------------------------------------------- RateLimiter
    const rlResult = (r) => ({ ok: { delay: ns(D, r.delay), limit: r.limit, remaining: r.remaining, resetAfter: ns(D, r.resetAfter) } })
    const rlError = (e) => {
      const r = e.reason
      if (r._tag !== "RateLimitExceeded") return { err: r._tag }
      return { err: { retryAfter: ns(D, r.retryAfter), limit: r.limit, remaining: r.remaining } }
    }
    const runRl = async (spec) => {
      const state = { now: spec.start ?? 1000 }
      const clock = makeClock(Effect, D, state, "sleep")
      const program = Effect.gen(function*() {
        const rl = yield* RL.RateLimiter
        const store = yield* RL.RateLimiterStore
        const res = []
        const epochs = {}
        for (const op of spec.ops) {
          state.now += op.at ?? 0
          const opts = { key: op.key, limit: op.limit, window: D.millis(op.window), tokens: op.tokens, algorithm: op.algorithm, onExceeded: op.onExceeded }
          if (op.t === "consume") {
            const r = yield* Effect.result(rl.consume(opts))
            res.push(r._tag === "Success" ? rlResult(r.success) : rlError(r.failure))
          } else if (op.t === "sleep") {
            const before = state.now
            const r = yield* Effect.result(RL.sleep(rl, { key: op.key, limit: op.limit, window: D.millis(op.window), tokens: op.tokens, algorithm: op.algorithm }))
            const slept = state.now - before
            res.push(r._tag === "Success" ? { ...rlResult(r.success), slept } : { ...rlError(r.failure), slept })
          } else if (op.t === "aconsume") {
            const r = yield* store.adaptiveConsume({ key: op.key, tokens: op.tokens, fallbackLimit: op.limit ?? 10, fallbackWindow: D.millis(op.window ?? 1000) })
            epochs[op.key] = r.epoch
            res.push({ delay: ns(D, r.delay), epoch: r.epoch, phase: r.phase })
          } else if (op.t === "afeedback") {
            const epoch = op.epoch === "last" ? (epochs[op.key] ?? 0) : op.epoch
            yield* store.adaptiveFeedback({ key: op.key, epoch, tokens: op.tokens, status: op.status, retryAfter: op.retryAfter === undefined ? undefined : D.millis(op.retryAfter) })
            res.push(null)
          }
        }
        return res
      })
      return Effect.runPromise(program.pipe(
        Effect.provide(RL.layer.pipe(Layer.provideMerge(RL.layerStoreMemory))),
        Effect.provideService(Clock.Clock, clock)
      ))
    }
    const addRl = async (id, spec, tags = []) => out.push({ id: "rl/" + id, op: "rateLimiter", tags, in: spec, out: await runRl(spec) })


    // Hand-written scenarios.
    const c = (key, limit, window, extra = {}) => ({ t: "consume", key, limit, window, ...extra })
    const rep = (n, f) => Array.from({ length: n }, (_, i) => f(i))
    for (const alg of ["fixed-window", "token-bucket"]) {
      const a = alg === "fixed-window" ? "fw" : "tb"
      for (const mode of ["fail", "delay"]) {
        await addRl(`${a}-${mode}-burst`, { ops: rep(6, () => c("a", 3, 1000, { algorithm: alg, onExceeded: mode })) })
        await addRl(`${a}-${mode}-refill`, { ops: [...rep(4, () => c("a", 4, 1000, { algorithm: alg, onExceeded: mode })), ...rep(6, () => c("a", 4, 1000, { algorithm: alg, onExceeded: mode, at: 250 }))] })
        await addRl(`${a}-${mode}-tokens`, { ops: [c("a", 5, 1000, { algorithm: alg, onExceeded: mode, tokens: 2 }), c("a", 5, 1000, { algorithm: alg, onExceeded: mode, tokens: 3 }), c("a", 5, 1000, { algorithm: alg, onExceeded: mode, tokens: 2 }), c("a", 5, 1000, { algorithm: alg, onExceeded: mode, tokens: 1, at: 400 }), c("a", 5, 1000, { algorithm: alg, onExceeded: mode, tokens: 5, at: 1000 })] })
        await addRl(`${a}-${mode}-oversized`, { ops: [c("a", 3, 900, { algorithm: alg, onExceeded: mode, tokens: 4 }), c("a", 3, 900, { algorithm: alg, onExceeded: mode, tokens: 1 }), c("a", 3, 900, { algorithm: alg, onExceeded: mode, tokens: 7 }), c("a", 3, 900, { algorithm: alg, onExceeded: mode, tokens: 1, at: 100 })] })
        await addRl(`${a}-${mode}-zero-tokens`, { ops: [c("a", 2, 1000, { algorithm: alg, onExceeded: mode, tokens: 0 }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode, tokens: 0 }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode, tokens: 0 })] })
        await addRl(`${a}-${mode}-nonpositive-limit`, { ops: [c("a", 0, 1000, { algorithm: alg, onExceeded: mode }), c("a", 0, 1000, { algorithm: alg, onExceeded: mode, tokens: 0 }), c("a", -2, 1000, { algorithm: alg, onExceeded: mode }), c("a", -2, 1000, { algorithm: alg, onExceeded: mode, tokens: 0 })] })
        await addRl(`${a}-${mode}-tiny-window`, { ops: [c("a", 2, 0, { algorithm: alg, onExceeded: mode }), c("a", 2, 0, { algorithm: alg, onExceeded: mode }), c("a", 2, 0, { algorithm: alg, onExceeded: mode }), c("a", 2, 1, { algorithm: alg, onExceeded: mode, at: 1 }), c("a", 2, 1, { algorithm: alg, onExceeded: mode })] })
        await addRl(`${a}-${mode}-fractional-rate`, { ops: [...rep(5, () => c("a", 3, 1000, { algorithm: alg, onExceeded: mode })), ...rep(5, (i) => c("a", 3, 1000, { algorithm: alg, onExceeded: mode, at: 111 * (i + 1) }))] })
        await addRl(`${a}-${mode}-keys`, { ops: [c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("b", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("b", 2, 1000, { algorithm: alg, onExceeded: mode }), c("b", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode, at: 600 })] })
        await addRl(`${a}-${mode}-changed-config`, { ops: [c("a", 4, 1000, { algorithm: alg, onExceeded: mode }), c("a", 4, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 500, { algorithm: alg, onExceeded: mode }), c("a", 2, 500, { algorithm: alg, onExceeded: mode }), c("a", 8, 4000, { algorithm: alg, onExceeded: mode, at: 100 })] })
        await addRl(`${a}-${mode}-expiry`, { ops: [c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode, at: 999 }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode, at: 1 }), c("a", 2, 1000, { algorithm: alg, onExceeded: mode, at: 5000 })] })
      }
    }
    await addRl("delay-queue-fw", { ops: rep(9, () => c("a", 2, 1000, { onExceeded: "delay" })) })
    await addRl("delay-queue-tb", { ops: rep(9, () => c("a", 2, 1000, { onExceeded: "delay", algorithm: "token-bucket" })) })
    await addRl("delay-queue-fw-drain", { ops: [...rep(6, () => c("a", 2, 1000, { onExceeded: "delay" })), c("a", 2, 1000, { onExceeded: "delay", at: 1500 }), c("a", 2, 1000, { onExceeded: "delay", at: 1500 }), c("a", 2, 1000, { onExceeded: "delay", at: 3000 })] })
    await addRl("delay-queue-tb-drain", { ops: [...rep(6, () => c("a", 2, 1000, { onExceeded: "delay", algorithm: "token-bucket" })), c("a", 2, 1000, { onExceeded: "delay", algorithm: "token-bucket", at: 1500 }), c("a", 2, 1000, { onExceeded: "delay", algorithm: "token-bucket", at: 1500 }), c("a", 2, 1000, { onExceeded: "delay", algorithm: "token-bucket", at: 3000 })] })
    await addRl("mixed-modes-fw", { ops: [c("a", 3, 1000, { onExceeded: "delay" }), c("a", 3, 1000, { onExceeded: "delay" }), c("a", 3, 1000), c("a", 3, 1000), c("a", 3, 1000, { onExceeded: "delay" }), c("a", 3, 1000, { at: 800 }), c("a", 3, 1000, { at: 400 })] })
    await addRl("mixed-modes-tb", { ops: [c("a", 3, 1000, { onExceeded: "delay", algorithm: "token-bucket" }), c("a", 3, 1000, { onExceeded: "delay", algorithm: "token-bucket", tokens: 4 }), c("a", 3, 1000, { algorithm: "token-bucket" }), c("a", 3, 1000, { algorithm: "token-bucket", at: 700 }), c("a", 3, 1000, { algorithm: "token-bucket", at: 700 })] })
    await addRl("mixed-algorithms-same-key", { ops: [c("a", 2, 1000), c("a", 2, 1000, { algorithm: "token-bucket" }), c("a", 2, 1000), c("a", 2, 1000, { algorithm: "token-bucket" }), c("a", 2, 1000), c("a", 2, 1000, { algorithm: "token-bucket" })] })
    await addRl("sleep-fw", { ops: rep(6, () => ({ t: "sleep", key: "s", limit: 2, window: 1000 })) })
    await addRl("sleep-tb", { ops: rep(6, () => ({ t: "sleep", key: "s", limit: 2, window: 1000, algorithm: "token-bucket" })) })
    await addRl("sleep-tokens", { ops: [{ t: "sleep", key: "s", limit: 4, window: 2000, tokens: 3 }, { t: "sleep", key: "s", limit: 4, window: 2000, tokens: 3 }, { t: "sleep", key: "s", limit: 4, window: 2000, tokens: 9, algorithm: "token-bucket" }, { t: "sleep", key: "s", limit: 4, window: 2000, tokens: 2, algorithm: "token-bucket" }] })

    // Sampled sequences.
    const r = rng(0x5eed1)
    const pick = (xs) => xs[Math.floor(r() * xs.length)]
    for (let n = 0; n < 60; n++) {
      const alg = pick(["fixed-window", "token-bucket"])
      const limit = pick([1, 2, 3, 5, 7])
      const window = pick([1000, 1000, 600, 2500, 90, 7])
      const ops = []
      const len = 6 + Math.floor(r() * 10)
      for (let i = 0; i < len; i++) {
        const mode = pick(["fail", "fail", "delay"])
        ops.push(c(pick(["a", "a", "a", "b"]), limit, window, {
          algorithm: alg,
          onExceeded: mode,
          tokens: pick([1, 1, 1, 2, 3, 0, limit + 1]),
          at: pick([0, 0, 0, 1, 50, 150, 333, Math.round(window / 2), window, window * 3])
        }))
      }
      await addRl(`sampled-${n}`, { ops })
    }

    // Adaptive consume / feedback.
    const ac = (key, tokens = 1, extra = {}) => ({ t: "aconsume", key, tokens, ...extra })
    const af = (key, status, retryAfter, extra = {}) => ({ t: "afeedback", key, epoch: "last", tokens: 1, status, retryAfter, ...extra })
    await addRl("adaptive-inactive", { ops: [ac("k"), ac("k", 3), af("k", 200, 1000), ac("k"), af("k", 429, undefined), ac("k")] })
    await addRl("adaptive-cooldown", { ops: [af("k", 429, 1000, { epoch: 0 }), ac("k"), ac("k", 1, { at: 400 }), ac("k", 1, { at: 600 }), ac("k", 2), ac("k", 1, { at: 50 })] })
    await addRl("adaptive-learned", { ops: [af("k", 429, 500, { epoch: 0 }), ac("k", 1, { at: 500 }), ac("k"), ac("k"), ac("k", 1, { at: 100 }), af("k", 429, 400), ...rep(8, () => ac("k")), ac("k", 1, { at: 300 }), ac("k", 1, { at: 2000 })] })
    await addRl("adaptive-learning-rejected", { ops: [af("k", 429, 200, { epoch: 0 }), ac("k", 1, { at: 300 }), af("k", 429, 700), ac("k"), ac("k", 1, { at: 700 })] })
    await addRl("adaptive-stale-epoch", { ops: [af("k", 429, 200, { epoch: 0 }), ac("k", 1, { at: 300 }), af("k", 429, 700, { epoch: 0 }), ac("k"), af("k", 429, 50, { epoch: 7 }), ac("k")] })
    await addRl("adaptive-extend-cooldown", { ops: [af("k", 429, 1000, { epoch: 0 }), af("k", 429, 300, { epoch: 0, at: 100 }), ac("k"), af("k", 429, 5000, { epoch: 0 }), ac("k")] })
    await addRl("adaptive-clamps", { ops: [af("k", 429, 0, { epoch: 0 }), ac("k"), ac("k", 1, { at: 2 }), af("k", 429, 99999999), ac("k"), af("j", 429, -5, { epoch: 0 }), ac("j")] })
    await addRl("adaptive-relearn", { ops: [af("k", 429, 100, { epoch: 0 }), ac("k", 2, { at: 100 }), ac("k", 2, { at: 10 }), ac("k", 2, { at: 10 }), af("k", 429, 300, { tokens: 2 }), ac("k", 1), ac("k", 1), ac("k", 1), af("k", 429, 250, { tokens: 1 }), ac("k"), ac("k", 1, { at: 250 }), ac("k", 1, { at: 400 })] })
    await addRl("adaptive-expiry", { ops: [af("k", 429, 100, { epoch: 0 }), ac("k", 1, { at: 61000 })] })
    await addRl("adaptive-learned-expiry", { ops: [af("k", 429, 100, { epoch: 0 }), ac("k", 1, { at: 100 }), ac("k"), af("k", 429, 100), ac("k"), ac("k", 1, { at: 59000 }), ac("k", 1, { at: 2000 })] })
    await addRl("fixed-window-exact-boundary", { ops: [c("k", 2, 1000, { algorithm: "fixed-window" }), c("k", 2, 1000, { algorithm: "fixed-window" }), c("k", 2, 1000, { algorithm: "fixed-window", at: 999 }), c("k", 2, 1000, { algorithm: "fixed-window", at: 1 })] })
    await addRl("token-bucket-gradual-refill", { ops: [c("k", 4, 1000, { algorithm: "token-bucket", tokens: 4 }), c("k", 4, 1000, { algorithm: "token-bucket", at: 249 }), c("k", 4, 1000, { algorithm: "token-bucket", at: 1 }), c("k", 4, 1000, { algorithm: "token-bucket", at: 500, tokens: 2 })] })
    await addRl("token-bucket-zero-tokens", { ops: [c("k", 2, 1000, { algorithm: "token-bucket", tokens: 2 }), c("k", 2, 1000, { algorithm: "token-bucket", tokens: 0 }), c("k", 2, 1000, { algorithm: "token-bucket", tokens: 1 })] })
    await addRl("fixed-window-zero-tokens", { ops: [c("k", 1, 1000, { algorithm: "fixed-window", tokens: 1 }), c("k", 1, 1000, { algorithm: "fixed-window", tokens: 0 }), c("k", 1, 1000, { algorithm: "fixed-window", tokens: 1 })] })
    await addRl("tokens-exceed-limit-fixed", { ops: [c("k", 3, 1000, { algorithm: "fixed-window", tokens: 4 }), c("k", 3, 1000, { algorithm: "fixed-window", tokens: 3 }), c("k", 3, 1000, { algorithm: "fixed-window", tokens: 1 })] })
    await addRl("tokens-exceed-limit-bucket", { ops: [c("k", 3, 1000, { algorithm: "token-bucket", tokens: 4 }), c("k", 3, 1000, { algorithm: "token-bucket", tokens: 3 })] })
    await addRl("delay-mode-fixed-window", { ops: [c("k", 1, 500, { algorithm: "fixed-window", onExceeded: "delay" }), c("k", 1, 500, { algorithm: "fixed-window", onExceeded: "delay" }), c("k", 1, 500, { algorithm: "fixed-window", onExceeded: "delay" })] })
    await addRl("delay-mode-token-bucket", { ops: [c("k", 2, 1000, { algorithm: "token-bucket", onExceeded: "delay", tokens: 2 }), c("k", 2, 1000, { algorithm: "token-bucket", onExceeded: "delay", tokens: 1 }), c("k", 2, 1000, { algorithm: "token-bucket", onExceeded: "delay", tokens: 1 })] })
    await addRl("multi-key-fixed-isolation", { ops: [c("a", 1, 1000, { algorithm: "fixed-window" }), c("b", 1, 1000, { algorithm: "fixed-window" }), c("a", 1, 1000, { algorithm: "fixed-window" }), c("b", 1, 1000, { algorithm: "fixed-window" }), c("c", 1, 1000, { algorithm: "fixed-window" })] })
    await addRl("multi-key-bucket-isolation", { ops: [c("a", 2, 1000, { algorithm: "token-bucket", tokens: 2 }), c("b", 2, 1000, { algorithm: "token-bucket", tokens: 1 }), c("a", 2, 1000, { algorithm: "token-bucket", tokens: 1 }), c("b", 2, 1000, { algorithm: "token-bucket", tokens: 1 })] })
    await addRl("fixed-window-skip-multiple-windows", { ops: [c("k", 1, 100, { algorithm: "fixed-window" }), c("k", 1, 100, { algorithm: "fixed-window", at: 550 }), c("k", 1, 100, { algorithm: "fixed-window" })] })
    await addRl("token-bucket-cap-at-limit", { ops: [c("k", 3, 1000, { algorithm: "token-bucket", tokens: 1 }), c("k", 3, 1000, { algorithm: "token-bucket", at: 10000, tokens: 3 }), c("k", 3, 1000, { algorithm: "token-bucket", tokens: 1 })] })
    await addRl("fixed-window-cost-2-of-3", { ops: [c("k", 3, 1000, { algorithm: "fixed-window", tokens: 2 }), c("k", 3, 1000, { algorithm: "fixed-window", tokens: 2 }), c("k", 3, 1000, { algorithm: "fixed-window", tokens: 1 })] })
    await addRl("token-bucket-cost-2-of-3", { ops: [c("k", 3, 1000, { algorithm: "token-bucket", tokens: 2 }), c("k", 3, 1000, { algorithm: "token-bucket", tokens: 2 }), c("k", 3, 1000, { algorithm: "token-bucket", tokens: 1 })] })
    await addRl("delay-mode-multi-key", { ops: [c("a", 1, 400, { algorithm: "fixed-window", onExceeded: "delay" }), c("b", 1, 400, { algorithm: "fixed-window", onExceeded: "delay" }), c("a", 1, 400, { algorithm: "fixed-window", onExceeded: "delay" }), c("b", 1, 400, { algorithm: "fixed-window", onExceeded: "delay" })] })
    await addRl("adaptive-multi-key-isolation", { ops: [af("a", 429, 500, { epoch: 0 }), ac("a"), ac("b"), af("b", 429, 100, { epoch: 0 }), ac("b", 1, { at: 100 }), ac("a")] })
    await addRl("adaptive-200-after-429", { ops: [af("k", 429, 200, { epoch: 0 }), ac("k", 1, { at: 200 }), af("k", 200, undefined), ac("k"), ac("k")] })
    await addRl("adaptive-503-ignored", { ops: [af("k", 503, 500, { epoch: 0 }), ac("k"), ac("k", 2)] })
    await addRl("adaptive-zero-tokens-in-cooldown", { ops: [af("k", 429, 500, { epoch: 0 }), ac("k", 0), ac("k", 1)] })
    await addRl("adaptive-large-tokens-consume", { ops: [af("k", 429, 200, { epoch: 0 }), ac("k", 5, { at: 200 }), ac("k", 5), af("k", 429, 200, { tokens: 5 }), ac("k", 3, { at: 200 }), ac("k", 3)] })

    // ------------------------------------------------------------- CircuitBreaker
    const CB = await load("persistence/CircuitBreaker")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Fiber = await load("Fiber")
    const Deferred = await load("Deferred")
    const Schedule = await load("Schedule")
    const cbPolicy = (p) => p.t === "consecutive" ? CB.consecutive(p.failures) : CB.rate({ threshold: p.threshold, size: p.size, minimumCalls: p.minimumCalls })
    const cbOpenDuration = (o) => {
      if (typeof o === "number") return D.millis(o)
      let s = Schedule.exponential(D.millis(o.base), o.factor)
      if (o.max !== undefined) s = Schedule.modifyDelay(s, ({ duration }) => Effect.succeed(D.min(duration, D.millis(o.max))))
      return s
    }
    const cbBody = (result) => {
      switch (result) {
        case "success": return Effect.succeed(1)
        case "failure": return Effect.fail("boom")
        case "die": return Effect.die("defect")
        case "interrupt": return Effect.interrupt
      }
      throw new Error("unknown result " + result)
    }
    const cbClassify = (c) => {
      if (c === undefined) return undefined
      if (c === "success") return () => CB.success
      if (c === "ignored") return () => CB.ignored
      if (c === "failure") return () => CB.failure()
      return () => CB.failure({ retryAfter: D.millis(c.failure) })
    }
    const cbExit = (exit) => {
      if (Exit.isSuccess(exit)) return { ok: exit.value }
      const err = Cause.findErrorOption(exit.cause)
      if (err._tag === "Some") {
        const e = err.value
        if (e && e._tag === "CircuitBreakerError") {
          return e.reason._tag === "CircuitOpen" ? { open: ns(D, e.reason.retryAfter) } : { halfOpen: true }
        }
        return { fail: e }
      }
      if (Cause.hasDies(exit.cause)) return { die: true }
      return { interrupted: true }
    }
    const cbState = (s) => {
      switch (s._tag) {
        case "Closed": return { s: "closed" }
        case "Open": return { s: "open", retryAfter: ns(D, s.retryAfter), openings: s.consecutiveOpenings }
        case "HalfOpen": return { s: "halfOpen", probing: s.probing, openings: s.consecutiveOpenings }
      }
    }
    const runCb = async (spec) => {
      const state = { now: spec.start ?? 1000 }
      const clock = makeClock(Effect, D, state, "never")
      const program = Effect.gen(function*() {
        const cb = yield* CB.CircuitBreaker
        const res = []
        const pending = {}
        for (const op of spec.ops) {
          state.now += op.at ?? 0
          if (op.t === "call") {
            const exit = yield* Effect.exit(cb.execute(cbBody(op.result), { key: "k", classify: cbClassify(op.classify) }))
            res.push({ r: cbExit(exit), st: cbState(yield* cb.state("k")) })
          } else if (op.t === "start") {
            const d = yield* Deferred.make()
            const fiber = yield* Effect.forkChild(cb.execute(Effect.flatMap(Deferred.await(d), () => cbBody(op.result)), { key: "k", classify: cbClassify(op.classify) }))
            for (let i = 0; i < 5; i++) yield* Effect.yieldNow
            pending[op.id] = { d, fiber }
            res.push({ st: cbState(yield* cb.state("k")) })
          } else if (op.t === "finish") {
            const p = pending[op.id]
            yield* Deferred.succeed(p.d, undefined)
            const exit = yield* Fiber.await(p.fiber)
            res.push({ r: cbExit(exit), st: cbState(yield* cb.state("k")) })
          } else if (op.t === "state") {
            res.push({ st: cbState(yield* cb.state("k")) })
          }
        }
        return res
      })
      const layer = CB.layer({ tripPolicy: cbPolicy(spec.policy), openDuration: cbOpenDuration(spec.openDuration), maxOpenDuration: spec.maxOpenDuration === undefined ? undefined : D.millis(spec.maxOpenDuration) })
      return Effect.runPromise(program.pipe(
        Effect.provide(layer.pipe(Layer.provide(CB.layerStoreMemory()))),
        Effect.provideService(Clock.Clock, clock)
      ))
    }
    const addCb = async (id, spec, tags = []) => out.push({ id: "cb/" + id, op: "circuitBreaker", tags, in: spec, out: await runCb(spec) })
    const call = (result, extra = {}) => ({ t: "call", result, ...extra })
    const cons = (n) => ({ t: "consecutive", failures: n })
    const F = "failure", S = "success"
    await addCb("consecutive-trip", { policy: cons(3), openDuration: 1000, ops: [call(F), call(F), call(S), call(F), call(F), call(F), call(S), call(S, { at: 500 }), { t: "state", at: 499 }, { t: "state", at: 1 }, call(S), call(S)] })
    await addCb("probe-failure-reopens", { policy: cons(1), openDuration: 1000, ops: [call(F), call(S, { at: 1000 }), call(F), call(F, { at: 1000 }), call(S, { at: 999 }), call(S, { at: 1 }), call(F), call(S)] })
    await addCb("die-counts-as-failure", { policy: cons(2), openDuration: 500, ops: [call("die"), call("die"), call(S), call(S, { at: 500 }), call("die")] })
    await addCb("interrupt-ignored", { policy: cons(2), openDuration: 500, ops: [call(F), call("interrupt"), call(F), call("interrupt", { at: 500 }), { t: "state" }, call(F), call(S, { at: 500 }), call(S)] })
    await addCb("classify-ignored", { policy: cons(2), openDuration: 500, ops: [call(F, { classify: "ignored" }), call(F, { classify: "ignored" }), call(F), call(S, { classify: "ignored" }), call(F), call(S, { at: 500, classify: "ignored" }), { t: "state" }, call(S), call(F)] })
    await addCb("classify-success-failure", { policy: cons(2), openDuration: 500, ops: [call(F, { classify: "success" }), call(S, { classify: "failure" }), call(S, { classify: "failure" }), call(S, { at: 500, classify: "failure" }), call(F, { at: 500, classify: "success" }), call(F)] })
    await addCb("retry-after-hint", { policy: cons(1), openDuration: 1000, ops: [call(F, { classify: { failure: 5000 } }), call(S, { at: 1000 }), call(S, { at: 4000 }), call(F, { classify: { failure: 200 } }), call(S, { at: 1000 }), call(F, { classify: { failure: 99999999 } }), { t: "state" }] })
    await addCb("retry-after-max", { policy: cons(1), openDuration: 1000, maxOpenDuration: 3000, ops: [call(F, { classify: { failure: 5000 } }), { t: "state" }, call(S, { at: 3000 }), call(F, { classify: { failure: 500 } })] })
    await addCb("exponential-backoff", { policy: cons(1), openDuration: { base: 100, factor: 2 }, ops: [call(F), call(F, { at: 100 }), call(F, { at: 200 }), call(F, { at: 400 }), { t: "state" }, call(S, { at: 800 }), { t: "state" }, call(F, { at: 100 }), { t: "state" }] })
    await addCb("exponential-reset-after-close", { policy: cons(1), openDuration: { base: 100, factor: 2 }, ops: [call(F), call(F, { at: 100 }), call(S, { at: 200 }), call(S, { at: 200 }), call(F), call(S, { at: 100 }), call(F, { at: 50 }), call(S, { at: 200 })] })
    await addCb("exponential-capped", { policy: cons(1), openDuration: { base: 100, factor: 3, max: 1000 }, maxOpenDuration: 1000, ops: rep(6, (i) => call(F, { at: i === 0 ? 0 : 1000 })).concat([{ t: "state" }]) })
    await addCb("exponential-hint", { policy: cons(1), openDuration: { base: 100, factor: 2 }, ops: [call(F, { classify: { failure: 150 } }), call(F, { at: 150, classify: { failure: 150 } }), { t: "state" }, call(F, { at: 200, classify: { failure: 150 } }), { t: "state" }] })
    await addCb("rate-basic", { policy: { t: "rate", threshold: 0.5, size: 4, minimumCalls: 4 }, openDuration: 1000, ops: [call(F), call(S), call(F), call(S), call(F), call(S, { at: 1000 }), call(S), call(F), call(F), call(F), call(F)] })
    await addCb("rate-min-calls", { policy: { t: "rate", threshold: 0.25, size: 10, minimumCalls: 3 }, openDuration: 700, ops: [call(S), call(F), call(S), call(S), call(S), call(F), call(S), call(S), call(S), call(S), call(S), call(F), call(S, { at: 700 }), call(F)] })
    await addCb("rate-window-slides", { policy: { t: "rate", threshold: 0.6, size: 3, minimumCalls: 3 }, openDuration: 300, ops: [call(F), call(S), call(S), call(F), call(S), call(F), call(F), call(S, { at: 300 }), call(F), call(F), call(F)] })
    await addCb("rate-threshold-one", { policy: { t: "rate", threshold: 1, size: 3, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call(S), call(F), call(F), call(F), call(F)] })
    await addCb("rate-threshold-zero", { policy: { t: "rate", threshold: 0, size: 3, minimumCalls: 2 }, openDuration: 300, ops: [call(S), call(S), call(S), call(F), call(S, { at: 300 }), call(S), call(F)] })
    await addCb("rate-success-on-probe", { policy: { t: "rate", threshold: 0.5, size: 2, minimumCalls: 2 }, openDuration: { base: 100, factor: 2 }, ops: [call(F), call(F), call(S, { at: 100 }), call(F), call(F), call(F), call(F, { at: 200 })] })
    await addCb("half-open-concurrent", { policy: cons(1), openDuration: 500, ops: [call(F), { t: "start", id: 1, result: S, at: 500 }, call(S), { t: "start", id: 2, result: S }, { t: "finish", id: 1 }, { t: "finish", id: 2 }, call(S)] })
    await addCb("half-open-probe-ignored", { policy: cons(1), openDuration: 500, ops: [call(F), { t: "start", id: 1, result: S, classify: "ignored", at: 500 }, call(S), { t: "finish", id: 1 }, { t: "start", id: 2, result: F }, call(S), { t: "finish", id: 2 }, call(S)] })
    await addCb("stale-closed-call", { policy: cons(2), openDuration: 500, ops: [{ t: "start", id: 1, result: F }, call(F), call(F), { t: "finish", id: 1 }, call(S, { at: 500 }), { t: "start", id: 2, result: F }, call(F), call(F), call(S, { at: 500 }), { t: "finish", id: 2 }, call(F)] })
    await addCb("closed-concurrent-failures", { policy: cons(2), openDuration: 500, ops: [{ t: "start", id: 1, result: F }, { t: "start", id: 2, result: F }, { t: "start", id: 3, result: F }, { t: "finish", id: 1 }, { t: "finish", id: 2 }, { t: "finish", id: 3 }, call(S)] })
    await addCb("idle-expiry-closed", { policy: cons(2), openDuration: 500, ops: [call(F), call(F, { at: 3600000 }), call(F), { t: "state" }] })
    await addCb("idle-expiry-open", { policy: cons(1), openDuration: { base: 1000, factor: 2 }, ops: [call(F), call(S, { at: 1000 }), call(F), { t: "state", at: 3600000 }, { t: "state", at: 2000 }, call(F), { t: "state" }] })
    await addCb("idle-just-before-expiry", { policy: cons(2), openDuration: 500, ops: [call(F), call(F, { at: 3599999 }), { t: "state" }] })
    await addCb("consecutive-3-reset-by-success", { policy: cons(3), openDuration: 500, ops: [call(F), call(F), call(S), call(F), call(F), call(F), call(S), { t: "state" }] })
    await addCb("half-open-probe-fails-reopens-exp", { policy: cons(1), openDuration: { base: 100, factor: 2 }, ops: [call(F), call(F, { at: 100 }), call(S, { at: 199 }), call(S, { at: 1 }), { t: "state" }] })
    await addCb("half-open-probe-dies-reopens", { policy: cons(1), openDuration: 500, ops: [call(F), call("die", { at: 500 }), call(S), { t: "state" }] })
    await addCb("half-open-probe-interrupted-stays-half-open", { policy: cons(1), openDuration: 500, ops: [call(F), call("interrupt", { at: 500 }), { t: "state" }, call(S), { t: "state" }] })
    await addCb("classify-fail-as-success", { policy: cons(1), openDuration: 500, ops: [call(F, { classify: "success" }), { t: "state" }, call(F, { classify: "success" }), { t: "state" }] })
    await addCb("classify-success-as-failure", { policy: cons(2), openDuration: 500, ops: [call(S, { classify: "failure" }), call(S, { classify: "failure" }), call(S), { t: "state" }] })
    await addCb("classify-die-as-ignored", { policy: cons(1), openDuration: 500, ops: [call("die", { classify: "ignored" }), { t: "state" }, call(S), { t: "state" }] })
    await addCb("classify-failure-hint-overrides-open-duration", { policy: cons(1), openDuration: 500, ops: [call(F, { classify: { failure: 250 } }), call(S, { at: 249 }), call(S, { at: 1 }), { t: "state" }] })
    await addCb("open-rejects-before-deadline-exact", { policy: cons(1), openDuration: 300, ops: [call(F), call(S, { at: 0 }), call(S, { at: 299 }), { t: "state" }, call(S, { at: 1 }), { t: "state" }] })
    await addCb("rate-min-calls-1", { policy: { t: "rate", threshold: 0.5, size: 4, minimumCalls: 1 }, openDuration: 300, ops: [call(F), call(S), call(S, { at: 300 }), call(S), { t: "state" }] })
    await addCb("rate-size-1", { policy: { t: "rate", threshold: 0.5, size: 1, minimumCalls: 1 }, openDuration: 200, ops: [call(S), call(F), call(S), call(S, { at: 200 }), { t: "state" }] })
    await addCb("rate-all-success-stays-closed", { policy: { t: "rate", threshold: 0.1, size: 5, minimumCalls: 2 }, openDuration: 300, ops: [call(S), call(S), call(S), call(S), call(S), { t: "state" }] })
    await addCb("rate-interrupt-does-not-count", { policy: { t: "rate", threshold: 0.5, size: 2, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call("interrupt"), call("interrupt"), { t: "state" }, call(F), { t: "state" }] })
    await addCb("rate-ignored-does-not-count", { policy: { t: "rate", threshold: 0.5, size: 2, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call(F, { classify: "ignored" }), { t: "state" }, call(S), { t: "state" }] })
    await addCb("half-open-probe-fails-concurrent-rejected", { policy: cons(1), openDuration: 500, ops: [call(F), { t: "start", id: 1, result: F, at: 500 }, call(S), { t: "finish", id: 1 }, call(S), { t: "state" }] })
    await addCb("closed-concurrent-mixed-outcomes", { policy: cons(2), openDuration: 500, ops: [{ t: "start", id: 1, result: F }, { t: "start", id: 2, result: S }, { t: "start", id: 3, result: F }, { t: "finish", id: 1 }, { t: "finish", id: 2 }, { t: "finish", id: 3 }, { t: "state" }] })
    await addCb("multiple-open-close-cycles", { policy: cons(1), openDuration: 200, ops: [call(F), call(S, { at: 200 }), call(F), call(S, { at: 200 }), call(F), call(S, { at: 200 }), { t: "state" }] })
    await addCb("exp-backoff-resets-after-success", { policy: cons(1), openDuration: { base: 100, factor: 2 }, ops: [call(F), call(F, { at: 100 }), call(S, { at: 200 }), call(F), call(S, { at: 99 }), call(S, { at: 1 }), { t: "state" }] })
    await addCb("die-counts-as-failure-consecutive", { policy: cons(2), openDuration: 400, ops: [call("die"), call("die"), call(S), { t: "state" }] })
    await addCb("interrupt-ignored-in-closed", { policy: cons(1), openDuration: 400, ops: [call("interrupt"), call("interrupt"), { t: "state" }, call(S), { t: "state" }] })

    // Sampled sequences.
    const rc = rng(0xc1c1)
    const pc = (xs) => xs[Math.floor(rc() * xs.length)]
    for (let n = 0; n < 60; n++) {
      const policy = rc() < 0.6 ? cons(pc([1, 2, 3])) : { t: "rate", threshold: pc([0.3, 0.5, 0.75]), size: pc([2, 4, 5]), minimumCalls: 2 }
      const openDuration = pc([500, 1000, { base: 200, factor: 2 }, { base: 100, factor: 3 }])
      const ops = []
      const len = 8 + Math.floor(rc() * 12)
      for (let i = 0; i < len; i++) {
        const result = pc([S, S, F, F, F, "die", "interrupt"])
        const extra = { at: pc([0, 0, 0, 100, 200, 500, 1000, 1500]) }
        const cls = pc([undefined, undefined, undefined, undefined, "ignored", "success", "failure", { failure: 1200 }])
        if (cls !== undefined && result !== "interrupt") extra.classify = cls
        ops.push(call(result, extra))
      }
      await addCb(`sampled-${n}`, { policy, openDuration, ops })
    }

    // -------------------------------------------------------------- ExecutionPlan
    const EP = await load("ExecutionPlan")
    const Context = await load("Context")
    const epSchedule = (s) => {
      if (s === undefined) return undefined
      switch (s.t) {
        case "spaced": return Schedule.spaced(D.millis(s.ms))
        case "exponential": return Schedule.exponential(D.millis(s.base), s.factor)
        case "recurs": return Schedule.recurs(s.n)
        case "spacedRecurs": return Schedule.max([Schedule.spaced(D.millis(s.ms)), Schedule.recurs(s.n)])
      }
      throw new Error("unknown schedule " + s.t)
    }
    const runEp = async (spec) => {
      const state = { now: 0 }
      const clock = makeClock(Effect, D, state, "advance")
      let next = 0
      const attempts = []
      const events = []
      const body = Effect.gen(function*() {
        const meta = yield* EP.CurrentMetadata
        const r = spec.script[Math.min(next, spec.script.length - 1)]
        next++
        attempts.push({ step: meta.stepIndex, attempt: meta.attempt, t: state.now })
        if (r === "ok") return "ok@" + meta.attempt
        if (r === "die") return yield* Effect.die("defect")
        return yield* Effect.fail(r)
      })
      const log = []
      const provideOf = (st, i) => {
        if (st.layerFail !== undefined) return Layer.effectDiscard(Effect.fail(st.layerFail))
        if (st.counted) {
          return Layer.effectDiscard(Effect.acquireRelease(
            Effect.sync(() => { log.push("acquire" + i) }),
            () => Effect.sync(() => { log.push("release" + i) })
          ))
        }
        return Context.empty()
      }
      const plan = EP.make(...spec.steps.map((st, i) => ({
        provide: provideOf(st, i),
        attempts: st.attempts,
        schedule: epSchedule(st.schedule),
        while: st.while === undefined ? undefined : (e) => st.while.includes(e)
      })))
      const exit = await Effect.runPromise(Effect.exit(Effect.withExecutionPlan(body, plan, {
        onEvent: (ev) => Effect.sync(() => events.push([ev._tag, ev.stepIndex, ev.attempt, ev.stepAttempt]))
      })).pipe(Effect.provideService(Clock.Clock, clock)))
      let result
      if (Exit.isSuccess(exit)) result = { ok: exit.value }
      else {
        const err = Cause.findErrorOption(exit.cause)
        result = err._tag === "Some" ? { err: err.value } : Cause.hasDies(exit.cause) ? { die: true } : { interrupted: true }
      }
      return spec.steps.some((st) => st.counted) ? { attempts, events, result, log } : { attempts, events, result }
    }
    const addEp = async (id, spec, tags = []) => out.push({ id: "ep/" + id, op: "executionPlan", tags, in: spec, out: await runEp(spec) })
    await addEp("single-attempts", { steps: [{ attempts: 3 }], script: ["a", "a", "ok"] })
    await addEp("single-attempts-exhausted", { steps: [{ attempts: 3 }], script: ["a", "b", "c", "d"] })
    await addEp("single-default", { steps: [{}], script: ["a", "ok"] })
    await addEp("fallback-default", { steps: [{}, {}], script: ["a", "ok"] })
    await addEp("fallback-exhausted", { steps: [{}, {}, {}], script: ["a", "b", "c", "d"] })
    await addEp("fallback-attempts", { steps: [{ attempts: 2 }, { attempts: 3 }], script: ["a", "a", "b", "b", "ok"] })
    await addEp("fallback-first-succeeds", { steps: [{ attempts: 2 }, { attempts: 3 }], script: ["ok"] })
    await addEp("while-gates-next-step", { steps: [{}, { while: ["a"] }], script: ["b", "ok"] })
    await addEp("while-admits-next-step", { steps: [{}, { while: ["a"] }], script: ["a", "ok"] })
    await addEp("while-skips-to-third", { steps: [{}, { while: ["a"], attempts: 3 }, {}], script: ["b", "ok"] })
    await addEp("while-stops-retrying", { steps: [{ attempts: 5, while: ["a"] }, {}], script: ["a", "a", "b", "ok"] })
    await addEp("while-on-first-step-only-retries", { steps: [{ attempts: 3, while: ["a"] }], script: ["b", "ok"] })
    await addEp("while-without-attempts", { steps: [{ while: ["a"] }, {}], script: ["a", "a", "a", "b", "ok"] })
    await addEp("while-without-attempts-later", { steps: [{}, { while: ["a"] }], script: ["a", "a", "a", "b", "ok"] })
    await addEp("schedule-first-step", { steps: [{ schedule: { t: "spacedRecurs", ms: 100, n: 2 } }, {}], script: ["a", "a", "a", "ok"] })
    await addEp("schedule-second-step", { steps: [{}, { schedule: { t: "spacedRecurs", ms: 100, n: 2 } }], script: ["a", "a", "a", "ok"] })
    await addEp("schedule-second-step-success", { steps: [{}, { schedule: { t: "spacedRecurs", ms: 100, n: 3 } }], script: ["a", "a", "ok"] })
    await addEp("recurs-first-vs-later", { steps: [{ schedule: { t: "recurs", n: 2 } }, { schedule: { t: "recurs", n: 2 } }], script: ["a", "b", "c", "d", "e", "ok"] })
    await addEp("recurs-zero-later", { steps: [{}, { schedule: { t: "recurs", n: 0 } }, {}], script: ["a", "ok"] })
    await addEp("exponential-first-step", { steps: [{ schedule: { t: "exponential", base: 50, factor: 2 }, attempts: 4 }], script: ["a", "a", "a", "a", "ok"] })
    await addEp("exponential-second-step", { steps: [{ attempts: 2 }, { schedule: { t: "exponential", base: 50, factor: 2 }, attempts: 3 }], script: ["a", "a", "b", "b", "b"] })
    await addEp("spaced-attempts-later", { steps: [{}, { schedule: { t: "spaced", ms: 200 }, attempts: 2 }], script: ["a", "b", "ok"] })
    await addEp("spaced-with-while-later", { steps: [{}, { schedule: { t: "spaced", ms: 200 }, attempts: 4, while: ["a"] }, {}], script: ["a", "a", "b", "ok"] })
    await addEp("attempts-one-later", { steps: [{ attempts: 1 }, { attempts: 1 }], script: ["a", "b"] })
    await addEp("die-stops-plan", { steps: [{ attempts: 3 }, {}], script: ["a", "die", "ok"] })
    await addEp("die-in-later-step", { steps: [{}, { attempts: 3 }, {}], script: ["a", "b", "die", "ok"] })
    await addEp("layer-per-attempt", { steps: [{ counted: true, attempts: 3 }, { counted: true }], script: ["a", "b", "c", "ok"] })
    await addEp("layer-per-attempt-schedule", { steps: [{ counted: true, schedule: { t: "spacedRecurs", ms: 100, n: 2 } }, { counted: true, attempts: 2 }], script: ["a", "a", "a", "b", "ok"] })
    await addEp("layer-per-attempt-die", { steps: [{ counted: true, attempts: 3 }, { counted: true }], script: ["a", "die"] })
    await addEp("layer-fails", { steps: [{ layerFail: "L" }, {}], script: ["ok"] })
    await addEp("layer-fails-attempts", { steps: [{ layerFail: "L", attempts: 3 }, {}], script: ["ok"] })
    await addEp("layer-fails-gate", { steps: [{}, { layerFail: "L" }, { while: ["L"] }], script: ["a", "ok"] })
    await addEp("layer-fails-last", { steps: [{}, { layerFail: "L", attempts: 2 }], script: ["a", "ok"] })
    await addEp("four-step-fallback", { steps: [{}, {}, {}, {}], script: ["a", "b", "c", "ok"] })
    await addEp("four-step-all-fail", { steps: [{}, {}, {}, {}], script: ["a", "b", "c", "d"] })
    await addEp("while-multiple-errors", { steps: [{ attempts: 4, while: ["a", "b"] }, {}], script: ["a", "b", "a", "c", "ok"] })
    await addEp("while-mismatch-on-final-step", { steps: [{}, { while: ["a"], attempts: 3 }], script: ["b", "ok"] })
    await addEp("spaced-with-attempts-1", { steps: [{ schedule: { t: "spaced", ms: 100 }, attempts: 1 }, {}], script: ["a", "ok"] })
    await addEp("exponential-factor-3", { steps: [{ schedule: { t: "exponential", base: 20, factor: 3 }, attempts: 4 }], script: ["a", "a", "a", "ok"] })
    await addEp("recurs-0-first-step", { steps: [{ schedule: { t: "recurs", n: 0 } }, {}], script: ["a", "ok"] })
    await addEp("spacedRecurs-0-first-step", { steps: [{ schedule: { t: "spacedRecurs", ms: 50, n: 0 } }, {}], script: ["a", "ok"] })
    await addEp("counted-three-steps", { steps: [{ counted: true, attempts: 2 }, { counted: true, attempts: 2 }, { counted: true }], script: ["a", "a", "b", "b", "ok"] })
    await addEp("layer-fails-all-steps", { steps: [{ layerFail: "L1" }, { layerFail: "L2" }], script: ["ok"] })
    await addEp("layer-fails-recovered-step3", { steps: [{ layerFail: "L1" }, { layerFail: "L2" }, { while: ["L2"] }], script: ["ok"] })
    await addEp("die-first-attempt", { steps: [{ attempts: 3 }, {}], script: ["die", "ok"] })
    await addEp("immediate-ok-multi-step", { steps: [{ attempts: 3 }, { attempts: 3 }, {}], script: ["ok"] })
    await addEp("while-on-all-steps", { steps: [{ while: ["a"], attempts: 2 }, { while: ["a", "b"], attempts: 2 }, {}], script: ["a", "a", "b", "c", "ok"] })
    await addEp("schedule-on-all-three-steps", { steps: [{ schedule: { t: "recurs", n: 1 } }, { schedule: { t: "spaced", ms: 50 }, attempts: 2 }, { schedule: { t: "exponential", base: 10, factor: 2 }, attempts: 2 }], script: ["a", "a", "b", "b", "c", "ok"] })
    await addEp("layer-fails-counted-fallback", { steps: [{ layerFail: "L" }, { counted: true, attempts: 2 }], script: ["a", "ok"] })
    await addEp("attempts-3-succeeds-on-3rd", { steps: [{ attempts: 3 }, {}], script: ["a", "b", "ok"] })
    await addEp("while-allows-retry-exhausted-falls-through", { steps: [{ attempts: 2, while: ["a"] }, {}], script: ["a", "a", "ok"] })

    const re = rng(0xe9e9)
    const pe = (xs) => xs[Math.floor(re() * xs.length)]
    for (let n = 0; n < 60; n++) {
      const steps = []
      const count = 1 + Math.floor(re() * 3)
      for (let k = 0; k < count; k++) {
        const st = {}
        const kind = pe(["none", "attempts", "attempts", "schedule", "both"])
        if (kind === "attempts" || kind === "both") st.attempts = pe([1, 2, 3])
        if (kind === "schedule" || kind === "both") st.schedule = pe([{ t: "spaced", ms: 100 }, { t: "recurs", n: 1 }, { t: "recurs", n: 2 }, { t: "spacedRecurs", ms: 50, n: 2 }, { t: "exponential", base: 10, factor: 2 }])
        if (st.schedule && st.schedule.t === "spaced" && st.attempts === undefined) st.attempts = 3
        if (st.schedule && st.schedule.t === "exponential" && st.attempts === undefined) st.attempts = 4
        if (re() < 0.3) st.while = pe([["a"], ["b"], ["a", "b"]])
        steps.push(st)
      }
      const script = []
      const len = 1 + Math.floor(re() * 8)
      for (let k = 0; k < len; k++) script.push(pe(["a", "a", "b", "c", "ok"]))
      await addEp(`sampled-${n}`, { steps, script })
    }

    // ---- RequestResolver (wave 20) ---------------------------------------
    // Scripts fork requests (recorded in order), settle, interrupt callers,
    // and run sequential requests; batches seen by the resolver are logged.
    // Every request entry is batched separately by Effect, duplicate keys
    // included.
    const RR = await load("RequestResolver")
    const Req = await load("Request")
    const FiberR = await load("Fiber")
    const DeferredR = await load("Deferred")
    const DurationR = await load("Duration")
    const TestClockR = await load("testing/TestClock")
    const Get = Req.tagged("Get")
    const encReq = (exit) => {
      if (Exit.isSuccess(exit)) return { ok: exit.value }
      const rs = exit.cause.reasons
      if (rs.length > 0 && rs.every((x) => x._tag === "Interrupt")) return { interrupted: true }
      const f = rs.find((x) => x._tag === "Fail")
      if (f) return { err: typeof f.error === "string" ? f.error : String(f.error) }
      const d = rs.find((x) => x._tag === "Die")
      if (d) {
        const m = d.defect && typeof d.defect.message === "string" ? d.defect.message : String(d.defect)
        return { die: m.startsWith("Effect.request: RequestResolver did not complete request") ? "uncompleted" : m }
      }
      return { interrupted: true }
    }
    const completeEntry = (e, i, mode) => {
      const id = e.request.id
      if (mode === "index") e.completeUnsafe(Exit.succeed(id * 100 + i))
      else if (id === 9) e.completeUnsafe(Exit.fail("nine"))
      else if (id === 8) e.completeUnsafe(Exit.die(new Error("boom")))
      else if (id === 7) { /* left unsettled */ }
      else e.completeUnsafe(Exit.succeed(id * 10))
    }
    const runRR = (spec) =>
      Effect.gen(function*() {
        const batches = []
        const gates = []
        const mk = (label, mode) =>
          RR.make((entries) =>
            Effect.suspend(() => {
              batches.push(label + ":" + entries.map((e) => e.request.id).join(","))
              if (mode === "never") return Effect.never
              if (mode === "gate") {
                const g = DeferredR.makeUnsafe()
                gates.push(g)
                return Effect.andThen(DeferredR.await(g), Effect.sync(() => entries.forEach((e, i) => completeEntry(e, i, "value"))))
              }
              if (mode === "failAll") return Effect.fail("batch-failed")
              if (mode === "dieAll") return Effect.die(new Error("batch-died"))
              return Effect.sync(() => entries.forEach((e, i) => completeEntry(e, i, mode)))
            })
          )
        let resolver = mk("", spec.mode ?? "value")
        if (spec.delay !== undefined) resolver = RR.setDelay(resolver, DurationR.millis(spec.delay))
        if (spec.batchN !== undefined) resolver = RR.batchN(resolver, spec.batchN)
        if (spec.cache) resolver = yield* RR.withCache(resolver, { capacity: spec.cache })
        if (spec.race) {
          const other = mk("B", spec.race)
          resolver = RR.race(resolver, other)
        }
        const fibers = {}
        const order = []
        const results = []
        const settle = function*() {
          for (let i = 0; i < 6; i++) yield* Effect.yieldNow
        }
        for (const st of spec.steps) {
          switch (st[0]) {
            case "fork": {
              const id = st[1]
              fibers[id] = yield* Effect.forkChild(Effect.request(Get({ id: st[2] }), resolver))
              order.push(id)
              break
            }
            case "seq": {
              const ex = yield* Effect.exit(Effect.request(Get({ id: st[1] }), resolver))
              results.push(["seq", st[1], encReq(ex)])
              break
            }
            case "interrupt":
              yield* FiberR.interrupt(fibers[st[1]])
              yield* settle()
              break
            case "adjust":
              yield* TestClockR.adjust(DurationR.millis(st[1]))
              yield* settle()
              break
            case "open":
              for (const g of gates.splice(0)) yield* DeferredR.succeed(g, true)
              yield* settle()
              break
            case "settle":
              yield* settle()
              break
            default:
              throw new Error("resilience oracle: unknown resolver step " + st[0])
          }
        }
        yield* settle()
        const fin = {}
        for (const id of order) {
          const o = fibers[id].pollUnsafe()
          fin[id] = o === undefined ? "pending" : encReq(o)
        }
        return { batches, results, final: fin }
      }).pipe(spec.clock ? Effect.provide(TestClockR.layer()) : (x) => x, Effect.runPromise)

    const rrScripts = [
      { id: "rr/concurrent-batch", steps: [["fork", "a", 1], ["fork", "b", 2], ["fork", "c", 3]] },
      { id: "rr/duplicate-keys", mode: "index", steps: [["fork", "a", 1], ["fork", "b", 2], ["fork", "c", 1], ["fork", "d", 1]] },
      { id: "rr/sequential", steps: [["seq", 1], ["seq", 1], ["seq", 2]] },
      { id: "rr/errors", steps: [["fork", "a", 1], ["fork", "b", 9], ["fork", "c", 8], ["fork", "d", 7], ["seq", 9]] },
      { id: "rr/batch-fails", mode: "failAll", steps: [["fork", "a", 1], ["fork", "b", 2], ["seq", 3]] },
      { id: "rr/batch-dies", mode: "dieAll", steps: [["fork", "a", 1], ["fork", "b", 1]] },
      { id: "rr/interrupt-one", mode: "never", steps: [["fork", "a", 1], ["fork", "b", 2], ["interrupt", "a"], ["fork", "c", 3]] },
      { id: "rr/interrupt-all", mode: "never", steps: [["fork", "a", 1], ["fork", "b", 2], ["interrupt", "a"], ["interrupt", "b"], ["fork", "c", 3]] },
      { id: "rr/interrupt-pending-duplicate", mode: "gate", steps: [["fork", "a", 1], ["fork", "b", 1], ["interrupt", "a"], ["open"]] },
      { id: "rr/gated-then-next", mode: "gate", steps: [["fork", "a", 1], ["fork", "b", 2], ["fork", "c", 1], ["open"], ["fork", "d", 3], ["open"]] },
      { id: "rr/batch-n", batchN: 2, steps: [["fork", "a", 1], ["fork", "b", 2], ["fork", "c", 3], ["fork", "d", 4], ["fork", "e", 5]] },
      { id: "rr/delay", delay: 100, clock: true, steps: [["fork", "a", 1], ["fork", "b", 2], ["adjust", 50], ["fork", "c", 3], ["adjust", 50], ["fork", "d", 4], ["adjust", 100]] },
      { id: "rr/cache", cache: 8, steps: [["seq", 1], ["seq", 1], ["seq", 9], ["seq", 9], ["fork", "a", 2], ["fork", "b", 2], ["seq", 2], ["seq", 8], ["seq", 8]] },
      { id: "rr/race-left-wins", race: "value", steps: [["seq", 1], ["seq", 2], ["fork", "a", 3], ["fork", "b", 9]] },
      { id: "rr/race-right-wins", mode: "failAll", race: "value", steps: [["seq", 1], ["seq", 9]] },
      { id: "rr/race-both-fail", mode: "failAll", race: "failAll", steps: [["seq", 1]] },
      { id: "rr/batch-n-exact-multiple", batchN: 2, steps: [["fork", "a", 1], ["fork", "b", 2], ["fork", "c", 3], ["fork", "d", 4]] },
      { id: "rr/batch-n-1", batchN: 1, steps: [["fork", "a", 1], ["fork", "b", 2], ["fork", "c", 3]] },
      { id: "rr/batch-n-with-duplicates", batchN: 2, mode: "index", steps: [["fork", "a", 1], ["fork", "b", 1], ["fork", "c", 2], ["fork", "d", 3]] },
      { id: "rr/delay-all-within-window", delay: 100, clock: true, steps: [["fork", "a", 1], ["adjust", 30], ["fork", "b", 2], ["adjust", 30], ["fork", "c", 3], ["adjust", 40]] },
      { id: "rr/delay-multiple-windows", delay: 50, clock: true, steps: [["fork", "a", 1], ["adjust", 50], ["fork", "b", 2], ["adjust", 50], ["fork", "c", 3], ["adjust", 50]] },
      { id: "rr/delay-zero", delay: 0, clock: true, steps: [["fork", "a", 1], ["fork", "b", 2], ["adjust", 0]] },
      { id: "rr/cache-eviction-cap-2", cache: 2, steps: [["seq", 1], ["seq", 2], ["seq", 3], ["seq", 1], ["seq", 2]] },
      { id: "rr/cache-hits-and-errors", cache: 4, steps: [["seq", 1], ["seq", 9], ["seq", 1], ["seq", 9], ["seq", 2], ["seq", 2]] },
      { id: "rr/cache-concurrent-dedup", cache: 8, steps: [["fork", "a", 1], ["fork", "b", 1], ["fork", "c", 2], ["settle"], ["seq", 1], ["seq", 2]] },
      { id: "rr/race-both-succeed", race: "value", steps: [["fork", "a", 1], ["fork", "b", 2], ["seq", 3]] },
      { id: "rr/race-left-dies-right-wins", mode: "dieAll", race: "value", steps: [["seq", 1], ["seq", 2]] },
      { id: "rr/gate-interrupt-all-waiters", mode: "gate", steps: [["fork", "a", 1], ["fork", "b", 2], ["interrupt", "a"], ["interrupt", "b"], ["open"]] },
      { id: "rr/gate-three-waves", mode: "gate", steps: [["fork", "a", 1], ["open"], ["fork", "b", 2], ["open"], ["fork", "c", 3], ["open"]] },
      { id: "rr/sequential-errors-and-ok", steps: [["seq", 1], ["seq", 9], ["seq", 2], ["seq", 8], ["seq", 3]] },
      { id: "rr/duplicate-keys-with-errors", steps: [["fork", "a", 9], ["fork", "b", 9], ["fork", "c", 1], ["fork", "d", 1]] },
      { id: "rr/interrupt-middle-of-three", mode: "gate", steps: [["fork", "a", 1], ["fork", "b", 2], ["fork", "c", 3], ["interrupt", "b"], ["open"]] },
      { id: "rr/mixed-seq-and-fork", steps: [["seq", 1], ["fork", "a", 2], ["fork", "b", 3], ["settle"], ["seq", 4]] },
      { id: "rr/batch-n-3-with-errors", batchN: 3, steps: [["fork", "a", 1], ["fork", "b", 9], ["fork", "c", 2], ["fork", "d", 8]] }
    ]
    // ---- Wave 26 Track C: resilience deepening ----
    {
      const sl = (key, limit, window, extra = {}) => ({ t: 'sleep', key, limit, window, ...extra })
      for (const alg of ['fixed-window', 'token-bucket']) {
        const a = alg === 'fixed-window' ? 'fw' : 'tb'
        await addRl('w26-sleep-drain-' + a, { ops: [...rep(5, () => sl('s', 2, 1000, { algorithm: alg })), sl('s', 2, 1000, { algorithm: alg, at: 1500 }), sl('s', 2, 1000, { algorithm: alg, at: 300 }), sl('s', 2, 1000, { algorithm: alg, at: 4000 })] })
        await addRl('w26-sleep-multitoken-' + a, { ops: [sl('s', 5, 1000, { algorithm: alg, tokens: 3 }), sl('s', 5, 1000, { algorithm: alg, tokens: 3 }), sl('s', 5, 1000, { algorithm: alg, tokens: 2 }), sl('s', 5, 1000, { algorithm: alg, tokens: 4, at: 200 }), sl('s', 5, 1000, { algorithm: alg, tokens: 5, at: 50 })] })
        await addRl('w26-sleep-oversized-' + a, { ops: [sl('s', 2, 1000, { algorithm: alg, tokens: 3 }), sl('s', 2, 1000, { algorithm: alg }), sl('s', 3, 600, { algorithm: alg, tokens: 7, at: 100 })] })
        await addRl('w26-sleep-zero-tokens-' + a, { ops: [sl('s', 1, 500, { algorithm: alg }), sl('s', 1, 500, { algorithm: alg, tokens: 0 }), sl('s', 1, 500, { algorithm: alg }), sl('s', 1, 500, { algorithm: alg, tokens: 0, at: 500 })] })
        await addRl('w26-sleep-after-consume-' + a, { ops: [c('s', 2, 800, { algorithm: alg, onExceeded: 'delay' }), sl('s', 2, 800, { algorithm: alg }), sl('s', 2, 800, { algorithm: alg }), c('s', 2, 800, { algorithm: alg }), sl('s', 2, 800, { algorithm: alg, at: 300 })] })
        await addRl('w26-sleep-keys-' + a, { ops: [sl('a', 1, 400, { algorithm: alg }), sl('b', 1, 400, { algorithm: alg }), sl('a', 1, 400, { algorithm: alg }), sl('b', 1, 400, { algorithm: alg, at: 400 }), sl('a', 1, 400, { algorithm: alg })] })
        await addRl('w26-sleep-tiny-window-' + a, { ops: [sl('s', 2, 2, { algorithm: alg }), sl('s', 2, 2, { algorithm: alg }), sl('s', 2, 2, { algorithm: alg }), sl('s', 2, 0, { algorithm: alg, at: 1 })] })
        for (const mode of ['fail', 'delay']) {
          await addRl('w26-fractional-window-' + a + '-' + mode, { ops: [...rep(4, () => c('a', 2, 333, { algorithm: alg, onExceeded: mode })), ...rep(4, () => c('a', 2, 333, { algorithm: alg, onExceeded: mode, at: 167 })), c('a', 2, 333, { algorithm: alg, onExceeded: mode, at: 333 })] })
          await addRl('w26-window-shrink-grow-' + a + '-' + mode, { ops: [c('a', 3, 2000, { algorithm: alg, onExceeded: mode }), c('a', 3, 2000, { algorithm: alg, onExceeded: mode }), c('a', 3, 200, { algorithm: alg, onExceeded: mode, at: 100 }), c('a', 3, 200, { algorithm: alg, onExceeded: mode, at: 150 }), c('a', 6, 5000, { algorithm: alg, onExceeded: mode, at: 50 }), c('a', 6, 5000, { algorithm: alg, onExceeded: mode })] })
          await addRl('w26-limit-shrink-below-used-' + a + '-' + mode, { ops: [c('a', 5, 1000, { algorithm: alg, onExceeded: mode, tokens: 4 }), c('a', 2, 1000, { algorithm: alg, onExceeded: mode }), c('a', 2, 1000, { algorithm: alg, onExceeded: mode, tokens: 0 }), c('a', 5, 1000, { algorithm: alg, onExceeded: mode, at: 500 })] })
          await addRl('w26-negative-tokens-' + a + '-' + mode, { ops: [c('a', 3, 1000, { algorithm: alg, onExceeded: mode, tokens: -1 }), c('a', 3, 1000, { algorithm: alg, onExceeded: mode }), c('a', 3, 1000, { algorithm: alg, onExceeded: mode, tokens: -5 }), c('a', 3, 1000, { algorithm: alg, onExceeded: mode, at: 250 })] })
          await addRl('w26-long-idle-then-burst-' + a + '-' + mode, { ops: [c('a', 2, 300, { algorithm: alg, onExceeded: mode }), c('a', 2, 300, { algorithm: alg, onExceeded: mode }), c('a', 2, 300, { algorithm: alg, onExceeded: mode, at: 100000 }), ...rep(3, () => c('a', 2, 300, { algorithm: alg, onExceeded: mode }))] })
          await addRl('w26-three-keys-interleaved-' + a + '-' + mode, { ops: [c('a', 1, 600, { algorithm: alg, onExceeded: mode }), c('b', 2, 600, { algorithm: alg, onExceeded: mode }), c('c', 3, 600, { algorithm: alg, onExceeded: mode }), c('a', 1, 600, { algorithm: alg, onExceeded: mode }), c('b', 2, 600, { algorithm: alg, onExceeded: mode }), c('c', 3, 600, { algorithm: alg, onExceeded: mode, tokens: 2 }), c('a', 1, 600, { algorithm: alg, onExceeded: mode, at: 600 }), c('b', 2, 600, { algorithm: alg, onExceeded: mode }), c('c', 3, 600, { algorithm: alg, onExceeded: mode })] })
          await addRl('w26-exact-token-exhaustion-' + a + '-' + mode, { ops: [c('a', 6, 1200, { algorithm: alg, onExceeded: mode, tokens: 6 }), c('a', 6, 1200, { algorithm: alg, onExceeded: mode, tokens: 1 }), c('a', 6, 1200, { algorithm: alg, onExceeded: mode, tokens: 1, at: 200 }), c('a', 6, 1200, { algorithm: alg, onExceeded: mode, tokens: 1, at: 200 }), c('a', 6, 1200, { algorithm: alg, onExceeded: mode, tokens: 2, at: 800 })] })
        }
      }
      await addRl('w26-algo-switch-delay', { ops: [c('a', 2, 1000, { onExceeded: 'delay' }), c('a', 2, 1000, { onExceeded: 'delay', algorithm: 'token-bucket' }), c('a', 2, 1000, { onExceeded: 'delay' }), c('a', 2, 1000, { onExceeded: 'delay', algorithm: 'token-bucket', at: 500 }), c('a', 2, 1000, { algorithm: 'token-bucket', at: 500 }), c('a', 2, 1000, { at: 500 })] })
      await addRl('w26-sleep-mixed-algorithms', { ops: [sl('s', 2, 1000), sl('s', 2, 1000, { algorithm: 'token-bucket' }), sl('s', 2, 1000), sl('s', 2, 1000, { algorithm: 'token-bucket', at: 700 })] })
      await addRl('w26-adaptive-retry-after-absent', { ops: [af('k', 429, undefined, { epoch: 0 }), ac('k'), ac('k', 1, { at: 50 }), af('k', 200), ac('k')] })
      await addRl('w26-adaptive-429-without-retry-after-twice', { ops: [af('k', 429, undefined, { epoch: 0 }), af('k', 429, 300), ac('k'), ac('k', 1, { at: 300 }), ac('k'), ac('k')] })
      await addRl('w26-adaptive-500-then-429', { ops: [af('k', 500, 1000, { epoch: 0 }), ac('k'), af('k', 429, 200), ac('k'), ac('k', 1, { at: 200 })] })
      await addRl('w26-adaptive-multitoken-learning', { ops: [af('k', 429, 400, { epoch: 0, tokens: 3 }), ac('k', 2, { at: 400 }), ac('k', 2), ac('k', 1), af('k', 429, 200, { tokens: 2 }), ac('k', 1), ac('k', 3, { at: 200 })] })
      await addRl('w26-adaptive-success-feedback-sequence', { ops: [af('k', 429, 100, { epoch: 0 }), ac('k', 1, { at: 100 }), af('k', 200), af('k', 200), af('k', 200), ac('k'), ac('k'), ac('k'), ac('k'), af('k', 429, 100), ac('k'), ac('k', 1, { at: 100 })] })
      await addRl('w26-adaptive-fallback-config', { ops: [ac('k', 1, { limit: 2, window: 500 }), ac('k', 1, { limit: 2, window: 500 }), ac('k', 1, { limit: 2, window: 500 }), ac('k', 1, { limit: 2, window: 500, at: 500 }), af('k', 429, 50), ac('k')] })
      await addRl('w26-adaptive-zero-retry-after', { ops: [af('k', 429, 0, { epoch: 0 }), ac('k'), ac('k'), af('k', 429, 0), ac('k', 1, { at: 1 })] })
      await addRl('w26-adaptive-two-keys-cooldown', { ops: [af('a', 429, 500, { epoch: 0 }), af('b', 429, 100, { epoch: 0 }), ac('a'), ac('b'), ac('a', 1, { at: 100 }), ac('b'), ac('a', 1, { at: 400 }), ac('b')] })
      await addRl('w26-adaptive-long-cooldown-expiry', { ops: [af('k', 429, 30000, { epoch: 0 }), ac('k', 1, { at: 29999 }), ac('k', 1, { at: 1 }), ac('k'), ac('k', 1, { at: 40000 })] })
      await addRl('w26-adaptive-stale-then-current', { ops: [af('k', 429, 100, { epoch: 0 }), ac('k', 1, { at: 100 }), af('k', 200, { epoch: 0 }), ac('k'), af('k', 429, 250), ac('k'), ac('k', 1, { at: 250 })] })
    }
    // CircuitBreaker wave 26
    {
      await addCb('w26-max-open-caps-exponential', { policy: cons(1), openDuration: { base: 1000, factor: 3 }, maxOpenDuration: 4000, ops: [call(F), call(F, { at: 1000 }), call(F, { at: 3000 }), call(F, { at: 4000 }), { t: 'state' }, call(S, { at: 4000 }), { t: 'state' }] })
      await addCb('w26-max-open-below-base', { policy: cons(1), openDuration: 1000, maxOpenDuration: 200, ops: [call(F), { t: 'state' }, call(S, { at: 199 }), call(S, { at: 1 }), { t: 'state' }] })
      await addCb('w26-max-open-hint-below-cap', { policy: cons(1), openDuration: 1000, maxOpenDuration: 3000, ops: [call(F, { classify: { failure: 1500 } }), { t: 'state' }, call(S, { at: 1500 }), { t: 'state' }] })
      await addCb('w26-hint-zero', { policy: cons(1), openDuration: 1000, ops: [call(F, { classify: { failure: 0 } }), { t: 'state' }, call(S), { t: 'state' }] })
      await addCb('w26-open-duration-zero', { policy: cons(1), openDuration: 0, ops: [call(F), { t: 'state' }, call(S), { t: 'state' }, call(F), call(S), { t: 'state' }] })
      await addCb('w26-consecutive-failures-1-die', { policy: cons(1), openDuration: 300, ops: [call('die'), { t: 'state' }, call(S, { at: 300 }), { t: 'state' }] })
      await addCb('w26-consecutive-5', { policy: cons(5), openDuration: 300, ops: [call(F), call(F), call('die'), call(F), { t: 'state' }, call(F), { t: 'state' }, call(S, { at: 300 }), { t: 'state' }] })
      await addCb('w26-rate-threshold-exact', { policy: { t: 'rate', threshold: 0.5, size: 4, minimumCalls: 4 }, openDuration: 300, ops: [call(S), call(F), call(S), { t: 'state' }, call(F), { t: 'state' }, call(S, { at: 300 }), { t: 'state' }] })
      await addCb('w26-rate-size-slides-out-failures', { policy: { t: 'rate', threshold: 0.5, size: 3, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call(S), call(S), call(S), { t: 'state' }, call(F), call(F), { t: 'state' }] })
      await addCb('w26-rate-die-counts', { policy: { t: 'rate', threshold: 0.5, size: 4, minimumCalls: 2 }, openDuration: 300, ops: [call('die'), call(S), { t: 'state' }, call('die'), { t: 'state' }] })
      await addCb('w26-rate-probe-success-closes', { policy: { t: 'rate', threshold: 0.5, size: 2, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call(F), call(S, { at: 300 }), { t: 'state' }, call(F), { t: 'state' }] })
      await addCb('w26-rate-probe-failure-reopens', { policy: { t: 'rate', threshold: 0.5, size: 2, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call(F), call(F, { at: 300 }), { t: 'state' }, call(S, { at: 299 }), call(S, { at: 1 }), { t: 'state' }] })
      await addCb('w26-rate-probe-die-reopens', { policy: { t: 'rate', threshold: 0.5, size: 2, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call(F), call('die', { at: 300 }), { t: 'state' }] })
      await addCb('w26-rate-probe-interrupt', { policy: { t: 'rate', threshold: 0.5, size: 2, minimumCalls: 2 }, openDuration: 300, ops: [call(F), call(F), call('interrupt', { at: 300 }), { t: 'state' }, call(S), { t: 'state' }] })
      await addCb('w26-half-open-probe-success-classify-failure', { policy: cons(1), openDuration: 500, ops: [call(F), call(S, { at: 500, classify: 'failure' }), { t: 'state' }] })
      await addCb('w26-half-open-probe-failure-classify-success', { policy: cons(1), openDuration: 500, ops: [call(F), call(F, { at: 500, classify: 'success' }), { t: 'state' }, call(F), { t: 'state' }] })
      await addCb('w26-half-open-probe-ignored-then-probe', { policy: cons(1), openDuration: 500, ops: [call(F), call(F, { at: 500, classify: 'ignored' }), { t: 'state' }, call(F), { t: 'state' }, call(S, { at: 500 }), { t: 'state' }] })
      await addCb('w26-concurrent-probe-success-others-rejected', { policy: cons(1), openDuration: 500, ops: [call(F), { t: 'start', id: 1, result: S, at: 500 }, call(S), { t: 'state' }, { t: 'finish', id: 1 }, { t: 'state' }, call(F), { t: 'state' }] })
      await addCb('w26-concurrent-probe-interrupt', { policy: cons(1), openDuration: 500, ops: [call(F), { t: 'start', id: 1, result: 'interrupt', at: 500 }, { t: 'finish', id: 1 }, { t: 'state' }, call(S), { t: 'state' }] })
      await addCb('w26-concurrent-closed-failures-trip', { policy: cons(3), openDuration: 500, ops: [{ t: 'start', id: 1, result: F }, { t: 'start', id: 2, result: F }, { t: 'start', id: 3, result: F }, { t: 'start', id: 4, result: S }, { t: 'finish', id: 4 }, { t: 'finish', id: 3 }, { t: 'finish', id: 2 }, { t: 'finish', id: 1 }, { t: 'state' }, call(S)] })
      await addCb('w26-concurrent-stale-completion-after-open', { policy: cons(1), openDuration: 500, ops: [{ t: 'start', id: 1, result: S }, call(F), { t: 'state' }, { t: 'finish', id: 1 }, { t: 'state' }, call(S, { at: 500 }), { t: 'state' }] })
      await addCb('w26-idle-expiry-half-open', { policy: cons(1), openDuration: 500, ops: [call(F), call('interrupt', { at: 500 }), { t: 'state' }, { t: 'state', at: 3600000 }, call(F), { t: 'state' }] })
      await addCb('w26-open-state-retry-after-decreases', { policy: cons(1), openDuration: 1000, ops: [call(F), { t: 'state', at: 250 }, { t: 'state', at: 250 }, call(S, { at: 250 }), { t: 'state', at: 250 }, call(S), { t: 'state' }] })
      await addCb('w26-exp-factor-1', { policy: cons(1), openDuration: { base: 200, factor: 1 }, ops: [call(F), call(F, { at: 200 }), call(F, { at: 200 }), call(S, { at: 199 }), call(S, { at: 1 }), { t: 'state' }] })
      await addCb('w26-exp-three-openings-success-reset', { policy: cons(1), openDuration: { base: 100, factor: 2 }, ops: [call(F), call(F, { at: 100 }), call(F, { at: 200 }), call(S, { at: 400 }), { t: 'state' }, call(F), call(S, { at: 99 }), call(S, { at: 1 }), { t: 'state' }] })
      await addCb('w26-classify-die-as-success', { policy: cons(1), openDuration: 500, ops: [call('die', { classify: 'success' }), { t: 'state' }, call(F), { t: 'state' }] })
      await addCb('w26-classify-success-as-ignored', { policy: cons(2), openDuration: 500, ops: [call(F), call(S, { classify: 'ignored' }), call(F), { t: 'state' }] })
      await addCb('w26-classify-hint-on-die', { policy: cons(1), openDuration: 500, ops: [call('die', { classify: { failure: 150 } }), { t: 'state' }, call(S, { at: 150 }), { t: 'state' }] })
      await addCb('w26-start-at-nonzero', { start: 50000, policy: cons(2), openDuration: 300, ops: [call(F), call(F), { t: 'state' }, call(S, { at: 300 }), { t: 'state' }] })
    }
    {
      const rc2 = rng(0x26c26)
      const pc2 = (xs) => xs[Math.floor(rc2() * xs.length)]
      for (let n = 0; n < 14; n++) {
        const policy = rc2() < 0.5 ? cons(pc2([1, 2, 4])) : { t: 'rate', threshold: pc2([0.25, 0.5, 0.6]), size: pc2([3, 4, 6]), minimumCalls: pc2([1, 2, 3]) }
        const spec = { policy, openDuration: pc2([0, 250, 700, { base: 150, factor: 2 }, { base: 50, factor: 4 }]), ops: [] }
        if (rc2() < 0.4) spec.maxOpenDuration = pc2([100, 900, 2500])
        const len = 10 + Math.floor(rc2() * 8)
        for (let i = 0; i < len; i++) {
          const result = pc2([S, S, F, F, F, 'die', 'interrupt'])
          const extra = { at: pc2([0, 0, 50, 250, 700, 1400]) }
          const cls = pc2([undefined, undefined, undefined, 'ignored', 'success', 'failure', { failure: 300 }, { failure: 0 }])
          if (cls !== undefined && result !== 'interrupt') extra.classify = cls
          spec.ops.push(call(result, extra))
          if (rc2() < 0.15) spec.ops.push({ t: 'state' })
        }
        await addCb('w26-sampled-' + n, spec)
      }
    }
    // ExecutionPlan wave 26
    {
      await addEp('w26-schedule-while-first', { steps: [{ schedule: { t: 'spaced', ms: 100 }, attempts: 4, while: ['a'] }, {}], script: ['a', 'a', 'b', 'ok'] })
      await addEp('w26-schedule-while-later-mismatch', { steps: [{}, { schedule: { t: 'spacedRecurs', ms: 50, n: 3 }, while: ['a'] }, {}], script: ['b', 'ok'] })
      await addEp('w26-exponential-later-die', { steps: [{}, { schedule: { t: 'exponential', base: 10, factor: 2 }, attempts: 3 }, {}], script: ['a', 'b', 'die', 'ok'] })
      await addEp('w26-recurs-later-exhausted', { steps: [{}, { schedule: { t: 'recurs', n: 1 } }, {}], script: ['a', 'b', 'c', 'd'] })
      await addEp('w26-while-empty-list', { steps: [{ attempts: 3, while: [] }, {}], script: ['a', 'ok'] })
      await addEp('w26-while-blocks-all-later', { steps: [{}, { while: ['z'] }, { while: ['z'] }], script: ['a', 'ok'] })
      await addEp('w26-five-steps', { steps: [{}, {}, {}, {}, {}], script: ['a', 'b', 'c', 'd', 'e'] })
      await addEp('w26-counted-while-skip', { steps: [{ counted: true }, { counted: true, while: ['z'] }, { counted: true }], script: ['a', 'ok'] })
      await addEp('w26-counted-schedule', { steps: [{ counted: true, schedule: { t: 'exponential', base: 20, factor: 2 }, attempts: 3 }], script: ['a', 'a', 'a', 'a'] })
      await addEp('w26-layer-fails-while-mismatch', { steps: [{}, { layerFail: 'L', while: ['a'] }, {}], script: ['a', 'ok'] })
      await addEp('w26-layer-fails-while-match', { steps: [{}, { layerFail: 'L', while: ['a'] }, { while: ['L'] }], script: ['a', 'ok'] })
      await addEp('w26-layer-fails-schedule', { steps: [{ layerFail: 'L', schedule: { t: 'spacedRecurs', ms: 30, n: 2 } }, {}], script: ['ok'] })
      await addEp('w26-die-after-fallback', { steps: [{}, {}, {}], script: ['a', 'b', 'die'] })
      await addEp('w26-spaced-zero', { steps: [{ schedule: { t: 'spaced', ms: 0 }, attempts: 3 }, {}], script: ['a', 'a', 'a', 'ok'] })
      await addEp('w26-success-on-last-step-after-schedules', { steps: [{ schedule: { t: 'recurs', n: 1 } }, { schedule: { t: 'recurs', n: 1 } }, { attempts: 2 }], script: ['a', 'a', 'b', 'b', 'c', 'ok'] })
      await addEp('w26-while-multi-error-later', { steps: [{}, { attempts: 3, while: ['a', 'c'] }, {}], script: ['a', 'c', 'a', 'b', 'ok'] })
      const re2 = rng(0x26e26)
      const pe2 = (xs) => xs[Math.floor(re2() * xs.length)]
      for (let n = 0; n < 16; n++) {
        const steps = []
        const count = 1 + Math.floor(re2() * 4)
        for (let k = 0; k < count; k++) {
          const st = {}
          const kind = pe2(['none', 'attempts', 'schedule', 'both', 'both'])
          if (kind === 'attempts' || kind === 'both') st.attempts = pe2([1, 2, 3])
          if (kind === 'schedule' || kind === 'both') st.schedule = pe2([{ t: 'spaced', ms: 40 }, { t: 'recurs', n: 1 }, { t: 'recurs', n: 3 }, { t: 'spacedRecurs', ms: 25, n: 1 }, { t: 'exponential', base: 5, factor: 3 }])
          if (st.schedule && (st.schedule.t === 'spaced' || st.schedule.t === 'exponential') && st.attempts === undefined) st.attempts = 3
          if (re2() < 0.35) st.while = pe2([['a'], ['b'], ['a', 'b'], ['die']])
          if (re2() < 0.15) st.counted = true
          if (re2() < 0.1) st.layerFail = 'L'
          steps.push(st)
        }
        const script = []
        const len = 1 + Math.floor(re2() * 9)
        for (let k = 0; k < len; k++) script.push(pe2(['a', 'a', 'b', 'c', 'ok', 'ok', 'die']))
        await addEp('w26-sampled-' + n, { steps, script })
      }
    }
    rrScripts.push(
      { id: 'rr/w26-batch-n-4-partial-tail', batchN: 4, steps: [['fork', 'a', 1], ['fork', 'b', 2], ['fork', 'c', 3], ['fork', 'd', 4], ['fork', 'e', 5], ['fork', 'f', 6]] },
      { id: 'rr/w26-batch-n-5-with-duplicates', batchN: 5, mode: 'index', steps: [['fork', 'a', 1], ['fork', 'b', 1], ['fork', 'c', 1], ['fork', 'd', 2], ['fork', 'e', 3], ['fork', 'f', 4]] },
      { id: 'rr/w26-cache-cap-1', cache: 1, steps: [['seq', 1], ['seq', 1], ['seq', 2], ['seq', 1], ['seq', 2]] },
      { id: 'rr/w26-cache-errors-not-cached', cache: 4, steps: [['seq', 8], ['seq', 8], ['seq', 1], ['seq', 1]] },
      { id: 'rr/w26-cache-with-forks', cache: 8, steps: [['fork', 'a', 1], ['fork', 'b', 2], ['settle'], ['seq', 1], ['fork', 'c', 1], ['settle'], ['seq', 2]] },
      { id: 'rr/w26-cache-batch-n', cache: 8, batchN: 2, steps: [['fork', 'a', 1], ['fork', 'b', 2], ['fork', 'c', 3], ['settle'], ['seq', 1], ['seq', 3]] },
      { id: 'rr/w26-race-right-succeeds-left-fails', mode: 'failAll', race: 'value', steps: [['fork', 'a', 1], ['fork', 'b', 9], ['seq', 2]] },
      { id: 'rr/w26-race-both-die', mode: 'dieAll', race: 'dieAll', steps: [['seq', 1]] },
      { id: 'rr/w26-race-cache', race: 'value', cache: 4, steps: [['seq', 1], ['seq', 1], ['seq', 2]] },
      { id: 'rr/w26-gate-interrupt-before-open-then-new', mode: 'gate', steps: [['fork', 'a', 1], ['interrupt', 'a'], ['fork', 'b', 2], ['open']] },
      { id: 'rr/w26-delay-late-arrival-new-window', delay: 100, clock: true, steps: [['fork', 'a', 1], ['adjust', 100], ['fork', 'b', 2], ['adjust', 50], ['fork', 'c', 3], ['adjust', 50]] },
      { id: 'rr/w26-delay-batch-n', delay: 100, batchN: 2, clock: true, steps: [['fork', 'a', 1], ['fork', 'b', 2], ['fork', 'c', 3], ['adjust', 100]] },
      { id: 'rr/w26-delay-interrupt-during-window', delay: 100, mode: 'value', clock: true, steps: [['fork', 'a', 1], ['fork', 'b', 2], ['adjust', 40], ['interrupt', 'a'], ['adjust', 60]] },
      { id: 'rr/w26-die-entry-with-ok', steps: [['fork', 'a', 8], ['fork', 'b', 1], ['seq', 8], ['seq', 2]] },
      { id: 'rr/w26-index-mode-batches', mode: 'index', steps: [['fork', 'a', 3], ['fork', 'b', 4], ['fork', 'c', 3], ['settle'], ['seq', 5]] },
      { id: 'rr/w26-fail-all-sequential', mode: 'failAll', steps: [['seq', 1], ['seq', 2], ['fork', 'a', 3]] },
      { id: 'rr/w26-never-forks-interrupt-late', mode: 'never', steps: [['fork', 'a', 1], ['fork', 'b', 2], ['fork', 'c', 1], ['interrupt', 'c'], ['interrupt', 'b']] }
    )
    for (const spec of rrScripts) {
      out.push({ id: spec.id, op: "requestResolver", in: spec, out: await runRR(spec) })
    }
    return out
  }
}