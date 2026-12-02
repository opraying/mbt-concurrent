/// - **Overlay**: builder-values — Internal OpenTelemetry environment variable parsers (endpoints, headers, exporters, and percent-decoding).

///|
fn otlp_trim(s : String) -> String {
  s.trim().to_owned()
}

///|
fn otlp_hex_digit(ch : Char) -> Int32? {
  let code = ch.to_int()
  if code >= '0'.to_int() && code <= '9'.to_int() {
    Some(code - '0'.to_int())
  } else if code >= 'a'.to_int() && code <= 'f'.to_int() {
    Some(10 + (code - 'a'.to_int()))
  } else if code >= 'A'.to_int() && code <= 'F'.to_int() {
    Some(10 + (code - 'A'.to_int()))
  } else {
    None
  }
}

///|
/// Decode RFC 3986 percent-encoded UTF-8 sequences (used by `OTEL_RESOURCE_ATTRIBUTES`
/// and `OTEL_EXPORTER_OTLP_*_HEADERS`). Returns `Err` on malformed `%` escapes.
fn otlp_percent_decode(input : String) -> Result[String, String] {
  let chars : Array[Char] = []
  for ch in input {
    chars.push(ch)
  }
  let n = chars.length()
  let bytes : Array[Byte] = []
  let mut i = 0
  while i < n {
    let ch = chars[i]
    if ch == '%' {
      if i + 2 >= n {
        return Err("invalid percent-encoding in '\{input}'")
      }
      match (otlp_hex_digit(chars[i + 1]), otlp_hex_digit(chars[i + 2])) {
        (Some(hi), Some(lo)) => {
          bytes.push(((hi << 4) | lo).to_byte())
          i = i + 3
        }
        _ => return Err("invalid percent-encoding in '\{input}'")
      }
    } else {
      let code = ch.to_int()
      if code < 0x80 {
        bytes.push(code.to_byte())
      } else if code < 0x800 {
        bytes.push((0xC0 | (code >> 6)).to_byte())
        bytes.push((0x80 | (code & 0x3F)).to_byte())
      } else if code < 0x10000 {
        bytes.push((0xE0 | (code >> 12)).to_byte())
        bytes.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
        bytes.push((0x80 | (code & 0x3F)).to_byte())
      } else {
        bytes.push((0xF0 | (code >> 18)).to_byte())
        bytes.push((0x80 | ((code >> 12) & 0x3F)).to_byte())
        bytes.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
        bytes.push((0x80 | (code & 0x3F)).to_byte())
      }
      i = i + 1
    }
  }
  decode_utf8_bytes(bytes[:])
}

///|
fn decode_utf8_bytes(bytes : ArrayView[Byte]) -> Result[String, String] {
  let sb = StringBuilder()
  let n = bytes.length()
  let mut i = 0
  while i < n {
    let b0 = bytes[i].to_int()
    if b0 < 0x80 {
      sb.write_char(Int32::unsafe_to_char(b0))
      i = i + 1
    } else if (b0 & 0xE0) == 0xC0 && i + 1 < n {
      let b1 = bytes[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 sequence in percent-decoded string")
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      sb.write_char(Int32::unsafe_to_char(cp))
      i = i + 2
    } else if (b0 & 0xF0) == 0xE0 && i + 2 < n {
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 sequence in percent-decoded string")
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      sb.write_char(Int32::unsafe_to_char(cp))
      i = i + 3
    } else if (b0 & 0xF8) == 0xF0 && i + 3 < n {
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      let b3 = bytes[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 sequence in percent-decoded string")
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      sb.write_char(Int32::unsafe_to_char(cp))
      i = i + 4
    } else {
      return Err("invalid UTF-8 sequence in percent-decoded string")
    }
  }
  Ok(sb.to_string())
}

///|
fn otlp_split_first_eq(entry : String) -> (String, String)? {
  let mut idx = -1
  let mut pos = 0
  for ch in entry {
    if ch == '=' {
      idx = pos
      break
    }
    pos = pos + 1
  }
  if idx < 0 {
    return None
  }
  let k_sb = StringBuilder()
  let v_sb = StringBuilder()
  let mut cur = 0
  for ch in entry {
    if cur < idx {
      k_sb.write_char(ch)
    } else if cur > idx {
      v_sb.write_char(ch)
    }
    cur = cur + 1
  }
  Some((k_sb.to_string(), v_sb.to_string()))
}

///|
/// Parse comma-separated `k=v` lists (matching Effect `OtlpResource` and `otlpEnv`).
/// Entries without `=` or with an empty trimmed key are skipped; when a raw key is
/// repeated, the last entry wins before percent-decoding.
fn otlp_parse_kv_pairs(
  raw : String,
  decode_key~ : Bool,
  keep_empty_values~ : Bool,
) -> Result[Array[(String, String)], String] {
  let raw_order : Array[String] = []
  let raw_map : Map[String, String] = Map([])
  for part in raw.split(",") {
    let entry = part.to_owned()
    match otlp_split_first_eq(entry) {
      None => continue
      Some((raw_k, raw_v)) => {
        let k = otlp_trim(raw_k)
        let v = otlp_trim(raw_v)
        if k.is_empty() {
          continue
        }
        if !keep_empty_values && v.is_empty() {
          continue
        }
        if !raw_map.contains(k) {
          raw_order.push(k)
        }
        raw_map[k] = v
      }
    }
  }
  let out : Array[(String, String)] = []
  for raw_k in raw_order {
    match raw_map.get(raw_k) {
      None => ()
      Some(raw_v) => {
        let k = if decode_key {
          match otlp_percent_decode(raw_k) {
            Ok(decoded) => decoded
            Err(msg) => return Err(msg)
          }
        } else {
          raw_k
        }
        let v = match otlp_percent_decode(raw_v) {
          Ok(decoded) => decoded
          Err(msg) => return Err(msg)
        }
        out.push((k, v))
      }
    }
  }
  Ok(out)
}

///|
fn otlp_cfg_string_opt(
  provider : @Config.ConfigProvider,
  key : String,
) -> Result[String?, @Config.ConfigError] {
  provider.load(@Config.Config::option(@Config.Config::string(key)))
}

///|
fn otlp_cfg_bool_default(
  provider : @Config.ConfigProvider,
  key : String,
  fallback : Bool,
) -> Result[Bool, @Config.ConfigError] {
  provider.load(
    @Config.Config::with_default(@Config.Config::bool(key), fallback),
  )
}

///|
fn otlp_cfg_int_opt(
  provider : @Config.ConfigProvider,
  key : String,
) -> Result[Int32?, @Config.ConfigError] {
  provider.load(@Config.Config::option(@Config.Config::int(key)))
}

///|
fn otlp_env_exporters(
  provider : @Config.ConfigProvider,
  signal : String,
) -> Result[Array[String], @Config.ConfigError] {
  let key = "OTEL_\{signal}_EXPORTER"
  match otlp_cfg_string_opt(provider, key) {
    Err(err) => Err(err)
    Ok(None) => Ok([])
    Ok(Some(raw)) => {
      let out : Array[String] = []
      for part in raw.split(",") {
        let item = otlp_trim(part.to_owned()).to_lower()
        if !item.is_empty() {
          out.push(item)
        }
      }
      Ok(out)
    }
  }
}

///|
fn otlp_contains_exporter(exporters : ArrayView[String], name : String) -> Bool {
  for ex in exporters {
    if ex == name {
      return true
    }
  }
  false
}

///|
fn otlp_append_signal_path(base_url : String, signal_path : String) -> String {
  let req = @Http.HttpClientRequest::get(base_url).append_url(signal_path)
  req.url
}

///|
fn otlp_env_endpoint(
  provider : @Config.ConfigProvider,
  signal : String,
) -> Result[String?, @Config.ConfigError] {
  let signal_key = "OTEL_EXPORTER_OTLP_\{signal}_ENDPOINT"
  match otlp_cfg_string_opt(provider, signal_key) {
    Err(err) => return Err(err)
    Ok(Some(raw)) => {
      let trimmed = otlp_trim(raw)
      if !trimmed.is_empty() {
        let parsed = @Http.Url::from_string(trimmed) catch {
          err =>
            return Err(
              @Config.ConfigError::InvalidData(
                [signal_key],
                "invalid OTLP endpoint URL: \{@debug.to_string(err)}",
              ),
            )
        }
        return Ok(Some(parsed.to_string()))
      }
    }
    Ok(None) => ()
  }
  match otlp_cfg_string_opt(provider, "OTEL_EXPORTER_OTLP_ENDPOINT") {
    Err(err) => Err(err)
    Ok(None) => Ok(None)
    Ok(Some(raw)) => {
      let trimmed = otlp_trim(raw)
      if trimmed.is_empty() {
        return Ok(None)
      }
      let parsed = @Http.Url::from_string(trimmed) catch {
        err =>
          return Err(
            @Config.ConfigError::InvalidData(
              ["OTEL_EXPORTER_OTLP_ENDPOINT"],
              "invalid OTLP endpoint URL: \{@debug.to_string(err)}",
            ),
          )
      }
      let path = "/v1/\{signal.to_lower()}"
      Ok(Some(otlp_append_signal_path(parsed.to_string(), path)))
    }
  }
}

///|
fn otlp_env_headers(
  provider : @Config.ConfigProvider,
  signal : String,
) -> Result[@Http.Headers?, @Config.ConfigError] {
  let signal_key = "OTEL_EXPORTER_OTLP_\{signal}_HEADERS"
  match otlp_cfg_string_opt(provider, signal_key) {
    Err(err) => return Err(err)
    Ok(Some(raw)) => {
      let trimmed = otlp_trim(raw)
      if !trimmed.is_empty() {
        match
          otlp_parse_kv_pairs(
            trimmed,
            decode_key=false,
            keep_empty_values=false,
          ) {
          Ok(pairs) => return Ok(Some(@Http.Headers::from_input(pairs[:])))
          Err(msg) =>
            return Err(@Config.ConfigError::InvalidData([signal_key], msg))
        }
      }
    }
    Ok(None) => ()
  }
  match otlp_cfg_string_opt(provider, "OTEL_EXPORTER_OTLP_HEADERS") {
    Err(err) => Err(err)
    Ok(None) => Ok(None)
    Ok(Some(raw)) => {
      let trimmed = otlp_trim(raw)
      if trimmed.is_empty() {
        return Ok(None)
      }
      match
        otlp_parse_kv_pairs(trimmed, decode_key=false, keep_empty_values=false) {
        Ok(pairs) => Ok(Some(@Http.Headers::from_input(pairs[:])))
        Err(msg) =>
          Err(
            @Config.ConfigError::InvalidData(
              ["OTEL_EXPORTER_OTLP_HEADERS"],
              msg,
            ),
          )
      }
    }
  }
}

///|
fn otlp_parse_compression_value(
  key : String,
  raw : String,
) -> Result[String, @Config.ConfigError] {
  let normalized = otlp_trim(raw).to_lower()
  match normalized {
    "gzip" => Ok("gzip")
    "none" => Ok("none")
    other =>
      Err(
        @Config.ConfigError::InvalidData(
          [key],
          "invalid \{key} value '\{other}' (expected 'gzip' or 'none')",
        ),
      )
  }
}

///|
fn otlp_env_compression(
  provider : @Config.ConfigProvider,
  signal : String,
) -> Result[String?, @Config.ConfigError] {
  let signal_key = "OTEL_EXPORTER_OTLP_\{signal}_COMPRESSION"
  match otlp_cfg_string_opt(provider, signal_key) {
    Err(err) => return Err(err)
    Ok(Some(raw)) => {
      let trimmed = otlp_trim(raw)
      if !trimmed.is_empty() {
        match otlp_parse_compression_value(signal_key, trimmed) {
          Ok(v) => return Ok(Some(v))
          Err(err) => return Err(err)
        }
      }
    }
    Ok(None) => ()
  }
  match otlp_cfg_string_opt(provider, "OTEL_EXPORTER_OTLP_COMPRESSION") {
    Err(err) => Err(err)
    Ok(None) => Ok(None)
    Ok(Some(raw)) => {
      let trimmed = otlp_trim(raw)
      if trimmed.is_empty() {
        return Ok(None)
      }
      match
        otlp_parse_compression_value("OTEL_EXPORTER_OTLP_COMPRESSION", trimmed) {
        Ok(v) => Ok(Some(v))
        Err(err) => Err(err)
      }
    }
  }
}

///|
fn otlp_merge_headers(
  env_headers : @Http.Headers?,
  explicit_headers : @Http.Headers?,
) -> @Http.Headers? {
  match (env_headers, explicit_headers) {
    (Some(eh), Some(explicit)) => Some(eh.merge(explicit))
    (Some(eh), None) => Some(eh)
    (None, Some(explicit)) => Some(explicit)
    (None, None) => None
  }
}

///|
fn otlp_pad_hex(value : String, width : Int32) -> String {
  if value.length() >= width {
    return value
  }
  let sb = StringBuilder()
  let pad = width - value.length()
  for _ in 0..<pad {
    sb.write_char('0')
  }
  sb.write_string(value)
  sb.to_string()
}

///|
fn otlp_double_json(v : Double) -> @json.Json {
  if v.is_nan() {
    @json.Json::string("NaN")
  } else if v.is_pos_inf() {
    @json.Json::string("Infinity")
  } else if v.is_neg_inf() {
    @json.Json::string("-Infinity")
  } else {
    @json.Json::number(v)
  }
}

///|
/// Per-request timeout from `OTEL_EXPORTER_OTLP_<SIGNAL>_TIMEOUT` (falling back to
/// `OTEL_EXPORTER_OTLP_TIMEOUT`), in milliseconds as the OTel specification defines;
/// `None` keeps the exporter default.
fn otlp_request_timeout(
  signal_ms : Int32?,
  base_ms : Int32?,
) -> @Concurrent.Duration? {
  match signal_ms {
    Some(ms) => Some(@Concurrent.Duration::millis(ms.to_int64()))
    None => base_ms.map(ms => @Concurrent.Duration::millis(ms.to_int64()))
  }
}
