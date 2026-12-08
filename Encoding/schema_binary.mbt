/// - **Overlay**: raii-async — Effect 4.2 `SchemaBinary` (wire format v2) over
/// `@Schema.Schema[A]`: one-shot codecs, framed encoders, streaming parsers with
/// `max_frame_size`, channels, and the fixed-width, bytes and field-id schema
/// markers. Bytes are identical to Effect's for the schemas our JSON Schema
/// model can express (see `BinaryLayout::from_json_schema`).

///|
/// Namespace for Effect `SchemaBinary` codecs, framed encoders and parsers,
/// channels and schema markers.
pub(all) struct SchemaBinary {}

///|
/// One-shot binary codec for a `@Schema.Schema[A]` (Effect
/// `SchemaBinary.toCodec`): each value is one complete frame.
pub struct BinaryCodec[A] {
  priv schema : @Schema.Schema[A]
  priv layout : BinaryLayout
  priv fingerprint : Bool
  priv strict : Bool
}

///|
/// Connection-scoped frame writer (Effect `SchemaBinary.encoder`), with the
/// optional connection string dictionary.
pub struct BinaryEncoder[A] {
  priv schema : @Schema.Schema[A]
  priv layout : BinaryLayout
  priv fingerprint : Bool
  priv dict : DictWrite?
}

///|
/// Stateful parser of concatenated frames (Effect `SchemaBinary.parser`).
/// After an error the parser is spent; values decoded before the error in the
/// same chunk are returned first and the error is raised by the next call.
pub struct BinaryParser[A] {
  priv schema : @Schema.Schema[A]
  priv layout : BinaryLayout
  priv fingerprint : Bool
  priv strict : Bool
  priv max_frame_size : Int32?
  priv dict : Map[Int32, DictSlot]?
  priv mut pending : Array[Byte]
  priv mut spent : Bool
  priv mut stashed : EncodingError?
}

///|
fn sb_schema_encode_error(e : Error) -> EncodingError {
  EncodingError::encode(module_name="SchemaBinary", "\{e}")
}

///|
fn sb_schema_decode_error(e : Error) -> EncodingError {
  EncodingError::decode(module_name="SchemaBinary", "\{e}")
}

///|
fn[A] to_json_value(
  schema : @Schema.Schema[A],
  value : A,
) -> Json raise EncodingError {
  schema.encode(value) catch {
    e => raise sb_schema_encode_error(e)
  }
}

///|
fn[A] from_json_value(
  schema : @Schema.Schema[A],
  json : Json,
) -> A raise EncodingError {
  schema.decode(json) catch {
    e => raise sb_schema_decode_error(e)
  }
}

///|
/// Codec in default mode (`fingerprint=false`, envelope `0x20`) or fingerprint
/// mode (`fingerprint=true`, envelope `0x21` + 8-byte layout fingerprint,
/// positional structs and unions) (Effect `SchemaBinary.toCodec`).
pub fn[A] SchemaBinary::to_codec(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
) -> BinaryCodec[A] {
  {
    schema,
    layout: BinaryLayout::from_schema(schema),
    fingerprint,
    strict: false,
  }
}

///|
/// Default-mode codec that rejects unknown fields, union members and wire
/// kinds on decode (Effect `SchemaBinary.toCodecStrict`).
pub fn[A] SchemaBinary::to_codec_strict(
  schema : @Schema.Schema[A],
) -> BinaryCodec[A] {
  {
    schema,
    layout: BinaryLayout::from_schema(schema),
    fingerprint: false,
    strict: true,
  }
}

///|
/// Codec used by RPC payload holes (Effect `SchemaBinary.toCodecDirect`); it
/// writes the same bytes as `to_codec`.
pub fn[A] SchemaBinary::to_codec_direct(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
) -> BinaryCodec[A] {
  SchemaBinary::to_codec(schema, fingerprint~)
}

///|
/// Json-level codec over an explicit layout (fingerprint and strict as in
/// `SchemaBinary::to_codec` / `to_codec_strict`).
pub fn BinaryLayout::codec(
  self : BinaryLayout,
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
) -> BinaryCodec[Json] {
  { schema: @Schema.Schema::json(), layout: self, fingerprint, strict, }
}

///|
/// Encode one value as a complete frame.
pub fn[A] BinaryCodec::encode(
  self : BinaryCodec[A],
  value : A,
) -> Bytes raise EncodingError {
  let c = compile_layout(self.layout)
  let json = to_json_value(self.schema, value)
  encode_frames(c, [json], self.fingerprint, None)
}

///|
/// Decode exactly one complete frame.
pub fn[A] BinaryCodec::decode(
  self : BinaryCodec[A],
  bytes : BytesView,
) -> A raise EncodingError {
  let c = compile_layout(self.layout)
  let json = decode_one_shot(c, bytes, self.fingerprint, self.strict)
  from_json_value(self.schema, json)
}

///|
/// Encode one value as a frame (Effect `SchemaBinary.encodeUnknownSync`).
pub fn[A] SchemaBinary::encode_unknown_sync(
  schema : @Schema.Schema[A],
  value : A,
  fingerprint~ : Bool = false,
) -> Bytes raise EncodingError {
  SchemaBinary::to_codec(schema, fingerprint~).encode(value)
}

///|
/// Encode values as concatenated frames; no values give empty bytes (Effect
/// `SchemaBinary.encodeManyUnknownSync`).
pub fn[A] SchemaBinary::encode_many_unknown_sync(
  schema : @Schema.Schema[A],
  values : ArrayView[A],
  fingerprint~ : Bool = false,
) -> Bytes raise EncodingError {
  SchemaBinary::encoder(schema, fingerprint~).encode_many(values)
}

///|
/// Frame writer for a schema (Effect `SchemaBinary.encoder`). With
/// `dictionary=true` repeated strings of a string slot are written as
/// references; the matching parser must also use `dictionary=true`.
pub fn[A] SchemaBinary::encoder(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  dictionary~ : Bool = false,
) -> BinaryEncoder[A] {
  {
    schema,
    layout: BinaryLayout::from_schema(schema),
    fingerprint,
    dict: if dictionary {
      Some({ slots: Map([]), marks: [], frame: 0, })
    } else {
      None
    },
  }
}

///|
/// Json-level frame writer over an explicit layout.
pub fn BinaryLayout::encoder(
  self : BinaryLayout,
  fingerprint~ : Bool = false,
  dictionary~ : Bool = false,
) -> BinaryEncoder[Json] {
  {
    schema: @Schema.Schema::json(),
    layout: self,
    fingerprint,
    dict: if dictionary {
      Some({ slots: Map([]), marks: [], frame: 0, })
    } else {
      None
    },
  }
}

///|
/// Encode one value as a frame.
pub fn[A] BinaryEncoder::encode(
  self : BinaryEncoder[A],
  value : A,
) -> Bytes raise EncodingError {
  let c = compile_layout(self.layout)
  let json = to_json_value(self.schema, value)
  encode_frames(c, [json], self.fingerprint, self.dict)
}

///|
/// Encode values as concatenated frames in one buffer; no values give empty
/// bytes.
pub fn[A] BinaryEncoder::encode_many(
  self : BinaryEncoder[A],
  values : ArrayView[A],
) -> Bytes raise EncodingError {
  let c = compile_layout(self.layout)
  let jsons : Array[Json] = []
  for v in values {
    jsons.push(to_json_value(self.schema, v))
  }
  encode_frames(c, jsons, self.fingerprint, self.dict)
}

///|
/// Streaming frame parser for a schema (Effect `SchemaBinary.parser`). A frame
/// whose declared length exceeds `max_frame_size` fails the parser; omit it for
/// no limit (Effect's default). `strict=true` rejects unknown fields like
/// `to_codec_strict` (an extension; Effect parsers are never strict).
pub fn[A] SchemaBinary::parser(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
  dictionary~ : Bool = false,
  max_frame_size? : Int32,
) -> BinaryParser[A] {
  {
    schema,
    layout: BinaryLayout::from_schema(schema),
    fingerprint,
    strict,
    max_frame_size,
    dict: if dictionary {
      Some(Map([]))
    } else {
      None
    },
    pending: [],
    spent: false,
    stashed: None,
  }
}

///|
/// Json-level streaming parser over an explicit layout.
pub fn BinaryLayout::parser(
  self : BinaryLayout,
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
  dictionary~ : Bool = false,
  max_frame_size? : Int32,
) -> BinaryParser[Json] {
  {
    schema: @Schema.Schema::json(),
    layout: self,
    fingerprint,
    strict,
    max_frame_size,
    dict: if dictionary {
      Some(Map([]))
    } else {
      None
    },
    pending: [],
    spent: false,
    stashed: None,
  }
}

///|
priv enum FrameHeader {
  NeedMore
  Header(Int32, Int32)
  BadHeader(String, String)
}

///|
fn peek_frame_header(buf : BytesView, pos : Int32) -> FrameHeader {
  let buffered = buf.length() - pos
  let mut value = 0UL
  for i in 0..<10 {
    if i >= buffered {
      return NeedMore
    }
    let b = buf[pos + i]
    value = value | ((b.to_uint64() & 0x7FUL) << (i * 7))
    if (b.to_int() & 0x80) == 0 {
      if value > MAX_SAFE_INTEGER {
        return BadHeader("safe integer length", value.to_string() + "n")
      }
      if value > 0x7FFFFFFFUL {
        return BadHeader("frame within maxFrameSize", value.to_string())
      }
      return Header(i + 1, value.to_int())
    }
  }
  BadHeader("uvarint", sb_format_u8(buf[pos:pos + 10]))
}

///|
fn[A] BinaryParser::fail_with(
  self : BinaryParser[A],
  err : EncodingError,
  out : Array[A],
) -> Array[A] raise EncodingError {
  self.spent = true
  self.pending = []
  if out.is_empty() {
    raise err
  }
  self.stashed = Some(err)
  out
}

///|
/// Feed a chunk and return the values of every frame it completes.
pub fn[A] BinaryParser::feed(
  self : BinaryParser[A],
  chunk : BytesView,
) -> Array[A] raise EncodingError {
  if self.stashed is Some(e) {
    self.stashed = None
    raise e
  }
  if self.spent {
    raise sb_invalid("parser is spent")
  }
  let c = compile_layout(self.layout)
  let out : Array[A] = []
  let direct = self.pending.is_empty()
  let buf : BytesView = if direct {
    chunk
  } else {
    for b in chunk {
      self.pending.push(b)
    }
    // Wait for a complete frame without copying the whole buffer each time.
    let head = Bytes::from_array(
      self.pending[:if self.pending.length() < 10 {
        self.pending.length()
      } else {
        10
      }],
    )
    match peek_frame_header(head[:], 0) {
      NeedMore => return out
      Header(h, n) =>
        if n != 0 &&
          !(self.max_frame_size is Some(m) && n > m) &&
          h + n > self.pending.length() {
          return out
        }
      BadHeader(_) => ()
    }
    Bytes::from_array(self.pending)[:]
  }
  let mut pos = 0
  while true {
    match peek_frame_header(buf, pos) {
      NeedMore => break
      BadHeader(expected, got) =>
        return self.fail_with(sb_invalid(expected, got~), out)
      Header(header_len, frame_len) => {
        if frame_len == 0 {
          return self.fail_with(
            sb_invalid("nonzero frame length", got="0"),
            out,
          )
        }
        if self.max_frame_size is Some(m) && frame_len > m {
          return self.fail_with(
            sb_invalid("frame within maxFrameSize", got=frame_len.to_string()),
            out,
          )
        }
        if header_len + frame_len > buf.length() - pos {
          break
        }
        let start = pos + header_len
        let r : BReader = {
          buf,
          pos: start,
          end: start + frame_len,
          nesting: 0,
          positional: self.fingerprint,
          reject_unknown: self.strict,
          intern: None,
          dict: self.dict,
          path: [],
        }
        let value = (fn() raise EncodingError {
          from_json_value(self.schema, decode_frame_body(c, r))
        })() catch {
          e => return self.fail_with(e, out)
        }
        out.push(value)
        pos = start + frame_len
      }
    }
  }
  let rest : Array[Byte] = []
  for i in pos..<buf.length() {
    rest.push(buf[i])
  }
  self.pending = rest
  out
}

///|
/// Finish the stream: raise a stashed error, or fail when a partial frame is
/// left. The parser is spent afterwards.
pub fn[A] BinaryParser::end(self : BinaryParser[A]) -> Unit raise EncodingError {
  if self.stashed is Some(e) {
    self.stashed = None
    raise e
  }
  if self.spent {
    raise sb_invalid("parser is spent")
  }
  self.spent = true
  let leftover = self.pending
  self.pending = []
  if leftover.length() > 0 {
    raise sb_invalid(
      "complete value",
      got=sb_format_u8(Bytes::from_array(leftover)[:]),
    )
  }
}

///|
/// Channel encoding each upstream chunk of values into one buffer of frames
/// (Effect `SchemaBinary.encode`).
pub fn[A] SchemaBinary::encode(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  dictionary~ : Bool = false,
) -> @Stream.Channel[Bytes, A, EncodingError, EncodingError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let enc = SchemaBinary::encoder(schema, fingerprint~, dictionary~)
    async fn() -> @Stream.ChannelStep[Bytes, EncodingError, Unit] noraise {
      match upstream.next() {
        Emit(items) => {
          let bytes = enc.encode_many(items) catch {
            err => return Halt(@Concurrent.Cause::fail(err))
          }
          Emit([bytes])
        }
        Done(_) => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Channel parsing byte chunks into values (Effect `SchemaBinary.decode`).
pub fn[A] SchemaBinary::decode(
  schema : @Schema.Schema[A],
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
  dictionary~ : Bool = false,
  max_frame_size? : Int32,
) -> @Stream.Channel[A, Bytes, EncodingError, EncodingError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let p = SchemaBinary::parser(
      schema,
      fingerprint~,
      strict~,
      dictionary~,
      max_frame_size?,
    )
    let mut done = false
    async fn() -> @Stream.ChannelStep[A, EncodingError, Unit] noraise {
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(chunks) => {
            let out : Array[A] = []
            for chunk in chunks {
              let vals = p.feed(chunk) catch {
                err => {
                  done = true
                  return Halt(@Concurrent.Cause::fail(err))
                }
              }
              for v in vals {
                out.push(v)
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(_) => {
            done = true
            let _ = p.end() catch {
              err => return Halt(@Concurrent.Cause::fail(err))
            }
            return Done(())
          }
          Halt(cause) => {
            done = true
            return Halt(cause)
          }
        }
      }
      Done(())
    }
  })
}

///|
/// Wrap a byte transport with SchemaBinary encoding on input and decoding on
/// output (Effect `SchemaBinary.duplex`).
pub fn[In, Out] SchemaBinary::duplex(
  transport : @Stream.Channel[
    Bytes,
    Bytes,
    EncodingError,
    EncodingError,
    Unit,
    Unit,
  ],
  input_schema~ : @Schema.Schema[In],
  output_schema~ : @Schema.Schema[Out],
  fingerprint~ : Bool = false,
  strict~ : Bool = false,
  dictionary~ : Bool = false,
  max_frame_size? : Int32,
) -> @Stream.Channel[Out, In, EncodingError, EncodingError, Unit, Unit] {
  SchemaBinary::encode(input_schema, fingerprint~, dictionary~)
  .pipe_to_or_fail(transport)
  .pipe_to_or_fail(
    SchemaBinary::decode(
      output_schema,
      fingerprint~,
      strict~,
      dictionary~,
      max_frame_size?,
    ),
  )
}

///|
fn[A] with_binary_marker(
  schema : @Schema.Schema[A],
  key : String,
  value : Json,
) -> @Schema.Schema[A] {
  let json_schema = match schema.to_json_schema() {
    Object(m) => {
      let copy : Map[String, Json] = Map([])
      for k, v in m {
        copy[k] = v
      }
      copy[key] = value
      Json::object(copy)
    }
    other => other
  }
  @Schema.Schema::declare_(
    decode=j => schema.decode(j),
    encode=a => schema.encode(a),
    json_schema~,
  )
}

///|
/// Give a struct property an explicit binary field id (Effect
/// `SchemaBinary.fieldId`), recorded as `x-effect-binary-field-id` in the
/// JSON Schema. Ids must be in `1..=2147483647` and unique per struct.
pub fn[A] SchemaBinary::field_id(
  schema : @Schema.Schema[A],
  id : Int32,
) -> @Schema.Schema[A] {
  with_binary_marker(
    schema,
    "x-effect-binary-field-id",
    Json::number(id.to_double()),
  )
}

///|
/// Signed 32-bit integer written as 4 little-endian bytes (Effect
/// `SchemaBinary.int32`).
pub fn SchemaBinary::int32() -> @Schema.Schema[Int32] {
  with_binary_marker(@Schema.Schema::int(), "x-effect-binary", "i32")
}

///|
/// Unsigned 32-bit integer written as 4 little-endian bytes (Effect
/// `SchemaBinary.uint32`).
pub fn SchemaBinary::uint32() -> @Schema.Schema[Int64] {
  with_binary_marker(
    @Schema.Schema::int64().check(
      @Schema.is_between(minimum=0L, maximum=4294967295L),
    ),
    "x-effect-binary",
    "u32",
  )
}

///|
/// Signed 64-bit integer written as 8 little-endian bytes (Effect
/// `SchemaBinary.int64`).
pub fn SchemaBinary::int64() -> @Schema.Schema[Int64] {
  with_binary_marker(@Schema.Schema::int64(), "x-effect-binary", "i64")
}

///|
/// Unsigned 64-bit integer written as 8 little-endian bytes (Effect
/// `SchemaBinary.uint64`).
pub fn SchemaBinary::uint64() -> @Schema.Schema[@bigint.BigInt] {
  let max_u64 = @bigint.BigInt::from_uint64(18446744073709551615UL)
  let zero = @bigint.BigInt::from_int(0)
  with_binary_marker(
    @Schema.Schema::bigint().filter(
      fn(v) { v >= zero && v <= max_u64 },
      expected="uint64",
      message="Expected an unsigned 64-bit integer between 0 and 18446744073709551615",
    ),
    "x-effect-binary",
    "u64",
  )
}

///|
/// Raw bytes written as-is (Effect `Schema.Uint8Array`); base64 text in JSON.
pub fn SchemaBinary::bytes() -> @Schema.Schema[Bytes] {
  @Schema.Schema::declare_(
    decode=fn(j : Json) -> Bytes raise {
      guard j is String(s) else { fail("Expected a base64 string") }
      Base64::decode(s)
    },
    encode=fn(b : Bytes) { Json::string(Base64::encode(b[:])) },
    expected="Uint8Array",
    json_schema={
      "type": "string",
      "contentEncoding": "base64",
      "x-effect-binary": "bytes",
    },
  )
}
