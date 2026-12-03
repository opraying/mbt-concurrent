/// - **Overlay**: raii-async — Hierarchical `Tracer` and `Span` tree recording duration, attributes, events, and `ExitStatus` via `defer` even on cancellation.

///|
/// OpenTelemetry-compatible classification of a `Span`'s role in a trace.
#derive(Eq, @debug.Debug)
pub(all) enum SpanKind {
  Internal
  Server
  Client
  Producer
  Consumer
}

///|
pub impl Show for SpanKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SpanKind with Show::{output}

///|
/// Causal reference from a `Span` to another span in the same or a different trace.
#derive(Eq, @debug.Debug)
pub(all) struct SpanLink {
  trace_id : String
  span_id : String
  attributes : Array[(String, String)]
}

///|
pub impl Show for SpanLink with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SpanLink with Show::{output}

///|
/// Span context propagated from an external tracing system (e.g., an incoming W3C `traceparent`).
/// Carries `trace_id`, `span_id`, and `sampled` flag so child spans or `SpanLink`s can attach to it.
#derive(Eq, @debug.Debug)
pub(all) struct ExternalSpan {
  trace_id : String
  span_id : String
  sampled : Bool
}

///|
pub impl Show for ExternalSpan with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ExternalSpan with Show::{output}

///|
/// Parse a W3C TraceContext `traceparent` header directly into an `ExternalSpan`.
pub fn ExternalSpan::from_traceparent(header : StringView) -> ExternalSpan? {
  match parse_traceparent(header) {
    Some((trace_id, span_id, sampled)) => Some({ trace_id, span_id, sampled, })
    None => None
  }
}

///|
/// Format this `ExternalSpan` as a W3C TraceContext `traceparent` header value.
pub fn ExternalSpan::to_traceparent(self : ExternalSpan) -> String {
  format_traceparent(
    trace_id=self.trace_id,
    span_id=self.span_id,
    sampled=self.sampled,
  )
}

///|
/// Convert this `ExternalSpan` into a causal `SpanLink` with optional `attributes`.
pub fn ExternalSpan::to_link(
  self : ExternalSpan,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> SpanLink {
  let attrs : Array[(String, String)] = []
  for pair in attributes {
    attrs.push(pair)
  }
  { trace_id: self.trace_id, span_id: self.span_id, attributes: attrs, }
}

///|
/// Timestamped event recorded on a `Span`.
#derive(Eq, @debug.Debug)
pub(all) struct SpanEvent {
  name : String
  timestamp_ms : Int64
  attributes : Array[(String, String)]
}

///|
pub impl Show for SpanEvent with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SpanEvent with Show::{output}

///|
/// Immutable snapshot of a `Span` suitable for assertions, inspection, or export.
#derive(Eq, @debug.Debug)
pub(all) struct SpanSnapshot {
  trace_id : String
  span_id : String
  parent_span_id : String?
  name : String
  kind : SpanKind
  sampled : Bool
  start_ms : Int64
  end_ms : Int64?
  duration_ms : Int64?
  attributes : Array[(String, String)]
  events : Array[SpanEvent]
  links : Array[SpanLink]
  status : @Concurrent.ExitStatus?
}

///|
pub impl Show for SpanSnapshot with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SpanSnapshot with Show::{output}

///|
/// Active or completed hierarchical trace span recording attributes, timestamped events,
/// causal links, span kind, sampling flag, duration, and exit status.
pub struct Span {
  priv trace_id_val : String
  priv span_id_val : String
  priv parent_span_id_val : String?
  priv name_val : String
  priv kind_val : SpanKind
  priv sampled_val : Bool
  priv start_ms_val : Int64
  priv mut end_ms_val : Int64?
  priv attributes : Array[(String, String)]
  priv events : Array[SpanEvent]
  priv links_val : Array[SpanLink]
  priv mut status_val : @Concurrent.ExitStatus?
  priv mut ended : Bool
  priv clock : @Concurrent.Clock
  priv on_end : (SpanSnapshot) -> Unit
  priv on_lifecycle : (SpanLifecycle) -> Unit
}

///|
/// A span lifecycle notification delivered to `Tracer::subscribe` listeners,
/// for every span of the tracer (sampled or not), synchronously and in order.
pub(all) enum SpanLifecycle {
  /// The span was started; it is active and carries its start attributes.
  SpanStarted(Span)
  /// An event was recorded on the active span.
  SpanEventAdded(Span, SpanEvent)
  /// The span ended; its end time and exit status are recorded.
  SpanEnded(Span)
}

///|
/// Handle returned by `Tracer::subscribe`; `unsubscribe` stops the deliveries.
pub struct TracerSubscription {
  priv tracer : Tracer
  priv id : UInt64
}

///|
/// Stop delivering span lifecycle notifications to this subscription's
/// listener. Returns `false` when it was already unsubscribed.
pub fn TracerSubscription::unsubscribe(self : TracerSubscription) -> Bool {
  let subs = self.tracer.subscribers
  for i in 0..<subs.length() {
    if subs[i].0 == self.id {
      ignore(subs.remove(i))
      return true
    }
  }
  false
}

///|
/// Return the trace identifier shared across this span's entire tree.
pub fn Span::trace_id(self : Span) -> String {
  self.trace_id_val
}

///|
/// Return the unique identifier of this span.
pub fn Span::span_id(self : Span) -> String {
  self.span_id_val
}

///|
/// Return the parent span's identifier, or `None` for a root span.
pub fn Span::parent_span_id(self : Span) -> String? {
  self.parent_span_id_val
}

///|
/// Return the operation name of this span.
pub fn Span::name(self : Span) -> String {
  self.name_val
}

///|
/// Return the `SpanKind` of this span.
pub fn Span::kind(self : Span) -> SpanKind {
  self.kind_val
}

///|
/// Return `true` if this span is sampled for recording and export.
pub fn Span::sampled(self : Span) -> Bool {
  self.sampled_val
}

///|
/// Return a copy of all `SpanLink`s attached to this span.
pub fn Span::links(self : Span) -> Array[SpanLink] {
  self.links_val.copy()
}

///|
/// Return the start timestamp of this span in milliseconds.
pub fn Span::start_ms(self : Span) -> Int64 {
  self.start_ms_val
}

///|
/// Return the elapsed duration in milliseconds once ended, or `None` if still active.
pub fn Span::duration_ms(self : Span) -> Int64? {
  match self.end_ms_val {
    Some(e) =>
      Some(if e >= self.start_ms_val { e - self.start_ms_val } else { 0L })
    None => None
  }
}

///|
/// Return `true` if `end` has already been called on this span.
pub fn Span::is_ended(self : Span) -> Bool {
  self.ended
}

///|
/// Attach or overwrite an attribute `(key, value)` on this span while active.
pub fn Span::set_attribute(self : Span, key : String, value : String) -> Unit {
  if self.ended {
    return
  }
  for i in 0..<self.attributes.length() {
    if self.attributes[i].0 == key {
      self.attributes[i] = (key, value)
      return
    }
  }
  self.attributes.push((key, value))
}

///|
/// Record a timestamped event on this span while active.
pub fn Span::add_event(
  self : Span,
  name : String,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  if self.ended {
    return
  }
  let attrs : Array[(String, String)] = []
  for pair in attributes {
    attrs.push(pair)
  }
  let event : SpanEvent = {
    name,
    timestamp_ms: self.clock.now_ms(),
    attributes: attrs,
  }
  self.events.push(event)
  (self.on_lifecycle)(SpanEventAdded(self, event))
}

///|
/// Attach a causal `SpanLink` to this span while active.
pub fn Span::add_link(self : Span, link : SpanLink) -> Unit {
  if self.ended {
    return
  }
  self.links_val.push({
    trace_id: link.trace_id,
    span_id: link.span_id,
    attributes: link.attributes.copy(),
  })
}

///|
/// Format this span's identity as a W3C TraceContext `traceparent` header value.
/// Defaults the trace-flags bit to `self.sampled()` when `sampled` is omitted.
pub fn Span::to_traceparent(self : Span, sampled? : Bool) -> String {
  let eff_sampled = match sampled {
    Some(s) => s
    None => self.sampled_val
  }
  format_traceparent(
    trace_id=self.trace_id_val,
    span_id=self.span_id_val,
    sampled=eff_sampled,
  )
}

///|
/// Create a causal `SpanLink` referencing this `Span` with optional `attributes`.
pub fn Span::to_link(
  self : Span,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> SpanLink {
  let attrs : Array[(String, String)] = []
  for pair in attributes {
    attrs.push(pair)
  }
  { trace_id: self.trace_id_val, span_id: self.span_id_val, attributes: attrs, }
}

///|
/// Capture an immutable `SpanSnapshot` of this span's current state.
pub fn Span::snapshot(self : Span) -> SpanSnapshot {
  {
    trace_id: self.trace_id_val,
    span_id: self.span_id_val,
    parent_span_id: self.parent_span_id_val,
    name: self.name_val,
    kind: self.kind_val,
    sampled: self.sampled_val,
    start_ms: self.start_ms_val,
    end_ms: self.end_ms_val,
    duration_ms: self.duration_ms(),
    attributes: self.attributes.copy(),
    events: self.events.copy(),
    links: self.links_val.copy(),
    status: self.status_val,
  }
}

///|
/// End this span (idempotent), recording end timestamp, duration, and `status`,
/// and notifying the owning `Tracer`.
pub fn Span::end(
  self : Span,
  status~ : @Concurrent.ExitStatus = @Concurrent.ExitStatus::Succeeded,
) -> Unit {
  if self.ended {
    return
  }
  self.ended = true
  self.end_ms_val = Some(self.clock.now_ms())
  self.status_val = Some(status)
  (self.on_end)(self.snapshot())
  (self.on_lifecycle)(SpanEnded(self))
}

///|
/// Hierarchical span tracer maintaining a bounded ring-buffer of completed `SpanSnapshot`s
/// and span-end listeners.
pub struct Tracer {
  priv clock : @Concurrent.Clock
  priv mut next_seq : UInt64
  priv max_completed : Int32
  priv completed : @deque.Deque[SpanSnapshot]
  priv mut active_count : Int32
  priv listeners : Array[(SpanSnapshot) -> Unit]
  priv rng : @Concurrent.Random
  priv subscribers : Array[(UInt64, (SpanLifecycle) -> Unit)]
  priv mut next_subscriber : UInt64
}

///|
fn hex_nibble_value(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(10 + (ch.to_int() - 'a'.to_int()))
  } else {
    None
  }
}

///|
fn format_hex_u64(v : UInt64) -> String {
  let digits = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let sb = StringBuilder()
  let mut shift = 60
  while shift >= 0 {
    let nibble = ((v >> shift) & 15UL).to_int()
    sb.write_char(digits[nibble])
    shift = shift - 4
  }
  sb.to_string()
}

///|
/// Parse and validate a W3C TraceContext `traceparent` header (`00-<32hex>-<16hex>-<2hex>`).
/// Rejects invalid versions, non-lowercase/non-hex characters, wrong lengths, and all-zero
/// `trace_id` or `span_id`. Returns `Some((trace_id, span_id, sampled))` on success.
///
/// Per W3C Trace Context §3.2.4 (versioning), a header with a higher version
/// than `00` (two lowercase hex digits other than the invalid `ff`) is parsed
/// as version `00` from its first 55 characters, provided it is exactly 55
/// characters long or continues with `-` (future fields are ignored). A
/// version `00` header must be exactly 55 characters.
pub fn parse_traceparent(header : StringView) -> (String, String, Bool)? {
  let chars : Array[Char] = []
  for ch in header {
    chars.push(ch)
  }
  if chars.length() < 55 {
    return None
  }
  guard hex_nibble_value(chars[0]) is Some(v_hi) &&
    hex_nibble_value(chars[1]) is Some(v_lo) else {
    return None
  }
  let version = (v_hi << 4) | v_lo
  if version == 0xff {
    return None
  }
  if version == 0 && chars.length() != 55 {
    return None
  }
  if chars.length() > 55 && chars[55] != '-' {
    return None
  }
  if chars[2] != '-' || chars[35] != '-' || chars[52] != '-' {
    return None
  }
  let trace_sb = StringBuilder()
  let mut trace_nonzero = false
  for i in 3..<35 {
    let ch = chars[i]
    match hex_nibble_value(ch) {
      Some(n) => {
        if n != 0 {
          trace_nonzero = true
        }
        trace_sb.write_char(ch)
      }
      None => return None
    }
  }
  if !trace_nonzero {
    return None
  }
  let span_sb = StringBuilder()
  let mut span_nonzero = false
  for i in 36..<52 {
    let ch = chars[i]
    match hex_nibble_value(ch) {
      Some(n) => {
        if n != 0 {
          span_nonzero = true
        }
        span_sb.write_char(ch)
      }
      None => return None
    }
  }
  if !span_nonzero {
    return None
  }
  let hi = match hex_nibble_value(chars[53]) {
    Some(n) => n
    None => return None
  }
  let lo = match hex_nibble_value(chars[54]) {
    Some(n) => n
    None => return None
  }
  let flags = (hi << 4) | lo
  let sampled = (flags & 1) != 0
  Some((trace_sb.to_string(), span_sb.to_string(), sampled))
}

///|
/// Format a W3C TraceContext `traceparent` header (`00-<trace_id>-<span_id>-<flags>`).
pub fn format_traceparent(
  trace_id~ : String,
  span_id~ : String,
  sampled~ : Bool = true,
) -> String {
  let flags = if sampled { "01" } else { "00" }
  "00-\{trace_id}-\{span_id}-\{flags}"
}

///|
/// Create a new `Tracer` with optional deterministic `clock` and bounded `max_completed` history.
///
/// Trace ids (16 bytes) and span ids (8 bytes) are random and never all-zero,
/// like Effect's tracer. The generator is seeded from the current time mixed
/// with a per-process counter, so independent tracers do not produce
/// colliding ids. Pass `rng` (e.g. `@Concurrent.Random::seeded(n)`) for reproducible ids in tests.
#alias(make)
pub fn Tracer::new(
  rng? : @Concurrent.Random,
  clock? : @Concurrent.Clock,
  max_completed~ : Int32 = 2048,
) -> Tracer {
  let clk = match clock {
    Some(c) => c
    None => default_observe_clock()
  }
  let ids = match rng {
    Some(r) => r
    None => {
      let mix = @Concurrent.Random::make().next_u64() ^
        (clk.now_ms().reinterpret_as_uint64() * 0x9E3779B97F4A7C15UL)
      @Concurrent.Random::seeded(mix)
    }
  }
  let cap = if max_completed < 0 { 0 } else { max_completed }
  {
    clock: clk,
    next_seq: 1UL,
    max_completed: cap,
    completed: @deque.Deque([]),
    active_count: 0,
    listeners: [],
    rng: ids,
    subscribers: [],
    next_subscriber: 1UL,
  }
}

///|
/// Random non-zero 8-byte span id as 16 lowercase hex digits.
fn Tracer::new_span_id(self : Tracer) -> String {
  let mut v = self.rng.next_u64()
  while v == 0UL {
    v = self.rng.next_u64()
  }
  self.next_seq = self.next_seq + 1UL
  format_hex_u64(v)
}

///|
/// Random non-zero 16-byte trace id as 32 lowercase hex digits.
fn Tracer::new_trace_id(self : Tracer) -> String {
  let mut hi = self.rng.next_u64()
  let lo = self.rng.next_u64()
  while hi == 0UL && lo == 0UL {
    hi = self.rng.next_u64()
  }
  format_hex_u64(hi) + format_hex_u64(lo)
}

///|
/// Register a listener invoked whenever any span created by this tracer ends.
pub fn Tracer::on_span_end(
  self : Tracer,
  listener : (SpanSnapshot) -> Unit,
) -> Unit {
  self.listeners.push(listener)
}

///|
/// Subscribe `listener` to the lifecycle of every span this tracer creates:
/// `SpanStarted`, `SpanEventAdded` and `SpanEnded`, delivered synchronously
/// on the thread of the span operation, for sampled and unsampled spans alike
/// (unlike `on_span_end`, which sees sampled spans only). This is the hook
/// span exporters such as DevTools use to mirror spans while they are active.
/// The listener must not block; returns a handle to unsubscribe.
pub fn Tracer::subscribe(
  self : Tracer,
  listener : (SpanLifecycle) -> Unit,
) -> TracerSubscription {
  let id = self.next_subscriber
  self.next_subscriber = id + 1UL
  self.subscribers.push((id, listener))
  { tracer: self, id, }
}

///|
fn Tracer::notify(self : Tracer, event : SpanLifecycle) -> Unit {
  if self.subscribers.is_empty() {
    return
  }
  let subs = self.subscribers.copy()
  for sub in subs {
    (sub.1)(event)
  }
}

///|
/// Create an `ExternalSpan` from propagated `trace_id`, `span_id`, and optional `sampled` flag
/// (defaults to `true`). Matches Effect's `Tracer.externalSpan`.
pub fn Tracer::external_span(
  trace_id~ : String,
  span_id~ : String,
  sampled~ : Bool = true,
) -> ExternalSpan {
  { trace_id, span_id, sampled, }
}

///|
/// Create a default in-memory `Tracer` (Effect `Tracer.nativeTracer` counterpart).
pub fn Tracer::native_tracer(
  clock? : @Concurrent.Clock,
  max_completed~ : Int32 = 2048,
) -> Tracer {
  Tracer::new(clock?, max_completed~)
}

///|
/// Start a new active `Span`. If `parent` is provided and `root` is `false`,
/// inherits `parent.trace_id()`, `parent.sampled()`, and links `parent_span_id = Some(parent.span_id())`.
/// When `root=true`, ignores `parent` and starts a fresh root trace.
pub fn Tracer::start_span(
  self : Tracer,
  name : String,
  parent? : Span,
  root~ : Bool = false,
  sampled? : Bool,
  attributes~ : ArrayView[(String, String)] = [][:],
  kind~ : SpanKind = Internal,
  links~ : ArrayView[SpanLink] = [][:],
) -> Span {
  let span_id = self.new_span_id()
  let (trace_id, parent_span_id, inherited_sampled) = if root {
    (self.new_trace_id(), None, true)
  } else {
    match parent {
      Some(p) => (p.trace_id(), Some(p.span_id()), p.sampled())
      None => (self.new_trace_id(), None, true)
    }
  }
  let eff_sampled = match sampled {
    Some(s) => s
    None => inherited_sampled
  }
  self.allocate_span(
    name, trace_id, span_id, parent_span_id, eff_sampled, attributes, kind, links,
  )
}

///|
/// Start a new child `Span` directly under an active `parent` `Span`.
pub fn Tracer::start_child_span(
  self : Tracer,
  parent : Span,
  name : String,
  attributes~ : ArrayView[(String, String)] = [][:],
  kind~ : SpanKind = Internal,
  links~ : ArrayView[SpanLink] = [][:],
) -> Span {
  self.start_span(name, parent~, attributes~, kind~, links~)
}

///|
/// Start a new active `Span` whose parent is an `ExternalSpan` propagated from
/// another service or tracing system, inheriting `parent.trace_id`, `parent.sampled`,
/// and linking `parent_span_id = Some(parent.span_id)` unless `root=true`.
pub fn Tracer::start_span_with_external_parent(
  self : Tracer,
  name : String,
  parent : ExternalSpan,
  root~ : Bool = false,
  sampled? : Bool,
  attributes~ : ArrayView[(String, String)] = [][:],
  kind~ : SpanKind = Internal,
  links~ : ArrayView[SpanLink] = [][:],
) -> Span {
  let span_id = self.new_span_id()
  let (trace_id, parent_span_id, inherited_sampled) = if root {
    (self.new_trace_id(), None, true)
  } else {
    (parent.trace_id, Some(parent.span_id), parent.sampled)
  }
  let eff_sampled = match sampled {
    Some(s) => s
    None => inherited_sampled
  }
  self.allocate_span(
    name, trace_id, span_id, parent_span_id, eff_sampled, attributes, kind, links,
  )
}

///|
fn Tracer::allocate_span(
  self : Tracer,
  name : String,
  trace_id : String,
  span_id : String,
  parent_span_id : String?,
  sampled : Bool,
  attributes : ArrayView[(String, String)],
  kind : SpanKind,
  links : ArrayView[SpanLink],
) -> Span {
  let attrs : Array[(String, String)] = []
  for pair in attributes {
    attrs.push(pair)
  }
  let copied_links : Array[SpanLink] = []
  for link in links {
    copied_links.push({
      trace_id: link.trace_id,
      span_id: link.span_id,
      attributes: link.attributes.copy(),
    })
  }
  self.active_count = self.active_count + 1
  let span : Span = {
    trace_id_val: trace_id,
    span_id_val: span_id,
    parent_span_id_val: parent_span_id,
    name_val: name,
    kind_val: kind,
    sampled_val: sampled,
    start_ms_val: self.clock.now_ms(),
    end_ms_val: None,
    attributes: attrs,
    events: [],
    links_val: copied_links,
    status_val: None,
    ended: false,
    clock: self.clock,
    on_end: snap => {
      if self.active_count > 0 {
        self.active_count = self.active_count - 1
      }
      if !snap.sampled {
        return
      }
      if self.max_completed > 0 {
        while self.completed.length() >= self.max_completed {
          ignore(self.completed.pop_front())
        }
        self.completed.push_back(snap)
      }
      let ls = self.listeners.copy()
      for l in ls {
        l(snap)
      }
    },
    on_lifecycle: event => self.notify(event),
  }
  self.notify(SpanStarted(span))
  span
}

///|
/// Execute an async `body` inside a new span, guaranteeing `span.end(status=...)`
/// executes via `defer` on success, failure, defect, AND coroutine cancellation.
pub async fn[A, E] Tracer::with_span_async(
  self : Tracer,
  name : String,
  body : async (Span) -> @Concurrent.Outcome[A, E],
  parent? : Span,
  root~ : Bool = false,
  sampled? : Bool,
  attributes~ : ArrayView[(String, String)] = [][:],
  kind~ : SpanKind = Internal,
  links~ : ArrayView[SpanLink] = [][:],
) -> @Concurrent.Outcome[A, E] noraise {
  let span = self.start_span(
    name,
    parent?,
    root~,
    sampled?,
    attributes~,
    kind~,
    links~,
  )
  let mut exit_status : @Concurrent.ExitStatus = @Concurrent.ExitStatus::Interrupted(
    UserRequested("span '\{name}' cancelled"),
  )
  defer span.end(status=exit_status)
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("span '\{name}' cancelled before start"),
    )
  }
  let out : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => body(span)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "span '\{name}' body raised: \{@debug.to_string(err)}",
            location: "Tracer::with_span_async",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("span '\{name}' cancelled"),
      )
  }
  exit_status = out.exit_status()
  out
}

///|
/// Execute a synchronous `body` inside a new span, recording `Succeeded` or `Failed`
/// via `defer`/`errdefer` even when `body` raises.
pub fn[A] Tracer::with_span_sync(
  self : Tracer,
  name : String,
  body : (Span) -> A raise?,
  parent? : Span,
  root~ : Bool = false,
  sampled? : Bool,
  attributes~ : ArrayView[(String, String)] = [][:],
  kind~ : SpanKind = Internal,
  links~ : ArrayView[SpanLink] = [][:],
) -> A raise? {
  let span = self.start_span(
    name,
    parent?,
    root~,
    sampled?,
    attributes~,
    kind~,
    links~,
  )
  let mut status : @Concurrent.ExitStatus = @Concurrent.ExitStatus::Failed(
    "sync span raised error",
  )
  defer span.end(status~)
  let out = body(span)
  status = @Concurrent.ExitStatus::Succeeded
  out
}

///|
/// Return a chronological snapshot of all completed spans retained in the ring buffer.
pub fn Tracer::completed_spans(self : Tracer) -> Array[SpanSnapshot] {
  self.completed.to_array()
}

///|
/// Return the number of currently active (not yet ended) spans.
pub fn Tracer::active_span_count(self : Tracer) -> Int32 {
  self.active_count
}

///|
/// Clear the retained completed span history.
pub fn Tracer::clear(self : Tracer) -> Unit {
  self.completed.clear()
}

///|
fn otlp_string_attributes(pairs : Array[(String, String)]) -> @json.Json {
  let arr : Array[@json.Json] = []
  for pair in pairs {
    let (k, v) = pair
    arr.push(
      @json.Json::object(
        Map([
          ("key", @json.Json::string(k)),
          (
            "value",
            @json.Json::object(Map([("stringValue", @json.Json::string(v))])),
          ),
        ]),
      ),
    )
  }
  @json.Json::array(arr)
}

///|
fn span_kind_to_otlp_int(kind : SpanKind) -> Int32 {
  match kind {
    Internal => 1
    Server => 2
    Client => 3
    Producer => 4
    Consumer => 5
  }
}

///|
/// Serialize all retained completed spans as an OpenTelemetry OTLP JSON (`resourceSpans`) payload.
///
/// Span status follows Effect's OTLP tracer: a successful span is `Unset`
/// (`code` 0); an interrupted span is `Unset` with the boolean attribute
/// `effect.fiber.interrupted = true`; a failed or defected span is `Error`
/// (`code` 2) with the message, plus an `exception` event carrying
/// `exception.type` (`Failure` / `Defect`) and `exception.message`.
pub fn Tracer::to_otlp_json(
  self : Tracer,
  service_name~ : String = "mbt-concurrent",
) -> String {
  let spans_json : Array[@json.Json] = []
  for snap in self.completed_spans() {
    let start_ns = snap.start_ms * 1000000L
    let end_ns = match snap.end_ms {
      Some(e) => e * 1000000L
      None => start_ns
    }
    let events_json : Array[@json.Json] = []
    for ev in snap.events {
      events_json.push(
        @json.Json::object(
          Map([
            (
              "timeUnixNano",
              @json.Json::string((ev.timestamp_ms * 1000000L).to_string()),
            ),
            ("name", @json.Json::string(ev.name)),
            ("attributes", otlp_string_attributes(ev.attributes)),
          ]),
        ),
      )
    }
    let links_json : Array[@json.Json] = []
    for lk in snap.links {
      links_json.push(
        @json.Json::object(
          Map([
            ("traceId", @json.Json::string(lk.trace_id)),
            ("spanId", @json.Json::string(lk.span_id)),
            ("attributes", otlp_string_attributes(lk.attributes)),
          ]),
        ),
      )
    }
    // Status as in Effect's OTLP tracer: success and interruption are Unset
    // (0), interruption adds `effect.fiber.interrupted = true`, and failures
    // are Error (2) with an `exception` event.
    let attributes_json = otlp_string_attributes(snap.attributes)
    let exception = fn(exc_type : String, message : String) {
      events_json.push(
        @json.Json::object(
          Map([
            ("timeUnixNano", @json.Json::string(end_ns.to_string())),
            ("name", @json.Json::string("exception")),
            (
              "attributes",
              otlp_string_attributes([
                ("exception.type", exc_type),
                ("exception.message", message),
              ]),
            ),
          ]),
        ),
      )
    }
    let status_obj : Map[String, @json.Json] = match snap.status {
      Some(Succeeded) | None => Map([("code", @json.Json::number(0.0))])
      Some(Failed(msg)) => {
        exception("Failure", msg)
        Map([
          ("code", @json.Json::number(2.0)),
          ("message", @json.Json::string(msg)),
        ])
      }
      Some(Defected(defect)) => {
        exception("Defect", defect.message)
        Map([
          ("code", @json.Json::number(2.0)),
          ("message", @json.Json::string(defect.message)),
        ])
      }
      Some(Interrupted(_)) => {
        if attributes_json is Array(attrs) {
          attrs.push(
            @json.Json::object(
              Map([
                ("key", @json.Json::string("effect.fiber.interrupted")),
                (
                  "value",
                  @json.Json::object(
                    Map([("boolValue", @json.Json::boolean(true))]),
                  ),
                ),
              ]),
            ),
          )
        }
        Map([("code", @json.Json::number(0.0))])
      }
    }
    let obj : Map[String, @json.Json] = Map([
      ("traceId", @json.Json::string(snap.trace_id)),
      ("spanId", @json.Json::string(snap.span_id)),
      ("name", @json.Json::string(snap.name)),
      ("kind", @json.Json::number(span_kind_to_otlp_int(snap.kind).to_double())),
      ("startTimeUnixNano", @json.Json::string(start_ns.to_string())),
      ("endTimeUnixNano", @json.Json::string(end_ns.to_string())),
      ("attributes", attributes_json),
      ("events", @json.Json::array(events_json)),
      ("links", @json.Json::array(links_json)),
      ("status", @json.Json::object(status_obj)),
    ])
    if snap.parent_span_id is Some(pid) {
      obj["parentSpanId"] = @json.Json::string(pid)
    }
    spans_json.push(@json.Json::object(obj))
  }
  let root = @json.Json::object(
    Map([
      (
        "resourceSpans",
        @json.Json::array([
          @json.Json::object(
            Map([
              (
                "resource",
                @json.Json::object(
                  Map([
                    (
                      "attributes",
                      otlp_string_attributes([("service.name", service_name)]),
                    ),
                  ]),
                ),
              ),
              (
                "scopeSpans",
                @json.Json::array([
                  @json.Json::object(
                    Map([
                      (
                        "scope",
                        @json.Json::object(
                          Map([
                            (
                              "name",
                              @json.Json::string("opraying/concurrent/Observe"),
                            ),
                          ]),
                        ),
                      ),
                      ("spans", @json.Json::array(spans_json)),
                    ]),
                  ),
                ]),
              ),
            ]),
          ),
        ]),
      ),
    ]),
  )
  root.stringify()
}
