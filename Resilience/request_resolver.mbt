/// - **Overlay**: raii-async — Effect-style DataLoader micro-batching `RequestResolver[K, V, E]`.

///|
let next_resolver_batch_id : Ref[UInt64] = { val: 1UL, }

///|
priv struct PendingKeyWaiter[V, E] {
  deferred : @Async.Deferred[V, E]
  mut waiter_count : Int32
}

///|
priv struct PendingBatch[K, V, E] {
  id : UInt64
  keys : Array[K]
  waiters : Array[(K, PendingKeyWaiter[V, E])]
  flush_cond : @cond_var.Cond
  handoff_cond : @cond_var.Cond
  cancel_cond : @cond_var.Cond
  mut active_callers : Int32
  mut driver_active : Bool
  mut handoff_gen : UInt64
  mut flushed : Bool
  mut dispatched : Bool
  mut all_cancelled : Bool
  mut deadline_ms : Int64?
}

///|
priv struct InFlightEntry[K, V, E] {
  batch : PendingBatch[K, V, E]
  waiter : PendingKeyWaiter[V, E]
}

///|
priv struct ResolverState[K, V, E] {
  mut active_batch : PendingBatch[K, V, E]?
  in_flight : Map[K, Array[InFlightEntry[K, V, E]]]
  mut batch_count_val : Int32
}

///|
fn[K : Eq + Hash, V, E] ResolverState::new() -> ResolverState[K, V, E] {
  { active_batch: None, in_flight: Map([]), batch_count_val: 0, }
}

///|
/// Per-request settlement handle passed to heterogeneous `RequestResolver::from_entries`
/// batch handlers, enabling independent success, typed failure, or cause settlement per key.
pub struct RequestEntry[K, V, E] {
  priv key_val : K
  priv deferred : @Async.Deferred[V, E]
  /// Set when the batch handler itself failed or died (Effect's runAll exit
  /// failing); unsettled entries then receive that cause instead of the
  /// "did not complete" defect, and RequestResolver::race falls back.
  priv batch_failure : Ref[@Concurrent.Cause[E]?]
}

///|
/// Report that the batch handler failed with typed error err (Effect's
/// resolver runAll failing with a Fail cause). Entries the handler already
/// completed keep their results; the others fail with err.
pub fn[K, V, E] RequestEntry::fail_batch(
  self : RequestEntry[K, V, E],
  err : E,
) -> Unit {
  if self.batch_failure.val is None {
    self.batch_failure.val = Some(@Concurrent.Cause::fail(err))
  }
}

///|
/// Report that the batch handler died with the given defect message (Effect's
/// resolver runAll dying). Entries the handler already completed keep their
/// results; the others die with that defect.
pub fn[K, V, E] RequestEntry::die_batch(
  self : RequestEntry[K, V, E],
  message : String,
) -> Unit {
  if self.batch_failure.val is None {
    self.batch_failure.val = Some(
      @Concurrent.Cause::die({ message, location: "", }),
    )
  }
}

///|
/// Return the request key associated with this `RequestEntry`.
pub fn[K, V, E] RequestEntry::key(self : RequestEntry[K, V, E]) -> K {
  self.key_val
}

///|
/// Settle this entry with a successful `value`. Returns `true` if this call settled it.
pub fn[K, V, E] RequestEntry::succeed(
  self : RequestEntry[K, V, E],
  value : V,
) -> Bool {
  self.deferred.succeed(value)
}

///|
/// Settle this entry with typed domain error `err`. Returns `true` if this call settled it.
pub fn[K, V, E] RequestEntry::fail(
  self : RequestEntry[K, V, E],
  err : E,
) -> Bool {
  self.deferred.fail(err)
}

///|
/// Settle this entry with a lossless `@Concurrent.Cause[E]`. Returns `true` if this call settled it.
pub fn[K, V, E] RequestEntry::fail_cause(
  self : RequestEntry[K, V, E],
  cause : @Concurrent.Cause[E],
) -> Bool {
  self.deferred.fail_cause(cause)
}

///|
/// Settle this entry with an explicit `@Concurrent.Exit[V, E]`. Returns `true` if this call settled it.
#alias(complete_effect)
pub fn[K, V, E] RequestEntry::complete(
  self : RequestEntry[K, V, E],
  exit : @Concurrent.Exit[V, E],
) -> Bool {
  self.deferred.complete(exit)
}

///|
/// Return `true` if this entry has already been settled.
pub fn[K, V, E] RequestEntry::is_done(self : RequestEntry[K, V, E]) -> Bool {
  self.deferred.is_done()
}

///|
/// Construct a `RequestEntry[K, V, E]` pairing `key` with a settlement `@Async.Deferred[V, E]`.
pub fn[K, V, E] RequestEntry::make_entry(
  key : K,
  deferred : @Async.Deferred[V, E],
) -> RequestEntry[K, V, E] {
  { key_val: key, deferred, batch_failure: Ref(None), }
}

///|
/// Tagged request key pairing a string discriminator `tag` with a typed `payload`,
/// constructed via `RequestEntry::tagged` and dispatched by
/// `RequestResolver::from_effect_tagged`.
#derive(Eq, Hash, @debug.Debug)
pub(all) struct TaggedRequest[K] {
  tag : String
  payload : K
}

///|
pub impl[K : @debug.Debug] Show for TaggedRequest[K] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend TaggedRequest with Show::{output}

///|
/// Create a constructor function for untagged `RequestEntry[K, V, E]` values,
/// pairing each key `K` with a fresh settlement `@Async.Deferred[V, E]`
/// (Effect v4 `Request.of` parity).
pub fn[K, V, E] RequestEntry::of() -> (K) -> RequestEntry[K, V, E] {
  fn(key) { RequestEntry::make_entry(key, @Async.Deferred::new()) }
}

///|
/// Create a constructor function that attaches a fixed discriminator `tag` to
/// each payload `K`, producing a `TaggedRequest[K]` usable with
/// `RequestResolver::from_effect_tagged` (Effect v4 `Request.tagged` parity).
pub fn[K] RequestEntry::tagged(tag : String) -> (K) -> TaggedRequest[K] {
  fn(payload) { { tag, payload, } }
}

///|
/// Effect-style DataLoader micro-batching resolver.
///
/// Concurrent `request(key)` calls within `batch_window_ms` are coalesced into a single
/// batch invocation (flushing early when `max_batch_size` entries arrive).
/// Like Effect, every request entry is batched separately: identical keys are not
/// merged, neither within a pending batch nor against in-flight batches.
/// Every pending `@Async.Deferred[V, E]` is guaranteed to settle via `defer`
/// even if the batch handler fails, omits keys, raises a defect, or is cancelled.

///|
/// A resolver batch runner (Effect's runAll): completes the given entries.
type ResolverRunAll[K, V, E] = async (ArrayView[RequestEntry[K, V, E]]) -> Unit

///|
pub struct RequestResolver[K, V, E] {
  priv batch_window_ms : Int32
  priv max_batch_size : Int32
  priv run_entries : async (ArrayView[RequestEntry[K, V, E]]) -> Unit
  priv custom_request : (async (K) -> @Concurrent.Exit[V, E] noraise)?
  // Effect `runAll` semantics: the batch runner as seen by combinators that call
  // `self.runAll` directly (`race`), i.e. without any `withCache` pre-check.
  priv run_all_no_cache : async (ArrayView[RequestEntry[K, V, E]]) -> Unit
  priv batch_count_fn : (() -> Int32)?
  priv in_flight_count_fn : (() -> Int32)?
  priv state : ResolverState[K, V, E]
  priv clock : @Async.AsyncClock?
}

///|
/// Create a new `RequestResolver[K, V, E]` with heterogeneous per-entry settlement.
/// Any entry left unsettled when `handler` exits is automatically settled with a `Defect`
/// via `defer` so callers never hang.
pub fn[K : Eq + Hash, V, E] RequestResolver::from_entries(
  batch_window_ms~ : Int32,
  max_batch_size~ : Int32,
  handler : async (ArrayView[RequestEntry[K, V, E]]) -> Unit,
) -> RequestResolver[K, V, E] {
  let win = if batch_window_ms < 0 { 0 } else { batch_window_ms }
  let max_sz = if max_batch_size < 1 { 1 } else { max_batch_size }
  {
    batch_window_ms: win,
    max_batch_size: max_sz,
    run_entries: handler,
    custom_request: None,
    run_all_no_cache: handler,
    batch_count_fn: None,
    in_flight_count_fn: None,
    state: ResolverState::new(),
    clock: None,
  }
}

///|
/// Create a new `RequestResolver[K, V, E]` with micro-batching window `batch_window_ms`
/// and batch flush threshold `max_batch_size`.
#alias(make)
pub fn[K : Eq + Hash, V, E] RequestResolver::new(
  batch_window_ms~ : Int32,
  max_batch_size~ : Int32,
  run_batch : async (ArrayView[K]) -> @Concurrent.Outcome[Map[K, V], E],
) -> RequestResolver[K, V, E] {
  let handler : async (ArrayView[RequestEntry[K, V, E]]) -> Unit = async fn(
    entries,
  ) {
    let keys : Array[K] = []
    for entry in entries {
      keys.push(entry.key())
    }
    let batch_out : @Concurrent.Outcome[Map[K, V], E] = match
      (@async.handle_cancellation(() => run_batch(keys[:])) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "run_batch raised unexpected error: \{@debug.to_string(err)}",
              location: "RequestResolver::drive_batch",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("request resolver run_batch cancelled"),
        )
    }
    match batch_out {
      Success(result_map) =>
        for entry in entries {
          match result_map.get(entry.key()) {
            Some(v) => ignore(entry.succeed(v))
            None =>
              ignore(
                entry.fail_cause(
                  @Concurrent.Cause::die({
                    message: "request resolver batch response omitted requested key",
                    location: "RequestResolver::drive_batch",
                  }),
                ),
              )
          }
        }
      other => {
        let cause = other.to_cause()
        for entry in entries {
          if !entry.is_done() {
            ignore(entry.fail_cause(cause))
          }
        }
      }
    }
  }
  RequestResolver::from_entries(batch_window_ms~, max_batch_size~, handler)
}

///|
/// Run `req_fn` once per entry concurrently, completing each entry with its exit.
fn[K, V, E] resolver_per_key_run(
  req_fn : async (K) -> @Concurrent.Exit[V, E] noraise,
) -> async (ArrayView[RequestEntry[K, V, E]]) -> Unit {
  async fn(entries) {
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        for entry in entries {
          let e = entry
          group.spawn_bg(() => ignore(e.complete(req_fn(e.key()))))
        }
      })
    }) catch {
      _ => None
    }
  }
}

///|
fn[K, V, E] RequestResolver::effective_run_entries(
  self : RequestResolver[K, V, E],
) -> async (ArrayView[RequestEntry[K, V, E]]) -> Unit {
  match self.custom_request {
    None => self.run_entries
    Some(req_fn) => resolver_per_key_run(req_fn)
  }
}

///|
/// Return a configured `RequestResolver[K, V, E]` with its batch coalescing window
/// updated to `delay`, sharing active batch and in-flight state with `self`.
pub fn[K, V, E, D : @Concurrent.ToDuration] RequestResolver::set_delay(
  self : RequestResolver[K, V, E],
  delay : D,
) -> RequestResolver[K, V, E] {
  let ms = to_duration_ms(delay)
  let win = if ms <= 0L {
    0
  } else if ms > 2147483647L {
    2147483647
  } else {
    ms.to_int()
  }
  {
    batch_window_ms: win,
    max_batch_size: self.max_batch_size,
    run_entries: self.run_entries,
    custom_request: self.custom_request,
    run_all_no_cache: self.run_all_no_cache,
    batch_count_fn: self.batch_count_fn,
    in_flight_count_fn: self.in_flight_count_fn,
    state: self.state,
    clock: self.clock,
  }
}

///|
/// Return a `RequestResolver[K, V, E]` whose batch coalescing window uses `clock`
/// (enabling deterministic `@Concurrent.TestClock` testing without real wall-clock sleeps),
/// sharing active batch and in-flight state with `self`.
pub fn[K, V, E] RequestResolver::with_clock(
  self : RequestResolver[K, V, E],
  clock : @Async.AsyncClock,
) -> RequestResolver[K, V, E] {
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: self.max_batch_size,
    run_entries: self.run_entries,
    custom_request: self.custom_request,
    run_all_no_cache: self.run_all_no_cache,
    batch_count_fn: self.batch_count_fn,
    in_flight_count_fn: self.in_flight_count_fn,
    state: self.state,
    clock: Some(clock),
  }
}

///|
/// Partition every flushed batch by group key `G` (computed via `group_by`) and dispatch
/// each sub-batch independently while sharing the same in-flight tracking.
pub fn[K : Eq + Hash, G : Eq + Hash, V, E] RequestResolver::grouped(
  self : RequestResolver[K, V, E],
  group_by : (K) -> G,
) -> RequestResolver[K, V, E] {
  let mk_grouped : (ResolverRunAll[K, V, E]) -> ResolverRunAll[K, V, E] = base_run => {
    async fn(entries) {
      let group_order : Array[G] = []
      let buckets : Map[G, Array[RequestEntry[K, V, E]]] = Map([])
      for entry in entries {
        let g = group_by(entry.key())
        match buckets.get(g) {
          Some(arr) => arr.push(entry)
          None => {
            group_order.push(g)
            buckets[g] = [entry]
          }
        }
      }
      if group_order.length() == 1 {
        match buckets.get(group_order[0]) {
          Some(sub_entries) => base_run(sub_entries[:])
          None => ()
        }
        return
      }
      @async.with_task_group(group => {
        for g in group_order {
          match buckets.get(g) {
            Some(sub_entries) => {
              let slice_entries = sub_entries
              group.spawn_bg(() => {
                let mut sub_raised : Error? = None
                let mut sub_cancelled = false
                defer (for entry in slice_entries {
                  if !entry.is_done() {
                    if sub_cancelled {
                      ignore(
                        entry.complete(
                          @Concurrent.Exit::ExitFailure(
                            @Concurrent.Cause::interrupt(
                              UserRequested(
                                "grouped request resolver batch cancelled",
                              ),
                            ),
                          ),
                        ),
                      )
                    } else {
                      match sub_raised {
                        Some(err) =>
                          ignore(
                            entry.fail_cause(
                              @Concurrent.Cause::die({
                                message: "grouped request resolver handler raised: \{@debug.to_string(err)}",
                                location: "RequestResolver::grouped",
                              }),
                            ),
                          )
                        None =>
                          ignore(
                            entry.fail_cause(
                              @Concurrent.Cause::die({
                                message: "grouped request resolver handler left entry unsettled",
                                location: "RequestResolver::grouped",
                              }),
                            ),
                          )
                      }
                    }
                  }
                })
                let ok = @async.handle_cancellation(() => {
                  base_run(slice_entries[:])
                }) catch {
                  err => {
                    sub_raised = Some(err)
                    Some(())
                  }
                }
                if ok is None {
                  sub_cancelled = true
                }
              })
            }
            None => ()
          }
        }
      })
    }
  }
  let grouped_handler = mk_grouped(self.effective_run_entries())
  let grouped_no_cache = mk_grouped(self.run_all_no_cache)
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: self.max_batch_size,
    run_entries: grouped_handler,
    custom_request: None,
    run_all_no_cache: grouped_no_cache,
    batch_count_fn: None,
    in_flight_count_fn: None,
    state: ResolverState::new(),
    clock: self.clock,
  }
}

///|
/// Wrap every flushed batch dispatch with `before` / `after` middleware hooks.
/// `after` is always executed inside a cancellation-protected `defer` block once `before` succeeds.
pub fn[K : Eq + Hash, V, E, S] RequestResolver::around(
  self : RequestResolver[K, V, E],
  before : async (ArrayView[K]) -> S,
  after : async (ArrayView[K], S) -> Unit,
) -> RequestResolver[K, V, E] {
  let mk_around : (ResolverRunAll[K, V, E]) -> ResolverRunAll[K, V, E] = base_run => {
    async fn(entries) {
      let keys : Array[K] = []
      for entry in entries {
        keys.push(entry.key())
      }
      let state = before(keys[:])
      defer @async.protect_from_cancel(() => {
        after(keys[:], state) catch {
          _ => ()
        }
      })
      base_run(entries)
    }
  }
  let wrapped = mk_around(self.effective_run_entries())
  let wrapped_no_cache = mk_around(self.run_all_no_cache)
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: self.max_batch_size,
    run_entries: wrapped,
    custom_request: None,
    run_all_no_cache: wrapped_no_cache,
    batch_count_fn: None,
    in_flight_count_fn: None,
    state: ResolverState::new(),
    clock: self.clock,
  }
}

///|
/// Wrap every flushed batch dispatch of `self` in an `@Observe.Tracer` span named
/// `name`, attaching `request.batch_size` and any custom `attributes` and always ending
/// the span under cancellation protection (Effect `RequestResolver.withSpan` parity).
pub fn[K : Eq + Hash, V, E] RequestResolver::with_span(
  self : RequestResolver[K, V, E],
  tracer : @Observe.Tracer,
  name : String,
  kind~ : @Observe.SpanKind = Client,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> RequestResolver[K, V, E] {
  let extra_attrs : Array[(String, String)] = Array(
    capacity=attributes.length(),
  )
  for pair in attributes {
    extra_attrs.push(pair)
  }
  self.around(
    fn(keys) {
      let span = tracer.start_span(name, attributes=extra_attrs[:], kind~)
      span.set_attribute("request.batch_size", keys.length().to_string())
      span
    },
    fn(_keys, span) { span.end() },
  )
}

///|
/// Return a `RequestResolver[K, V, E]` that checks `cache` before dispatching to this
/// resolver and caches both successful results and non-interrupted failures/defects.
pub fn[K : Eq + Hash, V, E] RequestResolver::with_cache(
  self : RequestResolver[K, V, E],
  cache : @State.Cache[K, V, E],
) -> RequestResolver[K, V, E] {
  // Concurrent misses for the same request share one lookup (Effect's
  // withCache attaches later entries to the pending cached entry).
  let pending : Map[K, @Async.Deferred[@Concurrent.Exit[V, E], String]] = Map([])
  let req : async (K) -> @Concurrent.Exit[V, E] noraise = async fn(
    key,
  ) -> @Concurrent.Exit[V, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("cached request resolver call cancelled"),
        ),
      )
    }
    match cache.get_exit_option(key) {
      Some(cached_exit) => cached_exit
      None =>
        match pending.get(key) {
          Some(shared) =>
            match shared.wait() {
              ExitSuccess(ex) => ex
              ExitFailure(_) =>
                @Concurrent.Exit::ExitFailure(
                  @Concurrent.Cause::interrupt(
                    UserRequested(
                      "cached request resolver shared lookup cancelled",
                    ),
                  ),
                )
            }
          None => {
            let shared : @Async.Deferred[@Concurrent.Exit[V, E], String] = @Async.Deferred::new()
            pending[key] = shared
            let ex = self.request(key)
            ignore(pending.remove(key))
            if !ex.has_interrupts() {
              cache.set_exit(key, ex, cache_failures=true)
            }
            ignore(shared.succeed(ex))
            ex
          }
        }
    }
  }
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: self.max_batch_size,
    run_entries: self.run_entries,
    custom_request: Some(req),
    run_all_no_cache: self.run_all_no_cache,
    batch_count_fn: Some(() => self.batch_count()),
    in_flight_count_fn: Some(() => self.in_flight_count()),
    state: ResolverState::new(),
    clock: self.clock,
  }
}

///|
/// Materialize a `@State.Cache[K, V, E]` backed by this `RequestResolver[K, V, E]` as
/// its miss loader, preserving micro-batching across concurrent cache misses.
pub fn[K : Eq + Hash, V, E] RequestResolver::as_cache(
  self : RequestResolver[K, V, E],
  capacity~ : Int32,
  ttl? : @Concurrent.Duration,
  clock~ : @Concurrent.Clock? = None,
) -> @State.Cache[K, V, E] {
  match ttl {
    None =>
      @State.Cache::new(
        capacity~,
        lookup=k => self.request(k).to_outcome(),
        clock~,
      )
    Some(d) =>
      @State.Cache::make_with(
        capacity~,
        lookup=k => self.request(k).to_outcome(),
        time_to_live=(exit, _k) => {
          if exit.is_success() {
            d
          } else {
            @Concurrent.Duration::zero()
          }
        },
        clock~,
      )
  }
}

///|
/// Race this `RequestResolver[K, V, E]` against `other`, mirroring Effect's
/// `RequestResolver.race`: both resolvers batch the same entries, and the race
/// runs the left batch `runAll`. If the left `runAll` succeeds (even when it
/// completes entries with failures), its results are used and the right side
/// never runs. Only when the left `runAll` itself fails or dies does the right
/// resolver's `runAll` run for that batch. A left batch that raises or is
/// cancelled, or that leaves every entry unsettled, also counts as failed.
pub fn[K : Eq + Hash, V, E] RequestResolver::race(
  self : RequestResolver[K, V, E],
  other : RequestResolver[K, V, E],
) -> RequestResolver[K, V, E] {
  let left = self
  let right = other
  let raced = RequestResolver::make_batched(async fn(entries) {
    let shadows : Array[RequestEntry[K, V, E]] = []
    let shadow_failure : Ref[@Concurrent.Cause[E]?] = Ref(None)
    for e in entries {
      shadows.push({
        key_val: e.key_val,
        deferred: @Async.Deferred::new(),
        batch_failure: shadow_failure,
      })
    }
    let mut left_raised = false
    let left_run = left.run_all_no_cache
    let res = @async.handle_cancellation(() => left_run(shadows[:])) catch {
      _ => {
        left_raised = true
        None
      }
    }
    if res is None {
      left_raised = true
    }
    let mut any_left_settled = false
    for sh in shadows {
      if sh.deferred.poll() is Some(_) {
        any_left_settled = true
      }
    }
    let left_failed = left_raised ||
      shadow_failure.val is Some(_) ||
      (!any_left_settled && !shadows.is_empty())
    if left_failed {
      let right_run = right.run_all_no_cache
      right_run(entries)
    } else {
      for i, e in entries {
        match shadows[i].deferred.poll() {
          Some(exit) => ignore(e.complete(exit))
          None => ()
        }
      }
    }
  })
  {
    ..raced,
    batch_count_fn: Some(() => left.batch_count() + right.batch_count()),
    in_flight_count_fn: Some(() => {
      left.in_flight_count() + right.in_flight_count()
    }),
  }
}

///|
/// Return the number of keys currently pending or executing in-flight.
pub fn[K, V, E] RequestResolver::in_flight_count(
  self : RequestResolver[K, V, E],
) -> Int32 {
  match self.in_flight_count_fn {
    Some(f) => f()
    None => {
      let mut n = 0
      self.state.in_flight.each((_, entries) => n = n + entries.length())
      n
    }
  }
}

///|
/// Return the total number of batch dispatches executed so far.
pub fn[K, V, E] RequestResolver::batch_count(
  self : RequestResolver[K, V, E],
) -> Int32 {
  match self.batch_count_fn {
    Some(f) => f()
    None => self.state.batch_count_val
  }
}

///|
fn[K, V, E] RequestResolver::now_ms(self : RequestResolver[K, V, E]) -> Int64 {
  match self.clock {
    Some(clk) => clk.now_ms()
    None => @async.now()
  }
}

///|
fn[K : Eq + Hash, V, E] RequestResolver::clear_batch_in_flight(
  self : RequestResolver[K, V, E],
  batch : PendingBatch[K, V, E],
) -> Unit {
  for k in batch.keys {
    match self.state.in_flight.get(k) {
      Some(entries) => {
        let kept = entries.filter(entry => entry.batch.id != batch.id)
        if kept.is_empty() {
          ignore(self.state.in_flight.remove(k))
        } else {
          self.state.in_flight[k] = kept
        }
      }
      None => ()
    }
  }
}

///|
fn[K : Eq + Hash, V, E] RequestResolver::track_in_flight(
  self : RequestResolver[K, V, E],
  key : K,
  batch : PendingBatch[K, V, E],
  waiter : PendingKeyWaiter[V, E],
) -> Unit {
  match self.state.in_flight.get(key) {
    Some(entries) => entries.push({ batch, waiter, })
    None => self.state.in_flight[key] = [{ batch, waiter, }]
  }
}

///|
fn[K : Eq + Hash, V, E] RequestResolver::untrack_in_flight(
  self : RequestResolver[K, V, E],
  key : K,
  waiter : PendingKeyWaiter[V, E],
) -> Unit {
  match self.state.in_flight.get(key) {
    Some(entries) => {
      let kept = entries.filter(entry => !physical_equal(entry.waiter, waiter))
      if kept.is_empty() {
        ignore(self.state.in_flight.remove(key))
      } else {
        self.state.in_flight[key] = kept
      }
    }
    None => ()
  }
}

///|

///|
fn[K : Eq + Hash, V, E] RequestResolver::release_caller(
  self : RequestResolver[K, V, E],
  batch : PendingBatch[K, V, E],
  key : K,
  waiter : PendingKeyWaiter[V, E],
) -> Unit {
  if waiter.waiter_count > 0 {
    waiter.waiter_count = waiter.waiter_count - 1
  }
  if batch.active_callers > 0 {
    batch.active_callers = batch.active_callers - 1
  }
  // If this was the last active waiter for `key` and the batch hasn't been dispatched yet,
  // prune `key` from the pending batch and in_flight table so it is never unnecessarily fetched!
  if waiter.waiter_count <= 0 && !batch.dispatched {
    for i in 0..<batch.waiters.length() {
      if physical_equal(batch.waiters[i].1, waiter) {
        ignore(batch.waiters.remove(i))
        break
      }
    }
    for i in 0..<batch.keys.length() {
      if batch.keys[i] == key {
        ignore(batch.keys.remove(i))
        break
      }
    }
    self.untrack_in_flight(key, waiter)
  }
  if batch.active_callers <= 0 {
    batch.all_cancelled = true
    if !batch.dispatched {
      batch.flushed = true
      match self.state.active_batch {
        Some(cur) => if cur.id == batch.id { self.state.active_batch = None }
        None => ()
      }
      self.clear_batch_in_flight(batch)
      batch.flush_cond.broadcast()
    }
    batch.cancel_cond.broadcast()
  }
}

///|
fn[K, V, E] settle_unsettled_waiters(
  batch : PendingBatch[K, V, E],
  fallback : @Concurrent.Exit[V, E],
) -> Unit {
  batch.waiters.each(pair => {
    let w = pair.1
    if !w.deferred.is_done() {
      ignore(w.deferred.complete(fallback))
    }
  })
}

///|
async fn[K, V, E] RequestResolver::wait_batch_window(
  self : RequestResolver[K, V, E],
  batch : PendingBatch[K, V, E],
) -> Bool noraise {
  if batch.flushed || batch.keys.length() >= self.max_batch_size {
    return true
  }
  if self.batch_window_ms <= 0 {
    let paused = @async.handle_cancellation(() => @async.pause()) catch {
      _ => None
    }
    return paused is Some(_)
  }
  let now = self.now_ms()
  let deadline = match batch.deadline_ms {
    Some(dl) => dl
    None => {
      let dl = now + self.batch_window_ms.to_int64()
      batch.deadline_ms = Some(dl)
      dl
    }
  }
  let remaining_ms = deadline - now
  if remaining_ms <= 0L {
    return true
  }
  let completed = match self.clock {
    Some(clk) =>
      @async.handle_cancellation(() => {
        @async.with_task_group(group => {
          group.spawn_bg(no_wait=true, () => {
            ignore(clk.sleep_ms(remaining_ms))
            // `sleep_ms` returns early when cancelled; a cancelled leader must
            // not flush the batch before its window has elapsed.
            if @async.is_being_cancelled() {
              return
            }
            batch.flushed = true
            batch.flush_cond.broadcast()
          })
          while !batch.flushed {
            batch.flush_cond.wait()
          }
        })
      }) catch {
        _ => None
      }
    None =>
      @async.handle_cancellation(() => {
        @async.with_task_group(group => {
          group.spawn_bg(no_wait=true, () => {
            let sleep_i32 = if remaining_ms > 2147483647L {
              2147483647
            } else {
              remaining_ms.to_int()
            }
            @async.sleep(sleep_i32)
            batch.flushed = true
            batch.flush_cond.broadcast()
          })
          while !batch.flushed {
            batch.flush_cond.wait()
          }
        })
      }) catch {
        _ => None
      }
  }
  completed is Some(_)
}

///|
/// Drive `batch` from the current caller's fiber while keeping execution decoupled
/// from that single caller's cancellation:
/// - If the driver cancels during `wait_batch_window`, leadership hands off immediately
///   to any surviving follower via `batch.handoff_cond` (and the cancelled caller's key
///   is pruned if it had no other waiters).
/// - Once dispatched, `run_entries` is shielded from single-caller cancellation so
///   unrelated followers still succeed, while an unprotected canary cancels `run_entries`
///   immediately as soon as ALL callers in the batch have been cancelled.
async fn[K : Eq + Hash, V, E] RequestResolver::drive_batch(
  self : RequestResolver[K, V, E],
  batch : PendingBatch[K, V, E],
  caller_key : K,
  caller_waiter : PendingKeyWaiter[V, E],
  caller_released : Ref[Bool],
) -> Unit noraise {
  batch.driver_active = true
  let window_ok = self.wait_batch_window(batch)
  if !window_ok || @async.is_being_cancelled() {
    // Current driver was cancelled during the batch window: release its key/count
    // and hand off batch leadership to any surviving follower!
    if !caller_released.val {
      caller_released.val = true
      self.release_caller(batch, caller_key, caller_waiter)
    }
    batch.driver_active = false
    batch.handoff_gen = batch.handoff_gen + 1UL
    batch.handoff_cond.broadcast()
    return
  }
  // Detach batch immediately so new callers form the next batch.
  batch.flushed = true
  batch.dispatched = true
  match self.state.active_batch {
    Some(cur) => if cur.id == batch.id { self.state.active_batch = None }
    None => ()
  }
  // If all callers already cancelled before dispatch, skip invoking `run_entries`!
  if batch.keys.is_empty() || batch.active_callers <= 0 {
    self.clear_batch_in_flight(batch)
    batch.driver_active = false
    batch.handoff_gen = batch.handoff_gen + 1UL
    batch.handoff_cond.broadcast()
    return
  }
  self.state.batch_count_val = self.state.batch_count_val + 1
  let entries : Array[RequestEntry[K, V, E]] = []
  let shared_batch_failure : Ref[@Concurrent.Cause[E]?] = Ref(None)
  for pair in batch.waiters {
    entries.push({
      key_val: pair.0,
      deferred: pair.1.deferred,
      batch_failure: shared_batch_failure,
    })
  }
  let mut handler_cancelled = false
  let mut raised_err : Error? = None
  let mut work_finished = false
  defer {
    batch.driver_active = false
    self.clear_batch_in_flight(batch)
    for entry in entries {
      if !entry.is_done() {
        if handler_cancelled {
          ignore(
            entry.complete(
              @Concurrent.Exit::ExitFailure(
                @Concurrent.Cause::interrupt(
                  UserRequested("request resolver batch cancelled"),
                ),
              ),
            ),
          )
        } else {
          match raised_err {
            Some(err) =>
              ignore(
                entry.fail_cause(
                  @Concurrent.Cause::die({
                    message: "request resolver handler raised unexpected error: \{@debug.to_string(err)}",
                    location: "RequestResolver::drive_batch",
                  }),
                ),
              )
            None =>
              match entry.batch_failure.val {
                Some(cause) => ignore(entry.fail_cause(cause))
                None =>
                  ignore(
                    entry.fail_cause(
                      @Concurrent.Cause::die({
                        message: "request resolver batch handler left entry unsettled",
                        location: "RequestResolver::drive_batch",
                      }),
                    ),
                  )
              }
          }
        }
      }
    }
    settle_unsettled_waiters(
      batch,
      @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("request resolver batch cancelled before settlement"),
        ),
      ),
    )
    batch.handoff_gen = batch.handoff_gen + 1UL
    batch.handoff_cond.broadcast()
  }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(outer => {
      // Unprotected canary detects driver fiber cancellation immediately.
      // Only cancels `run_entries` if EVERY caller in the batch is now cancelled!
      outer.spawn_bg(no_wait=true, () => {
        let c = @cond_var.Cond()
        let _ = @async.handle_cancellation(() => c.wait()) catch { _ => None }
        if !work_finished && !caller_released.val {
          caller_released.val = true
          self.release_caller(batch, caller_key, caller_waiter)
        }
      })
      // Protected batch execution shielded from single-caller cancellation.
      @async.protect_from_cancel(() => {
        @async.with_task_group(inner => {
          let work = inner.spawn(allow_failure=true, () => {
            let res = @async.handle_cancellation(() => {
              (self.run_entries)(entries[:])
            }) catch {
              err => {
                raised_err = Some(err)
                Some(())
              }
            }
            if res is None {
              handler_cancelled = true
            }
          })
          inner.spawn_bg(no_wait=true, () => {
            while !batch.all_cancelled {
              batch.cancel_cond.wait()
            }
            work.cancel()
          })
          ignore(work.wait() catch { _ => () })
          work_finished = true
        })
      }) catch {
        _ => ()
      }
    })
  }) catch {
    _ => None
  }
}

///|
/// Wait for `waiter.deferred` to settle, taking over batch leadership automatically
/// if the previous driver was cancelled during the batch coalescing window.
async fn[K : Eq + Hash, V, E] RequestResolver::await_or_takeover(
  self : RequestResolver[K, V, E],
  batch : PendingBatch[K, V, E],
  key : K,
  waiter : PendingKeyWaiter[V, E],
  caller_released : Ref[Bool],
) -> @Concurrent.Exit[V, E] noraise {
  for ;; {
    if waiter.deferred.poll() is Some(exit) {
      return exit
    }
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("request resolver waiter cancelled"),
        ),
      )
    }
    if !batch.driver_active && !batch.dispatched && batch.active_callers > 0 {
      self.drive_batch(batch, key, waiter, caller_released)
      continue
    }
    let seen_gen = batch.handoff_gen
    let mut settled_exit : @Concurrent.Exit[V, E]? = None
    let ok = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        let done_cond = @cond_var.Cond()
        let finished : Ref[Bool] = { val: false, }
        let t_wait = group.spawn(allow_failure=true, () => {
          let ex = waiter.deferred.wait()
          if !finished.val {
            finished.val = true
            settled_exit = Some(ex)
            done_cond.signal()
          }
        })
        let t_handoff = group.spawn(allow_failure=true, () => {
          while batch.handoff_gen == seen_gen &&
                batch.driver_active &&
                waiter.deferred.poll() is None {
            batch.handoff_cond.wait()
          }
          if !finished.val {
            finished.val = true
            done_cond.signal()
          }
        })
        if !finished.val {
          done_cond.wait()
        }
        t_wait.cancel()
        t_handoff.cancel()
        ignore(t_wait.wait() catch { _ => () })
        ignore(t_handoff.wait() catch { _ => () })
      })
    }) catch {
      _ => None
    }
    if ok is None {
      return @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("request resolver waiter cancelled"),
        ),
      )
    }
    if settled_exit is Some(exit) {
      return exit
    }
  }
}

///|
/// Request the value for `key`, coalescing concurrent callers into one batch.
/// Identical keys are not deduplicated, matching Effect.
pub async fn[K : Eq + Hash, V, E] RequestResolver::request(
  self : RequestResolver[K, V, E],
  key : K,
) -> @Concurrent.Exit[V, E] noraise {
  match self.custom_request {
    Some(req_fn) => return req_fn(key)
    None => ()
  }
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::ExitFailure(
      @Concurrent.Cause::interrupt(
        UserRequested("request resolver call cancelled before enqueue"),
      ),
    )
  }
  // Effect batches every request entry separately: identical keys are not
  // merged, neither within a pending batch nor against in-flight batches.
  // 2. Join the active unflushed batch if one exists.
  match self.state.active_batch {
    Some(batch) if !batch.flushed => {
      let waiter : PendingKeyWaiter[V, E] = {
        deferred: @Async.Deferred::new(),
        waiter_count: 1,
      }
      batch.waiters.push((key, waiter))
      batch.keys.push(key)
      batch.active_callers = batch.active_callers + 1
      self.track_in_flight(key, batch, waiter)
      if batch.keys.length() >= self.max_batch_size {
        batch.flushed = true
        self.state.active_batch = None
        batch.flush_cond.broadcast()
      }
      let caller_released : Ref[Bool] = { val: false, }
      defer (if !caller_released.val {
        caller_released.val = true
        self.release_caller(batch, key, waiter)
      })
      return self.await_or_takeover(batch, key, waiter, caller_released)
    }
    _ => ()
  }
  // 3. Become initial batch driver for a fresh micro-batch.
  let bid = next_resolver_batch_id.val
  next_resolver_batch_id.val = bid + 1UL
  let waiter : PendingKeyWaiter[V, E] = {
    deferred: @Async.Deferred::new(),
    waiter_count: 1,
  }
  let batch : PendingBatch[K, V, E] = {
    id: bid,
    keys: [key],
    waiters: [(key, waiter)],
    flush_cond: @cond_var.Cond(),
    handoff_cond: @cond_var.Cond(),
    cancel_cond: @cond_var.Cond(),
    active_callers: 1,
    driver_active: true,
    handoff_gen: 0UL,
    flushed: self.max_batch_size <= 1,
    dispatched: false,
    all_cancelled: false,
    deadline_ms: None,
  }
  self.track_in_flight(key, batch, waiter)
  if !batch.flushed {
    self.state.active_batch = Some(batch)
  }
  let caller_released : Ref[Bool] = { val: false, }
  defer (if !caller_released.val {
    caller_released.val = true
    self.release_caller(batch, key, waiter)
  })
  self.drive_batch(batch, key, waiter, caller_released)
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::ExitFailure(
      @Concurrent.Cause::interrupt(
        UserRequested("request resolver leader cancelled"),
      ),
    )
  }
  match waiter.deferred.poll() {
    Some(exit) => exit
    None =>
      @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("request resolver leader exited without settlement"),
        ),
      )
  }
}

///|
/// Request all `keys` concurrently through this resolver, preserving input order.
pub async fn[K : Eq + Hash, V, E] RequestResolver::request_all(
  self : RequestResolver[K, V, E],
  keys : ArrayView[K],
) -> Array[@Concurrent.Exit[V, E]] noraise {
  let n = keys.length()
  if n == 0 {
    return []
  }
  let results : Array[@Concurrent.Exit[V, E]?] = Array::make(n, None)
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<n {
        let idx = i
        let k = keys[idx]
        group.spawn_bg(() => results[idx] = Some(self.request(k)))
      }
    })
  }) catch {
    _ => None
  }
  let out : Array[@Concurrent.Exit[V, E]] = []
  for r in results {
    match r {
      Some(exit) => out.push(exit)
      None =>
        out.push(
          @Concurrent.Exit::ExitFailure(
            @Concurrent.Cause::interrupt(UserRequested("request_all cancelled")),
          ),
        )
    }
  }
  out
}

///|
/// Construct a batched `RequestResolver[K, V, E]` with Effect-v4-style ergonomic defaults
/// (`batch_window_ms = 0`, `max_batch_size = 1024`, optional deterministic `clock`).
#alias(make_with)
pub fn[K : Eq + Hash, V, E] RequestResolver::make_batched(
  handler : async (ArrayView[RequestEntry[K, V, E]]) -> Unit,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
  clock? : @Async.AsyncClock,
) -> RequestResolver[K, V, E] {
  let win = if batch_window_ms < 0 { 0 } else { batch_window_ms }
  let max_sz = if max_batch_size < 1 { 1 } else { max_batch_size }
  {
    batch_window_ms: win,
    max_batch_size: max_sz,
    run_entries: handler,
    custom_request: None,
    run_all_no_cache: handler,
    batch_count_fn: None,
    in_flight_count_fn: None,
    state: ResolverState::new(),
    clock,
  }
}

///|
/// Construct a `RequestResolver[K, V, E]` that partitions each flushed batch by group key `G`
/// (computed via `key`) and dispatches each sub-batch concurrently to `resolver(entries, group)`.
pub fn[K : Eq + Hash, G : Eq + Hash, V, E] RequestResolver::make_grouped(
  key~ : (K) -> G,
  resolver~ : async (ArrayView[RequestEntry[K, V, E]], G) -> Unit,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
  clock? : @Async.AsyncClock,
) -> RequestResolver[K, V, E] {
  let handler : async (ArrayView[RequestEntry[K, V, E]]) -> Unit = async fn(
    entries,
  ) {
    let group_order : Array[G] = []
    let buckets : Map[G, Array[RequestEntry[K, V, E]]] = Map([])
    for entry in entries {
      let g = key(entry.key())
      match buckets.get(g) {
        Some(arr) => arr.push(entry)
        None => {
          group_order.push(g)
          buckets[g] = [entry]
        }
      }
    }
    if group_order.length() == 1 {
      let g = group_order[0]
      match buckets.get(g) {
        Some(sub_entries) => resolver(sub_entries[:], g)
        None => ()
      }
      return
    }
    @async.with_task_group(tg => {
      for g in group_order {
        let group_key = g
        match buckets.get(group_key) {
          Some(sub_entries) => {
            let slice_entries = sub_entries
            tg.spawn_bg(() => {
              let mut sub_raised : Error? = None
              let mut sub_cancelled = false
              defer (for entry in slice_entries {
                if !entry.is_done() {
                  if sub_cancelled {
                    ignore(
                      entry.complete(
                        @Concurrent.Exit::ExitFailure(
                          @Concurrent.Cause::interrupt(
                            UserRequested(
                              "make_grouped request resolver batch cancelled",
                            ),
                          ),
                        ),
                      ),
                    )
                  } else {
                    match sub_raised {
                      Some(err) =>
                        ignore(
                          entry.fail_cause(
                            @Concurrent.Cause::die({
                              message: "make_grouped resolver raised: \{@debug.to_string(err)}",
                              location: "RequestResolver::make_grouped",
                            }),
                          ),
                        )
                      None =>
                        ignore(
                          entry.fail_cause(
                            @Concurrent.Cause::die({
                              message: "make_grouped resolver left entry unsettled",
                              location: "RequestResolver::make_grouped",
                            }),
                          ),
                        )
                    }
                  }
                }
              })
              let ok = @async.handle_cancellation(() => {
                resolver(slice_entries[:], group_key)
              }) catch {
                err => {
                  sub_raised = Some(err)
                  Some(())
                }
              }
              if ok is None {
                sub_cancelled = true
              }
            })
          }
          None => ()
        }
      }
    })
  }
  RequestResolver::make_batched(
    handler,
    batch_window_ms~,
    max_batch_size~,
    clock?,
  )
}

///|
/// Construct a `RequestResolver[K, V, E]` from a pure synchronous single-request function `f`.
pub fn[K : Eq + Hash, V, E] RequestResolver::from_function(
  f : (K) -> V,
) -> RequestResolver[K, V, E] {
  RequestResolver::from_entries(batch_window_ms=0, max_batch_size=1, entries => {
    for entry in entries {
      ignore(entry.succeed(f(entry.key())))
    }
  })
}

///|
/// Construct a `RequestResolver[K, V, E]` from a pure synchronous batched function `f`
/// mapping an ordered batch of keys to an equal-length array of results.
pub fn[K : Eq + Hash, V, E] RequestResolver::from_function_batched(
  f : (ArrayView[K]) -> Array[V],
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
) -> RequestResolver[K, V, E] {
  RequestResolver::make_batched(
    entries => {
      let keys : Array[K] = Array(capacity=entries.length())
      for entry in entries {
        keys.push(entry.key())
      }
      let values = f(keys[:])
      let n = entries.length()
      for i in 0..<n {
        if i < values.length() {
          ignore(entries[i].succeed(values[i]))
        } else {
          ignore(
            entries[i].fail_cause(
              @Concurrent.Cause::die({
                message: "from_function_batched returned fewer results than requested keys",
                location: "RequestResolver::from_function_batched",
              }),
            ),
          )
        }
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}

///|
/// Construct a `RequestResolver[K, V, E]` from a single-request async function returning
/// `@Concurrent.Outcome[V, E]`.
#alias(from_async)
pub fn[K : Eq + Hash, V, E] RequestResolver::from_effect(
  f : async (K) -> @Concurrent.Outcome[V, E],
) -> RequestResolver[K, V, E] {
  RequestResolver::from_entries(batch_window_ms=0, max_batch_size=1, async fn(
    entries,
  ) {
    for entry in entries {
      let out = match
        (@async.handle_cancellation(() => f(entry.key())) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "from_effect raised: \{@debug.to_string(err)}",
                location: "RequestResolver::from_effect",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("RequestResolver::from_effect cancelled"),
          )
      }
      ignore(entry.complete(@Concurrent.Exit::from_outcome(out)))
    }
  })
}

///|
/// Construct a `RequestResolver[K, V, E]` whose requests never complete unless cancelled.
pub fn[K : Eq + Hash, V, E] RequestResolver::never() -> RequestResolver[K, V, E] {
  let req : async (K) -> @Concurrent.Exit[V, E] noraise = async fn(
    _key,
  ) -> @Concurrent.Exit[V, E] noraise {
    let cond = @cond_var.Cond()
    let _ = @async.handle_cancellation(() => cond.wait()) catch { _ => None }
    @Concurrent.Exit::ExitFailure(
      @Concurrent.Cause::interrupt(
        UserRequested("RequestResolver::never cancelled"),
      ),
    )
  }
  {
    batch_window_ms: 0,
    max_batch_size: 1,
    run_entries: _ => (),
    custom_request: Some(req),
    run_all_no_cache: resolver_per_key_run(req),
    batch_count_fn: None,
    in_flight_count_fn: None,
    state: ResolverState::new(),
    clock: None,
  }
}

///|
/// Return a `RequestResolver[K, V, E]` that limits each batch dispatch to at most
/// `max_batch_size` entries (clamped `>= 1`), splitting larger batches into chunks.
pub fn[K : Eq + Hash, V, E] RequestResolver::batch_n(
  self : RequestResolver[K, V, E],
  max_batch_size : Int32,
) -> RequestResolver[K, V, E] {
  let cap = if max_batch_size < 1 { 1 } else { max_batch_size }
  let mk_chunked : (ResolverRunAll[K, V, E]) -> ResolverRunAll[K, V, E] = base_run => {
    async fn(entries) {
      let total = entries.length()
      if total <= cap {
        base_run(entries)
        return
      }
      let mut offset = 0
      while offset < total {
        let end = if offset + cap < total { offset + cap } else { total }
        base_run(entries[offset:end])
        offset = end
      }
    }
  }
  let chunked = mk_chunked(self.effective_run_entries())
  let chunked_no_cache = mk_chunked(self.run_all_no_cache)
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: cap,
    run_entries: chunked,
    custom_request: None,
    run_all_no_cache: chunked_no_cache,
    batch_count_fn: None,
    in_flight_count_fn: None,
    state: ResolverState::new(),
    clock: self.clock,
  }
}

///|
/// Effect persisted runAll: look up each entry in the store, complete hits
/// with the stored exit, run the misses through the inner resolver's runAll
/// (without any withCache pre-check), then write the misses' non-interrupted
/// exits back to the store.
fn[K, V, E] persisted_run_all_no_cache(
  inner : RequestResolver[K, V, E],
  store : @Persistence.ResultPersistenceStore[K, V, E],
  on_store_error : (@Persistence.StoreError) -> E,
) -> ResolverRunAll[K, V, E] {
  async fn(entries) {
    let misses : Array[RequestEntry[K, V, E]] = []
    let shadows : Array[RequestEntry[K, V, E]] = []
    let shadow_failure : Ref[@Concurrent.Cause[E]?] = Ref(None)
    for entry in entries {
      let got = store.get(entry.key())
      match got {
        Success(Some(hit)) => ignore(entry.complete(hit))
        Success(None) => {
          misses.push(entry)
          shadows.push({
            key_val: entry.key_val,
            deferred: @Async.Deferred::new(),
            batch_failure: shadow_failure,
          })
        }
        Failure(e) => ignore(entry.fail(on_store_error(e)))
        FailureWithCleanup(e, cfs) => {
          let mut cause = @Concurrent.Cause::fail(on_store_error(e))
          for cf in cfs {
            cause = cause.append_reason(Cleanup(cf))
          }
          ignore(entry.fail_cause(cause))
        }
        Interrupted(r) => ignore(entry.complete(@Concurrent.Exit::interrupt(r)))
        InterruptedWithCleanup(r, cfs) => {
          let mut cause = @Concurrent.Cause::interrupt(r)
          for cf in cfs {
            cause = cause.append_reason(Cleanup(cf))
          }
          ignore(entry.fail_cause(cause))
        }
        Defect(d) => ignore(entry.complete(@Concurrent.Exit::die(d)))
      }
    }
    if misses.is_empty() {
      return
    }
    let mut raised = false
    let run = inner.run_all_no_cache
    let res = @async.handle_cancellation(() => run(shadows[:])) catch {
      _ => {
        raised = true
        None
      }
    }
    ignore(res)
    for i, m in misses {
      let sh = shadows[i]
      let exit = match sh.deferred.poll() {
        Some(exit) => Some(exit)
        None =>
          if raised {
            Some(
              @Concurrent.Exit::ExitFailure(
                @Concurrent.Cause::interrupt(
                  UserRequested("persisted request resolver batch cancelled"),
                ),
              ),
            )
          } else {
            match shadow_failure.val {
              Some(cause) => Some(@Concurrent.Exit::ExitFailure(cause))
              None => None
            }
          }
      }
      match exit {
        Some(exit) => {
          ignore(m.complete(exit))
          if !(exit is ExitFailure(cause) && cause.has_interrupt()) {
            ignore(
              @async.protect_from_cancel(() => store.set(m.key(), exit)) catch {
                _ => @Concurrent.Outcome::Success(())
              },
            )
          }
        }
        None => ()
      }
    }
  }
}

///|
/// Wrap this `RequestResolver[K, V, E]` with durable result persistence backed by
/// `@Persistence.ResultPersistenceStore[K, V, E]`. Persisted exits are returned on hit;
/// misses execute through `self` and store their resulting exit according to `store`'s TTL policy.
pub fn[K : Eq + Hash, V, E] RequestResolver::persisted(
  self : RequestResolver[K, V, E],
  store : @Persistence.ResultPersistenceStore[K, V, E],
  on_store_error~ : (@Persistence.StoreError) -> E,
) -> RequestResolver[K, V, E] {
  let req : async (K) -> @Concurrent.Exit[V, E] noraise = async fn(
    key,
  ) -> @Concurrent.Exit[V, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("persisted request resolver call cancelled"),
        ),
      )
    }
    match store.get(key) {
      Success(Some(hit)) => return hit
      Success(None) => ()
      Failure(e) => return @Concurrent.Exit::fail(on_store_error(e))
      FailureWithCleanup(e, cfs) => {
        let mut cause = @Concurrent.Cause::fail(on_store_error(e))
        for cf in cfs {
          cause = cause.append_reason(Cleanup(cf))
        }
        return @Concurrent.Exit::ExitFailure(cause)
      }
      Interrupted(r) => return @Concurrent.Exit::interrupt(r)
      InterruptedWithCleanup(r, cfs) => {
        let mut cause = @Concurrent.Cause::interrupt(r)
        for cf in cfs {
          cause = cause.append_reason(Cleanup(cf))
        }
        return @Concurrent.Exit::ExitFailure(cause)
      }
      Defect(d) => return @Concurrent.Exit::die(d)
    }
    let exit = self.request(key)
    if !(exit is ExitFailure(cause) && cause.has_interrupt()) {
      ignore(
        @async.protect_from_cancel(() => store.set(key, exit)) catch {
          _ => @Concurrent.Outcome::Success(())
        },
      )
    }
    exit
  }
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: self.max_batch_size,
    run_entries: self.run_entries,
    custom_request: Some(req),
    run_all_no_cache: persisted_run_all_no_cache(self, store, on_store_error),
    batch_count_fn: Some(() => self.batch_count()),
    in_flight_count_fn: Some(() => self.in_flight_count()),
    state: ResolverState::new(),
    clock: self.clock,
  }
}

///|
/// Direct-style async entry point (MoonBit equivalent of `Effect.request(req, resolver)`):
/// submits a single request `req` into `resolver`'s batched window and awaits its
/// `@Concurrent.Outcome[V, E]`, cleanly handling waiter cancellation.
pub async fn[K : Eq + Hash, V, E] request(
  req : K,
  resolver : RequestResolver[K, V, E],
) -> @Concurrent.Outcome[V, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("request cancelled before submission"),
    )
  }
  resolver.request(req).to_outcome()
}

///|
/// Construct a batched `RequestResolver[TaggedRequest[K], V, E]` that groups
/// each flushed batch by `request.tag` and dispatches each tag group concurrently
/// to its registered handler in `handlers`, completing each entry with the
/// result at the corresponding index (Effect v4 `RequestResolver.fromEffectTagged` parity).
pub fn[K : Eq + Hash, V, E] RequestResolver::from_effect_tagged(
  handlers : Map[
    String,
    async (ArrayView[RequestEntry[TaggedRequest[K], V, E]]) -> @Concurrent.Outcome[
      Array[V],
      E,
    ],
  ],
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
  clock? : @Async.AsyncClock,
) -> RequestResolver[TaggedRequest[K], V, E] {
  let handler_map = handlers.copy()
  RequestResolver::make_grouped(
    key=req => req.tag,
    resolver=async fn(entries, tag) {
      match handler_map.get(tag) {
        None => {
          let cause : @Concurrent.Cause[E] = @Concurrent.Cause::die({
            message: "no handler registered for tagged request: " + tag,
            location: "RequestResolver::from_effect_tagged",
          })
          for entry in entries {
            ignore(entry.fail_cause(cause))
          }
        }
        Some(handler) => {
          let out : @Concurrent.Outcome[Array[V], E] = match
            (@async.handle_cancellation(() => handler(entries)) catch {
              err =>
                Some(
                  @Concurrent.Outcome::Defect({
                    message: "from_effect_tagged raised: \{@debug.to_string(err)}",
                    location: "RequestResolver::from_effect_tagged",
                  }),
                )
            }) {
            Some(o) => o
            None =>
              @Concurrent.Outcome::Interrupted(
                UserRequested("RequestResolver::from_effect_tagged cancelled"),
              )
          }
          match out {
            Success(values) => {
              let n = entries.length()
              for i in 0..<n {
                if i < values.length() {
                  ignore(entries[i].succeed(values[i]))
                } else {
                  ignore(
                    entries[i].fail_cause(
                      @Concurrent.Cause::die({
                        message: "from_effect_tagged handler returned fewer results than requested entries",
                        location: "RequestResolver::from_effect_tagged",
                      }),
                    ),
                  )
                }
              }
            }
            other => {
              let cause = other.to_cause()
              for entry in entries {
                if !entry.is_done() {
                  ignore(entry.fail_cause(cause))
                }
              }
            }
          }
        }
      }
    },
    batch_window_ms~,
    max_batch_size~,
    clock?,
  )
}
