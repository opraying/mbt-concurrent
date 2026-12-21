// Async: Effect 4.2.0 Task combinators, Deferred, Latch, Semaphore, Fiber
// and TestClock-driven sleep / timeout_option / race. Every case is a
// deterministic script whose Exit (or primitive snapshot) is recorded from
// Effect and replayed in Async/oracle_async_test.mbt. Scheduling-dependent
// interleavings (two already-running races, merge order) are avoided; time
// is advanced with TestClock.layer.

export const suite = {
  name: "async",
  pkg: "Async",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Fiber = await load("Fiber")
    const Option = await load("Option")
    const Duration = await load("Duration")
    const Deferred = await load("Deferred")
    const Latch = await load("Latch")
    const Semaphore = await load("Semaphore")
    const Clock = await load("Clock")
    const TestClock = await load("testing/TestClock")

    const encError = (e) => {
      if (e === undefined || e === null) return null
      if (typeof e === "string" || typeof e === "number" || typeof e === "boolean") return e
      if (typeof e === "object" && typeof e._tag === "string") return e._tag
      if (typeof e === "object" && typeof e.message === "string") return e.message
      return String(e)
    }
    const encValue = (v) => {
      if (v === undefined) return null
      if (v && typeof v === "object" && (v._tag === "Some" || v._tag === "None")) {
        return v._tag === "None" ? null : encValue(v.value)
      }
      return v
    }
    const encExit = (exit) => {
      if (Exit.isSuccess(exit)) return { ok: encValue(exit.value) }
      if (Exit.hasFails(exit)) {
        const r = exit.cause.reasons.find((x) => x._tag === "Fail")
        return { err: encError(r?.error) }
      }
      if (Exit.hasDies(exit)) {
        const r = exit.cause.reasons.find((x) => x._tag === "Die")
        const d = r?.defect
        return { die: typeof d === "string" ? d : d && typeof d.message === "string" ? d.message : String(d) }
      }
      return { interrupted: true }
    }

    const runExit = (eff) => Effect.runPromise(Effect.exit(eff)).then(encExit)

    const cases = []
    const add = (id, op, input, out) => cases.push({ id, op, in: input, out })

    // ---- Task combinators on already-completed values --------------------
    const taskOf = (spec) => {
      switch (spec.t) {
        case "succeed": return Effect.succeed(spec.v)
        case "fail": return Effect.fail(spec.e)
        case "die": return Effect.die(spec.e)
        case "sync": return Effect.sync(() => spec.v)
        case "fromOption": return Effect.fromOption(spec.v === null ? Option.none() : Option.some(spec.v))
        case "fromResult": return spec.ok !== undefined ? Effect.succeed(spec.ok) : Effect.fail(spec.err)
        default: throw new Error("async oracle: unknown task " + spec.t)
      }
    }

    const applyTask = (base, op) => {
      switch (op.t) {
        case "map": return Effect.map(base, (x) => x + op.n)
        case "as": return Effect.as(base, op.v)
        case "mapError": return Effect.mapError(base, (e) => "m:" + e)
        case "flip": return Effect.flip(base)
        case "option": return Effect.map(Effect.option(base), (o) => o && o._tag === "None" ? null : (o.value ?? o))
        case "isSuccess": return Effect.isSuccess(base)
        case "isFailure": return Effect.isFailure(base)
        case "catchAll": return Effect.catch(base, (e) => Effect.succeed("caught:" + e))
        case "orElse": return Effect.catch(base, () => taskOf(op.alt))
        case "flatMap": return Effect.flatMap(base, (x) => taskOf({ t: "succeed", v: x + op.n }))
        case "filterOrFail": return Effect.filterOrFail(base, (x) => x >= op.min, (x) => "small:" + x)
        case "zip": return Effect.zip(base, taskOf(op.other))
        case "all": return Effect.all((op.items ?? []).map(taskOf))
        case "allResult": return Effect.all((op.items ?? []).map(taskOf), { mode: "result" })
        case "firstSuccessOf": return Effect.firstSuccessOf((op.items ?? []).map(taskOf))
        default: throw new Error("async oracle: unknown combinator " + op.t)
      }
    }

    const taskCases = [
      { id: "task/succeed", base: { t: "succeed", v: 7 }, ops: [] },
      { id: "task/fail", base: { t: "fail", e: "boom" }, ops: [] },
      { id: "task/sync", base: { t: "sync", v: 3 }, ops: [] },
      { id: "task/fromOption-some", base: { t: "fromOption", v: 11 }, ops: [] },
      { id: "task/fromOption-none", base: { t: "fromOption", v: null }, ops: [] },
      { id: "task/map", base: { t: "succeed", v: 10 }, ops: [{ t: "map", n: 5 }] },
      { id: "task/map-fail", base: { t: "fail", e: "x" }, ops: [{ t: "map", n: 5 }] },
      { id: "task/as", base: { t: "succeed", v: 1 }, ops: [{ t: "as", v: "ok" }] },
      { id: "task/as-fail", base: { t: "fail", e: "x" }, ops: [{ t: "as", v: "ok" }] },
      { id: "task/mapError", base: { t: "fail", e: "x" }, ops: [{ t: "mapError" }] },
      { id: "task/mapError-succeed", base: { t: "succeed", v: 1 }, ops: [{ t: "mapError" }] },
      { id: "task/flip-fail", base: { t: "fail", e: "x" }, ops: [{ t: "flip" }] },
      { id: "task/flip-succeed", base: { t: "succeed", v: 2 }, ops: [{ t: "flip" }] },
      { id: "task/option-ok", base: { t: "succeed", v: 4 }, ops: [{ t: "option" }] },
      { id: "task/option-err", base: { t: "fail", e: "x" }, ops: [{ t: "option" }] },
      { id: "task/isSuccess-ok", base: { t: "succeed", v: 1 }, ops: [{ t: "isSuccess" }] },
      { id: "task/isSuccess-err", base: { t: "fail", e: "x" }, ops: [{ t: "isSuccess" }] },
      { id: "task/isFailure-ok", base: { t: "succeed", v: 1 }, ops: [{ t: "isFailure" }] },
      { id: "task/isFailure-err", base: { t: "fail", e: "x" }, ops: [{ t: "isFailure" }] },
      { id: "task/catchAll", base: { t: "fail", e: "x" }, ops: [{ t: "catchAll" }] },
      { id: "task/catchAll-ok", base: { t: "succeed", v: 9 }, ops: [{ t: "catchAll" }] },
      { id: "task/orElse-fail", base: { t: "fail", e: "x" }, ops: [{ t: "orElse", alt: { t: "succeed", v: 8 } }] },
      { id: "task/orElse-ok", base: { t: "succeed", v: 1 }, ops: [{ t: "orElse", alt: { t: "succeed", v: 8 } }] },
      { id: "task/flatMap", base: { t: "succeed", v: 6 }, ops: [{ t: "flatMap", n: 4 }] },
      { id: "task/flatMap-fail", base: { t: "fail", e: "x" }, ops: [{ t: "flatMap", n: 4 }] },
      { id: "task/filterOrFail-pass", base: { t: "succeed", v: 10 }, ops: [{ t: "filterOrFail", min: 5 }] },
      { id: "task/filterOrFail-fail", base: { t: "succeed", v: 2 }, ops: [{ t: "filterOrFail", min: 5 }] },
      { id: "task/zip-ok", base: { t: "succeed", v: 1 }, ops: [{ t: "zip", other: { t: "succeed", v: 2 } }] },
      { id: "task/zip-left-fail", base: { t: "fail", e: "L" }, ops: [{ t: "zip", other: { t: "succeed", v: 2 } }] },
      { id: "task/zip-right-fail", base: { t: "succeed", v: 1 }, ops: [{ t: "zip", other: { t: "fail", e: "R" } }] },
      { id: "task/all-ok", base: { t: "succeed", v: 0 }, ops: [{ t: "all", items: [{ t: "succeed", v: 1 }, { t: "succeed", v: 2 }, { t: "succeed", v: 3 }] }] },
      { id: "task/all-fail", base: { t: "succeed", v: 0 }, ops: [{ t: "all", items: [{ t: "succeed", v: 1 }, { t: "fail", e: "mid" }, { t: "succeed", v: 3 }] }] },
      { id: "task/firstSuccessOf-second", base: { t: "succeed", v: 0 }, ops: [{ t: "firstSuccessOf", items: [{ t: "fail", e: "a" }, { t: "succeed", v: 12 }] }] },
      { id: "task/firstSuccessOf-first", base: { t: "succeed", v: 0 }, ops: [{ t: "firstSuccessOf", items: [{ t: "succeed", v: 5 }, { t: "succeed", v: 9 }] }] },
      { id: "task/firstSuccessOf-all-fail", base: { t: "succeed", v: 0 }, ops: [{ t: "firstSuccessOf", items: [{ t: "fail", e: "a" }, { t: "fail", e: "b" }] }] },
      { id: "task/fromResult-ok", base: { t: "fromResult", ok: 99 }, ops: [] },
      { id: "task/fromResult-err", base: { t: "fromResult", err: "bad" }, ops: [] },
      { id: "task/die-raw", base: { t: "die", e: "fatal" }, ops: [] },
      { id: "task/die-survives-map", base: { t: "die", e: "fatal" }, ops: [{ t: "map", n: 1 }] },
      { id: "task/die-survives-catchAll", base: { t: "die", e: "fatal" }, ops: [{ t: "catchAll" }] },
      { id: "task/die-survives-orElse", base: { t: "die", e: "fatal" }, ops: [{ t: "orElse", alt: { t: "succeed", v: 1 } }] },
      { id: "task/die-isFailure", base: { t: "die", e: "fatal" }, ops: [{ t: "isFailure" }] },
      { id: "task/chain-map-flatMap-filter-ok", base: { t: "succeed", v: 3 }, ops: [{ t: "map", n: 2 }, { t: "flatMap", n: 5 }, { t: "filterOrFail", min: 10 }] },
      { id: "task/chain-map-flatMap-filter-fail", base: { t: "succeed", v: 3 }, ops: [{ t: "map", n: 2 }, { t: "flatMap", n: 4 }, { t: "filterOrFail", min: 10 }, { t: "mapError" }] },
      { id: "task/orElse-both-fail", base: { t: "fail", e: "e1" }, ops: [{ t: "orElse", alt: { t: "fail", e: "e2" } }] },
      { id: "task/all-empty", base: { t: "succeed", v: 0 }, ops: [{ t: "all", items: [] }] },
      { id: "task/all-five", base: { t: "succeed", v: 0 }, ops: [{ t: "all", items: [{ t: "succeed", v: 1 }, { t: "succeed", v: 2 }, { t: "succeed", v: 3 }, { t: "succeed", v: 4 }, { t: "succeed", v: 5 }] }] },
      { id: "task/firstSuccessOf-last-wins", base: { t: "succeed", v: 0 }, ops: [{ t: "firstSuccessOf", items: [{ t: "fail", e: "a" }, { t: "fail", e: "b" }, { t: "succeed", v: 42 }] }] },
      { id: "task/zip-left-die", base: { t: "die", e: "crash" }, ops: [{ t: "zip", other: { t: "succeed", v: 1 } }] },
      { id: "task/zip-right-die", base: { t: "succeed", v: 1 }, ops: [{ t: "zip", other: { t: "die", e: "rcrash" } }] },
      { id: "task/flip-twice-succeed", base: { t: "succeed", v: 5 }, ops: [{ t: "flip" }, { t: "flip" }] },
      { id: "task/flip-twice-fail", base: { t: "fail", e: "e" }, ops: [{ t: "flip" }, { t: "flip" }] },
      { id: "task/flip-die", base: { t: "die", e: "boom" }, ops: [{ t: "flip" }] },
      { id: "task/option-die", base: { t: "die", e: "boom" }, ops: [{ t: "option" }] },
      { id: "task/isSuccess-die", base: { t: "die", e: "boom" }, ops: [{ t: "isSuccess" }] },
      { id: "task/mapError-twice", base: { t: "fail", e: "x" }, ops: [{ t: "mapError" }, { t: "mapError" }] },
      { id: "task/mapError-die", base: { t: "die", e: "boom" }, ops: [{ t: "mapError" }] },
      { id: "task/catchAll-then-as", base: { t: "fail", e: "e" }, ops: [{ t: "catchAll" }, { t: "as", v: "recovered" }] },
      { id: "task/orElse-chain-three", base: { t: "fail", e: "a" }, ops: [{ t: "orElse", alt: { t: "fail", e: "b" } }, { t: "orElse", alt: { t: "succeed", v: 77 } }] },
      { id: "task/filterOrFail-boundary", base: { t: "succeed", v: 5 }, ops: [{ t: "filterOrFail", min: 5 }] },
      { id: "task/filterOrFail-on-fail", base: { t: "fail", e: "orig" }, ops: [{ t: "filterOrFail", min: 5 }] },
      { id: "task/all-single-die", base: { t: "succeed", v: 0 }, ops: [{ t: "all", items: [{ t: "succeed", v: 1 }, { t: "die", e: "d" }] }] },
      { id: "task/firstSuccessOf-single-ok", base: { t: "succeed", v: 0 }, ops: [{ t: "firstSuccessOf", items: [{ t: "succeed", v: 33 }] }] }
    ]

    for (const spec of taskCases) {
      let eff = taskOf(spec.base)
      for (const op of spec.ops) eff = applyTask(eff, op)
      // option() wraps failure as Option.none (success); encode Option as value or null
      add(spec.id, "task", { base: spec.base, ops: spec.ops }, await runExit(eff))
    }

    // Effect.option returns Option, not Exit fail. runExit will {ok: Option}. Need to unwrap Option for option ops.
    // I'll post-process option cases: if ok is an Option object, convert to value or null.
    // Actually Effect.succeed(Option.some(4)) exit.value might be the Option object which is not JSON-friendly.
    // I should map option results to value/null before exiting.

    // Redo option/isSuccess more carefully by mapping in applyTask... isSuccess returns bool, good.
    // option returns Option - I need to remap. Let me fix option cases below after the loop by special-casing in applyTask.

    // I'll fix this by wrapping option/fromOption in the runner later if fixtures look wrong.
    // For now map option:
    // I'll adjust applyTask option to Effect.map(Effect.option(base), Option.getOrNull)

    // ---- Deferred scripts ------------------------------------------------
    const runDeferred = (ops) =>
      Effect.gen(function*() {
        const d = yield* Deferred.make()
        const log = []
        for (const op of ops) {
          switch (op.t) {
            case "succeed":
              log.push({ t: "succeed", wrote: yield* Deferred.succeed(d, op.v) })
              break
            case "fail":
              log.push({ t: "fail", wrote: yield* Deferred.fail(d, op.e) })
              break
            case "isDone":
              log.push({ t: "isDone", done: yield* Deferred.isDone(d) })
              break
            case "poll": {
              const o = yield* Deferred.poll(d)
              log.push({ t: "poll", exit: Option.isNone(o) ? null : encExit(yield* Effect.exit(o.value)) })
              break
            }
            case "await":
              log.push({ t: "await", exit: encExit(yield* Effect.exit(Deferred.await(d))) })
              break
            default:
              throw new Error("async oracle: unknown deferred op " + op.t)
          }
        }
        return { log }
      }).pipe(Effect.runPromise)

    const deferredScripts = [
      { id: "deferred/fresh", ops: [{ t: "isDone" }, { t: "poll" }] },
      { id: "deferred/succeed", ops: [{ t: "succeed", v: 42 }, { t: "isDone" }, { t: "poll" }, { t: "await" }] },
      { id: "deferred/fail", ops: [{ t: "fail", e: "nope" }, { t: "isDone" }, { t: "poll" }, { t: "await" }] },
      { id: "deferred/succeed-twice", ops: [{ t: "succeed", v: 1 }, { t: "succeed", v: 2 }, { t: "poll" }] },
      { id: "deferred/fail-then-succeed", ops: [{ t: "fail", e: "x" }, { t: "succeed", v: 1 }, { t: "poll" }] },
      { id: "deferred/succeed-then-fail", ops: [{ t: "succeed", v: 1 }, { t: "fail", e: "x" }, { t: "poll" }] },
      { id: "deferred/fail-then-succeed-2", ops: [{ t: "fail", e: "e1" }, { t: "succeed", v: 7 }, { t: "isDone" }, { t: "await" }] },
      { id: "deferred/succeed-then-fail-2", ops: [{ t: "succeed", v: 7 }, { t: "fail", e: "e1" }, { t: "isDone" }, { t: "await" }] },
      { id: "deferred/poll-empty-then-succeed", ops: [{ t: "isDone" }, { t: "poll" }, { t: "succeed", v: 99 }, { t: "isDone" }, { t: "poll" }] },
      { id: "deferred/poll-empty-then-fail", ops: [{ t: "poll" }, { t: "fail", e: "err" }, { t: "poll" }, { t: "await" }] },
      { id: "deferred/triple-succeed", ops: [{ t: "succeed", v: 1 }, { t: "succeed", v: 2 }, { t: "succeed", v: 3 }, { t: "await" }] },
      { id: "deferred/await-twice", ops: [{ t: "succeed", v: 55 }, { t: "await" }, { t: "await" }] }
    ]
    deferredScripts.push(
      { id: "deferred/fail-twice", ops: [{ t: "fail", e: "first" }, { t: "fail", e: "second" }, { t: "await" }] },
      { id: "deferred/fail-triple", ops: [{ t: "fail", e: "a" }, { t: "fail", e: "b" }, { t: "fail", e: "c" }, { t: "poll" }, { t: "await" }] },
      { id: "deferred/succeed-zero", ops: [{ t: "succeed", v: 0 }, { t: "isDone" }, { t: "poll" }, { t: "await" }] },
      { id: "deferred/succeed-string", ops: [{ t: "succeed", v: "ok" }, { t: "poll" }, { t: "await" }] },
      { id: "deferred/succeed-bool-false", ops: [{ t: "succeed", v: false }, { t: "isDone" }, { t: "await" }] },
      { id: "deferred/fail-number", ops: [{ t: "fail", e: 500 }, { t: "isDone" }, { t: "poll" }, { t: "await" }] },
      { id: "deferred/await-twice-after-fail", ops: [{ t: "fail", e: "err" }, { t: "await" }, { t: "await" }] },
      { id: "deferred/poll-twice-empty", ops: [{ t: "poll" }, { t: "poll" }, { t: "isDone" }] },
      { id: "deferred/poll-twice-after-succeed", ops: [{ t: "succeed", v: 12 }, { t: "poll" }, { t: "poll" }] },
      { id: "deferred/succeed-fail-succeed", ops: [{ t: "succeed", v: 1 }, { t: "fail", e: "x" }, { t: "succeed", v: 2 }, { t: "isDone" }, { t: "await" }] }
    )
    for (const spec of deferredScripts) add(spec.id, "deferred", { ops: spec.ops }, await runDeferred(spec.ops))

    // ---- Latch scripts ---------------------------------------------------
    const runLatch = (spec) =>
      Effect.gen(function*() {
        const l = yield* Latch.make(spec.open)
        const log = []
        for (const op of spec.ops) {
          switch (op.t) {
            case "open":
              yield* Latch.open(l)
              log.push({ t: "open", open: Latch.isOpen(l) })
              break
            case "close":
              yield* Latch.close(l)
              log.push({ t: "close", open: Latch.isOpen(l) })
              break
            case "release":
              yield* Latch.release(l)
              log.push({ t: "release", open: Latch.isOpen(l) })
              break
            case "isOpen":
              log.push({ t: "isOpen", open: Latch.isOpen(l) })
              break
            case "awaitIfOpen":
              if (Latch.isOpen(l)) {
                yield* Latch.await(l)
                log.push({ t: "awaitIfOpen", waited: true, open: true })
              } else {
                log.push({ t: "awaitIfOpen", waited: false, open: false })
              }
              break
            default:
              throw new Error("async oracle: unknown latch op " + op.t)
          }
        }
        return { log }
      }).pipe(Effect.runPromise)

    const latchScripts = [
      { id: "latch/closed", open: false, ops: [{ t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/open-init", open: true, ops: [{ t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/open-close", open: false, ops: [{ t: "open" }, { t: "awaitIfOpen" }, { t: "close" }, { t: "awaitIfOpen" }] },
      { id: "latch/open-twice", open: false, ops: [{ t: "open" }, { t: "open" }, { t: "isOpen" }] },
      { id: "latch/release-opens", open: false, ops: [{ t: "release" }, { t: "isOpen" }] },
      { id: "latch/open-close-open", open: false, ops: [{ t: "open" }, { t: "isOpen" }, { t: "close" }, { t: "isOpen" }, { t: "open" }, { t: "awaitIfOpen" }] },
      { id: "latch/close-already-closed", open: false, ops: [{ t: "close" }, { t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/close-from-open-init", open: true, ops: [{ t: "close" }, { t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/release-twice", open: false, ops: [{ t: "release" }, { t: "release" }, { t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/release-then-close", open: false, ops: [{ t: "release" }, { t: "close" }, { t: "isOpen" }] }
    ]
    latchScripts.push(
      { id: "latch/close-twice-closed", open: false, ops: [{ t: "close" }, { t: "close" }, { t: "isOpen" }] },
      { id: "latch/close-open-init", open: true, ops: [{ t: "close" }, { t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/release-when-open", open: true, ops: [{ t: "release" }, { t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/cycle-three-times", open: false, ops: [{ t: "open" }, { t: "close" }, { t: "open" }, { t: "close" }, { t: "open" }, { t: "awaitIfOpen" }] },
      { id: "latch/release-then-close-await", open: false, ops: [{ t: "release" }, { t: "close" }, { t: "isOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/open-await-await", open: false, ops: [{ t: "open" }, { t: "awaitIfOpen" }, { t: "awaitIfOpen" }] },
      { id: "latch/open-init-release-close-open", open: true, ops: [{ t: "release" }, { t: "close" }, { t: "open" }, { t: "isOpen" }] },
      { id: "latch/closed-release-release", open: false, ops: [{ t: "release" }, { t: "release" }, { t: "isOpen" }] }
    )
    for (const spec of latchScripts) add(spec.id, "latch", { open: spec.open, ops: spec.ops }, await runLatch(spec))

    // ---- Semaphore scripts (non-blocking) --------------------------------
    const runSem = (spec) =>
      Effect.gen(function*() {
        const s = yield* Semaphore.make(spec.permits)
        const log = []
        let available = spec.permits
        for (const op of spec.ops) {
          switch (op.t) {
            case "tryAcquire": {
              const n = op.n ?? 1
              const got = yield* Semaphore.takeIfAvailable(s, n)
              if (got) available -= n
              log.push({ t: "tryAcquire", n, got, available })
              break
            }
            case "release": {
              const n = op.n ?? 1
              available = yield* Semaphore.release(s, n)
              log.push({ t: "release", n, available })
              break
            }
            case "releaseAll": {
              available = yield* Semaphore.releaseAll(s)
              log.push({ t: "releaseAll", available })
              break
            }
            case "available":
              log.push({ t: "available", available })
              break
            case "resize":
              yield* Semaphore.resize(s, op.n)
              // resize does not expose the new available count; probe with a 0-permit take.
              available = (yield* Semaphore.release(s, 0))
              log.push({ t: "resize", n: op.n, available })
              break
            default:
              throw new Error("async oracle: unknown semaphore op " + op.t)
          }
        }
        return { log }
      }).pipe(Effect.runPromise)

    const semScripts = [
      { id: "sem/fresh", permits: 2, ops: [{ t: "available" }] },
      { id: "sem/try-one", permits: 2, ops: [{ t: "tryAcquire", n: 1 }, { t: "available" }] },
      { id: "sem/try-all", permits: 2, ops: [{ t: "tryAcquire", n: 2 }, { t: "tryAcquire", n: 1 }] },
      { id: "sem/release", permits: 1, ops: [{ t: "tryAcquire", n: 1 }, { t: "release", n: 1 }, { t: "tryAcquire", n: 1 }] },
      { id: "sem/releaseAll", permits: 3, ops: [{ t: "tryAcquire", n: 2 }, { t: "releaseAll" }] },
      { id: "sem/resize-down", permits: 5, ops: [{ t: "resize", n: 2 }] },
      { id: "sem/zero", permits: 0, ops: [{ t: "tryAcquire", n: 1 }, { t: "release", n: 1 }, { t: "tryAcquire", n: 1 }] },
      { id: "sem/resize-up", permits: 1, ops: [{ t: "resize", n: 4 }, { t: "tryAcquire", n: 3 }, { t: "available" }] },
      { id: "sem/resize-to-zero", permits: 3, ops: [{ t: "resize", n: 0 }, { t: "tryAcquire", n: 1 }, { t: "available" }] },
      { id: "sem/try-more-than-avail", permits: 2, ops: [{ t: "tryAcquire", n: 3 }, { t: "available" }, { t: "tryAcquire", n: 2 }] },
      { id: "sem/try-zero-permits", permits: 2, ops: [{ t: "tryAcquire", n: 0 }, { t: "available" }] },
      { id: "sem/acquire-release-cycle", permits: 3, ops: [{ t: "tryAcquire", n: 1 }, { t: "tryAcquire", n: 2 }, { t: "tryAcquire", n: 1 }, { t: "release", n: 2 }, { t: "tryAcquire", n: 2 }] },
      { id: "sem/releaseAll-when-full", permits: 2, ops: [{ t: "releaseAll" }, { t: "available" }] }
    ]

    // Probe Semaphore API if names differ - we'll catch at gen time.
    semScripts.push(
      { id: "sem/resize-up-from-one", permits: 1, ops: [{ t: "tryAcquire", n: 1 }, { t: "resize", n: 4 }, { t: "available" }, { t: "tryAcquire", n: 3 }, { t: "available" }] },
      { id: "sem/resize-down-after-acquire", permits: 5, ops: [{ t: "tryAcquire", n: 2 }, { t: "resize", n: 2 }, { t: "available" }, { t: "tryAcquire", n: 1 }] },
      { id: "sem/release-partial-after-drain", permits: 4, ops: [{ t: "tryAcquire", n: 4 }, { t: "release", n: 1 }, { t: "available" }, { t: "release", n: 2 }, { t: "available" }] },
      { id: "sem/releaseAll-after-partial", permits: 4, ops: [{ t: "tryAcquire", n: 3 }, { t: "releaseAll" }, { t: "available" }] },
      { id: "sem/exact-drain-one-by-one", permits: 3, ops: [{ t: "tryAcquire", n: 1 }, { t: "tryAcquire", n: 1 }, { t: "tryAcquire", n: 1 }, { t: "tryAcquire", n: 1 }, { t: "available" }] },
      { id: "sem/resize-same-permits", permits: 3, ops: [{ t: "tryAcquire", n: 1 }, { t: "resize", n: 3 }, { t: "available" }] },
      { id: "sem/zero-tryAcquire-zero", permits: 0, ops: [{ t: "tryAcquire", n: 0 }, { t: "available" }] },
      { id: "sem/release-zero-permits", permits: 2, ops: [{ t: "tryAcquire", n: 1 }, { t: "release", n: 0 }, { t: "available" }] }
    )
    for (const spec of semScripts) add(spec.id, "semaphore", { permits: spec.permits, ops: spec.ops }, await runSem(spec))

    // ---- Fiber: fork completed / fail, poll, join ------------------------
    const runFiber = (spec) =>
      Effect.gen(function*() {
        const fiber = yield* Effect.forkChild(taskOf(spec.task))
        // Yield so the completed task can finish before poll.
        yield* Effect.yieldNow
        yield* Effect.yieldNow
        const poll = fiber.pollUnsafe()
        const joined = encExit(yield* Fiber.await(fiber))
        return { poll: poll === undefined ? null : encExit(poll), join: joined, isDone: poll !== undefined }
      }).pipe(Effect.runPromise)

    const fiberScripts = [
      { id: "fiber/succeed", task: { t: "succeed", v: 21 } },
      { id: "fiber/fail", task: { t: "fail", e: "f" } },
      { id: "fiber/die", task: { t: "die", e: "boom" } },
      { id: "fiber/sync", task: { t: "sync", v: 88 } },
      { id: "fiber/fromOption-none", task: { t: "fromOption", v: null } }
    ]
    fiberScripts.push(
      { id: "fiber/fromOption-some", task: { t: "fromOption", v: 7 } },
      { id: "fiber/fromResult-ok", task: { t: "fromResult", ok: 123 } },
      { id: "fiber/fromResult-err", task: { t: "fromResult", err: "bad" } },
      { id: "fiber/succeed-zero", task: { t: "succeed", v: 0 } },
      { id: "fiber/succeed-string", task: { t: "succeed", v: "hello" } },
      { id: "fiber/succeed-bool", task: { t: "succeed", v: true } },
      { id: "fiber/fail-number", task: { t: "fail", e: 404 } },
      { id: "fiber/sync-negative", task: { t: "sync", v: -9 } }
    )
    for (const spec of fiberScripts) add(spec.id, "fiber", { task: spec.task }, await runFiber(spec))

    // ---- TestClock-driven sleep / timeoutOption / race -------------------
    const runClock = (spec) =>
      Effect.gen(function*() {
        const fibers = {}
        const log = []
        const snap = (id) => {
          const f = fibers[id]
          const o = f.pollUnsafe()
          return o === undefined ? { done: false } : { done: true, exit: encExit(o) }
        }
        for (const step of spec.steps) {
          switch (step.t) {
            case "forkSleep":
              fibers[step.id] = yield* Effect.forkChild(Effect.as(Effect.sleep(Duration.millis(step.ms)), step.id))
              break
            case "forkTimeoutOption":
              fibers[step.id] = yield* Effect.forkChild(
                Effect.map(
                  Effect.timeoutOption(Effect.sleep(Duration.millis(step.sleep)), Duration.millis(step.ms)),
                  (o) => (o && o._tag === "None" ? "none" : "some")
                )
              )
              break
            case "forkRace":
              fibers[step.id] = yield* Effect.forkChild(
                Effect.race(
                  Effect.as(Effect.sleep(Duration.millis(step.sleep)), "slept"),
                  Effect.succeed("ready")
                )
              )
              break
            case "forkSleepThenTime":
              fibers[step.id] = yield* Effect.forkChild(
                Effect.sleep(Duration.millis(step.ms)).pipe(Effect.flatMap(() => Clock.currentTimeMillis))
              )
              break
            case "forkChained":
              fibers[step.id] = yield* Effect.forkChild(
                Effect.sleep(Duration.millis(step.ms1)).pipe(
                  Effect.flatMap(() => Effect.sleep(Duration.millis(step.ms2))),
                  Effect.as(step.id)
                )
              )
              break
            case "forkRaceSleeps":
              fibers[step.id] = yield* Effect.forkChild(
                Effect.race(
                  Effect.as(Effect.sleep(Duration.millis(step.left)), "left"),
                  Effect.as(Effect.sleep(Duration.millis(step.right)), "right")
                )
              )
              break
            case "adjust":
              yield* TestClock.adjust(Duration.millis(step.ms))
              break
            case "setTime":
              yield* TestClock.setTime(step.ms)
              break
            case "interrupt":
              yield* Fiber.interrupt(fibers[step.id])
              break
            default:
              throw new Error("async oracle: unknown clock step " + step.t)
          }
          const status = {}
          for (const id of Object.keys(fibers).sort()) status[id] = snap(id)
          log.push({ t: step.t, status })
        }
        return { log }
      }).pipe(Effect.provide(TestClock.layer()), Effect.runPromise)

    const clockScripts = [
      { id: "clock/sleep-wakes", steps: [{ t: "forkSleep", id: "a", ms: 100 }, { t: "adjust", ms: 100 }] },
      { id: "clock/sleep-not-yet", steps: [{ t: "forkSleep", id: "a", ms: 100 }, { t: "adjust", ms: 50 }, { t: "adjust", ms: 50 }] },
      { id: "clock/timeout-fires", steps: [{ t: "forkTimeoutOption", id: "a", sleep: 1000, ms: 100 }, { t: "adjust", ms: 100 }] },
      { id: "clock/timeout-makes-it", steps: [{ t: "forkTimeoutOption", id: "a", sleep: 50, ms: 100 }, { t: "adjust", ms: 50 }] },
      { id: "clock/race-ready-wins", steps: [{ t: "forkRace", id: "a", sleep: 1000 }, { t: "adjust", ms: 0 }] },
      { id: "clock/two-sleeps", steps: [{ t: "forkSleep", id: "a", ms: 30 }, { t: "forkSleep", id: "b", ms: 80 }, { t: "adjust", ms: 30 }, { t: "adjust", ms: 50 }] },
      { id: "clock/timeout-short-then-fires", steps: [{ t: "forkTimeoutOption", id: "a", sleep: 500, ms: 100 }, { t: "adjust", ms: 99 }, { t: "adjust", ms: 1 }] },
      { id: "clock/timeout-makes-it-exact", steps: [{ t: "forkTimeoutOption", id: "a", sleep: 100, ms: 200 }, { t: "adjust", ms: 99 }, { t: "adjust", ms: 1 }] },
      { id: "clock/two-timeouts-different", steps: [{ t: "forkTimeoutOption", id: "a", sleep: 50, ms: 100 }, { t: "forkTimeoutOption", id: "b", sleep: 200, ms: 100 }, { t: "adjust", ms: 50 }, { t: "adjust", ms: 50 }] },
      { id: "clock/three-sleeps-ordered", steps: [{ t: "forkSleep", id: "a", ms: 10 }, { t: "forkSleep", id: "b", ms: 20 }, { t: "forkSleep", id: "c", ms: 30 }, { t: "adjust", ms: 15 }, { t: "adjust", ms: 15 }] },
      { id: "clock/sleep-staggered-3", steps: [{ t: "forkSleep", id: "a", ms: 25 }, { t: "forkSleep", id: "b", ms: 75 }, { t: "forkSleep", id: "c", ms: 125 }, { t: "adjust", ms: 30 }, { t: "adjust", ms: 50 }, { t: "adjust", ms: 50 }] },
      { id: "clock/sleep-past-deadline", steps: [{ t: "forkSleep", id: "a", ms: 40 }, { t: "adjust", ms: 1000 }] }
    ]
    clockScripts.push(
      { id: "clock/wake-time-overshoot", steps: [{ t: "forkSleepThenTime", id: "a", ms: 100 }, { t: "adjust", ms: 500 }] },
      { id: "clock/wake-time-two-fibers", steps: [{ t: "forkSleepThenTime", id: "a", ms: 40 }, { t: "forkSleepThenTime", id: "b", ms: 90 }, { t: "adjust", ms: 200 }] },
      { id: "clock/wake-time-setTime", steps: [{ t: "forkSleepThenTime", id: "a", ms: 75 }, { t: "setTime", ms: 300 }] },
      { id: "clock/zero-sleep", steps: [{ t: "forkSleep", id: "a", ms: 0 }, { t: "adjust", ms: 0 }] },
      { id: "clock/negative-sleep", steps: [{ t: "forkSleep", id: "a", ms: -25 }, { t: "adjust", ms: 0 }] },
      { id: "clock/negative-sleep-setTime", steps: [{ t: "forkSleep", id: "a", ms: -10 }, { t: "setTime", ms: 0 }] },
      { id: "clock/chained-single-adjust", steps: [{ t: "forkChained", id: "a", ms1: 50, ms2: 75 }, { t: "adjust", ms: 200 }] },
      { id: "clock/chained-stepped", steps: [{ t: "forkChained", id: "a", ms1: 50, ms2: 75 }, { t: "adjust", ms: 50 }, { t: "adjust", ms: 74 }, { t: "adjust", ms: 1 }] },
      { id: "clock/chained-setTime", steps: [{ t: "forkChained", id: "a", ms1: 30, ms2: 40 }, { t: "setTime", ms: 100 }] },
      { id: "clock/race-left-faster", steps: [{ t: "forkRaceSleeps", id: "a", left: 50, right: 200 }, { t: "adjust", ms: 50 }] },
      { id: "clock/race-right-faster", steps: [{ t: "forkRaceSleeps", id: "a", left: 200, right: 50 }, { t: "adjust", ms: 50 }] },
      { id: "clock/race-overshoot-left", steps: [{ t: "forkRaceSleeps", id: "a", left: 40, right: 120 }, { t: "adjust", ms: 500 }] },
      { id: "clock/race-overshoot-right", steps: [{ t: "forkRaceSleeps", id: "a", left: 120, right: 40 }, { t: "adjust", ms: 500 }] },
      { id: "clock/race-not-yet-then-left", steps: [{ t: "forkRaceSleeps", id: "a", left: 80, right: 150 }, { t: "adjust", ms: 79 }, { t: "adjust", ms: 1 }] },
      { id: "clock/race-zero-left", steps: [{ t: "forkRaceSleeps", id: "a", left: 0, right: 100 }, { t: "adjust", ms: 0 }] },
      { id: "clock/race-zero-right", steps: [{ t: "forkRaceSleeps", id: "a", left: 100, right: 0 }, { t: "adjust", ms: 0 }] },
      { id: "clock/interrupt-sleeping", steps: [{ t: "forkSleep", id: "a", ms: 100 }, { t: "adjust", ms: 50 }, { t: "interrupt", id: "a" }, { t: "adjust", ms: 100 }] },
      { id: "clock/interrupt-chained-mid", steps: [{ t: "forkChained", id: "a", ms1: 50, ms2: 100 }, { t: "adjust", ms: 50 }, { t: "interrupt", id: "a" }, { t: "adjust", ms: 200 }] },
      { id: "clock/setTime-backward-then-forward", steps: [{ t: "setTime", ms: 500 }, { t: "forkSleep", id: "a", ms: 100 }, { t: "setTime", ms: 100 }, { t: "adjust", ms: 499 }, { t: "adjust", ms: 1 }] },
      { id: "clock/timeout-overshoot-wins", steps: [{ t: "forkTimeoutOption", id: "a", sleep: 60, ms: 150 }, { t: "adjust", ms: 500 }] }
    )
    for (const spec of clockScripts) add(spec.id, "clock", { steps: spec.steps }, await runClock(spec))

    // ---- Wave 20: FiberMap / FiberHandle / FiberSet scripts -----------------
    // Each script drives one container bound to a scope. Bodies are
    // ["never"] | ["ok", v] | ["fail", e] | ["gate", g] | ["fin", label]
    // (never + finalizer logging "label:start" / "label:end"). Steps settle
    // the scheduler afterwards so the recorded log is deterministic.
    const FiberMap = await load("FiberMap")
    const FiberHandle = await load("FiberHandle")
    const FiberSet = await load("FiberSet")
    const Scope = await load("Scope")
    const runSup = async (spec) => {
      const events = []
      const gates = new Map()
      const fibers = new Map()
      const pending = new Map()
      const log = []
      const gate = (g) => {
        if (!gates.has(g)) gates.set(g, Deferred.makeUnsafe())
        return gates.get(g)
      }
      const body = (b, id) => {
        const started = Effect.sync(() => { events.push(id + ":start") })
        switch (b[0]) {
          case "never": return Effect.andThen(started, Effect.never)
          case "ok": return Effect.andThen(started, Effect.succeed(b[1]))
          case "fail": return Effect.andThen(started, Effect.fail(b[1]))
          case "gate": return Effect.andThen(started, Effect.andThen(Deferred.await(gate(b[1])), Effect.succeed(b[1])))
          case "fin": return Effect.andThen(started, Effect.ensuring(Effect.never, Effect.andThen(Effect.sync(() => { events.push(b[1] + ":fin-start") }), Effect.andThen(Effect.yieldNow, Effect.andThen(Effect.yieldNow, Effect.sync(() => { events.push(b[1] + ":fin-end") }))))))
          default: throw new Error("async oracle: unknown body " + b[0])
        }
      }
      const settle = () => Effect.forEach([1, 2, 3, 4, 5, 6, 7, 8], () => Effect.yieldNow, { discard: true })
      const encVoid = (exit) => {
        const e = encExit(exit)
        return e && typeof e === "object" && "ok" in e ? { ok: null } : e
      }
      const pollF = (id) => {
        const f = fibers.get(id)
        if (!f) return "missing"
        const o = f.pollUnsafe()
        return o === undefined ? "pending" : encExit(o)
      }
      const snap = (c, extra) => {
        const e = { ...extra }
        return e
      }
      return await Effect.gen(function*() {
        const scope = yield* Scope.make()
        const kind = spec.kind
        const c = kind === "map" ? yield* FiberMap.make().pipe(Scope.provide(scope))
          : kind === "handle" ? yield* FiberHandle.make().pipe(Scope.provide(scope))
          : yield* FiberSet.make().pipe(Scope.provide(scope))
        const Mod = kind === "map" ? FiberMap : kind === "handle" ? FiberHandle : FiberSet
        const size = () => kind === "handle" ? Effect.map(FiberHandle.get(c), Option.isSome).pipe(Effect.map((b) => b ? 1 : 0)) : Mod.size(c)
        let closed = false
        for (const st of spec.steps) {
          const t = st[0]
          const evBefore = events.length
          let entry = { t }
          if (t === "run" || t === "runMissing") {
            const id = st[1]
            const opts = t === "runMissing" ? { onlyIfMissing: true } : undefined
            let eff
            if (kind === "map") eff = FiberMap.run(c, st[2], body(st[3], id), opts)
            else if (kind === "handle") eff = FiberHandle.run(c, body(st[2], id), opts)
            else eff = FiberSet.run(c, body(st[2], id))
            const ex = yield* Effect.exit(eff)
            entry.id = id
            if (Exit.isSuccess(ex)) {
              fibers.set(id, ex.value)
              entry.returned = "fiber"
            } else {
              entry.returned = encVoid(ex)
            }
          } else if (t === "remove") {
            entry.key = st[1]
            entry.exit = encVoid(yield* Effect.exit(FiberMap.remove(c, st[1])))
          } else if (t === "clear") {
            entry.exit = encVoid(yield* Effect.exit(kind === "handle" ? FiberHandle.clear(c) : Mod.clear(c)))
          } else if (t === "size") {
            entry.size = yield* size()
          } else if (t === "awaitEmpty") {
            entry.exit = encVoid(yield* Effect.exit(Mod.awaitEmpty(c)))
          } else if (t === "forkAwaitEmpty") {
            pending.set(st[1], yield* Effect.forkChild(Effect.exit(Mod.awaitEmpty(c))))
            entry.id = st[1]
          } else if (t === "pollAwaitEmpty") {
            const f = pending.get(st[1])
            const o = f.pollUnsafe()
            entry.id = st[1]
            entry.state = o === undefined ? "pending" : encVoid(o)
          } else if (t === "open") {
            yield* Deferred.succeed(gate(st[1]), true)
            entry.gate = st[1]
          } else if (t === "poll") {
            entry.id = st[1]
            entry.state = pollF(st[1])
          } else if (t === "close") {
            yield* Scope.close(scope, Exit.void)
            closed = true
            entry.exit = "closed"
          } else if (t === "settle") {
            // nothing
          } else {
            throw new Error("async oracle: unknown supervision step " + t)
          }
          yield* settle()
          entry.events = events.slice(evBefore)
          if (st.length && spec.snap !== false && t !== "size") entry.size = yield* size()
          log.push(entry)
        }
        if (!closed) yield* Scope.close(scope, Exit.void)
        yield* settle()
        const fin = {}
        for (const id of fibers.keys()) fin[id] = pollF(id)
        const aw = {}
        for (const [id, f] of pending) {
          const o = f.pollUnsafe()
          aw[id] = o === undefined ? "pending" : encVoid(o)
        }
        return { log, final: fin, awaited: aw, events }
      }).pipe(Effect.runPromise)
    }

    const supScripts = [
      // FiberMap
      { id: "fmap/run-complete", kind: "map", steps: [["run", "a", "k1", ["ok", 1]], ["size"], ["poll", "a"]] },
      { id: "fmap/run-two-keys", kind: "map", steps: [["run", "a", "k1", ["never"]], ["run", "b", "k2", ["never"]], ["size"]] },
      { id: "fmap/replace", kind: "map", steps: [["run", "a", "k1", ["never"]], ["run", "b", "k1", ["never"]], ["poll", "a"], ["poll", "b"], ["size"]] },
      { id: "fmap/replace-fin", kind: "map", steps: [["run", "a", "k1", ["fin", "A"]], ["run", "b", "k1", ["never"]], ["poll", "a"], ["settle"], ["poll", "a"], ["size"]] },
      { id: "fmap/only-if-missing", kind: "map", steps: [["run", "a", "k1", ["never"]], ["runMissing", "b", "k1", ["ok", 2]], ["poll", "a"], ["poll", "b"], ["size"]] },
      { id: "fmap/only-if-missing-empty", kind: "map", steps: [["runMissing", "b", "k1", ["ok", 2]], ["poll", "b"], ["size"]] },
      { id: "fmap/only-if-missing-after-done", kind: "map", steps: [["run", "a", "k1", ["ok", 1]], ["runMissing", "b", "k1", ["ok", 2]], ["poll", "b"], ["size"]] },
      { id: "fmap/remove", kind: "map", steps: [["run", "a", "k1", ["never"]], ["run", "b", "k2", ["never"]], ["remove", "k1"], ["poll", "a"], ["poll", "b"], ["size"], ["remove", "zz"]] },
      { id: "fmap/remove-fin", kind: "map", steps: [["run", "a", "k1", ["fin", "A"]], ["remove", "k1"], ["poll", "a"], ["size"]] },
      { id: "fmap/clear", kind: "map", steps: [["run", "a", "k1", ["never"]], ["run", "b", "k2", ["never"]], ["clear"], ["poll", "a"], ["poll", "b"], ["size"], ["clear"]] },
      { id: "fmap/clear-fin", kind: "map", steps: [["run", "a", "k1", ["fin", "A"]], ["run", "b", "k2", ["fin", "B"]], ["clear"], ["poll", "a"], ["size"]] },
      { id: "fmap/await-empty-now", kind: "map", steps: [["awaitEmpty"], ["run", "a", "k1", ["ok", 1]], ["awaitEmpty"]] },
      { id: "fmap/await-empty-gated", kind: "map", steps: [["run", "a", "k1", ["gate", "g"]], ["forkAwaitEmpty", "w"], ["pollAwaitEmpty", "w"], ["open", "g"], ["pollAwaitEmpty", "w"], ["poll", "a"]] },
      { id: "fmap/await-empty-remove-fin", kind: "map", steps: [["run", "a", "k1", ["fin", "A"]], ["forkAwaitEmpty", "w"], ["remove", "k1"], ["pollAwaitEmpty", "w"]] },
      { id: "fmap/fail-removes", kind: "map", steps: [["run", "a", "k1", ["fail", "boom"]], ["poll", "a"], ["size"], ["run", "b", "k1", ["never"]], ["size"]] },
      { id: "fmap/gate-then-reuse", kind: "map", steps: [["run", "a", "k1", ["gate", "g"]], ["size"], ["open", "g"], ["poll", "a"], ["size"], ["run", "b", "k1", ["never"]], ["poll", "a"], ["size"]] },
      { id: "fmap/scope-close", kind: "map", steps: [["run", "a", "k1", ["never"]], ["run", "b", "k2", ["never"]], ["close"], ["poll", "a"], ["poll", "b"], ["size"]] },
      { id: "fmap/scope-close-fin", kind: "map", steps: [["run", "a", "k1", ["fin", "A"]], ["close"], ["poll", "a"], ["size"]] },
      { id: "fmap/after-close", kind: "map", steps: [["close"], ["run", "a", "k1", ["ok", 1]], ["remove", "k1"], ["clear"], ["awaitEmpty"], ["size"]] },
      // FiberHandle
      { id: "fhandle/run-complete", kind: "handle", steps: [["run", "a", ["ok", 1]], ["size"], ["poll", "a"]] },
      { id: "fhandle/replace", kind: "handle", steps: [["run", "a", ["never"]], ["run", "b", ["never"]], ["poll", "a"], ["poll", "b"], ["size"]] },
      { id: "fhandle/replace-fin", kind: "handle", steps: [["run", "a", ["fin", "A"]], ["run", "b", ["never"]], ["poll", "a"], ["settle"], ["poll", "a"]] },
      { id: "fhandle/only-if-missing", kind: "handle", steps: [["run", "a", ["never"]], ["runMissing", "b", ["ok", 2]], ["poll", "a"], ["poll", "b"], ["size"]] },
      { id: "fhandle/only-if-missing-empty", kind: "handle", steps: [["runMissing", "b", ["ok", 2]], ["poll", "b"], ["size"]] },
      { id: "fhandle/clear", kind: "handle", steps: [["run", "a", ["never"]], ["clear"], ["poll", "a"], ["size"], ["clear"]] },
      { id: "fhandle/clear-fin", kind: "handle", steps: [["run", "a", ["fin", "A"]], ["clear"], ["poll", "a"], ["size"]] },
      { id: "fhandle/await-empty-gated", kind: "handle", steps: [["run", "a", ["gate", "g"]], ["forkAwaitEmpty", "w"], ["pollAwaitEmpty", "w"], ["open", "g"], ["pollAwaitEmpty", "w"]] },
      { id: "fhandle/gate-then-reuse", kind: "handle", steps: [["run", "a", ["gate", "g"]], ["size"], ["open", "g"], ["poll", "a"], ["size"], ["run", "b", ["never"]], ["size"]] },
      { id: "fhandle/scope-close", kind: "handle", steps: [["run", "a", ["never"]], ["close"], ["poll", "a"], ["size"]] },
      { id: "fhandle/scope-close-fin", kind: "handle", steps: [["run", "a", ["fin", "A"]], ["close"], ["poll", "a"]] },
      { id: "fhandle/after-close", kind: "handle", steps: [["close"], ["run", "a", ["ok", 1]], ["clear"], ["awaitEmpty"], ["size"]] },
      // FiberSet
      { id: "fset/run-complete", kind: "set", steps: [["run", "a", ["ok", 1]], ["size"], ["poll", "a"]] },
      { id: "fset/run-many", kind: "set", steps: [["run", "a", ["never"]], ["run", "b", ["never"]], ["run", "c", ["ok", 3]], ["size"], ["poll", "c"]] },
      { id: "fset/clear", kind: "set", steps: [["run", "a", ["never"]], ["run", "b", ["never"]], ["clear"], ["poll", "a"], ["poll", "b"], ["size"], ["clear"]] },
      { id: "fset/clear-fin", kind: "set", steps: [["run", "a", ["fin", "A"]], ["run", "b", ["fin", "B"]], ["clear"], ["poll", "a"], ["size"]] },
      { id: "fset/await-empty-now", kind: "set", steps: [["awaitEmpty"], ["run", "a", ["ok", 1]], ["awaitEmpty"]] },
      { id: "fset/await-empty-gated", kind: "set", steps: [["run", "a", ["gate", "g"]], ["run", "b", ["never"]], ["forkAwaitEmpty", "w"], ["open", "g"], ["pollAwaitEmpty", "w"], ["clear"], ["pollAwaitEmpty", "w"]] },
      { id: "fset/fail", kind: "set", steps: [["run", "a", ["fail", "boom"]], ["poll", "a"], ["size"]] },
      { id: "fset/scope-close", kind: "set", steps: [["run", "a", ["never"]], ["run", "b", ["never"]], ["close"], ["poll", "a"], ["poll", "b"], ["size"]] },
      { id: "fset/scope-close-fin", kind: "set", steps: [["run", "a", ["fin", "A"]], ["close"], ["poll", "a"]] },
      { id: "fset/after-close", kind: "set", steps: [["close"], ["run", "a", ["ok", 1]], ["poll", "a"], ["clear"], ["awaitEmpty"], ["size"]] }
    ]
    for (const spec of supScripts) add(spec.id, "supervision", { kind: spec.kind, steps: spec.steps }, await runSup(spec))

    return cases
    return cases
  }
}
