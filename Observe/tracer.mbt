/// - **Overlay**: raii-async — Hierarchical `Tracer` and `Span` tree recording duration, attributes, events, and `ExitStatus` via `defer` even on cancellation.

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
  start_ms : Int64
  end_ms : Int64?
  duration_ms : Int64?
  attributes : Array[(String, String)]
  events : Array[SpanEvent]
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
/// duration, and exit status.
pub struct Span {
  priv trace_id_val : String
  priv span_id_val : String
  priv parent_span_id_val : String?
  priv name_val : String
  priv start_ms_val : Int64
  priv mut end_ms_val : Int64?
  priv attributes : Array[(String, String)]
  priv events : Array[SpanEvent]
  priv mut status_val : @Concurrent.ExitStatus?
  priv mut ended : Bool
  priv clock : @Concurrent.Clock
  priv on_end : (SpanSnapshot) -> Unit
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
  self.events.push({
    name,
    timestamp_ms: self.clock.now_ms(),
    attributes: attrs,
  })
}

///|
/// Capture an immutable `SpanSnapshot` of this span's current state.
pub fn Span::snapshot(self : Span) -> SpanSnapshot {
  {
    trace_id: self.trace_id_val,
    span_id: self.span_id_val,
    parent_span_id: self.parent_span_id_val,
    name: self.name_val,
    start_ms: self.start_ms_val,
    end_ms: self.end_ms_val,
    duration_ms: self.duration_ms(),
    attributes: self.attributes.copy(),
    events: self.events.copy(),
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
}

///|
/// Create a new `Tracer` with optional deterministic `clock` and bounded `max_completed` history.
pub fn Tracer::new(
  clock? : @Concurrent.Clock,
  max_completed~ : Int32 = 2048,
) -> Tracer {
  let clk = match clock {
    Some(c) => c
    None => default_observe_clock()
  }
  let cap = if max_completed < 0 { 0 } else { max_completed }
  {
    clock: clk,
    next_seq: 1UL,
    max_completed: cap,
    completed: @deque.Deque([]),
    active_count: 0,
    listeners: [],
  }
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
/// Start a new active `Span`. If `parent` is provided, inherits `parent.trace_id()`
/// and links `parent_span_id = Some(parent.span_id())`.
pub fn Tracer::start_span(
  self : Tracer,
  name : String,
  parent? : Span,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Span {
  let seq = self.next_seq
  self.next_seq = seq + 1UL
  let span_id = "span-\{seq}"
  let (trace_id, parent_span_id) = match parent {
    Some(p) => (p.trace_id(), Some(p.span_id()))
    None => ("trace-\{seq}", None)
  }
  let attrs : Array[(String, String)] = []
  for pair in attributes {
    attrs.push(pair)
  }
  self.active_count = self.active_count + 1
  {
    trace_id_val: trace_id,
    span_id_val: span_id,
    parent_span_id_val: parent_span_id,
    name_val: name,
    start_ms_val: self.clock.now_ms(),
    end_ms_val: None,
    attributes: attrs,
    events: [],
    status_val: None,
    ended: false,
    clock: self.clock,
    on_end: snap => {
      if self.active_count > 0 {
        self.active_count = self.active_count - 1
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
  }
}

///|
/// Execute an async `body` inside a new span, guaranteeing `span.end(status=...)`
/// executes via `defer` on success, failure, defect, AND coroutine cancellation.
pub async fn[A, E] Tracer::with_span_async(
  self : Tracer,
  name : String,
  body : async (Span) -> @Concurrent.Outcome[A, E],
  parent? : Span,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> @Concurrent.Outcome[A, E] noraise {
  let span = self.start_span(name, parent?, attributes~)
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
  attributes~ : ArrayView[(String, String)] = [][:],
) -> A raise? {
  let span = self.start_span(name, parent?, attributes~)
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
