// DevTools: the devtools wire protocol (effect/devtools DevToolsSchema) through
// Effect's own JSON codec, Schema.toCodecJson(Request / Response).
//   request.roundtrip / response.roundtrip: "in" is a message as Effect encodes
//     it (or a non-canonical form Effect's decoder accepts); "out" is Effect's
//     re-encoding as the exact JSON text (JSON.stringify), so ours must decode
//     it and re-encode it byte for byte. Inputs Effect rejects give
//     {raised: true}.
// The span and metric payloads come from Effect values (Exit, Cause, Option,
// bigint, Map) and from a real traced program and Metric.snapshotUnsafe.

export const suite = {
  name: "devtools",
  pkg: "DevTools",
  async cases({ load }) {
    const { Schema } = await load("index")
    const S = await load("devtools/DevToolsSchema")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Option = await load("Option")
    const Effect = await load("Effect")
    const Metric = await load("Metric")
    const Req = Schema.toCodecJson(S.Request)
    const Res = Schema.toCodecJson(S.Response)
    const out = []
    const encode = (codec, v) => Schema.encodeSync(codec)(v)
    const roundtrip = (codec, json) => {
      try {
        return JSON.stringify(Schema.encodeSync(codec)(Schema.decodeUnknownSync(codec)(json)))
      } catch {
        return { raised: true }
      }
    }
    const addReq = (id, value) => {
      const json = encode(Req, value)
      out.push({ id: "request.roundtrip/" + id, op: "request.roundtrip", in: json, out: roundtrip(Req, json) })
    }
    // Effect's decoder turns an Error-shaped defect without a stack into a
    // fresh Error whose stack is the decoder's own call site; that artifact is
    // not wire data, so such a case compares against Effect's encoding instead.
    const addReqEncoded = (id, value) => {
      const json = encode(Req, value)
      out.push({ id: "request.roundtrip/" + id, op: "request.roundtrip", in: json, out: JSON.stringify(json) })
    }
    const addRaw = (id, json) => out.push({ id: "request.roundtrip/" + id, op: "request.roundtrip", in: json, out: roundtrip(Req, json) })
    const addRes = (id, json) => out.push({ id: "response.roundtrip/" + id, op: "response.roundtrip", in: json, out: roundtrip(Res, json) })

    // An Error with a fixed stack so the fixture is deterministic.
    const err = (name, message, stack) => {
      const e = new Error(message)
      e.name = name
      if (stack === undefined) delete e.stack
      else e.stack = stack
      return e
    }
    const span = (over = {}) => ({
      _tag: "Span", spanId: "a1b2c3d4e5f60718", traceId: "0123456789abcdef0123456789abcdef", name: "root", sampled: true,
      attributes: new Map(), status: { _tag: "Started", startTime: 1700000000000000000n }, parent: Option.none(), ...over
    })
    const ended = (exit, over = {}) => span({ status: { _tag: "Ended", startTime: 1700000000000000000n, endTime: 1700000000123456789n, exit }, ...over })

    // ---- Ping / Pong / MetricsRequest
    addReq("ping", { _tag: "Ping" })
    addRes("pong", { _tag: "Pong" })
    addRes("metrics-request", { _tag: "MetricsRequest" })
    addRes("unknown-tag", { _tag: "Nope" })
    addRes("not-object", "Pong")
    addRes("extra-keys", { _tag: "Pong", extra: 1 })

    // ---- spans: status and exits
    addReq("span/started", span())
    addReq("span/started-zero-time", span({ status: { _tag: "Started", startTime: 0n } }))
    addReq("span/unsampled", span({ sampled: false, name: "" }))
    addReq("span/ended-success", ended(Exit.succeed(42)))
    addReq("span/ended-void", ended(Exit.void))
    addReq("span/fail-string", ended(Exit.fail("boom")))
    addReq("span/fail-number", ended(Exit.fail(404)))
    addReq("span/fail-object", ended(Exit.fail({ code: "E1", detail: [1, 2] })))
    addReq("span/fail-error", ended(Exit.fail(err("ValidationError", "bad input", "ValidationError: bad input\n    at f (x.ts:1:1)"))))
    addReq("span/die-error", ended(Exit.die(err("Error", "dead", "Error: dead\n    at g (y.ts:2:3)"))))
    addReqEncoded("span/die-error-no-stack", ended(Exit.die(err("TypeError", "x is undefined", undefined))))
    addReq("span/die-string", ended(Exit.die("str")))
    addReq("span/die-null", ended(Exit.die(null)))
    addReq("span/interrupt-id", ended(Exit.interrupt(7)))
    addReq("span/interrupt-none", ended(Exit.interrupt()))
    addReq("span/cause-combined", ended(Exit.failCause(Cause.combine(Cause.combine(Cause.fail("a"), Cause.die(2)), Cause.interrupt(3)))))

    // ---- spans: attributes
    addReq("span/attributes", span({
      attributes: new Map([
        ["http.method", "GET"], ["http.status", 200], ["ratio", 0.25], ["big", 1e21], ["tiny", 5e-324], ["neg", -1.5],
        ["flag", true], ["none", null], ["list", [1, "two", false, null]], ["nested", { a: { b: [{ c: "d" }] } }],
        ["unicode", "héllo wörld ✓ 日本 😀"], ["escapes", "quote\" backslash\\ slash/ tab\t nl\n cr\r bell\u0007 nul\u0000 del\u007f"],
        ["", "empty key"]
      ])
    }))
    addReq("span/attributes-duplicate-order", span({ attributes: new Map([["z", 1], ["a", 2], ["m", 3]]) }))

    // ---- spans: parents
    const ext = { _tag: "ExternalSpan", spanId: "ffffffffffffffff", traceId: "0123456789abcdef0123456789abcdef", sampled: false }
    addReq("span/parent-external", span({ parent: Option.some(ext) }))
    const grand = span({ spanId: "0000000000000001", name: "grand", parent: Option.some(ext) })
    const parent = span({ spanId: "0000000000000002", name: "parent", parent: Option.some(grand), attributes: new Map([["k", "v"]]) })
    addReq("span/parent-chain", ended(Exit.fail("child failed"), { spanId: "0000000000000003", name: "child", parent: Option.some(parent) }))

    // ---- span events
    addReq("event/no-attributes", { _tag: "SpanEvent", traceId: "t", spanId: "s", name: "tick", startTime: 1700000000000000001n, attributes: undefined })
    addReq("event/attributes", { _tag: "SpanEvent", traceId: "t", spanId: "s", name: "log", startTime: 5n, attributes: { level: "INFO", n: 2, ok: true, obj: { x: [1] } } })
    addReq("event/empty-attributes", { _tag: "SpanEvent", traceId: "t", spanId: "s", name: "", startTime: 0n, attributes: {} })

    // ---- metrics (hand-built: every kind and number encoding)
    addReq("metrics/empty", { _tag: "MetricsSnapshot", metrics: [] })
    addReq("metrics/kinds", {
      _tag: "MetricsSnapshot", metrics: [
        { id: "c", type: "Counter", description: undefined, attributes: undefined, state: { count: 3, incremental: false } },
        { id: "c-big", type: "Counter", description: "requests", attributes: { route: "/a", method: "GET" }, state: { count: 12345678901234567890n, incremental: true } },
        { id: "c-neg", type: "Counter", description: undefined, attributes: undefined, state: { count: -2.5, incremental: false } },
        { id: "f", type: "Frequency", description: undefined, attributes: undefined, state: { occurrences: new Map([["a", 2], ["b", 0]]) } },
        { id: "g", type: "Gauge", description: undefined, attributes: undefined, state: { value: 1.5 } },
        { id: "g-big", type: "Gauge", description: undefined, attributes: undefined, state: { value: -7n } },
        { id: "g-nan", type: "Gauge", description: undefined, attributes: undefined, state: { value: NaN } },
        { id: "h", type: "Histogram", description: undefined, attributes: undefined, state: { buckets: [[1, 0], [2.5, 3], [Infinity, 4]], count: 4, min: 0.5, max: Infinity, sum: -Infinity } },
        { id: "s", type: "Summary", description: undefined, attributes: undefined, state: { quantiles: [[0, 1], [0.5, undefined], [1, 3]], count: 2, min: Number.MAX_VALUE, max: -Number.MAX_VALUE, sum: 0 } }
      ]
    })

    // ---- a real traced program (DevToolsClient.makeTracer over a capturing client)
    {
      const DevToolsClient = await load("devtools/DevToolsClient")
      const Tracer = await load("Tracer")
      const Layer = await load("Layer")
      const TestClock = await load("testing/TestClock")
      const sent = []
      const capture = Layer.succeed(DevToolsClient.DevToolsClient)({ sendUnsafe: (r) => sent.push(r) })
      const program = Effect.gen(function*() {
        yield* Effect.annotateCurrentSpan("user", "u1")
        yield* Effect.withSpan("child", { attributes: { n: 1 } })(Effect.gen(function*() {
          yield* Effect.log("hello")
          yield* Effect.fail("nope")
        })).pipe(Effect.ignore)
      }).pipe(Effect.withSpan("root"))
      const tracerLayer = Layer.effect(Tracer.Tracer)(DevToolsClient.makeTracer).pipe(Layer.provide(capture))
      await Effect.runPromise(program.pipe(Effect.provide(tracerLayer), Effect.provide(TestClock.layer())))
      // span and trace ids are random: replace them with stable ones
      const ids = new Map()
      const stable = (id, width) => {
        if (!ids.has(id)) ids.set(id, String(ids.size + 1).padStart(width, "0"))
        return ids.get(id)
      }
      const normalize = (j) => {
        if (Array.isArray(j)) return j.map(normalize)
        if (j && typeof j === "object") {
          const o = {}
          for (const [k, v] of Object.entries(j)) {
            // fiber ids come from a process-global counter, so they depend on which
            // suites ran first: pin them
            o[k] = k === "spanId" ? stable(v, 16) : k === "traceId" ? stable(v, 32) : k === "effect.fiberId" ? 2 : normalize(v)
          }
          return o
        }
        return j
      }
      sent.forEach((r, i) => addRaw("traced/" + i + "-" + r._tag + "-" + (r.name ?? ""), normalize(encode(Req, r))))
    }

    // ---- real Metric.snapshotUnsafe output
    {
      const program = Effect.gen(function*() {
        yield* Metric.update(Metric.counter("req", { description: "requests", attributes: { route: "/a" } }), 2)
        yield* Metric.update(Metric.counter("inc", { incremental: true, bigint: true }), 5n)
        yield* Metric.update(Metric.gauge("g"), 3.5)
        const h = Metric.histogram("h", { boundaries: [1, 2, 5] })
        for (const v of [0.5, 1.5, 3, 10]) yield* Metric.update(h, v)
        yield* Metric.value(Metric.histogram("hEmpty", { boundaries: [1] }))
        const s = Metric.summary("s", { maxAge: "1 minute", maxSize: 10, quantiles: [0.5, 0.99] })
        for (const v of [1, 2, 3]) yield* Metric.update(s, v)
        yield* Metric.value(Metric.summary("sEmpty", { maxAge: "1 minute", maxSize: 10, quantiles: [0.5] }))
        const f = Metric.frequency("f")
        for (const v of ["a", "b", "a"]) yield* Metric.update(f, v)
        return Metric.snapshotUnsafe(yield* Effect.context())
      })
      addReq("metrics/snapshot-unsafe", { _tag: "MetricsSnapshot", metrics: Effect.runSync(program) })
    }

    // ---- non-canonical inputs Effect's decoder accepts
    addRaw("lenient/extra-keys", { _tag: "Ping", junk: [1, 2] })
    addRaw("lenient/negative-bigint", { _tag: "SpanEvent", traceId: "t", spanId: "s", name: "e", startTime: "-5", attributes: null })
    addRaw("lenient/success-value", { ...encode(Req, ended(Exit.void)), status: { _tag: "Ended", startTime: "1", endTime: "2", exit: { _tag: "Success", value: null } } })
    addRaw("lenient/number-as-string", { _tag: "MetricsSnapshot", metrics: [{ id: "g", type: "Gauge", description: null, attributes: null, state: { value: "Infinity" } }] })
    addRaw("lenient/counter-bigint-string", { _tag: "MetricsSnapshot", metrics: [{ id: "c", type: "Counter", description: null, attributes: null, state: { count: "-42", incremental: false } }] })

    // ---- inputs Effect's decoder rejects
    const base = encode(Req, span())
    const ev = { _tag: "SpanEvent", traceId: "t", spanId: "s", name: "e", startTime: "5", attributes: null }
    const metric = (m) => ({ _tag: "MetricsSnapshot", metrics: [m] })
    const hist = (state) => metric({ id: "h", type: "Histogram", description: null, attributes: null, state: { buckets: [], count: 0, min: 0, max: 0, sum: 0, ...state } })
    const invalid = {
      "not-object": "Ping",
      "null": null,
      "array": [],
      "unknown-tag": { _tag: "Pong" },
      "missing-tag": { spanId: "x" },
      "event/missing-attributes": { _tag: "SpanEvent", traceId: "t", spanId: "s", name: "e", startTime: "5" },
      "event/numeric-start": { ...ev, startTime: 5 },
      "event/fraction-start": { ...ev, startTime: "1.5" },
      "event/empty-start": { ...ev, startTime: "" },
      "event/attributes-array": { ...ev, attributes: [] },
      "span/missing-parent": (({ parent, ...rest }) => rest)(base),
      "span/parent-some-no-value": { ...base, parent: { _tag: "Some" } },
      "span/parent-bad-tag": { ...base, parent: { _tag: "Some", value: { _tag: "Ping" } } },
      "span/attributes-object": { ...base, attributes: { a: 1 } },
      "span/attributes-bad-pair": { ...base, attributes: [["a"]] },
      "span/attributes-number-key": { ...base, attributes: [[1, "a"]] },
      "span/sampled-string": { ...base, sampled: "true" },
      "span/status-unknown": { ...base, status: { _tag: "Running", startTime: "1" } },
      "span/exit-unknown": { ...base, status: { _tag: "Ended", startTime: "1", endTime: "2", exit: { _tag: "Maybe" } } },
      "span/cause-not-array": { ...base, status: { _tag: "Ended", startTime: "1", endTime: "2", exit: { _tag: "Failure", cause: {} } } },
      "span/cause-bad-reason": { ...base, status: { _tag: "Ended", startTime: "1", endTime: "2", exit: { _tag: "Failure", cause: [{ _tag: "Oops" }] } } },
      "span/interrupt-string-id": { ...base, status: { _tag: "Ended", startTime: "1", endTime: "2", exit: { _tag: "Failure", cause: [{ _tag: "Interrupt", fiberId: "7" }] } } },
      "metrics/not-array": { _tag: "MetricsSnapshot", metrics: {} },
      "metrics/unknown-type": metric({ id: "x", type: "Timer", description: null, attributes: null, state: {} }),
      "metrics/missing-description": metric({ id: "g", type: "Gauge", attributes: null, state: { value: 1 } }),
      "metrics/description-number": metric({ id: "g", type: "Gauge", description: 1, attributes: null, state: { value: 1 } }),
      "metrics/attribute-number": metric({ id: "g", type: "Gauge", description: null, attributes: { a: 1 }, state: { value: 1 } }),
      "metrics/counter-bool": metric({ id: "c", type: "Counter", description: null, attributes: null, state: { count: true, incremental: false } }),
      "metrics/counter-no-incremental": metric({ id: "c", type: "Counter", description: null, attributes: null, state: { count: 1 } }),
      "metrics/frequency-negative": metric({ id: "f", type: "Frequency", description: null, attributes: null, state: { occurrences: [["a", -1]] } }),
      "metrics/frequency-fraction": metric({ id: "f", type: "Frequency", description: null, attributes: null, state: { occurrences: [["a", 1.5]] } }),
      "metrics/histogram-fraction-count": hist({ count: 1.5 }),
      "metrics/histogram-fraction-bucket": hist({ buckets: [[1, 0.5]] }),
      "metrics/histogram-bucket-triple": hist({ buckets: [[1, 1, 1]] }),
      "metrics/summary-quantile-above-one": metric({ id: "s", type: "Summary", description: null, attributes: null, state: { quantiles: [[1.5, 1]], count: 0, min: 0, max: 0, sum: 0 } }),
      "metrics/summary-quantile-negative": metric({ id: "s", type: "Summary", description: null, attributes: null, state: { quantiles: [[-0.1, 1]], count: 0, min: 0, max: 0, sum: 0 } }),
      "metrics/gauge-bad-string": metric({ id: "g", type: "Gauge", description: null, attributes: null, state: { value: "abc" } })
    }
    for (const [id, json] of Object.entries(invalid)) addRaw("invalid/" + id, json)

    // Wave 19: additional DevTools protocol frames (Span, SpanEvent, MetricsSnapshot, Response)
    addRes("null", null)
    addRes("number", 42)
    addRes("array", [])
    addRes("empty-object", {})
    addRes("metrics-request-extra", { _tag: "MetricsRequest", extra: true })
    addRes("pong-missing-tag", { tag: "Pong" })

    addReq("span/ended-boolean-true", ended(Exit.succeed(true)))
    addReq("span/ended-boolean-false", ended(Exit.succeed(false)))
    addReq("span/ended-string", ended(Exit.succeed("hello devtools")))
    addReq("span/ended-array", ended(Exit.succeed([1, "two", true, null])))
    addReq("span/ended-nested-object", ended(Exit.succeed({ a: { b: [1, 2] }, c: "ok" })))
    addReq("span/fail-boolean", ended(Exit.fail(false)))
    addReq("span/fail-null", ended(Exit.fail(null)))
    addReq("span/die-number", ended(Exit.die(999)))
    addReq("span/die-object", ended(Exit.die({ reason: "oom", code: 137 })))
    addReq("span/interrupt-zero", ended(Exit.interrupt(0)))
    addReq("span/unicode-name", span({ name: "span/日本語/🚀" }))
    addReq("span/large-timestamps", span({ status: { _tag: "Started", startTime: 9007199254740991000n } }))
    addReq("span/with-external-parent", span({
      parent: Option.some({
        _tag: "ExternalSpan",
        spanId: "1111222233334444",
        traceId: "aaaabbbbccccddddeeeeffff00001111",
        sampled: true,
        context: { mapUnsafe: new Map() }
      })
    }))
    addReq("span/with-nested-span-parent", span({
      name: "child",
      parent: Option.some(span({ name: "parent", spanId: "9999888877776666" }))
    }))

    addReq("event/basic", {
      _tag: "SpanEvent",
      traceId: "0123456789abcdef0123456789abcdef",
      spanId: "a1b2c3d4e5f60718",
      name: "cache.hit",
      startTime: 1700000000000000100n,
      attributes: { key: "user:1", hit: true }
    })
    addReq("event/empty-attrs", {
      _tag: "SpanEvent",
      traceId: "0123456789abcdef0123456789abcdef",
      spanId: "a1b2c3d4e5f60718",
      name: "tick",
      startTime: 0n,
      attributes: {}
    })
    addReq("event/unicode", {
      _tag: "SpanEvent",
      traceId: "0123456789abcdef0123456789abcdef",
      spanId: "a1b2c3d4e5f60718",
      name: "事件:café",
      startTime: 123456789n,
      attributes: { msg: "你好", count: 3 }
    })

    addReq("metrics/empty-snapshot", { _tag: "MetricsSnapshot", metrics: [] })
    addReq("metrics/counter-incremental-true", {
      _tag: "MetricsSnapshot",
      metrics: [{ id: "req_inc", type: "Counter", description: "inc", attributes: { env: "prod" }, state: { count: 100, incremental: true } }]
    })
    addReq("metrics/counter-bigint", {
      _tag: "MetricsSnapshot",
      metrics: [{ id: "big_c", type: "Counter", description: undefined, attributes: undefined, state: { count: 9007199254740993n, incremental: false } }]
    })
    addReq("metrics/gauge-negative-float", {
      _tag: "MetricsSnapshot",
      metrics: [{ id: "temp", type: "Gauge", description: "Celsius", attributes: { loc: "hk" }, state: { value: -4.25 } }]
    })
    addReq("metrics/gauge-bigint", {
      _tag: "MetricsSnapshot",
      metrics: [{ id: "mem", type: "Gauge", description: undefined, attributes: undefined, state: { value: 1099511627776n } }]
    })
    addReq("metrics/frequency-multi", {
      _tag: "MetricsSnapshot",
      metrics: [{ id: "codes", type: "Frequency", description: "HTTP", attributes: { svc: "api" }, state: { occurrences: new Map([["200", 50], ["404", 3], ["500", 1]]) } }]
    })
    addReq("metrics/histogram-multi-bucket", {
      _tag: "MetricsSnapshot",
      metrics: [{ id: "lat", type: "Histogram", description: "ms", attributes: undefined, state: { buckets: [[10, 2], [50, 5], [100, 8]], count: 8, min: 1.5, max: 95.0, sum: 312.5 } }]
    })
    addReq("metrics/summary-multi-quantile", {
      _tag: "MetricsSnapshot",
      metrics: [{ id: "dur", type: "Summary", description: "s", attributes: { op: "query" }, state: { quantiles: [[0.5, 1.2], [0.9, 3.4], [0.99, undefined]], count: 20, min: 0.1, max: 4.5, sum: 28.0 } }]
    })
    addReq("metrics/all-five-types", {
      _tag: "MetricsSnapshot",
      metrics: [
        { id: "c1", type: "Counter", description: undefined, attributes: undefined, state: { count: 1, incremental: false } },
        { id: "g1", type: "Gauge", description: undefined, attributes: undefined, state: { value: 2.5 } },
        { id: "f1", type: "Frequency", description: undefined, attributes: undefined, state: { occurrences: new Map([["ok", 4]]) } },
        { id: "h1", type: "Histogram", description: undefined, attributes: undefined, state: { buckets: [[1, 1]], count: 1, min: 0.5, max: 0.5, sum: 0.5 } },
        { id: "s1", type: "Summary", description: undefined, attributes: undefined, state: { quantiles: [[0.5, 1]], count: 1, min: 1, max: 1, sum: 1 } }
      ]
    })

    addRaw("invalid/ping-not-object", "Ping")
    addRaw("invalid/span-missing-name", { _tag: "Span", spanId: "a", traceId: "b", sampled: true, attributes: {}, status: { _tag: "Started", startTime: "0" }, parent: { _tag: "None" } })
    addRaw("invalid/event-missing-spanId", { _tag: "SpanEvent", traceId: "b", name: "e", startTime: "0", attributes: {} })
    addRaw("invalid/unknown-request-tag", { _tag: "UnknownReq" })

    // -------------------------------------------------------------------------
    // Wave 22: Deep DevTools protocol boundaries (+62 cases)
    // -------------------------------------------------------------------------
    // 1. Response edge cases (+8)
    addRes("w22/boolean-true", true)
    addRes("w22/boolean-false", false)
    addRes("w22/empty-string", "")
    addRes("w22/empty-tag", { _tag: "" })
    addRes("w22/pong-wrong-case", { _tag: "pong" })
    addRes("w22/metrics-req-wrong-case", { _tag: "metricsRequest" })
    addRes("w22/request-tag-ping", { _tag: "Ping" })
    addRes("w22/pong-extra-nested", { _tag: "Pong", extra: { a: [1, 2] } })

    // 2. Span, Cause, Parent & SpanEvent deep cases (+18)
    addReq("w22/span/cause-empty", ended(Exit.failCause(Cause.empty)))
    addReq("w22/span/cause-multi-mixed", ended(Exit.failCause(
      Cause.combine(
        Cause.combine(Cause.fail("e1"), Cause.fail({ k: 2 })),
        Cause.combine(Cause.die("d1"), Cause.combine(Cause.interrupt(1), Cause.interrupt(2)))
      )
    )))
    addReq("w22/span/fail-empty-str", ended(Exit.fail("")))
    addReq("w22/span/fail-unicode", ended(Exit.fail("错误: 🚨\n第二行")))
    addReq("w22/span/fail-array", ended(Exit.fail([1, "two", { three: true }])))
    addReq("w22/span/fail-error-unicode-stack", ended(Exit.fail(err("自定义错误", "失败了", "自定义错误: 失败了\n    at 日本 (a.ts:1:1)"))))
    addReq("w22/span/die-boolean", ended(Exit.die(true)))
    addReq("w22/span/die-array", ended(Exit.die(["a", null, 3])))
    addReq("w22/span/time-negative", span({ status: { _tag: "Started", startTime: -9223372036854775808n } }))
    addReq("w22/span/time-i64-max", span({ status: { _tag: "Ended", startTime: 9223372036854775806n, endTime: 9223372036854775807n, exit: Exit.void } }))
    addReq("w22/span/time-end-before-start", span({ status: { _tag: "Ended", startTime: 200n, endTime: 100n, exit: Exit.succeed(0) } }))
    addReq("w22/span/empty-ids", span({ spanId: "", traceId: "", name: "" }))
    addReq("w22/span/parent-4-levels", ended(Exit.succeed("done"), {
      spanId: "0000000000000004",
      name: "leaf",
      parent: Option.some(ended(Exit.void, {
        spanId: "0000000000000003",
        name: "mid",
        parent: Option.some(span({
          spanId: "0000000000000002",
          name: "top",
          parent: Option.some(ext)
        }))
      }))
    }))
    addReq("w22/span/attrs-ctrl-chars", span({
      attributes: new Map([
        ["ctrl", "\u0001\u0002\u0008\u000c\u001f"],
        ["quotes", "\"'\\/`"],
        ["empty_arr", []],
        ["empty_obj", {}]
      ])
    }))
    addReq("w22/event/i64-max-time", { _tag: "SpanEvent", traceId: "t1", spanId: "s1", name: "big", startTime: 9223372036854775807n, attributes: undefined })
    addReq("w22/event/neg-time", { _tag: "SpanEvent", traceId: "t1", spanId: "s1", name: "neg", startTime: -1n, attributes: { a: null, b: [1, { c: "d" }] } })
    addReq("w22/event/empty-ids", { _tag: "SpanEvent", traceId: "", spanId: "", name: "", startTime: 0n, attributes: {} })
    addReq("w22/event/ctrl-chars", { _tag: "SpanEvent", traceId: "t", spanId: "s", name: "a\nb\tc", startTime: 1n, attributes: { s: "x\"y\\z" } })

    // 3. MetricsSnapshot deep & special-number cases (+14)
    addReq("w22/metrics/counter-zero", { _tag: "MetricsSnapshot", metrics: [{ id: "c0", type: "Counter", description: "", attributes: {}, state: { count: 0, incremental: false } }] })
    addReq("w22/metrics/counter-zero-bigint", { _tag: "MetricsSnapshot", metrics: [{ id: "c0b", type: "Counter", description: undefined, attributes: undefined, state: { count: 0n, incremental: true } }] })
    addReq("w22/metrics/counter-neg-bigint", { _tag: "MetricsSnapshot", metrics: [{ id: "cnb", type: "Counter", description: undefined, attributes: undefined, state: { count: -999999999999999999999n, incremental: false } }] })
    addReq("w22/metrics/counter-inf-nan", { _tag: "MetricsSnapshot", metrics: [
      { id: "cinf", type: "Counter", description: undefined, attributes: undefined, state: { count: Infinity, incremental: false } },
      { id: "cninf", type: "Counter", description: undefined, attributes: undefined, state: { count: -Infinity, incremental: false } },
      { id: "cnan", type: "Counter", description: undefined, attributes: undefined, state: { count: NaN, incremental: false } }
    ] })
    addReq("w22/metrics/gauge-zero-empty-meta", { _tag: "MetricsSnapshot", metrics: [{ id: "g0", type: "Gauge", description: "", attributes: {}, state: { value: 0 } }] })
    addReq("w22/metrics/gauge-inf-ninf", { _tag: "MetricsSnapshot", metrics: [
      { id: "ginf", type: "Gauge", description: undefined, attributes: undefined, state: { value: Infinity } },
      { id: "gninf", type: "Gauge", description: undefined, attributes: undefined, state: { value: -Infinity } }
    ] })
    addReq("w22/metrics/gauge-huge-bigint", { _tag: "MetricsSnapshot", metrics: [{ id: "gbig", type: "Gauge", description: undefined, attributes: undefined, state: { value: 999999999999999999999n } }] })
    addReq("w22/metrics/frequency-empty", { _tag: "MetricsSnapshot", metrics: [{ id: "fe", type: "Frequency", description: undefined, attributes: undefined, state: { occurrences: new Map() } }] })
    addReq("w22/metrics/frequency-unicode", { _tag: "MetricsSnapshot", metrics: [{ id: "fu", type: "Frequency", description: "计数", attributes: { "键": "值" }, state: { occurrences: new Map([["成功", 1000000], ["失败", 0], ["🚀", 7]]) } }] })
    addReq("w22/metrics/histogram-empty", { _tag: "MetricsSnapshot", metrics: [{ id: "he", type: "Histogram", description: undefined, attributes: undefined, state: { buckets: [], count: 0, min: 0, max: 0, sum: 0 } }] })
    addReq("w22/metrics/histogram-neg-bounds", { _tag: "MetricsSnapshot", metrics: [{ id: "hnb", type: "Histogram", description: undefined, attributes: undefined, state: { buckets: [[-10, 1], [0, 3], [Infinity, 5]], count: 5, min: -12.5, max: 42.0, sum: 19.5 } }] })
    addReq("w22/metrics/histogram-nan-fields", { _tag: "MetricsSnapshot", metrics: [{ id: "hnan", type: "Histogram", description: undefined, attributes: undefined, state: { buckets: [[1, 0]], count: 0, min: NaN, max: NaN, sum: NaN } }] })
    addReq("w22/metrics/summary-empty-quantiles", { _tag: "MetricsSnapshot", metrics: [{ id: "se", type: "Summary", description: undefined, attributes: undefined, state: { quantiles: [], count: 0, min: 0, max: 0, sum: 0 } }] })
    addReq("w22/metrics/summary-special-floats", { _tag: "MetricsSnapshot", metrics: [{ id: "ssf", type: "Summary", description: undefined, attributes: undefined, state: { quantiles: [[0, -Infinity], [0.5, NaN], [1, Infinity]], count: 3, min: -Infinity, max: Infinity, sum: NaN } }] })

    // 4. Lenient / non-canonical wire inputs (+6)
    addRaw("w22/lenient/gauge-neg-inf-str", { _tag: "MetricsSnapshot", metrics: [{ id: "g", type: "Gauge", description: null, attributes: null, state: { value: "-Infinity" } }] })
    addRaw("w22/lenient/gauge-nan-str", { _tag: "MetricsSnapshot", metrics: [{ id: "g", type: "Gauge", description: null, attributes: null, state: { value: "NaN" } }] })
    addRaw("w22/lenient/counter-zero-str", { _tag: "MetricsSnapshot", metrics: [{ id: "c", type: "Counter", description: null, attributes: null, state: { count: "0", incremental: false } }] })
    addRaw("w22/lenient/span-extra-keys", { ...base, extraField: "ignored" })
    addRaw("w22/lenient/event-extra-keys", { ...ev, extraField: 123 })
    addRaw("w22/lenient/external-parent-extra-keys", { ...base, parent: { _tag: "Some", value: { _tag: "ExternalSpan", spanId: "1", traceId: "2", sampled: true, extra: "ok" } } })

    // 5. Invalid / rejected wire inputs (+16)
    const w22Invalid = {
      "span-missing-spanId": (({ spanId, ...rest }) => rest)(base),
      "span-missing-traceId": (({ traceId, ...rest }) => rest)(base),
      "span-missing-sampled": (({ sampled, ...rest }) => rest)(base),
      "span-missing-status": (({ status, ...rest }) => rest)(base),
      "span-missing-attributes": (({ attributes, ...rest }) => rest)(base),
      "span-spanId-number": { ...base, spanId: 123 },
      "span-status-sci-start": { ...base, status: { _tag: "Started", startTime: "1e5" } },
      "span-ended-missing-endTime": { ...base, status: { _tag: "Ended", startTime: "1", exit: { _tag: "Success" } } },
      "span-ended-missing-exit": { ...base, status: { _tag: "Ended", startTime: "1", endTime: "2" } },
      "span-interrupt-bool-id": { ...base, status: { _tag: "Ended", startTime: "1", endTime: "2", exit: { _tag: "Failure", cause: [{ _tag: "Interrupt", fiberId: true }] } } },
      "event-missing-traceId": { _tag: "SpanEvent", spanId: "s", name: "e", startTime: "5", attributes: null },
      "event-missing-name": { _tag: "SpanEvent", traceId: "t", spanId: "s", startTime: "5", attributes: null },
      "event-attributes-number": { ...ev, attributes: 42 },
      "metrics-hist-neg-count": hist({ count: -1 }),
      "metrics-summary-neg-count": metric({ id: "s", type: "Summary", description: null, attributes: null, state: { quantiles: [], count: -1, min: 0, max: 0, sum: 0 } }),
      "metrics-freq-obj-occurrences": metric({ id: "f", type: "Frequency", description: null, attributes: null, state: { occurrences: {} } }),
    }
    for (const [id, json] of Object.entries(w22Invalid)) addRaw("w22/invalid/" + id, json)

    return out
  }
}
