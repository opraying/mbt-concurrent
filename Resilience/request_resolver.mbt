/// - **Overlay**: raii-async — Effect-style DataLoader micro-batching & in-flight deduplication `RequestResolver[K, V, E]`.

///|
let next_resolver_batch_id : Ref[UInt64] = { val: 1UL, }

///|
priv struct PendingBatch[K, V, E] {
  id : UInt64
  keys : Array[K]
  waiters : Map[K, @Async.Deferred[V, E]]
  flush_cond : @cond_var.Cond
  mut flushed : Bool
}

///|
priv struct InFlightEntry[V, E] {
  batch_id : UInt64
  deferred : @Async.Deferred[V, E]
}

///|
/// Per-request settlement handle passed to heterogeneous `RequestResolver::from_entries`
/// batch handlers, enabling independent success, typed failure, or cause settlement per key.
pub struct RequestEntry[K, V, E] {
  priv key_val : K
  priv deferred : @Async.Deferred[V, E]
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
/// Effect-style DataLoader micro-batching and in-flight deduplication resolver.
///
/// Concurrent `request(key)` calls within `batch_window_ms` are coalesced into a single
/// batch invocation (flushing early when `max_batch_size` distinct keys arrive).
/// Identical keys — both within the pending batch and currently in-flight — share one
/// `@Async.Deferred[V, E]`. Every pending `Deferred` is guaranteed to settle via `defer`
/// even if the batch handler fails, omits keys, raises a defect, or is cancelled.
pub struct RequestResolver[K, V, E] {
  priv batch_window_ms : Int32
  priv max_batch_size : Int32
  priv run_entries : async (ArrayView[RequestEntry[K, V, E]]) -> Unit
  priv custom_request : (async (K) -> @Concurrent.Exit[V, E] noraise)?
  priv batch_count_fn : (() -> Int32)?
  priv in_flight_count_fn : (() -> Int32)?
  priv mut active_batch : PendingBatch[K, V, E]?
  priv in_flight : Map[K, InFlightEntry[V, E]]
  priv mut batch_count_val : Int32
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
    batch_count_fn: None,
    in_flight_count_fn: None,
    active_batch: None,
    in_flight: Map([]),
    batch_count_val: 0,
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
fn[K, V, E] RequestResolver::effective_run_entries(
  self : RequestResolver[K, V, E],
) -> async (ArrayView[RequestEntry[K, V, E]]) -> Unit {
  match self.custom_request {
    None => self.run_entries
    Some(req_fn) =>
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
}

///|
/// Return a configured `RequestResolver[K, V, E]` with its batch coalescing window
/// updated to `delay`.
pub fn[K : Eq + Hash, V, E, D : @Concurrent.ToDuration] RequestResolver::set_delay(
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
    batch_count_fn: self.batch_count_fn,
    in_flight_count_fn: self.in_flight_count_fn,
    active_batch: None,
    in_flight: Map([]),
    batch_count_val: 0,
  }
}

///|
/// Partition every flushed batch by group key `G` (computed via `group_by`) and dispatch
/// each sub-batch independently while maintaining unified in-flight deduplication.
pub fn[K : Eq + Hash, G : Eq + Hash, V, E] RequestResolver::grouped(
  self : RequestResolver[K, V, E],
  group_by : (K) -> G,
) -> RequestResolver[K, V, E] {
  let base_run = self.effective_run_entries()
  let grouped_handler : async (ArrayView[RequestEntry[K, V, E]]) -> Unit = async fn(
    entries,
  ) {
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
  RequestResolver::from_entries(
    batch_window_ms=self.batch_window_ms,
    max_batch_size=self.max_batch_size,
    grouped_handler,
  )
}

///|
/// Wrap every flushed batch dispatch with `before` / `after` middleware hooks.
/// `after` is always executed inside a cancellation-protected `defer` block once `before` succeeds.
pub fn[K : Eq + Hash, V, E, S] RequestResolver::around(
  self : RequestResolver[K, V, E],
  before : async (ArrayView[K]) -> S,
  after : async (ArrayView[K], S) -> Unit,
) -> RequestResolver[K, V, E] {
  let base_run = self.effective_run_entries()
  let wrapped : async (ArrayView[RequestEntry[K, V, E]]) -> Unit = async fn(
    entries,
  ) {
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
  RequestResolver::from_entries(
    batch_window_ms=self.batch_window_ms,
    max_batch_size=self.max_batch_size,
    wrapped,
  )
}

///|
/// Return a `RequestResolver[K, V, E]` that checks `cache` before dispatching to this
/// resolver and populates `cache` on successful resolution.
pub fn[K : Eq + Hash, V, E] RequestResolver::with_cache(
  self : RequestResolver[K, V, E],
  cache : @State.Cache[K, V, E],
) -> RequestResolver[K, V, E] {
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
    match cache.get_option(key) {
      Some(v) => @Concurrent.Exit::ExitSuccess(v)
      None => {
        let ex = self.request(key)
        match ex {
          ExitSuccess(v) => cache.set(key, v)
          ExitFailure(_) => ()
        }
        ex
      }
    }
  }
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: self.max_batch_size,
    run_entries: self.run_entries,
    custom_request: Some(req),
    batch_count_fn: Some(() => self.batch_count()),
    in_flight_count_fn: Some(() => self.in_flight_count()),
    active_batch: None,
    in_flight: Map([]),
    batch_count_val: 0,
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
        ttl_ms=0L,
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
/// Race this `RequestResolver[K, V, E]` against `other` per request, returning the first
/// `ExitSuccess` and cancelling the losing request. If both fail, returns their combined
/// lossless `@Concurrent.Cause[E]`.
pub fn[K : Eq + Hash, V, E] RequestResolver::race(
  self : RequestResolver[K, V, E],
  other : RequestResolver[K, V, E],
) -> RequestResolver[K, V, E] {
  let req : async (K) -> @Concurrent.Exit[V, E] noraise = async fn(
    key,
  ) -> @Concurrent.Exit[V, E] noraise {
    let left = @Async.Task::make(() => self.request(key))
    let right = @Async.Task::make(() => other.request(key))
    left.race(right).run()
  }
  {
    batch_window_ms: self.batch_window_ms,
    max_batch_size: self.max_batch_size,
    run_entries: _ => (),
    custom_request: Some(req),
    batch_count_fn: Some(() => self.batch_count() + other.batch_count()),
    in_flight_count_fn: Some(() => {
      self.in_flight_count() + other.in_flight_count()
    }),
    active_batch: None,
    in_flight: Map([]),
    batch_count_val: 0,
  }
}

///|
/// Return the number of keys currently pending or executing in-flight.
pub fn[K, V, E] RequestResolver::in_flight_count(
  self : RequestResolver[K, V, E],
) -> Int32 {
  match self.in_flight_count_fn {
    Some(f) => f()
    None => self.in_flight.length()
  }
}

///|
/// Return the total number of batch dispatches executed so far.
pub fn[K, V, E] RequestResolver::batch_count(
  self : RequestResolver[K, V, E],
) -> Int32 {
  match self.batch_count_fn {
    Some(f) => f()
    None => self.batch_count_val
  }
}

///|
fn[K : Eq + Hash, V, E] RequestResolver::clear_batch_in_flight(
  self : RequestResolver[K, V, E],
  batch : PendingBatch[K, V, E],
) -> Unit {
  for k in batch.keys {
    match self.in_flight.get(k) {
      Some(entry) => if entry.batch_id == batch.id { self.in_flight.remove(k) }
      None => ()
    }
  }
}

///|
fn[K, V, E] settle_unsettled_waiters(
  batch : PendingBatch[K, V, E],
  fallback : @Concurrent.Exit[V, E],
) -> Unit {
  batch.waiters.each((_k, d) => if !d.is_done() { ignore(d.complete(fallback)) })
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
  let completed = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, () => {
        @async.sleep(self.batch_window_ms)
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
  completed is Some(_)
}

///|
async fn[K : Eq + Hash, V, E] RequestResolver::drive_batch(
  self : RequestResolver[K, V, E],
  batch : PendingBatch[K, V, E],
) -> Unit noraise {
  defer {
    if !batch.flushed {
      batch.flushed = true
    }
    match self.active_batch {
      Some(cur) => if cur.id == batch.id { self.active_batch = None }
      None => ()
    }
    self.clear_batch_in_flight(batch)
    settle_unsettled_waiters(
      batch,
      @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("request resolver batch cancelled before settlement"),
        ),
      ),
    )
  }
  let window_ok = self.wait_batch_window(batch)
  // Detach batch immediately so new callers form the next batch.
  batch.flushed = true
  match self.active_batch {
    Some(cur) => if cur.id == batch.id { self.active_batch = None }
    None => ()
  }
  if !window_ok || @async.is_being_cancelled() {
    settle_unsettled_waiters(
      batch,
      @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::interrupt(
          UserRequested("request resolver batch cancelled"),
        ),
      ),
    )
    return
  }
  self.batch_count_val = self.batch_count_val + 1
  let keys_snapshot = batch.keys.copy()
  let entries : Array[RequestEntry[K, V, E]] = []
  for k in keys_snapshot {
    match batch.waiters.get(k) {
      Some(d) => entries.push({ key_val: k, deferred: d, })
      None => ()
    }
  }
  let mut handler_cancelled = false
  let mut raised_err : Error? = None
  defer {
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
  let completed = @async.handle_cancellation(() => {
    (self.run_entries)(entries[:])
  }) catch {
    err => {
      raised_err = Some(err)
      Some(())
    }
  }
  if completed is None {
    handler_cancelled = true
  }
}

///|
/// Request the value for `key`, coalescing with concurrent callers and deduplicating
/// against identical pending or in-flight keys.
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
  // 1. Deduplicate against any identical key already pending or in-flight.
  match self.in_flight.get(key) {
    Some(entry) => return entry.deferred.wait()
    None => ()
  }
  // 2. Join the active unflushed batch if one exists.
  match self.active_batch {
    Some(batch) if !batch.flushed => {
      let d : @Async.Deferred[V, E] = @Async.Deferred::new()
      batch.waiters[key] = d
      batch.keys.push(key)
      self.in_flight[key] = { batch_id: batch.id, deferred: d, }
      if batch.keys.length() >= self.max_batch_size {
        batch.flushed = true
        self.active_batch = None
        batch.flush_cond.broadcast()
      }
      return d.wait()
    }
    _ => ()
  }
  // 3. Become batch leader for a fresh micro-batch.
  let bid = next_resolver_batch_id.val
  next_resolver_batch_id.val = bid + 1UL
  let d : @Async.Deferred[V, E] = @Async.Deferred::new()
  let batch : PendingBatch[K, V, E] = {
    id: bid,
    keys: [key],
    waiters: Map([(key, d)]),
    flush_cond: @cond_var.Cond(),
    flushed: self.max_batch_size <= 1,
  }
  self.in_flight[key] = { batch_id: bid, deferred: d, }
  if !batch.flushed {
    self.active_batch = Some(batch)
  }
  self.drive_batch(batch)
  match d.poll() {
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
