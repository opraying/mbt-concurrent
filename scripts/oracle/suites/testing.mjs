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
            case "forkTimeout": {
              const eff = Effect.as(Effect.sleep(Duration.millis(step.sleepMs)), step.id).pipe(
                Effect.timeoutOption(Duration.millis(step.timeoutMs)),
                Effect.map((opt) => Option.isSome(opt) ? "some:" + opt.value : "none")
              )
              fibers[step.id] = yield* Effect.forkChild(eff)
              break
            }
            case "forkChained": {
              const eff = Effect.sleep(Duration.millis(step.ms1)).pipe(
                Effect.flatMap(() => Effect.sleep(Duration.millis(step.ms2))),
                Effect.as(step.id)
              )
              fibers[step.id] = yield* Effect.forkChild(eff)
              break
            }
            case "interrupt":
              yield* Fiber.interrupt(fibers[step.id])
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
      },
      {
        id: "clock/timeout-expires-exact",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 200, timeoutMs: 100 },
          { t: "adjust", ms: 100 }
        ]
      },
      {
        id: "clock/timeout-short-of-expiry",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 200, timeoutMs: 100 },
          { t: "adjust", ms: 99 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/timeout-sleep-wins",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 50, timeoutMs: 200 },
          { t: "adjust", ms: 50 },
          { t: "adjust", ms: 200 }
        ]
      },
      {
        id: "clock/timeout-past-both",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 500, timeoutMs: 100 },
          { t: "adjust", ms: 600 }
        ]
      },
      {
        id: "clock/timeout-setTime-expires",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 300, timeoutMs: 150 },
          { t: "setTime", ms: 150 }
        ]
      },
      {
        id: "clock/timeout-setTime-sleep-wins",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 100, timeoutMs: 300 },
          { t: "setTime", ms: 100 }
        ]
      },
      {
        id: "clock/timeout-two-racing",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 50, timeoutMs: 100 },
          { t: "forkTimeout", id: "b", sleepMs: 200, timeoutMs: 100 },
          { t: "adjust", ms: 50 },
          { t: "adjust", ms: 50 }
        ]
      },
      {
        id: "clock/timeout-1ms-sleep",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 1, timeoutMs: 100 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/interrupt-before-sleep",
        steps: [
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "adjust", ms: 50 },
          { t: "interrupt", id: "a" },
          { t: "adjust", ms: 100 }
        ]
      },
      {
        id: "clock/interrupt-one-of-two",
        steps: [
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "forkSleep", id: "b", ms: 100 },
          { t: "interrupt", id: "a" },
          { t: "adjust", ms: 100 }
        ]
      },
      {
        id: "clock/interrupt-after-done",
        steps: [
          { t: "forkSleep", id: "a", ms: 50 },
          { t: "adjust", ms: 50 },
          { t: "interrupt", id: "a" }
        ]
      },
      {
        id: "clock/interrupt-twice",
        steps: [
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "interrupt", id: "a" },
          { t: "interrupt", id: "a" },
          { t: "adjust", ms: 100 }
        ]
      },
      {
        id: "clock/interrupt-timeout-fiber",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 200, timeoutMs: 100 },
          { t: "adjust", ms: 40 },
          { t: "interrupt", id: "a" },
          { t: "adjust", ms: 200 }
        ]
      },
      {
        id: "clock/chained-sleep-stepped",
        steps: [
          { t: "forkChained", id: "a", ms1: 100, ms2: 150 },
          { t: "adjust", ms: 100 },
          { t: "adjust", ms: 100 },
          { t: "adjust", ms: 50 }
        ]
      },
      {
        id: "clock/chained-sleep-two-fibers",
        steps: [
          { t: "forkChained", id: "a", ms1: 50, ms2: 100 },
          { t: "forkChained", id: "b", ms1: 100, ms2: 50 },
          { t: "adjust", ms: 50 },
          { t: "adjust", ms: 50 },
          { t: "adjust", ms: 50 }
        ]
      },
      {
        id: "clock/chained-sleep-interrupt-mid",
        steps: [
          { t: "forkChained", id: "a", ms1: 100, ms2: 150 },
          { t: "adjust", ms: 100 },
          { t: "interrupt", id: "a" },
          { t: "adjust", ms: 200 }
        ]
      },
      {
        id: "clock/setTime-backward-then-forward",
        steps: [
          { t: "setTime", ms: 500 },
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "setTime", ms: 100 },
          { t: "adjust", ms: 499 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/sleep-after-setTime",
        steps: [
          { t: "setTime", ms: 1000 },
          { t: "forkSleep", id: "a", ms: 250 },
          { t: "adjust", ms: 249 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/three-same-deadline",
        steps: [
          { t: "forkSleep", id: "a", ms: 150 },
          { t: "forkSleep", id: "b", ms: 150 },
          { t: "forkSleep", id: "c", ms: 150 },
          { t: "adjust", ms: 149 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/staggered-with-interrupt",
        steps: [
          { t: "forkSleep", id: "a", ms: 50 },
          { t: "forkSleep", id: "b", ms: 100 },
          { t: "forkSleep", id: "c", ms: 150 },
          { t: "adjust", ms: 50 },
          { t: "interrupt", id: "b" },
          { t: "adjust", ms: 100 }
        ]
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
          const args = step.args !== undefined ? step.args : [step.msg]
          switch (step.t) {
            case "log":
              yield* Console.log(...args)
              break
            case "error":
              yield* Console.error(...args)
              break
            case "warn":
              yield* Console.warn(...args)
              break
            case "info":
              yield* Console.info(...args)
              break
            case "debug":
              yield* Console.debug(...args)
              break
            case "trace":
              yield* Console.trace(...args)
              break
            default:
              throw new Error("testing oracle: unknown console step " + step.t)
          }
        }
        const norm = (xs) => xs.map((x) => x === null ? "null" : String(x))
        return {
          log: norm(yield* TestConsole.logLines),
          error: norm(yield* TestConsole.errorLines),
          warn: norm(yield* TestConsole.warnLines),
          info: norm(yield* TestConsole.infoLines),
          debug: norm(yield* TestConsole.debugLines),
          trace: norm(yield* TestConsole.traceLines)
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
      { id: "console/spaces", steps: [{ t: "log", msg: "  leading" }, { t: "log", msg: "trailing  " }, { t: "log", msg: "a b c" }] },
      { id: "console/multi-arg-log", steps: [{ t: "log", args: ["a", "b", "c"] }] },
      { id: "console/multi-arg-mixed", steps: [{ t: "log", args: ["count", 42, true, false, null] }] },
      { id: "console/non-string-numbers", steps: [{ t: "info", args: [0, -1, 3.5] }] },
      { id: "console/non-string-error", steps: [{ t: "error", args: ["code", 500, false] }] },
      { id: "console/non-string-warn", steps: [{ t: "warn", args: [true, null, "warn"] }] },
      { id: "console/non-string-debug-trace", steps: [{ t: "debug", args: [1, 2] }, { t: "trace", args: [3, 4] }] },
      { id: "console/empty-args", steps: [{ t: "log", args: [] }, { t: "error", args: [] }] },
      { id: "console/newlines-tabs", steps: [{ t: "log", msg: "line1\nline2" }, { t: "warn", msg: "a\tb" }] },
      { id: "console/multi-arg-interleaved", steps: [{ t: "log", args: ["x", 1] }, { t: "error", args: ["y", 2] }, { t: "log", args: ["z", 3] }] },
      { id: "console/repeated-messages", steps: [{ t: "info", msg: "dup" }, { t: "info", msg: "dup" }, { t: "info", msg: "dup" }] },
      { id: "console/json-like-strings", steps: [{ t: "log", msg: "{\"a\":1}" }, { t: "debug", msg: "[1,2,3]" }] },
      { id: "console/all-levels-multi", steps: [{ t: "log", args: ["L", 1] }, { t: "error", args: ["E", 2] }, { t: "warn", args: ["W", 3] }, { t: "info", args: ["I", 4] }, { t: "debug", args: ["D", 5] }, { t: "trace", args: ["T", 6] }] }
    ]

    for (const spec of consoleScripts) {
      add(spec.id, "console", { steps: spec.steps }, await runConsole(spec.steps))
    }

    return cases
  }
}
