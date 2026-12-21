// Rpc wire formats: RpcSerialization json, ndjson (incl. partial and byte
// chunks, buffer limits), jsonRpc / ndJsonRpc (control messages, batches,
// notifications, error mapping), SchemaBinary (envelopes byte for byte, decoding
// Effect's bytes, framing limits and the payload / chunk / exit holes of an
// in-memory RpcServer session), plus
// RpcMessage.isTerminalResponse. Every case is a "session" on one stateful
// parser: a list of steps (encode a message or a batch, decode a string or a
// byte chunk) whose outputs are recorded in order. Messages are written in
// the key order Effect's RpcClient / RpcServer build them, so encodings are
// compared byte for byte. Decoded messages are compared as JSON values;
// thrown errors are recorded as {raised: <error name>} (JSON.parse's
// SyntaxError as "JsonDecodeError"); with onDecodeError the reported error
// names are recorded too. Effect 4.2.0 has no msgpack serialization (it was
// replaced by SchemaBinary).

export const suite = {
  name: "rpc",
  pkg: "Rpc",
  async cases({ load }) {
    const RS = await load("rpc/RpcSerialization")
    const RM = await load("rpc/RpcMessage")
    const Effect = await load("Effect")
    const Schema = await load("Schema")
    const Exit = await load("Exit")
    const clean = (v) => (v === undefined ? null : JSON.parse(JSON.stringify(v)))
    const hex = (b) => Buffer.from(b).toString("hex")
    const errName = (e) => (e && e.name === "SyntaxError" ? "JsonDecodeError" : e && (e._tag ?? e.name)) || "Error"
    const service = (fmt, o = {}) => {
      switch (fmt) {
        case "json": return RS.json
        case "ndjson": return o.maxBufferSize === undefined ? RS.ndjson : RS.makeNdjson({ maxBufferSize: o.maxBufferSize })
        case "jsonRpc": return RS.jsonRpc({ controlMessages: o.controlMessages })
        case "ndJsonRpc": return RS.ndJsonRpc({ controlMessages: o.controlMessages, maxBufferSize: o.maxBufferSize })
        case "schemaBinary":
          return Effect.runSync(Effect.provide(Effect.service(RS.RpcSerialization), RS.layerSchemaBinary()))
        default: throw new Error("unknown format " + fmt)
      }
    }
    const run = (input) => {
      const svc = service(input.fmt, input.opts ?? {})
      const errors = []
      const parser = svc.makeUnsafe(input.opts?.onDecodeError ? { onDecodeError: (e) => errors.push(errName(e)) } : undefined)
      const steps = []
      for (const s of input.steps) {
        try {
          if ("enc" in s) {
            const r = parser.encode(s.enc)
            steps.push(r === undefined ? null : typeof r === "string" ? r : { hex: hex(r) })
          } else if ("encMany" in s) {
            const r = parser.encode(s.encMany)
            steps.push(r === undefined ? null : typeof r === "string" ? r : { hex: hex(r) })
          } else if ("dec" in s) {
            steps.push(clean(parser.decode(s.dec)))
          } else if ("decBytes" in s) {
            steps.push(clean(parser.decode(new Uint8Array(s.decBytes))))
          } else throw new Error("bad step")
        } catch (e) {
          steps.push({ raised: errName(e) })
        }
      }
      const out = { steps }
      if (input.opts?.onDecodeError) out.errors = errors
      return out
    }
    const out = []
    const add = (id, input, tags = []) => out.push({ id, op: "session", tags, in: input, out: run(input) })

    // ---- Message corpus (Effect key order) ---------------------------------
    // Payloads with numbers, unicode and escapes exercise JSON.stringify.
    const payloads = [
      null, 0, -1, 1.5, 1e21, 1.5e-7, 0.1, 123456789012, true, "", "héllo ☃ 😀", "a\"b\\c\n\t\u0001\u001f\u007f\u00a0",
      [], [1, [2, [3]]], {}, { a: 1, b: { c: [true, null] } }, { "": "", "k y": "v" }
    ]
    const req = (id, tag, payload, extra = {}) => ({
      _tag: "Request", id, tag, payload,
      ...(extra.trace ? { traceId: extra.trace[0], spanId: extra.trace[1], sampled: extra.trace[2] } : {}),
      headers: extra.headers ?? [],
      ...(extra.discard ? { discard: true } : {})
    })
    const ids = [0, 1, 42, 9007199254740991, "abc", "", "@effect/rpc/notification/0"]
    const clientMsgs = []
    payloads.forEach((p, i) => clientMsgs.push([`request/payload${i}`, req(i, "Add", p)]))
    ids.forEach((id, i) => clientMsgs.push([`request/id${i}`, req(id, "Get", { id: 1 })]))
    clientMsgs.push(["request/headers", req(3, "Echo", { s: "x" }, { headers: [["authorization", "Bearer t"], ["x-trace", "1"]] })])
    clientMsgs.push(["request/trace", req(4, "Echo", null, { trace: ["0af7651916cd43dd8448eb211c80319c", "b7ad6b7169203331", true] })])
    clientMsgs.push(["request/traceUnsampled", req(5, "Echo", null, { trace: ["1", "2", false], headers: [["a", "b"]] })])
    clientMsgs.push(["request/discard", req(6, "Fire", { n: 1 }, { discard: true })])
    clientMsgs.push(["request/all", req(7, "Fire", [1], { discard: true, headers: [["h", "v"]], trace: ["t", "s", true] })])
    ids.forEach((id, i) => {
      clientMsgs.push([`ack/id${i}`, { _tag: "Ack", requestId: id }])
      clientMsgs.push([`interrupt/id${i}`, { _tag: "Interrupt", requestId: id }])
    })
    clientMsgs.push(["eof", { _tag: "Eof" }])
    clientMsgs.push(["ping", { _tag: "Ping" }])

    // Exits encoded by Effect's own Schema.Exit JSON codec.
    const exitCodec = Schema.encodeUnknownSync(Schema.toCodecJson(Schema.Exit(Schema.Any, Schema.Any, Schema.Defect())))
    const err = (message) => new Error(message)
    const exits = [
      ["success/null", Exit.succeed(null)],
      ["success/number", Exit.succeed(3)],
      ["success/object", Exit.succeed({ a: [1, 2], b: "x" })],
      ["success/string", Exit.succeed("héllo 😀")],
      ["fail/string", Exit.fail("boom")],
      ["fail/codeMessage", Exit.fail({ _tag: "MyError", code: 42, message: "bad thing" })],
      ["fail/messageOnly", Exit.fail({ _tag: "NotFound", message: "missing" })],
      ["fail/codeOnly", Exit.fail({ code: -32000 })],
      ["fail/codeString", Exit.fail({ code: "17", message: "s" })],
      ["fail/noFields", Exit.fail({ _tag: "Plain", id: 9 })],
      ["fail/number", Exit.fail(7)],
      ["die/error", Exit.die(err("kaboom"))],
      ["die/string", Exit.die("plain defect")],
      ["die/object", Exit.die({ reason: "x" })],
      ["interrupt/none", Exit.interrupt()],
      ["interrupt/fiber", Exit.interrupt(12)]
    ].map(([n, e]) => [n, exitCodec(e)])
    exits.push(["fail+die", { _tag: "Failure", cause: [{ _tag: "Die", defect: "d" }, { _tag: "Fail", error: { code: 5, message: "m" } }] }])
    exits.push(["die+interrupt", { _tag: "Failure", cause: [{ _tag: "Die", defect: { name: "Error", message: "x" } }, { _tag: "Interrupt", fiberId: 3 }] }])
    const serverMsgs = []
    exits.forEach(([n, exit], i) => serverMsgs.push([`exit/${n}`, { _tag: "Exit", requestId: ids[i % ids.length], exit }]))
    serverMsgs.push(["chunk/one", { _tag: "Chunk", requestId: 1, values: [1] }])
    serverMsgs.push(["chunk/many", { _tag: "Chunk", requestId: "s", values: [{ a: 1 }, "two", null, [3]] }])
    serverMsgs.push(["defect/string", { _tag: "Defect", defect: "Unknown request tag: Nope" }])
    serverMsgs.push(["defect/error", { _tag: "Defect", defect: { name: "Error", message: "oops" } }])
    serverMsgs.push(["defect/ndjson", { _tag: "Defect", defect: { name: "NdjsonDecodeError", message: "Unexpected token" } }])
    serverMsgs.push(["defect/jsonRpc", { _tag: "Defect", defect: { name: "JsonRpcDecodeError", message: "Invalid" } }])
    serverMsgs.push(["pong", { _tag: "Pong" }])

    // ---- Single-message encodes and round trips ----------------------------
    for (const fmt of ["json", "ndjson", "jsonRpc", "ndJsonRpc"]) {
      for (const [name, m] of clientMsgs) {
        add(`${fmt}/client/${name}`, { fmt, steps: [{ enc: m, side: "client" }] })
      }
      for (const [name, m] of serverMsgs) {
        add(`${fmt}/server/${name}`, { fmt, steps: [{ enc: m, side: "server" }] })
      }
    }
    // Decoding what was encoded (the receiving side's view).
    for (const fmt of ["json", "ndjson"]) {
      for (const [name, m, side] of [...clientMsgs.map((x) => [...x, "client"]), ...serverMsgs.map((x) => [...x, "server"])]) {
        const text = service(fmt).makeUnsafe().encode(m)
        add(`${fmt}/decode/${side}/${name}`, { fmt, steps: [{ dec: text, side }] })
      }
    }
    for (const fmt of ["jsonRpc", "ndJsonRpc"]) {
      for (const [name, m] of clientMsgs) {
        const text = service(fmt).makeUnsafe().encode(m)
        add(`${fmt}/decode/client/${name}`, { fmt, steps: [{ dec: text, side: "client" }] })
      }
      for (const [name, m] of serverMsgs) {
        const text = service(fmt).makeUnsafe().encode(m)
        add(`${fmt}/decode/server/${name}`, { fmt, steps: [{ dec: text, side: "server" }] },
          [(name === "defect/ndjson" || name === "defect/jsonRpc") && "null-id-error"])
      }
    }

    // ---- Batches ------------------------------------------------------------
    const sm = Object.fromEntries(serverMsgs)
    const cm = Object.fromEntries(clientMsgs)
    const batches = [
      ["empty", []],
      ["one", [sm["pong"]]],
      ["two", [sm["exit/success/number"], sm["chunk/one"]]],
      ["three", [sm["chunk/many"], sm["exit/fail/string"], sm["defect/string"]]]
    ]
    for (const fmt of ["json", "ndjson", "jsonRpc", "ndJsonRpc"]) {
      for (const [n, ms] of batches) add(`${fmt}/batch/server/${n}`, { fmt, steps: [{ encMany: ms, side: "server" }] })
      for (const [n, ms] of [["empty", []], ["one", [cm["ping"]]], ["two", [cm["request/headers"], cm["ack/id1"]]], ["three", [cm["request/trace"], cm["interrupt/id4"], cm["eof"]]]]) {
        add(`${fmt}/batch/client/${n}`, { fmt, steps: [{ encMany: ms, side: "client" }] })
      }
    }
    // json decodes arrays as batches.
    add("json/decode/raw/array", { fmt: "json", steps: [{ dec: '[{"_tag":"Ping"},{"_tag":"Eof"}]', side: "raw" }] })
    add("json/decode/raw/emptyArray", { fmt: "json", steps: [{ dec: "[]", side: "raw" }] })
    add("json/decode/raw/scalar", { fmt: "json", steps: [{ dec: "42", side: "raw" }] })
    add("json/decode/raw/invalid", { fmt: "json", steps: [{ dec: '{"_tag":', side: "raw" }] })
    add("json/decode/raw/whitespace", { fmt: "json", steps: [{ dec: ' \n {"a" : 1}\n', side: "raw" }] })
    // Ids are numbers in Effect 4; past 2^53 JSON.parse rounds them, while
    // RequestId keeps the exact Int64 (tag exact-int64-id).
    add("json/decode/client/bigId", { fmt: "json", steps: [{ dec: '{"_tag":"Ack","requestId":9007199254740993}', side: "client" }] }, ["exact-int64-id"])
    add("json/decode/raw/bytes", { fmt: "json", steps: [{ decBytes: [...Buffer.from('{"s":"hé \u{1F600}"}')], side: "raw" }] })

    // ---- NDJSON framing -----------------------------------------------------
    const nd = (id, steps, opts) => add(`ndjson/frames/${id}`, { fmt: "ndjson", ...(opts ? { opts } : {}), steps })
    const raw = (s) => ({ dec: s, side: "raw" })
    nd("two-lines", [raw('{"a":1}\n{"b":2}\n')])
    nd("partial", [raw('{"a":'), raw("1}"), raw("\n")])
    nd("partial-then-more", [raw('{"a":1}\n{"b"'), raw(':2}\n{"c":3}'), raw("\n")])
    nd("crlf", [raw('{"a":1}\r\n{"b":2}\r\n')])
    nd("blank-lines", [raw('\n\n{"a":1}\n\n')])
    nd("whitespace-line", [raw('  \t \n{"a":1}\n')])
    nd("whitespace-only-cr", [raw(' \r\n{"a":1}\n')])
    nd("no-newline", [raw('{"a":1}')])
    nd("no-newline-then-nl", [raw('{"a":1}'), raw("\n")])
    nd("scalar-lines", [raw("1\n\"s\"\nnull\ntrue\n[1]\n")])
    nd("invalid-line", [raw('{"a":1}\nnot json\n{"b":2}\n')])
    nd("invalid-then-recover", [raw("bad\n"), raw('{"b":2}\n')])
    nd("invalid-partial-dropped", [raw('bad\n{"x"'), raw(':1}\n')])
    nd("invalid-on-error", [raw('{"a":1}\nnot json\n{"b":2}\n'), raw("{\n")], { onDecodeError: true })
    nd("leading-space-json", [raw(' {"a":1} \n')])
    nd("server-two", [{ dec: '{"_tag":"Pong"}\n{"_tag":"Chunk","requestId":1,"values":[1]}\n', side: "server" }])
    nd("client-split", [{ dec: '{"_tag":"Ack","requ', side: "client" }, { dec: 'estId":5}\n{"_tag":"Eof"}\n', side: "client" }])
    const enc = (s) => [...Buffer.from(s)]
    const bytes = enc('{"s":"hé \u{1F600} ☃"}\n')
    for (const cut of [1, 7, 8, 10, 11, 12, 13, 14, 16, 18]) {
      nd(`bytes-split-${cut}`, [{ decBytes: bytes.slice(0, cut), side: "raw" }, { decBytes: bytes.slice(cut), side: "raw" }])
    }
    nd("bytes-one-at-a-time", bytes.map((b) => ({ decBytes: [b], side: "raw" })))
    nd("bytes-empty", [{ decBytes: [], side: "raw" }, { decBytes: enc('{"a":1}\n'), side: "raw" }])
    // Buffer limits.
    for (const [n, steps] of [
      ["fits", [raw('{"a":1}\n')]],
      ["line-at-limit", [raw('{"a":12}\n')]],
      ["line-over", [raw('{"a":123}\n')]],
      ["tail-at-limit", [raw('{"a":12}')]],
      ["tail-over", [raw('{"a":123}')]],
      ["tail-grows", [raw('{"a":'), raw("1234}")]],
      ["over-then-reset", [raw('{"a":123}\n'), raw('{"b":1}\n')]],
      ["many-small", [raw('{"a":1}\n{"b":2}\n{"c":3}\n')]]
    ]) nd(`limit8-${n}`, steps, { maxBufferSize: 8 })
    nd("unbounded", [raw('{"a":"' + "x".repeat(64) + '"}\n')], { maxBufferSize: "unbounded" })

    // ---- JSON-RPC -----------------------------------------------------------
    // ndJsonRpc writes a completed JSON-RPC batch as one array line here and
    // one line per response in Effect (tag ndjsonrpc-batch-array).
    const releasesBatch = (steps) => steps.some((s) => "dec" in s && s.dec.startsWith("[")) && steps.some((s) => "enc" in s || "encMany" in s)
    const jr = (id, steps, opts, tags = []) => {
      for (const fmt of ["jsonRpc", "ndJsonRpc"]) {
        const nl = fmt === "ndJsonRpc" ? "\n" : ""
        add(`${fmt}/${id}`, {
          fmt, ...(opts ? { opts } : {}),
          steps: steps.map((s) => ("dec" in s ? { ...s, dec: s.dec + nl } : s))
        }, [...tags, fmt === "ndJsonRpc" && releasesBatch(steps) && "ndjsonrpc-batch-array"])
      }
    }
    const C = (dec) => ({ dec, side: "client" })
    const S = (dec) => ({ dec, side: "server" })
    const exitOf = (requestId, exit) => ({ enc: { _tag: "Exit", requestId, exit }, side: "server" })
    const ok = (v) => ({ _tag: "Success", value: v })
    // Requests from plain JSON-RPC peers.
    jr("req/basic", [C('{"jsonrpc":"2.0","id":1,"method":"add","params":{"a":1,"b":2}}'), exitOf(1, ok(3))])
    jr("req/stringId", [C('{"jsonrpc":"2.0","id":"r-1","method":"echo","params":["x"]}'), exitOf("r-1", ok(["x"]))])
    jr("req/noParams", [C('{"jsonrpc":"2.0","id":2,"method":"now"}')])
    jr("req/nullParams", [C('{"jsonrpc":"2.0","id":2,"method":"now","params":null}')])
    jr("req/notification", [C('{"jsonrpc":"2.0","method":"log","params":{"m":"hi"}}')])
    jr("req/nullId", [C('{"jsonrpc":"2.0","id":null,"method":"log","params":1}')])
    jr("req/zeroId", [C('{"jsonrpc":"2.0","id":0,"method":"m"}'), exitOf(0, ok(null))])
    jr("req/headers", [C('{"jsonrpc":"2.0","id":3,"method":"m","params":{},"headers":[["a","1"],["b","2"]]}')])
    jr("req/trace", [C('{"jsonrpc":"2.0","id":4,"method":"m","params":{},"traceId":"t1","spanId":"s1","sampled":true}')])
    jr("req/traceUnsampled", [C('{"jsonrpc":"2.0","id":4,"method":"m","traceId":"t1","spanId":"s1","sampled":false}')])
    jr("req/traceNoSpan", [C('{"jsonrpc":"2.0","id":4,"method":"m","traceId":"t1"}')])
    jr("req/discard", [C('{"jsonrpc":"2.0","id":5,"method":"m","discard":true}')])
    jr("req/extraFields", [C('{"jsonrpc":"2.0","id":6,"method":"m","params":[1],"foo":"bar"}')])
    // Control messages.
    for (const t of ["Ping", "Eof"]) {
      jr(`control/${t}`, [C(`{"jsonrpc":"2.0","method":"@effect/rpc/${t}"}`)])
      jr(`control/${t}/withId`, [C(`{"jsonrpc":"2.0","id":1,"method":"@effect/rpc/${t}"}`)])
      jr(`control/${t}/nullId`, [C(`{"jsonrpc":"2.0","id":null,"method":"@effect/rpc/${t}"}`)])
      jr(`control/${t}/disabled`, [C(`{"jsonrpc":"2.0","method":"@effect/rpc/${t}"}`)], { controlMessages: false })
    }
    for (const t of ["Ack", "Interrupt"]) {
      for (const [n, rid] of [["num", "7"], ["str", '"r"']]) {
        jr(`control/${t}/${n}`, [C(`{"jsonrpc":"2.0","method":"@effect/rpc/${t}","params":{"requestId":${rid}}}`)])
      }
      jr(`control/${t}/disabled`, [C(`{"jsonrpc":"2.0","method":"@effect/rpc/${t}","params":{"requestId":7}}`)], { controlMessages: false })
    }
    jr("control/Pong", [S('{"jsonrpc":"2.0","method":"@effect/rpc/Pong"}')])
    jr("control/unknown", [C('{"jsonrpc":"2.0","method":"@effect/rpc/Bogus"}')], undefined, ["unknown-control"])
    // Responses from plain JSON-RPC peers.
    jr("resp/result", [S('{"jsonrpc":"2.0","id":1,"result":{"v":1}}')])
    jr("resp/resultNull", [S('{"jsonrpc":"2.0","id":1,"result":null}')])
    jr("resp/noResult", [S('{"jsonrpc":"2.0","id":1}')], undefined, ["undefined-result"])
    jr("resp/stringId", [S('{"jsonrpc":"2.0","id":"x","result":[1,2]}')])
    jr("resp/missingId", [S('{"jsonrpc":"2.0","result":5}')])
    jr("resp/plainError", [S('{"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"Method not found"}}')])
    jr("resp/plainErrorData", [S('{"jsonrpc":"2.0","id":2,"error":{"code":1,"message":"m","data":{"x":1}}}')])
    jr("resp/errorNull", [S('{"jsonrpc":"2.0","id":2,"error":null,"result":3}')])
    jr("resp/nullIdError", [S('{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}')], undefined, ["null-id-error"])
    jr("resp/causeError", [S('{"jsonrpc":"2.0","id":3,"error":{"_tag":"Cause","code":0,"message":"x","data":[{"_tag":"Fail","error":"e"},{"_tag":"Die","defect":"d"},{"_tag":"Interrupt","fiberId":null}]}}')])
    jr("resp/defect", [S('{"jsonrpc":"2.0","id":-32603,"error":{"_tag":"Defect","code":1,"message":"A defect occurred","data":"boom"}}')])
    jr("resp/chunk", [S('{"jsonrpc":"2.0","chunk":true,"id":4,"result":[1,2,3]}')])
    jr("resp/chunkFalse", [S('{"jsonrpc":"2.0","chunk":false,"id":4,"result":[1]}')])
    jr("resp/batch", [S('[{"jsonrpc":"2.0","id":1,"result":1},{"jsonrpc":"2.0","id":2,"error":{"code":3,"message":"m"}}]')])
    // Batches: replies are held back until every request of the batch is done.
    jr("batch/two", [
      C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'),
      exitOf(1, ok("a")), exitOf(2, ok("b"))
    ])
    jr("batch/reverse", [
      C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'),
      exitOf(2, ok("b")), exitOf(1, ok("a"))
    ])
    jr("batch/withNotification", [
      C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","method":"n"},{"jsonrpc":"2.0","id":"z","method":"c"}]'),
      exitOf("z", ok(null)), exitOf(1, { _tag: "Failure", cause: [{ _tag: "Fail", error: { code: 9, message: "nine" } }] })
    ])
    jr("batch/single", [C('[{"jsonrpc":"2.0","id":1,"method":"a"}]'), exitOf(1, ok(1))])
    jr("batch/onlyNotifications", [C('[{"jsonrpc":"2.0","method":"a"},{"jsonrpc":"2.0","method":"b"}]')])
    jr("batch/unrelatedExit", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'), exitOf(9, ok(9)), exitOf(1, ok(1)), exitOf(2, ok(2))])
    jr("batch/chunkPassesThrough", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'),
      { enc: { _tag: "Chunk", requestId: 1, values: [1] }, side: "server" }, exitOf(1, ok(1)), exitOf(2, ok(2))])
    jr("batch/encMany", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'),
      { encMany: [{ _tag: "Exit", requestId: 2, exit: ok(2) }, { _tag: "Exit", requestId: 1, exit: ok(1) }], side: "server" }])
    jr("batch/encManyMixed", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'),
      { encMany: [{ _tag: "Exit", requestId: 1, exit: ok(1) }, { _tag: "Pong" }], side: "server" }, exitOf(2, ok(2))])
    jr("batch/twoBatches", [
      C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'),
      C('[{"jsonrpc":"2.0","id":3,"method":"c"},{"jsonrpc":"2.0","id":4,"method":"d"}]'),
      exitOf(3, ok(3)), exitOf(1, ok(1)), exitOf(4, ok(4)), exitOf(2, ok(2))
    ])
    jr("encMany/noBatch", [{ encMany: [{ _tag: "Exit", requestId: 1, exit: ok(1) }, { _tag: "Exit", requestId: 2, exit: ok(2) }], side: "server" }])
    jr("encMany/empty", [{ encMany: [], side: "server" }])
    // Malformed input, with and without onDecodeError.
    for (const onDecodeError of [false, true]) {
      const o = onDecodeError ? { onDecodeError: true } : undefined
      const sfx = onDecodeError ? "/onError" : ""
      jr("bad/scalar" + sfx, [C("42")], o)
      jr("bad/emptyObject" + sfx, [C("{}")], o, [!onDecodeError && "lenient-object"])
      jr("bad/emptyArray" + sfx, [C("[]")], o)
      jr("bad/batchWithJunk" + sfx, [C('[1,{"jsonrpc":"2.0","id":1,"method":"a"},"x"]')], o)
      jr("bad/invalidJson" + sfx, [C('{"jsonrpc":')], o)
    }
    jr("bad/ndjsonThenGood", [C("not json\n" + '{"jsonrpc":"2.0","id":1,"method":"a"}')], { onDecodeError: true })
    // Framing for ndJsonRpc only.
    const ndr = (id, steps, opts) => add(`ndJsonRpc/frames/${id}`, { fmt: "ndJsonRpc", ...(opts ? { opts } : {}), steps })
    ndr("split", [C('{"jsonrpc":"2.0","id":1,'), C('"method":"a"}\n{"jsonrpc":"2.0","method":"@effect/rpc/Ping"}\n')])
    ndr("partialOnly", [C('{"jsonrpc":"2.0"')])
    add("ndJsonRpc/frames/batchThenExit", { fmt: "ndJsonRpc", steps: [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]\n'), exitOf(1, ok(1)), exitOf(2, ok(2))] }, ["ndjsonrpc-batch-array"])
    ndr("limit", [C('{"jsonrpc":"2.0","id":1,"method":"a"}\n')], { maxBufferSize: 16 })

    // ---- SchemaBinary -------------------------------------------------------
    // Messages are written with their holes filled as SchemaBinary bytes
    // (base64 strings; a Defect's hole is its JSON defect, encoded here with
    // Schema.Json). Decoded holes are reported the same way.
    const SB = await load("encoding/SchemaBinary")
    const b64 = (u8) => Buffer.from(u8).toString("base64")
    const unb64 = (s) => new Uint8Array(Buffer.from(s, "base64"))
    const jsonHole = (v) => SB.encodeUnknownSync(Schema.Json)(v)
    const toEffectBin = (m) => {
      switch (m._tag) {
        case "Request": return { ...m, payload: unb64(m.payload) }
        case "Chunk": return { ...m, values: unb64(m.values[0]) }
        case "Exit": return { ...m, exit: unb64(m.exit) }
        case "Defect": return { ...m, defect: jsonHole(m.defect) }
        default: return m
      }
    }
    const fromEffectBin = (m) => {
      if (m === null || typeof m !== "object") return m
      switch (m._tag) {
        case "Request": return clean({ ...m, payload: b64(m.payload) })
        case "Chunk": return clean({ ...m, values: [b64(m.values)] })
        case "Exit": return clean({ ...m, exit: b64(m.exit) })
        case "Defect": return clean({ ...m, defect: Schema.decodeUnknownSync(SB.toCodec(Schema.Json))(m.defect) })
        default: return clean(m)
      }
    }
    const runBin = (input) => {
      const svc = Effect.runSync(Effect.provide(Effect.service(RS.RpcSerialization), RS.layerSchemaBinary(input.opts ?? {})))
      const parser = svc.makeUnsafe()
      const steps = []
      for (const s of input.steps) {
        try {
          if ("enc" in s) {
            const r = parser.encode(toEffectBin(s.enc))
            steps.push(r === undefined ? null : { hex: hex(r) })
          } else if ("encMany" in s) {
            const r = parser.encode(s.encMany.map(toEffectBin))
            steps.push(r === undefined ? null : { hex: hex(r) })
          } else if ("decHex" in s) {
            steps.push(parser.decode(new Uint8Array(Buffer.from(s.decHex, "hex"))).map(fromEffectBin))
          } else throw new Error("bad step")
        } catch (e) {
          steps.push({ raised: e && e._tag === "SchemaError" || (e && e.name === "SchemaError") ? "JsonDecodeError" : errName(e) })
        }
      }
      return { steps }
    }
    const bin = (id, input) => out.push({ id: "schemaBinary/" + id, op: "binarySession", tags: [], in: input, out: runBin(input) })
    const hole = (v) => b64(jsonHole(v))
    const binClient = [
      ["request/basic", req(1, "Add", hole({ a: 1 }))],
      ["request/stringId", req("abc", "Get", hole(null))],
      ["request/bigId", req(9007199254740991, "Get", hole([1, 2]))],
      ["request/headers", req(3, "Echo", hole("x"), { headers: [["authorization", "Bearer t"], ["x-trace", "1"]] })],
      ["request/trace", req(4, "Echo", hole(null), { trace: ["0af7651916cd43dd8448eb211c80319c", "b7ad6b7169203331", true] })],
      ["request/traceUnsampled", req(5, "Echo", hole(null), { trace: ["1", "2", false], headers: [["a", "b"]] })],
      ["request/discard", req(6, "Fire", hole({ n: 1 }), { discard: true })],
      ["request/all", req(7, "Fire", hole([1]), { discard: true, headers: [["h", "v"]], trace: ["t", "s", true] })],
      ["request/emptyPayload", req(8, "Unit", "")],
      ["request/unicode", req(9, "héllo ☃ 😀", hole("héllo ☃ 😀"), { headers: [["k", "v ☃"]] })],
      ["ack", { _tag: "Ack", requestId: 1 }],
      ["ack/string", { _tag: "Ack", requestId: "x" }],
      ["interrupt", { _tag: "Interrupt", requestId: 42 }],
      ["eof", { _tag: "Eof" }],
      ["ping", { _tag: "Ping" }]
    ]
    const binServer = [
      ["exit/success", { _tag: "Exit", requestId: 1, exit: hole({ _tag: "Success", value: 3 }) }],
      ["exit/stringId", { _tag: "Exit", requestId: "s", exit: hole({ _tag: "Failure", cause: [] }) }],
      ["chunk", { _tag: "Chunk", requestId: 2, values: [hole([1, 2, 3])] }],
      ["defect/string", { _tag: "Defect", defect: "Unknown request tag: Nope" }],
      ["defect/error", { _tag: "Defect", defect: { name: "Error", message: "oops" } }],
      ["pong", { _tag: "Pong" }]
    ]
    for (const [name, m] of binClient) bin("encode/client/" + name, { steps: [{ enc: m, side: "client" }] })
    for (const [name, m] of binServer) bin("encode/server/" + name, { steps: [{ enc: m, side: "server" }] })
    bin("encode/batch/client", { steps: [{ encMany: binClient.map((x) => x[1]), side: "client" }] })
    bin("encode/batch/server", { steps: [{ encMany: binServer.map((x) => x[1]), side: "server" }] })
    bin("encode/batch/one", { steps: [{ encMany: [binClient[0][1]], side: "client" }] })
    bin("encode/empty", { steps: [{ encMany: [], side: "client" }] })
    // Decoding Effect's bytes: whole, byte by byte and split across reads.
    const effectBytes = (msgs) => {
      const p = Effect.runSync(Effect.provide(Effect.service(RS.RpcSerialization), RS.layerSchemaBinary())).makeUnsafe()
      return hex(p.encode(msgs.map(toEffectBin)))
    }
    const clientHex = effectBytes(binClient.map((x) => x[1]))
    const serverHex = effectBytes(binServer.map((x) => x[1]))
    bin("decode/client", { steps: [{ decHex: clientHex, side: "client" }] })
    bin("decode/server", { steps: [{ decHex: serverHex, side: "server" }] })
    bin("decode/bytewise", { steps: serverHex.match(/../g).slice(0, 60).map((h) => ({ decHex: h, side: "server" })) })
    for (const cut of [1, 5, 9, 17, 33]) {
      bin("decode/split" + cut, { steps: [{ decHex: clientHex.slice(0, cut * 2), side: "client" }, { decHex: clientHex.slice(cut * 2), side: "client" }] })
    }
    bin("decode/garbage", { steps: [{ decHex: "0320ffff", side: "client" }] })
    bin("decode/zeroLength", { steps: [{ decHex: "00", side: "client" }] })
    bin("decode/defaultEnvelope", { steps: [{ decHex: hex(SB.encodeUnknownSync(Schema.String)("x")), side: "client" }] })
    bin("decode/maxFrameSize", { opts: { maxFrameSize: 16 }, steps: [{ decHex: clientHex, side: "client" }] })
    bin("decode/maxFrameSizeOk", { opts: { maxFrameSize: 4096 }, steps: [{ decHex: clientHex, side: "client" }] })
    bin("encode/fingerprintPayloads", { opts: { fingerprintPayloads: true }, steps: [{ enc: binClient[0][1], side: "client" }] })

    // ---- SchemaBinary holes: an in-memory RpcServer session -------------------
    // The procedures below are mirrored in Rpc/oracle_rpc_test.mbt. Each case
    // sends one request whose payload hole Effect encoded and records the
    // holes the server answers with (stream chunks, then the exit), as Effect's
    // RpcServer encodes them (codecFor = SchemaBinary.toCodecDirect).
    const Rpc = await load("rpc/Rpc")
    const GreetError = Schema.Struct({ _tag: Schema.tag("GreetError"), reason: Schema.String })
    const Greet = Rpc.make("Greet", { payload: { name: Schema.String, times: Schema.optionalKey(Schema.Number) }, success: Schema.String, error: GreetError })
    const Count = Rpc.make("Count", { payload: Schema.Number, success: Schema.Number, error: Schema.String, stream: true })
    const Tags = Rpc.make("Tags", { payload: Schema.Array(Schema.Struct({ k: Schema.String, v: Schema.optionalKey(Schema.Number) })), success: Schema.Record(Schema.String, Schema.Number) })
    for (const fingerprint of [false, true]) {
      const codec = (s) => SB.toCodecDirect(s, { fingerprint })
      const enc = (s, v) => hex(Schema.encodeSync(codec(s))(v))
      const serve = (id, tag, payloadSchema, payload, holes, extra = {}) => {
        const input = { tag, payloadHex: enc(payloadSchema, payload), fingerprint, ...extra }
        out.push({ id: "schemaBinary/serve/" + (fingerprint ? "fp/" : "") + id, op: "serve", tags: [], in: input, out: holes })
      }
      const greetExit = (e) => enc(Rpc.exitSchema(Greet), e)
      const countExit = (e) => enc(Rpc.exitSchema(Count), e)
      serve("greet/success", "Greet", Greet.payloadSchema, { name: "ab", times: 2 }, [greetExit(Exit.succeed("abab"))])
      serve("greet/defaultTimes", "Greet", Greet.payloadSchema, { name: "héllo" }, [greetExit(Exit.succeed("héllo"))])
      serve("greet/fail", "Greet", Greet.payloadSchema, { name: "fail" }, [greetExit(Exit.fail({ _tag: "GreetError", reason: "no fail" }))])
      // A handler defect is fatal: Effect's RpcServer answers with a connection-level
      // Defect (see serveJson/greet/dieError), whose hole the serialization fills.
      serve("greet/die", "Greet", Greet.payloadSchema, { name: "die" }, [{ _tag: "Defect", defect: { name: "Error", message: "boom" } }])
      serve("greet/discard", "Greet", Greet.payloadSchema, { name: "x" }, [enc(Schema.Exit(Schema.Void, Rpc.exitSchema(Greet).error, Rpc.exitSchema(Greet).defect), Exit.void)], { discard: true })
      serve("count/three", "Count", Count.payloadSchema, 3, [enc(Schema.NonEmptyArray(Schema.Number), [1, 2, 3]), countExit(Exit.void)])
      serve("count/fail", "Count", Count.payloadSchema, 0, [countExit(Exit.fail("empty"))])
      serve("tags", "Tags", Tags.payloadSchema, [{ k: "a", v: 1 }, { k: "b" }, { k: "a", v: 2.5 }], [enc(Rpc.exitSchema(Tags), Exit.succeed({ a: 3.5, b: 0 }))])
      serve("unknownTag", "Nope", Schema.Json, null, [enc(Schema.Exit(Schema.Never, Schema.Never, Schema.Defect()), Exit.die("Unknown request tag: Nope"))])
    }

    // ---- Payload decode and response encode failures: an in-memory RpcServer
    // over the json serialization. Each case sends requests through Effect's
    // RpcServer.make (a Protocol in memory) and records every message the
    // server sends, as JSON. The procedures are mirrored in
    // Rpc/oracle_rpc_test.mbt.
    {
      const Layer = await load("Layer")
      const Queue = await load("Queue")
      const Option = await load("Option")
      const Stream = await load("Stream")
      const RpcGroup = await load("rpc/RpcGroup")
      const RpcServer = await load("rpc/RpcServer")
      const Pos = Rpc.make("Pos", { payload: Schema.Number, success: Schema.Number.check(Schema.isGreaterThan(0)) })
      const Nums = Rpc.make("Nums", { payload: Schema.Number, success: Schema.Number.check(Schema.isGreaterThan(0)), error: Schema.String.check(Schema.isMinLength(1)), stream: true })
      const Bad = Rpc.make("Bad", { payload: Schema.Number, success: Schema.String, error: Schema.Number.check(Schema.isGreaterThan(0)) })
      const Pair = Rpc.make("Pair", { payload: Schema.Tuple([Schema.String, Schema.Array(Schema.Number)]), success: Schema.Number })
      const G = RpcGroup.make(Greet, Pos, Nums, Pair, Bad)
      void Layer
      const handlers = G.toLayer(Effect.succeed({
        Greet: ({ name, times }) => name === "die" ? Effect.die(new Error("boom")) : name === "dieStr" ? Effect.die("plain") : name === "fail" ? Effect.fail({ _tag: "GreetError", reason: "no fail" }) : Effect.succeed(name.repeat(times ?? 1)),
        Pos: (n) => Effect.succeed(n),
        Nums: (n) => n === 0 ? Stream.fail("") : n === 100 ? Stream.fail("bad") : Stream.make(1, n, 3),
        Bad: (n) => Effect.fail(n),
        Pair: ([s, xs]) => Effect.succeed(s.length + xs.length)
      }))
      const serveJson = (requests) => Effect.runPromise(Effect.scoped(Effect.gen(function*() {
        const sent = []
        let write
        const disconnects = yield* Queue.unbounded()
        const protocol = yield* RpcServer.Protocol.make((writeRequest) => {
          write = writeRequest
          return Effect.succeed({
            disconnects,
            send: (_cid, r) => Effect.sync(() => { sent.push(clean(r)) }),
            end: () => Effect.void,
            clientIds: Effect.succeed(new Set([0])),
            initialMessage: Effect.succeed(Option.none()),
            supportsAck: false,
            supportsTransferables: false,
            supportsSpanPropagation: true,
            supportsNotifications: true,
            codecFor: RS.json.codecFor
          })
        })
        yield* Effect.forkScoped(RpcServer.make(G).pipe(Effect.provideService(RpcServer.Protocol, protocol), Effect.provide(handlers)))
        for (let k = 0; k < 20; k++) yield* Effect.yieldNow
        for (const r of requests) {
          yield* write(0, r)
          for (let k = 0; k < 50; k++) yield* Effect.yieldNow
        }
        return sent
      })))
      const jreq = (id, tag, payload) => ({ _tag: "Request", id: String(id), tag, payload, headers: [] })
      const sj = async (id, requests) => out.push({ id: "serveJson/" + id, op: "serveJson", tags: [], in: { requests }, out: await serveJson(structuredClone(requests)) })
      await sj("greet/ok", [jreq(1, "Greet", { name: "ab", times: 2 }), jreq(2, "Greet", { name: "x", times: 1, extra: true })])
      await sj("greet/wrongType", [jreq(1, "Greet", { name: 5 })])
      await sj("greet/missingKey", [jreq(1, "Greet", {})])
      await sj("greet/notObject", [jreq(1, "Greet", "x"), jreq(2, "Greet", null), jreq(3, "Greet", [1])])
      await sj("greet/optionalWrong", [jreq(1, "Greet", { name: "a", times: "2" }), jreq(2, "Greet", { name: "a", times: null })])
      await sj("greet/twoIssues", [jreq(1, "Greet", { name: 1, times: "x" })])
      await sj("greet/fail", [jreq(1, "Greet", { name: "fail" })])
      await sj("greet/dieError", [jreq(1, "Greet", { name: "die" })])
      await sj("greet/dieString", [jreq(1, "Greet", { name: "dieStr" })])
      await sj("pos/payload", [jreq(1, "Pos", "x"), jreq(2, "Pos", true), jreq(3, "Pos", "NaN")])
      await sj("pos/encode", [jreq(1, "Pos", 2), jreq(2, "Pos", -1)])
      await sj("nums/encode", [jreq(1, "Nums", 2), jreq(2, "Nums", -2)])
      await sj("nums/errorEncode", [jreq(1, "Nums", 0), jreq(2, "Nums", 100)])
      await sj("bad/errorEncode", [jreq(1, "Bad", 1), jreq(2, "Bad", -1)])
      await sj("pair/payload", [jreq(1, "Pair", ["a", [1, 2]]), jreq(2, "Pair", ["a"]), jreq(3, "Pair", ["a", [1, "b"]]), jreq(4, "Pair", { 0: "a" })])
      await sj("unknownTag", [jreq(1, "Nope", null)])
    }
    // Client side: the payload hole RpcClient sends and the result it decodes
    // from the exit hole Effect's server would answer with.
    for (const fingerprint of [false, true]) {
      const codec = (s) => SB.toCodecDirect(s, { fingerprint })
      const enc = (s, v) => hex(Schema.encodeSync(codec(s))(v))
      const call = (id, payload, exit, result) => {
        out.push({
          id: "schemaBinary/call/" + (fingerprint ? "fp/" : "") + id, op: "call", tags: [],
          in: { payload, exitHex: enc(Rpc.exitSchema(Greet), exit), fingerprint },
          out: { payloadHex: enc(Greet.payloadSchema, payload), result }
        })
      }
      call("success", { name: "ab", times: 2 }, Exit.succeed("abab"), { success: "abab" })
      call("unicode", { name: "héllo ☃" }, Exit.succeed("héllo ☃"), { success: "héllo ☃" })
      call("fail", { name: "fail" }, Exit.fail({ _tag: "GreetError", reason: "no" }), { failure: "no" })
      call("die", { name: "die" }, Exit.die(new Error("boom")), { defect: true })
      call("interrupt", { name: "x" }, Exit.interrupt(), { interrupted: true })
    }

    // ---- RpcMessage.isTerminalResponse --------------------------------------
    for (const [name, m] of serverMsgs) {
      out.push({ id: `isTerminal/${name}`, op: "isTerminal", tags: [], in: m, out: RM.isTerminalResponse(m) })
    }
    // Content types and framing flags.
    for (const fmt of ["json", "ndjson", "jsonRpc", "ndJsonRpc", "schemaBinary"]) {
      const s = service(fmt)
      out.push({ id: `info/${fmt}`, op: "info", tags: [], in: { fmt }, out: { contentType: s.contentType, includesFraming: s.includesFraming } })
    }

    // ---- End-to-end HTTP (JSON & NDJSON) and Client/Server Duplex Protocol (live Effect 4.2.0)
    {
      const Eff = await load("Effect")
      const Lay = await load("Layer")
      const Str = await load("Stream")
      const Log = await load("Logger")
      const Ctx = await load("Context")
      const HR = await load("http/HttpRouter")
      const RpcGroup = await load("rpc/RpcGroup")
      const RpcServer = await load("rpc/RpcServer")
      const RpcMw = await load("rpc/RpcMiddleware")

      const CurrentAuth = Ctx.Service("RpcOracleProtocolAuth")
      class ProtoAuthMw extends RpcMw.Service()("ProtoAuthMw", {
        provides: CurrentAuth,
        failure: Schema.String,
      }) {}

      const Add = Rpc.make("Add", {
        payload: Schema.Struct({ a: Schema.Int, b: Schema.Int }),
        success: Schema.Int,
      })
      const Divide = Rpc.make("Divide", {
        payload: Schema.Struct({ a: Schema.Int, b: Schema.Int }),
        success: Schema.Int,
        error: Schema.String,
      })
      const Range = Rpc.make("Range", {
        payload: Schema.Struct({ n: Schema.Int }),
        success: Schema.Int,
        error: Schema.String,
        stream: true,
      })
      const Secret = Rpc.make("Secret", {
        payload: Schema.Struct({}),
        success: Schema.String,
        error: Schema.String,
      }).middleware(ProtoAuthMw)

      const ProtoGroup = RpcGroup.make(Add, Divide, Range, Secret)
      const ProtoHandlers = ProtoGroup.toLayer({
        Add: ({ a, b }) => Eff.succeed(a + b),
        Divide: ({ a, b }) => (b === 0 ? Eff.fail("div_by_zero") : Eff.succeed(Math.trunc(a / b))),
        Range: ({ n }) => {
          if (n < 0) return Str.concat(Str.fromIterable([1, 2]), Str.fail("neg_range"))
          const xs = []
          for (let i = 1; i <= n; i++) xs.push(i)
          return Str.fromIterable(xs)
        },
        Secret: () => Eff.gen(function* () {
          const auth = yield* CurrentAuth
          return "ok:" + auth
        }),
      })
      const ProtoAuthLive = Lay.succeed(ProtoAuthMw, (effect, { headers }) => {
        const key = headers["x-api-key"]
        if (key === "s3cr3t") return Eff.provideService(effect, CurrentAuth, key)
        const auth = headers["authorization"]
        if (auth === "Bearer tok-1") return Eff.provideService(effect, CurrentAuth, "bearer")
        return Eff.fail("unauthorized")
      })

      const httpCases = [
        ["add", [{ _tag: "Request", id: "1", tag: "Add", payload: { a: 2, b: 3 }, headers: [] }], []],
        ["div_ok", [{ _tag: "Request", id: "2", tag: "Divide", payload: { a: 10, b: 2 }, headers: [] }], []],
        ["div_err", [{ _tag: "Request", id: "3", tag: "Divide", payload: { a: 10, b: 0 }, headers: [] }], []],
        ["range_3", [{ _tag: "Request", id: "4", tag: "Range", payload: { n: 3 }, headers: [] }], []],
        ["range_0", [{ _tag: "Request", id: "5", tag: "Range", payload: { n: 0 }, headers: [] }], []],
        ["range_err", [{ _tag: "Request", id: "6", tag: "Range", payload: { n: -1 }, headers: [] }], []],
        ["secret_no_hdr", [{ _tag: "Request", id: "7", tag: "Secret", payload: {}, headers: [] }], []],
        ["secret_http_hdr", [{ _tag: "Request", id: "8", tag: "Secret", payload: {}, headers: [] }], [["x-api-key", "s3cr3t"]]],
        ["secret_env_hdr", [{ _tag: "Request", id: "9", tag: "Secret", payload: {}, headers: [["authorization", "Bearer tok-1"]] }], []],
        ["secret_bad_hdr", [{ _tag: "Request", id: "10", tag: "Secret", payload: {}, headers: [["x-api-key", "wrong"]] }], []],
        ["batch_two", [
          { _tag: "Request", id: "11", tag: "Add", payload: { a: 4, b: 5 }, headers: [] },
          { _tag: "Request", id: "12", tag: "Divide", payload: { a: 8, b: 0 }, headers: [] },
        ], []],
        // HTTP protocol / middleware edge cases (Wave 21 Stage 1B)
        ["unknown_tag", [{ _tag: "Request", id: "18", tag: "Nope", payload: null, headers: [] }], []],
        ["bad_payload", [{ _tag: "Request", id: "19", tag: "Add", payload: { a: "x", b: 1 }, headers: [] }], []],
        ["missing_key", [{ _tag: "Request", id: "20", tag: "Add", payload: { a: 1 }, headers: [] }], []],
        ["discard", [{ _tag: "Request", id: "21", tag: "Add", payload: { a: 1, b: 2 }, headers: [], discard: true }], []],
        ["ping", [{ _tag: "Ping" }], []],
        ["secret_upper_hdr", [{ _tag: "Request", id: "22", tag: "Secret", payload: {}, headers: [] }], [["X-Api-Key", "s3cr3t"]]],
        ["secret_wrong_bearer", [{ _tag: "Request", id: "23", tag: "Secret", payload: {}, headers: [] }], [["authorization", "Bearer nope"]]],
        ["secret_http_wrong_env_key", [{ _tag: "Request", id: "24", tag: "Secret", payload: {}, headers: [["x-api-key", "s3cr3t"]] }], [["x-api-key", "wrong"]]],
        ["dup_ids", [{ _tag: "Request", id: "25", tag: "Add", payload: { a: 1, b: 1 }, headers: [] }, { _tag: "Request", id: "25", tag: "Add", payload: { a: 2, b: 2 }, headers: [] }], []],
        ["batch_mixed", [{ _tag: "Request", id: "26", tag: "Add", payload: { a: 1, b: 1 }, headers: [] }, { _tag: "Request", id: "27", tag: "Nope", payload: {}, headers: [] }, { _tag: "Request", id: "28", tag: "Secret", payload: {}, headers: [] }], [["x-api-key", "s3cr3t"]]],
        ["empty_batch", [], []],
      ]

      for (const [fmt, serLayer, ct] of [
        ["json", RS.layerJson, "application/json"],
        ["ndjson", RS.layerNdjson, "application/x-ndjson"],
      ]) {
        const appLayer = RpcServer.layer(ProtoGroup).pipe(
          Lay.provide(ProtoHandlers),
          Lay.provide(ProtoAuthLive),
          Lay.provide(RpcServer.layerProtocolHttp({ path: "/rpc" })),
          Lay.provide(serLayer),
          Lay.merge(Log.layer([])),
        )
        const { handler, dispose } = HR.toWebHandler(appLayer)
        try {
          for (const [name, msgs, hdrs] of httpCases) {
            const body = fmt === "json"
              ? JSON.stringify(msgs)
              : msgs.map((m) => JSON.stringify(m)).join("\n") + "\n"
            const resp = await handler(new Request("http://localhost/rpc", {
              method: "POST",
              headers: { "content-type": ct, ...Object.fromEntries(hdrs) },
              body,
            }))
            const text = await resp.text()
            const parsed = fmt === "json"
              ? JSON.parse(text)
              : text.trim().split("\n").filter(Boolean).map((l) => JSON.parse(l))
            out.push({
              id: `protocol/http/${fmt}/${name}`,
              op: "protocolHttp",
              tags: [],
              in: { fmt, msgs, headers: hdrs },
              out: { status: resp.status, contentType: resp.headers.get("content-type"), responses: parsed },
            })
          }
        } finally {
          await dispose()
        }
      }

      // Client/Server round-trip outcomes (tested in MoonBit over BOTH HTTP-NDJSON and Socket-NDJSON duplex)
      const clientOutcomes = [
        ["unary_add", "Add", { a: 7, b: 8 }, [], { ok: 15 }],
        ["unary_div_ok", "Divide", { a: 20, b: 4 }, [], { ok: 5 }],
        ["unary_div_err", "Divide", { a: 20, b: 0 }, [], { err: "div_by_zero" }],
        ["stream_range_3", "Range", { n: 3 }, [], { ok: [1, 2, 3] }],
        ["stream_range_0", "Range", { n: 0 }, [], { ok: [] }],
        ["stream_range_err", "Range", { n: -1 }, [], { chunks: [1, 2], err: "neg_range" }],
        ["mw_secret_missing", "Secret", {}, [], { err: "unauthorized" }],
        ["mw_secret_apikey", "Secret", {}, [["x-api-key", "s3cr3t"]], { ok: "ok:s3cr3t" }],
        ["mw_secret_bearer", "Secret", {}, [["authorization", "Bearer tok-1"]], { ok: "ok:bearer" }],
      ]
      for (const transport of ["http_ndjson", "socket_ndjson"]) {
        for (const [name, tag, payload, headers, expected] of clientOutcomes) {
          out.push({
            id: `protocol/client/${transport}/${name}`,
            op: "protocolClient",
            tags: [],
            in: { transport, tag, payload, headers },
            out: expected,
          })
        }
      }
    }


    // ---- OpenRpc.fromRpcGroup: OpenRPC 1.3.2 documents (live Effect 4.2.0)
    // Each case describes a group declaratively (schemas, annotations, info,
    // servers); the MoonBit replay builds the same group with @Schema and
    // compares OpenRpc::from_group(...).to_json(). A thrown generation error is
    // recorded as {raised: true}.
    {
      const OpenRpc = await load("rpc/OpenRpc")
      const RpcMw = await load("rpc/RpcMiddleware")
      const RpcGroup = await load("rpc/RpcGroup")
      const refs = new Map()
      const sch = (d) => {
        if (typeof d === "string") {
          switch (d) {
            case "string": return Schema.String
            case "number": return Schema.Number
            case "int": return Schema.Int
            case "boolean": return Schema.Boolean
            case "null": return Schema.Null
            case "void": return Schema.Void
            case "never": return Schema.Never
            case "json": return Schema.Json
            default: throw new Error("bad schema " + d)
          }
        }
        if ("struct" in d) {
          const fields = {}
          for (const [name, s, opt] of d.struct) {
            fields[name] = opt === "optional" ? Schema.optionalKey(sch(s)) : opt === "optionalOrNull" ? Schema.optional(sch(s)) : sch(s)
          }
          return Schema.Struct(fields)
        }
        if ("tuple" in d) return Schema.Tuple(d.tuple.map(sch))
        if ("array" in d) return Schema.Array(sch(d.array))
        if ("literal" in d) return Schema.Literal(d.literal)
        if ("literals" in d) return Schema.Literals(d.literals)
        if ("nullable" in d) return Schema.NullOr(sch(d.nullable))
        if ("union" in d) return Schema.Union(d.union.map(sch))
        if ("record" in d) return Schema.Record(Schema.String, sch(d.record))
        if ("tagged" in d) {
          const fields = { _tag: Schema.tag(d.tagged) }
          for (const [name, s, opt] of d.fields ?? []) {
            fields[name] = opt === "optional" ? Schema.optionalKey(sch(s)) : sch(s)
          }
          return Schema.Struct(fields)
        }
        if ("annotate" in d) {
          const a = {}
          if (d.title !== undefined) a.title = d.title
          if (d.description !== undefined) a.description = d.description
          return sch(d.annotate).annotate(a)
        }
        if ("minLength" in d) return sch(d.minLength).check(Schema.isMinLength(d.n))
        if ("greaterThan" in d) return sch(d.greaterThan).check(Schema.isGreaterThan(d.n))
        if ("identifier" in d) return sch(d.identifier).annotate({ identifier: d.id })
        if ("ref" in d) return refs.get(d.ref)
        if ("suspend" in d) {
          return Schema.suspend(() => refs.get(d.suspend))
        }
        if ("define" in d) {
          const s = sch(d.define).annotate({ identifier: d.name })
          refs.set(d.name, s)
          return s
        }
        throw new Error("bad schema " + JSON.stringify(d))
      }
      const ann = (a) => {
        const o = {}
        for (const k of ["summary", "description", "tags", "examples", "deprecated", "externalDocs", "errors"]) {
          if (a[k] !== undefined) o[k] = a[k]
        }
        return OpenRpc.annotations(o)
      }
      const buildGroup = (input) => {
        refs.clear()
        const rpcs = []
        for (const r of input.rpcs) {
          const opts = { payload: sch(r.payload ?? "void"), success: sch(r.success ?? "void") }
          if (r.error !== undefined) opts.error = sch(r.error)
          if (r.stream) opts.stream = true
          let rpc = Rpc.make(r.tag, opts)
          if (r.prefix !== undefined) rpc = rpc.prefix(r.prefix)
          if (r.annot !== undefined) rpc = rpc.annotateMerge(ann(r.annot))
          for (const mw of r.middlewares ?? []) {
            class Mw extends RpcMw.Service()(mw.name, { failure: sch(mw.failure) }) {}
            rpc = rpc.middleware(Mw)
          }
          rpcs.push(rpc)
        }
        let g = RpcGroup.make(...rpcs)
        if (input.groupPrefix !== undefined) g = g.prefix(input.groupPrefix)
        if (input.groupAnnot !== undefined) g = g.annotateMerge(ann(input.groupAnnot))
        if (input.groupAnnotRpcs !== undefined) g = g.annotateRpcsMerge(ann(input.groupAnnotRpcs))
        return g
      }
      const openRpc = (id, input) => {
        let o
        try {
          o = clean(OpenRpc.fromRpcGroup(buildGroup(input), { info: input.info, ...(input.servers === undefined ? {} : { servers: input.servers }) }))
        } catch (e) {
          o = { raised: true }
        }
        out.push({ id: "openRpc/" + id, op: "openRpc", tags: [], in: input, out: o })
      }
      const info = { title: "Oracle RPC", version: "1.0.0" }
      openRpc("empty", { info, rpcs: [] })
      openRpc("info/full", { info: { title: "Full", version: "2.1", description: "desc", termsOfService: "https://example.com/tos", contact: { name: "Team", url: "https://example.com", email: "team@example.com" }, license: { name: "MIT", url: "https://opensource.org/licenses/MIT" } }, rpcs: [] })
      openRpc("servers", { info, servers: [{ name: "prod", url: "https://api.example.com/rpc", summary: "Production" }, { name: "dev", url: "http://localhost:3000/rpc", description: "Local" }], rpcs: [{ tag: "Ping", payload: { struct: [] }, success: "string" }] })
      openRpc("servers/empty", { info, servers: [], rpcs: [] })
      openRpc("voidPayload", { info, rpcs: [{ tag: "NoArgs" }, { tag: "VoidSuccess", payload: { struct: [["a", "number"]] } }] })
      openRpc("struct/optionalFirst", { info, rpcs: [{ tag: "S", payload: { struct: [["opt", "string", "optional"], ["req", "number"], ["opt2", "boolean", "optional"], ["req2", "string"]] }, success: "boolean" }] })
      openRpc("struct/optionalOrNull", { info, rpcs: [{ tag: "S", payload: { struct: [["a", "string", "optionalOrNull"], ["b", "number"]] }, success: "null" }] })
      openRpc("struct/empty", { info, rpcs: [{ tag: "Empty", payload: { struct: [] }, success: "string" }] })
      openRpc("struct/nested", { info, rpcs: [{ tag: "N", payload: { struct: [["inner", { struct: [["x", "number"], ["y", { array: "string" }]] }], ["list", { array: { struct: [["k", "string"]] } }]] }, success: { record: "number" } }] })
      openRpc("tuple/two", { info, rpcs: [{ tag: "T", payload: { tuple: ["string", "number"] }, success: "number" }] })
      openRpc("tuple/one", { info, rpcs: [{ tag: "T1", payload: { tuple: ["boolean"] }, success: "string" }] })
      openRpc("tuple/three", { info, rpcs: [{ tag: "T3", payload: { tuple: ["string", { array: "number" }, "null"] }, success: { tuple: ["number", "number"] } }] })
      openRpc("scalarPayload", { info, rpcs: [{ tag: "Scalar", payload: "string", success: "string" }] })
      openRpc("arrayPayload", { info, rpcs: [{ tag: "Arr", payload: { array: "string" }, success: "string" }] })
      openRpc("union/structs", { info, rpcs: [{ tag: "U", payload: { union: [{ struct: [["a", "string"]] }, { struct: [["b", "number"]] }] }, success: "string" }] })
      openRpc("union/structAndTuple", { info, rpcs: [{ tag: "U2", payload: { union: [{ struct: [["a", "string"]] }, { tuple: ["number"] }] }, success: "string" }] })
      openRpc("record/payload", { info, rpcs: [{ tag: "Rec", payload: { record: "number" }, success: "string" }] })
      openRpc("annotated/fields", { info, rpcs: [{ tag: "Ann", payload: { struct: [["id", { annotate: "string", title: "User ID", description: "The id" }], ["n", { annotate: "boolean", description: "count" }]] }, success: { annotate: "string", title: "Greeting" } }] })
      openRpc("checks", { info, rpcs: [{ tag: "Chk", payload: { struct: [["s", { minLength: "string", n: 2 }], ["n", { greaterThan: "number", n: 0 }]] }, success: { literals: ["a", "b"] } }] })
      openRpc("literals/nullable", { info, rpcs: [{ tag: "L", payload: { struct: [["k", { literal: "x" }], ["m", { nullable: "number" }], ["u", { union: ["string", "number"] }]] }, success: { nullable: "string" } }] })
      openRpc("recursive", { info, rpcs: [{ tag: "Tree", payload: { tuple: ["string", "number"] }, success: { struct: [["root", { define: { struct: [["label", "string"], ["children", { array: { suspend: "TreeNode" } }]] }, name: "TreeNode" }]] } }] })
      openRpc("identifier/shared", { info, rpcs: [{ tag: "A", payload: { struct: [["p", { define: { struct: [["x", "number"]] }, name: "Point" }]] }, success: { struct: [["out", { ref: "Point" }]] } }, { tag: "B", payload: { struct: [["q", { ref: "Point" }]] }, success: "void" }] })
      openRpc("stream/basic", { info, rpcs: [{ tag: "St", payload: { struct: [["n", "number"]] }, success: "number", stream: true }] })
      openRpc("stream/error", { info, rpcs: [{ tag: "StE", payload: { struct: [] }, success: "string", error: "string", stream: true }] })
      openRpc("stream/voidPayload", { info, rpcs: [{ tag: "StV", success: { struct: [["v", "number"]] }, stream: true }] })
      openRpc("errors/literalCodeMessage", { info, rpcs: [{ tag: "E1", payload: { struct: [] }, success: "string", error: { tagged: "NotFound", fields: [["code", { literal: 404 }], ["message", { literal: "not found" }]] } }] })
      openRpc("errors/noCode", { info, rpcs: [{ tag: "E2", payload: { struct: [] }, success: "string", error: { tagged: "Bad", fields: [["message", { literal: "bad input" }]] } }] })
      openRpc("errors/optionalCode", { info, rpcs: [{ tag: "E3", payload: { struct: [] }, success: "string", error: { tagged: "Maybe", fields: [["code", { literal: 7 }, "optional"], ["message", { literal: "maybe" }]] } }] })
      openRpc("errors/union", { info, rpcs: [{ tag: "E4", payload: { struct: [] }, success: "string", error: { union: [{ tagged: "A", fields: [["code", { literal: 1 }], ["message", { literal: "a" }]] }, { tagged: "B", fields: [["code", { literals: [2, 3] }], ["message", { literal: "b" }]] }, { tagged: "C", fields: [["message", "string"]] }] } }] })
      openRpc("errors/stringCode", { info, rpcs: [{ tag: "E5", payload: { struct: [] }, success: "string", error: { struct: [["code", { literal: "17" }], ["message", { literal: "seventeen" }]] } }] })
      openRpc("errors/nonLiteralMessage", { info, rpcs: [{ tag: "E6", payload: { struct: [] }, success: "string", error: { struct: [["code", "number"], ["message", "string"]] } }] })
      openRpc("errors/annotationOverride", { info, rpcs: [{ tag: "E7", payload: { struct: [] }, success: "string", error: { tagged: "X", fields: [["code", { literal: 5 }], ["message", { literal: "x" }]] }, annot: { errors: [{ code: -32001, message: "custom", data: { hint: 1 } }] } }] })
      openRpc("annot/method", { info, rpcs: [{ tag: "M", payload: { struct: [["a", "number"]] }, success: "string", annot: { summary: "Sum", description: "Adds", tags: [{ name: "math", summary: "Math ops" }], examples: [{ name: "ex", params: [{ name: "a", value: 1 }], result: { name: "r", value: "1" } }], deprecated: true, externalDocs: { url: "https://example.com/docs", description: "Docs" } } }] })
      openRpc("annot/groupDefaults", { info, groupAnnot: { summary: "Group summary", deprecated: true, tags: [{ name: "legacy" }], description: "Group desc" }, rpcs: [{ tag: "G1", payload: { struct: [] }, success: "string" }, { tag: "G2", payload: { struct: [] }, success: "string", annot: { deprecated: false, tags: [], summary: "Own" } }, { tag: "G3", payload: { struct: [] }, success: "string", annot: { description: "Own desc" } }] })
      openRpc("annot/groupAnnotRpcs", { info, groupAnnotRpcs: { summary: "Per rpc", tags: [{ name: "all", description: "every" }] }, rpcs: [{ tag: "R1", payload: { struct: [] }, success: "string" }, { tag: "R2", payload: { struct: [] }, success: "string", annot: { summary: "Override" } }] })
      openRpc("annot/emptyErrors", { info, groupAnnot: { errors: [{ code: 1, message: "g" }] }, rpcs: [{ tag: "EE", payload: { struct: [] }, success: "string", error: { tagged: "X", fields: [["code", { literal: 5 }], ["message", { literal: "x" }]] }, annot: { errors: [] } }] })
      openRpc("prefix/rpc", { info, rpcs: [{ tag: "Get", prefix: "users.", payload: { struct: [["id", "string"]] }, success: "string" }, { tag: "Plain", payload: { struct: [] }, success: "void" }] })
      openRpc("prefix/group", { info, groupPrefix: "v1/", rpcs: [{ tag: "Get", prefix: "users.", payload: { struct: [["id", "string"]] }, success: "string" }, { tag: "Plain", payload: { struct: [] }, success: "void" }] })
      openRpc("middleware/error", { info, rpcs: [{ tag: "Auth", payload: { struct: [] }, success: "string", middlewares: [{ name: "AuthMw", failure: { tagged: "Unauthorized", fields: [["code", { literal: 401 }], ["message", { literal: "unauthorized" }]] } }] }] })
      openRpc("middleware/errorUnion", { info, rpcs: [{ tag: "Auth2", payload: { struct: [] }, success: "string", error: { tagged: "NF", fields: [["code", { literal: 404 }], ["message", { literal: "nf" }]] }, middlewares: [{ name: "AuthMw2", failure: { tagged: "Forbidden", fields: [["code", { literal: 403 }], ["message", { literal: "forbidden" }]] } }] }] })
      openRpc("middleware/stream", { info, rpcs: [{ tag: "AuthS", payload: { struct: [] }, success: "number", stream: true, middlewares: [{ name: "AuthMw3", failure: "string" }] }] })
    }


    // ---- Wave 25: deeper wire coverage ---------------------------------------
    {
      // json decode of raw documents.
      const w25jsonRaw = [
        ["null", "null"], ["true", "true"], ["false", "false"], ["string", '"s"'], ["number", "-1.5e3"],
        ["object", '{"a":{"b":[1,{"c":null}]}}'], ["unicodeEscape", '{"s":"\\u00e9\\ud83d\\ude00"}'],
        ["escapedQuote", '{"s":"a\\"b\\\\c"}'], ["trailingComma", '{"a":1,}'], ["singleQuotes", "{'a':1}"],
        ["empty", ""], ["wsOnly", "   \n\t"], ["nestedArrays", "[[],[[]],{}]"], ["bom", '\uFEFF{"a":1}'],
        ["unterminatedString", '{"a":"x'], ["request", '{"_tag":"Request","id":"1","tag":"Add","payload":{"a":1},"headers":[]}'],
        ["exit", '{"_tag":"Exit","requestId":"1","exit":{"_tag":"Success","value":{"x":[1,2]}}}'],
        ["mixedBatch", '[{"_tag":"Request","id":"1","tag":"A","payload":null,"headers":[]},{"_tag":"Ack","requestId":"1"},{"_tag":"Ping"}]'],
        ["batchWithScalar", '[1,{"_tag":"Ping"}]'], ["crlfWrapped", '\r\n{"_tag":"Eof"}\r\n'],
        ["dupKeys", '{"a":1,"a":2}'], ["negZero", '{"n":-0}'],
        ["tabSeparated", '{"a":\t1}'], ["comment", '// c\n{"a":1}'], ["nan", "NaN"], ["trailing", '{"a":1} {"b":2}']
      ]
      for (const [n, s] of w25jsonRaw) add("json/decode/raw/w25/" + n, { fmt: "json", steps: [{ dec: s, side: "raw" }] })
      for (const fmt of ["json", "ndjson"]) {
        for (const [n, s, side] of [
          ["ack", '{"_tag":"Ack","requestId":"7"}', "client"],
          ["interrupt", '{"_tag":"Interrupt","requestId":7}', "client"],
          ["eof", '{"_tag":"Eof"}', "client"],
          ["ping", '{"_tag":"Ping"}', "client"],
          ["request/headersObj", '{"_tag":"Request","id":"1","tag":"A","payload":1,"headers":{"a":"b"}}', "raw"],
          ["request/noHeaders", '{"_tag":"Request","id":"1","tag":"A","payload":1}', "raw"],
          ["request/noPayload", '{"_tag":"Request","id":"1","tag":"A","headers":[]}', "raw"],
          ["request/numericStringId", '{"_tag":"Request","id":"007","tag":"A","payload":1,"headers":[]}', "client"],
          ["request/extra", '{"_tag":"Request","id":"1","tag":"A","payload":1,"headers":[],"zzz":true}', "raw"],
          ["request/discardFalse", '{"_tag":"Request","id":"1","tag":"A","payload":1,"headers":[],"discard":false}', "raw"],
          ["request/tracePartial", '{"_tag":"Request","id":"1","tag":"A","payload":1,"headers":[],"traceId":"t"}', "client"],
          ["unknownTag", '{"_tag":"Nope"}', "raw"],
          ["arrayOfClient", '[{"_tag":"Ping"},{"_tag":"Eof"}]', "raw"],
          ["pong", '{"_tag":"Pong"}', "server"],
          ["chunk/empty", '{"_tag":"Chunk","requestId":"1","values":[]}', "server"],
          ["chunk/nested", '{"_tag":"Chunk","requestId":1,"values":[[1,[2]],{"a":null}]}', "server"],
          ["exit/failureEmpty", '{"_tag":"Exit","requestId":"1","exit":{"_tag":"Failure","cause":[]}}', "server"],
          ["exit/interruptNull", '{"_tag":"Exit","requestId":"1","exit":{"_tag":"Failure","cause":[{"_tag":"Interrupt","fiberId":null}]}}', "server"],
          ["exit/dieNull", '{"_tag":"Exit","requestId":"1","exit":{"_tag":"Failure","cause":[{"_tag":"Die","defect":null}]}}', "server"],
          ["exit/missing", '{"_tag":"Exit","requestId":"1"}', "raw"],
          ["defect/null", '{"_tag":"Defect","defect":null}', "server"],
          ["defect/array", '{"_tag":"Defect","defect":[1,"x"]}', "server"],
          ["unknownTagServer", '{"_tag":"Nope"}', "raw"],
          ["arrayOfServer", '[{"_tag":"Pong"},{"_tag":"Defect","defect":"d"}]', "raw"]
        ]) {
          const text = fmt === "ndjson" ? s + "\n" : s
          add(fmt + "/decode/" + side + "/w25/" + n, { fmt, steps: [{ dec: text, side }] })
        }
      }
      // Client/server messages with more payloads and header shapes.
      const w25Payloads = [
        ["negZero", -0], ["maxSafe", 9007199254740991], ["minSafe", -9007199254740991], ["tiny", 5e-324],
        ["surrogatePair", "\ud83d\ude00\ud83d\udca9"], ["lone?", "tab\there"], ["slash", "a/b<\/script>"],
        ["lineSeps", "a\u2028b\u2029c"], ["deep", { a: { b: { c: { d: { e: [[[[[1]]]]] } } } } }],
        ["keysOrder", { z: 1, a: 2, "10": 3, "2": 4, "": 5 }], ["bools", [true, false, null]],
        ["unicodeKeys", { "ключ": "значение", "🔑": 1 }]
      ]
      for (const fmt of ["json", "ndjson", "jsonRpc", "ndJsonRpc"]) {
        for (const [n, p] of w25Payloads) {
          const m = req(11, "Echo", p)
          add(fmt + "/client/w25/payload/" + n, { fmt, steps: [{ enc: m, side: "client" }] })
          const text = service(fmt).makeUnsafe().encode(m)
          add(fmt + "/decode/client/w25/rt/payload/" + n, { fmt, steps: [{ dec: text, side: "client" }] })
        }
        for (const [n, m] of [
          ["headers/empty", req(12, "H", null, { headers: [] })],
          ["headers/unicode", req(13, "H", null, { headers: [["x-name", "héllo ☃"], ["x-empty", ""]] })],
          ["headers/dup", req(14, "H", null, { headers: [["a", "1"], ["a", "2"]] })],
          ["headers/many", req(15, "H", { q: [1] }, { headers: [["a", "1"], ["b", "2"], ["c", "3"], ["d", "4"]] })],
          ["trace/emptyIds", req(16, "T", null, { trace: ["", "", false] })],
          ["discard/headers", req(17, "D", "x", { discard: true, headers: [["k", "v"]] })],
          ["tag/unicode", req(18, "用户.获取 😀", { id: "ü" })],
          ["tag/empty", req(19, "", null)]
        ]) add(fmt + "/client/w25/" + n, { fmt, steps: [{ enc: m, side: "client" }] })
        for (const [n, m] of [
          ["exit/success/array", { _tag: "Exit", requestId: 21, exit: exitCodec(Exit.succeed([1, "two", null, { a: true }])) }],
          ["exit/success/bool", { _tag: "Exit", requestId: 22, exit: exitCodec(Exit.succeed(false)) }],
          ["exit/fail/array", { _tag: "Exit", requestId: 23, exit: exitCodec(Exit.fail([{ _tag: "E", code: 1 }, "x"])) }],
          ["exit/fail/null", { _tag: "Exit", requestId: 24, exit: exitCodec(Exit.fail(null)) }],
          ["exit/die/number", { _tag: "Exit", requestId: 25, exit: exitCodec(Exit.die(42)) }],
          ["exit/die/null", { _tag: "Exit", requestId: 26, exit: exitCodec(Exit.die(null)) }],
          ["exit/interrupt/zero", { _tag: "Exit", requestId: 27, exit: exitCodec(Exit.interrupt(0)) }],
          ["exit/fail+fail", { _tag: "Exit", requestId: 28, exit: { _tag: "Failure", cause: [{ _tag: "Fail", error: "a" }, { _tag: "Fail", error: "b" }] } }],
          ["exit/interrupt+die+fail", { _tag: "Exit", requestId: "s29", exit: { _tag: "Failure", cause: [{ _tag: "Interrupt", fiberId: null }, { _tag: "Die", defect: "d" }, { _tag: "Fail", error: { code: 1 } }] } }],
          ["chunk/empty", { _tag: "Chunk", requestId: 30, values: [] }],
          ["chunk/nested", { _tag: "Chunk", requestId: "c31", values: [[], {}, "", 0, false] }],
          ["defect/null", { _tag: "Defect", defect: null }],
          ["defect/number", { _tag: "Defect", defect: 404 }],
          ["defect/array", { _tag: "Defect", defect: ["a", { b: 1 }] }]
        ]) {
          add(fmt + "/server/w25/" + n, { fmt, steps: [{ enc: m, side: "server" }] })
          const text = service(fmt).makeUnsafe().encode(m)
          add(fmt + "/decode/server/w25/rt/" + n, { fmt, steps: [{ dec: text, side: "server" }] })
        }
        const srvBatch = [
          { _tag: "Chunk", requestId: 1, values: [1, 2] },
          { _tag: "Exit", requestId: 1, exit: exitCodec(Exit.succeed("done")) },
          { _tag: "Exit", requestId: 2, exit: exitCodec(Exit.interrupt()) },
          { _tag: "Defect", defect: "d" }, { _tag: "Pong" }
        ]
        add(fmt + "/batch/server/w25/five", { fmt, steps: [{ encMany: srvBatch, side: "server" }] })
        add(fmt + "/batch/client/w25/five", { fmt, steps: [{ encMany: [req(1, "A", 1), req(2, "B", 2, { discard: true }), { _tag: "Ack", requestId: 1 }, { _tag: "Interrupt", requestId: 2 }, { _tag: "Ping" }], side: "client" }] })
      }
      // NDJSON framing edge cases.
      const w25nd = [
        ["cr-only", [raw('{"a":1}\r{"b":2}\r')]],
        ["cr-at-split", [raw('{"a":1}\r'), raw('\n{"b":2}\n')]],
        ["crlf-split", [raw('{"a":1}\r'), raw('\n')]],
        ["unicode-split-char", [raw('{"s":"é'), raw('☃"}\n')]],
        ["bom-line", [raw('\uFEFF{"a":1}\n')]],
        ["tabs-and-spaces", [raw('\t{"a":1}\t\n \n')]],
        ["many-lines", [raw(Array.from({ length: 12 }, (_, i) => JSON.stringify({ i })).join("\n") + "\n")]],
        ["invalid-middle-recover", [raw('{"a":1}\n{\n{"b":2}\n'), raw("x\n")]],
        ["invalid-on-error-twice", [raw("bad\n"), raw("worse\n"), raw('{"ok":1}\n')], { onDecodeError: true }],
        ["truncated-then-invalid", [raw('{"a":'), raw("\n"), raw('{"b":2}\n')]],
        ["nested-json-line", [raw('{"a":{"b":{"c":[1,2,{"d":"\\n"}]}}}\n')]],
        ["escaped-newline-in-string", [raw('{"s":"a\\nb"}\n{"t":2}\n')]],
        ["array-lines", [raw('[1,2]\n[[3]]\n')]],
        ["number-lines-split", [raw("12"), raw("3\n45"), raw("6\n")]],
        ["empty-string-steps", [raw(""), raw('{"a":1}\n'), raw("")]],
        ["trailing-partial-after-lines", [raw('{"a":1}\n{"b":'), raw('"x"}')]],
        ["server-partial-exit", [{ dec: '{"_tag":"Exit","requestId":"1","exit":{"_tag":"Success"', side: "server" }, { dec: ',"value":1}}\n', side: "server" }]],
        ["client-crlf-messages", [{ dec: '{"_tag":"Ping"}\r\n{"_tag":"Ack","requestId":"1"}\r\n', side: "client" }]],
        ["bytes-invalid-utf8", [{ decBytes: [0x7b, 0x22, 0x73, 0x22, 0x3a, 0x22, 0xff, 0x22, 0x7d, 0x0a], side: "raw" }]],
        ["bytes-crlf-split", [{ decBytes: enc('{"a":1}\r'), side: "raw" }, { decBytes: enc('\n{"b":2}\r\n'), side: "raw" }]],
        ["bytes-multibyte-split-emoji", [{ decBytes: enc('{"s":"😀"}').slice(0, 7).concat([0x0a]), side: "raw" }]]
      ]
      for (const [n, steps, opts] of w25nd) nd("w25/" + n, steps, opts)
      for (const limit of [1, 4, 16, 64]) {
        for (const [n, steps] of [
          ["exact", [raw("1".repeat(limit) + "\n")]],
          ["over", [raw("1".repeat(limit + 1) + "\n")]],
          ["tail-exact", [raw("1".repeat(limit))]],
          ["tail-over", [raw("1".repeat(limit + 1))]],
          ["chunks", [raw("1".repeat(Math.ceil(limit / 2))), raw("1".repeat(limit))]],
          ["lines-then-over", [raw("1\n2\n" + "3".repeat(limit + 1) + "\n4\n")]]
        ]) nd("w25/limit" + limit + "-" + n, steps, { maxBufferSize: limit })
      }
      nd("w25/limit-onError", [raw('{"a":123456}\n')], { maxBufferSize: 8, onDecodeError: true })
      // JSON-RPC variants (jsonRpc and ndJsonRpc).
      const w25jr = [
        ["req/negativeId", [C('{"jsonrpc":"2.0","id":-5,"method":"m"}'), exitOf(-5, ok("neg"))]],
        ["req/emptyStringId", [C('{"jsonrpc":"2.0","id":"","method":"m"}'), exitOf("", ok(null))]],
        ["req/noMethod", [C('{"jsonrpc":"2.0","id":1}')]],
        ["req/noVersion", [C('{"id":1,"method":"m"}')]],
        ["req/wrongVersion", [C('{"jsonrpc":"1.0","id":1,"method":"m"}')]],
        ["req/paramsScalar", [C('{"jsonrpc":"2.0","id":1,"method":"m","params":5}')]],
        ["req/paramsString", [C('{"jsonrpc":"2.0","id":1,"method":"m","params":"s"}')]],
        ["req/paramsNested", [C('{"jsonrpc":"2.0","id":1,"method":"m","params":{"a":[1,{"b":null}]}}')]],
        ["req/traceHeaders", [C('{"jsonrpc":"2.0","id":4,"method":"m","params":{},"headers":[["a","1"]],"traceId":"t1","spanId":"s1","sampled":true}')]],
        ["req/discardFalse", [C('{"jsonrpc":"2.0","id":5,"method":"m","discard":false}')]],
        ["req/unicodeMethod", [C('{"jsonrpc":"2.0","id":6,"method":"用户.获取","params":["☃"]}')]],
        ["req/notificationNullParams", [C('{"jsonrpc":"2.0","method":"n","params":null}')]],
        ["req/reservedMethod", [C('{"jsonrpc":"2.0","id":1,"method":"rpc.internal"}')]],
        ["req/effectPrefixUnknown", [C('{"jsonrpc":"2.0","id":1,"method":"@effect/rpc/"}')]],
        ["control/Ping/params", [C('{"jsonrpc":"2.0","method":"@effect/rpc/Ping","params":{}}')]],
        ["control/Pong/client", [C('{"jsonrpc":"2.0","method":"@effect/rpc/Pong"}')]],
        ["resp/resultObject", [S('{"jsonrpc":"2.0","id":1,"result":{"nested":{"x":[1,2]}}}')]],
        ["resp/resultFalse", [S('{"jsonrpc":"2.0","id":1,"result":false}')]],
        ["resp/resultZero", [S('{"jsonrpc":"2.0","id":1,"result":0}')]],
        ["resp/errorNoMessage", [S('{"jsonrpc":"2.0","id":2,"error":{"code":-32600}}')]],
        ["resp/errorNoCode", [S('{"jsonrpc":"2.0","id":2,"error":{"message":"m"}}')]],
        ["resp/errorString", [S('{"jsonrpc":"2.0","id":2,"error":"boom"}')]],
        ["resp/errorDataNull", [S('{"jsonrpc":"2.0","id":2,"error":{"code":1,"message":"m","data":null}}')]],
        ["resp/causeDieOnly", [S('{"jsonrpc":"2.0","id":3,"error":{"_tag":"Cause","code":0,"message":"x","data":[{"_tag":"Die","defect":{"name":"Error","message":"d"}}]}}')]],
        ["resp/causeEmpty", [S('{"jsonrpc":"2.0","id":3,"error":{"_tag":"Cause","code":0,"message":"x","data":[]}}')]],
        ["resp/defectObject", [S('{"jsonrpc":"2.0","id":1,"error":{"_tag":"Defect","code":1,"message":"A defect occurred","data":{"k":1}}}')]],
        ["resp/chunkEmpty", [S('{"jsonrpc":"2.0","chunk":true,"id":4,"result":[]}')]],
        ["resp/nullIdResult", [S('{"jsonrpc":"2.0","id":null,"result":1}')]],
        ["resp/batchEmpty", [S('[]')]],
        ["resp/batchMixed", [S('[{"jsonrpc":"2.0","chunk":true,"id":1,"result":[1]},{"jsonrpc":"2.0","id":1,"result":2},{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}]')]],
        ["batch/three", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"},{"jsonrpc":"2.0","id":3,"method":"c"}]'), exitOf(3, ok(3)), exitOf(1, ok(1)), exitOf(2, ok(2))]],
        ["batch/withFailure", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'), exitOf(1, { _tag: "Failure", cause: [{ _tag: "Fail", error: { code: 1, message: "one" } }] }), exitOf(2, { _tag: "Failure", cause: [{ _tag: "Die", defect: "d" }] })]],
        ["batch/withInterrupt", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'), exitOf(2, { _tag: "Failure", cause: [{ _tag: "Interrupt", fiberId: null }] }), exitOf(1, ok(1))]],
        ["batch/junkOnly", [C('[1,2]')]],
        ["batch/nested", [C('[[{"jsonrpc":"2.0","id":1,"method":"a"}]]')]],
        ["batch/notificationsAndControl", [C('[{"jsonrpc":"2.0","method":"n"},{"jsonrpc":"2.0","method":"@effect/rpc/Ping"},{"jsonrpc":"2.0","id":1,"method":"a"}]'), exitOf(1, ok(1))]],
        ["batch/duplicateIds", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":1,"method":"b"}]'), exitOf(1, ok(1))]],
        ["batch/thenSingle", [C('[{"jsonrpc":"2.0","id":1,"method":"a"},{"jsonrpc":"2.0","id":2,"method":"b"}]'), C('{"jsonrpc":"2.0","id":3,"method":"c"}'), exitOf(3, ok(3)), exitOf(2, ok(2)), exitOf(1, ok(1))]],
        ["encMany/client", [{ encMany: [req(1, "a", null), { _tag: "Ping" }], side: "client" }]],
        ["exit/afterNothing", [exitOf(1, ok(1)), { enc: { _tag: "Chunk", requestId: 1, values: [1] }, side: "server" }, { enc: { _tag: "Pong" }, side: "server" }]],
        ["exit/defectEncode", [exitOf(1, exitCodec(Exit.die(new Error("boom"))))]],
        ["exit/interruptEncode", [exitOf("i", exitCodec(Exit.interrupt(4)))]]
      ]
      for (const [n, steps] of w25jr) jr("w25/" + n, steps)
      for (const onDecodeError of [false, true]) {
        const o = onDecodeError ? { onDecodeError: true } : undefined
        const sfx = onDecodeError ? "/onError" : ""
        jr("w25/bad/null" + sfx, [C("null")], o)
        jr("w25/bad/string" + sfx, [C('"str"')], o)
        jr("w25/bad/nestedArray" + sfx, [C("[[]]")], o)
        jr("w25/bad/trailing" + sfx, [C('{"jsonrpc":"2.0","id":1,"method":"a"} x')], o)
        jr("w25/bad/thenGood" + sfx, [C("{}"), C('{"jsonrpc":"2.0","id":1,"method":"a"}')], o)
      }
      ndr("w25/crlf", [C('{"jsonrpc":"2.0","id":1,"method":"a"}\r\n{"jsonrpc":"2.0","method":"@effect/rpc/Ping"}\r\n')])
      ndr("w25/blankLines", [C('\n\n{"jsonrpc":"2.0","id":1,"method":"a"}\n')])
      ndr("w25/byteSplit", [{ decBytes: enc('{"jsonrpc":"2.0","id":1,"meth'), side: "client" }, { decBytes: enc('od":"a"}\n'), side: "client" }])
      ndr("w25/limitOk", [C('{"jsonrpc":"2.0"}\n')], { maxBufferSize: 64 })
      ndr("w25/limitOver", [C('{"jsonrpc":"2.0","id":1,"method":"' + "a".repeat(40) + '"}\n')], { maxBufferSize: 32 })
      ndr("w25/invalidRecover", [C('nope\n{"jsonrpc":"2.0","id":2,"method":"b"}\n')], { onDecodeError: true })
      // SchemaBinary variants.
      const w25binClient = [
        ["request/negativeId", req(-1, "Neg", hole(1))],
        ["request/emptyStringId", req("", "E", hole(""))],
        ["request/unicodeId", req("идентификатор", "U", hole(null))],
        ["request/largePayload", req(2, "Big", hole({ s: "x".repeat(300), xs: Array.from({ length: 50 }, (_, i) => i) }))],
        ["request/nestedPayload", req(3, "Nest", hole({ a: { b: { c: [1, [2, [3]]] } } }))],
        ["request/headersMany", req(4, "H", hole(null), { headers: [["a", "1"], ["b", "2"], ["c", "3"]] })],
        ["request/headersUnicode", req(5, "H", hole(null), { headers: [["x-u", "☃ 😀"]] })],
        ["request/traceDiscard", req(6, "T", hole(true), { trace: ["aa", "bb", false], discard: true })],
        ["request/boolPayload", req(7, "B", hole(false))],
        ["ack/bigId", { _tag: "Ack", requestId: 9007199254740991 }],
        ["interrupt/string", { _tag: "Interrupt", requestId: "int" }],
        ["interrupt/negative", { _tag: "Interrupt", requestId: -7 }]
      ]
      const w25binServer = [
        ["exit/failure", { _tag: "Exit", requestId: 3, exit: hole({ _tag: "Failure", cause: [{ _tag: "Fail", error: { code: 1, message: "m" } }] }) }],
        ["exit/interrupt", { _tag: "Exit", requestId: "i", exit: hole({ _tag: "Failure", cause: [{ _tag: "Interrupt", fiberId: null }] }) }],
        ["exit/negativeId", { _tag: "Exit", requestId: -2, exit: hole({ _tag: "Success", value: null }) }],
        ["chunk/empty", { _tag: "Chunk", requestId: 4, values: [hole([])] }],
        ["chunk/stringId", { _tag: "Chunk", requestId: "c", values: [hole([{ a: "☃" }])] }],
        ["defect/null", { _tag: "Defect", defect: null }],
        ["defect/number", { _tag: "Defect", defect: 7 }],
        ["defect/array", { _tag: "Defect", defect: [1, "two"] }]
      ]
      for (const [n, m] of w25binClient) {
        bin("w25/encode/client/" + n, { steps: [{ enc: m, side: "client" }] })
        const h = effectBytes([m])
        bin("w25/decode/client/" + n, { steps: [{ decHex: h, side: "client" }] })
      }
      for (const [n, m] of w25binServer) {
        bin("w25/encode/server/" + n, { steps: [{ enc: m, side: "server" }] })
        const h = effectBytes([m])
        bin("w25/decode/server/" + n, { steps: [{ decHex: h, side: "server" }] })
      }
      bin("w25/encode/batch/mixed", { steps: [{ encMany: [...w25binServer.map((x) => x[1])], side: "server" }] })
      bin("w25/encode/batch/serverOne", { steps: [{ encMany: [w25binServer[0][1]], side: "server" }] })
      bin("w25/encode/empty/server", { steps: [{ encMany: [], side: "server" }] })
      // Single-side streams: client messages decoded by the client side (a
      // server), server messages decoded by the server side (a client).
      const w25clientHex = effectBytes(w25binClient.map((x) => x[1]))
      const w25serverHex = effectBytes(w25binServer.map((x) => x[1]))
      bin("w25/decode/clientStream", { steps: [{ decHex: w25clientHex, side: "client" }] })
      bin("w25/decode/serverStream", { steps: [{ decHex: w25serverHex, side: "server" }] })
      for (const cut of [2, 3, 7, 13, 25, 41, 64]) {
        bin("w25/decode/split" + cut, { steps: [{ decHex: w25clientHex.slice(0, cut * 2), side: "client" }, { decHex: w25clientHex.slice(cut * 2), side: "client" }] })
      }
      bin("w25/decode/threeWay", { steps: [10, 30, w25serverHex.length / 2].map((c, i, a) => ({ decHex: w25serverHex.slice((i ? a[i - 1] : 0) * 2, c * 2), side: "server" })) })
      bin("w25/decode/bytewiseClient", { steps: effectBytes([w25binClient[3][1]]).match(/../g).map((h) => ({ decHex: h, side: "client" })) })
      bin("w25/decode/truncatedTail", { steps: [{ decHex: w25clientHex + "0501", side: "client" }] })
      bin("w25/decode/truncatedTailThenRest", { steps: [{ decHex: w25clientHex.slice(0, 4), side: "client" }, { decHex: w25clientHex.slice(4), side: "client" }] })
      bin("w25/decode/empty", { steps: [{ decHex: "", side: "client" }] })
      bin("w25/decode/ff", { steps: [{ decHex: "ff", side: "server" }] })
      bin("w25/decode/lengthOverflow", { steps: [{ decHex: "ffff7f", side: "client" }] })
      for (const limit of [1, 8, 32, 128, 512]) {
        bin("w25/decode/maxFrameSize" + limit, { opts: { maxFrameSize: limit }, steps: [{ decHex: w25clientHex, side: "client" }] })
      }
      bin("w25/encode/fingerprint/batch", { opts: { fingerprintPayloads: true }, steps: [{ encMany: w25binClient.map((x) => x[1]), side: "client" }] })
    }


    return out
  }
}