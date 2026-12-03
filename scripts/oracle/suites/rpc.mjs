// Rpc wire formats: RpcSerialization json, ndjson (incl. partial and byte
// chunks, buffer limits), jsonRpc / ndJsonRpc (control messages, batches,
// notifications, error mapping) and the SchemaBinary envelope, plus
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

    // ---- SchemaBinary envelope ----------------------------------------------
    for (const [name, m] of [["ping", cm["ping"]], ["eof", cm["eof"]], ["ack", cm["ack/id1"]], ["interrupt", cm["interrupt/id4"]], ["pong", sm["pong"]]]) {
      add(`schemaBinary/encode/${name}`, { fmt: "schemaBinary", steps: [{ enc: m, side: name === "pong" ? "server" : "client" }] }, ["schema-binary-envelope"])
    }
    add("schemaBinary/encode/batch", { fmt: "schemaBinary", steps: [{ encMany: [cm["ping"], cm["eof"]], side: "client" }] }, ["schema-binary-envelope"])
    add("schemaBinary/encode/empty", { fmt: "schemaBinary", steps: [{ encMany: [], side: "client" }] })

    // ---- RpcMessage.isTerminalResponse --------------------------------------
    for (const [name, m] of serverMsgs) {
      out.push({ id: `isTerminal/${name}`, op: "isTerminal", tags: [], in: m, out: RM.isTerminalResponse(m) })
    }
    // Content types and framing flags.
    for (const fmt of ["json", "ndjson", "jsonRpc", "ndJsonRpc", "schemaBinary"]) {
      const s = service(fmt)
      out.push({ id: `info/${fmt}`, op: "info", tags: [], in: { fmt }, out: { contentType: s.contentType, includesFraming: s.includesFraming } })
    }
    return out
  }
}
