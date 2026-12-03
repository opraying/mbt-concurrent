/// - **Overlay**: builder-values — built-in codecs and transformations (numbers/booleans from strings, durations, byte sizes, semver, redacted, binary encodings, JSON strings).

///|
/// Decode a finite `Double` from its decimal string representation (Effect `Schema.NumberFromString`
/// / `Schema.FiniteFromString`).
#alias(finite_from_string)
pub fn Schema::number_from_string() -> Schema[Double] {
  let base = Schema::string().check(is_string_finite())
  let s = base.transform_or_fail(
    decode=text => {
      match parse_finite(text) {
        Some(d) => d
        None =>
          raise SchemaError(
            InvalidType(
              expected="a string representing a finite number",
              actual=Some(Json::string(text)),
            ),
          )
      }
    },
    encode=d => {
      if is_finite_double(d) {
        d.to_string()
      } else {
        raise SchemaError(
          InvalidType(
            expected="a finite number",
            actual=Some(double_to_json(d)),
          ),
        )
      }
    },
  )
  s.with_arbitrary((rng, size) => gen_double({ rng, size, hints: [], }))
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
pub fn Schema::trim() -> Schema[String] {
  Schema::string().transform(decode=trim_string, encode=s => s)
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
/// Schema for `Bytes` encoded as standard Base64 text (Effect `Schema.Uint8ArrayFromBase64`).
#alias(uint8_array_from_base64)
pub fn Schema::bytes_from_base64() -> Schema[Bytes] {
  let expected = "a valid Base64 string"
  let s = Schema::string()
    .check(
      meta_check(s => check_base64(s, false), expected, [Format("base64")]),
    )
    .transform_or_fail(
      decode=text => {
        @base64.decode(text) catch {
          _ =>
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
fn base64url_to_std(text : String) -> String {
  let replaced = text
    .replace_all(old="-", new="+")
    .replace_all(old="_", new="/")
  match replaced.length() % 4 {
    2 => replaced + "=="
    3 => replaced + "="
    _ => replaced
  }
}

///|
/// Schema for `Bytes` encoded as URL-safe Base64 text (Effect `Schema.Uint8ArrayFromBase64Url`).
#alias(uint8_array_from_base64_url)
pub fn Schema::bytes_from_base64_url() -> Schema[Bytes] {
  let expected = "a valid Base64Url string"
  let s = Schema::string()
    .check(
      meta_check(s => check_base64(s, true), expected, [Format("base64url")]),
    )
    .transform_or_fail(
      decode=text => {
        @base64.decode(base64url_to_std(text)) catch {
          _ =>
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
  let s = Schema::string()
    .check(meta_check(is_hex_text, expected, [Format("hex")]))
    .transform_or_fail(
      decode=text => {
        @hex.decode(text) catch {
          _ =>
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
  .transform_or_fail(
    decode=bytes => {
      @utf8.decode(bytes) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Invalid UTF-8 sequence in base64 payload",
            ),
          )
      }
    },
    encode=text => @utf8.encode(text),
  )
  .with_arbitrary((rng, size) => gen_string({ rng, size, hints: [], }))
}

///|
/// Schema for a UTF-8 `String` encoded as URL-safe Base64 text
/// (Effect `Schema.StringFromBase64Url`).
pub fn Schema::string_from_base64_url() -> Schema[String] {
  Schema::bytes_from_base64_url()
  .transform_or_fail(
    decode=bytes => {
      @utf8.decode(bytes) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Invalid UTF-8 sequence in base64url payload",
            ),
          )
      }
    },
    encode=text => @utf8.encode(text),
  )
  .with_arbitrary((rng, size) => gen_string({ rng, size, hints: [], }))
}

///|
/// Schema for a UTF-8 `String` encoded as hexadecimal text (Effect `Schema.StringFromHex`).
pub fn Schema::string_from_hex() -> Schema[String] {
  Schema::bytes_from_hex()
  .transform_or_fail(
    decode=bytes => {
      @utf8.decode(bytes) catch {
        _ =>
          raise SchemaError(
            InvalidValue(
              actual=None,
              message="Invalid UTF-8 sequence in hex payload",
            ),
          )
      }
    },
    encode=text => @utf8.encode(text),
  )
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
            InvalidValue(
              actual=Some(Json::string(text)),
              message="Invalid percent-encoded URI component",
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
    },
    dec0: (j, ctx) => {
      match j {
        String(text) => {
          let parsed = @json.parse(
            text,
            max_nesting_depth=SCHEMA_JSON_MAX_DEPTH,
          ) catch {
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
