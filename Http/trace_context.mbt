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
/// One W3C baggage member (Effect `HttpTraceContext.BaggageEntry`), keyed by
/// its member name in a baggage map. `value` is the decoded text and
/// `properties` the trimmed text after the first `;` (such as `ttl=30`).
#derive(Eq, @debug.Debug)
pub(all) struct BaggageEntry {
  value : String
  properties : String?
}

///|
/// Build a baggage entry (`properties` defaults to none).
pub fn BaggageEntry::new(value : String, properties? : String) -> BaggageEntry {
  { value, properties, }
}

///|
/// RFC 7230 token character.
fn is_baggage_tchar(c : Char) -> Bool {
  c.is_ascii_alphabetic() ||
  c.is_ascii_digit() ||
  (match c {
    '!'
    | '#'
    | '$'
    | '%'
    | '&'
    | '\''
    | '*'
    | '+'
    | '-'
    | '.'
    | '^'
    | '_'
    | '`'
    | '|'
    | '~' => true
    _ => false
  })
}

///|
fn is_baggage_token(s : StringView) -> Bool {
  !s.is_empty() && s.iter().all(is_baggage_tchar)
}

///|
/// Tabs and printable ASCII except `,`, which would start another member.
fn is_valid_baggage_properties(s : String) -> Bool {
  !s.is_empty() &&
  s
  .iter()
  .all(c => {
    let n = c.to_int()
    n == 9 || (n >= 0x20 && n <= 0x7e && n != 0x2c)
  })
}

///|
fn baggage_trim(s : StringView) -> String {
  s.trim(chars=" \t\n\r\u{0B}\u{0C}").to_owned()
}

///|
/// Percent-decode runs of `%XX` as UTF-8, replacing invalid sequences with
/// U+FFFD and keeping stray `%` characters.
fn baggage_decode_value(value : String) -> String {
  let chars = value.to_array()
  let n = chars.length()
  let out = StringBuilder()
  let mut i = 0
  while i < n {
    let run : Array[Byte] = []
    while i + 2 < n &&
          chars[i] == '%' &&
          hex_value(chars[i + 1]) is Some(hi) &&
          hex_value(chars[i + 2]) is Some(lo) {
      run.push((hi * 16 + lo).to_byte())
      i = i + 3
    }
    if run.length() > 0 {
      out.write_string(@utf8.decode_lossy(Bytes::from_array(run[:])))
    } else {
      out.write_char(chars[i])
      i = i + 1
    }
  }
  out.to_string()
}

///|
/// `encodeURIComponent` after replacing unpaired surrogates with U+FFFD.
fn baggage_encode_value(value : String) -> String {
  let well_formed = StringBuilder()
  for c in value {
    let code = c.to_int()
    well_formed.write_char(
      if code >= 0xD800 && code <= 0xDFFF {
        '\u{FFFD}'
      } else {
        c
      },
    )
  }
  encode_uri_component(well_formed.to_string())
}

///|
/// Decode a W3C `baggage` header (Effect `HttpTraceContext.baggageFromHeader`).
///
/// Members without `=` or without a valid token key are skipped. Each member
/// splits on its first `=`; values are percent-decoded as UTF-8 (invalid
/// sequences become U+FFFD, stray `%` is kept). The last value wins for a
/// duplicate key, and keys keep their first-seen order.
pub fn HttpTraceContext::baggage_from_header(
  header : String,
) -> Map[String, BaggageEntry] {
  let baggage : Map[String, BaggageEntry] = Map([])
  for item in split_str(header, ",") {
    let len = item.length()
    let (pair, properties) = match item.find(";") {
      Some(i) =>
        (
          item.clamped_view(start=0, end=i),
          baggage_trim(item.clamped_view(start=i + 1, end=len)),
        )
      None => (item[:], "")
    }
    guard pair.find("=") is Some(eq) else { continue }
    let key = baggage_trim(pair.clamped_view(start=0, end=eq))
    if !is_baggage_token(key) {
      continue
    }
    let value = baggage_decode_value(
      baggage_trim(pair.clamped_view(start=eq + 1, end=pair.length())),
    )
    baggage.set(key, {
      value,
      properties: if properties.is_empty() {
        None
      } else {
        Some(properties)
      },
    })
  }
  baggage
}

///|
/// Encode baggage entries as a W3C `baggage` header value (Effect
/// `HttpTraceContext.baggageToHeader`).
///
/// Values are percent-encoded (unpaired surrogates become U+FFFD). Properties
/// are written unchanged unless they contain a `,` or a character other than a
/// tab or printable ASCII, in which case they are dropped and the value kept.
/// Entries whose key is not a valid token are skipped. Returns `""` when no
/// entry remains.
pub fn HttpTraceContext::baggage_to_header(
  baggage : Map[String, BaggageEntry],
) -> String {
  let out = StringBuilder()
  let mut first = true
  for key, entry in baggage {
    if !is_baggage_token(key) {
      continue
    }
    if !first {
      out.write_char(',')
    }
    first = false
    out.write_string(key)
    out.write_char('=')
    out.write_string(baggage_encode_value(entry.value))
    if entry.properties is Some(p) && is_valid_baggage_properties(p) {
      out.write_char(';')
      out.write_string(p)
    }
  }
  out.to_string()
}
