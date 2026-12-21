// Observe: Effect's Logger formats (logfmt, simple, structured, json, the TTY
// pretty logger and the default console logger), LogLevel ordering, labels,
// isEnabled and parsing, Metric states (counter, gauge, histogram, summary,
// frequency, timer), metric boundaries, registry snapshots and Metric.dump,
// and NativeSpan recording (attributes, events, links, status, sampling).
//
// Log records are fed to the loggers directly with a fixed date, fiber id, log
// spans, annotations and cause, so every output is deterministic. Console
// output is rendered as Node prints it (util.format of each console call,
// console.group indenting by two spaces) and recorded as lines. Dates are
// rendered in UTC (process.env.TZ is pinned while the suite runs). Metric and
// span scenarios are small scripts interpreted identically on both sides
// (Observe/oracle_observe_test.mbt).

export const suite = {
  name: "observe",
  pkg: "Observe",
  async cases({ load, rng }) {
    const prevTz = process.env.TZ
    process.env.TZ = "UTC"
    try {
      return await build({ load, rng })
    } finally {
      if (prevTz === undefined) delete process.env.TZ
      else process.env.TZ = prevTz
    }
  }
}

async function build({ load, rng }) {
  const util = await import("node:util")
  const Logger = await load("Logger")
  const References = await load("References")
  const Cause = await load("Cause")
  const Effect = await load("Effect")
  const Exit = await load("Exit")
  const Metric = await load("Metric")
  const Duration = await load("Duration")
  const Schema = await load("Schema")
  const LogLevel = await load("LogLevel")
  const Clock = await load("Clock")
  const Tracer = await load("Tracer")
  const Option = await load("Option")
  const out = []
  const add = (id, op, input, output, tags = []) => out.push({ id, op, in: input, out: output, tags })

  // ---------------------------------------------------------------- LogLevel
  const levels = ["All", "Fatal", "Error", "Warn", "Info", "Debug", "Trace", "None"]
  const tagAll = (...ls) => ls.includes("All") ? ["level-all"] : []
  for (const a of levels) {
    add("level/label/" + a, "level.label", { level: a }, a.toUpperCase(), a === "None" ? ["level-none-label"] : tagAll(a))
    for (const b of levels) {
      add("level/order/" + a + "/" + b, "level.order", { a, b }, {
        gt: LogLevel.isGreaterThan(a, b),
        gte: LogLevel.isGreaterThanOrEqualTo(a, b),
        lt: LogLevel.isLessThan(a, b),
        lte: LogLevel.isLessThanOrEqualTo(a, b)
      }, tagAll(a, b))
    }
  }
  const severities = ["Fatal", "Error", "Warn", "Info", "Debug", "Trace"]
  for (const level of severities) {
    for (const min of levels) {
      const enabled = Effect.runSync(LogLevel.isEnabled(level).pipe(Effect.provideService(References.MinimumLogLevel, min)))
      add("level/enabled/" + level + "/" + min, "level.enabled", { level, min }, enabled)
    }
  }
  add("level/sorted", "level.sorted", { levels: levels.filter((l) => l !== "All") },
    [...levels].filter((l) => l !== "All").sort((x, y) => LogLevel.Order(x, y)))
  const decodeLevel = Schema.decodeUnknownExit(Schema.Literals(LogLevel.values))
  for (const raw of ["Info", "Debug", "Trace", "Warn", "Error", "Fatal", "None", "All", "info", "INFO", "warn", "Warning", "warning", "off", "none", " Info", "Info ", "", "Inf", "error ", "FATAL", "trace", "all"]) {
    const exit = decodeLevel(raw)
    const outv = Exit.isSuccess(exit) ? exit.value : null
    const lenient = outv === null || raw === "All"
    add("level/parse/" + JSON.stringify(raw), "level.parse", { raw }, outv, lenient ? ["parse-lenient"] : [])
  }

  // ------------------------------------------------------------------ Logger
  const causeOf = (spec) => {
    if (spec === null) return Cause.empty
    let c = Cause.empty
    for (const [kind, msg] of spec) c = Cause.combine(c, kind === "fail" ? Cause.fail(msg) : Cause.die(msg))
    return c
  }
  // A fake fiber exposing the log spans, annotations and a recording console.
  const record = (logger, e) => {
    const lines = []
    let indent = 0
    const write = (...args) => {
      const text = util.format(...args)
      for (const line of text.split("\n")) lines.push(" ".repeat(indent) + line)
    }
    const fakeConsole = {
      log: write, error: write, info: write, warn: write, debug: write, trace: write,
      group: () => { indent += 2 },
      groupEnd: () => { indent = Math.max(0, indent - 2) }
    }
    const annotations = {}
    for (const [k, v] of e.annotations) annotations[k] = v
    const fiber = {
      id: e.fiber,
      getRef: (ref) => {
        if (ref === References.CurrentLogSpans) return e.spans
        if (ref === References.CurrentLogAnnotations) return annotations
        if (ref.key === "effect/Console") return fakeConsole
        return ref.defaultValue ? ref.defaultValue() : undefined
      }
    }
    const result = logger.log({
      message: e.message,
      logLevel: e.level,
      cause: causeOf(e.cause),
      fiber,
      date: new Date(e.date)
    })
    return { result, lines }
  }
  const messages = ["hello", "", "hello world", "say \"hi\"", "a=b", "line1\nline2", "tab\there", "back\\slash", "q\\\"x", "ünïcödé ✓", "\u0001ctl", "trailing ", "x", "{json:1}", "'single'"]
  const dates = [0, 1700000000123, 951782400000, -1, 1234567890, 253402300799999, 86399999, 1000]
  const spanSets = [[], [["db", -5]], [["a b", -1200], ["c=d", 0]], [["req", -42], ["inner", -7], ["x\"y", -1]]]
  const annotationSets = [
    [], [["user", "alice"]], [["k", "v w"], ["n", "1"]], [["key with space", "x"]], [["q\"k", "\"quoted\""]],
    [["empty", ""]], [["a", "1"], ["b", "two words"], ["c", "x=y"]], [["path", "/tmp/a b"], ["nl", "l1\nl2"]],
    [["id", "it's"]], [["k-1", "v"], ["k_2", "a\tb"]]
  ]
  const causes = [null, null, null, [["fail", "boom"]], [["die", "crash"]], [["fail", "a"], ["die", "b"]], [["fail", "multi word error"]]]
  const pick = (r, xs) => xs[Math.floor(r() * xs.length)]
  const r = rng(0x0b5e)
  const entries = []
  for (let i = 0; i < 48; i++) {
    const date = pick(r, dates)
    entries.push({
      level: severities[i % severities.length],
      message: i < messages.length ? messages[i] : pick(r, messages),
      date,
      fiber: pick(r, [0, 1, 7, 42, 1234]),
      spans: pick(r, spanSets).map(([l, d]) => [l, date + d]),
      annotations: i < annotationSets.length ? annotationSets[i] : pick(r, annotationSets),
      cause: i < 6 ? null : pick(r, causes)
    })
  }
  entries.forEach((e, i) => {
    const id = "log/" + i + "/"
    add(id + "logfmt", "log.logfmt", e, record(Logger.formatLogFmt, e).result)
    add(id + "simple", "log.simple", e, record(Logger.formatSimple, e).result)
    add(id + "structured", "log.structured", e, JSON.parse(JSON.stringify(record(Logger.formatStructured, e).result)))
    add(id + "json", "log.json", e, record(Logger.formatJson, e).result)
    add(id + "pretty", "log.pretty", e, record(Logger.consolePrettyTty({ colors: false }), e).lines)
    add(id + "prettyColor", "log.prettyColor", e, record(Logger.consolePrettyTty({ colors: true }), e).lines)
    add(id + "default", "log.default", e, record(Logger.defaultLogger, e).lines)
  })

  // ------------------------------------------------------------------ Metric
  // A fixed, manually advanced clock (TestClock adjustments are asynchronous).
  const fixedClock = (state) => ({
    currentTimeMillisUnsafe: () => state.now,
    currentTimeMillis: Effect.sync(() => state.now),
    currentTimeNanosUnsafe: () => BigInt(state.now) * 1000000n,
    currentTimeNanos: Effect.sync(() => BigInt(state.now) * 1000000n),
    sleep: () => Effect.void
  })
  const runMetric = (eff, now = 0) =>
    Effect.runSync(eff.pipe(
      Effect.provideService(Metric.MetricRegistry, new Map()),
      Effect.provideService(Clock.Clock, fixedClock({ now }))
    ))
  const num = (n) => typeof n === "bigint" ? Number(n) : n

  // Boundaries
  const linear = [[0, 10, 5], [1, 1, 3], [-10, 5, 6], [0.5, 0.25, 8], [10, 10, 1], [5, 5, 2], [0, 1, 0], [100, -10, 5], [0, 0, 4], [-1, 1, 4], [0.1, 0.1, 10], [1e6, 1e6, 4]]
  for (const [start, width, count] of linear) {
    add("boundaries/linear/" + [start, width, count].join(","), "boundaries.linear", { start, width, count },
      [...Metric.linearBoundaries({ start, width, count })])
  }
  const expo = [[1, 2, 5], [0.5, 2, 35], [1, 10, 4], [2, 0.5, 5], [0, 2, 4], [1, 1, 3], [-1, 2, 4], [0.001, 3, 6], [1, 2, 1], [1, 2, 0], [100, 1.5, 7]]
  for (const [start, factor, count] of expo) {
    add("boundaries/exponential/" + [start, factor, count].join(","), "boundaries.exponential", { start, factor, count },
      [...Metric.exponentialBoundaries({ start, factor, count })])
  }
  const iterables = [[1, 2, 3], [3, 1, 2], [1, 1, 2, 2], [-1, 0, 1], [], [0], [5, Infinity], [0.5, 0.25, 0.5], [10, -10, 20, 10], [1e-9, 1e9]]
  for (const values of iterables) {
    add("boundaries/fromIterable/" + JSON.stringify(values), "boundaries.fromIterable", { values: values.map((v) => v === Infinity ? "Infinity" : v) },
      [...Metric.boundariesFromIterable(values)])
  }

  // Counters: [op, value] with op update|modify.
  const counterScripts = [
    { incremental: false, bigint: false, ops: [] },
    { incremental: false, bigint: false, ops: [["update", 1], ["update", 2.5], ["modify", 3]] },
    { incremental: false, bigint: false, ops: [["update", 5], ["update", -2], ["modify", -10]] },
    { incremental: true, bigint: false, ops: [["update", 5], ["update", -2], ["modify", -10], ["update", 0]] },
    { incremental: true, bigint: false, ops: [["update", 0.1], ["update", 0.2]] },
    { incremental: false, bigint: true, ops: [["update", "10"], ["update", "-3"], ["modify", "100"]] },
    { incremental: true, bigint: true, ops: [["update", "10"], ["update", "-3"], ["modify", "7"]] },
    { incremental: false, bigint: true, ops: [["update", "9007199254740991"], ["update", "1"]] },
    { incremental: false, bigint: false, ops: [["update", 1e300], ["update", 1e300]] },
    { incremental: true, bigint: false, ops: [["update", -1]] },
    { incremental: false, bigint: false, ops: [["update", 0.1], ["update", 0.2], ["update", 0.3]] }
  ]
  counterScripts.forEach((s, i) => {
    const c = Metric.counter("c", s.bigint ? { bigint: true, incremental: s.incremental } : { incremental: s.incremental })
    const v = (x) => s.bigint ? BigInt(x) : x
    const state = runMetric(Effect.gen(function*() {
      for (const [op, x] of s.ops) yield* (op === "update" ? Metric.update(c, v(x)) : Metric.modify(c, v(x)))
      return yield* Metric.value(c)
    }))
    add("counter/" + i, "metric.counter", s, { count: num(state.count), incremental: state.incremental })
  })
  const gaugeScripts = [
    { ops: [] }, { ops: [["update", 5]] }, { ops: [["update", 5], ["modify", 2]] }, { ops: [["modify", -3], ["modify", -4]] },
    { ops: [["update", 1.5], ["update", -2.25]] }, { ops: [["modify", 0.1], ["modify", 0.2]] }, { ops: [["update", 10], ["modify", -10], ["modify", 1]] },
    { bigint: true, ops: [["update", "5"], ["modify", "-7"]] }
  ]
  gaugeScripts.forEach((s, i) => {
    const g = Metric.gauge("g", s.bigint ? { bigint: true } : undefined)
    const v = (x) => s.bigint ? BigInt(x) : x
    const state = runMetric(Effect.gen(function*() {
      for (const [op, x] of s.ops) yield* (op === "update" ? Metric.update(g, v(x)) : Metric.modify(g, v(x)))
      return yield* Metric.value(g)
    }))
    add("gauge/" + i, "metric.gauge", { bigint: !!s.bigint, ops: s.ops }, { value: num(state.value) })
  })

  // Histograms: boundaries given explicitly or as a linear/exponential spec.
  const histBounds = (b) => b.linear ? Metric.linearBoundaries(b.linear) : b.exponential ? Metric.exponentialBoundaries(b.exponential) : b.values
  const histScripts = []
  const hr = rng(0x4157)
  const sampleValues = (n, scale) => Array.from({ length: n }, () => Math.round(hr() * scale * 100) / 100)
  const boundSpecs = [
    { linear: { start: 0, width: 10, count: 5 } }, { exponential: { start: 1, factor: 2, count: 6 } }, { values: [1, 5, 10] },
    { values: [10, 1, 5] }, { values: [] }, { linear: { start: 1, width: 1, count: 3 } }, { exponential: { start: 0.5, factor: 2, count: 35 } }
  ]
  for (const b of boundSpecs) {
    histScripts.push({ bounds: b, values: [] })
    histScripts.push({ bounds: b, values: [0, 1, 5, 10, 10.5, 100, -3] })
    histScripts.push({ bounds: b, values: sampleValues(25, 60) })
  }
  histScripts.push({ bounds: { values: [1, 2, 3] }, values: [1, 2, 3, 1, 2, 3] })
  histScripts.push({ bounds: { linear: { start: 0, width: 0.1, count: 11 } }, values: [0.1, 0.2, 0.30000000000000004, 0.3, 1] })
  histScripts.forEach((s, i) => {
    const h = Metric.histogram("h", { boundaries: histBounds(s.bounds) })
    const st = runMetric(Effect.gen(function*() {
      for (const x of s.values) yield* Metric.update(h, x)
      return yield* Metric.value(h)
    }))
    add("histogram/" + i, "metric.histogram", s, { buckets: st.buckets.map(([b, c]) => [b, c]), count: st.count, min: st.min, max: st.max, sum: st.sum })
  })

  // Summaries: observations at explicit timestamps, read at "now".
  const summaryScripts = []
  const sr = rng(0x5a11)
  const qsets = [[0.5], [0.5, 0.9, 0.99], [0, 0.25, 0.5, 0.75, 1], [0.99, 0.1, 0.5], [0.1, 0.2, 0.3, 0.4, 0.6, 0.7, 0.8, 0.9]]
  for (const quantiles of qsets) {
    summaryScripts.push({ quantiles, maxSize: 10, maxAge: 60000, now: 0, obs: [] })
    summaryScripts.push({ quantiles, maxSize: 100, maxAge: 60000, now: 1000, obs: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map((v) => [v, 0]) })
    summaryScripts.push({ quantiles, maxSize: 5, maxAge: 60000, now: 100, obs: [9, 1, 8, 2, 7, 3, 6].map((v, k) => [v, k]) })
    summaryScripts.push({ quantiles, maxSize: 50, maxAge: 1000, now: 5000, obs: Array.from({ length: 20 }, (_, k) => [Math.round(sr() * 1000) / 10, k * 300]) })
    summaryScripts.push({ quantiles, maxSize: 3, maxAge: 100, now: 200, obs: [[5, 50], [1, 100], [3, 150], [2, 210]] })
  }
  summaryScripts.push({ quantiles: [0.5], maxSize: 0, maxAge: 1000, now: 0, obs: [[1, 0], [2, 0]] })
  summaryScripts.push({ quantiles: [0.5, 0.95], maxSize: 4, maxAge: 0, now: 10, obs: [[1, 10], [2, 9], [3, 10]] })
  summaryScripts.push({ quantiles: [0.5], maxSize: 4, maxAge: 1000, now: 10, obs: [[-5, 0], [-1, 0], [0, 0]] })
  summaryScripts.forEach((s, i) => {
    const m = Metric.summaryWithTimestamp("s", { quantiles: s.quantiles, maxSize: s.maxSize, maxAge: Duration.millis(s.maxAge) })
    const st = runMetric(Effect.gen(function*() {
      for (const o of s.obs) yield* Metric.update(m, o)
      return yield* Metric.value(m)
    }), s.now)
    add("summary/" + i, "metric.summary", s, { quantiles: st.quantiles.map(([q, v]) => [q, v ?? null]), count: st.count, min: st.min, max: st.max, sum: st.sum })
  })

  const freqScripts = [
    { words: [] }, { words: ["a", "b", "a", "c", "a"] }, { preregistered: ["x", "y"], words: [] },
    { preregistered: ["x", "y"], words: ["y", "z", "y"] }, { words: ["", " ", ""] }, { words: ["b", "a", "b", "a", "c"] }
  ]
  freqScripts.forEach((s, i) => {
    const f = Metric.frequency("f", s.preregistered ? { preregisteredWords: s.preregistered } : undefined)
    const st = runMetric(Effect.gen(function*() {
      for (const w of s.words) yield* Metric.update(f, w)
      return yield* Metric.value(f)
    }))
    add("frequency/" + i, "metric.frequency", s, { occurrences: [...st.occurrences.entries()] })
  })

  const timerScripts = [{ millis: [] }, { millis: [0.3, 1, 2, 3, 100, 1e9] }, { millis: [5, 50], boundaries: [10, 100] }]
  timerScripts.forEach((s, i) => {
    const t = Metric.timer("t", s.boundaries ? { boundaries: s.boundaries } : undefined)
    const snap = runMetric(Effect.gen(function*() {
      yield* Metric.value(t)
      for (const ms of s.millis) yield* Metric.update(t, Duration.millis(ms))
      return yield* Metric.snapshot
    }))
    const m = snap[0]
    add("timer/" + i, "metric.timer", s, {
      attributes: m.attributes ?? null,
      buckets: m.state.buckets.map(([b, c]) => [b, c]), count: m.state.count, min: m.state.min, max: m.state.max, sum: m.state.sum
    })
  })

  // Registry scenarios: snapshot projection and Metric.dump.
  // Metric spec: {type, name, description?, attributes?, ops}
  const makeMetric = (m) => {
    const opts = { description: m.description, attributes: m.attributes }
    switch (m.type) {
      case "counter": return Metric.counter(m.name, { ...opts, incremental: !!m.incremental })
      case "gauge": return Metric.gauge(m.name, opts)
      case "histogram": return Metric.histogram(m.name, { ...opts, boundaries: m.boundaries })
      case "summary": return Metric.summaryWithTimestamp(m.name, { ...opts, quantiles: m.quantiles, maxSize: 100, maxAge: Duration.minutes(1) })
      case "frequency": return Metric.frequency(m.name, opts)
    }
  }
  const scenarios = [
    [{ type: "counter", name: "requests", ops: [1, 2, 3] }],
    [{ type: "counter", name: "requests", description: "Total requests", attributes: { method: "GET" }, ops: [5] },
     { type: "counter", name: "requests", description: "Total requests", attributes: { method: "POST" }, ops: [2] }],
    [{ type: "gauge", name: "temp", ops: [21.5] }, { type: "counter", name: "a_first", ops: [1] }],
    [{ type: "histogram", name: "latency", boundaries: [1, 5, 10], ops: [0.5, 3, 7, 20] }],
    [{ type: "histogram", name: "empty_hist", boundaries: [1, 2], ops: [] }],
    [{ type: "summary", name: "sizes", quantiles: [0.5, 0.9], ops: [[10, 0], [20, 0], [30, 0]] }],
    [{ type: "summary", name: "nosamples", quantiles: [0.5], ops: [] }],
    [{ type: "frequency", name: "status", ops: ["200", "404", "200"] }],
    [{ type: "counter", name: "zeta", attributes: { b: "2", a: "1" }, ops: [1] },
     { type: "gauge", name: "alpha", description: "an alpha gauge", ops: [3] },
     { type: "frequency", name: "mid", ops: ["x"] },
     { type: "histogram", name: "beta", attributes: { unit: "ms" }, boundaries: [10], ops: [5, 15] }],
    [{ type: "counter", name: "same", ops: [1] }, { type: "gauge", name: "same", ops: [2] }],
    [{ type: "counter", name: "incr", incremental: true, ops: [1, -5, 2] }]
  ]
  const projState = (type, st) => {
    switch (type) {
      case "Counter": return { count: num(st.count), incremental: st.incremental }
      case "Gauge": return { value: num(st.value) }
      case "Histogram": return { buckets: st.buckets.map(([b, c]) => [b, c]), count: st.count, min: st.min, max: st.max, sum: st.sum }
      case "Summary": return { quantiles: st.quantiles.map(([q, v]) => [q, v ?? null]), count: st.count, min: st.min, max: st.max, sum: st.sum }
      case "Frequency": return { occurrences: [...st.occurrences.entries()] }
    }
  }
  scenarios.forEach((sc, i) => {
    const run = (read) => runMetric(Effect.gen(function*() {
      for (const m of sc) {
        const metric = makeMetric(m)
        if (m.ops.length === 0) yield* Metric.value(metric)
        for (const x of m.ops) yield* Metric.update(metric, x)
      }
      return yield* read
    }), 1000)
    const snap = run(Metric.snapshot)
    add("registry/" + i + "/snapshot", "registry.snapshot", { metrics: sc },
      snap.map((m) => ({ id: m.id, type: m.type, description: m.description ?? null, attributes: m.attributes ?? null, state: projState(m.type, m.state) })))
    add("registry/" + i + "/dump", "registry.dump", { metrics: sc }, run(Metric.dump))
  })

  // ------------------------------------------------------------------ Tracer
  // Steps: start {id,name,parent?,external?,root?,sampled?,kind?,attrs?,links?},
  // attr {id,k,v}, event {id,name,attrs?}, link {id,to,attrs?}, advance {ms},
  // end {id,exit}. Times are milliseconds on a TestClock starting at 0.
  const exitOf = (e) => e === "fail" ? Exit.fail("e") : e === "die" ? Exit.die("d") : e === "interrupt" ? Exit.interrupt() : Exit.void
  const runTrace = (steps) => {
    const clockState = { now: 0 }
    return Effect.runSync(Effect.gen(function*() {
    const spans = new Map()
    const order = []
    const external = Tracer.externalSpan({ traceId: "0af7651916cd43dd8448eb211c80319c", spanId: "b7ad6b7169203331", sampled: true })
    const externalUnsampled = Tracer.externalSpan({ traceId: "0af7651916cd43dd8448eb211c80319c", spanId: "b7ad6b7169203332", sampled: false })
    for (const s of steps) {
      const now = BigInt(clockState.now) * 1000000n
      switch (s.op) {
        case "start": {
          const parent = s.parent !== undefined ? spans.get(s.parent) : s.external === "sampled" ? external : s.external === "unsampled" ? externalUnsampled : undefined
          const span = yield* Effect.makeSpan(s.name, {
            parent, root: s.root, sampled: s.sampled, kind: s.kind,
            attributes: s.attrs ? Object.fromEntries(s.attrs) : undefined,
            links: s.links ? s.links.map(([to, attrs]) => ({ span: spans.get(to), attributes: Object.fromEntries(attrs) })) : undefined
          })
          spans.set(s.id, span)
          order.push(s.id)
          break
        }
        case "attr": spans.get(s.id).attribute(s.k, s.v); break
        case "event": spans.get(s.id).event(s.name, now, s.attrs ? Object.fromEntries(s.attrs) : undefined); break
        case "link": spans.get(s.id).addLinks([{ span: spans.get(s.to), attributes: Object.fromEntries(s.attrs ?? []) }]); break
        case "advance": clockState.now += s.ms; break
        case "end": spans.get(s.id).end(now, exitOf(s.exit)); break
      }
    }
    const idOf = (span) => {
      for (const [k, v] of spans) if (v === span) return k
      return span && span._tag === "ExternalSpan" ? "external" : null
    }
    const ms = (n) => Number(n / 1000000n)
    return order.map((id) => {
      const sp = spans.get(id)
      const parent = Option.getOrUndefined(sp.parent)
      return {
        id, name: sp.name, kind: sp.kind, sampled: sp.sampled,
        parent: parent ? idOf(parent) : null,
        sameTrace: parent ? parent.traceId === sp.traceId : null,
        start: ms(sp.status.startTime),
        end: sp.status._tag === "Ended" ? ms(sp.status.endTime) : null,
        exit: sp.status._tag === "Ended" ? (Exit.isSuccess(sp.status.exit) ? "success" : Cause.hasDies(sp.status.exit.cause) ? "die" : Cause.hasFails(sp.status.exit.cause) ? "fail" : "interrupt") : null,
        attributes: [...sp.attributes.entries()].map(([k, v]) => [k, String(v)]),
        events: (sp._events ?? []).map(([n, t, a]) => [n, ms(t), Object.entries(a).map(([k, v]) => [k, String(v)])]),
        links: sp.links.map((l) => [idOf(l.span), Object.entries(l.attributes).map(([k, v]) => [k, String(v)])])
      }
    })
  }).pipe(Effect.provideService(Clock.Clock, fixedClock(clockState))))
  }
  const traces = [
    [{ op: "start", id: "a", name: "root" }, { op: "advance", ms: 5 }, { op: "end", id: "a", exit: "success" }],
    [{ op: "start", id: "a", name: "root", kind: "server", attrs: [["http.method", "GET"], ["http.route", "/x"]] },
     { op: "start", id: "b", name: "child", parent: "a", kind: "client" }, { op: "advance", ms: 3 }, { op: "end", id: "b", exit: "fail" },
     { op: "advance", ms: 2 }, { op: "end", id: "a", exit: "success" }],
    [{ op: "start", id: "a", name: "s" }, { op: "attr", id: "a", k: "k", v: "1" }, { op: "attr", id: "a", k: "k", v: "2" },
     { op: "attr", id: "a", k: "j", v: "3" }, { op: "end", id: "a", exit: "success" }, { op: "attr", id: "a", k: "late", v: "x" }],
    [{ op: "start", id: "a", name: "s" }, { op: "advance", ms: 1 }, { op: "event", id: "a", name: "e1" },
     { op: "advance", ms: 4 }, { op: "event", id: "a", name: "e2", attrs: [["x", "y"]] }, { op: "end", id: "a", exit: "die" },
     { op: "event", id: "a", name: "late" }],
    [{ op: "start", id: "a", name: "s" }, { op: "advance", ms: 7 }, { op: "end", id: "a", exit: "interrupt" },
     { op: "advance", ms: 7 }, { op: "end", id: "a", exit: "success" }],
    [{ op: "start", id: "a", name: "p", sampled: false }, { op: "start", id: "b", name: "c", parent: "a" },
     { op: "start", id: "c", name: "c2", parent: "a", sampled: true }, { op: "start", id: "d", name: "gc", parent: "b" }],
    [{ op: "start", id: "a", name: "p" }, { op: "start", id: "b", name: "r", parent: "a", root: true }, { op: "start", id: "c", name: "fresh", root: true }],
    [{ op: "start", id: "a", name: "from-ext", external: "sampled" }, { op: "start", id: "b", name: "from-ext-unsampled", external: "unsampled" },
     { op: "start", id: "c", name: "child", parent: "b" }],
    [{ op: "start", id: "a", name: "target" }, { op: "start", id: "b", name: "linker", links: [["a", [["rel", "follows"]]]] },
     { op: "link", id: "b", to: "a", attrs: [["n", "2"]] }, { op: "end", id: "b", exit: "success" }, { op: "link", id: "b", to: "a" }],
    [{ op: "start", id: "a", name: "k1", kind: "producer" }, { op: "start", id: "b", name: "k2", kind: "consumer" },
     { op: "start", id: "c", name: "k3", kind: "internal" }],
    [{ op: "advance", ms: 1000 }, { op: "start", id: "a", name: "late-start" }, { op: "advance", ms: 250 },
     { op: "start", id: "b", name: "child", parent: "a", attrs: [["a", "1"]] }, { op: "advance", ms: 250 }, { op: "end", id: "b", exit: "success" },
     { op: "end", id: "a", exit: "fail" }],
    [{ op: "start", id: "a", name: "unsampled", sampled: false, attrs: [["k", "v"]] }, { op: "event", id: "a", name: "ev" },
     { op: "end", id: "a", exit: "success" }],
    [{ op: "start", id: "a", name: "a" }, { op: "start", id: "b", name: "b", parent: "a" }, { op: "start", id: "c", name: "c", parent: "b" },
     { op: "advance", ms: 1 }, { op: "end", id: "c", exit: "success" }, { op: "advance", ms: 1 }, { op: "end", id: "b", exit: "success" },
     { op: "advance", ms: 1 }, { op: "end", id: "a", exit: "success" }],
    [{ op: "start", id: "a", name: "attrs", attrs: [["z", "1"], ["a", "2"], ["m", "3"]] }, { op: "attr", id: "a", k: "a", v: "9" }]
  ]
  traces.forEach((steps, i) => add("trace/" + i, "trace", { steps }, runTrace(steps)))


  // === Wave 24: Deepen Logger, Metric, Registry, and Tracer ===
  // 1. Logger edge entries (10 entries x 7 formatters = +70 cases)
  const w24LogEntries = [
    { level: "Info", message: "crlf\r\nline2", date: Date.UTC(2024, 1, 29, 23, 59, 59, 999), fiber: 0, spans: [["leap", Date.UTC(2024, 1, 29, 23, 59, 59, 999) - 1]], annotations: [["k", "v\r\nx"]], cause: null },
    { level: "Warn", message: "rocket 🚀🔥 café", date: 1700000000000, fiber: 99, spans: [["é=✓", 1700000000000 - 3661001]], annotations: [["emoji", "🎯"], ["lang", "日本語"]], cause: [["fail", "érror 🚀"]] },
    { level: "Error", message: '{"a":"b","n":1}', date: -86400000, fiber: 7, spans: [["pre-epoch", -86400000 - 500]], annotations: [["json", '{"x":true}']], cause: [["die", "panic\nline2"]] },
    { level: "Fatal", message: "   ", date: 0, fiber: 42, spans: [["zero", 0], ["future", 50]], annotations: [["spaces", "   "], ["eq", "a=b=c"]], cause: [["fail", "f1"], ["fail", "f2"], ["die", "d1"]] },
    { level: "Debug", message: "true", date: 1000, fiber: 1, spans: [["a\nb", 900], ["a\"b", 950]], annotations: [["bool", "false"], ["nil", "null"], ["num", "123"]], cause: null },
    { level: "Trace", message: "\u001b[31mred\u001b[0m", date: 1700000000500, fiber: 12345, spans: [], annotations: [["ansi", "\u001b[1mbold\u001b[0m"]], cause: null },
    { level: "Info", message: "null\u0000byte", date: 1700000000001, fiber: 2, spans: [["s1", 1700000000001]], annotations: [["", "empty-key"], ["empty-val", ""]], cause: null },
    { level: "Warn", message: "a\\b\"c\'d\te", date: 946684800000, fiber: 3, spans: [["y2k", 946684799000]], annotations: [["dup", "first"], ["dup", "second"]], cause: [["fail", "say \"hi\"\\bye"]] },
    { level: "Error", message: "very_long_" + "x".repeat(80), date: 1700000000999, fiber: 8, spans: [["outer", 1700000000000], ["mid", 1700000000500], ["inner", 1700000000900]], annotations: [["a", "1"], ["b", "2"], ["c", "3"], ["d", "4"]], cause: [["die", "deep crash"]] },
    { level: "Info", message: "backtick ` and $var", date: 1234567890123, fiber: 0, spans: [["sp", 1234567890123 - 10]], annotations: [["sym", "`$@#%^&*()"]], cause: null },
  ]
  w24LogEntries.forEach((e, i) => {
    const id = "log/w24-" + i + "/"
    add(id + "logfmt", "log.logfmt", e, record(Logger.formatLogFmt, e).result)
    add(id + "simple", "log.simple", e, record(Logger.formatSimple, e).result)
    add(id + "structured", "log.structured", e, JSON.parse(JSON.stringify(record(Logger.formatStructured, e).result)))
    add(id + "json", "log.json", e, record(Logger.formatJson, e).result)
    add(id + "pretty", "log.pretty", e, record(Logger.consolePrettyTty({ colors: false }), e).lines)
    add(id + "prettyColor", "log.prettyColor", e, record(Logger.consolePrettyTty({ colors: true }), e).lines)
    add(id + "default", "log.default", e, record(Logger.defaultLogger, e).lines)
  })

  // 2. Metric Counters (+10)
  const w24Counters = [
    { incremental: false, bigint: false, ops: [["update", 0], ["modify", 0]] },
    { incremental: false, bigint: false, ops: [["modify", -5], ["update", 5]] },
    { incremental: true, bigint: false, ops: [["update", 1], ["update", -1], ["modify", 3], ["modify", -2]] },
    { incremental: true, bigint: false, ops: [["modify", -100], ["update", 0.5], ["update", 0.5]] },
    { incremental: false, bigint: false, ops: [["update", 1e-6], ["update", 1e-6], ["update", 1e6]] },
    { incremental: false, bigint: true, ops: [["update", "0"], ["modify", "0"]] },
    { incremental: false, bigint: true, ops: [["update", "-50"], ["modify", "-25"], ["update", "75"]] },
    { incremental: true, bigint: true, ops: [["update", "-10"], ["update", "0"], ["modify", "-5"], ["modify", "12"]] },
    { incremental: false, bigint: true, ops: [["update", "1000000000000"], ["update", "2000000000000"]] },
    { incremental: true, bigint: false, ops: [["update", 10], ["update", 20], ["update", -30], ["update", 5]] },
  ]
  w24Counters.forEach((s, i) => {
    const c = Metric.counter("c_w24_" + i, s.bigint ? { bigint: true, incremental: s.incremental } : { incremental: s.incremental })
    const v = (x) => s.bigint ? BigInt(x) : x
    const state = runMetric(Effect.gen(function*() {
      for (const [op, x] of s.ops) yield* (op === "update" ? Metric.update(c, v(x)) : Metric.modify(c, v(x)))
      return yield* Metric.value(c)
    }))
    add("counter/w24-" + i, "metric.counter", s, { count: num(state.count), incremental: state.incremental })
  })

  // 3. Metric Gauges (+8)
  const w24Gauges = [
    { ops: [["update", 0]] },
    { ops: [["update", -100.5], ["modify", 50.25], ["modify", 50.25]] },
    { ops: [["modify", 10], ["update", 3], ["modify", -1]] },
    { ops: [["update", 1e9], ["modify", -1e9]] },
    { ops: [["update", -0.001], ["modify", -0.002], ["update", 42]] },
    { bigint: true, ops: [["update", "0"], ["modify", "100"], ["update", "-50"]] },
    { bigint: true, ops: [["modify", "10"], ["modify", "20"], ["modify", "-30"]] },
    { bigint: true, ops: [] },
  ]
  w24Gauges.forEach((s, i) => {
    const g = Metric.gauge("g_w24_" + i, s.bigint ? { bigint: true } : undefined)
    const v = (x) => s.bigint ? BigInt(x) : x
    const state = runMetric(Effect.gen(function*() {
      for (const [op, x] of s.ops) yield* (op === "update" ? Metric.update(g, v(x)) : Metric.modify(g, v(x)))
      return yield* Metric.value(g)
    }))
    add("gauge/w24-" + i, "metric.gauge", { bigint: !!s.bigint, ops: s.ops }, { value: num(state.value) })
  })

  // 4. Metric Histograms (+14)
  const w24Hists = [
    { bounds: { values: [-10, -5, 0, 5, 10] }, values: [-20, -10, -5, -1, 0, 5, 10, 20] },
    { bounds: { values: [0] }, values: [-1, 0, 1] },
    { bounds: { values: [5, 1, 4, 2, 3] }, values: [0, 1, 2, 3, 4, 5, 6] },
    { bounds: { values: [1, 2, 3] }, values: [-100, -50, -1] },
    { bounds: { values: [1, 2, 3] }, values: [10, 20, 30] },
    { bounds: { values: [1e-6, 1e-3, 1, 1e3, 1e6] }, values: [0, 1e-7, 1e-6, 0.5, 1e6, 1e7] },
    { bounds: { linear: { start: -5, width: 2.5, count: 6 } }, values: [-6, -5, -2.5, 0, 2.5, 5, 7.5, 10] },
    { bounds: { linear: { start: 0, width: 10, count: 1 } }, values: [-1, 0, 1] },
    { bounds: { linear: { start: 0, width: 10, count: 0 } }, values: [0, 5, 10] },
    { bounds: { exponential: { start: 1, factor: 1, count: 4 } }, values: [0, 1, 2] },
    { bounds: { exponential: { start: 1, factor: 2, count: 1 } }, values: [0, 1, 2] },
    { bounds: { exponential: { start: 10, factor: 3, count: 4 } }, values: [9, 10, 29, 30, 89, 90, 270] },
    { bounds: { values: [10] }, values: [10, 10, 10, 10] },
    { bounds: { values: [] }, values: [-5, 0, 5] },
  ]
  w24Hists.forEach((s, i) => {
    const h = Metric.histogram("h_w24_" + i, { boundaries: histBounds(s.bounds) })
    const st = runMetric(Effect.gen(function*() {
      for (const x of s.values) yield* Metric.update(h, x)
      return yield* Metric.value(h)
    }))
    add("histogram/w24-" + i, "metric.histogram", s, { buckets: st.buckets.map(([b, c]) => [b, c]), count: st.count, min: st.min, max: st.max, sum: st.sum })
  })

  // 5. Metric Summaries (+14)
  const w24Summaries = [
    { quantiles: [0, 0.5, 1], maxSize: 10, maxAge: 1000, now: 500, obs: [[42, 500]] },
    { quantiles: [0, 0.25, 0.5, 0.75, 1], maxSize: 10, maxAge: 1000, now: 500, obs: [[10, 100], [20, 200]] },
    { quantiles: [0.5, 0.9, 0.99], maxSize: 10, maxAge: 1000, now: 500, obs: [[5, 100], [5, 200], [5, 300], [5, 400]] },
    { quantiles: [0.5], maxSize: 1, maxAge: 1000, now: 500, obs: [[10, 100], [20, 200], [30, 300]] },
    { quantiles: [0.5, 0.9], maxSize: 10, maxAge: 100, now: 200, obs: [[1, 99], [2, 100], [3, 101], [4, 200]] },
    { quantiles: [0.5], maxSize: 10, maxAge: 100, now: 500, obs: [[1, 10], [2, 20], [3, 30]] },
    { quantiles: [0, 0.5, 1], maxSize: 10, maxAge: 1000, now: 500, obs: [[30, 300], [10, 100], [20, 200]] },
    { quantiles: [0.5, 0.5, 0.9], maxSize: 10, maxAge: 1000, now: 500, obs: [[1, 100], [2, 200], [3, 300], [4, 400]] },
    { quantiles: [], maxSize: 10, maxAge: 1000, now: 500, obs: [[1, 100], [2, 200]] },
    { quantiles: [0.1, 0.5, 0.9], maxSize: 10, maxAge: 1000, now: 500, obs: [[-100, 100], [-50, 200], [0, 300], [50, 400], [100, 500]] },
    { quantiles: [0.5, 0.95], maxSize: 3, maxAge: 1000, now: 100, obs: [[100, 1], [1, 2], [50, 3], [2, 4], [75, 5]] },
    { quantiles: [0.25, 0.75], maxSize: 10, maxAge: 1000, now: 500, obs: [[0.1, 100], [0.2, 200], [0.3, 300], [0.4, 400]] },
    { quantiles: [0.5], maxSize: 2, maxAge: 50, now: 100, obs: [[10, 40], [20, 60], [30, 80]] },
    { quantiles: [0, 1], maxSize: 5, maxAge: 1000, now: 100, obs: [[7, 10], [7, 20]] },
  ]
  w24Summaries.forEach((s, i) => {
    const m = Metric.summaryWithTimestamp("s_w24_" + i, { quantiles: s.quantiles, maxSize: s.maxSize, maxAge: Duration.millis(s.maxAge) })
    const st = runMetric(Effect.gen(function*() {
      for (const o of s.obs) yield* Metric.update(m, o)
      return yield* Metric.value(m)
    }), s.now)
    add("summary/w24-" + i, "metric.summary", s, { quantiles: st.quantiles.map(([q, v]) => [q, v ?? null]), count: st.count, min: st.min, max: st.max, sum: st.sum })
  })

  // 6. Metric Frequencies (+8) & Timers (+5)
  const w24Freqs = [
    { words: ["A", "a", "A", "b", "B"] },
    { words: ["🚀", "🔥", "🚀", "café", "café"] },
    { words: ["a=b", "a\"b", "a\nb", "a=b"] },
    { preregistered: [], words: ["only"] },
    { preregistered: ["z", "a", "m"], words: ["m", "a", "a"] },
    { preregistered: ["dup", "dup"], words: ["dup"] },
    { words: ["1", "2", "3", "4", "5", "1", "3", "5"] },
    { preregistered: [""], words: ["", " "] },
  ]
  w24Freqs.forEach((s, i) => {
    const f = Metric.frequency("f_w24_" + i, s.preregistered ? { preregisteredWords: s.preregistered } : undefined)
    const st = runMetric(Effect.gen(function*() {
      for (const w of s.words) yield* Metric.update(f, w)
      return yield* Metric.value(f)
    }))
    add("frequency/w24-" + i, "metric.frequency", s, { occurrences: [...st.occurrences.entries()] })
  })

  const w24Timers = [
    { millis: [0] },
    { millis: [0, 0, 0] },
    { millis: [0.001, 0.5, 1.5, 10.25] },
    { millis: [1, 5, 10, 50], boundaries: [1, 5, 10] },
    { millis: [2.5, 7.5], boundaries: [] },
  ]
  w24Timers.forEach((s, i) => {
    const t = Metric.timer("t_w24_" + i, s.boundaries ? { boundaries: s.boundaries } : undefined)
    const snap = runMetric(Effect.gen(function*() {
      yield* Metric.value(t)
      for (const ms of s.millis) yield* Metric.update(t, Duration.millis(ms))
      return yield* Metric.snapshot
    }))
    const m = snap[0]
    add("timer/w24-" + i, "metric.timer", s, {
      attributes: m.attributes ?? null,
      buckets: m.state.buckets.map(([b, c]) => [b, c]), count: m.state.count, min: m.state.min, max: m.state.max, sum: m.state.sum
    })
  })

  // 7. Registry snapshot & dump (+14 = 7 scenarios x 2)
  const w24Scenarios = [
    [],
    [{ type: "counter", name: "http_req", description: "HTTP requests", attributes: { method: "GET", status: "200" }, ops: [1, 4] },
     { type: "counter", name: "http_req", description: "HTTP requests", attributes: { status: "200", method: "GET" }, ops: [2] },
     { type: "counter", name: "http_req", description: "HTTP requests", attributes: { method: "POST", status: "201" }, ops: [3] }],
    [{ type: "gauge", name: "mem_bytes", description: "Memory", attributes: { host: "n1" }, ops: [1024, 2048] },
     { type: "gauge", name: "mem_bytes", description: "Memory", attributes: { host: "n2" }, ops: [512] }],
    [{ type: "histogram", name: "neg_hist", boundaries: [-10, 0, 10], ops: [-20, -5, 0, 5, 20] }],
    [{ type: "summary", name: "exp_sum", quantiles: [0.5, 0.99], ops: [[10, 100], [20, 500], [30, 999]] }],
    [{ type: "frequency", name: "codes", attributes: { svc: "api" }, ops: ["ok", "err", "ok", "timeout"] }],
    [{ type: "counter", name: "c1", description: "line1\nline2", attributes: { k: "v=1" }, ops: [7] },
     { type: "gauge", name: "g1", ops: [-3.5] },
     { type: "histogram", name: "h1", boundaries: [1, 10], ops: [1, 10] },
     { type: "summary", name: "s1", quantiles: [0, 0.5, 1], ops: [[5, 1000], [15, 1000]] },
     { type: "frequency", name: "f1", ops: ["a", "b", "a"] }],
  ]
  w24Scenarios.forEach((sc, i) => {
    const run = (read) => runMetric(Effect.gen(function*() {
      for (const m of sc) {
        const metric = makeMetric(m)
        if (m.ops.length === 0) yield* Metric.value(metric)
        for (const x of m.ops) yield* Metric.update(metric, x)
      }
      return yield* read
    }), 1000)
    const snap = run(Metric.snapshot)
    add("registry/w24-" + i + "/snapshot", "registry.snapshot", { metrics: sc },
      snap.map((m) => ({ id: m.id, type: m.type, description: m.description ?? null, attributes: m.attributes ?? null, state: projState(m.type, m.state) })))
    add("registry/w24-" + i + "/dump", "registry.dump", { metrics: sc }, run(Metric.dump))
  })

  // 8. Tracer scenarios (+20 cases: trace 14 -> 34)
  const w24Traces = [
    // Deep 4-level chain
    [{ op: "start", id: "a", name: "l1" }, { op: "advance", ms: 1 },
     { op: "start", id: "b", name: "l2", parent: "a" }, { op: "advance", ms: 2 },
     { op: "start", id: "c", name: "l3", parent: "b" }, { op: "advance", ms: 3 },
     { op: "start", id: "d", name: "l4", parent: "c" }, { op: "advance", ms: 4 },
     { op: "end", id: "d", exit: "success" }, { op: "end", id: "c", exit: "success" },
     { op: "end", id: "b", exit: "success" }, { op: "end", id: "a", exit: "success" }],
    // Multiple siblings under same parent
    [{ op: "start", id: "p", name: "parent" },
     { op: "start", id: "c1", name: "child1", parent: "p", kind: "client" },
     { op: "start", id: "c2", name: "child2", parent: "p", kind: "producer" },
     { op: "start", id: "c3", name: "child3", parent: "p", kind: "consumer" },
     { op: "advance", ms: 10 },
     { op: "end", id: "c1", exit: "success" }, { op: "end", id: "c2", exit: "fail" },
     { op: "end", id: "c3", exit: "interrupt" }, { op: "end", id: "p", exit: "die" }],
    // External parent with root: true breaks inheritance
    [{ op: "start", id: "a", name: "ext-normal", external: "sampled" },
     { op: "start", id: "b", name: "ext-root", external: "sampled", root: true }],
    // External unsampled with explicit sampled: true override
    [{ op: "start", id: "a", name: "ext-override", external: "unsampled", sampled: true },
     { op: "start", id: "b", name: "child", parent: "a" }],
    // External sampled with explicit sampled: false override
    [{ op: "start", id: "a", name: "ext-drop", external: "sampled", sampled: false },
     { op: "start", id: "b", name: "child", parent: "a" }],
    // Zero-duration span
    [{ op: "start", id: "a", name: "instant" }, { op: "end", id: "a", exit: "success" }],
    // Parent ended before child
    [{ op: "start", id: "a", name: "parent" }, { op: "start", id: "b", name: "child", parent: "a" },
     { op: "advance", ms: 5 }, { op: "end", id: "a", exit: "success" },
     { op: "advance", ms: 10 }, { op: "end", id: "b", exit: "fail" }],
    // Multiple events at same timestamp + empty/rich attrs
    [{ op: "start", id: "a", name: "ev-burst" },
     { op: "event", id: "a", name: "e1", attrs: [] },
     { op: "event", id: "a", name: "e2", attrs: [["k1", "v1"], ["k2", ""]] },
     { op: "advance", ms: 5 },
     { op: "event", id: "a", name: "e3", attrs: [["unicode", "🚀"]] },
     { op: "end", id: "a", exit: "success" }],
    // Multiple links to multiple spans
    [{ op: "start", id: "t1", name: "target1" }, { op: "start", id: "t2", name: "target2" },
     { op: "start", id: "s", name: "multi-link", links: [["t1", [["role", "a"]]], ["t2", [["role", "b"]]]] },
     { op: "link", id: "s", to: "t1", attrs: [["extra", "1"]] },
     { op: "end", id: "s", exit: "success" }],
    // Double end preserves first exit and first endTime
    [{ op: "start", id: "a", name: "double-end" }, { op: "advance", ms: 5 },
     { op: "end", id: "a", exit: "fail" }, { op: "advance", ms: 50 },
     { op: "end", id: "a", exit: "die" }],
    // Attribute overwrite chain + empty value + special chars
    [{ op: "start", id: "a", name: "attr-chain", attrs: [["k", "v0"], ["empty", ""]] },
     { op: "attr", id: "a", k: "k", v: "v1" },
     { op: "attr", id: "a", k: "k", v: "v2" },
     { op: "attr", id: "a", k: "special", v: "a=b\"c\nd" },
     { op: "end", id: "a", exit: "success" }],
    // Unended spans with attrs and events
    [{ op: "advance", ms: 42 }, { op: "start", id: "a", name: "open", kind: "server", attrs: [["req", "1"]] },
     { op: "advance", ms: 8 }, { op: "event", id: "a", name: "checkpoint" }],
    // Unsampled span with attrs, events, links, and end
    [{ op: "start", id: "t", name: "target" },
     { op: "start", id: "u", name: "unsampled", sampled: false, attrs: [["a", "1"]], links: [["t", [["l", "1"]]]] },
     { op: "attr", id: "u", k: "b", v: "2" },
     { op: "event", id: "u", name: "ev", attrs: [["e", "1"]] },
     { op: "link", id: "u", to: "t", attrs: [["l2", "2"]] },
     { op: "advance", ms: 3 }, { op: "end", id: "u", exit: "fail" }],
    // All 5 span kinds in one trace
    [{ op: "start", id: "k1", name: "n1", kind: "internal" },
     { op: "start", id: "k2", name: "n2", kind: "server", parent: "k1" },
     { op: "start", id: "k3", name: "n3", kind: "client", parent: "k2" },
     { op: "start", id: "k4", name: "n4", kind: "producer", parent: "k3" },
     { op: "start", id: "k5", name: "n5", kind: "consumer", parent: "k4" },
     { op: "end", id: "k5", exit: "success" }],
    // Root span inside deep hierarchy starts fresh trace
    [{ op: "start", id: "a", name: "a" },
     { op: "start", id: "b", name: "b", parent: "a" },
     { op: "start", id: "r", name: "r", parent: "b", root: true },
     { op: "start", id: "c", name: "c", parent: "r" }],
    // Large timestamps
    [{ op: "advance", ms: 1700000000000 },
     { op: "start", id: "a", name: "epoch" },
     { op: "advance", ms: 12345 },
     { op: "event", id: "a", name: "tick" },
     { op: "advance", ms: 54321 },
     { op: "end", id: "a", exit: "success" }],
    // Child inherits sampled=true from parent when unspecified
    [{ op: "start", id: "a", name: "p", sampled: true },
     { op: "start", id: "b", name: "c", parent: "a" },
     { op: "start", id: "c", name: "d", parent: "b", sampled: false }],
    // Link added before and after end (after end ignored)
    [{ op: "start", id: "t", name: "target" },
     { op: "start", id: "a", name: "src" },
     { op: "link", id: "a", to: "t", attrs: [["before", "yes"]] },
     { op: "end", id: "a", exit: "interrupt" },
     { op: "link", id: "a", to: "t", attrs: [["after", "no"]] }],
    // Child ended with die, parent ended with interrupt
    [{ op: "start", id: "a", name: "p" },
     { op: "start", id: "b", name: "c", parent: "a" },
     { op: "advance", ms: 2 }, { op: "end", id: "b", exit: "die" },
     { op: "advance", ms: 3 }, { op: "end", id: "a", exit: "interrupt" }],
    // Multiple independent root spans
    [{ op: "start", id: "r1", name: "root1" },
     { op: "start", id: "r2", name: "root2" },
     { op: "end", id: "r1", exit: "success" },
     { op: "end", id: "r2", exit: "fail" }],
  ]
  w24Traces.forEach((steps, i) => add("trace/w24-" + i, "trace", { steps }, runTrace(steps)))

  return out
}