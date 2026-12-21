// Differential oracle for @effect/sql-pg 4.2.0:
//   - PgProtocol frontend encoders & streaming backend makeParser
//   - PgTypes OIDs, arrayOidFor, binary encode & decode
//   - internal/sqlError classifySqlState
//   - PgAuth md5Password & SCRAM-SHA-256 (scramInit / scramContinue / scramFinish)
//   - PgClient.makeCompiler (PG dialect, identifiers, updateValues, PgJson)

import { existsSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { createHmac, pbkdf2Sync } from "node:crypto"

function findEffectNodeModules() {
  const here = dirname(fileURLToPath(import.meta.url))
  const root = resolve(here, "..", "..", "..")
  const candidates = [
    process.env.EFFECT_DIR ? dirname(resolve(process.env.EFFECT_DIR)) : null,
    join(root, "..", "mbt-effect", "node_modules"),
    join(root, "node_modules"),
  ].filter(Boolean)
  for (const c of candidates) {
    if (existsSync(join(c, "@effect", "sql-pg", "dist", "PgProtocol.js"))) {
      return c
    }
  }
  throw new Error("oracle sql_pg: @effect/sql-pg not found in node_modules")
}

const enc = new TextEncoder()
const dec = new TextDecoder()
const toHex = (u8) => Buffer.from(u8).toString("hex")
const fromHex = (hex) => new Uint8Array(Buffer.from(hex, "hex"))

function frameBackend(tagChar, payloadBytes) {
  const len = 4 + payloadBytes.length
  const out = new Uint8Array(1 + len)
  out[0] = tagChar.charCodeAt(0)
  new DataView(out.buffer).setInt32(1, len, false)
  out.set(payloadBytes, 5)
  return out
}

function concatBytes(parts) {
  let total = 0
  for (const p of parts) total += p.length
  const out = new Uint8Array(total)
  let off = 0
  for (const p of parts) { out.set(p, off); off += p.length }
  return out
}

function cstr(s) {
  const b = enc.encode(s)
  const out = new Uint8Array(b.length + 1)
  out.set(b)
  return out
}

function i32(n) {
  const out = new Uint8Array(4)
  new DataView(out.buffer).setInt32(0, n, false)
  return out
}

function i16(n) {
  const out = new Uint8Array(2)
  new DataView(out.buffer).setInt16(0, n, false)
  return out
}

function camelToSnake(s) {
  return s.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase()
}

function makeScramServer(password, clientNonce, serverNonceSuffix, saltBytes, iterations) {
  const serverNonce = clientNonce + serverNonceSuffix
  const saltB64 = Buffer.from(saltBytes).toString("base64")
  const serverFirst = "r=" + serverNonce + ",s=" + saltB64 + ",i=" + iterations
  const salted = pbkdf2Sync(Buffer.from(password, "utf8"), Buffer.from(saltBytes), iterations, 32, "sha256")
  const serverKey = createHmac("sha256", salted).update("Server Key").digest()
  const clientFirstBare = "n=,r=" + clientNonce
  const withoutProof = "c=biws,r=" + serverNonce
  const authMsg = clientFirstBare + "," + serverFirst + "," + withoutProof
  const serverSig = createHmac("sha256", serverKey).update(authMsg).digest("base64")
  return {
    serverFirst,
    serverFinal: "v=" + serverSig,
    wrongFinal: "v=" + Buffer.alloc(32, 0x42).toString("base64"),
  }
}

function normBackendMsg(m) {
  switch (m._tag) {
    case "AuthenticationOk":
    case "AuthenticationCleartextPassword":
    case "EmptyQueryResponse":
    case "NoData":
    case "ParseComplete":
    case "BindComplete":
    case "CloseComplete":
    case "PortalSuspended":
    case "CopyDone":
      return { tag: m._tag }
    case "AuthenticationMD5Password":
      return { tag: m._tag, salt: toHex(m.salt) }
    case "AuthenticationSASL":
      return { tag: m._tag, mechanisms: [...m.mechanisms] }
    case "AuthenticationSASLContinue":
    case "AuthenticationSASLFinal":
      return { tag: m._tag, data: toHex(m.data) }
    case "AuthenticationUnsupported":
      return { tag: m._tag, code: m.method }
    case "ParameterStatus":
      return { tag: m._tag, name: m.name, value: m.value }
    case "BackendKeyData":
      return { tag: m._tag, pid: m.pid, secret: m.secret }
    case "ReadyForQuery":
      return { tag: m._tag, status: m.status }
    case "RowDescription":
      return {
        tag: m._tag,
        fields: m.fields.map((f) => ({
          name: f.name,
          tableOid: f.tableOid,
          columnId: f.columnAttributeNumber,
          typeOid: f.dataTypeOid,
          typeSize: f.dataTypeSize,
          typeModifier: f.typeModifier,
          format: f.format,
        })),
      }
    case "DataRow":
      return { tag: m._tag, fields: m.values.map((f) => (f === null ? null : toHex(f))) }
    case "CommandComplete":
      return { tag: m._tag, commandTag: m.commandTag }
    case "ErrorResponse":
    case "NoticeResponse":
      return {
        tag: m._tag,
        fields: Object.fromEntries(
          Object.entries(m.fields)
            .filter(([, v]) => v !== undefined)
            .sort(([a], [b]) => a.localeCompare(b)),
        ),
      }
    case "ParameterDescription":
      return { tag: m._tag, parameterTypes: [...m.parameterTypes] }
    case "NotificationResponse":
      return { tag: m._tag, pid: m.pid, channel: m.channel, payload: m.payload }
    case "CopyInResponse":
    case "CopyOutResponse":
    case "CopyBothResponse":
      return { tag: m._tag, format: m.format, columnFormats: [...m.columnFormats] }
    case "CopyData":
      return { tag: m._tag, data: toHex(m.data) }
    case "NegotiateProtocolVersion":
      return { tag: m._tag, minorVersion: m.minorVersion, unrecognizedOptions: [...m.unrecognizedOptions] }
    default:
      return { tag: m._tag }
  }
}

function normDecodedValue(oid, val, OID) {
  if (oid === OID.json || oid === OID.jsonb) return { kind: "json", v: val }
  if (val === null) return { kind: "null" }
  if (oid === OID.bool) return { kind: "bool", v: val }
  if (oid === OID.int2 || oid === OID.int4 || oid === OID.oid) return { kind: "int", v: Number(val) }
  if (oid === OID.int8) return { kind: "int8", v: val.toString() }
  if (oid === OID.float4 || oid === OID.float8) return { kind: "float", v: val }
  if (oid === OID.numeric) return { kind: "numeric", v: String(val) }
  if (oid === OID.text || oid === OID.varchar || oid === OID.bpchar || oid === OID.name) {
    return { kind: "text", v: String(val) }
  }
  if (oid === OID.bytea) return { kind: "bytes", v: toHex(val) }
  if (oid === OID.uuid) return { kind: "uuid", v: String(val) }
  if (oid === OID.json || oid === OID.jsonb) return { kind: "json", v: val }
  if (oid === OID.date) return { kind: "date", v: String(val) }
  if (oid === OID.time) return { kind: "time", v: val.toString() }
  if (oid === OID.timestamp || oid === OID.timestamptz) {
    const ms = val instanceof Date ? val.getTime() : Number(val)
    return { kind: oid === OID.timestamp ? "timestamp" : "timestamptz", v: ms }
  }
  if (Array.isArray(val)) {
    return { kind: "array", v: val.map((x) => (x === null ? null : typeof x === "bigint" ? x.toString() : x instanceof Uint8Array ? toHex(x) : x instanceof Date ? x.getTime() : x)) }
  }
  return { kind: "other", v: String(val) }
}

export const suite = {
  name: "sql_pg",
  pkg: "SqlPg",
  async cases({ load }) {
    const nm = findEffectNodeModules()
    const loadPkg = (subpath) => import(pathToFileURL(join(nm, subpath)).href)

    const Result = await load("Result")
    const Statement = await load("sql/Statement")
    const PgProtocol = await loadPkg("@effect/sql-pg/dist/PgProtocol.js")
    const PgTypes = await loadPkg("@effect/sql-pg/dist/PgTypes.js")
    const PgAuth = await loadPkg("@effect/sql-pg/dist/PgAuth.js")
    const PgClient = await loadPkg("@effect/sql-pg/dist/PgClient.js")
    const SqlErrorInternal = await loadPkg("@effect/sql-pg/dist/internal/sqlError.js")

    const cases = []
    const add = (id, op, inp, out) => cases.push({ id, op, in: inp, out })

    // 1. PgProtocol frontend encoding
    add(
      "proto.encode.startup.basic",
      "encode_startup",
      { params: [["user", "alice"], ["database", "mydb"], ["client_encoding", "UTF8"]] },
      { hex: toHex(PgProtocol.encodeStartupMessage({ user: "alice", database: "mydb" })) },
    )
    add(
      "proto.encode.startup.app_and_extra",
      "encode_startup",
      {
        params: [
          ["user", "bob"],
          ["database", "app"],
          ["application_name", "mbt-oracle"],
          ["TimeZone", "UTC"],
          ["client_encoding", "UTF8"],
        ],
      },
      {
        hex: toHex(
          PgProtocol.encodeStartupMessage({
            user: "bob",
            database: "app",
            application_name: "mbt-oracle",
            TimeZone: "UTC",
          }),
        ),
      },
    )
    add("proto.encode.ssl_request", "encode_ssl_request", {}, { hex: toHex(PgProtocol.encodeSslRequest()) })
    add(
      "proto.encode.cancel_request",
      "encode_cancel_request",
      { pid: 12345, secretHex: toHex(i32(67890)) },
      { hex: toHex(PgProtocol.encodeCancelRequest({ pid: 12345, secret: 67890 })) },
    )
    add(
      "proto.encode.password.ascii",
      "encode_password",
      { password: "secret" },
      { hex: toHex(PgProtocol.encodePasswordMessage({ password: "secret" })) },
    )
    add(
      "proto.encode.password.utf8",
      "encode_password",
      { password: "pässwörd-密码" },
      { hex: toHex(PgProtocol.encodePasswordMessage({ password: "pässwörd-密码" })) },
    )
    add(
      "proto.encode.sasl_initial.with_data",
      "encode_sasl_initial",
      { mechanism: "SCRAM-SHA-256", dataHex: toHex(enc.encode("n,,n=,r=nonce123")) },
      {
        hex: toHex(
          PgProtocol.encodeSASLInitialResponse({
            mechanism: "SCRAM-SHA-256",
            initialResponse: enc.encode("n,,n=,r=nonce123"),
          }),
        ),
      },
    )
    add(
      "proto.encode.sasl_response",
      "encode_sasl_response",
      { dataHex: toHex(enc.encode("c=biws,r=nonce123srv,p=proof==")) },
      { hex: toHex(PgProtocol.encodeSASLResponse({ data: enc.encode("c=biws,r=nonce123srv,p=proof==") })) },
    )
    {
      const r = PgProtocol.encodeParse({ name: "", query: "SELECT 1", parameterTypes: [] })
      add("proto.encode.parse.unnamed", "encode_parse", { name: "", sql: "SELECT 1", paramTypes: [] }, { hex: toHex(r.success) })
    }
    {
      const r = PgProtocol.encodeParse({ name: "stmt_1", query: "SELECT $1::int4, $2::text", parameterTypes: [23, 25] })
      add("proto.encode.parse.named_typed", "encode_parse", { name: "stmt_1", sql: "SELECT $1::int4, $2::text", paramTypes: [23, 25] }, { hex: toHex(r.success) })
    }
    {
      const r = PgProtocol.encodeBind({
        portal: "p1",
        statement: "stmt_1",
        parameters: [enc.encode("42"), null, new Uint8Array(0)],
      })
      const b = r.success
      const stmtEnd = 5 + 3 + 7
      const patched = concatBytes([b.slice(0, stmtEnd), i16(0), b.slice(stmtEnd + 4)])
      new DataView(patched.buffer).setInt32(1, patched.length - 1, false)
      add(
        "proto.encode.bind.mixed",
        "encode_bind",
        { portal: "p1", statement: "stmt_1", params: [toHex(enc.encode("42")), null, ""], resultFormats: [1] },
        { hex: toHex(patched) },
      )
    }
    add("proto.encode.execute.all", "encode_execute", { portal: "", maxRows: 0 }, { hex: toHex(PgProtocol.encodeExecute({ portal: "", maxRows: 0 })) })
    add("proto.encode.execute.limited", "encode_execute", { portal: "p_cursor", maxRows: 250 }, { hex: toHex(PgProtocol.encodeExecute({ portal: "p_cursor", maxRows: 250 })) })
    add("proto.encode.describe.statement", "encode_describe", { kind: "S", name: "stmt_1" }, { hex: toHex(PgProtocol.encodeDescribe({ target: "statement", name: "stmt_1" })) })
    add("proto.encode.describe.portal", "encode_describe", { kind: "P", name: "p_1" }, { hex: toHex(PgProtocol.encodeDescribe({ target: "portal", name: "p_1" })) })
    add("proto.encode.close.statement", "encode_close", { kind: "S", name: "stmt_1" }, { hex: toHex(PgProtocol.encodeClose({ target: "statement", name: "stmt_1" })) })
    add("proto.encode.close.portal", "encode_close", { kind: "P", name: "p_1" }, { hex: toHex(PgProtocol.encodeClose({ target: "portal", name: "p_1" })) })
    add("proto.encode.sync", "encode_sync", {}, { hex: toHex(PgProtocol.encodeSync()) })
    add("proto.encode.flush", "encode_flush", {}, { hex: toHex(PgProtocol.encodeFlush()) })
    add("proto.encode.terminate", "encode_terminate", {}, { hex: toHex(PgProtocol.encodeTerminate()) })

    // 2. PgProtocol backend streaming parser
    const sampleFrames = [
      ["auth_ok", frameBackend("R", i32(0))],
      ["auth_cleartext", frameBackend("R", i32(3))],
      ["auth_md5", frameBackend("R", concatBytes([i32(5), new Uint8Array([0xde, 0xad, 0xbe, 0xef])]))],
      ["auth_sasl", frameBackend("R", concatBytes([i32(10), cstr("SCRAM-SHA-256"), cstr("SCRAM-SHA-256-PLUS"), new Uint8Array([0])]))],
      ["auth_sasl_continue", frameBackend("R", concatBytes([i32(11), enc.encode("r=abc,s=xyz,i=4096")]))],
      ["auth_sasl_final", frameBackend("R", concatBytes([i32(12), enc.encode("v=sig==")]))],
      ["auth_unsupported", frameBackend("R", i32(9))],
      ["backend_key", frameBackend("K", concatBytes([i32(4321), i32(987654321)]))],
      ["param_status", frameBackend("S", concatBytes([cstr("server_version"), cstr("17.2")]))],
      ["ready_idle", frameBackend("Z", enc.encode("I"))],
      ["ready_tx", frameBackend("Z", enc.encode("T"))],
      ["ready_failed_tx", frameBackend("Z", enc.encode("E"))],
      [
        "row_description",
        frameBackend("T", concatBytes([
          i16(2),
          cstr("id"), i32(16384), i16(1), i32(23), i16(4), i32(-1), i16(1),
          cstr("name"), i32(16384), i16(2), i32(25), i16(-1), i32(-1), i16(0),
        ])),
      ],
      ["data_row", frameBackend("D", concatBytes([i16(3), i32(4), i32(42), i32(-1), i32(0)]))],
      ["command_complete", frameBackend("C", cstr("SELECT 2"))],
      ["empty_query", frameBackend("I", new Uint8Array(0))],
      ["parse_complete", frameBackend("1", new Uint8Array(0))],
      ["bind_complete", frameBackend("2", new Uint8Array(0))],
      ["close_complete", frameBackend("3", new Uint8Array(0))],
      ["no_data", frameBackend("n", new Uint8Array(0))],
      ["portal_suspended", frameBackend("s", new Uint8Array(0))],
      ["param_desc", frameBackend("t", concatBytes([i16(2), i32(23), i32(25)]))],
      ["notification", frameBackend("A", concatBytes([i32(777), cstr("orders"), cstr('{"id":1}')]))],
      ["copy_in", frameBackend("G", concatBytes([new Uint8Array([0]), i16(2), i16(0), i16(0)]))],
      ["copy_out", frameBackend("H", concatBytes([new Uint8Array([1]), i16(1), i16(1)]))],
      ["copy_both", frameBackend("W", concatBytes([new Uint8Array([0]), i16(0)]))],
      ["copy_data", frameBackend("d", enc.encode("1\thello\n"))],
      ["copy_done", frameBackend("c", new Uint8Array(0))],
      ["negotiate", frameBackend("v", concatBytes([i32(0), i32(1), cstr("foo_opt")]))],
      [
        "error_response",
        frameBackend("E", concatBytes([
          enc.encode("S"), cstr("ERROR"),
          enc.encode("C"), cstr("23505"),
          enc.encode("M"), cstr("duplicate key value"),
          enc.encode("n"), cstr("users_email_key"),
          new Uint8Array([0]),
        ])),
      ],
      [
        "notice_response",
        frameBackend("N", concatBytes([
          enc.encode("S"), cstr("NOTICE"),
          enc.encode("M"), cstr("table already exists"),
          new Uint8Array([0]),
        ])),
      ],
      [
        "error_response_all_fields",
        frameBackend("E", concatBytes([
          enc.encode("S"), cstr("ERROR"),
          enc.encode("V"), cstr("ERROR"),
          enc.encode("C"), cstr("23503"),
          enc.encode("M"), cstr("insert or update violates foreign key"),
          enc.encode("D"), cstr("Key (user_id)=(99) is not present in table users."),
          enc.encode("H"), cstr("Insert user first."),
          enc.encode("P"), cstr("42"),
          enc.encode("W"), cstr("PL/pgSQL function foo() line 3"),
          enc.encode("s"), cstr("public"),
          enc.encode("t"), cstr("orders"),
          enc.encode("c"), cstr("user_id"),
          enc.encode("d"), cstr("int4"),
          enc.encode("n"), cstr("orders_user_id_fkey"),
          enc.encode("F"), cstr("ri_triggers.c"),
          enc.encode("L"), cstr("2528"),
          enc.encode("R"), cstr("ri_ReportViolation"),
          new Uint8Array([0]),
        ])),
      ],
      [
        "notice_response_rich",
        frameBackend("N", concatBytes([
          enc.encode("S"), cstr("WARNING"),
          enc.encode("V"), cstr("WARNING"),
          enc.encode("C"), cstr("01000"),
          enc.encode("M"), cstr("deprecated syntax"),
          enc.encode("D"), cstr("use new form"),
          enc.encode("H"), cstr("see docs"),
          new Uint8Array([0]),
        ])),
      ],
      ["command_complete_insert", frameBackend("C", cstr("INSERT 0 1"))],
      ["command_complete_update", frameBackend("C", cstr("UPDATE 5"))],
      ["command_complete_delete", frameBackend("C", cstr("DELETE 3"))],
      ["command_complete_copy", frameBackend("C", cstr("COPY 10"))],
      ["command_complete_ddl", frameBackend("C", cstr("CREATE TABLE"))],
      ["negotiate_zero_unsupported", frameBackend("v", concatBytes([i32(0), i32(0)]))],
      ["negotiate_multi_unsupported", frameBackend("v", concatBytes([i32(0), i32(2), cstr("opt_a"), cstr("opt_b")]))],
      ["row_description_empty", frameBackend("T", i16(0))],
      ["data_row_all_nulls", frameBackend("D", concatBytes([i16(2), i32(-1), i32(-1)]))],
      ["data_row_zero_cols", frameBackend("D", i16(0))],
      ["notification_empty_payload", frameBackend("A", concatBytes([i32(1), cstr("ping"), cstr("")]))],
    ]

    for (const [name, frame] of sampleFrames) {
      const p = PgProtocol.makeParser()
      const msgs = p.push(frame).map(normBackendMsg)
      add("proto.parse." + name, "parse_stream", { chunks: [toHex(frame)] }, { ok: true, messages: msgs })
    }

    {
      const multi = concatBytes([
        frameBackend("1", new Uint8Array(0)),
        frameBackend("2", new Uint8Array(0)),
        frameBackend("D", concatBytes([i16(2), i32(2), enc.encode("hi"), i32(-1)])),
        frameBackend("C", cstr("SELECT 1")),
        frameBackend("Z", enc.encode("I")),
      ])
      const oneByteChunks = Array.from(multi, (b) => toHex(new Uint8Array([b])))
      const p1 = PgProtocol.makeParser()
      const out1 = []
      for (const h of oneByteChunks) out1.push(...p1.push(fromHex(h)).map(normBackendMsg))
      add("proto.parse.stream.one_byte_chunks", "parse_stream", { chunks: oneByteChunks }, { ok: true, messages: out1 })

      const headerSplits = [
        toHex(multi.slice(0, 2)),
        toHex(multi.slice(2, 7)),
        toHex(multi.slice(7, 15)),
        toHex(multi.slice(15)),
      ]
      const p2 = PgProtocol.makeParser()
      const out2 = []
      for (const h of headerSplits) out2.push(...p2.push(fromHex(h)).map(normBackendMsg))
      add("proto.parse.stream.header_splits", "parse_stream", { chunks: headerSplits }, { ok: true, messages: out2 })
    }

    {
      const big = frameBackend("d", new Uint8Array(128))
      const p = PgProtocol.makeParser({ maxMessageSize: 64 })
      let failed = false
      try { p.push(big) } catch { failed = true }
      add("proto.parse.error.max_size", "parse_stream", { chunks: [toHex(big)], maxMessageSize: 64 }, { ok: !failed })
    }

    // 3. PgTypes: OIDs, arrayOidFor, binary encode/decode
    const OID = PgTypes.OID
    const arrayElemOids = [
      ["bool", OID.bool], ["int2", OID.int2], ["int4", OID.int4], ["int8", OID.int8],
      ["oid", OID.oid], ["float4", OID.float4], ["float8", OID.float8], ["numeric", OID.numeric],
      ["text", OID.text], ["varchar", OID.varchar], ["bpchar", OID.bpchar], ["name", OID.name],
      ["bytea", OID.bytea], ["json", OID.json], ["jsonb", OID.jsonb], ["uuid", OID.uuid],
      ["date", OID.date], ["time", OID.time], ["timestamp", OID.timestamp], ["timestamptz", OID.timestamptz],
    ]
    for (const [name, elemOid] of arrayElemOids) {
      const arrOid = PgTypes.arrayOidFor(elemOid)
      add("types.array_oid." + name, "array_element_oid", { arrayOid: arrOid }, { elementOid: elemOid })
    }

    const binaryVectors = [
      ["bool.true", OID.bool, true],
      ["bool.false", OID.bool, false],
      ["int2.min", OID.int2, -32768],
      ["int2.zero", OID.int2, 0],
      ["int2.max", OID.int2, 32767],
      ["int4.min", OID.int4, -2147483648],
      ["int4.zero", OID.int4, 0],
      ["int4.pos", OID.int4, 42],
      ["int4.max", OID.int4, 2147483647],
      ["int8.min", OID.int8, -9223372036854775808n],
      ["int8.zero", OID.int8, 0n],
      ["int8.pos", OID.int8, 9007199254740993n],
      ["int8.max", OID.int8, 9223372036854775807n],
      ["oid.zero", OID.oid, 0],
      ["oid.val", OID.oid, 16384],
      ["float4.zero", OID.float4, 0],
      ["float4.neg", OID.float4, -1.5],
      ["float4.pos", OID.float4, 3.25],
      ["float8.zero", OID.float8, 0],
      ["float8.neg", OID.float8, -0.5],
      ["float8.pi", OID.float8, 3.141592653589793],
      ["float8.inf", OID.float8, Infinity],
      ["float8.ninf", OID.float8, -Infinity],
      ["float8.nan", OID.float8, Number.NaN],
      ["numeric.zero", OID.numeric, "0"],
      ["numeric.int", OID.numeric, "42"],
      ["numeric.neg", OID.numeric, "-42"],
      ["numeric.frac", OID.numeric, "123.45"],
      ["numeric.small_neg", OID.numeric, "-0.0001"],
      ["numeric.10000", OID.numeric, "10000"],
      ["numeric.big", OID.numeric, "12345678901234567890.123456789"],
      ["numeric.nan", OID.numeric, "NaN"],
      ["numeric.inf", OID.numeric, "Infinity"],
      ["numeric.ninf", OID.numeric, "-Infinity"],
      ["numeric.0_00", OID.numeric, "0.00"],
      ["numeric.0_00001", OID.numeric, "0.00001"],
      ["numeric.neg_0_00001", OID.numeric, "-0.00001"],
      ["numeric.wide", OID.numeric, "100000000.00000001"],
      ["numeric.neg_wide", OID.numeric, "-1234567890.0987654321"],
      ["numeric.9999_9999", OID.numeric, "9999.9999"],
      ["numeric.0_1000", OID.numeric, "0.1000"],
      ["text.empty", OID.text, ""],
      ["text.utf8", OID.text, "hello 🌍 世界"],
      ["varchar.basic", OID.varchar, "abc"],
      ["bpchar.basic", OID.bpchar, "xy  "],
      ["name.basic", OID.name, "pg_class"],
      ["bytea.empty", OID.bytea, new Uint8Array(0)],
      ["bytea.raw", OID.bytea, new Uint8Array([0x00, 0x01, 0x7f, 0x80, 0xff])],
      ["uuid.lower", OID.uuid, "550e8400-e29b-41d4-a716-446655440000"],
      ["uuid.nil", OID.uuid, "00000000-0000-0000-0000-000000000000"],
      ["json.obj", OID.json, { a: 1, b: ["x", true, null] }],
      ["jsonb.obj", OID.jsonb, { nested: { k: "v" }, n: 42 }],
      ["jsonb.arr", OID.jsonb, [1, "two", false, null]],
      ["date.pg_epoch", OID.date, "2000-01-01"],
      ["date.unix_epoch", OID.date, "1970-01-01"],
      ["date.modern", OID.date, "2026-12-21"],
      ["date.pre_unix", OID.date, "1969-12-31"],
      ["date.pre_pg", OID.date, "1999-12-31"],
      ["date.leap_2000", OID.date, "2000-02-29"],
      ["date.leap_2024", OID.date, "2024-02-29"],
      ["time.midnight", OID.time, 0n],
      ["time.midday", OID.time, 45296789012n],
      ["timestamp.pg_epoch", OID.timestamp, new Date("2000-01-01T00:00:00.000Z")],
      ["timestamp.modern", OID.timestamp, new Date("2026-12-21T12:34:56.789Z")],
      ["timestamptz.unix_epoch", OID.timestamptz, new Date("1970-01-01T00:00:00.000Z")],
      ["timestamptz.modern", OID.timestamptz, new Date("2026-12-21T12:34:56.789Z")],
      ["int2.neg_one", OID.int2, -1],
      ["int2.pos_one", OID.int2, 1],
      ["int2.256", OID.int2, 256],
      ["int2.neg_256", OID.int2, -256],
      ["int4.neg_one", OID.int4, -1],
      ["int4.pos_one", OID.int4, 1],
      ["int4.65536", OID.int4, 65536],
      ["int4.neg_65536", OID.int4, -65536],
      ["int8.neg_one", OID.int8, -1n],
      ["int8.pos_one", OID.int8, 1n],
      ["int8.above_int4", OID.int8, 2147483648n],
      ["int8.below_int4", OID.int8, -2147483649n],
      ["float4.inf", OID.float4, Infinity],
      ["float4.ninf", OID.float4, -Infinity],
      ["float4.nan", OID.float4, Number.NaN],
      ["float4.eighth", OID.float4, 0.125],
      ["float4.neg_100_5", OID.float4, -100.5],
      ["float8.large", OID.float8, 1e100],
      ["float8.tiny_neg", OID.float8, -1e-100],
      ["numeric.0_0", OID.numeric, "0.0"],
      ["numeric.1_0000", OID.numeric, "1.0000"],
      ["numeric.trillion", OID.numeric, "1000000000000"],
      ["numeric.tiny", OID.numeric, "0.00000001"],
      ["numeric.neg_9999_9999", OID.numeric, "-9999.9999"],
      ["numeric.half", OID.numeric, "0.5"],
      ["numeric.12345_67890", OID.numeric, "12345.67890"],
      ["uuid.upper", OID.uuid, "550E8400-E29B-41D4-A716-446655440000"],
      ["uuid.max", OID.uuid, "ffffffff-ffff-ffff-ffff-ffffffffffff"],
      ["bytea.single_zero", OID.bytea, new Uint8Array([0x00])],
      ["bytea.single_ff", OID.bytea, new Uint8Array([0xff])],
      ["json.null", OID.json, null],
      ["json.bool", OID.json, true],
      ["json.num", OID.json, 42],
      ["json.str", OID.json, "hello"],
      ["json.empty_obj", OID.json, {}],
      ["json.empty_arr", OID.json, []],
      ["jsonb.null", OID.jsonb, null],
      ["jsonb.bool_false", OID.jsonb, false],
      ["jsonb.str_unicode", OID.jsonb, { k: "世界🌍" }],
      ["jsonb.empty_obj", OID.jsonb, {}],
      ["jsonb.empty_arr", OID.jsonb, []],
      ["date.1900", OID.date, "1900-01-01"],
      ["date.2100", OID.date, "2100-01-01"],
      ["date.1999_02_28", OID.date, "1999-02-28"],
      ["time.end_of_day", OID.time, 86399999999n],
      ["time.one_hour", OID.time, 3600000000n],
      ["timestamp.pre_pg", OID.timestamp, new Date("1999-12-31T23:59:59.000Z")],
      ["timestamp.leap", OID.timestamp, new Date("2024-02-29T12:00:00.500Z")],
      ["timestamptz.pre_pg", OID.timestamptz, new Date("1999-12-31T23:59:59.000Z")],
      ["timestamptz.leap", OID.timestamptz, new Date("2024-02-29T12:00:00.500Z")],
    ]

    for (const [name, oid, val] of binaryVectors) {
      const encoded = PgTypes.encode(val, oid)
      if (!Result.isSuccess(encoded)) throw new Error("encode failed for " + name + ": " + encoded.failure.message)
      const decoded = PgTypes.decode(encoded.success, oid, 1)
      if (!Result.isSuccess(decoded)) throw new Error("decode failed for " + name + ": " + decoded.failure.message)
      add("types.binary." + name, "decode_binary", { oid, hex: toHex(encoded.success) }, normDecodedValue(oid, decoded.success, OID))
    }

    const binaryArrays = [
      ["int4.empty", OID.int4, []],
      ["int4.mixed", OID.int4, [1, null, -42, 100]],
      ["int8.mixed", OID.int8, [1n, null, -9007199254740993n]],
      ["bool.mixed", OID.bool, [true, false, null]],
      ["text.mixed", OID.text, ["alpha", "", null, "hello, world"]],
      ["float8.mixed", OID.float8, [0.5, -2.25, null]],
      ["uuid.mixed", OID.uuid, ["550e8400-e29b-41d4-a716-446655440000", null]],
      ["int2.mixed", OID.int2, [-32768, 0, null, 32767]],
      ["float4.mixed", OID.float4, [1.5, null, -0.25]],
      ["numeric.mixed", OID.numeric, ["1.23", null, "-45.67"]],
      ["bytea.mixed", OID.bytea, [new Uint8Array([1, 2]), null, new Uint8Array(0)]],
      ["jsonb.mixed", OID.jsonb, [{ a: 1 }, null, [2, 3]]],
      ["date.mixed", OID.date, ["2000-01-01", null, "2026-12-21"]],
      ["timestamp.mixed", OID.timestamp, [new Date("2000-01-01T00:00:00.000Z"), null, new Date("2026-12-21T12:34:56.789Z")]],
      ["timestamptz.mixed", OID.timestamptz, [new Date("1970-01-01T00:00:00.000Z"), null]],
      ["varchar.mixed", OID.varchar, ["x", "", null]],
      ["oid.mixed", OID.oid, [0, 16384, null]],
      ["text.empty", OID.text, []],
      ["uuid.empty", OID.uuid, []],
    ]
    for (const [name, elemOid, vals] of binaryArrays) {
      const paramRes = PgTypes.array(vals, elemOid)
      if (!Result.isSuccess(paramRes)) throw new Error("PgTypes.array failed for " + name)
      const encRes = PgTypes.encodeParameter(paramRes.success)
      if (!Result.isSuccess(encRes) || encRes.success === null) throw new Error("encodeParameter failed for " + name)
      const arrOid = PgTypes.arrayOidFor(elemOid)
      const decRes = PgTypes.decode(encRes.success, arrOid, 1)
      if (!Result.isSuccess(decRes)) throw new Error("decode array failed for " + name)
      add("types.binary_array." + name, "decode_binary_array", { arrayOid: arrOid, hex: toHex(encRes.success) }, normDecodedValue(arrOid, decRes.success, OID))
    }

    // 4. SQLSTATE classification
    const sqlStates = [
      ["08000", undefined], ["08003", undefined], ["08006", undefined],
      ["28000", undefined], ["28P01", undefined],
      ["42501", undefined], ["42601", undefined], ["42P01", undefined],
      ["23505", "users_email_key"], ["23505", "  users_name_key  "],
      ["23505", ""], ["23505", "   "], ["23505", undefined],
      ["23503", "orders_user_id_fkey"], ["23502", undefined], ["23514", undefined],
      ["40P01", undefined], ["40001", undefined],
      ["55P03", undefined], ["57014", undefined],
      ["XX000", undefined], ["00000", undefined], [undefined, undefined],
      ["08001", undefined], ["08004", undefined], ["08007", undefined], ["08P01", undefined],
      ["42703", undefined], ["42883", undefined], ["42P07", undefined], ["42602", undefined],
      ["23000", undefined], ["23001", undefined], ["23P01", undefined],
      ["40000", undefined], ["40002", undefined],
      ["53300", undefined], ["55000", undefined],
      ["57000", undefined], ["57P01", undefined], ["57P02", undefined], ["57P03", undefined],
      ["22000", undefined], ["22P02", undefined], ["25P02", undefined],
    ]
    for (let i = 0; i < sqlStates.length; i++) {
      const [code, constraint] = sqlStates[i]
      const reason = SqlErrorInternal.classifySqlState(code, constraint, {
        cause: null, message: "err", operation: "execute",
      })
      const out = { tag: reason._tag }
      if (reason._tag === "UniqueViolation") out.constraint = reason.constraint
      add("sqlstate." + i + "." + (code ?? "none"), "classify_sqlstate", { code: code ?? null, constraint: constraint ?? null }, out)
    }

    // 5. PgAuth: MD5 & SCRAM-SHA-256
    const md5Vectors = [
      ["basic", "postgres", "secret", "01020304"],
      ["empty_pw", "alice", "", "deadbeef"],
      ["utf8", "用户", "密码🔑", "cafebabe"],
      ["zero_salt", "admin", "p@ss:word!", "00000000"],
    ]
    for (const [name, user, password, saltHex] of md5Vectors) {
      const r = PgAuth.md5Password({ user, password, salt: fromHex(saltHex) })
      add("auth.md5." + name, "md5_password", { user, password, saltHex }, { result: r.success })
    }

    const scramVectors = [
      ["rfc_pencil", "pencil", "fyko+d2lbbFgONRv9qkxdawL", "3rfcNHYJY1ZVvWVs7j", "QSXCR+Q6sek8bf92", 4096],
      ["utf8_pw", "pässwörd-密码", "clientNonceABC123", "serverSuffixXYZ789", "0102030405060708", 1024],
      ["min_iter", "hunter2", "nonce_min_iter", "_srv", "aabbccddeeff0011", 1],
    ]
    for (const [name, password, clientNonce, serverSuffix, saltHex, iterations] of scramVectors) {
      const saltBytes = name === "rfc_pencil" ? Buffer.from(saltHex, "base64") : fromHex(saltHex)
      const srv = makeScramServer(password, clientNonce, serverSuffix, saltBytes, iterations)
      const init = PgAuth.scramInit({ password, nonce: clientNonce })
      const cont = PgAuth.scramContinue(init.success.state, enc.encode(srv.serverFirst))
      const finOk = PgAuth.scramFinish(cont.success.state, enc.encode(srv.serverFinal))
      const finBad = PgAuth.scramFinish(cont.success.state, enc.encode(srv.wrongFinal))
      add(
        "auth.scram." + name,
        "scram_exchange",
        { password, nonce: clientNonce, serverFirst: srv.serverFirst, serverFinal: srv.serverFinal, wrongFinal: srv.wrongFinal },
        {
          clientFirst: dec.decode(init.success.response),
          clientFinal: dec.decode(cont.success.response),
          finishOk: Result.isSuccess(finOk),
          finishWrongOk: Result.isSuccess(finBad),
        },
      )
    }

    const scramRejects = [
      ["bad_nonce", "pencil", "abc", "r=xyz123,s=AQIDBA==,i=4096"],
      ["same_nonce", "pencil", "abc", "r=abc,s=AQIDBA==,i=4096"],
      ["zero_iter", "pencil", "abc", "r=abcdef,s=AQIDBA==,i=0"],
      ["missing_salt", "pencil", "abc", "r=abcdef,i=4096"],
      ["server_error", "pencil", "abc", "e=invalid-proof"],
    ]
    for (const [name, password, nonce, serverFirst] of scramRejects) {
      const init = PgAuth.scramInit({ password, nonce })
      const cont = PgAuth.scramContinue(init.success.state, enc.encode(serverFirst))
      add("auth.scram.reject." + name, "scram_reject", { password, nonce, serverFirst }, { ok: Result.isSuccess(cont) })
    }

    // 6. PgClient.makeCompiler
    const PgJson = Statement.custom("PgJson")
    const compilers = {
      default: PgClient.makeCompiler(),
      snake_json: PgClient.makeCompiler(camelToSnake, true),
      snake_no_json: PgClient.makeCompiler(camelToSnake, false),
    }
    const normCompiled = ([sql, params]) => ({
      sql,
      params: params.map((p) => (PgTypes.isParameter(p) ? { pgType: p.oid, value: p.value } : p)),
    })

    const compileCases = [
      ["basic_params", "default", false, Statement.fragment([Statement.literal("SELECT * FROM "), Statement.identifier("users"), Statement.literal(" WHERE id = "), Statement.parameter(42), Statement.literal(" AND active = "), Statement.parameter(true)])],
      ["quote_escape", "default", false, Statement.fragment([Statement.literal("SELECT "), Statement.identifier('a"b'), Statement.literal(" FROM "), Statement.identifier("my.table")])],
      ["snake_transform", "snake_json", false, Statement.fragment([Statement.literal("SELECT "), Statement.identifier("userId"), Statement.literal(" FROM "), Statement.identifier("userProfiles")])],
      ["snake_without_transform", "snake_json", true, Statement.fragment([Statement.literal("SELECT "), Statement.identifier("userId"), Statement.literal(" FROM "), Statement.identifier("userProfiles")])],
      ["insert_multi", "snake_json", false, Statement.fragment([Statement.literal("INSERT INTO users "), Statement.recordInsertHelper([{ userId: 1, firstName: "Alice" }, { userId: 2, firstName: "Bob" }])])],
      ["update_values", "snake_json", false, Statement.fragment([Statement.literal("UPDATE users SET first_name = v.first_name FROM "), Statement.recordUpdateHelper([{ userId: 1, firstName: "Alice2" }, { userId: 2, firstName: "Bob2" }], "v"), Statement.literal(" WHERE users.user_id = v.user_id")])],
      ["pg_json_transform_on", "snake_json", false, Statement.fragment([Statement.literal("INSERT INTO docs (meta) VALUES ("), PgJson({ userId: 1, nestedObj: { firstName: "Ada" } }), Statement.literal(")")])],
      ["pg_json_transform_off", "snake_no_json", false, Statement.fragment([Statement.literal("INSERT INTO docs (meta) VALUES ("), PgJson({ userId: 1, nestedObj: { firstName: "Ada" } }), Statement.literal(")")])],
      ["pg_json_without_transform", "snake_json", true, Statement.fragment([Statement.literal("INSERT INTO docs (meta) VALUES ("), PgJson({ userId: 1, nestedObj: { firstName: "Ada" } }), Statement.literal(")")])],
    ]
    for (const [name, mode, withoutTransform, frag] of compileCases) {
      const compiled = compilers[mode].compile(frag, withoutTransform)
      add("compiler." + name, "compile", { name, mode, withoutTransform }, normCompiled(compiled))
    }

    // === Wave 26: more decode_binary / decode_binary_array / sqlstate / array oid cases ===
    {
      const w26Binary = []
      const ints2 = [-32767, -12345, -129, -128, -127, 127, 128, 255, 256, 12345, 32766]
      ints2.forEach((v, i) => w26Binary.push(["w26.int2." + i, OID.int2, v]))
      const ints4 = [-2147483647, -16777216, -65537, -32769, -256, 255, 32768, 65535, 16777215, 2147483646, 1000000007]
      ints4.forEach((v, i) => w26Binary.push(["w26.int4." + i, OID.int4, v]))
      const ints8 = [-9223372036854775807n, -9007199254740992n, -4294967296n, -65536n, 65535n, 4294967295n, 4294967296n, 9007199254740992n, 9007199254740993n, 4611686018427387904n, 9223372036854775806n]
      ints8.forEach((v, i) => w26Binary.push(["w26.int8." + i, OID.int8, v]))
      ;[1, 2, 26, 2200, 4294967295, 2147483647, 3735928559].forEach((v, i) => w26Binary.push(["w26.oid." + i, OID.oid, v]))
      ;[1, -1, 0.5, -0, 3.4028235e38, 1.1754944e-38, 1e-45, 123456.789, -98765.4321].forEach((v, i) => w26Binary.push(["w26.float4." + i, OID.float4, v]))
      ;[1, -1, -0, 2.2250738585072014e-308, 1.7976931348623157e308, 5e-324, 0.1 + 0.2, 123456789.123456789, -42.000001].forEach((v, i) => w26Binary.push(["w26.float8." + i, OID.float8, v]))
      const nums = ["1", "-1", "100", "0.0001", "0.000000000001", "123456789012345678901234567890", "-0.5", "10.00", "0.123456789012345678901234567890", "99999999999999999999.9999999999", "-0", "10000000000000000", "0.00000000", "1234.5678", "-99999999.0001", "42.4200"]
      nums.forEach((v, i) => w26Binary.push(["w26.numeric." + i, OID.numeric, v]))
      const texts = ["a", " ", "  padded  ", "'quote'", "line\nbreak\ttab", "emoji 😀🎉", "Ω≈ç√∫", "\u0001ctrl", "x".repeat(300), "日本語テキスト", "mixed 123 !@#$%^&*()"]
      texts.forEach((v, i) => {
        w26Binary.push(["w26.text." + i, OID.text, v])
        if (i % 3 === 0) w26Binary.push(["w26.varchar." + i, OID.varchar, v])
        if (i % 4 === 0) w26Binary.push(["w26.bpchar." + i, OID.bpchar, v])
        if (i % 5 === 0) w26Binary.push(["w26.name." + i, OID.name, v])
      })
      ;[[1], [1, 2, 3], Array.from({ length: 64 }, (_, i) => i * 4 % 256), [255, 255], [128, 0, 128], [10, 13, 0, 92]].forEach((v, i) => w26Binary.push(["w26.bytea." + i, OID.bytea, new Uint8Array(v)]))
      ;["123e4567-e89b-12d3-a456-426614174000", "ABCDEF01-2345-6789-ABCD-EF0123456789", "00000000-0000-0000-0000-000000000001"].forEach((v, i) => w26Binary.push(["w26.uuid." + i, OID.uuid, v]))
      ;[{ deep: { a: { b: { c: [1, 2, { d: null }] } } } }, "string", 3.25, [true, false], { "key with space": "v", "": 0 }, { u: "é🚀" }, -1].forEach((v, i) => {
        w26Binary.push(["w26.json." + i, OID.json, v])
        w26Binary.push(["w26.jsonb." + i, OID.jsonb, v])
      })
      ;["0001-01-01", "0100-03-01", "1800-06-15", "2026-02-28", "2026-03-01", "9999-12-31", "2000-12-31", "1970-01-02"].forEach((v, i) => w26Binary.push(["w26.date." + i, OID.date, v]))
      ;[1n, 999999n, 1000000n, 43200000000n, 86399999998n, 12345678n].forEach((v, i) => w26Binary.push(["w26.time." + i, OID.time, v]))
      ;["0001-01-01T00:00:00.000Z", "1900-01-01T00:00:00.000Z", "1969-12-31T23:59:59.999Z", "2000-01-01T00:00:00.001Z", "2026-12-31T23:59:59.999Z", "2100-03-01T06:07:08.009Z", "9999-12-31T00:00:00.000Z"].forEach((v, i) => {
        w26Binary.push(["w26.timestamp." + i, OID.timestamp, new Date(v)])
        w26Binary.push(["w26.timestamptz." + i, OID.timestamptz, new Date(v)])
      })
      for (const [name, oid, val] of w26Binary) {
        const encoded = PgTypes.encode(val, oid)
        if (!Result.isSuccess(encoded)) throw new Error("encode failed for " + name + ": " + encoded.failure.message)
        const decoded = PgTypes.decode(encoded.success, oid, 1)
        if (!Result.isSuccess(decoded)) throw new Error("decode failed for " + name + ": " + decoded.failure.message)
        add("types.binary." + name, "decode_binary", { oid, hex: toHex(encoded.success) }, normDecodedValue(oid, decoded.success, OID))
      }

      const w26Arrays = [
        ["w26.int4.all_null", OID.int4, [null, null]],
        ["w26.int4.many", OID.int4, Array.from({ length: 20 }, (_, i) => i * 1000 - 9000)],
        ["w26.int2.all_null", OID.int2, [null]],
        ["w26.int8.all_null", OID.int8, [null, null, null]],
        ["w26.int8.extremes", OID.int8, [-9223372036854775808n, 9223372036854775807n, null]],
        ["w26.bool.all_null", OID.bool, [null, null]],
        ["w26.text.unicode", OID.text, ["é", "🚀", null, "", "a,b", "{c}"]],
        ["w26.text.all_null", OID.text, [null]],
        ["w26.float8.special", OID.float8, [Infinity, -Infinity, NaN, null, -0]],
        ["w26.float4.special", OID.float4, [Infinity, null, 0.5]],
        ["w26.numeric.special", OID.numeric, ["NaN", null, "0.000", "-12.34"]],
        ["w26.bytea.empty_elems", OID.bytea, [new Uint8Array(0), null]],
        ["w26.jsonb.nested", OID.jsonb, [{ a: [1, { b: null }] }, null, "s"]],
        ["w26.date.pre", OID.date, ["1900-01-01", null, "2000-02-29"]],
        ["w26.timestamp.pre", OID.timestamp, [new Date("1950-05-05T05:05:05.005Z"), null]],
        ["w26.timestamptz.many", OID.timestamptz, [new Date("1970-01-01T00:00:00.000Z"), new Date("2026-12-21T00:00:00.000Z"), null]],
        ["w26.uuid.all_null", OID.uuid, [null]],
        ["w26.varchar.empty", OID.varchar, []],
        ["w26.oid.all_null", OID.oid, [null, 42]],
        ["w26.bpchar.mixed", OID.bpchar, ["ab  ", null, ""]],
      ]
      for (const [name, elemOid, vals] of w26Arrays) {
        const paramRes = PgTypes.array(vals, elemOid)
        if (!Result.isSuccess(paramRes)) throw new Error("PgTypes.array failed for " + name)
        const encRes = PgTypes.encodeParameter(paramRes.success)
        if (!Result.isSuccess(encRes) || encRes.success === null) throw new Error("encodeParameter failed for " + name)
        const arrOid = PgTypes.arrayOidFor(elemOid)
        const decRes = PgTypes.decode(encRes.success, arrOid, 1)
        if (!Result.isSuccess(decRes)) throw new Error("decode array failed for " + name)
        add("types.binary_array." + name, "decode_binary_array", { arrayOid: arrOid, hex: toHex(encRes.success) }, normDecodedValue(arrOid, decRes.success, OID))
      }

      const w26States = ["40003", "42P02", "42804", "55006", "22001", "22003", "22012", "25006", "XX001", "XX002", "01000", "3D000", "3F000", "54000", "P0001", "", "99999", "08006", "23505", "23505"]
      w26States.forEach((code, i) => {
        const constraint = code === "23505" ? (i % 2 === 0 ? " w26_key " : "w26_other") : undefined
        const reason = SqlErrorInternal.classifySqlState(code, constraint, { cause: null, message: "err", operation: "execute" })
        const out = { tag: reason._tag }
        if (reason._tag === "UniqueViolation") out.constraint = reason.constraint
        add("sqlstate.w26." + i + "." + (code === "" ? "empty" : code), "classify_sqlstate", { code, constraint: constraint ?? null }, out)
      })

      for (const a of [0, 1, 23, 1000, 1007, 3807, 99999]) {
        let elem = null
        for (const [, e] of arrayElemOids) if (PgTypes.arrayOidFor(e) === a) elem = e
        add("types.array_oid.w26." + a, "array_element_oid", { arrayOid: a }, { elementOid: elem })
      }
    }

    return cases
  },
}
