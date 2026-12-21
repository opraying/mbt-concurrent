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
    const Equal = await load("Equal")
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

    // --- Wave 25 expansion: interruptors, strip/collect, flatMap, equals, Exit combinators, multiline, deeper trees ---
    const w25Specs = [
      [],
      [["fail", "a"]],
      [["fail", ""]],
      [["die", "boom"]],
      [["interrupt", null]],
      [["interrupt", 1]],
      [["fail", "a"], ["fail", "b"]],
      [["fail", "a"], ["fail", "a"]],
      [["fail", "a"], ["die", "boom"]],
      [["die", "boom"], ["fail", "a"]],
      [["fail", "a"], ["interrupt", 1]],
      [["interrupt", 1], ["fail", "a"]],
      [["die", "boom"], ["interrupt", 2]],
      [["interrupt", null], ["interrupt", 1], ["interrupt", 2], ["interrupt", 1]],
      [["fail", "a"], ["die", "boom"], ["interrupt", 1]],
      [["interrupt", 2], ["die", "d2"], ["fail", "b"], ["interrupt", null]],
      [["fail", "a"], ["fail", "b"], ["fail", ""], ["die", "boom"]],
      [["die", "d1"], ["die", "d2"], ["die", "d1"]],
      [["interrupt", 1], ["interrupt", 2], ["interrupt", 3], ["interrupt", 2], ["interrupt", 1]],
      [["fail", "a"], ["interrupt", 1], ["die", "boom"], ["fail", "b"], ["interrupt", null], ["die", "d2"]],
      [["fail", "a"], ["fail", "b"], ["die", "boom"], ["interrupt", 1], ["fail", "a"], ["die", "boom"], ["interrupt", 2]],
      [["interrupt", null], ["interrupt", null]],
      [["fail", "x"], ["fail", "y"], ["fail", "z"]],
      [["die", "m1"], ["interrupt", 5], ["die", "m2"], ["interrupt", 5], ["fail", "e1"]],
      [["fail", ""], ["die", ""], ["interrupt", 0]],
      [["fail", "a"], ["interrupt", 3], ["fail", "b"], ["interrupt", 1], ["fail", "c"]],
      [["die", "boom"], ["interrupt", null], ["die", "d2"], ["interrupt", 4]],
      [["interrupt", 7], ["fail", "a"], ["interrupt", 7]],
      [["fail", "b"], ["die", "boom"], ["fail", "a"], ["die", "d2"], ["interrupt", 1]],
      [["fail", "a"], ["fail", "b"], ["die", "d1"], ["die", "d2"], ["interrupt", 1], ["interrupt", 2], ["interrupt", null], ["fail", "c"]],
    ]

    const encExit = (ex) => Exit.isSuccess(ex) ? { ok: ex.value === undefined ? null : ex.value } : { fail: enc(ex.cause) }
    const encResultExit = (res, onOk) => Result.isSuccess(res) ? { ok: onOk(res.success) } : { err: encExit(res.failure) }

    const fmExpand = (e) => {
      if (e === "a") return Cause.fromReasons([Cause.makeFailReason("a1"), Cause.makeDieReason("d_a")])
      if (e === "b") return Cause.fromReasons([Cause.makeInterruptReason(9)])
      if (e === "") return Cause.empty
      return Cause.fail(e + "*")
    }

    for (let i = 0; i < w25Specs.length; i++) {
      const spec = w25Specs[i]
      const c = build(spec)
      cases.push({
        id: "w25|interruptors/" + i + "/" + label(spec),
        op: "interruptors",
        in: { cause: spec },
        out: [...Cause.interruptors(c)],
      })
      const ff = Cause.findFail(c)
      const fd = Cause.findDie(c)
      cases.push({
        id: "w25|stripAndCollect/" + i + "/" + label(spec),
        op: "stripAndCollect",
        in: { cause: spec },
        out: {
          allFailures: c.reasons.filter(Cause.isFailReason).map((r) => r.error),
          allDefects: c.reasons.filter(Cause.isDieReason).map((r) => r.defect),
          stripFailures: enc(Cause.fromReasons(c.reasons.filter((r) => !Cause.isFailReason(r)))),
          stripInterrupts: enc(Cause.fromReasons(c.reasons.filter((r) => !Cause.isInterruptReason(r)))),
          keepDefects: enc(Cause.fromReasons(c.reasons.filter(Cause.isDieReason))),
          findFail: Result.isSuccess(ff) ? { some: ff.success.error } : null,
          findDie: Result.isSuccess(fd) ? { some: fd.success.defect } : null,
          size: c.reasons.length,
        },
      })
      const fmReasons = c.reasons.flatMap((r) => Cause.isFailReason(r) ? fmExpand(r.error).reasons : [r])
      cases.push({
        id: "w25|flatMap/" + i + "/" + label(spec),
        op: "flatMap",
        in: { cause: spec },
        out: enc(Cause.fromReasons(fmReasons)),
      })
      const ex = Exit.failCause(c)
      cases.push({
        id: "w25|exitComb/fail/" + i + "/" + label(spec),
        op: "exitCombinators",
        in: { kind: "fail", cause: spec },
        out: {
          filterValue: encResultExit(Exit.filterValue(ex), (v) => v),
          filterCause: encResultExit(Exit.filterCause(ex), (cc) => enc(cc)),
          filterSuccess: encResultExit(Exit.filterSuccess(ex), encExit),
          filterFailure: encResultExit(Exit.filterFailure(ex), encExit),
          findError: encResultExit(Exit.findError(ex), (e) => e),
          findDefect: encResultExit(Exit.findDefect(ex), (d) => d),
          match: Exit.match(ex, { onSuccess: (v) => "ok:" + v, onFailure: (cc) => "fail:" + cc.reasons.length }),
          asVoid: encExit(Exit.asVoid(ex)),
          map: encExit(Exit.map(ex, (v) => v + 10)),
          mapError: encExit(Exit.mapError(ex, (e) => "err:" + e)),
          getSuccess: Option.isSome(Exit.getSuccess(ex)) ? { some: Exit.getSuccess(ex).value } : null,
          getCause: Option.isSome(Exit.getCause(ex)) ? { some: enc(Exit.getCause(ex).value) } : null,
        },
      })
    }

    for (const v of [0, 1, -7, 42, 999]) {
      const ex = Exit.succeed(v)
      cases.push({
        id: "w25|exitComb/succeed/" + v,
        op: "exitCombinators",
        in: { kind: "succeed", value: v },
        out: {
          filterValue: encResultExit(Exit.filterValue(ex), (x) => x),
          filterCause: encResultExit(Exit.filterCause(ex), (cc) => enc(cc)),
          filterSuccess: encResultExit(Exit.filterSuccess(ex), encExit),
          filterFailure: encResultExit(Exit.filterFailure(ex), encExit),
          findError: encResultExit(Exit.findError(ex), (e) => e),
          findDefect: encResultExit(Exit.findDefect(ex), (d) => d),
          match: Exit.match(ex, { onSuccess: (x) => "ok:" + x, onFailure: (cc) => "fail:" + cc.reasons.length }),
          asVoid: encExit(Exit.asVoid(ex)),
          map: encExit(Exit.map(ex, (x) => x + 10)),
          mapError: encExit(Exit.mapError(ex, (e) => "err:" + e)),
          getSuccess: Option.isSome(Exit.getSuccess(ex)) ? { some: Exit.getSuccess(ex).value } : null,
          getCause: Option.isSome(Exit.getCause(ex)) ? { some: enc(Exit.getCause(ex).value) } : null,
        },
      })
    }

    const eqPairs = [
      [[], []],
      [[], [["fail", "a"]]],
      [[["fail", "a"]], [["fail", "a"]]],
      [[["fail", "a"]], [["fail", "b"]]],
      [[["fail", "a"]], [["die", "a"]]],
      [[["die", "boom"]], [["die", "boom"]]],
      [[["die", "boom"]], [["die", "d2"]]],
      [[["interrupt", null]], [["interrupt", null]]],
      [[["interrupt", 1]], [["interrupt", 1]]],
      [[["interrupt", 1]], [["interrupt", 2]]],
      [[["interrupt", 1]], [["interrupt", null]]],
      [[["fail", "a"], ["fail", "b"]], [["fail", "a"], ["fail", "b"]]],
      [[["fail", "a"], ["fail", "b"]], [["fail", "b"], ["fail", "a"]]],
      [[["fail", "a"], ["fail", "a"]], [["fail", "a"]]],
      [[["fail", "a"], ["die", "boom"]], [["fail", "a"], ["die", "boom"]]],
      [[["fail", "a"], ["die", "boom"]], [["die", "boom"], ["fail", "a"]]],
      [[["fail", "a"], ["interrupt", 1]], [["fail", "a"], ["interrupt", 1]]],
      [[["fail", "a"], ["interrupt", 1]], [["fail", "a"], ["interrupt", 2]]],
      [[["fail", "a"], ["die", "boom"], ["interrupt", 1]], [["fail", "a"], ["die", "boom"], ["interrupt", 1]]],
      [[["fail", "a"], ["die", "boom"], ["interrupt", 1]], [["fail", "a"], ["die", "boom"], ["interrupt", null]]],
      [[["fail", ""]], [["fail", ""]]],
      [[["fail", ""]], [["die", ""]]],
      [[["interrupt", 0]], [["interrupt", 0]]],
      [[["interrupt", 0]], [["interrupt", null]]],
      [[["fail", "a"], ["fail", "b"], ["fail", "c"]], [["fail", "a"], ["fail", "b"]]],
    ]
    for (let i = 0; i < eqPairs.length; i++) {
      const [a, b] = eqPairs[i]
      cases.push({
        id: "w25|equals/" + i + "/" + label(a) + "==" + label(b),
        op: "equals",
        in: { left: a, right: b },
        out: Equal.equals(build(a), build(b)),
      })
    }

    const multilineSpecs = [
      [["fail", "line1\nline2"]],
      [["fail", "line1\nline2\nline3"]],
      [["die", "boom1\nboom2"]],
      [["fail", "line1\nline2"], ["die", "d1\nd2"]],
      [["fail", "  leading and trailing  "]],
      [["fail", "err: with: colons"]],
      [["die", ""]],
      [["fail", "unicode: café 日本語"]],
      [["fail", "a\n\nb"], ["interrupt", 3]],
      [["die", "first\nsecond"], ["interrupt", null], ["fail", "third\nfourth"]],
      [["fail", "tab\there"]],
      [["fail", "line1\nline2"], ["fail", "line1\nline2"]],
    ]
    for (let i = 0; i < multilineSpecs.length; i++) {
      const spec = multilineSpecs[i]
      const c = build(spec)
      cases.push({ id: "w25|ml|pretty/" + i, op: "pretty", in: { cause: spec }, out: Cause.pretty(c) })
      cases.push({ id: "w25|ml|prettyErrors/" + i, op: "prettyErrors", in: { cause: spec }, out: Cause.prettyErrors(c).map((e) => e.name + ": " + e.message) })
      cases.push({ id: "w25|ml|squash/" + i, op: "squash", in: { cause: spec }, out: errText(Cause.squash(c)) })
      cases.push({ id: "w25|ml|map/" + i, op: "map", in: { cause: spec }, out: enc(Cause.map(c, (e) => "<" + e + ">")) })
      const fe = Cause.findError(c)
      cases.push({ id: "w25|ml|findError/" + i, op: "findError", in: { cause: spec }, out: Result.isSuccess(fe) ? { ok: fe.success } : { err: enc(fe.failure) } })
      const fd = Cause.findDefect(c)
      cases.push({ id: "w25|ml|findDefect/" + i, op: "findDefect", in: { cause: spec }, out: Result.isSuccess(fd) ? { ok: fd.success } : { err: enc(fd.failure) } })
    }

    const deepTrees = [
      [["fail", "a"], ["die", "d1"], ["interrupt", 1], ["fail", "b"], ["die", "d2"], ["interrupt", 2]],
      [["interrupt", 1], ["interrupt", null], ["interrupt", 2], ["interrupt", 1], ["interrupt", 3]],
      [["fail", "a"], ["fail", "b"], ["fail", "c"], ["fail", "a"], ["fail", "d"]],
      [["die", "d1"], ["die", "d2"], ["die", "d3"], ["die", "d1"], ["interrupt", 4]],
      [["fail", "e1"], ["die", "d1"], ["interrupt", null], ["fail", "e2"], ["interrupt", 5], ["die", "d2"], ["fail", "e1"]],
      [["interrupt", 1], ["fail", "a"], ["interrupt", 2], ["die", "boom"], ["interrupt", 1], ["fail", "a"]],
      [["fail", "line1\nline2"], ["die", "boom\nstack"], ["interrupt", 7], ["fail", "tail"]],
      [["die", "d1"], ["fail", "a"], ["die", "d2"], ["fail", "b"], ["die", "d3"], ["fail", "c"]],
    ]
    for (let i = 0; i < deepTrees.length; i++) {
      const spec = deepTrees[i]
      const c = build(spec)
      cases.push({ id: "w25|deep|pretty/" + i, op: "pretty", in: { cause: spec }, out: Cause.pretty(c) })
      cases.push({ id: "w25|deep|prettyErrors/" + i, op: "prettyErrors", in: { cause: spec }, out: Cause.prettyErrors(c).map((e) => e.name + ": " + e.message) })
      cases.push({ id: "w25|deep|squash/" + i, op: "squash", in: { cause: spec }, out: errText(Cause.squash(c)) })
      const fl = Cause.filterInterruptors(c)
      cases.push({ id: "w25|deep|filterInterruptors/" + i, op: "filterInterruptors", in: { cause: spec }, out: Result.isSuccess(fl) ? { ok: [...fl.success].map((x) => x ?? null) } : { err: enc(fl.failure) } })
    }

    const combineTriples = [
      [[["fail", "a"]], [["fail", "b"]], [["fail", "a"]]],
      [[["fail", "a"], ["die", "d1"]], [["die", "d1"], ["interrupt", 1]], [["interrupt", 1], ["fail", "b"]]],
      [[], [["interrupt", 2]], [["interrupt", null], ["interrupt", 2]]],
      [[["fail", "a"]], [], [["die", "boom"]]],
      [[["interrupt", 1], ["fail", "x"]], [["fail", "y"], ["interrupt", 2]], [["fail", "x"], ["die", "z"]]],
      [[["die", "d1"]], [["die", "d2"]], [["die", "d1"], ["die", "d3"]]],
      [[["fail", "line1\nline2"]], [["die", "boom"]], [["fail", "line1\nline2"], ["interrupt", 3]]],
      [[["fail", "a"], ["fail", "b"]], [["fail", "b"], ["fail", "c"]], [["fail", "c"], ["fail", "a"]]],
      [[["interrupt", null]], [["interrupt", null]], [["interrupt", 1]]],
      [[["fail", "a"], ["die", "d1"], ["interrupt", 1]], [["fail", "b"], ["die", "d2"], ["interrupt", 2]], [["fail", "a"], ["interrupt", 2]]],
    ]
    for (let i = 0; i < combineTriples.length; i++) {
      const [a, b, c] = combineTriples[i]
      const out = Cause.combine(Cause.combine(build(a), build(b)), build(c))
      cases.push({
        id: "w25|combine3/" + i,
        op: "combine3",
        in: { a, b, c },
        out: enc(out),
      })
    }

    return cases
  }
}
