/// - **Overlay**: raii-async — Async synchronization (`Deferred`, epoch `Latch`, queued `MultiSemaphore`, `SynchronizedRef`, `PubSub`, and suspending `atomically` STM).

///|
/// One-shot async promise settling to a lossless `@Concurrent.Exit[A, E]`.
pub struct Deferred[A, E] {
  priv mut state : @Concurrent.Exit[A, E]?
  priv cond : @cond_var.Cond
}

///|
/// Create a new unsettled `Deferred[A, E]`.
#alias(make)
pub fn[A, E] Deferred::new() -> Deferred[A, E] {
  { state: None, cond: @cond_var.Cond(), }
}

///|
/// Complete this `Deferred` with `exit`. Returns `true` if this call settled it,
/// or `false` if already completed (Effect `Deferred.done`).
#alias(done)
pub fn[A, E] Deferred::complete(
  self : Deferred[A, E],
  exit : @Concurrent.Exit[A, E],
) -> Bool {
  if self.state is Some(_) {
    return false
  }
  self.state = Some(exit)
  self.cond.broadcast()
  true
}

///|
/// Complete this `Deferred` with `ExitSuccess(value)`.
pub fn[A, E] Deferred::succeed(self : Deferred[A, E], value : A) -> Bool {
  self.complete(ExitSuccess(value))
}

///|
/// Lazily evaluate `f()` and complete this `Deferred` with `ExitSuccess(f())`.
/// Skips calling `f` and returns `false` if already completed (Effect `Deferred.sync`).
pub fn[A, E] Deferred::sync(self : Deferred[A, E], f : () -> A) -> Bool {
  if self.state is Some(_) {
    return false
  }
  self.complete(ExitSuccess(f()))
}

///|
/// Complete this `Deferred` with a typed domain failure `err`.
pub fn[A, E] Deferred::fail(self : Deferred[A, E], err : E) -> Bool {
  self.complete(ExitFailure(@Concurrent.Cause::fail(err)))
}

///|
/// Lazily evaluate `f()` and complete this `Deferred` with a typed domain failure.
/// Skips calling `f` and returns `false` if already completed (Effect `Deferred.failSync`).
pub fn[A, E] Deferred::fail_sync(self : Deferred[A, E], f : () -> E) -> Bool {
  if self.state is Some(_) {
    return false
  }
  self.complete(ExitFailure(@Concurrent.Cause::fail(f())))
}

///|
/// Complete this `Deferred` with a lossless `Cause[E]`.
pub fn[A, E] Deferred::fail_cause(
  self : Deferred[A, E],
  cause : @Concurrent.Cause[E],
) -> Bool {
  self.complete(ExitFailure(cause))
}

///|
/// Lazily evaluate `f()` and complete this `Deferred` with a lossless `Cause[E]`.
/// Skips calling `f` and returns `false` if already completed (Effect `Deferred.failCauseSync`).
pub fn[A, E] Deferred::fail_cause_sync(
  self : Deferred[A, E],
  f : () -> @Concurrent.Cause[E],
) -> Bool {
  if self.state is Some(_) {
    return false
  }
  self.complete(ExitFailure(f()))
}

///|
/// Complete this `Deferred` with an unexpected `Defect`.
pub fn[A, E] Deferred::die(
  self : Deferred[A, E],
  defect : @Concurrent.Defect,
) -> Bool {
  self.complete(ExitFailure(@Concurrent.Cause::die(defect)))
}

///|
/// Lazily evaluate `f()` and complete this `Deferred` with an unexpected `Defect`.
/// Skips calling `f` and returns `false` if already completed (Effect `Deferred.dieSync`).
pub fn[A, E] Deferred::die_sync(
  self : Deferred[A, E],
  f : () -> @Concurrent.Defect,
) -> Bool {
  if self.state is Some(_) {
    return false
  }
  self.complete(ExitFailure(@Concurrent.Cause::die(f())))
}

///|
/// Complete this `Deferred` with an interruption reason (Effect `interruptWith`, with a
/// `CancelReason` in place of a fiber id).
#alias(interrupt_with)
pub fn[A, E] Deferred::interrupt(
  self : Deferred[A, E],
  reason : @Concurrent.CancelReason,
) -> Bool {
  self.complete(ExitFailure(@Concurrent.Cause::interrupt(reason)))
}

///|
/// Non-blocking poll returning `Some(exit)` if settled, or `None` if pending.
pub fn[A, E] Deferred::poll(self : Deferred[A, E]) -> @Concurrent.Exit[A, E]? {
  self.state
}

///|
/// Return `true` when this `Deferred` has already settled.
pub fn[A, E] Deferred::is_done(self : Deferred[A, E]) -> Bool {
  self.state is Some(_)
}

///|
/// Suspend (cancellably) until this `Deferred` settles, returning its `Exit[A, E]`.
pub async fn[A, E] Deferred::wait(
  self : Deferred[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  for ;; {
    match self.state {
      Some(exit) => return exit
      None => {
        let w = suspend_preserving_fiber_noraise(() => {
          @async.handle_cancellation(() => self.cond.wait()) catch {
            _ => None
          }
        })
        if w is None {
          return ExitFailure(
            @Concurrent.Cause::interrupt(
              UserRequested("deferred wait cancelled"),
            ),
          )
        }
      }
    }
  }
}

///|
/// If this `Deferred` is not yet settled, run `f` once (handling cancellation and raises)
/// and complete the deferred with its resulting `@Concurrent.Exit[A, E]`.
/// Returns `true` if this call settled the deferred, or `false` if already settled
/// (Effect `Deferred.into`).
#alias(into)
pub async fn[A, E] Deferred::complete_with(
  self : Deferred[A, E],
  f : async () -> @Concurrent.Exit[A, E],
) -> Bool noraise {
  if self.is_done() {
    return false
  }
  let exit : @Concurrent.Exit[A, E] = match
    (@async.handle_cancellation(() => f()) catch {
      err =>
        Some(
          @Concurrent.Exit::die({
            message: "Deferred::complete_with raised: \{@debug.to_string(err)}",
            location: "Deferred::complete_with",
          }),
        )
    }) {
    Some(ex) => ex
    None =>
      @Concurrent.Exit::interrupt(
        UserRequested("Deferred::complete_with cancelled"),
      )
  }
  self.complete(exit)
}

///|
/// Reusable async gate supporting permanent `open`, `close`, and epoch-counted
/// one-shot `release` without spurious wakeup leaks.
pub struct Latch {
  priv mut opened : Bool
  priv mut release_epoch : UInt64
  priv cond : @cond_var.Cond
}

///|
/// Create a new `Latch` (closed by default).
#alias(make)
pub fn Latch::new(initial_open~ : Bool = false) -> Latch {
  { opened: initial_open, release_epoch: 0UL, cond: @cond_var.Cond(), }
}

///|
/// Return `true` if the latch is currently open.
pub fn Latch::is_open(self : Latch) -> Bool {
  self.opened
}

///|
/// Permanently open the latch and wake all parked tasks. Returns `true` if state changed.
pub fn Latch::open(self : Latch) -> Bool {
  let prev = self.opened
  self.opened = true
  self.cond.broadcast()
  !prev
}

///|
/// Close the latch so subsequent `when_open` calls park until opened or released.
pub fn Latch::close(self : Latch) -> Bool {
  let prev = self.opened
  self.opened = false
  prev
}

///|
/// One-shot release: advances the release epoch and wakes currently parked tasks
/// without leaving the latch permanently open.
pub fn Latch::release(self : Latch) -> Unit {
  self.release_epoch = self.release_epoch + 1UL
  self.cond.broadcast()
}

///|
/// Suspend (cancellably) until the latch is open or a `release()` occurs.
/// Returns `true` when unblocked, or `false` if cancelled while waiting.
pub async fn Latch::when_open(self : Latch) -> Bool noraise {
  if self.opened {
    return true
  }
  let start_epoch = self.release_epoch
  for ;; {
    if self.opened || self.release_epoch != start_epoch {
      return true
    }
    let w = suspend_preserving_fiber_noraise(() => {
      @async.handle_cancellation(() => self.cond.wait()) catch {
        _ => None
      }
    })
    if w is None {
      return false
    }
  }
}

///|
/// Suspend (cancellably) until this latch is opened or released
/// (Effect `Latch.await` parity; delegates to `Latch::when_open`).
pub async fn Latch::wait(self : Latch) -> Bool noraise {
  self.when_open()
}

///|
priv struct SemWaiter {
  id : UInt64
  permits : Int32
  cond : @cond_var.Cond
  mut cancelled : Bool
}

///|
let next_sem_waiter_id : Ref[UInt64] = { val: 1UL, }

///|
/// Multi-permit async semaphore with dynamic `resize`, per-waiter targeted wakeup
/// (avoiding full broadcast thundering herd), and non-reserving waiter cleanup so
/// cancelled waiters leak zero permits.
pub struct MultiSemaphore {
  priv mut max_permits : Int32
  priv mut available : Int32
  // FIFO waiter queue: the head (the common case) is removed in O(1).
  priv waiters : @deque.Deque[SemWaiter]
}

///|
/// Canonical Effect-v4 alias for `MultiSemaphore`.
pub type Semaphore = MultiSemaphore

///|
/// Create a new `MultiSemaphore` with `permits >= 0`.
#alias(make)
pub fn MultiSemaphore::new(permits : Int32) -> MultiSemaphore {
  let p = @ConcurrentKernel.sem_clamp_max(permits)
  { max_permits: p, available: p, waiters: @deque.Deque([]), }
}

///|
/// Return the number of currently available permits.
pub fn MultiSemaphore::available_permits(self : MultiSemaphore) -> Int32 {
  self.available
}

///|
fn MultiSemaphore::remove_waiter(self : MultiSemaphore, id : UInt64) -> Unit {
  match self.waiters.front() {
    Some(w) if w.id == id => {
      ignore(self.waiters.pop_front())
      return
    }
    _ => ()
  }
  for i in 1..<self.waiters.length() {
    if self.waiters[i].id == id {
      ignore(self.waiters.remove(i))
      return
    }
  }
}

///|
fn MultiSemaphore::has_active_waiters(self : MultiSemaphore) -> Bool {
  for i in 0..<self.waiters.length() {
    if self.is_blocking_waiter(self.waiters[i]) {
      return true
    }
  }
  false
}

///|
/// A parked waiter takes part in FIFO ordering only while it is live and its request can
/// ever be satisfied. A request larger than the current capacity (`acquire(3)` on a
/// 2-permit semaphore, or a waiter left over after `resize` shrank the capacity) stays
/// parked until `resize` makes it satisfiable, but it must not block smaller requests
/// queued behind it, or the semaphore would deadlock with free permits.
fn MultiSemaphore::is_blocking_waiter(
  self : MultiSemaphore,
  w : SemWaiter,
) -> Bool {
  !w.cancelled && w.permits <= self.max_permits
}

///|
fn MultiSemaphore::is_front_active_waiter(
  self : MultiSemaphore,
  id : UInt64,
) -> Bool {
  for i in 0..<self.waiters.length() {
    let w = self.waiters[i]
    if self.is_blocking_waiter(w) {
      return w.id == id
    }
  }
  false
}

///|
fn MultiSemaphore::wake_eligible_waiters(self : MultiSemaphore) -> Unit {
  let mut budget = self.available
  if budget <= 0 {
    return
  }
  // Strict FIFO fairness: stop at the first non-cancelled waiter whose permit
  // request exceeds the remaining budget so smaller later waiters cannot barge.
  for i in 0..<self.waiters.length() {
    let w = self.waiters[i]
    if !self.is_blocking_waiter(w) {
      continue
    }
    if w.permits <= budget {
      budget = budget - w.permits
      w.cond.signal()
      if budget <= 0 {
        break
      }
    } else {
      break
    }
  }
}

///|
/// Dynamically resize semaphore capacity, waking eligible waiters if capacity grows.
pub fn MultiSemaphore::resize(self : MultiSemaphore, new_max : Int32) -> Unit {
  // Verified resize: available shifts by the capacity delta clamped into
  // [0, new_max], so shrinking below the in-use count yields 0, never negative.
  let next = @ConcurrentKernel.sem_resize(
    self.available,
    self.max_permits,
    new_max,
  )
  self.max_permits = next.max_permits
  self.available = next.available
  if self.available > 0 {
    self.wake_eligible_waiters()
  }
}

///|
/// Release every permit currently taken, restoring `available_permits()` to the configured
/// maximum and waking eligible waiters. Returns the number of permits released.
/// Bodies still running under `with_permit(s)` release again when they finish; those
/// extra releases are clamped to the configured maximum.
pub fn MultiSemaphore::release_all(self : MultiSemaphore) -> Int32 {
  let taken = self.max_permits - self.available
  if taken <= 0 {
    return 0
  }
  self.available = self.max_permits
  self.wake_eligible_waiters()
  taken
}

///|
/// Try acquiring `n` permits immediately without suspending (Effect `takeIfAvailable`).
/// Respects strict FIFO fairness: refuses to barge ahead of parked waiters.
#alias(take_if_available)
pub fn MultiSemaphore::try_acquire(self : MultiSemaphore, n : Int32) -> Bool {
  if n <= 0 {
    return true
  }
  if !self.has_active_waiters() && self.available >= n {
    self.available = self.available - n
    true
  } else {
    false
  }
}

///|
/// Release `n` permits (clamped to `max_permits`) and wake eligible waiters.
pub fn MultiSemaphore::release(self : MultiSemaphore, n : Int32) -> Unit {
  if n <= 0 {
    return
  }
  // Saturating add via the verified kernel: must not wrap for huge `n`.
  self.available = @ConcurrentKernel.sem_release(
    self.available,
    self.max_permits,
    n,
  )
  self.wake_eligible_waiters()
}

///|
/// Acquire `n` permits in strict FIFO order (cancellably while waiting; non-reserving
/// so cancellation while parked leaks zero permits). Returns `false` if cancelled (Effect `take`).
#alias(take)
pub async fn MultiSemaphore::acquire(
  self : MultiSemaphore,
  n : Int32,
) -> Bool noraise {
  if n <= 0 {
    return true
  }
  if !self.has_active_waiters() && self.available >= n {
    self.available = self.available - n
    return true
  }
  let wid = next_sem_waiter_id.val
  next_sem_waiter_id.val = wid + 1UL
  let waiter : SemWaiter = {
    id: wid,
    permits: n,
    cond: @cond_var.Cond(),
    cancelled: false,
  }
  self.waiters.push_back(waiter)
  defer {
    waiter.cancelled = true
    self.remove_waiter(wid)
    self.wake_eligible_waiters()
  }
  for ;; {
    if self.is_front_active_waiter(wid) && self.available >= n {
      self.available = self.available - n
      return true
    }
    let w = suspend_preserving_fiber_noraise(() => {
      @async.handle_cancellation(() => waiter.cond.wait()) catch {
        _ => None
      }
    })
    if w is None {
      return false
    }
  }
}

///|
/// Execute `body` while holding `n` permits, guaranteeing permit release on success,
/// failure, defect, or cancellation.
///
/// When `wait_span` is `(env, name)`, the time spent *waiting* for the permits is traced
/// (Effect v4.2 `Semaphore.withPermitsTraced`): if the `n` permits are not immediately
/// available, a span `name` is started from `env` (a child of `env.current_span()`, via
/// `Env::make_span`, carrying `wait_span_attributes`) and ends as soon as the permits are
/// acquired (`Succeeded`) or the wait is cancelled (`Interrupted`). The span never wraps
/// `body`, and none is created when the permits are available right away.
pub async fn[A, E] MultiSemaphore::with_permits(
  self : MultiSemaphore,
  n : Int32,
  body : async () -> @Concurrent.Outcome[A, E],
  wait_span? : (Env, String),
  wait_span_attributes? : ArrayView[(String, String)],
) -> @Concurrent.Outcome[A, E] noraise {
  let acquired = match wait_span {
    None => self.acquire(n)
    Some(_) if self.try_acquire(n) => true
    Some((env, span_name)) => {
      let span = match wait_span_attributes {
        Some(attrs) => env.make_span(span_name, attributes=attrs)
        None => env.make_span(span_name)
      }
      let got = self.acquire(n)
      span.end(
        status=if got {
          Succeeded
        } else {
          Interrupted(UserRequested("semaphore acquire cancelled"))
        },
      )
      got
    }
  }
  if !acquired {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("semaphore acquire cancelled"),
    )
  }
  defer self.release(n)
  match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "semaphore body raised: \{@debug.to_string(err)}",
            location: "MultiSemaphore::with_permits",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("semaphore body cancelled"),
      )
  }
}

///|
/// Execute `body` if `n` permits are immediately available; returns `Success(None)`
/// without waiting when permits are unavailable.
pub async fn[A, E] MultiSemaphore::with_permits_if_available(
  self : MultiSemaphore,
  n : Int32,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A?, E] noraise {
  if !self.try_acquire(n) {
    return @Concurrent.Outcome::Success(None)
  }
  defer self.release(n)
  let out : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => body()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "semaphore body raised: \{@debug.to_string(err)}",
            location: "MultiSemaphore::with_permits_if_available",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("semaphore body cancelled"),
      )
  }
  out.map(v => Some(v))
}

///|
/// Execute `body` while holding a single permit, guaranteeing release on exit or cancellation.
pub async fn[A, E] MultiSemaphore::with_permit(
  self : MultiSemaphore,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.with_permits(1, body)
}

///|
/// Acquire `n` permits and bind their release to `scope`.
/// If `scope` is already closed, closes during acquire, or acquisition is cancelled,
/// releases any acquired permits immediately so zero permits leak.
pub async fn MultiSemaphore::take_scoped(
  self : MultiSemaphore,
  scope : AsyncScope,
  n : Int32,
) -> Result[Unit, String] noraise {
  if scope.is_closed() {
    return Err("cannot take semaphore permits: async scope already closed")
  }
  if @async.is_being_cancelled() {
    return Err("semaphore take_scoped cancelled before start")
  }
  if n <= 0 {
    return Ok(())
  }
  let got = self.acquire(n)
  if !got {
    return Err("semaphore take_scoped acquire cancelled")
  }
  if @async.is_being_cancelled() {
    self.release(n)
    return Err("semaphore take_scoped cancelled after acquire")
  }
  if scope.is_closed() {
    self.release(n)
    return Err(
      "cannot register semaphore release: async scope closed during acquire",
    )
  }
  match
    scope.add_finalizer("MultiSemaphore::take_scoped", _exit => {
      self.release(n)
      Ok(())
    }) {
    Ok(_) => Ok(())
    Err(msg) => {
      self.release(n)
      Err(msg)
    }
  }
}

///|
/// Serialized effectful mutable state container (Effect v4 `SynchronizedRef`).
/// Guarantees that concurrent `modify_async` / `update_async` calls execute one at a time
/// in strict mutual exclusion without lost updates.
pub struct SynchronizedRef[A] {
  priv mut value : A
  priv mutex : @async.Mutex
}

///|
/// Create a new `SynchronizedRef[A]` initialized with `initial`.
#alias(make)
pub fn[A] SynchronizedRef::new(initial : A) -> SynchronizedRef[A] {
  { value: initial, mutex: @async.Mutex(), }
}

///|
/// Read the current value immediately.
pub fn[A] SynchronizedRef::get(self : SynchronizedRef[A]) -> A {
  self.value
}

///|
/// Atomically read, run async `f`, and write the next state while holding the internal mutex.
/// Releases the mutex via `defer` on success, error, or cancellation without corrupting state.
pub async fn[A, B, E] SynchronizedRef::modify_async(
  self : SynchronizedRef[A],
  f : async (A) -> @Concurrent.Outcome[(B, A), E],
) -> @Concurrent.Outcome[B, E] noraise {
  let acquired = @async.handle_cancellation(() => self.mutex.acquire()) catch {
    _ => None
  }
  if acquired is None {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("SynchronizedRef lock cancelled"),
    )
  }
  defer self.mutex.release()
  match
    (@async.handle_cancellation(() => f(self.value)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "SynchronizedRef::modify_async raised: \{@debug.to_string(err)}",
            location: "SynchronizedRef::modify_async",
          }),
        )
    }) {
    Some(Success((ret, next_val))) => {
      self.value = next_val
      @Concurrent.Outcome::Success(ret)
    }
    Some(Failure(e)) => @Concurrent.Outcome::Failure(e)
    Some(FailureWithCleanup(e, fs)) =>
      @Concurrent.Outcome::FailureWithCleanup(e, fs)
    Some(Interrupted(r)) => @Concurrent.Outcome::Interrupted(r)
    Some(InterruptedWithCleanup(r, fs)) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    Some(Defect(d)) => @Concurrent.Outcome::Defect(d)
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("SynchronizedRef::modify_async cancelled"),
      )
  }
}

///|
/// Atomically update the state via an async transformation returning the new state.
pub async fn[A, E] SynchronizedRef::update_async(
  self : SynchronizedRef[A],
  f : async (A) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => f(cur).map(next => (next, next)))
}

///|
/// Atomically update the state via `f`, returning the previous state value on success.
pub async fn[A, E] SynchronizedRef::get_and_update_async(
  self : SynchronizedRef[A],
  f : async (A) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => f(cur).map(next => (cur, next)))
}

///|
/// Atomically update the state via `f`, returning the newly installed state value on success.
pub async fn[A, E] SynchronizedRef::update_and_get_async(
  self : SynchronizedRef[A],
  f : async (A) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => f(cur).map(next => (next, next)))
}

///|
/// Atomically inspect and conditionally modify the state via `f` (Effect
/// `SynchronizedRef.modifySomeEffect`): `f(cur)` yields `Success((ret, next))`;
/// `Some(v)` installs `v`, `None` leaves the state unchanged, and `ret` is
/// returned either way.
pub async fn[A, B, E] SynchronizedRef::modify_some_async(
  self : SynchronizedRef[A],
  f : async (A) -> @Concurrent.Outcome[(B, A?), E],
) -> @Concurrent.Outcome[B, E] noraise {
  self.modify_async(cur => {
    match f(cur) {
      Success((ret, next)) =>
        @Concurrent.Outcome::Success((ret, next.unwrap_or(cur)))
      other => recast_non_success(other, "SynchronizedRef::modify_some_async")
    }
  })
}

///|
/// Serialize `f` against every other operation on this ref: waits for in-flight
/// `*_async` updates, then applies the pure transition `f(current) -> (result, next)`.
/// Cancellation while waiting for the lock unwinds without touching the state.
pub async fn[A, B] SynchronizedRef::modify(
  self : SynchronizedRef[A],
  f : (A) -> (B, A),
) -> B noraise {
  self.mutex.acquire()
  defer self.mutex.release()
  let (ret, next) = f(self.value)
  self.value = next
  ret
}

///|
/// Like `SynchronizedRef::modify`, but the new state is optional (Effect
/// `SynchronizedRef.modifySome`): `f(cur)` returns `(ret, Some(next))` to install
/// `next` or `(ret, None)` to leave the state unchanged; `ret` is returned.
pub async fn[A, B] SynchronizedRef::modify_some(
  self : SynchronizedRef[A],
  f : (A) -> (B, A?),
) -> B noraise {
  self.modify(cur => {
    let (ret, next) = f(cur)
    (ret, next.unwrap_or(cur))
  })
}

///|
/// Replace the state with `value` (after in-flight updates finish).
pub async fn[A] SynchronizedRef::set(
  self : SynchronizedRef[A],
  value : A,
) -> Unit noraise {
  self.modify(_ => ((), value))
}

///|
/// Replace the state with `value` and return the new state.
pub async fn[A] SynchronizedRef::set_and_get(
  self : SynchronizedRef[A],
  value : A,
) -> A noraise {
  self.modify(_ => (value, value))
}

///|
/// Replace the state with `value` and return the previous state.
pub async fn[A] SynchronizedRef::get_and_set(
  self : SynchronizedRef[A],
  value : A,
) -> A noraise {
  self.modify(cur => (cur, value))
}

///|
/// Apply `f` to the state.
pub async fn[A] SynchronizedRef::update(
  self : SynchronizedRef[A],
  f : (A) -> A,
) -> Unit noraise {
  self.modify(cur => ((), f(cur)))
}

///|
/// Apply `f` to the state and return the new state.
pub async fn[A] SynchronizedRef::update_and_get(
  self : SynchronizedRef[A],
  f : (A) -> A,
) -> A noraise {
  self.modify(cur => {
    let next = f(cur)
    (next, next)
  })
}

///|
/// Apply `f` to the state and return the previous state.
pub async fn[A] SynchronizedRef::get_and_update(
  self : SynchronizedRef[A],
  f : (A) -> A,
) -> A noraise {
  self.modify(cur => (cur, f(cur)))
}

///|
/// Apply `f` to the state when it returns `Some(next)`; `None` leaves it unchanged.
pub async fn[A] SynchronizedRef::update_some(
  self : SynchronizedRef[A],
  f : (A) -> A?,
) -> Unit noraise {
  self.modify(cur => {
    match f(cur) {
      Some(next) => ((), next)
      None => ((), cur)
    }
  })
}

///|
/// Apply `f` to the state when it returns `Some(next)` and return the resulting state.
pub async fn[A] SynchronizedRef::update_some_and_get(
  self : SynchronizedRef[A],
  f : (A) -> A?,
) -> A noraise {
  self.modify(cur => {
    match f(cur) {
      Some(next) => (next, next)
      None => (cur, cur)
    }
  })
}

///|
/// Apply `f` to the state when it returns `Some(next)` and return the previous state.
pub async fn[A] SynchronizedRef::get_and_update_some(
  self : SynchronizedRef[A],
  f : (A) -> A?,
) -> A noraise {
  self.modify(cur => {
    match f(cur) {
      Some(next) => (cur, next)
      None => (cur, cur)
    }
  })
}

///|
/// Atomically update the state when async `f(current)` yields `Success(Some(next))`,
/// returning the resulting state (unchanged on `Success(None)`).
#alias(update_some_and_get_async)
pub async fn[A, E] SynchronizedRef::update_some_async(
  self : SynchronizedRef[A],
  f : async (A) -> @Concurrent.Outcome[A?, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => {
    f(cur).map(next => {
      match next {
        Some(v) => (v, v)
        None => (cur, cur)
      }
    })
  })
}

///|
/// Atomically update the state when async `f(current)` yields `Success(Some(next))`,
/// returning the previous state.
pub async fn[A, E] SynchronizedRef::get_and_update_some_async(
  self : SynchronizedRef[A],
  f : async (A) -> @Concurrent.Outcome[A?, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.modify_async(cur => {
    f(cur).map(next => {
      match next {
        Some(v) => (cur, v)
        None => (cur, cur)
      }
    })
  })
}

///|
let next_sub_id : Ref[UInt64] = { val: 1UL, }

///|
/// Fan-out broadcast hub (Effect v4 `PubSub`) delivering published messages to all
/// active subscriptions backed by `moonbitlang/core/async/aqueue`.
pub struct PubSub[A] {
  priv buffer_capacity : Int32
  priv subscribers : Map[UInt64, @aqueue.Queue[A]]
  priv mut closed : Bool
}

///|
/// Active subscription handle returned by `PubSub::subscribe`.
pub struct Subscription[A] {
  priv id : UInt64
  priv queue : @aqueue.Queue[A]
  priv on_unsubscribe : (UInt64) -> Unit
  priv mut unsubscribed : Bool
}

///|
/// Create a new `PubSub[A]`. When `buffer_capacity <= 0`, subscriber queues are
/// unbounded; when `buffer_capacity > 0`, subscriber queues use `DiscardOldest(capacity)`.
#alias(make)
pub fn[A] PubSub::new(buffer_capacity~ : Int32 = 0) -> PubSub[A] {
  { buffer_capacity, subscribers: Map([]), closed: false, }
}

///|
/// Subscribe to this `PubSub[A]`, returning a `Subscription[A]` receiving all future messages.
pub fn[A] PubSub::subscribe(self : PubSub[A]) -> Subscription[A] {
  let kind : @aqueue.Kind = if self.buffer_capacity <= 0 {
    Unbounded
  } else {
    DiscardOldest(self.buffer_capacity)
  }
  let q : @aqueue.Queue[A] = @aqueue.Queue(kind~)
  let id = next_sub_id.val
  next_sub_id.val = id + 1UL
  if self.closed {
    q.close()
    return { id, queue: q, on_unsubscribe: _ => (), unsubscribed: true, }
  }
  self.subscribers[id] = q
  {
    id,
    queue: q,
    on_unsubscribe: sid => ignore(self.subscribers.remove(sid)),
    unsubscribed: false,
  }
}

///|
/// Publish a single item to all active subscribers. Returns the number of deliveries.
pub fn[A] PubSub::publish(self : PubSub[A], item : A) -> Int32 {
  if self.closed {
    return 0
  }
  let mut delivered = 0
  self.subscribers.each((_id, q) => {
    let ok = q.try_put(item) catch { _ => false }
    if ok {
      delivered = delivered + 1
    }
  })
  delivered
}

///|
/// Publish every item in `items` to all active subscribers. Returns total deliveries.
pub fn[A] PubSub::publish_all(self : PubSub[A], items : ArrayView[A]) -> Int32 {
  let mut total = 0
  for item in items {
    total = total + self.publish(item)
  }
  total
}

///|
/// Return the number of currently active subscriptions.
pub fn[A] PubSub::subscriber_count(self : PubSub[A]) -> Int32 {
  self.subscribers.length()
}

///|
/// Close the `PubSub[A]` and close all active subscriber queues so parked receivers exit.
pub fn[A] PubSub::close(self : PubSub[A]) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  self.subscribers.each((_id, q) => q.close())
  self.subscribers.clear()
}

///|
/// Receive the next published item (cancellably), returning `None` if unsubscribed,
/// closed, or cancelled.
pub async fn[A] Subscription::recv(self : Subscription[A]) -> A? noraise {
  let res = @async.handle_cancellation(() => {
    Some(self.queue.get()) catch {
      _ => None
    }
  }) catch {
    _ => None
  }
  match res {
    Some(opt) => opt
    None => None
  }
}

///|
/// Non-blocking receive returning `Some(item)` if buffered, or `None` otherwise.
pub fn[A] Subscription::try_recv(self : Subscription[A]) -> A? {
  self.queue.try_get() catch {
    _ => None
  }
}

///|
/// Detach this subscription from its `PubSub[A]` and close its queue.
pub fn[A] Subscription::unsubscribe(self : Subscription[A]) -> Unit {
  if self.unsubscribed {
    return
  }
  self.unsubscribed = true
  (self.on_unsubscribe)(self.id)
  self.queue.close()
}

///|
/// Execute an optimistic STM transaction inside `moonbitlang/core/async` with genuine
/// suspending `tx_retry`: when `body` calls `tx.retry_tx()`, the fiber registers
/// one-shot wakeups on every read `TxRef` and suspends cleanly on `@cond_var.Cond`
/// (zero busy-polling!) until any read `TxRef` commits a new version or the fiber
/// is cancelled.
pub async fn[A] atomically(
  body : (@Stm.TxJournal) -> A,
  max_conflicts~ : Int32 = 1024,
) -> @Concurrent.Outcome[A, String] noraise {
  let mut conflicts = 0
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("stm atomically cancelled"),
      )
    }
    let (status, watch) = @Stm.run_tx_watch(body)
    match status {
      Committed(v) => return @Concurrent.Outcome::Success(v)
      Aborted => return @Concurrent.Outcome::Failure("stm transaction aborted")
      Conflict => {
        conflicts = conflicts + 1
        if conflicts > max_conflicts {
          return @Concurrent.Outcome::Failure(
            "stm exceeded max_conflicts (\{max_conflicts})",
          )
        }
        let paused = suspend_preserving_fiber_noraise(() => {
          @async.handle_cancellation(() => @async.pause()) catch {
            _ => None
          }
        })
        if paused is None {
          return @Concurrent.Outcome::Interrupted(
            UserRequested("stm conflict retry cancelled"),
          )
        }
      }
      Retry => {
        if watch.is_empty() {
          return @Concurrent.Outcome::Failure(
            "stm retry with empty read set would deadlock",
          )
        }
        let woken : Ref[Bool] = { val: false, }
        let cond = @cond_var.Cond()
        let unsub = watch.subscribe(() => {
          woken.val = true
          cond.broadcast()
        })
        let wait_ok = {
          defer unsub()
          if woken.val {
            true
          } else {
            let w = suspend_preserving_fiber_noraise(() => {
              @async.handle_cancellation(() => cond.wait()) catch {
                _ => None
              }
            })
            w is Some(_)
          }
        }
        if !wait_ok {
          return @Concurrent.Outcome::Interrupted(
            UserRequested("stm retry wait cancelled"),
          )
        }
      }
    }
  }
}

///|
/// Execute a typed optimistic STM transaction with genuine suspending `tx_retry`.
/// Typed domain failures (`Err(e)`) settle immediately with `Exit::fail(e)` without
/// retrying, while `tx.retry_tx()` suspends on `@cond_var.Cond` until a read `TxRef`
/// commits a new version or the fiber is cancelled.
pub async fn[A, E] atomically_typed(
  body : (@Stm.TxJournal) -> Result[A, E],
  max_conflicts~ : Int32 = 1024,
) -> @Concurrent.Exit[A, E] noraise {
  let mut conflicts = 0
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("stm atomically_typed cancelled"),
      )
    }
    let (outcome, watch) = @Stm.run_tx_typed_watch(body)
    match outcome {
      Committed(v) => return @Concurrent.Exit::succeed(v)
      Failed(e) => return @Concurrent.Exit::fail(e)
      Aborted =>
        return @Concurrent.Exit::die({
          message: "stm transaction aborted",
          location: "Async::atomically_typed",
        })
      Conflict => {
        conflicts = conflicts + 1
        if conflicts > max_conflicts {
          return @Concurrent.Exit::die({
            message: "stm exceeded max_conflicts (\{max_conflicts})",
            location: "Async::atomically_typed",
          })
        }
        let paused = suspend_preserving_fiber_noraise(() => {
          @async.handle_cancellation(() => @async.pause()) catch {
            _ => None
          }
        })
        if paused is None {
          return @Concurrent.Exit::interrupt(
            UserRequested("stm conflict retry cancelled"),
          )
        }
      }
      Retry => {
        if watch.is_empty() {
          return @Concurrent.Exit::die({
            message: "stm retry with empty read set would deadlock",
            location: "Async::atomically_typed",
          })
        }
        let woken : Ref[Bool] = { val: false, }
        let cond = @cond_var.Cond()
        let unsub = watch.subscribe(() => {
          woken.val = true
          cond.broadcast()
        })
        let wait_ok = {
          defer unsub()
          if woken.val {
            true
          } else {
            let w = suspend_preserving_fiber_noraise(() => {
              @async.handle_cancellation(() => cond.wait()) catch {
                _ => None
              }
            })
            w is Some(_)
          }
        }
        if !wait_ok {
          return @Concurrent.Exit::interrupt(
            UserRequested("stm retry wait cancelled"),
          )
        }
      }
    }
  }
}

///|
/// Execute a suspending STM transaction bounded by `duration` on `clock`
/// (default `AsyncClock::live()`), cancelling any parked retry waiter cleanly on timeout.
pub async fn[A, D : @Concurrent.ToDuration] atomically_timeout(
  duration : D,
  body : (@Stm.TxJournal) -> A,
  max_conflicts~ : Int32 = 1024,
  clock~ : AsyncClock = AsyncClock::live(),
) -> @Concurrent.Outcome[A, String] noraise {
  clock.timeout_outcome(duration.to_duration(), () => {
    atomically(body, max_conflicts~)
  })
}

///|
/// Atomically acquire 1 permit from STM `sem` (suspending via `tx_retry` if none are
/// currently available), run `f`, and atomically release the permit inside an
/// uninterruptible cleanup block on success, failure, defect, or cancellation
/// (Effect `TxSemaphore.withPermitScoped` parity).
pub async fn[A, E] with_permit_scoped(
  sem : @Stm.TxSemaphore,
  f : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  match atomically(tx => sem.acquire(tx, 1)) {
    Success(true) => ()
    Success(false) =>
      return @Concurrent.Outcome::Defect({
        message: "TxSemaphore::acquire returned false unexpectedly",
        location: "Async::with_permit_scoped",
      })
    Failure(msg) | FailureWithCleanup(msg, _) =>
      return @Concurrent.Outcome::Defect({
        message: "TxSemaphore::acquire failed: \{msg}",
        location: "Async::with_permit_scoped",
      })
    Defect(d) => return @Concurrent.Outcome::Defect(d)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cfs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
  }
  let res : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => f()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "with_permit_scoped body raised: \{@debug.to_string(err)}",
            location: "Async::with_permit_scoped",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("with_permit_scoped body cancelled"),
      )
  }
  let release_out : @Concurrent.Outcome[Unit, String] = @async.protect_from_cancel(() => {
      atomically(tx => sem.release(tx, 1))
    },
  ) catch {
    _ =>
      match @Stm.run_tx(tx => sem.release(tx, 1), max_attempts=1024) {
        Committed(_) => @Concurrent.Outcome::Success(())
        Conflict =>
          @Concurrent.Outcome::Failure(
            "TxSemaphore::release conflicted after 1024 STM retries",
          )
        Aborted => @Concurrent.Outcome::Failure("TxSemaphore::release aborted")
        Retry =>
          @Concurrent.Outcome::Failure("TxSemaphore::release requested retry")
      }
  }
  let release_err : String? = match release_out {
    Success(_) => None
    Failure(msg) | FailureWithCleanup(msg, _) => Some(msg)
    Defect(d) => Some(d.message)
    Interrupted(r) | InterruptedWithCleanup(r, _) =>
      Some("TxSemaphore::release interrupted: \{@debug.to_string(r)}")
  }
  match release_err {
    None => res
    Some(msg) => {
      let cfs : Array[@Concurrent.CleanupFailure] = [
        { resource: "TxSemaphore::release", message: msg, timed_out: false, },
      ]
      res.attach_cleanup_failures(cfs[:], location="Async::with_permit_scoped")
    }
  }
}
