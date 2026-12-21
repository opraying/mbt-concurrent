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

        // ---- Wave 21 Stage 2B additions -------------------------------------
    const Schedule = await load("Schedule")
    const Random = await load("Random")

    const runClock2 = (steps) =>
      Effect.gen(function*() {
        const fibers = {}
        const log = []
        const snapshot = function*() {
          const now = yield* Clock.currentTimeMillis
          const status = {}
          for (const id of Object.keys(fibers).sort()) status[id] = pollDone(fibers[id])
          return { now, status }
        }
        const counter = (runs) =>
          Clock.currentTimeMillis.pipe(Effect.map((t) => {
            runs.push(t)
            return runs.length
          }))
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
            case "forkSleepThenTime":
              fibers[step.id] = yield* Effect.forkChild(
                Effect.sleep(Duration.millis(step.ms)).pipe(
                  Effect.flatMap(() => Clock.currentTimeMillis),
                  Effect.map(String)
                )
              )
              break
            case "forkRepeatSpaced": {
              const runs = []
              fibers[step.id] = yield* Effect.forkChild(
                Effect.repeat(counter(runs), { schedule: Schedule.spaced(Duration.millis(step.ms)), times: step.n }).pipe(
                  Effect.map(() => runs.join(","))
                )
              )
              break
            }
            case "forkRepeatRecurs": {
              const runs = []
              fibers[step.id] = yield* Effect.forkChild(
                Effect.repeat(counter(runs), Schedule.recurs(step.n)).pipe(Effect.map(() => runs.join(",")))
              )
              break
            }
            default:
              throw new Error("testing oracle: unknown clock step " + step.t)
          }
          log.push({ t: step.t, ...(step.id ? { id: step.id } : {}), ...(step.ms !== undefined ? { ms: step.ms } : {}), ...(yield* snapshot()) })
        }
        return { log }
      }).pipe(Effect.provide(TestClock.layer()), Effect.runPromise)

    const clock2Scripts = [
      {
        id: "clock/interleaved-timers-fork-order",
        steps: [
          { t: "forkSleep", id: "a", ms: 30 },
          { t: "forkSleep", id: "b", ms: 10 },
          { t: "forkSleep", id: "c", ms: 20 },
          { t: "adjust", ms: 10 },
          { t: "forkSleep", id: "d", ms: 15 },
          { t: "adjust", ms: 10 },
          { t: "adjust", ms: 10 },
          { t: "adjust", ms: 5 }
        ]
      },
      {
        id: "clock/interleaved-same-deadline-fork-order",
        steps: [
          { t: "forkSleep", id: "c", ms: 40 },
          { t: "forkSleep", id: "a", ms: 10 },
          { t: "forkSleep", id: "b", ms: 40 },
          { t: "adjust", ms: 10 },
          { t: "setTime", ms: 40 },
          { t: "forkSleep", id: "d", ms: 0 },
          { t: "adjust", ms: 0 }
        ]
      },
      {
        id: "clock/interleaved-interrupt-middle",
        steps: [
          { t: "forkSleep", id: "a", ms: 20 },
          { t: "forkSleep", id: "b", ms: 40 },
          { t: "forkSleep", id: "c", ms: 60 },
          { t: "adjust", ms: 20 },
          { t: "interrupt", id: "c" },
          { t: "forkSleep", id: "d", ms: 10 },
          { t: "adjust", ms: 10 },
          { t: "adjust", ms: 10 }
        ]
      },
      {
        id: "clock/sleep-then-current-time",
        steps: [
          { t: "forkSleepThenTime", id: "a", ms: 50 },
          { t: "adjust", ms: 50 },
          { t: "forkSleepThenTime", id: "b", ms: 25 },
          { t: "adjust", ms: 24 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/setTime-then-current-time",
        steps: [
          { t: "setTime", ms: 1000 },
          { t: "forkSleepThenTime", id: "a", ms: 5 },
          { t: "setTime", ms: 1005 },
          { t: "forkSleepThenTime", id: "b", ms: 0 },
          { t: "adjust", ms: 0 }
        ]
      },
      {
        id: "clock/negative-sleep",
        steps: [
          { t: "forkSleep", id: "a", ms: -5 },
          { t: "forkSleep", id: "b", ms: 0 },
          { t: "adjust", ms: 0 },
          { t: "forkSleep", id: "c", ms: 10 },
          { t: "adjust", ms: 10 }
        ]
      },
      {
        id: "clock/negative-sleep-set-time",
        steps: [{ t: "forkSleep", id: "a", ms: -10 }, { t: "setTime", ms: 0 }]
      },
      {
        id: "clock/zero-sleep-two-then-later",
        steps: [
          { t: "forkSleep", id: "a", ms: 0 },
          { t: "forkSleep", id: "b", ms: 0 },
          { t: "adjust", ms: 0 },
          { t: "forkSleep", id: "c", ms: 0 },
          { t: "setTime", ms: 0 }
        ]
      },
      {
        id: "clock/repeat-spaced-times",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 100, n: 2 },
          { t: "adjust", ms: 100 },
          { t: "adjust", ms: 99 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/repeat-spaced-two-fibers",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 50, n: 3 },
          { t: "forkRepeatSpaced", id: "b", ms: 80, n: 1 },
          { t: "adjust", ms: 50 },
          { t: "adjust", ms: 30 },
          { t: "adjust", ms: 20 },
          { t: "adjust", ms: 50 },
          { t: "interrupt", id: "a" }
        ]
      },
      {
        id: "clock/repeat-recurs",
        steps: [
          { t: "forkRepeatRecurs", id: "a", n: 3 },
          { t: "adjust", ms: 0 },
          { t: "forkRepeatRecurs", id: "b", n: 0 },
          { t: "adjust", ms: 0 }
        ]
      },
      // Wave 22: step-by-step wake-time observation, single-adjust repeat(spaced), negative sleep/adjust
      {
        id: "clock/wake-time-single-overshoot",
        steps: [
          { t: "forkSleepThenTime", id: "a", ms: 100 },
          { t: "adjust", ms: 500 }
        ]
      },
      {
        id: "clock/wake-time-multiple-overshoot",
        steps: [
          { t: "forkSleepThenTime", id: "a", ms: 50 },
          { t: "forkSleepThenTime", id: "b", ms: 120 },
          { t: "forkSleepThenTime", id: "c", ms: 200 },
          { t: "adjust", ms: 1000 }
        ]
      },
      {
        id: "clock/wake-time-same-deadline-overshoot",
        steps: [
          { t: "forkSleepThenTime", id: "a", ms: 150 },
          { t: "forkSleepThenTime", id: "b", ms: 150 },
          { t: "forkSleepThenTime", id: "c", ms: 150 },
          { t: "adjust", ms: 400 }
        ]
      },
      {
        id: "clock/wake-time-after-setTime",
        steps: [
          { t: "setTime", ms: 1000 },
          { t: "forkSleepThenTime", id: "a", ms: 250 },
          { t: "adjust", ms: 600 }
        ]
      },
      {
        id: "clock/wake-time-setTime-overshoot",
        steps: [
          { t: "forkSleepThenTime", id: "a", ms: 80 },
          { t: "setTime", ms: 500 }
        ]
      },
      {
        id: "clock/wake-time-zero-sleep-overshoot",
        steps: [
          { t: "forkSleepThenTime", id: "a", ms: 0 },
          { t: "adjust", ms: 250 }
        ]
      },
      {
        id: "clock/wake-time-negative-sleep-overshoot",
        steps: [
          { t: "forkSleepThenTime", id: "a", ms: -50 },
          { t: "adjust", ms: 250 }
        ]
      },
      {
        id: "clock/repeat-spaced-single-large-adjust",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 100, n: 4 },
          { t: "adjust", ms: 500 }
        ]
      },
      {
        id: "clock/repeat-spaced-exact-single-adjust",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 100, n: 3 },
          { t: "adjust", ms: 300 }
        ]
      },
      {
        id: "clock/repeat-spaced-partial-then-rest",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 100, n: 4 },
          { t: "adjust", ms: 250 },
          { t: "adjust", ms: 200 }
        ]
      },
      {
        id: "clock/repeat-spaced-setTime-drives-all",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 50, n: 4 },
          { t: "setTime", ms: 250 }
        ]
      },
      {
        id: "clock/repeat-spaced-two-interleaved-single-adjust",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 50, n: 3 },
          { t: "forkRepeatSpaced", id: "b", ms: 70, n: 2 },
          { t: "adjust", ms: 300 }
        ]
      },
      {
        id: "clock/repeat-spaced-zero-interval",
        steps: [
          { t: "forkRepeatSpaced", id: "a", ms: 0, n: 3 },
          { t: "adjust", ms: 0 }
        ]
      },
      {
        id: "clock/repeat-spaced-after-setTime",
        steps: [
          { t: "setTime", ms: 1000 },
          { t: "forkRepeatSpaced", id: "a", ms: 100, n: 2 },
          { t: "adjust", ms: 250 }
        ]
      },
      {
        id: "clock/chained-sleep-single-large-adjust",
        steps: [
          { t: "forkChained", id: "a", ms1: 100, ms2: 150 },
          { t: "adjust", ms: 300 }
        ]
      },
      {
        id: "clock/chained-sleep-exact-single-adjust",
        steps: [
          { t: "forkChained", id: "a", ms1: 100, ms2: 150 },
          { t: "adjust", ms: 250 }
        ]
      },
      {
        id: "clock/chained-sleep-partial-single-adjust",
        steps: [
          { t: "forkChained", id: "a", ms1: 100, ms2: 150 },
          { t: "adjust", ms: 249 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/chained-sleep-setTime-overshoot",
        steps: [
          { t: "forkChained", id: "a", ms1: 60, ms2: 90 },
          { t: "setTime", ms: 200 }
        ]
      },
      {
        id: "clock/chained-sleep-zero-then-positive",
        steps: [
          { t: "forkChained", id: "a", ms1: 0, ms2: 100 },
          { t: "adjust", ms: 99 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/chained-sleep-positive-then-zero",
        steps: [
          { t: "forkChained", id: "a", ms1: 100, ms2: 0 },
          { t: "adjust", ms: 100 }
        ]
      },
      {
        id: "clock/negative-sleep-adjust-zero",
        steps: [
          { t: "forkSleep", id: "a", ms: -100 },
          { t: "adjust", ms: 0 }
        ]
      },
      {
        id: "clock/negative-sleep-two-fibers",
        steps: [
          { t: "forkSleep", id: "a", ms: -5 },
          { t: "forkSleep", id: "b", ms: -50 },
          { t: "adjust", ms: 0 }
        ]
      },
      {
        id: "clock/negative-and-positive-sleep",
        steps: [
          { t: "forkSleep", id: "a", ms: -10 },
          { t: "forkSleep", id: "b", ms: 50 },
          { t: "adjust", ms: 25 },
          { t: "adjust", ms: 25 }
        ]
      },
      {
        id: "clock/negative-adjust-moves-back",
        steps: [
          { t: "setTime", ms: 500 },
          { t: "adjust", ms: -100 },
          { t: "adjust", ms: 50 }
        ]
      },
      {
        id: "clock/negative-adjust-keeps-future-sleep",
        steps: [
          { t: "setTime", ms: 500 },
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "adjust", ms: -200 },
          { t: "adjust", ms: 299 },
          { t: "adjust", ms: 1 }
        ]
      },
      {
        id: "clock/timeout-overshoot-wins",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 100, timeoutMs: 200 },
          { t: "adjust", ms: 500 }
        ]
      },
      {
        id: "clock/timeout-overshoot-expires",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 300, timeoutMs: 100 },
          { t: "adjust", ms: 500 }
        ]
      },
      {
        id: "clock/timeout-zero-sleep",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 0, timeoutMs: 100 },
          { t: "adjust", ms: 0 }
        ]
      },
      {
        id: "clock/timeout-interleaved-three",
        steps: [
          { t: "forkTimeout", id: "a", sleepMs: 50, timeoutMs: 100 },
          { t: "forkTimeout", id: "b", sleepMs: 200, timeoutMs: 100 },
          { t: "forkTimeout", id: "c", sleepMs: 150, timeoutMs: 150 },
          { t: "adjust", ms: 75 },
          { t: "adjust", ms: 50 },
          { t: "adjust", ms: 50 }
        ]
      },
      {
        id: "clock/interrupt-before-adjust",
        steps: [
          { t: "forkSleep", id: "a", ms: 100 },
          { t: "interrupt", id: "a" },
          { t: "adjust", ms: 100 }
        ]
      },
      {
        id: "clock/interrupt-zero-sleep-before-adjust",
        steps: [
          { t: "forkSleep", id: "a", ms: 0 },
          { t: "interrupt", id: "a" },
          { t: "adjust", ms: 0 }
        ]
      },
      {
        id: "clock/setTime-same-timestamp",
        steps: [
          { t: "setTime", ms: 200 },
          { t: "forkSleep", id: "a", ms: 50 },
          { t: "setTime", ms: 200 },
          { t: "setTime", ms: 250 }
        ]
      }
    ]
    for (const spec of clock2Scripts) {
      add(spec.id, "clock", { steps: spec.steps }, await runClock2(spec.steps))
    }

    // TestConsole: steps may carry "read": true to snapshot every *Lines reader
    // after that step (recorded under "reads"), and "clear" empties the capture.
    const runConsole2 = (steps) =>
      Effect.gen(function*() {
        const reads = []
        const norm = (xs) => xs.map((x) => x === null ? "null" : String(x))
        const readAll = function*() {
          return {
            log: norm(yield* TestConsole.logLines),
            error: norm(yield* TestConsole.errorLines),
            warn: norm(yield* TestConsole.warnLines),
            info: norm(yield* TestConsole.infoLines),
            debug: norm(yield* TestConsole.debugLines),
            trace: norm(yield* TestConsole.traceLines)
          }
        }
        for (const step of steps) {
          const args = step.args !== undefined ? step.args : [step.msg]
          switch (step.t) {
            case "log": yield* Console.log(...args); break
            case "error": yield* Console.error(...args); break
            case "warn": yield* Console.warn(...args); break
            case "info": yield* Console.info(...args); break
            case "debug": yield* Console.debug(...args); break
            case "trace": yield* Console.trace(...args); break
            case "read": reads.push(yield* readAll()); break
            case "clear":
              // Effect's TestConsole has no reset, so nothing to drain here; the
              // recorded reads show whether captured lines survive a clear.
              yield* Console.clear
              break
            default:
              throw new Error("testing oracle: unknown console step " + step.t)
          }
        }
        return { ...(yield* readAll()), reads }
      }).pipe(Effect.provide(TestConsole.layer), Effect.runPromise)

    const console2Scripts = [
      {
        id: "console/read-between-writes",
        steps: [
          { t: "read" },
          { t: "log", msg: "a" },
          { t: "read" },
          { t: "error", msg: "b" },
          { t: "warn", msg: "c" },
          { t: "read" },
          { t: "read" }
        ]
      },
      {
        id: "console/all-levels-read-each",
        steps: [
          { t: "debug", msg: "d1" }, { t: "read" },
          { t: "info", msg: "i1" }, { t: "read" },
          { t: "warn", msg: "w1" }, { t: "read" },
          { t: "error", msg: "e1" }, { t: "read" },
          { t: "log", msg: "l1" }, { t: "read" },
          { t: "trace", msg: "t1" }, { t: "read" }
        ]
      },
      {
        id: "console/multi-arg-levels-mixed",
        steps: [
          { t: "debug", args: ["d", 1, true] },
          { t: "info", args: [] },
          { t: "warn", args: ["w", null] },
          { t: "error", args: [false, 0] },
          { t: "log", args: ["x", "y"] },
          { t: "read" }
        ]
      },
      {
        id: "console/unicode-levels",
        steps: [
          { t: "debug", msg: "调试" },
          { t: "error", msg: "エラー" },
          { t: "trace", msg: "🚀🌙" },
          { t: "info", msg: "ñ" },
          { t: "read" }
        ]
      },
      {
        id: "console/long-and-special",
        steps: [
          { t: "log", msg: "x".repeat(200) },
          { t: "warn", msg: "quote\"and'quote" },
          { t: "error", msg: "back\\slash" },
          { t: "read" }
        ]
      },
      {
        id: "console/interleaved-reads-levels",
        steps: [
          { t: "info", msg: "1" },
          { t: "debug", msg: "2" },
          { t: "read" },
          { t: "info", msg: "3" },
          { t: "trace", msg: "4" },
          { t: "debug", msg: "5" },
          { t: "read" }
        ]
      },
      { id: "console/clear-retains-history", steps: [{ t: "log", msg: "before" }, { t: "clear" }, { t: "log", msg: "after" }, { t: "read" }] },
      { id: "console/empty-strings-all-levels", steps: [{ t: "log", msg: "" }, { t: "error", msg: "" }, { t: "warn", msg: "" }, { t: "info", msg: "" }, { t: "debug", msg: "" }, { t: "trace", msg: "" }, { t: "read" }] },
      { id: "console/newlines-and-tabs", steps: [{ t: "log", msg: "a\nb\tc" }, { t: "warn", msg: "line1\r\nline2" }, { t: "read" }] },
      { id: "console/numbers-and-booleans", steps: [{ t: "log", args: [0, -1, 3.5, true, false] }, { t: "info", args: [42] }, { t: "read" }] },
      { id: "console/repeated-same-message", steps: [{ t: "warn", msg: "dup" }, { t: "warn", msg: "dup" }, { t: "warn", msg: "dup" }, { t: "read" }] },
      { id: "console/only-errors", steps: [{ t: "error", msg: "e1" }, { t: "error", msg: "e2" }, { t: "read" }] },
      { id: "console/only-trace", steps: [{ t: "trace", msg: "t1" }, { t: "trace", msg: "t2" }, { t: "read" }] },
      { id: "console/read-empty-twice", steps: [{ t: "read" }, { t: "read" }] },
      { id: "console/null-and-empty-args", steps: [{ t: "log", args: [null, "", null] }, { t: "error", args: [] }, { t: "read" }] },
      { id: "console/alternating-log-error", steps: [{ t: "log", msg: "l1" }, { t: "error", msg: "e1" }, { t: "read" }, { t: "log", msg: "l2" }, { t: "error", msg: "e2" }, { t: "read" }] }
    ]
    for (const spec of console2Scripts) {
      add(spec.id, "console2", { steps: spec.steps }, await runConsole2(spec.steps))
    }

    // Seeded Random: Effect uses ISAAC and MoonBit uses SplitMix64, so only
    // shared deterministic properties are recorded, never raw sequences.
    const runRandom = (spec) =>
      Effect.gen(function*() {
        const draws = (n) => Effect.all(Array.from({ length: n }, () => Random.next))
        const seqA = yield* draws(spec.count).pipe(Random.withSeed(spec.seed))
        const seqB = yield* draws(spec.count).pipe(Random.withSeed(spec.seed))
        const seqC = yield* draws(spec.count).pipe(Random.withSeed(spec.otherSeed))
        const unit = seqA.concat(seqC)
        const ranges = []
        for (const [lo, hi] of spec.ranges) {
          const xs = yield* Effect.all(
            Array.from({ length: spec.count }, () => Random.nextIntBetween(lo, hi, { halfOpen: true }))
          ).pipe(Random.withSeed(spec.seed))
          ranges.push({
            lo,
            hi,
            allInRange: xs.every((x) => Number.isInteger(x) && x >= lo && x < hi)
          })
        }
        const equal = []
        for (const x of spec.equals) {
          const xs = yield* Effect.all(
            Array.from({ length: 4 }, () => Random.nextIntBetween(x, x))
          ).pipe(Random.withSeed(spec.seed))
          equal.push(xs.every((v) => v === x))
        }
        const shuffled = yield* Random.shuffle(spec.items).pipe(Random.withSeed(spec.seed))
        const shuffledAgain = yield* Random.shuffle(spec.items).pipe(Random.withSeed(spec.seed))
        const shuffledOther = yield* Random.shuffle(spec.items).pipe(Random.withSeed(spec.otherSeed))
        const sorted = (xs) => [...xs].sort((a, b) => a - b)
        return {
          sameSeedIdentical: JSON.stringify(seqA) === JSON.stringify(seqB),
          differentSeedDiffers: JSON.stringify(seqA) !== JSON.stringify(seqC),
          nextInUnitInterval: unit.every((x) => x >= 0 && x < 1),
          ranges,
          equalBounds: equal,
          shuffleSameSorted: JSON.stringify(sorted(shuffled)) === JSON.stringify(sorted(spec.items)),
          shuffleLength: shuffled.length === spec.items.length,
          shuffleSameSeedIdentical: JSON.stringify(shuffled) === JSON.stringify(shuffledAgain),
          shuffleOtherSeedLength: shuffledOther.length === spec.items.length
        }
      }).pipe(Effect.runPromise)

    const randomScripts = [
      { id: "random/seed-1", seed: 1, otherSeed: 2, count: 16, ranges: [[0, 10], [5, 6], [-5, 5]], equals: [0, 7, -3], items: [1, 2, 3, 4, 5, 6, 7, 8] },
      { id: "random/seed-42", seed: 42, otherSeed: 43, count: 32, ranges: [[1, 100], [-10, -1], [0, 2]], equals: [42, -1], items: [9, 8, 7, 6, 5] },
      { id: "random/seed-0", seed: 0, otherSeed: 1, count: 8, ranges: [[0, 1], [3, 4]], equals: [0], items: [1, 1, 2, 2, 3] },
      { id: "random/seed-large", seed: 123456789, otherSeed: 987654321, count: 64, ranges: [[-100, 100], [10, 20]], equals: [100, -100], items: [5, 4, 3, 2, 1, 0] },
      { id: "random/seed-7-small-items", seed: 7, otherSeed: 8, count: 12, ranges: [[0, 3]], equals: [3], items: [1, 2] },
      { id: "random/seed-99-single-item", seed: 99, otherSeed: 100, count: 10, ranges: [[-1, 1]], equals: [-7], items: [4] },
      { id: "random/seed-empty-items", seed: 11, otherSeed: 12, count: 8, ranges: [[0, 5]], equals: [0], items: [] },
      { id: "random/seed-neg-range", seed: 23, otherSeed: 24, count: 20, ranges: [[-50, -10], [-2, 0]], equals: [-50, -1], items: [-3, -2, -1, 0, 1] },
      { id: "random/seed-wide-range", seed: 777, otherSeed: 778, count: 24, ranges: [[-1000, 1000], [0, 10000]], equals: [999], items: [10, 20, 30, 40, 50, 60] },
      { id: "random/seed-duplicates-shuffle", seed: 314, otherSeed: 315, count: 12, ranges: [[0, 4]], equals: [2], items: [7, 7, 7, 7] },
      { id: "random/seed-2026", seed: 2026, otherSeed: 2027, count: 16, ranges: [[1, 7], [0, 2]], equals: [1, 6], items: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10] },
      { id: "random/seed-max-small", seed: 65535, otherSeed: 65536, count: 16, ranges: [[0, 256]], equals: [128], items: [3, 1, 4, 1, 5, 9, 2, 6] },
      { id: "random/seed-consecutive", seed: 1000, otherSeed: 1001, count: 10, ranges: [[-10, 10]], equals: [-10, 10], items: [0, 1, 2] },
      { id: "random/seed-single-step-ranges", seed: 55, otherSeed: 56, count: 15, ranges: [[0, 1], [-1, 0], [99, 100]], equals: [0, -1, 99], items: [8, 6, 7, 5] }
    ]
    for (const spec of randomScripts) {
      const out = await runRandom(spec)
      add(spec.id, "random", spec, out)
    }


    return cases
  }
}
