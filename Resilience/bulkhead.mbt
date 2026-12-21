/// - **Overlay**: raii-async — Bounded concurrency & bounded wait-queue `Bulkhead` isolation primitive.

///|
/// Error domain returned by `Bulkhead::with_bulkhead`, distinguishing bulkhead
/// capacity rejections from inner domain failures.
#derive(Eq, @debug.Debug)
pub(all) enum BulkheadError[E] {
  BulkheadRejected(in_flight~ : Int32, queued~ : Int32)
  Inner(E)
}

///|
pub impl[E : @debug.Debug] Show for BulkheadError[E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BulkheadError with Show::{output}

///|
/// Point-in-time snapshot of a `Bulkhead`'s concurrency limits, occupancy, and counters.
#derive(Eq, @debug.Debug)
pub(all) struct BulkheadStats {
  max_concurrent : Int32
  max_queue : Int32
  in_flight : Int32
  queued : Int32
  accepted : Int64
  rejected : Int64
  completed : Int64
}

///|
pub impl Show for BulkheadStats with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend BulkheadStats with Show::{output}

///|
priv struct BulkheadWaiter {
  mut granted : Bool
  mut cancelled : Bool
  cond : @cond_var.Cond
}

///|
/// Concurrency bulkhead enforcing a strict cap on `in_flight` executions and
/// an optional bounded FIFO wait queue (`max_queue`), with cancellation-safe
/// slot handoff so aborted waiters or tasks never leak permits.
pub struct Bulkhead {
  priv max_concurrent : Int32
  priv max_queue : Int32
  priv mut in_flight_ : Int32
  priv mut queued_ : Int32
  priv mut accepted_ : Int64
  priv mut rejected_ : Int64
  priv mut completed_ : Int64
  priv waiters : @deque.Deque[BulkheadWaiter]
}

///|
/// Construct a `Bulkhead` permitting at most `max_concurrent` active calls
/// (clamped to >= 1) and at most `max_queue` queued waiters (clamped to >= 0).
#alias(new)
pub fn Bulkhead::make(
  max_concurrent~ : Int32,
  max_queue~ : Int32 = 0,
) -> Bulkhead {
  let max_c = if max_concurrent < 1 { 1 } else { max_concurrent }
  let max_q = if max_queue < 0 { 0 } else { max_queue }
  {
    max_concurrent: max_c,
    max_queue: max_q,
    in_flight_: 0,
    queued_: 0,
    accepted_: 0L,
    rejected_: 0L,
    completed_: 0L,
    waiters: @deque.Deque([]),
  }
}

///|
/// Return the number of currently executing calls inside this `Bulkhead`.
pub fn Bulkhead::in_flight(self : Bulkhead) -> Int32 {
  self.in_flight_
}

///|
/// Return the number of calls currently waiting in this `Bulkhead`'s queue.
pub fn Bulkhead::queued(self : Bulkhead) -> Int32 {
  self.queued_
}

///|
/// Return a point-in-time `BulkheadStats` snapshot.
pub fn Bulkhead::stats(self : Bulkhead) -> BulkheadStats {
  {
    max_concurrent: self.max_concurrent,
    max_queue: self.max_queue,
    in_flight: self.in_flight_,
    queued: self.queued_,
    accepted: self.accepted_,
    rejected: self.rejected_,
    completed: self.completed_,
  }
}

///|
fn remove_bulkhead_waiter(
  waiters : @deque.Deque[BulkheadWaiter],
  target : BulkheadWaiter,
) -> Unit {
  let len = waiters.length()
  if len == 0 {
    return
  }
  if physical_equal(waiters[0], target) {
    ignore(waiters.pop_front())
    return
  }
  if physical_equal(waiters[len - 1], target) {
    ignore(waiters.pop_back())
    return
  }
  for i in 1..<(len - 1) {
    if physical_equal(waiters[i], target) {
      ignore(waiters.remove(i))
      return
    }
  }
}

///|
fn Bulkhead::release_slot(self : Bulkhead) -> Unit {
  while !self.waiters.is_empty() {
    match self.waiters.pop_front() {
      Some(w) => {
        if w.cancelled {
          continue
        }
        w.granted = true
        self.queued_ = self.queued_ - 1
        self.accepted_ = self.accepted_ + 1L
        w.cond.signal()
        return
      }
      None => break
    }
  }
  self.in_flight_ = self.in_flight_ - 1
}

///|
/// Execute `action` inside this `Bulkhead`.
/// Rejects immediately with `BulkheadError::BulkheadRejected` when both the
/// active concurrency slots and bounded wait queue are saturated.
pub async fn[A, E] Bulkhead::with_bulkhead(
  self : Bulkhead,
  action : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, BulkheadError[E]] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("Bulkhead::with_bulkhead cancelled before acquire"),
    )
  }
  if self.in_flight_ < self.max_concurrent && self.waiters.is_empty() {
    self.in_flight_ = self.in_flight_ + 1
    self.accepted_ = self.accepted_ + 1L
  } else if self.queued_ >= self.max_queue {
    self.rejected_ = self.rejected_ + 1L
    return @Concurrent.Outcome::Failure(
      BulkheadRejected(in_flight=self.in_flight_, queued=self.queued_),
    )
  } else {
    let waiter : BulkheadWaiter = {
      granted: false,
      cancelled: false,
      cond: @cond_var.Cond(),
    }
    self.waiters.push_back(waiter)
    self.queued_ = self.queued_ + 1
    while !waiter.granted {
      let waited : Unit? = @async.handle_cancellation(() => waiter.cond.wait()) catch {
        _ => None
      }
      if waited is None {
        if waiter.granted {
          self.release_slot()
        } else {
          waiter.cancelled = true
          self.queued_ = self.queued_ - 1
          remove_bulkhead_waiter(self.waiters, waiter)
        }
        return @Concurrent.Outcome::Interrupted(
          UserRequested("Bulkhead::with_bulkhead cancelled while queued"),
        )
      }
    }
    // A cancel that raced with the slot grant can be swallowed by the
    // condition-variable wakeup; honour it before starting `action` and hand
    // the slot on instead of running work the caller already abandoned.
    if @async.is_being_cancelled() {
      self.release_slot()
      return @Concurrent.Outcome::Interrupted(
        UserRequested("Bulkhead::with_bulkhead cancelled while queued"),
      )
    }
  }
  let res : @Concurrent.Outcome[A, E]? = @async.handle_cancellation(() => {
    action()
  }) catch {
    err =>
      Some(
        @Concurrent.Outcome::Defect({
          message: "Bulkhead::with_bulkhead raised: \{@debug.to_string(err)}",
          location: "Bulkhead::with_bulkhead",
        }),
      )
  }
  self.completed_ = self.completed_ + 1L
  self.release_slot()
  match res {
    Some(out) => out.map_error(e => Inner(e))
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("Bulkhead::with_bulkhead cancelled during execution"),
      )
  }
}

///|
/// Wrap a lazy `@Async.Task[A, E]` with this `Bulkhead`.
pub fn[A, E] Bulkhead::protect_task(
  self : Bulkhead,
  task : @Async.Task[A, E],
) -> @Async.Task[A, BulkheadError[E]] {
  @Async.Task::make(() => {
    let out = self.with_bulkhead(() => task.run_outcome())
    @Concurrent.Exit::from_outcome(out)
  })
}
