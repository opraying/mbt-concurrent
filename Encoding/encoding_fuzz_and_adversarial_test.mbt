///|
#derive(Eq, @debug.Debug)
priv struct FuzzBinaryRecord {
  id : Int64
  score : Double
  active : Bool
  label : String
  raw : Bytes
  note : String?
  tags : Array[String]
  meta : Map[String, Int64]
  choice : FuzzChoice
}

///|
#derive(Eq, @debug.Debug)
priv enum FuzzChoice {
  Alpha(String)
  Beta(Int64)
}

///|
fn fuzz_choice_schema() -> @Schema.Schema[FuzzChoice] {
  let alpha = @Schema.Schema::tagged_struct(
    "alpha",
    @Schema.Fields::one(
      @Schema.Field::required("text", @Schema.Schema::string()),
    ),
    tag_key="kind",
  ).variant(s => FuzzChoice::Alpha(s), c => {
    match c {
      Alpha(s) => Some(s)
      Beta(_) => None
    }
  })
  let beta = @Schema.Schema::tagged_struct(
    "beta",
    @Schema.Fields::one(
      @Schema.Field::required("num", @Encoding.SchemaBinary::int64()),
    ),
    tag_key="kind",
  ).variant(n => FuzzChoice::Beta(n), c => {
    match c {
      Beta(n) => Some(n)
      Alpha(_) => None
    }
  })
  @Schema.Schema::tagged_union(
    [("alpha", alpha), ("beta", beta)][:],
    tag_key="kind",
  )
}

///|
fn fuzz_binary_record_schema() -> @Schema.Schema[FuzzBinaryRecord] {
  let inner = @Schema.Schema::struct8(
    @Schema.Field::required("id", @Encoding.SchemaBinary::int64()),
    @Schema.Field::required("score", @Schema.Schema::double()),
    @Schema.Field::required("active", @Schema.Schema::bool()),
    @Schema.Field::required("label", @Schema.Schema::string()),
    @Schema.Field::required("raw", @Schema.Schema::bytes_from_base64()),
    @Schema.Field::required(
      "note",
      @Schema.Schema::nullable(@Schema.Schema::string()),
    ),
    @Schema.Field::required(
      "tags",
      @Schema.Schema::array(@Schema.Schema::string()),
    ),
    @Schema.Field::required(
      "meta",
      @Schema.Schema::record(@Encoding.SchemaBinary::int64()),
    ),
    build=(id, score, active, label, raw, note, tags, meta) => {
      (id, score, active, label, raw, note, tags, meta)
    },
    deconstruct=t => t,
  )
  @Schema.Schema::struct2(
    @Schema.Field::required("core", inner),
    @Schema.Field::required("choice", fuzz_choice_schema()),
    build=fn(core, choice) {
      let (id, score, active, label, raw, note, tags, meta) = core
      { id, score, active, label, raw, note, tags, meta, choice, }
    },
    deconstruct=fn(r) {
      (
        (r.id, r.score, r.active, r.label, r.raw, r.note, r.tags, r.meta),
        r.choice,
      )
    },
  )
}

///|
fn fuzz_gen_bytes(max_len~ : Int32 = 48) -> @Testing.Gen[Bytes] {
  @Testing.Gen::array_of(@Testing.Gen::int_between(0, 255), max_len~).map(fn(
    xs,
  ) {
    let arr : FixedArray[Byte] = FixedArray::make(xs.length(), b'\x00')
    for i in 0..<xs.length() {
      arr[i] = xs[i].to_byte()
    }
    Bytes::from_array(arr)
  })
}

///|
fn fuzz_gen_adversarial_char() -> @Testing.Gen[Char] {
  let pool : Array[Char] = [
    'a', 'Z', '0', '9', ' ', '\t', '\r', '\n', ',', '"', '\'', '\\', '/', '*', '#',
    ';', ':', '=', '[', ']', '{', '}', '<', '>', '!', '?', '&', '-', '_', '+', '.',
    '~', '|', '\u{00}', '\u{07}', '\u{1f}', 'é', '中', '🚀', '🎉',
  ]
  @Testing.Gen::one_of(pool[:])
}

///|
fn fuzz_gen_adversarial_string(max_len~ : Int32 = 40) -> @Testing.Gen[String] {
  @Testing.Gen::string_of(fuzz_gen_adversarial_char(), max_len~)
}

///|
fn fuzz_gen_csv_cell() -> @Testing.Gen[String] {
  let cell_chars : Array[Char] = [
    'a', 'b', '1', ' ', ',', '"', '\r', '\n', ';', '🚀', '🎉', 'é', '\\',
  ]
  @Testing.Gen::frequency(
    [
      (2, @Testing.Gen::constant("")),
      (2, @Testing.Gen::constant("\r\n")),
      (2, @Testing.Gen::constant("a,b\"c\r\n🚀")),
      (
        6,
        @Testing.Gen::string_of(@Testing.Gen::one_of(cell_chars[:]), max_len=14),
      ),
    ][:],
  )
}

///|
fn fuzz_gen_csv_table() -> @Testing.Gen[Array[Array[String]]] {
  let row_gen = @Testing.Gen::non_empty_array_of(fuzz_gen_csv_cell(), max_len=5)
  @Testing.Gen::array_of(row_gen, max_len=6)
}

///|
fn fuzz_gen_json_value(depth~ : Int32 = 2) -> @Testing.Gen[@json.Json] {
  let text_chars : Array[Char] = [
    'a', 'z', '0', ' ', ',', '"', '\\', '[', ']', '{', '}', '\r', '\n', 'é', '🚀',
    '🎉',
  ]
  let str_gen = @Testing.Gen::string_of(
    @Testing.Gen::one_of(text_chars[:]),
    max_len=12,
  )
  let leaf = @Testing.Gen::choice_gen(
    [
      @Testing.Gen::constant(@json.Json::null()),
      @Testing.Gen::bool().map(b => @json.Json::boolean(b)),
      @Testing.Gen::int_between(-10000, 10000).map(n => {
        @json.Json::number(n.to_double())
      }),
      str_gen.map(s => @json.Json::string(s)),
    ][:],
  )
  if depth <= 0 {
    return leaf
  }
  let child = fuzz_gen_json_value(depth=depth - 1)
  let arr_gen = @Testing.Gen::array_of(child, max_len=4).map(xs => {
    @json.Json::array(xs)
  })
  let key_gen = @Testing.Gen::one_of(["k", "msg", "a[b]", "🚀", "n"][:])
  let obj_gen = @Testing.Gen::array_of(
    @Testing.Gen::zip(key_gen, child),
    max_len=3,
  ).map(fn(pairs) {
    let m : Map[String, @json.Json] = Map([])
    for pair in pairs {
      m.set(pair.0, pair.1)
    }
    @json.Json::object(m)
  })
  @Testing.Gen::frequency([(5, leaf), (2, arr_gen), (2, obj_gen)][:])
}

///|
fn fuzz_split_bytes_var(bytes : Bytes, seed : UInt64) -> Array[Bytes] {
  let out : Array[Bytes] = []
  let mut i = 0
  let mut state = seed ^ 0x9E3779B97F4A7C15UL
  while i < bytes.length() {
    state = state * 6364136223846793005UL + 1442695040888963407UL
    let step = ((state >> 33) % 7UL).to_int() + 1 // 1..7 bytes
    let end = if i + step < bytes.length() { i + step } else { bytes.length() }
    out.push(bytes[i:end].to_owned())
    i = end
  }
  out
}

///|
fn fuzz_split_string_var(s : String, seed : UInt64) -> Array[String] {
  let chars = s.to_array()
  let out : Array[String] = []
  let mut i = 0
  let mut state = seed ^ 0x517CC1B727220A95UL
  while i < chars.length() {
    state = state * 6364136223846793005UL + 1442695040888963407UL
    let step = ((state >> 33) % 7UL).to_int() + 1 // 1..7 chars
    let end = if i + step < chars.length() { i + step } else { chars.length() }
    out.push(String::from_array(chars[i:end]))
    i = end
  }
  out
}

///|
fn fuzz_flip_byte(bytes : Bytes, index : Int32, mask : Byte) -> Bytes {
  let arr : FixedArray[Byte] = FixedArray::make(bytes.length(), b'\x00')
  for i in 0..<bytes.length() {
    arr[i] = bytes[i]
  }
  arr[index] = (arr[index].to_int() ^ mask.to_int()).to_byte()
  Bytes::from_array(arr)
}

///|
fn fuzz_repeat(s : String, n : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<n {
    buf.write_string(s)
  }
  buf.to_string()
}

///|
fn fuzz_write_u32_le(arr : FixedArray[Byte], off : Int32, v : UInt32) -> Unit {
  arr[off] = (v & 0xFFU).to_byte()
  arr[off + 1] = ((v >> 8) & 0xFFU).to_byte()
  arr[off + 2] = ((v >> 16) & 0xFFU).to_byte()
  arr[off + 3] = ((v >> 24) & 0xFFU).to_byte()
}

///|
fn fuzz_find_bytes(haystack : Bytes, needle : Bytes) -> Int32 {
  if needle.length() == 0 || needle.length() > haystack.length() {
    return -1
  }
  let limit = haystack.length() - needle.length()
  for i in 0..<=limit {
    let mut ok = true
    for j in 0..<needle.length() {
      if haystack[i + j] != needle[j] {
        ok = false
        break
      }
    }
    if ok {
      return i
    }
  }
  -1
}

///|
fn fuzz_tar_block(
  name : String,
  typeflag : Byte,
  raw_size_field : Bytes,
) -> Bytes {
  let block : FixedArray[Byte] = FixedArray::make(512, b'\x00')
  let nb = @utf8.encode(name)
  for i in 0..<nb.length() {
    if i < 100 {
      block[i] = nb[i]
    }
  }
  let mode = b"0000644\x00"
  for i in 0..<8 {
    block[100 + i] = mode[i]
  }
  let zero8 = b"0000000\x00"
  for i in 0..<8 {
    block[108 + i] = zero8[i]
    block[116 + i] = zero8[i]
  }
  for i in 0..<raw_size_field.length() {
    if i < 12 {
      block[124 + i] = raw_size_field[i]
    }
  }
  for i in 0..<11 {
    block[136 + i] = b'0'
  }
  for i in 148..<156 {
    block[i] = b' '
  }
  block[156] = typeflag
  let magic = b"ustar\x0000"
  for i in 0..<8 {
    block[257 + i] = magic[i]
  }
  let mut sum = 0
  for i in 0..<512 {
    sum += block[i].to_int()
  }
  let mut cur = sum
  for i in 0..<6 {
    block[148 + 5 - i] = (48 + (cur & 7)).to_byte()
    cur = cur >> 3
  }
  block[154] = b'\x00'
  block[155] = b' '
  Bytes::from_array(block)
}

// =============================================================================
// 1. Base64 / Base64Url / Hex Property & Adversarial Fuzz Tests
// =============================================================================

///|
test "Fuzz Base64, Base64Url (padded & unpadded), Hex: arbitrary Bytes roundtrip properties" {
  let bytes_gen = fuzz_gen_bytes(max_len=64)

  let r_b64 = @Testing.check(
    bytes_gen,
    fn(bs) {
      let enc = @Encoding.Base64::encode(bs)
      let dec = @Encoding.Base64::decode(enc) catch { _ => return false }
      let unpad = @Encoding.Base64::encode_unpadded(bs)
      let dec_lenient = @Encoding.Base64::decode_lenient(unpad) catch {
        _ => return false
      }
      dec == bs && dec_lenient == bs
    },
    runs=200,
    seed=1001UL,
  )
  assert_true(r_b64.is_passed())

  let r_b64u = @Testing.check(
    bytes_gen,
    fn(bs) {
      let unpad = @Encoding.Base64Url::encode(bs)
      let padded = @Encoding.Base64Url::encode_padded(bs)
      let d1 = @Encoding.Base64Url::decode(unpad) catch { _ => return false }
      let d2 = @Encoding.Base64Url::decode(padded) catch { _ => return false }
      let d3 = @Encoding.Base64::decode_lenient(unpad) catch {
        _ => return false
      }
      d1 == bs && d2 == bs && d3 == bs
    },
    runs=200,
    seed=1002UL,
  )
  assert_true(r_b64u.is_passed())

  let r_hex = @Testing.check(
    bytes_gen,
    fn(bs) {
      let enc = @Encoding.Hex::encode(bs)
      let dec = @Encoding.Hex::decode(enc) catch { _ => return false }
      dec == bs
    },
    runs=200,
    seed=1003UL,
  )
  assert_true(r_hex.is_passed())
}

///|
test "Fuzz Base64, Base64Url, Hex: corrupted ASCII and UTF-8 strings return EncodingError without panic" {
  let r_corrupt = @Testing.check(
    fuzz_gen_adversarial_string(max_len=48),
    fn(s) {
      // Every decoder must either return valid bytes or raise typed EncodingError (never panic).
      let _ = try {
        let _ = @Encoding.Base64::decode(s)
        true
      } catch {
        @Encoding.EncodingError(kind=Decode, module_name="Base64", ..) => true
        _ => return false
      }
      let _ = try {
        let _ = @Encoding.Base64::decode_lenient(s)
        true
      } catch {
        @Encoding.EncodingError(kind=Decode, module_name="Base64", ..) => true
        _ => return false
      }
      let _ = try {
        let _ = @Encoding.Base64::decode_string(s)
        true
      } catch {
        @Encoding.EncodingError(kind=Decode, module_name="Base64", ..) => true
        _ => return false
      }
      let _ = try {
        let _ = @Encoding.Base64Url::decode(s)
        true
      } catch {
        @Encoding.EncodingError(kind=Decode, module_name="Base64Url", ..) =>
          true
        _ => return false
      }
      let _ = try {
        let _ = @Encoding.Base64Url::decode_string(s)
        true
      } catch {
        @Encoding.EncodingError(kind=Decode, module_name="Base64Url", ..) =>
          true
        _ => return false
      }
      let _ = try {
        let _ = @Encoding.Hex::decode(s)
        true
      } catch {
        @Encoding.EncodingError(kind=Decode, module_name="Hex", ..) => true
        _ => return false
      }
      let _ = try {
        let _ = @Encoding.Hex::decode_string(s)
        true
      } catch {
        @Encoding.EncodingError(kind=Decode, module_name="Hex", ..) => true
        _ => return false
      }
      true
    },
    runs=200,
    seed=1004UL,
  )
  assert_true(r_corrupt.is_passed())

  // Explicit invalid UTF-8 / emoji inputs to Hex and Base64
  for bad in ["🚀", "🚀a", "ff🚀", "\u{00}\u{00}", "GG", "aGVsbG8🚀"] {
    let h_err = try {
      let _ = @Encoding.Hex::decode(bad)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Hex", ..) => true
      _ => false
    }
    assert_true(h_err)
  }
}

// =============================================================================
// 2. Csv Property & Streaming 1-byte / 3-byte Chunk Fuzz Tests
// =============================================================================

///|
test "Fuzz Csv: arbitrary 2D tables with commas, quotes, CRLF, empty cells, emojis roundtrip" {
  let r_csv = @Testing.check(
    fuzz_gen_csv_table(),
    fn(table) {
      let formatted = @Encoding.Csv::format_rows(table[:])
      let parsed = @Encoding.Csv::parse_rows(formatted) catch {
        _ => return false
      }
      parsed == table
    },
    runs=200,
    seed=2001UL,
  )
  assert_true(r_csv.is_passed())
}

///|
async test "Fuzz Csv: streaming decode across 1-byte and 3-byte UTF-8 chunks + malformed CsvError checks" {
  let samples = fuzz_gen_csv_table().sample(seed=2002UL, count=150)
  for idx in 0..<samples.length() {
    let table = samples[idx]
    let csv_bytes = @utf8.encode(@Encoding.Csv::format_rows(table[:]))
    let chunk_size = if idx % 2 == 0 { 1 } else { 3 }
    let chunks = split_bytes_chunks(csv_bytes, chunk_size)
    let res = @Stream.Stream::from_view(chunks[:])
      .pipe_through_channel(@Encoding.Csv::decode())
      .run_collect()
    assert_eq(res, @Concurrent.Outcome::Success(table))
  }

  // Adversarial malformed CSV inputs return CsvError cleanly
  for
    bad in ["a,\"unclosed", "a,b\"c", "\"ok\"extra,1", "\"a\"\"b", "x,\"y\r\n"] {
    let failed = try {
      let _ = @Encoding.Csv::parse_rows(bad)
      false
    } catch {
      @Encoding.CsvError(kind=Syntax, ..) => true
      _ => false
    }
    assert_true(failed)
  }

  // Invalid UTF-8 bytes split 1 byte at a time yield InvalidUtf8
  let bad_utf8 = [b"\xf0", b"\x9f", b"\x9a"]
  let utf8_res = @Stream.Stream::from_view(bad_utf8[:])
    .pipe_through_channel(@Encoding.Csv::decode())
    .run_collect()
  match utf8_res {
    Failure(err) => assert_eq(err.kind(), @Encoding.CsvErrorKind::InvalidUtf8)
    other => fail("expected InvalidUtf8, got \{other}")
  }

  // Record size limit enforced across 1-byte chunks
  let over_rec = @Stream.Stream::from_view(
      split_bytes_chunks(@utf8.encode("a,\"🚀1234567890\"\r\n"), 1)[:],
    )
    .pipe_through_channel(@Encoding.Csv::decode(max_record_size=6))
    .run_collect()
  match over_rec {
    Failure(err) => assert_eq(err.kind(), @Encoding.CsvErrorKind::RecordSize)
    other => fail("expected RecordSize, got \{other}")
  }
}

// =============================================================================
// 3. Ndjson, JsonArray, & Sse Streaming Chunk-Boundary Fuzz Tests
// =============================================================================

///|
async test "Fuzz Ndjson: streaming encode/decode across 1..7-byte chunks splitting emojis and CRLF + malformed/oversize rejection" {
  let list_gen = @Testing.Gen::array_of(fuzz_gen_json_value(depth=2), max_len=6)
  let samples = list_gen.sample(seed=3001UL, count=150)
  for idx in 0..<samples.length() {
    let items = samples[idx]
    let encoded = @Stream.Stream::from_view(items[:])
      .pipe_through_channel(@Encoding.Ndjson::encode())
      .mk_bytes()
      .value_option()
      .unwrap()
    let chunks = fuzz_split_bytes_var(encoded, 3001UL + idx.to_uint64())
    let decoded = @Stream.Stream::from_view(chunks[:])
      .pipe_through_channel(@Encoding.Ndjson::decode())
      .run_collect()
    assert_eq(decoded, @Concurrent.Outcome::Success(items))
  }

  // Explicit 1-byte split through 4-byte emoji + CRLF
  let crlf_emoji = @utf8.encode("{\"e\":\"🚀\"}\r\n{\"f\":\"🎉\"}\r\n")
  let one_byte_res = @Stream.Stream::from_view(
      split_bytes_chunks(crlf_emoji, 1)[:],
    )
    .pipe_through_channel(@Encoding.Ndjson::decode())
    .run_collect()
  match one_byte_res {
    Success(xs) => assert_eq(xs.length(), 2)
    other => fail("expected 2 NDJSON items, got \{other}")
  }

  // Malformed JSON and oversize line rejection
  for bad in ["{bad}\n", "[1,2\n", "{\"a\":\n", "not-json"] {
    let res = @Stream.Stream::from_view(
        split_bytes_chunks(@utf8.encode(bad), 2)[:],
      )
      .pipe_through_channel(@Encoding.Ndjson::decode())
      .run_collect()
    match res {
      Failure(err) =>
        assert_eq(err.reason(), Some(@Encoding.NdjsonErrorReason::InvalidJson))
      other => fail("expected InvalidJson for '\{bad}', got \{other}")
    }
  }
  let oversize = @Stream.Stream::from_view(
      split_bytes_chunks(@utf8.encode("\"🚀1234567890\"\n"), 1)[:],
    )
    .pipe_through_channel(@Encoding.Ndjson::decode(max_line_bytes=8))
    .run_collect()
  match oversize {
    Failure(err) =>
      assert_eq(err.reason(), Some(@Encoding.NdjsonErrorReason::LineTooLarge))
    other => fail("expected LineTooLarge, got \{other}")
  }
}

///|
async test "Fuzz JsonArray: streaming encode/decode across 1..7-byte chunks splitting emojis + malformed/depth/size/pointer rejection" {
  let list_gen = @Testing.Gen::array_of(fuzz_gen_json_value(depth=2), max_len=6)
  let samples = list_gen.sample(seed=3101UL, count=150)
  for idx in 0..<samples.length() {
    let items = samples[idx]
    let encoded = @Stream.Stream::from_view(items[:])
      .pipe_through_channel(@Encoding.JsonArray::encode())
      .mk_bytes()
      .value_option()
      .unwrap()
    let chunks = fuzz_split_bytes_var(encoded, 3101UL + idx.to_uint64())
    let decoded = @Stream.Stream::from_view(chunks[:])
      .pipe_through_channel(@Encoding.JsonArray::decode())
      .run_collect()
    assert_eq(decoded, @Concurrent.Outcome::Success(items))
  }

  // Deep nesting rejection both at root and with JSON pointer
  let deep = fuzz_repeat("[", 300) + "1" + fuzz_repeat("]", 300)
  let root_depth_err = try {
    let _ = @Encoding.JsonArray::parse_string(deep, max_depth=64)
    false
  } catch {
    @Encoding.JsonArrayError(kind=Limit, ..) => true
    _ => false
  }
  assert_true(root_depth_err)

  let deep_ptr = "{\"items\":" + deep + "}"
  let ptr_depth_err = try {
    let _ = @Encoding.JsonArray::parse_string(
      deep_ptr,
      pointer="/items",
      max_depth=64,
    )
    false
  } catch {
    @Encoding.JsonArrayError(kind=Limit, ..) => true
    _ => false
  }
  assert_true(ptr_depth_err)

  // Oversize element and malformed syntax rejection
  let big_elem = @Stream.Stream::from_view(
      split_bytes_chunks(@utf8.encode("[\"🚀abcdefghi\"]"), 1)[:],
    )
    .pipe_through_channel(@Encoding.JsonArray::decode(max_element_size=6))
    .run_collect()
  match big_elem {
    Failure(err) => assert_eq(err.kind(), @Encoding.JsonArrayErrorKind::Limit)
    other => fail("expected JsonArray Limit error, got \{other}")
  }
  for bad in ["{", "[1,,2]", "[\"unclosed", "[1,2", "[1]trailing", "[,]"] {
    let failed = try {
      let _ = @Encoding.JsonArray::parse_string(bad)
      false
    } catch {
      @Encoding.JsonArrayError(kind=Syntax, ..) => true
      _ => false
    }
    assert_true(failed)
  }
}

///|
async test "Fuzz Sse: streaming encode/decode across 1..7-char chunks splitting CRLF and emojis + malformed/oversize/retry-overflow" {
  let ev_name_gen = @Testing.Gen::one_of(
    ["message", "update", "🚀", "tick"][:],
  )
  let id_gen = @Testing.Gen::option_of(
    @Testing.Gen::one_of(["1", "42", "id-🚀", "abc"][:]),
  )
  let data_chars : Array[Char] = [
    'a', '1', ' ', ':', '\n', '🚀', '🎉', 'é',
  ]
  let data_gen = @Testing.Gen::string_of(
    @Testing.Gen::one_of(data_chars[:]),
    max_len=16,
  )
  let ev_gen = @Testing.Gen::zip3(ev_name_gen, id_gen, data_gen).map(fn(t) {
    @Encoding.SseEvent::{ event: t.0, id: t.1, data: t.2, }
  })
  let seq_gen = @Testing.Gen::non_empty_array_of(ev_gen, max_len=5)
  let samples = seq_gen.sample(seed=3201UL, count=150)

  for idx in 0..<samples.length() {
    let raw_events = samples[idx]
    // Compute expected last_event_id persistence per WHATWG SSE spec
    let expected : Array[@Encoding.SseEvent] = []
    let mut last_id : String? = None
    let outgoing : Array[@Encoding.SseAnyEvent] = []
    for ev in raw_events {
      outgoing.push(@Encoding.SseAnyEvent::Event(ev))
      match ev.id {
        Some(id) => last_id = Some(id)
        None => ()
      }
      expected.push({ event: ev.event, id: last_id, data: ev.data, })
    }
    let wire = @Stream.Stream::from_view(outgoing[:])
      .pipe_through_channel(@Encoding.Sse::encode())
      .mk_string()
      .value_option()
      .unwrap()
    let chunks = fuzz_split_string_var(wire, 3201UL + idx.to_uint64())
    let decoded = @Stream.Stream::from_view(chunks[:])
      .pipe_through_channel(@Encoding.Sse::decode())
      .run_collect()
    assert_eq(decoded, @Concurrent.Outcome::Success(expected))
  }

  // CRLF split inside data & lines + huge overflowing retry ignored safely
  let crlf_chunks = fuzz_split_string_var(
    "retry: 999999999999999999999999999999\r\ndata: hello 🚀\r\ndata: world\r\n\r\n",
    99UL,
  )
  let crlf_res = @Stream.Stream::from_view(crlf_chunks[:])
    .pipe_through_channel(@Encoding.Sse::decode())
    .run_collect()
  assert_eq(
    crlf_res,
    @Concurrent.Outcome::Success([
      { event: "message", id: None, data: "hello 🚀\nworld", },
    ]),
  )

  // Malformed JSON inside decode_data_schema fails cleanly with InvalidJson
  let bad_json = @Stream.Stream::succeed("data: {not-json\n\n")
    .pipe_through_channel(
      @Encoding.Sse::decode_data_schema(@Schema.Schema::int()),
    )
    .run_collect()
  match bad_json {
    Failure(err) =>
      match err.reason() {
        InvalidJson(_) => ()
        other => fail("expected InvalidJson, got \{other}")
      }
    other => fail("expected SSE failure, got \{other}")
  }

  // Oversize unterminated chunk fails immediately with EventTooLarge
  let huge_line = @Stream.Stream::succeed(fuzz_repeat("x", 1000))
    .pipe_through_channel(@Encoding.Sse::decode(max_event_size=16))
    .run_collect()
  match huge_line {
    Failure(err) =>
      assert_eq(err.reason(), @Encoding.SseErrorReason::EventTooLarge(16))
    other => fail("expected EventTooLarge(16), got \{other}")
  }
}

// =============================================================================
// 4. SchemaBinary Property, Truncation, Bit-Flip, & Depth Bomb Tests
// =============================================================================

///|
fn fuzz_gen_binary_record() -> @Testing.Gen[FuzzBinaryRecord] {
  let id_gen = @Testing.Gen::int64_between(-1000000000000L, 1000000000000L)
  let score_gen = @Testing.Gen::one_of(
    [0.0, 1.5, -42.25, 1.0e12, -0.000125, 3.141592653589793][:],
  )
  let label_gen = @Testing.Gen::one_of(
    ["", "hello", "repeated-key", "🚀 emoji 🎉", "line1\nline2"][:],
  )
  let raw_gen = fuzz_gen_bytes(max_len=24)
  let note_gen = @Testing.Gen::option_of(label_gen)
  let tags_gen = @Testing.Gen::array_of(label_gen, max_len=4)
  let meta_gen = @Testing.Gen::array_of(
    @Testing.Gen::zip(
      @Testing.Gen::one_of(["a", "b", "c", "🚀"][:]),
      @Testing.Gen::int64_between(-1000L, 1000L),
    ),
    max_len=3,
  ).map(fn(ps) {
    let m : Map[String, Int64] = Map([])
    for p in ps {
      m.set(p.0, p.1)
    }
    m
  })
  let choice_gen = @Testing.Gen::choice_gen(
    [
      label_gen.map(s => FuzzChoice::Alpha(s)),
      id_gen.map(n => FuzzChoice::Beta(n)),
    ][:],
  )
  let part1 = @Testing.Gen::zip3(id_gen, score_gen, @Testing.Gen::bool())
  let part2 = @Testing.Gen::zip3(label_gen, raw_gen, note_gen)
  let part3 = @Testing.Gen::zip3(tags_gen, meta_gen, choice_gen)
  @Testing.Gen::zip3(part1, part2, part3).map(fn(all) {
    let (p1, p2, p3) = all
    {
      id: p1.0,
      score: p1.1,
      active: p1.2,
      label: p2.0,
      raw: p2.1,
      note: p2.2,
      tags: p3.0,
      meta: p3.1,
      choice: p3.2,
    }
  })
}

///|
test "Fuzz SchemaBinary: nested struct/union/array/map/Int64/Double/Bool/Bytes/String/Option roundtrip + streaming dictionary" {
  let schema = fuzz_binary_record_schema()
  let codec = @Encoding.SchemaBinary::to_codec(schema)
  let strict_fp = @Encoding.SchemaBinary::to_codec_strict(
    schema,
    fingerprint=true,
  )

  let r_prop = @Testing.check(
    fuzz_gen_binary_record(),
    fn(rec) {
      let b1 = codec.encode(rec) catch { _ => return false }
      let d1 = codec.decode(b1) catch { _ => return false }
      let b2 = strict_fp.encode(rec) catch { _ => return false }
      let d2 = strict_fp.decode(b2) catch { _ => return false }
      d1 == rec && d2 == rec
    },
    runs=200,
    seed=4001UL,
  )
  assert_true(r_prop.is_passed())

  // Streaming dictionary multi-record batch split into 1..7-byte chunks
  let batch = fuzz_gen_binary_record().sample(seed=4002UL, count=25)
  let enc = @Encoding.SchemaBinary::encoder(
    schema,
    fingerprint=true,
    dictionary=true,
  )
  let wire = enc.encode_many(batch[:])
  let parser = @Encoding.SchemaBinary::parser(
    schema,
    fingerprint=true,
    strict=true,
    dictionary=true,
  )
  let decoded : Array[FuzzBinaryRecord] = []
  for chunk in fuzz_split_bytes_var(wire, 4002UL) {
    for item in parser.feed(chunk) {
      decoded.push(item)
    }
  }
  parser.end()
  assert_eq(decoded, batch)
}

///|
test "Adversarial SchemaBinary: truncation at every byte offset, bit-flip mutations, varint bombs, and 300-level nesting" {
  let schema = fuzz_binary_record_schema()
  let codec = @Encoding.SchemaBinary::to_codec_strict(schema, fingerprint=true)
  let sample : FuzzBinaryRecord = {
    id: -1234567890123L,
    score: 42.5,
    active: true,
    label: "hello 🚀 world",
    raw: b"\x00\x01\xfe\xff",
    note: Some("optional-note"),
    tags: ["t1", "t2", "t3"],
    meta: Map([("k1", 10L), ("k2", -20L)]),
    choice: Alpha("variant-a"),
  }
  let encoded = codec.encode(sample)
  assert_true(encoded.length() > 30)

  // Systematic truncation at EVERY byte offset 0..<encoded.length()
  for cut in 0..<encoded.length() {
    let prefix = encoded[:cut]
    let failed = try {
      let _ = codec.decode(prefix)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="SchemaBinary", ..) =>
        true
      _ => false
    }
    assert_true(failed)
  }

  // Random bit-flip mutations across the encoded frame: zero panics, zero OOM
  let rng = @Concurrent.Random::seeded(4003UL)
  for _ in 0..<200 {
    let idx = rng.next_int(encoded.length())
    let mask = (1 << rng.next_int(8)).to_byte()
    let mutated = fuzz_flip_byte(encoded, idx, mask)
    let _ = try {
      let _ = codec.decode(mutated)
      true
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="SchemaBinary", ..) =>
        true
      _ => fail("unexpected error type on bit-flipped SchemaBinary")
    }
  }

  // Crafted huge length / count varint bombs (must fail instantly without allocating)
  let any_codec = @Encoding.SchemaBinary::to_codec(@Schema.Schema::json())
  let bombs : Array[Bytes] = [
    // Array claiming 2^32 elements (truncation trap: 0x1_0000_0000)
    b"\x01\x06\x07\x80\x80\x80\x80\x10",
    // Array claiming 0x7FFFFFFF elements
     b"\x01\x06\x07\xff\xff\xff\xff\x07",
    // Object claiming 0x7FFFFFFF entries
     b"\x01\x06\x08\xff\xff\xff\xff\x07",
    // String claiming 2^32 bytes
     b"\x01\x06\x05\x80\x80\x80\x80\x10",
    // 10-byte overflowing varint (byte 10 has bit 1 set)
     b"\x01\x0b\x03\xff\xff\xff\xff\xff\xff\xff\xff\xff\x02",
    // Huge frame payload length overflowing Int32 in streaming parser
     b"\x01\xff\xff\xff\xff\xff\x01\x00",
  ]
  for bomb in bombs {
    let rejected = try {
      let _ = any_codec.decode(bomb)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="SchemaBinary", ..) =>
        true
      _ => false
    }
    assert_true(rejected)

    let sp = @Encoding.SchemaBinary::parser(@Schema.Schema::json())
    let stream_rejected = try {
      let _ = sp.feed(bomb)
      sp.end()
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="SchemaBinary", ..) =>
        true
      _ => false
    }
    assert_true(stream_rejected)
  }

  // 300-level deep nested binary arrays -> must reject cleanly with EncodingError
  let deep_payload = Buffer()
  for _ in 0..<300 {
    deep_payload.write_byte(b'\x07') // BIN_TAG_ARRAY
    deep_payload.write_byte(b'\x01') // count = 1
  }
  deep_payload.write_byte(b'\x00') // BIN_TAG_NULL
  let dp_bytes = deep_payload.to_bytes()
  let frame = Buffer()
  frame.write_byte(b'\x01') // BIN_MODE_DEFAULT
  // Write payload length uvarint (601 = 0x259 -> [0xD9, 0x04])
  let mut plen = dp_bytes.length()
  while plen >= 0x80 {
    frame.write_byte(((plen & 0x7F) | 0x80).to_byte())
    plen = plen >> 7
  }
  frame.write_byte(plen.to_byte())
  frame.write_bytes(dp_bytes)
  let deep_rejected = try {
    let _ = any_codec.decode(frame.to_bytes())
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, module_name="SchemaBinary", ..) => true
    _ => false
  }
  assert_true(deep_rejected)
}

// =============================================================================
// 5. Tar & Zip Property & Adversarial Fuzz Tests
// =============================================================================

///|
async test "Fuzz & Adversarial Tar: multi-file roundtrip (1-byte & 7-byte chunks), PAX >120-char paths, truncation, bad octal/checksum/PAX bombs" {
  let bytes_gen = fuzz_gen_bytes(max_len=40)
  let name_gen = @Testing.Gen::one_of(
    [
      "empty.bin",
      "dir/sub/data.bin",
      "unicode-🚀/file.txt",
      fuzz_repeat("segment/", 16) + "very-long-pax-filename-over-120-chars.dat",
    ][:],
  )
  let pair_gen = @Testing.Gen::array_of(
    @Testing.Gen::zip(name_gen, bytes_gen),
    max_len=4,
  )
  let samples = pair_gen.sample(seed=5001UL, count=150)
  for idx in 0..<samples.length() {
    let pairs = samples[idx]
    let entries : Array[@Encoding.TarEntry] = [@Encoding.Tar::directory("root")]
    for p in pairs {
      entries.push(@Encoding.Tar::file(p.0, p.1))
    }
    let archive = @Encoding.Tar::encode_bytes(entries[:])
    let dec_sync = @Encoding.Tar::decode_bytes(archive)
    assert_eq(dec_sync.length(), entries.length())
    for i in 0..<entries.length() {
      assert_eq(dec_sync[i].header.path, entries[i].header.path)
      assert_eq(dec_sync[i].content, entries[i].content)
    }
    // Streaming decode across 1-byte or 7-byte chunks for every 5th sample
    if idx % 5 == 0 {
      let csize = if idx % 10 == 0 { 1 } else { 7 }
      let got : Array[(String, Bytes)] = []
      let res = @Stream.Stream::from_view(split_bytes_chunks(archive, csize)[:])
        .pipe_through_channel(@Encoding.Tar::decode())
        .run_for_each(async fn(e) {
          match e.body.mk_bytes() {
            Success(b) => {
              got.push((e.header.path, b))
              @Concurrent.Outcome::Success(())
            }
            Failure(err) => @Concurrent.Outcome::Failure(err)
            _ => @Concurrent.Outcome::Success(())
          }
        })
      assert_true(res.is_success())
      assert_eq(got.length(), entries.length())
      for i in 0..<entries.length() {
        assert_eq(got[i].0, entries[i].header.path)
        assert_eq(got[i].1, entries[i].content.unwrap_or(b""))
      }
    }
  }

  // Multi-file archive with empty file, binary 0..255, >120-char PAX path, nested dir
  let all_bytes_arr : FixedArray[Byte] = FixedArray::make(256, b'\x00')
  for i in 0..<256 {
    all_bytes_arr[i] = i.to_byte()
  }
  let long_pax_path = fuzz_repeat("deep/", 26) + "payload.bin"
  assert_true(long_pax_path.length() > 120)
  let rich_tar = @Encoding.Tar::encode_bytes(
    [
      @Encoding.Tar::directory("nested/a/b"),
      @Encoding.Tar::file("empty.txt", b""),
      @Encoding.Tar::file("all.bin", Bytes::from_array(all_bytes_arr)),
      @Encoding.Tar::file_string(long_pax_path, "pax 🚀 content"),
    ][:],
  )
  // Truncation at key offsets across header/body/padding must fail cleanly
  for cut in [1, 100, 511, 512 + 10, 512 + 511, rich_tar.length() - 600] {
    if cut > 0 && cut < rich_tar.length() {
      let trunc_ok = try {
        let _ = @Encoding.Tar::decode_bytes(rich_tar[:cut])
        false
      } catch {
        @Encoding.TarError(..) => true
      }
      assert_true(trunc_ok)
    }
  }

  // Adversarial TAR headers with valid checksums:
  // 1. Bad octal size ("88888888888\0")
  // 2. Huge 8GB octal size ("77777777777\0") on 512-byte input (must NOT OOM!)
  // 3. Negative GNU base-256 size (0xFF...)
  // 4. Overflowing GNU base-256 size (0x80 0xFF...)
  let bad_size_fields : Array[Bytes] = [
    b"88888888888\x00", b"77777777777\x00", b"\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff",
    b"\x80\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff",
  ]
  for sf in bad_size_fields {
    let hdr = fuzz_tar_block("bomb.bin", b'0', sf)
    let rejected = try {
      let _ = @Encoding.Tar::decode_bytes(hdr)
      false
    } catch {
      @Encoding.TarError(..) => true
    }
    assert_true(rejected)
  }

  // Corrupt PAX records: overflowing 15-digit rec_len, rec_len=0, overflowing size
  let bad_pax_payloads : Array[Bytes] = [
    b"999999999999999 a=b\n", b"0 a=b\n", b"42 size=99999999999999999999999999999999\n",
    b"10 noequals\n",
  ]
  for pax_body in bad_pax_payloads {
    let arc = Buffer()
    arc.write_bytes(
      make_ustar_block_with_checksum(
        "PaxHeaders.0/bad",
        b'x',
        pax_body.length().to_int64(),
      ),
    )
    arc.write_bytes(pax_body)
    let pad = (512 - pax_body.length() % 512) % 512
    for _ in 0..<pad {
      arc.write_byte(b'\x00')
    }
    arc.write_bytes(make_ustar_block_with_checksum("f.txt", b'0', 0L))
    for _ in 0..<1024 {
      arc.write_byte(b'\x00')
    }
    let rejected = try {
      let _ = @Encoding.Tar::decode_bytes(arc.to_bytes())
      false
    } catch {
      @Encoding.TarError(..) => true
    }
    assert_true(rejected)
  }

  // 200 random bit-flip mutations across rich_tar: zero panics, zero OOM
  let tar_rng = @Concurrent.Random::seeded(5002UL)
  for _ in 0..<200 {
    let idx = tar_rng.next_int(rich_tar.length())
    let mask = (1 << tar_rng.next_int(8)).to_byte()
    let mutated = fuzz_flip_byte(rich_tar, idx, mask)
    let _ = try {
      let _ = @Encoding.Tar::decode_bytes(mutated)
      true
    } catch {
      @Encoding.TarError(..) => true
    }
  }
}

///|
async test "Fuzz & Adversarial Zip: multi-file Store/Deflate roundtrip (1..7-byte chunks), truncation, corrupted CD/local offsets, bit-flip fuzz" {
  let bytes_gen = fuzz_gen_bytes(max_len=48)
  let entry_gen = @Testing.Gen::zip3(
    @Testing.Gen::one_of(
      [
        "empty.bin",
        "nested/dir/file.bin",
        "unicode-🚀/doc.txt",
        fuzz_repeat("sub/", 20) +
        "long-name-over-120-chars-" +
        fuzz_repeat("x", 45) +
        ".dat",
      ][:],
    ),
    bytes_gen,
    @Testing.Gen::bool(),
  )
  let list_gen = @Testing.Gen::array_of(entry_gen, max_len=4)
  let samples = list_gen.sample(seed=5101UL, count=150)

  for idx in 0..<samples.length() {
    let spec = samples[idx]
    let entries : Array[@Encoding.ZipEntry] = [@Encoding.Zip::directory("top")]
    for s in spec {
      let m = if s.2 {
        @Encoding.ZipMethod::Deflate
      } else {
        @Encoding.ZipMethod::Store
      }
      entries.push(@Encoding.Zip::file(s.0, s.1, zip_method=m))
    }
    let archive = @Encoding.Zip::encode_bytes(entries[:])
    let dec = @Encoding.Zip::decode_bytes(archive)
    assert_eq(dec.length(), entries.length())
    for i in 0..<entries.length() {
      assert_eq(dec[i].header.path, entries[i].header.path)
      assert_eq(dec[i].content, entries[i].content)
    }
    if idx % 10 == 0 {
      let streamed = @Stream.Stream::from_view(
          fuzz_split_bytes_var(archive, 5101UL + idx.to_uint64())[:],
        )
        .pipe_through_channel(@Encoding.Zip::decode())
        .run_collect()
        .value_option()
        .unwrap()
      assert_eq(streamed.length(), entries.length())
    }
  }

  // Build representative multi-entry ZIP for truncation & corruption attacks
  let base_zip = @Encoding.Zip::encode_bytes(
    [
      @Encoding.Zip::directory("d/sub"),
      @Encoding.Zip::file("empty.txt", b"", zip_method=Store),
      @Encoding.Zip::file_string(
        "d/sub/hello.txt", "hello 🚀 zip world! hello 🚀 zip world!",
      ),
      @Encoding.Zip::file("raw.bin", b"\x00\x01\x02\xff\xfe", zip_method=Store),
    ][:],
  )

  // Systematic truncation at EVERY byte offset 0..<base_zip.length()
  for cut in 0..<base_zip.length() {
    let rejected = try {
      let _ = @Encoding.Zip::decode_bytes(base_zip[:cut])
      false
    } catch {
      @Encoding.ZipError(..) => true
    }
    assert_true(rejected)
  }

  // Corrupt EOCD central directory offset & central directory local header offset
  let eocd_pos = fuzz_find_bytes(base_zip, b"PK\x05\x06")
  assert_true(eocd_pos >= 0)
  let cd_pos = fuzz_find_bytes(base_zip, b"PK\x01\x02")
  assert_true(cd_pos >= 0)

  // 1. Bad EOCD central directory offset (0x7FFFFFFF)
  let bad_cd_off : FixedArray[Byte] = FixedArray::make(
    base_zip.length(),
    b'\x00',
  )
  for i in 0..<base_zip.length() {
    bad_cd_off[i] = base_zip[i]
  }
  fuzz_write_u32_le(bad_cd_off, eocd_pos + 16, 0x7FFFFFFFU)
  let bad_cd_rejected = try {
    let _ = @Encoding.Zip::decode_bytes(Bytes::from_array(bad_cd_off))
    false
  } catch {
    @Encoding.ZipError(..) => true
  }
  assert_true(bad_cd_rejected)

  // 2. Bad local header offset inside central directory entry (0x7FFFFFFF)
  let bad_lh_off : FixedArray[Byte] = FixedArray::make(
    base_zip.length(),
    b'\x00',
  )
  for i in 0..<base_zip.length() {
    bad_lh_off[i] = base_zip[i]
  }
  fuzz_write_u32_le(bad_lh_off, cd_pos + 42, 0x7FFFFFFFU)
  let bad_lh_rejected = try {
    let _ = @Encoding.Zip::decode_bytes(Bytes::from_array(bad_lh_off))
    false
  } catch {
    @Encoding.ZipError(..) => true
  }
  assert_true(bad_lh_rejected)

  // 2b. Bad CRC32 in central directory + local header must reject cleanly
  let bad_crc : FixedArray[Byte] = FixedArray::make(base_zip.length(), b'\x00')
  for i in 0..<base_zip.length() {
    bad_crc[i] = base_zip[i]
  }
  // Flip CRC32 bits in the first central directory header (offset +16)
  bad_crc[cd_pos + 16] = (bad_crc[cd_pos + 16].to_int() ^ 0xFF).to_byte()
  let bad_crc_rejected = try {
    let _ = @Encoding.Zip::decode_bytes(Bytes::from_array(bad_crc))
    false
  } catch {
    @Encoding.ZipError(..) => true
  }
  assert_true(bad_crc_rejected)

  // 3. Random bit-flip mutations across base_zip: zero panics
  let rng = @Concurrent.Random::seeded(5102UL)
  for _ in 0..<200 {
    let idx = rng.next_int(base_zip.length())
    let mask = (1 << rng.next_int(8)).to_byte()
    let mutated = fuzz_flip_byte(base_zip, idx, mask)
    let _ = try {
      let _ = @Encoding.Zip::decode_bytes(mutated)
      true
    } catch {
      @Encoding.ZipError(..) => true
    }
  }
}

// =============================================================================
// 6. Adversarial Deep Nesting, Malformed Syntax, & All-Parser Fuzz Suite
// =============================================================================

///|
test "Adversarial Deep Nesting (1001 levels): Xml, Json5, Jsonc, Yaml, Toml, Ini terminate cleanly" {
  // XML: 1025 nested elements (one more than the default max_depth of 1024)
  let deep_xml = fuzz_repeat("<a>", 1025) + "x" + fuzz_repeat("</a>", 1025)
  let xml_err = try {
    let _ = @Encoding.Xml::parse_document(deep_xml)
    false
  } catch {
    @Encoding.XmlError(kind=Limit, ..) => true
    _ => false
  }
  assert_true(xml_err)

  // Json5: 1001 nested arrays & 1001 nested objects (default max_depth is 1000)
  let deep_arr = fuzz_repeat("[", 1001) + "1" + fuzz_repeat("]", 1001)
  let deep_obj = fuzz_repeat("{\"a\":", 1001) + "1" + fuzz_repeat("}", 1001)
  for doc in [deep_arr, deep_obj] {
    let j5_err = try {
      let _ = @Encoding.Json5::parse(doc)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Json5", ..) => true
      _ => false
    }
    assert_true(j5_err)

    let jc_err = try {
      let _ = @Encoding.Jsonc::parse(doc)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Jsonc", ..) => true
      _ => false
    }
    assert_true(jc_err)
  }

  // Yaml: 1001-level block maps, block lists, inline `- - -`, flow arrays/objects
  let yaml_maps = StringBuilder()
  let yaml_lists = StringBuilder()
  for i in 0..<1001 {
    yaml_maps.write_string(fuzz_repeat(" ", i * 2))
    yaml_maps.write_string("k:\n")
    yaml_lists.write_string(fuzz_repeat(" ", i * 2))
    yaml_lists.write_string("-\n")
  }
  yaml_maps.write_string(fuzz_repeat(" ", 2002) + "1\n")
  yaml_lists.write_string(fuzz_repeat(" ", 2002) + "1\n")
  let yaml_dash_line = fuzz_repeat("- ", 1001) + "1"
  for
    doc in [
      yaml_maps.to_string(),
      yaml_lists.to_string(),
      yaml_dash_line,
      deep_arr,
      deep_obj,
    ] {
    let y_err = try {
      let _ = @Encoding.Yaml::parse(doc)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Yaml", ..) => true
      _ => false
    }
    assert_true(y_err)
  }

  // Toml: 1001-level nested arrays, inline tables, and dotted keys
  let toml_arr = "a = " + deep_arr
  let toml_tbl = "a = " +
    fuzz_repeat("{k = ", 1001) +
    "1" +
    fuzz_repeat("}", 1001)
  let toml_dotted = fuzz_repeat("a.", 1001) + "z = 1"
  for doc in [toml_arr, toml_tbl, toml_dotted] {
    let t_err = try {
      let _ = @Encoding.Toml::parse(doc)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Toml", ..) => true
      _ => false
    }
    assert_true(t_err)
  }

  // Ini: 300-level dotted section must NOT stack overflow
  let deep_ini = "[" + fuzz_repeat("a.", 300) + "z]\nk = 1\n"
  let ini_val = @Encoding.Ini::parse(deep_ini)
  match ini_val {
    Object(m) => assert_true(m.contains("a"))
    _ => fail("expected Ini object")
  }
}

///|
test "Adversarial Malformed Syntax & UTF-16 Surrogates: Xml, Json5, Jsonc, Yaml, Toml, Ini" {
  // XML: unclosed CDATA, unclosed comment, mismatched tags, bad/overflow entities
  for
    bad_xml in [
      "<a><![CDATA[unclosed", "<a><!-- unclosed", "<a><!-- bad -- comment --></a>",
      "<a></b>", "<a><b></a></b>", "</a>", "<a>&#x100000041;</a>", "<a>&#xD800;</a>",
      "<a>&#0;</a>", "<a>&unknown;</a>", "<a>&unterminated</a>", "<a b=\"unclosed>",
      "<?xml version=\"1.0\"?>",
    ] {
    let rejected = try {
      let _ = @Encoding.Xml::parse_document(bad_xml)
      false
    } catch {
      @Encoding.XmlError(..) => true
    }
    assert_true(rejected)
  }

  // Json5: unclosed strings, unclosed block comments, invalid escapes, lone surrogates, valid surrogate pair
  for
    bad_j5 in [
      "\"unclosed", "'unclosed", "/* unclosed", "\"\\uZZZZ\"", "\"\\u12\"", "\"\\xZZ\"",
      "\"\\uD800\"", "\"\\uDC00\"", "\"\\uD83D\\u0041\"", "{a: 1,,}", "[1, 2", "0x",
    ] {
    let rejected = try {
      let _ = @Encoding.Json5::parse(bad_j5)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Json5", ..) => true
      _ => false
    }
    assert_true(rejected)
  }
  // Valid UTF-16 surrogate pair in Json5 decodes to 🚀
  assert_eq(
    @Encoding.Json5::parse("\"\\uD83D\\uDE80\""),
    @json.Json::string("🚀"),
  )

  // Jsonc: unclosed strings/comments, invalid escapes, lone surrogates, empty comma
  for
    bad_jc in [
      "\"unclosed", "/* unclosed", "\"\\uZZZZ\"", "\"\\uD800\"", "[,]", "{,}", "[1,,]",
      "{\"a\": 1} trailing",
    ] {
    let rejected = try {
      let _ = @Encoding.Jsonc::parse(bad_jc)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Jsonc", ..) => true
      _ => false
    }
    assert_true(rejected)
  }

  // Yaml: unclosed strings, invalid escapes, lone surrogates, ''' single quotes, valid surrogate pair, non-BMP emoji safety
  for
    bad_yaml in [
      "a: \"unclosed", "a: 'unclosed", "a: '''", "a: \"\\uZZZZ\"", "a: \"\\uD800\"",
      "a: \"\\uDC00\"", "a: [1, 2", "a: {k: 1", "a: *missing_alias",
    ] {
    let rejected = try {
      let _ = @Encoding.Yaml::parse(bad_yaml)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Yaml", ..) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(
    @Encoding.Yaml::parse("e: \"\\uD83D\\uDE80\""),
    @json.Json::object(Map([("e", @json.Json::string("🚀"))])),
  )
  // Non-BMP emoji keys, comments, anchors, sequence inline maps, and jagged block scalars
  let emoji_yaml =
    #|🚀: &🌟 "🎉" # trailing comment
    #|items:
    #|  - 🚀: *🌟 # inline comment
    #|block: |
    #|   line1
    #|   🚀
    #|
  match @Encoding.Yaml::parse(emoji_yaml) {
    Object(m) => {
      assert_eq(m.get("🚀"), Some(@json.Json::string("🎉")))
      assert_eq(m.get("block"), Some(@json.Json::string("line1\n🚀\n")))
    }
    other => fail("expected YAML object, got \{@debug.to_string(other)}")
  }
  // A jagged block scalar line (indented less than the block but more than its
  // parent) is invalid YAML; it used to be silently truncated to "".
  let jagged = try {
    let _ = @Encoding.Yaml::parse("block: |\n   line1\n  🚀\n")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, module_name="Yaml", ..) => true
    _ => false
  }
  assert_true(jagged)

  // Toml: unclosed strings, invalid escapes, surrogates, bad numbers, duplicate keys
  for
    bad_toml in [
      "a = \"unclosed", "a = 'unclosed", "a = \"\"\"unclosed", "a = '''unclosed",
      "a = \"\\uZZZZ\"", "a = \"\\uD800\"", "a = \"\\UFFFFFFFF\"", "a = \"\\q\"",
      "a = [1, 2", "a = {k = 1", "[unclosed", "[[unclosed]", "a = 0x", "a = _1",
      "a = 1\na = 2",
    ] {
    let rejected = try {
      let _ = @Encoding.Toml::parse(bad_toml)
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, module_name="Toml", ..) => true
      _ => false
    }
    assert_true(rejected)
  }

  // Ini: duplicate & malformed sections, control chars, unclosed quotes (must never panic)
  for
    weird_ini in [
      "[", "[]", "[\"\"]", "[a][b]\nk=1", "[a.b]\nx=1\n[a.b]\ny=2", "=val\nkey=\n\"unclosed=1\n\u{00}\u{01}\u{07}",
    ] {
    match @Encoding.Ini::parse(weird_ini) {
      Object(_) => ()
      _ => fail("Ini::parse must always return JSON object")
    }
  }
}

///|
test "Fuzz All Text Parsers: 200 adversarial random ASCII+emoji strings yield zero panics" {
  let report = @Testing.check(
    fuzz_gen_adversarial_string(max_len=64),
    fn(s) {
      let _ = try {
        let _ = @Encoding.Xml::parse_events(s)
        true
      } catch {
        @Encoding.XmlError(..) => true
      }
      let _ = try {
        let _ = @Encoding.Xml::parse_document(s)
        true
      } catch {
        @Encoding.XmlError(..) => true
      }
      let _ = try {
        let _ = @Encoding.Json5::parse(s)
        true
      } catch {
        @Encoding.EncodingError(..) => true
      }
      let _ = try {
        let _ = @Encoding.Jsonc::parse(s)
        true
      } catch {
        @Encoding.EncodingError(..) => true
      }
      let _ = try {
        let _ = @Encoding.Yaml::parse(s)
        true
      } catch {
        @Encoding.EncodingError(..) => true
      }
      let _ = try {
        let _ = @Encoding.Toml::parse(s)
        true
      } catch {
        @Encoding.EncodingError(..) => true
      }
      let _ = @Encoding.Ini::parse(s)
      let _ = try {
        let _ = @Encoding.Csv::parse_rows(s)
        true
      } catch {
        @Encoding.CsvError(..) => true
      }
      let _ = try {
        let _ = @Encoding.Ndjson::parse_all(s)
        true
      } catch {
        @Encoding.NdjsonError(..) => true
      }
      let _ = try {
        let _ = @Encoding.JsonArray::parse_string(s)
        true
      } catch {
        @Encoding.JsonArrayError(..) => true
      }
      let sse_p = @Encoding.Sse::make_parser(_ => ())
      let _ = sse_p.feed(s)
      true
    },
    runs=200,
    seed=6001UL,
  )
  assert_true(report.is_passed())
}

///|
async test "Adversarial Xml: 1-byte UTF-8 emoji streaming decode & stray EndElement rejection" {
  let xml_doc = "<root attr=\"🚀\"><child>hello 🎉 &amp; 🚀</child></root>"
  let chunks = split_bytes_chunks(@utf8.encode(xml_doc), 1)
  let decoded = @Stream.Stream::from_view(chunks[:])
    .pipe_through_channel(@Encoding.Xml::decode())
    .pipe_through_channel(@Encoding.Xml::elements())
    .run_collect()
  assert_eq(
    decoded,
    @Concurrent.Outcome::Success([@Encoding.Xml::parse_document(xml_doc)]),
  )

  // Stray EndElement at depth=0 with target_depth=2 must fail cleanly with InvalidEvent
  let stray_res = @Stream.Stream::succeed(
      @Encoding.XmlEvent::EndElement(name="x"),
    )
    .pipe_through_channel(@Encoding.Xml::elements(depth=2))
    .run_collect()
  match stray_res {
    Failure(err) => assert_eq(err.kind(), @Encoding.XmlErrorKind::InvalidEvent)
    other => fail("expected InvalidEvent, got \{other}")
  }
}
