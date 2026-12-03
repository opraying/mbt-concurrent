/// - **Overlay**: builder-values — W3C traceparent and B3 HTTP trace context propagation (Effect HttpTraceContext).

///|
/// Remote span context carried by HTTP headers (Effect HttpTraceContext /
/// Tracer.ExternalSpan).
#derive(Eq, @debug.Debug)
pub(all) struct HttpTraceContext {
  trace_id : String
  span_id : String
  sampled : Bool
}

///|
fn is_lower_hex(s : String, len : Int32) -> Bool {
  s.length() == len &&
  s
  .iter()
  .all(c => c.is_ascii_digit() || (c.to_int() >= 97 && c.to_int() <= 102))
}

///|
fn is_b3_ids(trace_id : String, span_id : String) -> Bool {
  (is_lower_hex(trace_id, 16) || is_lower_hex(trace_id, 32)) &&
  is_lower_hex(span_id, 16)
}

///|
/// Context of a local span, ready to be propagated.
pub fn HttpTraceContext::from_span(
  span : @Observe.Span,
  sampled~ : Bool = true,
) -> HttpTraceContext {
  { trace_id: span.trace_id(), span_id: span.span_id(), sampled, }
}

///|
/// Propagation headers for a context: W3C traceparent plus single-header b3.
/// parent_span_id, when given, is appended to the b3 value.
pub fn HttpTraceContext::to_headers(
  self : HttpTraceContext,
  parent_span_id? : String,
) -> Headers {
  let flag = if self.sampled { "1" } else { "0" }
  let parent = match parent_span_id {
    Some(p) => "-\{p}"
    None => ""
  }
  let trace32 = self.trace_id.pad_start(32, '0')
  let flags = if self.sampled { "01" } else { "00" }
  Headers::from_input([
    ("b3", "\{self.trace_id}-\{self.span_id}-\{flag}\{parent}"),
    ("traceparent", "00-\{trace32}-\{self.span_id}-\{flags}"),
  ])
}

///|
/// Extract a remote context, trying W3C traceparent, then b3, then x-b3-*.
pub fn HttpTraceContext::from_headers(headers : Headers) -> HttpTraceContext? {
  match HttpTraceContext::w3c(headers) {
    Some(ctx) => Some(ctx)
    None =>
      match HttpTraceContext::b3(headers) {
        Some(ctx) => Some(ctx)
        None => HttpTraceContext::xb3(headers)
      }
  }
}

///|
/// Decode the single-header b3 format (traceid-spanid[-sampled[-parent]]).
pub fn HttpTraceContext::b3(headers : Headers) -> HttpTraceContext? {
  guard headers.get("b3") is Some(value) else { return None }
  let parts = split_str(value, "-")
  if parts.length() < 2 || !is_b3_ids(parts[0], parts[1]) {
    return None
  }
  let sampled = if parts.length() > 2 && parts[2] != "" {
    parts[2] == "1" || parts[2] == "d"
  } else {
    true
  }
  Some({ trace_id: parts[0], span_id: parts[1], sampled, })
}

///|
/// Decode the multi-header b3 format (x-b3-traceid, x-b3-spanid, ...).
pub fn HttpTraceContext::xb3(headers : Headers) -> HttpTraceContext? {
  guard headers.get("x-b3-traceid") is Some(trace_id) else { return None }
  guard headers.get("x-b3-spanid") is Some(span_id) else { return None }
  if !is_b3_ids(trace_id, span_id) {
    return None
  }
  let sampled = headers.get("x-b3-flags") == Some("1") ||
    (match headers.get("x-b3-sampled") {
      Some(s) if s != "" => s == "1" || s == "true"
      _ => true
    })
  Some({ trace_id, span_id, sampled, })
}

///|
/// Decode a W3C traceparent header (version 00 only; all-zero ids are rejected).
pub fn HttpTraceContext::w3c(headers : Headers) -> HttpTraceContext? {
  guard headers.get("traceparent") is Some(value) else { return None }
  let parts = split_str(value, "-")
  if parts.length() != 4 || parts[0] != "00" {
    return None
  }
  let trace_id = parts[1]
  let span_id = parts[2]
  let flags = parts[3]
  if !is_lower_hex(trace_id, 32) ||
    !is_lower_hex(span_id, 16) ||
    !is_lower_hex(flags, 2) ||
    trace_id == "00000000000000000000000000000000" ||
    span_id == "0000000000000000" {
    return None
  }
  let low = hex_value(flags.to_array()[1]).unwrap_or(0)
  Some({ trace_id, span_id, sampled: low % 2 == 1, })
}

///|
/// One W3C baggage member, keyed by its name in a `Baggage` map
/// (Effect `HttpTraceContext.BaggageEntry`).
#derive(Eq, @debug.Debug)
pub(all) struct BaggageEntry {
  value : String
  properties : String?
}

///|
pub impl Show for BaggageEntry with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BaggageEntry with Show::{output, to_string}

///|
/// W3C baggage entries keyed by member name (Effect `HttpTraceContext.Baggage`).
pub type Baggage = Map[String, BaggageEntry]

///|
let current_baggage_service_tag : @Layer.ServiceTag[Baggage] = @Layer.ServiceTag::new(
  "effect/http/HttpTraceContext/CurrentBaggage",
)

///|
/// Service tag for current W3C baggage (Effect `HttpTraceContext.CurrentBaggage`).
pub fn HttpTraceContext::current_baggage_tag() -> @Layer.ServiceTag[Baggage] {
  current_baggage_service_tag
}

///|
fn is_baggage_token_char(c : UInt16) -> Bool {
  let code = c.to_int()
  (code >= 48 && code <= 57) || // 0-9
  (code >= 65 && code <= 90) || // A-Z
  (code >= 97 && code <= 122) || // a-z
  code == 33 || // !
  code == 35 || // #
  code == 36 || // $
  code == 37 || // %
  code == 38 || // &
  code == 39 || // '
  code == 42 || // *
  code == 43 || // +
  code == 45 || // -
  code == 46 || // .
  code == 94 || // ^
  code == 95 || // _
  code == 96 || // `
  code == 124 || // |
  code == 126 // ~
}

///|
fn is_baggage_token(s : String) -> Bool {
  if s.length() == 0 {
    return false
  }
  for i in 0..<s.length() {
    if !is_baggage_token_char(s.code_unit_at(i)) {
      return false
    }
  }
  true
}

///|
fn is_valid_baggage_properties(s : String) -> Bool {
  if s.length() == 0 {
    return false
  }
  for i in 0..<s.length() {
    let code = s.code_unit_at(i).to_int()
    let ok = code == 9 ||
      (code >= 0x20 && code <= 0x2b) ||
      (code >= 0x2d && code <= 0x7e)
    if !ok {
      return false
    }
  }
  true
}

///|
fn baggage_hex_digit(cu : UInt16) -> Int32? {
  let c = cu.to_int()
  if c >= 48 && c <= 57 {
    Some(c - 48)
  } else if c >= 65 && c <= 70 {
    Some(c - 55)
  } else if c >= 97 && c <= 102 {
    Some(c - 87)
  } else {
    None
  }
}

///|
fn baggage_decode_value(value : String) -> String {
  let len = value.length()
  let out = StringBuilder(capacity=len)
  let mut i = 0
  while i < len {
    if value.code_unit_at(i) == '%' && i + 2 < len {
      match
        (
          baggage_hex_digit(value.code_unit_at(i + 1)),
          baggage_hex_digit(value.code_unit_at(i + 2)),
        ) {
        (Some(hi), Some(lo)) => {
          let bytes : Array[Byte] = [((hi << 4) | lo).to_byte()]
          i += 3
          while i + 2 < len && value.code_unit_at(i) == '%' {
            match
              (
                baggage_hex_digit(value.code_unit_at(i + 1)),
                baggage_hex_digit(value.code_unit_at(i + 2)),
              ) {
              (Some(h2), Some(l2)) => {
                bytes.push(((h2 << 4) | l2).to_byte())
                i += 3
              }
              _ => break
            }
          }
          out.write_string(@utf8.decode_lossy(Bytes::from_array(bytes)[:]))
          continue
        }
        _ => ()
      }
    }
    out.write_char(value.code_unit_at(i).to_int().unsafe_to_char())
    i += 1
  }
  out.to_string()
}

///|
fn is_uri_component_unreserved(b : Int32) -> Bool {
  (b >= 48 && b <= 57) || // 0-9
  (b >= 65 && b <= 90) || // A-Z
  (b >= 97 && b <= 122) || // a-z
  b == 45 || // -
  b == 95 || // _
  b == 46 || // .
  b == 33 || // !
  b == 126 || // ~
  b == 42 || // *
  b == 39 || // '
  b == 40 || // (
  b == 41 // )
}

///|
fn upper_hex_char(n : Int32) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (65 + n - 10).unsafe_to_char()
  }
}

///|
fn baggage_encode_value(value : String) -> String {
  let utf8_bytes = @utf8.encode(value[:])
  let out = StringBuilder(capacity=utf8_bytes.length())
  for b in utf8_bytes {
    let code = b.to_int()
    if is_uri_component_unreserved(code) {
      out.write_char(code.unsafe_to_char())
    } else {
      out.write_char('%')
      out.write_char(upper_hex_char((code >> 4) & 0xF))
      out.write_char(upper_hex_char(code & 0xF))
    }
  }
  out.to_string()
}

///|
fn find_char_index(s : String, target : UInt16) -> Int32 {
  for i in 0..<s.length() {
    if s.code_unit_at(i) == target {
      return i
    }
  }
  -1
}

///|
/// Decode a W3C `baggage` header into baggage entries
/// (Effect `HttpTraceContext.baggageFromHeader` parity).
///
/// Skips members without `=` or a valid RFC 7230 token key. Splits on the first
/// `=` and percent-decodes values as UTF-8, replacing invalid sequences with
/// U+FFFD and preserving stray `%` characters. The last value wins for duplicate keys.
pub fn HttpTraceContext::baggage_from_header(header : StringView) -> Baggage {
  let out : Baggage = Map([])
  for item in split_str(header.to_owned(), ",") {
    let semi = find_char_index(item, ';')
    let pair = if semi == -1 {
      item
    } else {
      item.clamped_view(end=semi).to_owned()
    }
    let eq = find_char_index(pair, '=')
    if eq == -1 {
      continue
    }
    let key = trim_str(pair.clamped_view(end=eq).to_owned())
    if !is_baggage_token(key) {
      continue
    }
    let raw_val = trim_str(pair.clamped_view(start=eq + 1).to_owned())
    let value = baggage_decode_value(raw_val)
    let props = if semi == -1 {
      ""
    } else {
      trim_str(item.clamped_view(start=semi + 1).to_owned())
    }
    let properties : String? = if props == "" { None } else { Some(props) }
    out[key] = { value, properties, }
  }
  out
}

///|
/// Encode baggage entries as a W3C `baggage` header value
/// (Effect `HttpTraceContext.baggageToHeader` parity).
///
/// Values are percent-encoded. Properties are written unchanged unless they
/// contain a `,` or a character outside tab / printable ASCII, in which case
/// they are dropped while the value is kept. Entries with invalid token keys
/// are skipped. Returns `""` when no entries remain.
pub fn HttpTraceContext::baggage_to_header(self : Baggage) -> String {
  let sb = StringBuilder()
  let mut first = true
  self.each((key, entry) => {
    if !is_baggage_token(key) {
      return
    }
    if !first {
      sb.write_char(',')
    }
    first = false
    sb.write_string(key)
    sb.write_char('=')
    sb.write_string(baggage_encode_value(entry.value))
    if entry.properties is Some(props) && is_valid_baggage_properties(props) {
      sb.write_char(';')
      sb.write_string(props)
    }
  })
  sb.to_string()
}
