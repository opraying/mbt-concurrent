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

    return out
  }
}