/// - **Overlay**: raii-async — Bounded batching and periodic flushing OTLP/HTTP exporter with retry, cooldown, and cancellation-safe shutdown.

///|
let next_flusher_entry_id : Ref[UInt64] = { val: 1UL, }

///|
priv struct FlusherEntry {
  id : UInt64
  run : async () -> Unit noraise
}

///|
/// Registry of OTLP exporter flush operations shared across signals so a single
/// `flush()` drains buffered logs, metrics, and traces concurrently
/// (Effect `OtlpExporter.Flusher`).
pub struct OtlpFlusher {
  priv entries : Array[FlusherEntry]
}

///|
let otlp_flusher_tag : @Layer.ServiceTag[OtlpFlusher] = @Layer.ServiceTag::new(
  "opraying/concurrent/Otlp/OtlpFlusher",
)

///|
/// Service tag under which `OtlpFlusher` is registered in a `@Layer.Context`.
pub fn OtlpFlusher::tag() -> @Layer.ServiceTag[OtlpFlusher] {
  otlp_flusher_tag
}

///|
/// Create a fresh empty `OtlpFlusher` registry.
#alias(make)
pub fn OtlpFlusher::new() -> OtlpFlusher {
  { entries: [], }
}

///|
/// Return the number of exporters currently registered in this `OtlpFlusher`.
pub fn OtlpFlusher::size(self : OtlpFlusher) -> Int32 {
  self.entries.length()
}

///|
/// Register a flush callback on this `OtlpFlusher`, automatically removing it
/// when `scope` closes (if provided).
pub fn OtlpFlusher::register(
  self : OtlpFlusher,
  run : async () -> Unit noraise,
  scope? : @Async.AsyncScope,
) -> Result[Unit, String] {
  let id = next_flusher_entry_id.val
  next_flusher_entry_id.val = id + 1UL
  self.entries.push({ id, run, })
  match scope {
    None => Ok(())
    Some(sc) =>
      match
        sc.add_finalizer("OtlpFlusher::unregister", _ => {
          self.unregister(id)
          Ok(())
        }) {
        Ok(_) => Ok(())
        Err(msg) => {
          self.unregister(id)
          Err(msg)
        }
      }
  }
}

///|
fn OtlpFlusher::unregister(self : OtlpFlusher, id : UInt64) -> Unit {
  let mut idx = -1
  for i in 0..<self.entries.length() {
    if self.entries[i].id == id {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.entries.remove(idx))
  }
}

///|
/// Drain all registered exporters concurrently. Never raises; an empty registry
/// is a no-op.
pub async fn OtlpFlusher::flush(self : OtlpFlusher) -> Unit noraise {
  if self.entries.is_empty() {
    return
  }
  let snapshot = self.entries.copy()
  let _ : @Concurrent.Outcome[Unit, Unit] = @Async.for_each_discard_concurrent(
    snapshot[:],
    concurrency=Unbounded,
    (entry, _) => {
      (entry.run)()
      @Concurrent.Outcome::Success(())
    },
  )
}

///|
/// Bounded batching & periodic flushing OTLP/HTTP exporter with injectable
/// `@Async.AsyncClock`, `@Schedule.StepSchedule` retry policy, temporary cooldown
/// after repeated failures, and cancellation-safe finalizer flush on scope close
/// (Effect `OtlpExporter`).
pub struct OtlpExporter[A] {
  priv label_ : String
  priv url_ : String
  priv client : @Http.HttpClient
  priv base_request : @Http.HttpClientRequest
  priv compression : String
  priv clock : @Async.AsyncClock
  priv export_interval : @Concurrent.Duration
  priv shutdown_timeout : @Concurrent.Duration
  priv max_batch_size : Int32
  priv max_queue_size : Int32
  priv concurrency : Int32
  priv export_empty : Bool
  priv on_drop : ((Int32) -> Unit)?
  priv body_fn : (ArrayView[A]) -> (@Http.HttpBody, () -> Unit)
  priv queue : Array[A]
  priv mut disabled_until_ms : Int64?
  priv mut stopping : Bool
  priv mut closed : Bool
  priv mut dropped_count_ : Int64
  priv mut exported_batches_ : Int64
  priv mut exported_items_ : Int64
  priv mut failed_batches_ : Int64
  priv armed : @Async.Latch
  priv wake : @Async.Latch
  priv stop_latch : @Async.Latch
  priv shutdown_cancel : @Async.Latch
  priv mut in_flight : Int32
  priv idle_latch : @Async.Latch
}

///|
/// Layer providing a shared `OtlpFlusher` under `OtlpFlusher::tag()`
/// (reuses an existing `OtlpFlusher` from the input `Context` when already
/// provided upstream, otherwise creates a fresh registry; Effect
/// `OtlpExporter.layerFlusher`).
pub fn[E] OtlpExporter::layer_flusher() -> @Layer.Layer[E] {
  @Layer.Layer::from_context((input, _scope) => {
    let flusher = match input.get(otlp_flusher_tag) {
      Some(existing) => existing
      None => OtlpFlusher::new()
    }
    @Concurrent.Outcome::Success(
      @Layer.Context::make(otlp_flusher_tag, flusher),
    )
  })
}

///|
fn default_otlp_retry_schedule() -> @Schedule.StepSchedule[
  Int32,
  @Http.HttpClientError,
] {
  @Schedule.StepSchedule::spaced(@Concurrent.Duration::seconds(1L))
}

///|
/// Create a bounded OTLP/HTTP batch exporter.
///
/// - Buffers pushed items up to `max_queue_size` (defaults to `max(2048, max_batch_size)`),
///   dropping new arrivals on overflow and invoking `on_drop(1)`.
/// - Drains FIFO batches of at most `max_batch_size` (pass `0` with `export_empty=true`
///   for snapshot-based exporters like `OtlpMetrics`), with up to `concurrency`
///   concurrent HTTP POSTs (default `4`; `<= 0` means unbounded).
/// - Retries transient failures (`408`, `429` honoring `Retry-After`, `500`, `502`,
///   `503`, `504`, transport errors) using `retry_schedule` (default `1s` spaced) up
///   to `retry_times` retries (default `3`) on the injectable `clock`.
/// - On exhausted failure, clears the queue and enters a 60-second cooldown window.
/// - When `scope` is provided, registers a cancellation-protected finalizer that
///   stops the periodic loop and flushes buffered items bounded by `shutdown_timeout`.
/// - When `group` is provided, automatically spawns `run_loop()` as a background task.
/// - When `flusher` is provided, registers `flush()` in the shared `OtlpFlusher`.
pub fn[A] OtlpExporter::make(
  url~ : String,
  label~ : String,
  client~ : @Http.HttpClient,
  body~ : (ArrayView[A]) -> (@Http.HttpBody, () -> Unit),
  headers? : @Http.Headers,
  compression~ : String = "none",
  export_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  max_batch_size~ : Int32 = 1000,
  max_queue_size? : Int32,
  concurrency~ : Int32 = 4,
  on_drop? : (Int32) -> Unit,
  export_empty~ : Bool = false,
  shutdown_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(3L),
  retry_schedule? : @Schedule.StepSchedule[Int32, @Http.HttpClientError],
  retry_times~ : Int32 = 3,
  clock? : @Async.AsyncClock,
  scope? : @Async.AsyncScope,
  group? : @async.TaskGroup,
  flusher? : OtlpFlusher,
) -> OtlpExporter[A] {
  let effective_clock = match clock {
    Some(c) => c
    None => @Async.AsyncClock::live()
  }
  let effective_compression = otlp_trim(compression).to_lower()
  let effective_interval = @Concurrent.Duration::max(
    export_interval,
    @Concurrent.Duration::zero(),
  )
  let effective_shutdown = @Concurrent.Duration::max(
    shutdown_timeout,
    @Concurrent.Duration::zero(),
  )
  let effective_batch = if max_batch_size < 0 { 0 } else { max_batch_size }
  let effective_queue = match max_queue_size {
    Some(q) => if q < 0 { 0 } else { q }
    None => if effective_batch > 2048 { effective_batch } else { 2048 }
  }
  let schedule = match retry_schedule {
    Some(s) => s
    None => default_otlp_retry_schedule()
  }
  let effective_times = if retry_times < 0 { 0 } else { retry_times }
  let transport = client
    .filter_status_ok()
    .retry_transient(
      schedule,
      times=effective_times,
      retry_on=ErrorsOnly,
      clock=effective_clock,
    )
  let exporter_ua = "OTel-OTLP-Exporter-MoonBit-\{label}/\{@Concurrent.version()}"
  let base_headers = match headers {
    Some(h) => h
    None => @Http.Headers::empty()
  }
  let final_headers = match base_headers.get("user-agent") {
    Some(existing) if !existing.is_empty() =>
      base_headers.set("user-agent", "\{existing} \{exporter_ua}")
    _ => base_headers.set("user-agent", exporter_ua)
  }
  let base_request = @Http.HttpClientRequest::post(url, headers=final_headers)
  let exports_empty_mode = effective_batch == 0 && export_empty
  let exporter : OtlpExporter[A] = {
    label_: label,
    url_: url,
    client: transport,
    base_request,
    compression: effective_compression,
    clock: effective_clock,
    export_interval: effective_interval,
    shutdown_timeout: effective_shutdown,
    max_batch_size: effective_batch,
    max_queue_size: effective_queue,
    concurrency,
    export_empty: exports_empty_mode,
    on_drop,
    body_fn: body,
    queue: [],
    disabled_until_ms: None,
    stopping: false,
    closed: false,
    dropped_count_: 0L,
    exported_batches_: 0L,
    exported_items_: 0L,
    failed_batches_: 0L,
    armed: @Async.Latch::new(initial_open=exports_empty_mode),
    wake: @Async.Latch::new(initial_open=false),
    stop_latch: @Async.Latch::new(initial_open=false),
    shutdown_cancel: @Async.Latch::new(initial_open=false),
    in_flight: 0,
    idle_latch: @Async.Latch::new(initial_open=true),
  }
  if flusher is Some(fl) {
    ignore(fl.register(() => exporter.flush(), scope?))
  }
  if scope is Some(sc) {
    ignore(
      sc.add_finalizer("OtlpExporter::\{label}", _ => {
        exporter.shutdown()
        Ok(())
      }),
    )
  }
  if group is Some(g) {
    g.spawn_bg(no_wait=true, () => exporter.run_loop())
  }
  exporter
}

///|
fn[A] OtlpExporter::is_disabled(self : OtlpExporter[A]) -> Bool {
  match self.disabled_until_ms {
    None => false
    Some(until_ms) =>
      if self.clock.now_ms() < until_ms {
        true
      } else {
        self.disabled_until_ms = None
        false
      }
  }
}

///|
fn[A] OtlpExporter::is_stopped(self : OtlpExporter[A]) -> Bool {
  self.closed || self.is_disabled()
}

///|
/// Enqueue an item for OTLP export. Drops the item and calls `on_drop(1)` if the
/// queue is already at `max_queue_size`, or drops silently if closed or in cooldown.
/// When `max_batch_size` is reached, wakes any running periodic export loop immediately.
pub fn[A] OtlpExporter::push(self : OtlpExporter[A], item : A) -> Unit {
  if self.is_stopped() || self.stopping {
    return
  }
  if self.queue.length() >= self.max_queue_size {
    self.dropped_count_ = self.dropped_count_ + 1L
    if self.on_drop is Some(cb) {
      cb(1)
    }
    return
  }
  self.queue.push(item)
  ignore(self.armed.open())
  if self.max_batch_size > 0 && self.queue.length() >= self.max_batch_size {
    ignore(self.wake.open())
  }
}

///|
/// Return the exporter's diagnostic label (e.g. `"OtlpLogger"`, `"OtlpTracer"`).
pub fn[A] OtlpExporter::label(self : OtlpExporter[A]) -> String {
  self.label_
}

///|
/// Return the target OTLP endpoint URL.
pub fn[A] OtlpExporter::url(self : OtlpExporter[A]) -> String {
  self.url_
}

///|
/// Return the current number of buffered items waiting in the queue.
pub fn[A] OtlpExporter::pending_count(self : OtlpExporter[A]) -> Int32 {
  self.queue.length()
}

///|
/// Return the total number of items dropped due to queue overflow.
pub fn[A] OtlpExporter::dropped_count(self : OtlpExporter[A]) -> Int64 {
  self.dropped_count_
}

///|
/// Return the total number of batches successfully exported (HTTP 2xx).
pub fn[A] OtlpExporter::exported_batches(self : OtlpExporter[A]) -> Int64 {
  self.exported_batches_
}

///|
/// Return the total number of items successfully exported.
pub fn[A] OtlpExporter::exported_items(self : OtlpExporter[A]) -> Int64 {
  self.exported_items_
}

///|
/// Return the total number of batches that failed after exhausting retries.
pub fn[A] OtlpExporter::failed_batches(self : OtlpExporter[A]) -> Int64 {
  self.failed_batches_
}

///|
/// Return `true` when this exporter has been shut down.
pub fn[A] OtlpExporter::is_closed(self : OtlpExporter[A]) -> Bool {
  self.closed
}

///|
fn[A] OtlpExporter::take_batches(self : OtlpExporter[A]) -> Array[Array[A]] {
  let batches : Array[Array[A]] = []
  if self.queue.is_empty() {
    return batches
  }
  let all = self.queue.copy()
  self.queue.clear()
  if self.max_batch_size <= 0 || all.length() <= self.max_batch_size {
    batches.push(all)
    return batches
  }
  let mut idx = 0
  let total = all.length()
  while idx < total {
    let end = if idx + self.max_batch_size < total {
      idx + self.max_batch_size
    } else {
      total
    }
    let chunk : Array[A] = []
    for i in idx..<end {
      chunk.push(all[i])
    }
    batches.push(chunk)
    idx = end
  }
  batches
}

///|
async fn[A] OtlpExporter::export_batch(
  self : OtlpExporter[A],
  items : Array[A],
) -> Bool noraise {
  if self.is_stopped() {
    return false
  }
  self.in_flight = self.in_flight + 1
  ignore(self.idle_latch.close())
  defer {
    self.in_flight = self.in_flight - 1
    if self.in_flight <= 0 {
      self.in_flight = 0
      ignore(self.idle_latch.open())
    }
  }
  let (raw_body, on_success) = (self.body_fn)(items[:])
  let request = if self.compression == "gzip" {
    match raw_body {
      BytesBody(raw_bytes, content_type~) => {
        let compressed = @gzip.compress(raw_bytes[:])
        self.base_request
        .set_body(@Http.HttpBody::uint8_array(compressed, content_type~))
        .set_header("content-encoding", "gzip")
      }
      StreamBody(_, content_type~, ..) =>
        match raw_body.to_bytes() {
          Success(raw_bytes) => {
            let compressed = @gzip.compress(raw_bytes[:])
            self.base_request
            .set_body(@Http.HttpBody::uint8_array(compressed, content_type~))
            .set_header("content-encoding", "gzip")
          }
          _ => self.base_request.set_body(raw_body)
        }
      Empty => self.base_request.set_body(raw_body)
    }
  } else {
    self.base_request.set_body(raw_body)
  }
  let raced : @Concurrent.Outcome[
    @Concurrent.Outcome[@Http.HttpClientResponse, @Http.HttpClientError],
    Unit,
  ] = @Async.race(
    () => @Concurrent.Outcome::Success(self.client.execute(request)),
    () => {
      ignore(self.shutdown_cancel.when_open())
      @Concurrent.Outcome::Success(
        @Concurrent.Outcome::Interrupted(
          UserRequested("OtlpExporter shutdown timeout"),
        ),
      )
    },
  )
  let exec_out : @Concurrent.Outcome[
    @Http.HttpClientResponse,
    @Http.HttpClientError,
  ] = match raced {
    Success(inner) => inner
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
    Failure(_) | FailureWithCleanup(_, _) =>
      Interrupted(UserRequested("OtlpExporter shutdown timeout"))
  }
  match exec_out {
    Success(response) => {
      // Drain response body cleanly so any underlying transport can reuse connections.
      ignore(response.bytes())
      on_success()
      self.exported_batches_ = self.exported_batches_ + 1L
      self.exported_items_ = self.exported_items_ + items.length().to_int64()
      true
    }
    Interrupted(_) | InterruptedWithCleanup(_, _) => false
    Failure(_) | FailureWithCleanup(_, _) | Defect(_) => {
      self.failed_batches_ = self.failed_batches_ + 1L
      self.queue.clear()
      if !self.is_disabled() {
        self.disabled_until_ms = Some(self.clock.now_ms() + 60_000L)
      }
      false
    }
  }
}

///|
/// Drain all currently buffered items in FIFO batches of at most `max_batch_size`
/// (or export one fresh snapshot when `export_empty` is enabled). Never raises.
/// Respects `concurrency` and the temporary-disable cooldown window.
pub async fn[A] OtlpExporter::flush(self : OtlpExporter[A]) -> Unit noraise {
  if self.closed || self.is_disabled() {
    ignore(self.idle_latch.when_open())
    return
  }
  if self.export_empty {
    ignore(self.export_batch([]))
    ignore(self.idle_latch.when_open())
    return
  }
  let batches = self.take_batches()
  if batches.is_empty() {
    ignore(self.idle_latch.when_open())
    return
  }
  let conc : @Async.Concurrency = if self.concurrency <= 0 {
    Unbounded
  } else if self.concurrency == 1 {
    Sequential_
  } else {
    Bounded(self.concurrency)
  }
  let _ : @Concurrent.Outcome[Unit, Unit] = @Async.for_each_discard_concurrent(
    batches[:],
    concurrency=conc,
    (batch, _) => {
      ignore(self.export_batch(batch))
      @Concurrent.Outcome::Success(())
    },
  )
  ignore(self.idle_latch.when_open())
  if self.queue.is_empty() && !self.export_empty && self.in_flight == 0 {
    ignore(self.armed.close())
  }
}

///|
/// Run the periodic export timer loop until `shutdown()` or task cancellation.
/// Sleeps on the injectable `clock` only while items are buffered (or `export_empty`
/// is enabled), waking immediately when `max_batch_size` is reached or `shutdown()`
/// is called.
pub async fn[A] OtlpExporter::run_loop(self : OtlpExporter[A]) -> Unit noraise {
  while !self.stopping && !self.closed && !@async.is_being_cancelled() {
    if self.max_batch_size > 0 &&
      self.queue.length() >= self.max_batch_size &&
      !self.is_disabled() {
      self.flush()
      continue
    }
    ignore(self.wake.close())
    if !self.armed.is_open() {
      let ready : @Concurrent.Outcome[Bool, Unit] = @Async.race(
        () => {
          ignore(self.armed.when_open())
          @Concurrent.Outcome::Success(true)
        },
        () => {
          ignore(self.stop_latch.when_open())
          @Concurrent.Outcome::Success(false)
        },
      )
      match ready {
        Success(false) | Interrupted(_) | InterruptedWithCleanup(_, _) => break
        _ => ()
      }
    }
    if self.stopping || self.closed || @async.is_being_cancelled() {
      break
    }
    if self.max_batch_size > 0 &&
      self.queue.length() >= self.max_batch_size &&
      !self.is_disabled() {
      self.flush()
      continue
    }
    let fired : @Concurrent.Outcome[Bool, Unit] = if self.export_interval.is_finite() {
      let branches : Array[async () -> @Concurrent.Outcome[Bool, Unit]] = [
        () => {
          let ok = self.clock.sleep(self.export_interval)
          @Concurrent.Outcome::Success(ok)
        },
        () => {
          let ok = self.wake.when_open()
          @Concurrent.Outcome::Success(ok)
        },
        () => {
          ignore(self.stop_latch.when_open())
          @Concurrent.Outcome::Success(false)
        },
      ]
      @Async.race_all(branches[:])
    } else {
      @Async.race(
        () => {
          let ok = self.wake.when_open()
          @Concurrent.Outcome::Success(ok)
        },
        () => {
          ignore(self.stop_latch.when_open())
          @Concurrent.Outcome::Success(false)
        },
      )
    }
    match fired {
      Success(true) =>
        if !self.stopping && !self.closed && !@async.is_being_cancelled() {
          self.flush()
        }
      _ => break
    }
  }
}

///|
/// Stop periodic exporting and perform a cancellation-protected final flush of
/// buffered items bounded by `shutdown_timeout`, then close the exporter and
/// clear any remaining unsent items.
pub async fn[A] OtlpExporter::shutdown(self : OtlpExporter[A]) -> Unit noraise {
  if self.closed {
    return
  }
  self.stopping = true
  ignore(self.stop_latch.open())
  ignore(self.wake.open())
  ignore(self.armed.open())
  let _ = @async.protect_from_cancel(() => {
    let _ : @Concurrent.Outcome[Unit, Unit] = self.clock.timeout_outcome(
      self.shutdown_timeout,
      () => {
        self.flush()
        @Concurrent.Outcome::Success(())
      },
    )
    if self.in_flight > 0 {
      ignore(self.shutdown_cancel.open())
      ignore(self.idle_latch.when_open())
    }
  }) catch {
    _ => ()
  }
  ignore(self.shutdown_cancel.open())
  self.closed = true
  self.queue.clear()
}
