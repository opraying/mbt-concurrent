/// - **Overlay**: builder-values — built-in codecs and transformations (numbers/booleans from strings, durations, byte sizes, semver, redacted, binary encodings, JSON strings).

///|
/// Schema for a `Double` encoded as a string (Effect `Schema.NumberFromString`).
/// Decoding is JavaScript's `Number(s)`: surrounding whitespace is ignored, `""`
/// is `0`, `0x`/`0o`/`0b` integers and `Infinity` are accepted and any other
/// text decodes to `NaN` (add `is_finite()` to reject those). Encoding is
/// `String(n)`, with `-0` written as `"-0"`.
pub fn Schema::number_from_string() -> Schema[Double] {
  let s = Schema::string()
    .annotate(expected="a string that will be decoded as a number")
    .transform(decode=js_number_from_string, encode=js_number_to_string)
  s.with_arbitrary((rng, size) => gen_double({ rng, size, hints: [], }))
}

///|
/// Schema for a finite `Double` encoded as a string (Effect
/// `Schema.FiniteFromString`): `Schema::number_from_string` with `is_finite`,
/// so text that decodes to `NaN` or `±Infinity` is rejected.
pub fn Schema::finite_from_string() -> Schema[Double] {
  Schema::number_from_string().check(is_finite())
}

///|
/// JavaScript's `String(n)` for a `Double`, except that `-0` is `"-0"`.
fn js_number_to_string(d : Double) -> String {
  if d != d {
    "NaN"
  } else if d == 1.0 / 0.0 {
    "Infinity"
  } else if d == -1.0 / 0.0 {
    "-Infinity"
  } else if d == 0.0 && d.reinterpret_as_uint64() != 0UL {
    "-0"
  } else {
    Json::number(d).stringify()
  }
}

///|
/// JavaScript white space and line terminators (what `String.prototype.trim`
/// and `Number(s)` skip).
fn is_js_space(c : Char) -> Bool {
  c
  is ('\t'
  | '\n'
  | '\u{0B}'
  | '\u{0C}'
  | '\r'
  | ' '
  | '\u{A0}'
  | '\u{1680}'
  | '\u{2000}'..<='\u{200A}'
  | '\u{2028}'
  | '\u{2029}'
  | '\u{202F}'
  | '\u{205F}'
  | '\u{3000}'
  | '\u{FEFF}')
}

///|
/// JavaScript's `Number(s)` for a string (ECMAScript StringToNumber).
fn js_number_from_string(s : String) -> Double {
  let chars = s.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && is_js_space(chars[start]) {
    start += 1
  }
  while end > start && is_js_space(chars[end - 1]) {
    end -= 1
  }
  let t = chars[start:end]
  let nan = 0.0 / 0.0
  if t.length() == 0 {
    return 0.0
  }
  let text = String::from_array(t)
  match text {
    "Infinity" | "+Infinity" => return 1.0 / 0.0
    "-Infinity" => return -1.0 / 0.0
    _ => ()
  }
  if t.length() > 2 && t[0] == '0' {
    let radix = match t[1] {
      'x' | 'X' => 16
      'o' | 'O' => 8
      'b' | 'B' => 2
      _ => 0
    }
    if radix > 0 {
      let mut acc = 0.0
      for c in t[2:] {
        let digit = match c {
          '0'..<='9' => c.to_int() - '0'.to_int()
          'a'..<='f' => c.to_int() - 'a'.to_int() + 10
          'A'..<='F' => c.to_int() - 'A'.to_int() + 10
          _ => return nan
        }
        if digit >= radix {
          return nan
        }
        acc = acc * radix.to_double() + digit.to_double()
      }
      return acc
    }
  }
  // StrDecimalLiteral: [+-] (digits [. digits?] | . digits) ([eE] [+-] digits)?
  let mut i = 0
  let mut negative = false
  if t[0] == '+' || t[0] == '-' {
    negative = t[0] == '-'
    i = 1
  }
  let int_digits = StringBuilder()
  while i < t.length() && t[i] >= '0' && t[i] <= '9' {
    int_digits.write_char(t[i])
    i += 1
  }
  let frac_digits = StringBuilder()
  if i < t.length() && t[i] == '.' {
    i += 1
    while i < t.length() && t[i] >= '0' && t[i] <= '9' {
      frac_digits.write_char(t[i])
      i += 1
    }
  }
  let int_part = int_digits.to_string()
  let frac_part = frac_digits.to_string()
  if int_part == "" && frac_part == "" {
    return nan
  }
  let mut exponent = ""
  if i < t.length() && (t[i] == 'e' || t[i] == 'E') {
    let exp = StringBuilder()
    i += 1
    if i < t.length() && (t[i] == '+' || t[i] == '-') {
      exp.write_char(t[i])
      i += 1
    }
    let digits_start = i
    while i < t.length() && t[i] >= '0' && t[i] <= '9' {
      exp.write_char(t[i])
      i += 1
    }
    if i == digits_start {
      return nan
    }
    exponent = "e" + exp.to_string()
  }
  if i != t.length() {
    return nan
  }
  let normalized = (if int_part == "" { "0" } else { int_part }) +
    "." +
    (if frac_part == "" { "0" } else { frac_part }) +
    exponent
  let magnitude = @string.parse_double(normalized) catch { _ => return nan }
  if negative {
    -magnitude
  } else {
    magnitude
  }
}

///|
/// Decode a 32-bit `Int` from a base-10 string and encode it back as a decimal string.
pub fn Schema::int_from_string() -> Schema[Int32] {
  let expected = "a string representing a 32-bit integer"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match parse_int64_text(text) {
        Some(n) if n >= -2147483648L && n <= 2147483647L => n.to_int()
        _ =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=i => i.to_string(),
  )
  {
    ..s.with_arbitrary((rng, size) => {
      gen_int64({ rng, size, hints: [], }, -2147483648L, 2147483647L).to_int()
    }),
    node: { ..s.node, expected: Some(expected), },
  }
}

///|
/// Decode a 64-bit `Int64` from a base-10 string and encode it back as a decimal string.
pub fn Schema::int64_from_string() -> Schema[Int64] {
  let expected = "a string representing a 64-bit integer"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match parse_int64_text(text) {
        Some(n) => n
        None =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=n => n.to_string(),
  )
  {
    ..s.with_arbitrary((rng, size) => {
      gen_int64(
        { rng, size, hints: [], },
        -9223372036854775807L - 1L,
        9223372036854775807L,
      )
    }),
    node: { ..s.node, expected: Some(expected), },
  }
}

///|
/// Decode a `BigInt` from a decimal string (Effect `Schema.BigIntFromString`).
pub fn Schema::bigint_from_string() -> Schema[@bigint.BigInt] {
  Schema::bigint()
}

///|
/// Decode a `Bool` from `"true"` or `"false"` and encode it back as a string.
pub fn Schema::bool_from_string() -> Schema[Bool] {
  Schema::enum_of([("true", true), ("false", false)])
}

///|
/// Trim leading and trailing whitespace on decode (Effect `Schema.Trim` / `SchemaTransformation.trim`).
/// The type side is `Schema::trimmed()`, so encoding a string with leading or
/// trailing whitespace fails with "Expected a string with no leading or trailing
/// whitespace", as Effect's `Schema.Trim` does.
pub fn Schema::trim() -> Schema[String] {
  Schema::string().decode_to(
    Schema::trimmed(),
    transformation=Transformation::transform(decode=trim_string, encode=s => s),
  )
}

///|
/// Lowercase ASCII letters on decode (Effect `SchemaTransformation.toLowerCase`).
#alias(lowercase)
pub fn Schema::to_lower_case() -> Schema[String] {
  Schema::string().transform(decode=lower_string, encode=s => s)
}

///|
/// Uppercase ASCII letters on decode (Effect `SchemaTransformation.toUpperCase`).
#alias(uppercase)
pub fn Schema::to_upper_case() -> Schema[String] {
  Schema::string().transform(decode=upper_string, encode=s => s)
}

///|
/// Capitalize the first ASCII character on decode (Effect `SchemaTransformation.capitalize`).
pub fn Schema::capitalize() -> Schema[String] {
  Schema::string().transform(decode=s => map_first(s, upper_char), encode=s => s)
}

///|
/// Lowercase the first ASCII character on decode (Effect `SchemaTransformation.uncapitalize`).
pub fn Schema::uncapitalize() -> Schema[String] {
  Schema::string().transform(decode=s => map_first(s, lower_char), encode=s => s)
}

// ---------------------------------------------------------------- domain types

///|
/// Schema for `@Concurrent.Duration` encoded as a human-readable string such as `"500ms"`,
/// `"2s"`, `"5m"`, or `"infinity"` (Effect `Schema.DurationFromString`).
#alias(duration_from_string)
pub fn Schema::duration() -> Schema[@Concurrent.Duration] {
  let expected = "a duration string (e.g. \"500ms\", \"2s\", \"5m\")"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match @Concurrent.Duration::parse(text) {
        Some(d) => d
        None =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=d => d.format(),
  )
  {
    ..s.with_arbitrary((rng, size) => {
      if rng.next_int(16) == 0 {
        @Concurrent.Duration::infinity()
      } else {
        let ms = rand_int64(rng, 0L, size.to_int64() * 1000L + 1000L)
        @Concurrent.Duration::millis(ms)
      }
    }),
    node: { ..s.node, expected: Some(expected), checks: [Format("duration")], },
  }
}

///|
/// Schema for a finite `@Concurrent.Duration` encoded as non-negative integer milliseconds
/// (Effect `Schema.DurationFromMillis`).
pub fn Schema::duration_from_millis() -> Schema[@Concurrent.Duration] {
  let expected = "a non-negative duration in milliseconds"
  let s = Schema::int64()
    .check(is_non_negative())
    .transform_or_fail(decode=ms => @Concurrent.Duration::millis(ms), encode=d => {
      match d.to_millis() {
        Some(ms) => ms
        None =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Cannot encode infinite Duration as milliseconds",
            ),
          )
      }
    })
  {
    ..s.with_arbitrary((rng, size) => {
      @Concurrent.Duration::millis(
        rand_int64(rng, 0L, size.to_int64() * 1000L + 1000L),
      )
    }),
    node: { ..s.node, expected: Some(expected), },
  }
}

///|
/// Schema for a finite `@Concurrent.Duration` encoded as non-negative integer nanoseconds
/// (Effect `Schema.DurationFromNanos`).
pub fn Schema::duration_from_nanos() -> Schema[@Concurrent.Duration] {
  let expected = "a non-negative duration in nanoseconds"
  let s = Schema::int64()
    .check(is_non_negative())
    .transform_or_fail(decode=ns => @Concurrent.Duration::nanos(ns), encode=d => {
      match d.to_nanos() {
        Some(ns) => ns
        None =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Cannot encode infinite Duration as nanoseconds",
            ),
          )
      }
    })
  {
    ..s.with_arbitrary((rng, size) => {
      @Concurrent.Duration::nanos(
        rand_int64(rng, 0L, size.to_int64() * 1_000_000L + 1000L),
      )
    }),
    node: { ..s.node, expected: Some(expected), },
  }
}

///|
fn format_byte_size_exact(bs : @Data.ByteSize) -> String {
  let n = bs.to_bytes()
  let kib = 1024L
  let mib = 1048576L
  let gib = 1073741824L
  let tib = 1099511627776L
  if n == 0L {
    "0 B"
  } else if n % tib == 0L {
    "\{n / tib} TiB"
  } else if n % gib == 0L {
    "\{n / gib} GiB"
  } else if n % mib == 0L {
    "\{n / mib} MiB"
  } else if n % kib == 0L {
    "\{n / kib} KiB"
  } else {
    "\{n} B"
  }
}

///|
/// Schema for `@Data.ByteSize` encoded as a human-readable size string such as `"512 B"`,
/// `"64 KiB"`, or `"10 MiB"` (Effect `Schema.ByteSizeFromString`). Uses exact unit multiples
/// when encoding so every value round-trips without rounding loss.
#alias(byte_size_from_string)
pub fn Schema::byte_size() -> Schema[@Data.ByteSize] {
  let expected = "a byte size string (e.g. \"512 B\", \"64 KiB\", \"10 MiB\")"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match @Data.ByteSize::parse(text) {
        Some(bs) => bs
        None =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=bs => format_byte_size_exact(bs),
  )
  {
    ..s.with_arbitrary((rng, size) => {
      @Data.ByteSize::bytes(
        rand_int64(rng, 0L, size.to_int64() * 4096L + 1024L),
      )
    }),
    node: { ..s.node, expected: Some(expected), checks: [Format("byte-size")], },
  }
}

///|
/// Schema for `@Data.ByteSize` encoded as a non-negative 64-bit byte count
/// (Effect `Schema.ByteSizeFromNumber`).
pub fn Schema::byte_size_from_int64() -> Schema[@Data.ByteSize] {
  let expected = "a non-negative byte count"
  let s = Schema::int64()
    .check(is_non_negative())
    .transform(decode=n => @Data.ByteSize::bytes(n), encode=bs => bs.to_bytes())
  {
    ..s.with_arbitrary((rng, size) => {
      @Data.ByteSize::bytes(
        rand_int64(rng, 0L, size.to_int64() * 4096L + 1024L),
      )
    }),
    node: { ..s.node, expected: Some(expected), },
  }
}

///|
/// Schema for `@Data.SemVer` encoded as a SemVer 2.0.0 string such as `"1.2.3-rc.1+build"`
/// (Effect `Schema.SemVerFromString`).
#alias(sem_ver_from_string)
pub fn Schema::sem_ver() -> Schema[@Data.SemVer] {
  let expected = "a semantic version string (e.g. \"1.2.3\")"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match @Data.SemVer::parse(text) {
        Some(v) => v
        None =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=v => v.format(),
  )
  {
    ..s.with_arbitrary((rng, _) => {
      @Data.SemVer::make(rng.next_int(10), rng.next_int(20), rng.next_int(50))
    }),
    node: { ..s.node, expected: Some(expected), checks: [Format("semver")], },
  }
}

///|
/// Schema that decodes a value with `inner` and wraps it in `@Config.Redacted[A]`
/// (Effect `Schema.Redacted`). Encoding is **forbidden** (`Issue::Forbidden`) so secrets are
/// never accidentally serialized back to JSON; use `Schema::redacted_from_value` when
/// explicit round-trip encoding is required.
pub fn[A] Schema::redacted(inner : Schema[A]) -> Schema[@Config.Redacted[A]] {
  {
    node: { ..inner.node, transformed: true, },
    dec0: (j, ctx) => @Config.Redacted::make(inner.dec(j, ctx)),
    enc0: (_, _) => {
      raise SchemaError(Forbidden(message="Cannot encode Redacted value"))
    },
    val0: (r, ctx) => inner.val(r.value(), ctx),
    arb0: g => @Config.Redacted::make(inner.arb(g)),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// Bidirectional schema for `@Config.Redacted[A]` that unwraps the secret when encoding
/// (Effect `Schema.RedactedFromValue`).
pub fn[A] Schema::redacted_from_value(
  inner : Schema[A],
) -> Schema[@Config.Redacted[A]] {
  inner.transform(decode=a => @Config.Redacted::make(a), encode=r => r.value())
}

// ---------------------------------------------------------------- binary & text encodings

///|
fn schema_base64_sextet(cu : Int32, url : Bool) -> Int32 {
  if cu >= 65 && cu <= 90 {
    cu - 65
  } else if cu >= 97 && cu <= 122 {
    cu - 71
  } else if cu >= 48 && cu <= 57 {
    cu + 4
  } else if cu == (if url { 45 } else { 43 }) {
    62
  } else if cu == (if url { 95 } else { 47 }) {
    63
  } else {
    -1
  }
}

///|
fn schema_decode_base64_impl(text : String, url : Bool) -> Bytes? {
  let n = text.length()
  let out = FixedArray::make(n / 4 * 3 + 3, b'\x00')
  let mut k = 0
  let mut acc = 0
  let mut bits = 0
  let mut data = 0
  let mut pad = 0
  for i in 0..<n {
    let cu = text.unsafe_get(i).to_int()
    if cu == 13 || cu == 10 {
      continue
    }
    if cu == 61 {
      pad += 1
      continue
    }
    if pad > 0 {
      return None
    }
    let v = schema_base64_sextet(cu, url)
    if v < 0 {
      return None
    }
    acc = ((acc << 6) | v) & 0xFFFFFF
    bits += 6
    data += 1
    if bits == 24 {
      out[k] = (acc >> 16).to_byte()
      out[k + 1] = ((acc >> 8) & 0xFF).to_byte()
      out[k + 2] = (acc & 0xFF).to_byte()
      k += 3
      acc = 0
      bits = 0
    }
  }
  let rem = data % 4
  if rem == 1 || pad > 2 {
    return None
  }
  if !url {
    let need = if rem == 0 { 0 } else { 4 - rem }
    if pad != need {
      return None
    }
  } else if pad > 0 {
    if rem == 0 || pad != 4 - rem {
      return None
    }
  }
  if rem == 2 {
    out[k] = (acc >> 4).to_byte()
    k += 1
  } else if rem == 3 {
    out[k] = (acc >> 10).to_byte()
    out[k + 1] = ((acc >> 2) & 0xFF).to_byte()
    k += 2
  }
  Some(Bytes::from_array(out[:k]))
}

///|
fn schema_decode_base64(text : String) -> Bytes? {
  schema_decode_base64_impl(text, false)
}

///|
fn schema_decode_base64_url(text : String) -> Bytes? {
  schema_decode_base64_impl(text, true)
}

///|
fn schema_decode_hex(text : String) -> Bytes? {
  if !is_hex_text(text) {
    return None
  }
  let bytes : Bytes? = Some(@hex.decode(text)) catch { _ => None }
  bytes
}

///|
/// Schema for `Bytes` encoded as standard Base64 text (Effect `Schema.Uint8ArrayFromBase64`).
#alias(uint8_array_from_base64)
pub fn Schema::bytes_from_base64() -> Schema[Bytes] {
  let expected = "a valid Base64 string"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match schema_decode_base64(text) {
        Some(bytes) => bytes
        None =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=bytes => @base64.encode(bytes),
  )
  s.with_arbitrary((rng, size) => gen_bytes({ rng, size, hints: [], }))
}

///|
/// Schema for `Bytes` encoded as URL-safe Base64 text (Effect `Schema.Uint8ArrayFromBase64Url`).
#alias(uint8_array_from_base64_url)
pub fn Schema::bytes_from_base64_url() -> Schema[Bytes] {
  let expected = "a valid Base64Url string"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match schema_decode_base64_url(text) {
        Some(bytes) => bytes
        None =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=bytes => {
      @base64.encode(bytes)
      .replace_all(old="+", new="-")
      .replace_all(old="/", new="_")
      .replace_all(old="=", new="")
    },
  )
  s.with_arbitrary((rng, size) => gen_bytes({ rng, size, hints: [], }))
}

///|
/// Schema for `Bytes` encoded as hexadecimal text (Effect `Schema.Uint8ArrayFromHex`).
#alias(uint8_array_from_hex)
pub fn Schema::bytes_from_hex() -> Schema[Bytes] {
  let expected = "a valid hexadecimal string"
  let s = Schema::string().transform_or_fail(
    decode=text => {
      match schema_decode_hex(text) {
        Some(bytes) => bytes
        None =>
          raise SchemaError(
            InvalidType(expected~, actual=Some(Json::string(text))),
          )
      }
    },
    encode=bytes => @hex.encode(bytes),
  )
  s.with_arbitrary((rng, size) => gen_bytes({ rng, size, hints: [], }))
}

///|
/// Schema for a UTF-8 `String` encoded as standard Base64 text (Effect `Schema.StringFromBase64`).
pub fn Schema::string_from_base64() -> Schema[String] {
  Schema::bytes_from_base64()
  .transform(decode=utf8_decode_replacing, encode=text => @utf8.encode(text))
  .with_arbitrary((rng, size) => gen_string({ rng, size, hints: [], }))
}

///|
/// Schema for a UTF-8 `String` encoded as URL-safe Base64 text
/// (Effect `Schema.StringFromBase64Url`).
pub fn Schema::string_from_base64_url() -> Schema[String] {
  Schema::bytes_from_base64_url()
  .transform(decode=utf8_decode_replacing, encode=text => @utf8.encode(text))
  .with_arbitrary((rng, size) => gen_string({ rng, size, hints: [], }))
}

///|
/// Schema for a UTF-8 `String` encoded as hexadecimal text (Effect `Schema.StringFromHex`).
pub fn Schema::string_from_hex() -> Schema[String] {
  Schema::bytes_from_hex()
  .transform(decode=utf8_decode_replacing, encode=text => @utf8.encode(text))
  .with_arbitrary((rng, size) => gen_string({ rng, size, hints: [], }))
}

///|
/// Schema for a `String` encoded with percent-encoding (Effect `Schema.StringFromUriComponent`).
pub fn Schema::string_from_uri_component() -> Schema[String] {
  Schema::string()
  .transform_or_fail(
    decode=text => {
      @percent.decode(text) catch {
        _ =>
          raise SchemaError(
            InvalidType(
              expected="a valid URI component",
              actual=Some(Json::string(text)),
            ),
          )
      }
    },
    encode=text => @percent.encode(text),
  )
  .with_arbitrary((rng, size) => gen_string({ rng, size, hints: [], }))
}

///|
/// Schema that parses a JSON-encoded string and decodes the parsed value with `inner`,
/// and encodes by stringifying `inner`'s JSON output (Effect `Schema.fromJsonString`).
pub fn[A] Schema::from_json_string(inner : Schema[A]) -> Schema[A] {
  let expected = "a JSON string"
  {
    node: {
      ..Node::make(AString),
      expected: Some(expected),
      transformed: true,
      content_json: Some(inner.node),
    },
    dec0: (j, ctx) => {
      match j {
        String(text) => {
          if json_nesting_exceeds(text, SCHEMA_JSON_MAX_DEPTH) {
            raise SchemaError(
              Encoding(
                actual=Some(j),
                issue=InvalidValue(
                  actual=Some(j),
                  message="JSON string exceeds the maximum nesting depth",
                ),
              ),
            )
          }
          let parsed = @json.parse(text) catch {
            _ =>
              raise SchemaError(
                Encoding(
                  actual=Some(j),
                  issue=InvalidValue(
                    actual=Some(j),
                    message="Expected a valid JSON string, got \{j.stringify()}",
                  ),
                ),
              )
          }
          inner.dec(parsed, ctx) catch {
            SchemaError(issue) =>
              raise SchemaError(Encoding(actual=Some(j), issue~))
          }
        }
        _ => type_error("string", j)
      }
    },
    enc0: (a, ctx) => {
      let encoded = inner.enc(a, ctx)
      Json::string(encoded.stringify())
    },
    val0: (a, ctx) => inner.val(a, ctx),
    arb0: g => inner.arb(g),
    checks: [],
    eq_override: None,
    fmt_override: None,
  }
}

///|
/// UTF-8 text of `bytes` as Effect's `TextDecoder("utf-8", { ignoreBOM: true })`
/// (`StringFromBase64`, `StringFromHex`, ...): a leading BOM is kept and each
/// malformed sequence becomes U+FFFD.
fn utf8_decode_replacing(bytes : Bytes) -> String {
  if bytes.length() >= 3 &&
    bytes[0] == b'\xEF' &&
    bytes[1] == b'\xBB' &&
    bytes[2] == b'\xBF' {
    "\u{FEFF}" + @utf8.decode_lossy(bytes[3:])
  } else {
    @utf8.decode_lossy(bytes)
  }
}
