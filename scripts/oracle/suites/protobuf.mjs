// Protobuf: ProtobufWriter / ProtobufReader wire encode/decode and
// ProtobufDescriptor / ProtobufMessage decode/encode against Effect 4.2.0.
// Errors compare as {raised: true}.

const richProto3File = {
  name: "rich.proto",
  syntax: "proto3",
  enum_type: [
    {
      name: "Status",
      value: [
        { name: "STATUS_UNSPECIFIED", number: 0 },
        { name: "STATUS_OK", number: 1 },
        { name: "STATUS_ERR", number: 2 }
      ]
    }
  ],
  message_type: [
    {
      name: "Sub",
      field: [
        { name: "a", number: 1, label: 1, type: 5 },
        { name: "b", number: 2, label: 1, type: 9 },
        { name: "child", number: 3, label: 1, type: 11, type_name: ".Sub" }
      ]
    },
    {
      name: "Rich",
      oneof_decl: [{ name: "choice" }],
      nested_type: [
        {
          name: "ScoresEntry",
          options: { map_entry: true },
          field: [
            { name: "key", number: 1, label: 1, type: 9 },
            { name: "value", number: 2, label: 1, type: 5 }
          ]
        },
        {
          name: "LabelsEntry",
          options: { map_entry: true },
          field: [
            { name: "key", number: 1, label: 1, type: 5 },
            { name: "value", number: 2, label: 1, type: 9 }
          ]
        }
      ],
      field: [
        { name: "nums", number: 1, label: 3, type: 5 },
        { name: "snums", number: 2, label: 3, type: 17 },
        { name: "scores", number: 3, label: 3, type: 11, type_name: ".Rich.ScoresEntry" },
        { name: "labels", number: 4, label: 3, type: 11, type_name: ".Rich.LabelsEntry" },
        { name: "choice_int", number: 5, label: 1, type: 5, oneof_index: 0 },
        { name: "choice_str", number: 6, label: 1, type: 9, oneof_index: 0 },
        { name: "choice_sub", number: 7, label: 1, type: 11, type_name: ".Sub", oneof_index: 0 },
        { name: "sub", number: 8, label: 1, type: 11, type_name: ".Sub" },
        { name: "status", number: 9, label: 1, type: 14, type_name: ".Status" }
      ]
    }
  ]
}

const strictProto2File = {
  name: "strict.proto",
  syntax: "proto2",
  enum_type: [
    {
      name: "ClosedStatus",
      value: [
        { name: "CLOSED_ZERO", number: 0 },
        { name: "CLOSED_ONE", number: 1 }
      ]
    }
  ],
  message_type: [
    {
      name: "Strict",
      field: [
        { name: "req", number: 1, label: 2, type: 5 },
        { name: "status", number: 2, label: 1, type: 14, type_name: ".ClosedStatus" }
      ]
    }
  ]
}

const f32Bits = (n) => {
  const buf = new ArrayBuffer(4)
  new DataView(buf).setFloat32(0, n, true)
  return new DataView(buf).getUint32(0, true)
}

const f64Hex = (n) => {
  const buf = new ArrayBuffer(8)
  new DataView(buf).setFloat64(0, n, true)
  return new DataView(buf).getBigUint64(0, true).toString()
}

export const suite = {
  name: "protobuf",
  pkg: "Protobuf",
  async cases({ load, rng }) {
    const Writer = await load("protobuf/ProtobufWriter")
    const Reader = await load("protobuf/ProtobufReader")
    const Descriptor = await load("protobuf/ProtobufDescriptor")
    const Message = await load("protobuf/ProtobufMessage")
    const Result = await load("Result")
    const out = []
    const add = (op, id, input, value, tags) =>
      out.push({ id: `${op}/${id}`, op, tags, in: input, out: value })
    const bytes = (u8) => Array.from(u8)
    const W = Writer.WireType
    const attempt = (fn) => {
      try {
        return fn()
      } catch {
        return { raised: true }
      }
    }

    // ---- scalar writers
    const int32s = [0, 1, -1, 127, 128, 150, 300, 16383, 16384, 2097151, -128, -150, 2147483647, -2147483648]
    for (const n of int32s) {
      add("write.int32", String(n), { field: 1, n }, bytes(Writer.make().tag(1, W.Varint).int32(n).finish()))
      add("write.sint32", String(n), { field: 1, n }, bytes(Writer.make().tag(1, W.Varint).sint32(n).finish()))
      add("write.sfixed32", String(n), { field: 1, n }, bytes(Writer.make().tag(1, W.I32).sfixed32(n).finish()))
    }
    const uint32s = [0, 1, 127, 128, 255, 256, 65535, 65536, 4294967295]
    for (const n of uint32s) {
      add("write.uint32", String(n), { field: 2, n }, bytes(Writer.make().tag(2, W.Varint).uint32(n).finish()))
      add("write.fixed32", String(n), { field: 2, n }, bytes(Writer.make().tag(2, W.I32).fixed32(n).finish()))
    }
    const int64s = ["0", "1", "-1", "127", "128", "150", "9223372036854775807", "-9223372036854775808", "255", "256"]
    for (const s of int64s) {
      const n = BigInt(s)
      add("write.int64", s, { field: 3, n: s }, bytes(Writer.make().tag(3, W.Varint).int64(n).finish()))
      add("write.sint64", s, { field: 3, n: s }, bytes(Writer.make().tag(3, W.Varint).sint64(n).finish()))
      add("write.sfixed64", s, { field: 3, n: s }, bytes(Writer.make().tag(3, W.I64).sfixed64(n).finish()))
    }
    const uint64s = ["0", "1", "255", "256", "18446744073709551615"]
    for (const s of uint64s) {
      const n = BigInt(s)
      add("write.uint64", s, { field: 4, n: s }, bytes(Writer.make().tag(4, W.Varint).uint64(n).finish()))
      add("write.fixed64", s, { field: 4, n: s }, bytes(Writer.make().tag(4, W.I64).fixed64(n).finish()))
    }
    for (const b of [true, false]) {
      add("write.bool", String(b), { field: 5, n: b }, bytes(Writer.make().tag(5, W.Varint).bool(b).finish()))
    }
    const floats = [0, -0, 1, -1, 0.5, -0.5, 3.14159, 1e10, -1e10, Infinity, -Infinity, NaN]
    for (const n of floats) {
      const label = Number.isNaN(n) ? "NaN" : n === Infinity ? "Infinity" : n === -Infinity ? "-Infinity" : Object.is(n, -0) ? "-0" : String(n)
      add("write.float", label, { field: 6, n: label }, bytes(Writer.make().tag(6, W.I32).float(n).finish()))
      add("write.double", label, { field: 6, n: label }, bytes(Writer.make().tag(6, W.I64).double(n).finish()))
    }
    const strings = ["", "a", "hi", "hello", "é", "😀", "a\0b", "x".repeat(200)]
    for (const s of strings) {
      add("write.string", JSON.stringify(s), { field: 7, s }, bytes(Writer.make().tag(7, W.Len).string(s).finish()))
      const u8 = new TextEncoder().encode(s)
      add("write.bytes", JSON.stringify(s), { field: 8, data: Array.from(u8) }, bytes(Writer.make().tag(8, W.Len).bytes(u8).finish()))
    }

    // ---- nested fork/join and multi-field
    add(
      "write.nested",
      "simple",
      { a: 150, b: "hi", c: true },
      bytes(
        Writer.make()
          .tag(1, W.Varint)
          .int32(150)
          .tag(2, W.Len)
          .string("hi")
          .tag(3, W.Len)
          .fork()
          .tag(1, W.Varint)
          .bool(true)
          .join()
          .finish()
      )
    )
    add(
      "write.nested",
      "deep",
      { x: 1, y: 2, z: "z" },
      bytes(
        Writer.make()
          .tag(1, W.Len)
          .fork()
          .tag(1, W.Varint)
          .int32(1)
          .tag(2, W.Len)
          .fork()
          .tag(1, W.Varint)
          .int32(2)
          .tag(2, W.Len)
          .string("z")
          .join()
          .join()
          .finish()
      )
    )
    // packed repeated int32
    add(
      "write.packed",
      "int32",
      [1, 2, 150, -1],
      bytes(
        Writer.make()
          .tag(1, W.Len)
          .fork()
          .int32(1)
          .int32(2)
          .int32(150)
          .int32(-1)
          .join()
          .finish()
      )
    )

    // ---- reader round-trips for written scalars
    for (const n of int32s) {
      const bs = Writer.make().tag(1, W.Varint).int32(n).finish()
      add("roundtrip.int32", String(n), bytes(bs), attempt(() => {
        const r = Reader.make(bs)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.int32() }
      }))
    }
    const sint32Edges = [0, 1, -1, 127, -128, 16383, -16384, 2147483647, -2147483648]
    for (const n of sint32Edges) {
      const bs = Writer.make().tag(1, W.Varint).sint32(n).finish()
      add("roundtrip.sint32", String(n), bytes(bs), attempt(() => {
        const r = Reader.make(bs)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.sint32() }
      }))
      const bsF = Writer.make().tag(1, W.I32).sfixed32(n).finish()
      add("roundtrip.sfixed32", String(n), bytes(bsF), attempt(() => {
        const r = Reader.make(bsF)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.sfixed32() }
      }))
    }
    for (const n of [0, 1, 127, 128, 65535, 4294967295]) {
      const bs = Writer.make().tag(2, W.Varint).uint32(n).finish()
      add("roundtrip.uint32", String(n), bytes(bs), attempt(() => {
        const r = Reader.make(bs)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.uint32() }
      }))
      const bsF = Writer.make().tag(2, W.I32).fixed32(n).finish()
      add("roundtrip.fixed32", String(n), bytes(bsF), attempt(() => {
        const r = Reader.make(bsF)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.fixed32() }
      }))
    }
    for (const s of strings) {
      const bs = Writer.make().tag(7, W.Len).string(s).finish()
      add("roundtrip.string", JSON.stringify(s), bytes(bs), attempt(() => {
        const r = Reader.make(bs)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.string() }
      }))
    }
    for (const s of int64s) {
      const bs = Writer.make().tag(3, W.Varint).int64(BigInt(s)).finish()
      add("roundtrip.int64", s, bytes(bs), attempt(() => {
        const r = Reader.make(bs)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.int64().toString() }
      }))
    }
    const sint64Edges = ["0", "1", "-1", "127", "-128", "9223372036854775807", "-9223372036854775808"]
    for (const s of sint64Edges) {
      const bs = Writer.make().tag(3, W.Varint).sint64(BigInt(s)).finish()
      add("roundtrip.sint64", s, bytes(bs), attempt(() => {
        const r = Reader.make(bs)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.sint64().toString() }
      }))
      const bsF = Writer.make().tag(3, W.I64).sfixed64(BigInt(s)).finish()
      add("roundtrip.sfixed64", s, bytes(bsF), attempt(() => {
        const r = Reader.make(bsF)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.sfixed64().toString() }
      }))
    }
    for (const s of ["0", "1", "256", "18446744073709551615"]) {
      const bs = Writer.make().tag(4, W.Varint).uint64(BigInt(s)).finish()
      add("roundtrip.uint64", s, bytes(bs), attempt(() => {
        const r = Reader.make(bs)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.uint64().toString() }
      }))
      const bsF = Writer.make().tag(4, W.I64).fixed64(BigInt(s)).finish()
      add("roundtrip.fixed64", s, bytes(bsF), attempt(() => {
        const r = Reader.make(bsF)
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.fixed64().toString() }
      }))
    }
    for (const n of [0, -0, 1, -1, 0.5, 3.14159, Infinity, -Infinity, NaN]) {
      const label = Number.isNaN(n) ? "NaN" : n === Infinity ? "Infinity" : n === -Infinity ? "-Infinity" : Object.is(n, -0) ? "-0" : String(n)
      const bsF = Writer.make().tag(6, W.I32).float(n).finish()
      add("roundtrip.float", label, bytes(bsF), attempt(() => {
        const r = Reader.make(bsF)
        const tag = r.tag()
        const v = r.float()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), bits: Number.isNaN(v) ? "NaN" : f32Bits(v) }
      }))
      const bsD = Writer.make().tag(6, W.I64).double(n).finish()
      add("roundtrip.double", label, bytes(bsD), attempt(() => {
        const r = Reader.make(bsD)
        const tag = r.tag()
        const v = r.double()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), bits: Number.isNaN(v) ? "NaN" : f64Hex(v) }
      }))
    }
    // Non-canonical bool varints (0 -> false, any non-zero -> true)
    for (const [label, bs] of [
      ["0", [0x28, 0x00]],
      ["1", [0x28, 0x01]],
      ["2", [0x28, 0x02]],
      ["128", [0x28, 0x80, 0x01]],
      ["neg1", [0x28, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]]
    ]) {
      add("roundtrip.bool", label, bs, attempt(() => {
        const r = Reader.make(new Uint8Array(bs))
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag), value: r.bool() }
      }))
    }

    // ---- malformed / truncated / skip wire errors
    const bad = [
      [],
      [0x08],
      [0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff],
      [0x12],
      [0x12, 0x05, 0x61],
      [0xff],
      [0x00],
      [0x0e],
      [0x0f]
    ]
    for (const bs of bad) {
      add("read.tag", JSON.stringify(bs), bs, attempt(() => {
        const r = Reader.make(new Uint8Array(bs))
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag) }
      }))
    }

    const readErrCases = [
      ["trunc_int32", "int32", [0x08, 0x80]],
      ["overlong_int32", "int32", [0x08, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01]],
      ["trunc_int64", "int64", [0x18, 0x96]],
      ["trunc_fixed32", "fixed32", [0x15, 0x01, 0x02]],
      ["trunc_fixed64", "fixed64", [0x11, 0x01, 0x02, 0x03, 0x04]],
      ["trunc_string", "string", [0x3a, 0x05, 0x61, 0x62]],
      ["invalid_utf8_strict", "string_strict", [0x3a, 0x02, 0xff, 0xfe]],
      ["invalid_utf8_loose", "string_loose", [0x3a, 0x02, 0xff, 0xfe]],
      ["skip_varint", "skip", [0x08, 0x96, 0x01, 0x10, 0x05]],
      ["skip_i64", "skip", [0x09, 1, 2, 3, 4, 5, 6, 7, 8, 0x10, 0x05]],
      ["skip_len", "skip", [0x0a, 0x03, 0x61, 0x62, 0x63, 0x10, 0x05]],
      ["skip_i32", "skip", [0x0d, 1, 2, 3, 4, 0x10, 0x05]],
      ["skip_group_ok", "skip", [0x0b, 0x08, 0x01, 0x0c, 0x10, 0x05]],
      ["skip_group_nested", "skip", [0x0b, 0x13, 0x08, 0x01, 0x14, 0x0c, 0x10, 0x05]],
      ["skip_group_mismatch", "skip", [0x0b, 0x14]],
      ["skip_group_unterminated", "skip", [0x0b, 0x08, 0x01]],
      ["skip_stray_endgroup", "skip", [0x0c]]
    ]
    for (const [id, kind, bs] of readErrCases) {
      add("read.op", id, { kind, bytes: bs }, attempt(() => {
        const r = Reader.make(new Uint8Array(bs))
        const tag = r.tag()
        if (kind === "int32") return { v: r.int32() }
        if (kind === "int64") return { v: r.int64().toString() }
        if (kind === "fixed32") return { v: r.fixed32() }
        if (kind === "fixed64") return { v: r.fixed64().toString() }
        if (kind === "string") return { v: r.string() }
        if (kind === "string_strict") return { v: r.string({ validateUtf8: true }) }
        if (kind === "string_loose") return { v: r.string({ validateUtf8: false }) }
        if (kind === "skip") {
          r.skip(tag)
          return { offset: r.offset, done: r.isDone() }
        }
        throw new Error("unknown")
      }))
    }

    // ---- ProtobufMessage decode/encode parity (packed/unpacked, maps, oneof, merging, unknown fields, groups, proto2 required/closed enum, maxDepth)
    const reg = Result.getOrThrow(Descriptor.make([richProto3File, strictProto2File]))
    const richDesc = reg.getMessage("Rich")
    const strictDesc = reg.getMessage("Strict")

    const projectVal = (v) => {
      if (v === undefined || v === null) return null
      if (typeof v === "boolean" || typeof v === "number" || typeof v === "string") return v
      if (typeof v === "bigint") return v.toString()
      if (v instanceof Uint8Array) return Array.from(v)
      if (Array.isArray(v)) return v.map(projectVal)
      if (v instanceof Map) {
        const entries = Array.from(v.entries()).map(([k, val]) => [String(k), projectVal(val)])
        entries.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
        return Object.fromEntries(entries)
      }
      if (typeof v === "object") {
        const res = {}
        for (const k of Object.keys(v).sort()) {
          res[k] = projectVal(v[k])
        }
        if (v[Message.unknownFields]) {
          res["$unknown"] = Array.from(v[Message.unknownFields])
        }
        return res
      }
      return v
    }

    const msgDecodeCases = [
      ["empty", "Rich", {}, []],
      [
        "packed_nums",
        "Rich",
        {},
        bytes(Writer.make().tag(1, W.Len).fork().int32(1).int32(-2).int32(150).join().finish())
      ],
      [
        "unpacked_nums",
        "Rich",
        {},
        bytes(Writer.make().tag(1, W.Varint).int32(10).tag(1, W.Varint).int32(20).finish())
      ],
      [
        "interleaved_packed_unpacked",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(1, W.Varint).int32(1)
            .tag(1, W.Len).fork().int32(2).int32(3).join()
            .tag(1, W.Varint).int32(4)
            .finish()
        )
      ],
      [
        "packed_and_unpacked_sint32",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(2, W.Len).fork().sint32(-1).sint32(2147483647).sint32(-2147483648).join()
            .tag(2, W.Varint).sint32(-5)
            .finish()
        )
      ],
      [
        "map_scores_dup_last_wins",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(3, W.Len).fork().tag(1, W.Len).string("a").tag(2, W.Varint).int32(1).join()
            .tag(3, W.Len).fork().tag(1, W.Len).string("b").tag(2, W.Varint).int32(2).join()
            .tag(3, W.Len).fork().tag(1, W.Len).string("a").tag(2, W.Varint).int32(99).join()
            .finish()
        )
      ],
      [
        "map_missing_key_and_value_and_reordered",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(3, W.Len).fork().tag(2, W.Varint).int32(7).join()
            .tag(3, W.Len).fork().tag(1, W.Len).string("onlykey").join()
            .tag(3, W.Len).fork().tag(2, W.Varint).int32(42).tag(1, W.Len).string("rev").join()
            .finish()
        )
      ],
      [
        "map_int_keys_neg_and_dup",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(4, W.Len).fork().tag(1, W.Varint).int32(0).tag(2, W.Len).string("zero").join()
            .tag(4, W.Len).fork().tag(1, W.Varint).int32(-1).tag(2, W.Len).string("first").join()
            .tag(4, W.Len).fork().tag(1, W.Varint).int32(-1).tag(2, W.Len).string("second").join()
            .finish()
        )
      ],
      [
        "oneof_switch_last_wins",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(5, W.Varint).int32(123)
            .tag(6, W.Len).string("winner")
            .finish()
        )
      ],
      [
        "oneof_same_message_merges",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(7, W.Len).fork().tag(1, W.Varint).int32(10).join()
            .tag(7, W.Len).fork().tag(2, W.Len).string("hi").join()
            .finish()
        )
      ],
      [
        "oneof_message_then_scalar_discards",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(7, W.Len).fork().tag(1, W.Varint).int32(10).tag(2, W.Len).string("gone").join()
            .tag(5, W.Varint).int32(0)
            .finish()
        )
      ],
      [
        "singular_message_merge",
        "Rich",
        {},
        bytes(
          Writer.make()
            .tag(8, W.Len).fork().tag(1, W.Varint).int32(1).tag(2, W.Len).string("old").join()
            .tag(8, W.Len).fork().tag(2, W.Len).string("new").join()
            .finish()
        )
      ],
      [
        "open_enum_unknown_value",
        "Rich",
        {},
        bytes(Writer.make().tag(9, W.Varint).int32(99).finish())
      ],
      [
        "unknown_fields_keep",
        "Rich",
        { readUnknownFields: true },
        bytes(
          Writer.make()
            .tag(50, W.Varint).int32(7)
            .tag(51, W.Len).string("unk")
            .tag(52, W.StartGroup).tag(1, W.Varint).int32(3).tag(52, W.EndGroup)
            .finish()
        )
      ],
      [
        "unknown_fields_drop",
        "Rich",
        { readUnknownFields: false },
        bytes(
          Writer.make()
            .tag(50, W.Varint).int32(7)
            .tag(51, W.Len).string("unk")
            .tag(52, W.StartGroup).tag(1, W.Varint).int32(3).tag(52, W.EndGroup)
            .finish()
        )
      ],
      [
        "wrong_wire_type_as_unknown",
        "Rich",
        { readUnknownFields: true },
        bytes(Writer.make().tag(9, W.Len).string("not-varint").finish())
      ],
      [
        "max_depth_ok",
        "Rich",
        { maxDepth: 2 },
        bytes(
          Writer.make()
            .tag(8, W.Len).fork()
            .tag(3, W.Len).fork()
            .tag(1, W.Varint).int32(7)
            .join().join().finish()
        )
      ],
      [
        "max_depth_exceeded",
        "Rich",
        { maxDepth: 1 },
        bytes(
          Writer.make()
            .tag(8, W.Len).fork()
            .tag(3, W.Len).fork()
            .tag(1, W.Varint).int32(7)
            .join().join().finish()
        )
      ],
      [
        "proto2_required_missing",
        "Strict",
        {},
        bytes(Writer.make().tag(2, W.Varint).int32(1).finish())
      ],
      [
        "proto2_required_present",
        "Strict",
        {},
        bytes(Writer.make().tag(1, W.Varint).int32(42).tag(2, W.Varint).int32(1).finish())
      ],
      [
        "proto2_closed_enum_unknown_to_unknown_fields",
        "Strict",
        { readUnknownFields: true },
        bytes(Writer.make().tag(1, W.Varint).int32(42).tag(2, W.Varint).int32(77).finish())
      ],
      [
        "proto2_closed_enum_unknown_dropped",
        "Strict",
        { readUnknownFields: false },
        bytes(Writer.make().tag(1, W.Varint).int32(42).tag(2, W.Varint).int32(77).finish())
      ],
      [
        "corrupt_packed_truncated",
        "Rich",
        {},
        [0x0a, 0x02, 0x80, 0x80]
      ]
    ]

    for (const [id, descName, opts, bs] of msgDecodeCases) {
      const desc = descName === "Rich" ? richDesc : strictDesc
      const res = Message.decode(desc, opts)(new Uint8Array(bs))
      const decoded = Result.isSuccess(res) ? projectVal(res.success) : { raised: true }
      add("msg.decode", id, { desc: descName, opts, bytes: bs }, decoded)
      if (Result.isSuccess(res)) {
        const reenc = Message.encode(desc)(res.success)
        add(
          "msg.roundtrip",
          id,
          { desc: descName, opts, bytes: bs },
          Result.isSuccess(reenc) ? bytes(reenc.success) : { raised: true }
        )
      }
    }

    // random multi-field messages
    const r = rng(42)
    for (let i = 0; i < 40; i++) {
      const w = Writer.make()
      const fields = []
      const count = 1 + Math.floor(r() * 5)
      for (let f = 0; f < count; f++) {
        const field = 1 + Math.floor(r() * 10)
        const kind = Math.floor(r() * 4)
        if (kind === 0) {
          const n = Math.floor(r() * 100000) - 50000
          w.tag(field, W.Varint).int32(n)
          fields.push({ field, kind: "int32", n })
        } else if (kind === 1) {
          const s = `s${Math.floor(r() * 1000)}`
          w.tag(field, W.Len).string(s)
          fields.push({ field, kind: "string", s })
        } else if (kind === 2) {
          const n = Math.floor(r() * 1e6)
          w.tag(field, W.I32).fixed32(n)
          fields.push({ field, kind: "fixed32", n })
        } else {
          const b = r() > 0.5
          w.tag(field, W.Varint).bool(b)
          fields.push({ field, kind: "bool", b })
        }
      }
      add("write.random", String(i), fields, bytes(w.finish()))
    }

    return out
  }
}

