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
