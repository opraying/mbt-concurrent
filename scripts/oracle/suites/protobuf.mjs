// Protobuf: ProtobufWriter / ProtobufReader wire encode and decode against
// Effect 4.2.0. Errors compare as {raised: true}.

export const suite = {
  name: "protobuf",
  pkg: "Protobuf",
  async cases({ load, rng }) {
    const Writer = await load("protobuf/ProtobufWriter")
    const Reader = await load("protobuf/ProtobufReader")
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
    const floats = [0, 1, -1, 0.5, -0.5, 3.14159, 1e10, -1e10, Infinity, -Infinity, NaN]
    for (const n of floats) {
      const label = Number.isNaN(n) ? "NaN" : n === Infinity ? "Infinity" : n === -Infinity ? "-Infinity" : String(n)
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

    // ---- malformed / truncated
    const bad = [
      [],
      [0x08],
      [0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff],
      [0x12],
      [0x12, 0x05, 0x61],
      [0xff]
    ]
    for (const bs of bad) {
      add("read.tag", JSON.stringify(bs), bs, attempt(() => {
        const r = Reader.make(new Uint8Array(bs))
        const tag = r.tag()
        return { field: Reader.fieldNumber(tag), wire: Reader.wireType(tag) }
      }))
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
