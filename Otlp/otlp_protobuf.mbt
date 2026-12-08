/// - **Overlay**: builder-values — Pure-MoonBit OpenTelemetry OTLP Protobuf wire encoder for traces, metrics, and logs.

///|
priv struct PbWriter {
  buf : Array[Byte]
}

///|
fn PbWriter::new() -> PbWriter {
  { buf: [], }
}

///|
fn PbWriter::finish(self : PbWriter) -> Bytes {
  Bytes::from_array(self.buf)
}

///|
fn PbWriter::write_varint_u64(self : PbWriter, value : UInt64) -> Unit {
  let mut v = value
  while v >= 0x80UL {
    self.buf.push(((v & 0x7FUL) | 0x80UL).to_byte())
    v = v >> 7
  }
  self.buf.push(v.to_byte())
}

///|
fn PbWriter::write_varint_u32(self : PbWriter, value : Int32) -> Unit {
  self.write_varint_u64(value.reinterpret_as_uint().to_uint64())
}

///|
fn PbWriter::write_varint_i32(self : PbWriter, value : Int32) -> Unit {
  self.write_varint_u64(value.to_int64().reinterpret_as_uint64())
}

///|
fn PbWriter::write_varint_i64(self : PbWriter, value : Int64) -> Unit {
  self.write_varint_u64(value.reinterpret_as_uint64())
}

///|
fn PbWriter::write_fixed32(self : PbWriter, value : UInt32) -> Unit {
  self.buf.push((value & 0xFFU).to_byte())
  self.buf.push(((value >> 8) & 0xFFU).to_byte())
  self.buf.push(((value >> 16) & 0xFFU).to_byte())
  self.buf.push(((value >> 24) & 0xFFU).to_byte())
}

///|
fn PbWriter::write_fixed64_u64(self : PbWriter, value : UInt64) -> Unit {
  self.buf.push((value & 0xFFUL).to_byte())
  self.buf.push(((value >> 8) & 0xFFUL).to_byte())
  self.buf.push(((value >> 16) & 0xFFUL).to_byte())
  self.buf.push(((value >> 24) & 0xFFUL).to_byte())
  self.buf.push(((value >> 32) & 0xFFUL).to_byte())
  self.buf.push(((value >> 40) & 0xFFUL).to_byte())
  self.buf.push(((value >> 48) & 0xFFUL).to_byte())
  self.buf.push(((value >> 56) & 0xFFUL).to_byte())
}

///|
fn PbWriter::write_double(self : PbWriter, value : Double) -> Unit {
  // Match Effect / JS canonical quiet NaN 0x7ff8_0000_0000_0000.
  let bits = if value.is_nan() {
    0x7FF8000000000000UL
  } else {
    value.reinterpret_as_uint64()
  }
  self.write_fixed64_u64(bits)
}

///|
fn PbWriter::write_tag(
  self : PbWriter,
  field_num : Int32,
  wire_type : Int32,
) -> Unit {
  self.write_varint_u32((field_num << 3) | wire_type)
}

///|
fn PbWriter::write_bytes_field(
  self : PbWriter,
  field_num : Int32,
  data : Bytes,
) -> Unit {
  self.write_tag(field_num, 2)
  self.write_varint_u32(data.length())
  for b in data {
    self.buf.push(b)
  }
}

///|
fn PbWriter::write_string_field(
  self : PbWriter,
  field_num : Int32,
  s : String,
) -> Unit {
  self.write_bytes_field(field_num, @utf8.encode(s))
}

///|
fn PbWriter::write_message_field(
  self : PbWriter,
  field_num : Int32,
  write_body : (PbWriter) -> Unit,
) -> Unit {
  let sub = PbWriter::new()
  write_body(sub)
  self.write_tag(field_num, 2)
  self.write_varint_u32(sub.buf.length())
  for b in sub.buf {
    self.buf.push(b)
  }
}

///|
fn pb_parse_uint64_str(s : String) -> UInt64 {
  let trimmed = otlp_trim(s)
  if trimmed.is_empty() {
    return 0UL
  }
  if trimmed.has_prefix("-") {
    return pb_parse_int64_str(trimmed).reinterpret_as_uint64()
  }
  let mut acc = 0UL
  for ch in trimmed {
    let code = ch.to_int()
    if code >= '0'.to_int() && code <= '9'.to_int() {
      acc = acc * 10UL + (code - '0'.to_int()).to_uint64()
    }
  }
  acc
}

///|
fn pb_parse_int64_str(s : String) -> Int64 {
  let trimmed = otlp_trim(s)
  if trimmed.is_empty() {
    return 0L
  }
  let mut neg = false
  let mut first = true
  let mut mag = 0UL
  for ch in trimmed {
    if first {
      first = false
      if ch == '-' {
        neg = true
        continue
      }
      if ch == '+' {
        continue
      }
    }
    let code = ch.to_int()
    if code >= '0'.to_int() && code <= '9'.to_int() {
      mag = mag * 10UL + (code - '0'.to_int()).to_uint64()
    }
  }
  if neg {
    (0UL - mag).reinterpret_as_int64()
  } else {
    mag.reinterpret_as_int64()
  }
}

///|
fn pb_json_u64(v : @json.Json) -> UInt64 {
  match v {
    String(s) => pb_parse_uint64_str(s)
    Number(n, repr~) =>
      match repr {
        Some(raw) if !raw.contains(".") &&
          !raw.contains("e") &&
          !raw.contains("E") => pb_parse_uint64_str(raw)
        _ => n.to_int64().reinterpret_as_uint64()
      }
    _ => 0UL
  }
}

///|
fn pb_json_i64(v : @json.Json) -> Int64 {
  match v {
    String(s) => pb_parse_int64_str(s)
    Number(n, repr~) =>
      match repr {
        Some(raw) if !raw.contains(".") &&
          !raw.contains("e") &&
          !raw.contains("E") => pb_parse_int64_str(raw)
        _ => n.to_int64()
      }
    _ => 0L
  }
}

///|
fn pb_json_i32(v : @json.Json) -> Int32 {
  match v {
    Number(n, ..) => n.to_int()
    String(s) => pb_parse_int64_str(s).to_int()
    _ => 0
  }
}

///|
/// Unsigned 32-bit JSON numbers (OTLP fixed32 / uint32 flags). Values above
/// Int32::max must not saturate through `to_int()` — Effect writes the full
/// uint32 bit pattern (e.g. span flags 0xffffffff).
fn pb_json_u32(v : @json.Json) -> UInt32 {
  (pb_json_u64(v) & 0xFFFFFFFFUL).to_uint()
}

///|
fn pb_json_double(v : @json.Json) -> Double {
  match v {
    Number(n, ..) => n
    String("NaN") => 0.0 / 0.0
    String("Infinity") => 1.0 / 0.0
    String("-Infinity") => -1.0 / 0.0
    // Decimal strings such as "1.5" or "1e3": parse as a JSON number so the
    // fraction and exponent are kept (the integer parser dropped the '.').
    String(s) =>
      match (Some(@json.parse(otlp_trim(s))) catch { _ => None }) {
        Some(@json.Json::Number(n, ..)) => n
        _ => pb_parse_int64_str(s).to_double()
      }
    _ => 0.0
  }
}

///|
fn pb_hex_bytes(hex : String) -> Bytes {
  let chars : Array[Char] = []
  for ch in hex {
    chars.push(ch)
  }
  let pairs = chars.length() / 2
  let out : Array[Byte] = []
  let mut i = 0
  while i < pairs {
    let hi = otlp_hex_digit(chars[i * 2]).unwrap_or(0)
    let lo = otlp_hex_digit(chars[i * 2 + 1]).unwrap_or(0)
    out.push(((hi << 4) | lo).to_byte())
    i += 1
  }
  Bytes::from_array(out)
}

///|
fn pb_write_any_value(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("stringValue") is Some(String(s)) {
    w.write_string_field(1, s)
  } else if obj.get("boolValue") is Some(True) {
    w.write_tag(2, 0)
    w.write_varint_u32(1)
  } else if obj.get("boolValue") is Some(False) {
    w.write_tag(2, 0)
    w.write_varint_u32(0)
  } else if obj.get("intValue") is Some(v) && !(v is Null) {
    w.write_tag(3, 0)
    w.write_varint_i64(pb_json_i64(v))
  } else if obj.get("doubleValue") is Some(v) && !(v is Null) {
    w.write_tag(4, 1)
    w.write_double(pb_json_double(v))
  } else if obj.get("arrayValue") is Some(Object(arr_obj)) {
    w.write_message_field(5, sub => {
      if arr_obj.get("values") is Some(Array(vals)) {
        for item in vals {
          sub.write_message_field(1, v_w => pb_write_any_value(v_w, item))
        }
      }
    })
  } else if obj.get("kvlistValue") is Some(Object(kv_obj)) {
    w.write_message_field(6, sub => {
      if kv_obj.get("values") is Some(Array(vals)) {
        for item in vals {
          sub.write_message_field(1, kv_w => pb_write_key_value(kv_w, item))
        }
      }
    })
  } else if obj.get("bytesValue") is Some(String(b64)) {
    let raw = @base64.decode(b64[:]) catch { _ => b"" }
    w.write_bytes_field(7, raw)
  }
}

///|
fn pb_write_key_value(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("key") is Some(String(k)) {
    w.write_string_field(1, k)
  } else {
    w.write_string_field(1, "")
  }
  if obj.get("value") is Some(v) {
    w.write_message_field(2, vw => pb_write_any_value(vw, v))
  }
}

///|
fn pb_write_attributes(
  w : PbWriter,
  field_num : Int32,
  attrs : @json.Json?,
) -> Unit {
  if attrs is Some(Array(items)) {
    for item in items {
      w.write_message_field(field_num, kv_w => pb_write_key_value(kv_w, item))
    }
  }
}

///|
fn pb_write_resource(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  pb_write_attributes(w, 1, obj.get("attributes"))
  if obj.get("droppedAttributesCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(2, 0)
      w.write_varint_u32(cnt)
    }
  }
}

///|
fn pb_write_scope(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("name") is Some(String(name)) {
    w.write_string_field(1, name)
  } else {
    w.write_string_field(1, "")
  }
  if obj.get("version") is Some(String(ver)) && !ver.is_empty() {
    w.write_string_field(2, ver)
  }
  pb_write_attributes(w, 3, obj.get("attributes"))
  if obj.get("droppedAttributesCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(4, 0)
      w.write_varint_u32(cnt)
    }
  }
}

///|
fn pb_write_status(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("message") is Some(String(msg)) && !msg.is_empty() {
    w.write_string_field(2, msg)
  }
  if obj.get("code") is Some(v) {
    w.write_tag(3, 0)
    w.write_varint_i32(pb_json_i32(v))
  }
}

///|
fn pb_write_event(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  w.write_tag(1, 1)
  w.write_fixed64_u64(
    match obj.get("timeUnixNano") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  w.write_string_field(
    2,
    match obj.get("name") {
      Some(String(s)) => s
      _ => ""
    },
  )
  pb_write_attributes(w, 3, obj.get("attributes"))
  if obj.get("droppedAttributesCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(4, 0)
      w.write_varint_u32(cnt)
    }
  }
}

///|
fn pb_write_link(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("traceId") is Some(String(tid)) {
    w.write_bytes_field(1, pb_hex_bytes(tid))
  }
  if obj.get("spanId") is Some(String(sid)) {
    w.write_bytes_field(2, pb_hex_bytes(sid))
  }
  if obj.get("traceState") is Some(String(ts)) && !ts.is_empty() {
    w.write_string_field(3, ts)
  }
  pb_write_attributes(w, 4, obj.get("attributes"))
  if obj.get("droppedAttributesCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(5, 0)
      w.write_varint_u32(cnt)
    }
  }
  if obj.get("flags") is Some(v) && !(v is Null) {
    w.write_tag(6, 5)
    w.write_fixed32(pb_json_u32(v))
  }
}

///|
fn pb_write_span(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("traceId") is Some(String(tid)) {
    w.write_bytes_field(1, pb_hex_bytes(tid))
  }
  if obj.get("spanId") is Some(String(sid)) {
    w.write_bytes_field(2, pb_hex_bytes(sid))
  }
  if obj.get("traceState") is Some(String(ts)) && !ts.is_empty() {
    w.write_string_field(3, ts)
  }
  if obj.get("parentSpanId") is Some(String(pid)) && !pid.is_empty() {
    w.write_bytes_field(4, pb_hex_bytes(pid))
  }
  w.write_string_field(
    5,
    match obj.get("name") {
      Some(String(s)) => s
      _ => ""
    },
  )
  w.write_tag(6, 0)
  w.write_varint_i32(
    match obj.get("kind") {
      Some(v) => pb_json_i32(v)
      None => 0
    },
  )
  w.write_tag(7, 1)
  w.write_fixed64_u64(
    match obj.get("startTimeUnixNano") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  w.write_tag(8, 1)
  w.write_fixed64_u64(
    match obj.get("endTimeUnixNano") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  pb_write_attributes(w, 9, obj.get("attributes"))
  if obj.get("droppedAttributesCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(10, 0)
      w.write_varint_u32(cnt)
    }
  }
  if obj.get("events") is Some(Array(events)) {
    for ev in events {
      w.write_message_field(11, ew => pb_write_event(ew, ev))
    }
  }
  if obj.get("droppedEventsCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(12, 0)
      w.write_varint_u32(cnt)
    }
  }
  if obj.get("links") is Some(Array(links)) {
    for lk in links {
      w.write_message_field(13, lw => pb_write_link(lw, lk))
    }
  }
  if obj.get("droppedLinksCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(14, 0)
      w.write_varint_u32(cnt)
    }
  }
  if obj.get("status") is Some(st) {
    w.write_message_field(15, sw => pb_write_status(sw, st))
  }
  if obj.get("flags") is Some(v) && !(v is Null) {
    w.write_tag(16, 5)
    w.write_fixed32(pb_json_u32(v))
  }
}

///|
fn otlp_pb_encode_traces(payload : @json.Json) -> Bytes {
  let w = PbWriter::new()
  guard payload is Object(root) else { return w.finish() }
  if root.get("resourceSpans") is Some(Array(rspans)) {
    for rs in rspans {
      w.write_message_field(1, rsw => {
        guard rs is Object(rs_obj) else { return }
        if rs_obj.get("resource") is Some(res) {
          rsw.write_message_field(1, rw => pb_write_resource(rw, res))
        }
        if rs_obj.get("scopeSpans") is Some(Array(sspans)) {
          for ss in sspans {
            rsw.write_message_field(2, ssw => {
              guard ss is Object(ss_obj) else { return }
              if ss_obj.get("scope") is Some(sc) {
                ssw.write_message_field(1, scw => pb_write_scope(scw, sc))
              }
              if ss_obj.get("spans") is Some(Array(spans)) {
                for sp in spans {
                  ssw.write_message_field(2, spw => pb_write_span(spw, sp))
                }
              }
              if ss_obj.get("schemaUrl") is Some(String(su)) && !su.is_empty() {
                ssw.write_string_field(3, su)
              }
            })
          }
        }
        if rs_obj.get("schemaUrl") is Some(String(su)) && !su.is_empty() {
          rsw.write_string_field(3, su)
        }
      })
    }
  }
  w.finish()
}

///|
fn pb_write_number_data_point(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("startTimeUnixNano") is Some(v) && !(v is Null) {
    w.write_tag(2, 1)
    w.write_fixed64_u64(pb_json_u64(v))
  }
  w.write_tag(3, 1)
  w.write_fixed64_u64(
    match obj.get("timeUnixNano") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  if obj.get("asDouble") is Some(v) && !(v is Null) {
    w.write_tag(4, 1)
    w.write_double(pb_json_double(v))
  }
  if obj.get("asInt") is Some(v) && !(v is Null) {
    w.write_tag(6, 1)
    w.write_fixed64_u64(pb_json_i64(v).reinterpret_as_uint64())
  }
  pb_write_attributes(w, 7, obj.get("attributes"))
  if obj.get("flags") is Some(v) && !(v is Null) {
    w.write_tag(8, 0)
    w.write_varint_u32(pb_json_u32(v).reinterpret_as_int())
  }
}

///|
fn pb_write_histogram_data_point(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("startTimeUnixNano") is Some(v) && !(v is Null) {
    w.write_tag(2, 1)
    w.write_fixed64_u64(pb_json_u64(v))
  }
  w.write_tag(3, 1)
  w.write_fixed64_u64(
    match obj.get("timeUnixNano") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  w.write_tag(4, 1)
  w.write_fixed64_u64(
    match obj.get("count") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  if obj.get("sum") is Some(v) && !(v is Null) {
    w.write_tag(5, 1)
    w.write_double(pb_json_double(v))
  }
  if obj.get("bucketCounts") is Some(Array(bcs)) {
    for bc in bcs {
      w.write_tag(6, 1)
      w.write_fixed64_u64(pb_json_u64(bc))
    }
  }
  if obj.get("explicitBounds") is Some(Array(bounds)) {
    for bd in bounds {
      w.write_tag(7, 1)
      w.write_double(pb_json_double(bd))
    }
  }
  pb_write_attributes(w, 9, obj.get("attributes"))
  if obj.get("flags") is Some(v) && !(v is Null) {
    w.write_tag(10, 0)
    w.write_varint_u32(pb_json_u32(v).reinterpret_as_int())
  }
  if obj.get("min") is Some(v) && !(v is Null) {
    w.write_tag(11, 1)
    w.write_double(pb_json_double(v))
  }
  if obj.get("max") is Some(v) && !(v is Null) {
    w.write_tag(12, 1)
    w.write_double(pb_json_double(v))
  }
}

///|
fn pb_write_summary_data_point(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  if obj.get("startTimeUnixNano") is Some(v) && !(v is Null) {
    w.write_tag(2, 1)
    w.write_fixed64_u64(pb_json_u64(v))
  }
  w.write_tag(3, 1)
  w.write_fixed64_u64(
    match obj.get("timeUnixNano") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  w.write_tag(4, 1)
  w.write_fixed64_u64(
    match obj.get("count") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  w.write_tag(5, 1)
  w.write_double(
    match obj.get("sum") {
      Some(v) => pb_json_double(v)
      None => 0.0
    },
  )
  if obj.get("quantileValues") is Some(Array(qvs)) {
    for qv in qvs {
      w.write_message_field(6, qw => {
        guard qv is Object(q_obj) else { return }
        qw.write_tag(1, 1)
        qw.write_double(
          match q_obj.get("quantile") {
            Some(v) => pb_json_double(v)
            None => 0.0
          },
        )
        qw.write_tag(2, 1)
        qw.write_double(
          match q_obj.get("value") {
            Some(v) => pb_json_double(v)
            None => 0.0
          },
        )
      })
    }
  }
  pb_write_attributes(w, 7, obj.get("attributes"))
  if obj.get("flags") is Some(v) && !(v is Null) {
    w.write_tag(8, 0)
    w.write_varint_u32(pb_json_u32(v).reinterpret_as_int())
  }
}

///|
fn pb_write_metric(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  w.write_string_field(
    1,
    match obj.get("name") {
      Some(String(s)) => s
      _ => ""
    },
  )
  if obj.get("description") is Some(String(desc)) && !desc.is_empty() {
    w.write_string_field(2, desc)
  }
  if obj.get("unit") is Some(String(u)) && !u.is_empty() {
    w.write_string_field(3, u)
  }
  if obj.get("gauge") is Some(Object(g_obj)) {
    w.write_message_field(5, gw => {
      if g_obj.get("dataPoints") is Some(Array(dps)) {
        for dp in dps {
          gw.write_message_field(1, dpw => pb_write_number_data_point(dpw, dp))
        }
      }
    })
  }
  if obj.get("sum") is Some(Object(s_obj)) {
    w.write_message_field(7, sw => {
      if s_obj.get("dataPoints") is Some(Array(dps)) {
        for dp in dps {
          sw.write_message_field(1, dpw => pb_write_number_data_point(dpw, dp))
        }
      }
      if s_obj.get("aggregationTemporality") is Some(v) {
        sw.write_tag(2, 0)
        sw.write_varint_i32(pb_json_i32(v))
      }
      if s_obj.get("isMonotonic") is Some(True) {
        sw.write_tag(3, 0)
        sw.write_varint_u32(1)
      } else if s_obj.get("isMonotonic") is Some(False) {
        sw.write_tag(3, 0)
        sw.write_varint_u32(0)
      }
    })
  }
  if obj.get("histogram") is Some(Object(h_obj)) {
    w.write_message_field(9, hw => {
      if h_obj.get("dataPoints") is Some(Array(dps)) {
        for dp in dps {
          hw.write_message_field(1, dpw => {
            pb_write_histogram_data_point(dpw, dp)
          })
        }
      }
      if h_obj.get("aggregationTemporality") is Some(v) {
        hw.write_tag(2, 0)
        hw.write_varint_i32(pb_json_i32(v))
      }
    })
  }
  if obj.get("summary") is Some(Object(sm_obj)) {
    w.write_message_field(11, smw => {
      if sm_obj.get("dataPoints") is Some(Array(dps)) {
        for dp in dps {
          smw.write_message_field(1, dpw => pb_write_summary_data_point(dpw, dp))
        }
      }
    })
  }
}

///|
fn otlp_pb_encode_metrics(payload : @json.Json) -> Bytes {
  let w = PbWriter::new()
  guard payload is Object(root) else { return w.finish() }
  if root.get("resourceMetrics") is Some(Array(rmetrics)) {
    for rm in rmetrics {
      w.write_message_field(1, rmw => {
        guard rm is Object(rm_obj) else { return }
        if rm_obj.get("resource") is Some(res) {
          rmw.write_message_field(1, rw => pb_write_resource(rw, res))
        }
        if rm_obj.get("scopeMetrics") is Some(Array(smetrics)) {
          for sm in smetrics {
            rmw.write_message_field(2, smw => {
              guard sm is Object(sm_obj) else { return }
              if sm_obj.get("scope") is Some(sc) {
                smw.write_message_field(1, scw => pb_write_scope(scw, sc))
              }
              if sm_obj.get("metrics") is Some(Array(metrics)) {
                for m in metrics {
                  smw.write_message_field(2, mw => pb_write_metric(mw, m))
                }
              }
              if sm_obj.get("schemaUrl") is Some(String(su)) && !su.is_empty() {
                smw.write_string_field(3, su)
              }
            })
          }
        }
        if rm_obj.get("schemaUrl") is Some(String(su)) && !su.is_empty() {
          rmw.write_string_field(3, su)
        }
      })
    }
  }
  w.finish()
}

///|
fn pb_write_log_record(w : PbWriter, j : @json.Json) -> Unit {
  guard j is Object(obj) else { return }
  w.write_tag(1, 1)
  w.write_fixed64_u64(
    match obj.get("timeUnixNano") {
      Some(v) => pb_json_u64(v)
      None => 0UL
    },
  )
  if obj.get("severityNumber") is Some(v) && !(v is Null) {
    w.write_tag(2, 0)
    w.write_varint_i32(pb_json_i32(v))
  }
  if obj.get("severityText") is Some(String(st)) && !st.is_empty() {
    w.write_string_field(3, st)
  }
  if obj.get("body") is Some(body) && !(body is Null) {
    w.write_message_field(5, bw => pb_write_any_value(bw, body))
  }
  pb_write_attributes(w, 6, obj.get("attributes"))
  if obj.get("droppedAttributesCount") is Some(v) {
    let cnt = pb_json_i32(v)
    if cnt > 0 {
      w.write_tag(7, 0)
      w.write_varint_u32(cnt)
    }
  }
  if obj.get("flags") is Some(v) && !(v is Null) {
    w.write_tag(8, 5)
    w.write_fixed32(pb_json_u32(v))
  }
  if obj.get("traceId") is Some(String(tid)) && !tid.is_empty() {
    w.write_bytes_field(9, pb_hex_bytes(tid))
  }
  if obj.get("spanId") is Some(String(sid)) && !sid.is_empty() {
    w.write_bytes_field(10, pb_hex_bytes(sid))
  }
  if obj.get("observedTimeUnixNano") is Some(v) && !(v is Null) {
    w.write_tag(11, 1)
    w.write_fixed64_u64(pb_json_u64(v))
  }
}

///|
fn otlp_pb_encode_logs(payload : @json.Json) -> Bytes {
  let w = PbWriter::new()
  guard payload is Object(root) else { return w.finish() }
  if root.get("resourceLogs") is Some(Array(rlogs)) {
    for rl in rlogs {
      w.write_message_field(1, rlw => {
        guard rl is Object(rl_obj) else { return }
        if rl_obj.get("resource") is Some(res) {
          rlw.write_message_field(1, rw => pb_write_resource(rw, res))
        }
        if rl_obj.get("scopeLogs") is Some(Array(slogs)) {
          for sl in slogs {
            rlw.write_message_field(2, slw => {
              guard sl is Object(sl_obj) else { return }
              if sl_obj.get("scope") is Some(sc) {
                slw.write_message_field(1, scw => pb_write_scope(scw, sc))
              }
              if sl_obj.get("logRecords") is Some(Array(records)) {
                for rec in records {
                  slw.write_message_field(2, recw => {
                    pb_write_log_record(recw, rec)
                  })
                }
              }
              if sl_obj.get("schemaUrl") is Some(String(su)) && !su.is_empty() {
                slw.write_string_field(3, su)
              }
            })
          }
        }
        if rl_obj.get("schemaUrl") is Some(String(su)) && !su.is_empty() {
          rlw.write_string_field(3, su)
        }
      })
    }
  }
  w.finish()
}
