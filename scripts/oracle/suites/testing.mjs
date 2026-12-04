// Testing: Effect 4.2.0 TestClock and TestConsole. TestClock cases fork
// sleeps, then adjust / setTime, and record the clock time plus which fibers
// have completed. TestConsole cases write single-string log/error/warn/info/
// debug/trace messages and record the *Lines readers. TestTerminal is already
// covered by the platform suite; Gen sample / shrink sequences are not
// recorded (Effect Arbitrary uses a different generator than Testing.Gen).
// The MoonBit side replays the scripts in Testing/oracle_testing_test.mbt.

export const suite = {
  name: "testing",
  pkg: "Testing",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Fiber = await load("Fiber")
    const Option = await load("Option")
    const Clock = await load("Clock")
    const Console = await load("Console")
    const Duration = await load("Duration")
    const TestClock = await load("testing/TestClock")
    const TestConsole = await load("testing/TestConsole")
    const cases = []
    const add = (id, op, input, out) => cases.push({ id, op, in: input, out })

    const pollDone = (fiber) => {
      const ex = fiber.pollUnsafe()
      if (ex === undefined) return { done: false }
      if (Exit.isSuccess(ex)) return { done: true, ok: ex.value ?? null }
      return { done: true, interrupted: Exit.hasInterrupts(ex), fail: Exit.hasFails(ex), die: Exit.hasDies(ex) }
    }

    const runClock = (steps) =>
      Effect.gen(function*() {
        const fibers = {}
        const log = []
        const snapshot = function*() {
          const now = yield* Clock.currentTimeMillis
          const status = {}
          for (const id of Object.keys(fibers).sort()) status[id] = pollDone(fibers[id])
          return { now, status }
        }
        for (const step of steps) {
          switch (step.t) {
            case "forkSleep":
              fibers[step.id] = yield* Effect.forkChild(Effect.as(Effect.sleep(Duration.millis(step.ms)), step.id))
              break
            case "adjust":
              yield* TestClock.adjust(Duration.millis(step.ms))
              break
            case "setTime":
              yield* TestClock.setTime(step.ms)
              break
            default:
              throw new Error("testing oracle: unknown clock step " + step.t)
          }
          log.push({ t: step.t, ...(step.id ? { id: step.id } : {}), ...(step.ms !== undefined ? { ms: step.ms } : {}), ...(yield* snapshot()) })
        }
        return { log }
      }).pipe(Effect.provide(TestClock.layer()), Effect.runPromise)

    const clockScripts = [
      { id: "clock/now-at-epoch", steps: [] },
      { id: "clock/adjust-only", steps: [{ t: "adjust", ms: 1000 }] },
      { id: "clock/adjust-zero", steps: [{ t: "adjust", ms: 0 }] },
      { id: "clock/setTime-forward", steps: [{ t: "setTime", ms: 5000 }] },
      { id: "clock/setTime-then-adjust", steps: [{ t: "setTime", ms: 100 }, { t: "adjust", ms: 50 }] },
      { id: "clock/setTime-backward", steps: [{ t: "setTime", ms: 1000 }, { t: "setTime", ms: 200 }] },
      { id: "clock/sleep-exact", steps: [{ t: "forkSleep", id: "a", ms: 100 }, { t: "adjust", ms: 100 }] },
      { id: "clock/sleep-short-of", steps: [{ t: "forkSleep", id: "a", ms: 100 }, { t: "adjust", ms: 99 }] },
      { id: "clock/sleep-past", steps: [{ t: "forkSleep", id: "a", ms: 100 }, { t: "adjust", ms: 250 }] },
      {
        id: "clock/two-sleeps-staggered",
        steps: [
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "forkSleep", id: "b", ms: 250 },
          { t: "adjust", ms: 100 },
          { t: "adjust", ms: 150 }
        ]
      },
      {
        id: "clock/two-sleeps-same-deadline",
        steps: [
          { t: "forkSleep", id: "a", ms: 200 },
          { t: "forkSleep", id: "b", ms: 200 },
          { t: "adjust", ms: 200 }
        ]
      },
      {
        id: "clock/three-sleeps-partial",
        steps: [
          { t: "forkSleep", id: "a", ms: 10 },
          { t: "forkSleep", id: "b", ms: 20 },
          { t: "forkSleep", id: "c", ms: 30 },
          { t: "adjust", ms: 20 },
          { t: "adjust", ms: 10 }
        ]
      },
      {
        id: "clock/setTime-wakes-sleep",
        steps: [{ t: "forkSleep", id: "a", ms: 500 }, { t: "setTime", ms: 500 }]
      },
      {
        id: "clock/setTime-short-of-sleep",
        steps: [{ t: "forkSleep", id: "a", ms: 500 }, { t: "setTime", ms: 499 }]
      },
      {
        id: "clock/adjust-in-steps",
        steps: [
          { t: "forkSleep", id: "a", ms: 300 },
          { t: "adjust", ms: 100 },
          { t: "adjust", ms: 100 },
          { t: "adjust", ms: 100 }
        ]
      },
      {
        id: "clock/later-sleep-after-adjust",
        steps: [
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "adjust", ms: 100 },
          { t: "forkSleep", id: "b", ms: 50 },
          { t: "adjust", ms: 50 }
        ]
      },
      {
        id: "clock/hour",
        steps: [{ t: "forkSleep", id: "a", ms: 3_600_000 }, { t: "adjust", ms: 3_600_000 }]
      },
      {
        id: "clock/zero-sleep",
        steps: [{ t: "forkSleep", id: "a", ms: 0 }, { t: "adjust", ms: 0 }]
      }
    ]

    for (const spec of clockScripts) {
      const steps = spec.steps
      // A script with no steps still records the initial clock time.
      const runSteps = steps.length === 0 ? [{ t: "adjust", ms: 0 }] : steps
      const id = spec.id
      const out = await runClock(runSteps)
      add(id, "clock", { steps: runSteps }, out)
    }

    const runConsole = (steps) =>
      Effect.gen(function*() {
        for (const step of steps) {
          const msg = step.msg
          switch (step.t) {
            case "log":
              yield* Console.log(msg)
              break
            case "error":
              yield* Console.error(msg)
              break
            case "warn":
              yield* Console.warn(msg)
              break
            case "info":
              yield* Console.info(msg)
              break
            case "debug":
              yield* Console.debug(msg)
              break
            case "trace":
              yield* Console.trace(msg)
              break
            default:
              throw new Error("testing oracle: unknown console step " + step.t)
          }
        }
        return {
          log: yield* TestConsole.logLines,
          error: yield* TestConsole.errorLines,
          warn: yield* TestConsole.warnLines,
          info: yield* TestConsole.infoLines,
          debug: yield* TestConsole.debugLines,
          trace: yield* TestConsole.traceLines
        }
      }).pipe(Effect.provide(TestConsole.layer), Effect.runPromise)

    const consoleScripts = [
      { id: "console/empty", steps: [] },
      { id: "console/log-one", steps: [{ t: "log", msg: "hello" }] },
      { id: "console/log-many", steps: [{ t: "log", msg: "a" }, { t: "log", msg: "b" }, { t: "log", msg: "c" }] },
      { id: "console/error", steps: [{ t: "error", msg: "boom" }] },
      { id: "console/warn", steps: [{ t: "warn", msg: "careful" }] },
      { id: "console/info", steps: [{ t: "info", msg: "fyi" }] },
      { id: "console/debug", steps: [{ t: "debug", msg: "dbg" }] },
      { id: "console/trace", steps: [{ t: "trace", msg: "trc" }] },
      {
        id: "console/all-levels",
        steps: [
          { t: "log", msg: "L" },
          { t: "error", msg: "E" },
          { t: "warn", msg: "W" },
          { t: "info", msg: "I" },
          { t: "debug", msg: "D" },
          { t: "trace", msg: "T" }
        ]
      },
      {
        id: "console/interleaved",
        steps: [
          { t: "log", msg: "1" },
          { t: "error", msg: "2" },
          { t: "log", msg: "3" },
          { t: "warn", msg: "4" },
          { t: "error", msg: "5" }
        ]
      },
      { id: "console/empty-string", steps: [{ t: "log", msg: "" }, { t: "error", msg: "" }] },
      { id: "console/unicode", steps: [{ t: "log", msg: "你好" }, { t: "info", msg: "café" }, { t: "warn", msg: "🙂" }] },
      { id: "console/spaces", steps: [{ t: "log", msg: "  leading" }, { t: "log", msg: "trailing  " }, { t: "log", msg: "a b c" }] }
    ]

    for (const spec of consoleScripts) {
      add(spec.id, "console", { steps: spec.steps }, await runConsole(spec.steps))
    }

    return cases
  }
}
