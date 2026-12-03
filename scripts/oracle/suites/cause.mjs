// Cause and Exit: pretty printing, squash, combine (de-duplicating), the
// has*/find* predicates, map, interruptors and the Exit combinators, over causes
// built from string failures, string defects and interrupts (with or without a
// fiber id). Concurrent/oracle_cause_test.mbt rebuilds each cause as a
// @Concurrent.Cause[String]: a defect is a Defect with an empty location and an
// interrupt by fiber n is UserRequested("#n") (no fiber id: UserRequested("")).

export const suite = {
  name: "cause",
  pkg: "Concurrent",
  async cases({ load, rng }) {
    const Cause = await load("Cause")
    const Exit = await load("Exit")
    const Result = await load("Result")
    const Option = await load("Option")

    const atoms = [["fail", "a"], ["fail", "b"], ["fail", ""], ["die", "boom"], ["die", "d2"], ["interrupt", null], ["interrupt", 1], ["interrupt", 2]]
    const build = (spec) =>
      Cause.fromReasons(spec.map(([k, v]) =>
        k === "fail" ? Cause.makeFailReason(v) : k === "die" ? Cause.makeDieReason(v) : Cause.makeInterruptReason(v ?? undefined)
      ))
    const enc = (c) =>
      c.reasons.map((r) =>
        r._tag === "Fail" ? ["fail", r.error] : r._tag === "Die" ? ["die", r.defect] : ["interrupt", r.fiberId ?? null]
      )
    const errText = (u) => (typeof u === "string" ? u : u instanceof Error ? u.message : JSON.stringify(u))
    const label = (spec) => JSON.stringify(spec)

    const specs = [[]]
    for (const a of atoms) specs.push([a])
    for (const a of atoms) for (const b of atoms) specs.push([a, b])
    const r = rng(7)
    for (let i = 0; i < 60; i++) {
      const n = 3 + Math.floor(r() * 2)
      const s = []
      for (let j = 0; j < n; j++) s.push(atoms[Math.floor(r() * atoms.length)])
      specs.push(s)
    }
    const cases = []
    const add = (op, spec, out, extra = {}) => {
      const tags = []
      if (op === "pretty" && spec.some(([k]) => k === "interrupt") && spec.every(([k]) => k === "interrupt")) tags.push("interrupt-label")
      if (op === "filterInterruptors" && spec.some(([k, v]) => k === "interrupt" && v === null)) tags.push("interrupt-without-fiber-id")
      cases.push({ id: op + "/" + label(spec) + (extra.key ?? ""), op, in: { cause: spec, ...(extra.in ?? {}) }, out, tags })
    }
    for (const spec of specs) {
      const c = build(spec)
      add("pretty", spec, Cause.pretty(c))
      add("prettyErrors", spec, Cause.prettyErrors(c).map((e) => e.name + ": " + e.message))
      add("squash", spec, errText(Cause.squash(c)))
      add("predicates", spec, {
        hasFails: Cause.hasFails(c),
        hasDies: Cause.hasDies(c),
        hasInterrupts: Cause.hasInterrupts(c),
        hasInterruptsOnly: Cause.hasInterruptsOnly(c),
        isEmpty: c.reasons.length === 0
      })
      const fe = Cause.findError(c)
      add("findError", spec, Result.isSuccess(fe) ? { ok: fe.success } : { err: enc(fe.failure) })
      const fd = Cause.findDefect(c)
      add("findDefect", spec, Result.isSuccess(fd) ? { ok: fd.success } : { err: enc(fd.failure) })
      const fi = Cause.findInterrupt(c)
      add("findInterrupt", spec, Result.isSuccess(fi) ? { ok: fi.success.fiberId ?? null } : { err: enc(fi.failure) })
      const fo = Cause.findErrorOption(c)
      add("findErrorOption", spec, Option.isSome(fo) ? { some: fo.value } : null)
      const fl = Cause.filterInterruptors(c)
      add("filterInterruptors", spec, Result.isSuccess(fl) ? { ok: [...fl.success].map((x) => x ?? null) } : { err: enc(fl.failure) })
      add("map", spec, enc(Cause.map(c, (e) => "<" + e + ">")))
      const ex = Exit.failCause(c)
      add("exit", spec, {
        isFailure: Exit.isFailure(ex),
        hasFails: Exit.hasFails(ex),
        hasDies: Exit.hasDies(ex),
        hasInterrupts: Exit.hasInterrupts(ex),
        findErrorOption: Option.isSome(Exit.findErrorOption(ex)) ? { some: Option.getOrThrow(Exit.findErrorOption(ex)) } : null,
        mapBoth: enc(Exit.mapBoth(ex, { onFailure: (e) => e + "!", onSuccess: (a) => a }).cause)
      })
    }
    // combine: every pair of causes with at most one reason, plus sampled longer ones
    const small = specs.filter((s) => s.length <= 1)
    const pairs = []
    for (const a of small) for (const b of small) pairs.push([a, b])
    for (let i = 0; i < 80; i++) {
      pairs.push([specs[Math.floor(r() * specs.length)], specs[Math.floor(r() * specs.length)]])
    }
    const seen = new Set()
    for (const [a, b] of pairs) {
      const key = label(a) + "+" + label(b)
      if (seen.has(key)) continue
      seen.add(key)
      cases.push({ id: "combine/" + key, op: "combine", in: { left: a, right: b }, out: enc(Cause.combine(build(a), build(b))) })
    }
    // Exit.asVoidAll over lists of exits (null = success)
    const exitLists = [[], [null], [null, null], [[["fail", "a"]]], [null, [["fail", "a"]], [["die", "boom"]]], [[["fail", "a"]], [["fail", "a"]]], [[["interrupt", 1]], null, [["interrupt", 1]]], [[["fail", "a"], ["die", "boom"]], [["fail", "b"]]]]
    for (const list of exitLists) {
      const exits = list.map((s) => (s === null ? Exit.succeed(1) : Exit.failCause(build(s))))
      const out = Exit.asVoidAll(exits)
      cases.push({ id: "asVoidAll/" + JSON.stringify(list), op: "asVoidAll", in: { exits: list }, out: Exit.isSuccess(out) ? "success" : enc(out.cause) })
    }
    return cases
  }
}
