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
/// Effect-style DataLoader micro-batching and in-flight deduplication resolver.
///
/// Concurrent `request(key)` calls within `batch_window_ms` are coalesced into a single
/// `run_batch` invocation (flushing early when `max_batch_size` distinct keys arrive).
/// Identical keys — both within the pending batch and currently in-flight — share one
/// `@Async.Deferred[V, E]`. Every pending `Deferred` is guaranteed to settle via `defer`
/// even if `run_batch` fails, omits keys, raises a defect, or is cancelled.
pub struct RequestResolver[K, V, E] {
  priv batch_window_ms : Int32
  priv max_batch_size : Int32
  priv run_batch : async (ArrayView[K]) -> @Concurrent.Outcome[Map[K, V], E]
  priv mut active_batch : PendingBatch[K, V, E]?
  priv in_flight : Map[K, InFlightEntry[V, E]]
  priv mut batch_count_val : Int32
}

///|
/// Create a new `RequestResolver[K, V, E]` with micro-batching window `batch_window_ms`
/// and batch flush threshold `max_batch_size`.
pub fn[K : Eq + Hash, V, E] RequestResolver::new(
  batch_window_ms~ : Int32,
  max_batch_size~ : Int32,
  run_batch : async (ArrayView[K]) -> @Concurrent.Outcome[Map[K, V], E],
) -> RequestResolver[K, V, E] {
  let win = if batch_window_ms < 0 { 0 } else { batch_window_ms }
  let max_sz = if max_batch_size < 1 { 1 } else { max_batch_size }
  {
    batch_window_ms: win,
    max_batch_size: max_sz,
    run_batch,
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
  self.in_flight.length()
}

///|
/// Return the total number of `run_batch` dispatches executed so far.
pub fn[K, V, E] RequestResolver::batch_count(
  self : RequestResolver[K, V, E],
) -> Int32 {
  self.batch_count_val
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
  let batch_out : @Concurrent.Outcome[Map[K, V], E] = match
    (@async.handle_cancellation(() => (self.run_batch)(keys_snapshot[:])) catch {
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
  self.clear_batch_in_flight(batch)
  match batch_out {
    Success(result_map) =>
      for k in keys_snapshot {
        match batch.waiters.get(k) {
          Some(d) =>
            match result_map.get(k) {
              Some(v) => ignore(d.succeed(v))
              None =>
                ignore(
                  d.fail_cause(
                    @Concurrent.Cause::die({
                      message: "request resolver batch response omitted requested key",
                      location: "RequestResolver::drive_batch",
                    }),
                  ),
                )
            }
          None => ()
        }
      }
    other => {
      let cause = other.to_cause()
      settle_unsettled_waiters(batch, @Concurrent.Exit::ExitFailure(cause))
    }
  }
}

///|
/// Request the value for `key`, coalescing with concurrent callers and deduplicating
/// against identical pending or in-flight keys.
pub async fn[K : Eq + Hash, V, E] RequestResolver::request(
  self : RequestResolver[K, V, E],
  key : K,
) -> @Concurrent.Exit[V, E] noraise {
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
