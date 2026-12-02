/// - **Overlay**: raii-async — Cancellation-gap-free `bracket_protected`, exit-aware `AsyncScope` (LIFO/Parallel + `fork`), and structured runners.

///|
priv suberror SiblingAbort {
  SiblingAbort(String)
}

///|
priv suberror RaceSettled

///|
let next_async_scope_id : Ref[UInt64] = { val: 1UL, }

///|
/// Registered exit-aware async finalizer entry inside an `AsyncScope`.
pub struct AsyncFinalizer {
  resource : String
  release : async (@Concurrent.ExitStatus) -> Result[Unit, String]
}

///|
priv enum AsyncScopeEntry {
  Finalizer(AsyncFinalizer)
  Child(AsyncScope)
}

///|
/// Async exit-aware resource scope supporting unified registration-order LIFO sequential
/// teardown, parallel bounded teardown, `AsyncClock`/`TestClock`-aware finalizer timeouts,
/// closed-scope late finalizer protection, and child `AsyncScope::fork`.
pub struct AsyncScope {
  priv id : UInt64
  priv entries : Array[AsyncScopeEntry]
  priv clock : AsyncClock
  priv mut parent : AsyncScope?
  priv mut closed : Bool
  priv mut close_exit : @Concurrent.ExitStatus?
  priv late_failures : Array[@Concurrent.CleanupFailure]
}

///|
/// Create a new open `AsyncScope` with optional `clock` (default `AsyncClock::live()`).
#alias(make)
pub fn AsyncScope::new(clock~ : AsyncClock = AsyncClock::live()) -> AsyncScope {
  let id = next_async_scope_id.val
  next_async_scope_id.val = id + 1UL
  {
    id,
    entries: [],
    clock,
    parent: None,
    closed: false,
    close_exit: None,
    late_failures: [],
  }
}

///|
/// Return `true` when this `AsyncScope` has already been closed.
pub fn AsyncScope::is_closed(self : AsyncScope) -> Bool {
  self.closed
}

///|
/// Return a copy of any cleanup failures recorded by late finalizer registrations.
pub fn AsyncScope::late_cleanup_failures(
  self : AsyncScope,
) -> Array[@Concurrent.CleanupFailure] {
  self.late_failures.copy()
}

///|
/// Fork a child `AsyncScope` whose lifetime is bounded by this parent scope.
/// Closing the child early detaches it from the parent cleanly; closing the parent
/// automatically closes remaining open children in unified registration-order LIFO
/// interleaved with parent finalizers.
pub fn AsyncScope::fork(self : AsyncScope) -> Result[AsyncScope, String] {
  if self.closed {
    return Err("cannot fork child async scope: parent scope already closed")
  }
  let child = AsyncScope::new(clock=self.clock)
  child.parent = Some(self)
  self.entries.push(Child(child))
  Ok(child)
}

///|
fn AsyncScope::detach_child(self : AsyncScope, child_id : UInt64) -> Unit {
  let mut idx = -1
  for i in 0..<self.entries.length() {
    if self.entries[i] is Child(c) && c.id == child_id {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.entries.remove(idx))
  }
}

///|
/// Register an async finalizer on an open `AsyncScope`.
/// Rejects deterministically (`Err`) if already closed; use `add_finalizer_or_run`
/// when late registration should execute immediately under cancellation protection.
/// The finalizer receives the scope's `ExitStatus` (Effect `addFinalizerExit`).
#alias(add_finalizer_exit)
pub fn AsyncScope::add_finalizer(
  self : AsyncScope,
  resource : String,
  release : async (@Concurrent.ExitStatus) -> Result[Unit, String],
) -> Result[Unit, String] {
  if self.closed {
    return Err(
      "cannot register finalizer '\{resource}': async scope already closed",
    )
  }
  self.entries.push(Finalizer({ resource, release, }))
  Ok(())
}

///|
/// Drop a still-registered finalizer whose `release` closure is physically `release`
/// (used to unregister per-fiber finalizers once their fiber settled on its own, so a
/// long-lived scope does not accumulate one dead finalizer per forked fiber).
fn AsyncScope::remove_finalizer_identity(
  self : AsyncScope,
  release : async (@Concurrent.ExitStatus) -> Result[Unit, String],
) -> Unit {
  for i in 0..<self.entries.length() {
    if self.entries[i] is Finalizer(fin) && physical_equal(fin.release, release) {
      ignore(self.entries.remove(i))
      return
    }
  }
}

///|
/// Register an async finalizer, OR if the scope is already closed, execute it
/// immediately under cancellation protection with enforced `cleanup_timeout_ms`.
pub async fn AsyncScope::add_finalizer_or_run(
  self : AsyncScope,
  resource : String,
  release : async (@Concurrent.ExitStatus) -> Result[Unit, String],
  cleanup_timeout_ms~ : Int32 = 5000,
) -> Result[Unit, @Concurrent.CleanupFailure] noraise {
  if self.closed {
    let exit = match self.close_exit {
      Some(e) => e
      None => @Concurrent.ExitStatus::Failed("async scope already closed")
    }
    match
      run_one_bounded_finalizer(
        { resource, release, },
        exit,
        cleanup_timeout_ms,
        self.clock,
      ) {
      Some(cf) => {
        self.late_failures.push(cf)
        return Err(cf)
      }
      None => return Ok(())
    }
  }
  self.entries.push(Finalizer({ resource, release, }))
  Ok(())
}

///|
/// Atomically acquire a resource inside `@async.protect_from_cancel` and register its
/// exit-aware finalizer before returning, closing the cleanup-registration interruption gap.
/// If the scope closes while `acquire` runs, the acquired resource is released immediately.
pub async fn[R, E] AsyncScope::acquire_release(
  self : AsyncScope,
  resource : String,
  acquire : async () -> @Concurrent.Outcome[R, E],
  release : async (R, @Concurrent.ExitStatus) -> Result[Unit, String],
  cleanup_timeout_ms~ : Int32 = 5000,
) -> @Concurrent.Outcome[R, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("cancelled before async scope acquire"),
    )
  }
  if self.closed {
    return @Concurrent.Outcome::Defect({
      message: "cannot acquire '\{resource}': async scope already closed",
      location: "AsyncScope::acquire_release",
    })
  }
  let acquired : @Concurrent.Outcome[R, E] = @async.protect_from_cancel(() => {
    acquire()
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "acquire raised unexpected error: \{@debug.to_string(err)}",
        location: "AsyncScope::acquire_release",
      })
  }
  match acquired {
    Success(r) =>
      if self.closed {
        let exit = match self.close_exit {
          Some(e) => e
          None =>
            @Concurrent.ExitStatus::Failed("async scope closed during acquire")
        }
        let maybe_cf = run_one_bounded_finalizer(
          { resource, release: e => release(r, e), },
          exit,
          cleanup_timeout_ms,
          self.clock,
        )
        match maybe_cf {
          Some(cf) => {
            self.late_failures.push(cf)
            @Concurrent.Outcome::Defect({
              message: "scope closed during acquire and release failed: \{cf.message}",
              location: "AsyncScope::acquire_release",
            })
          }
          None =>
            @Concurrent.Outcome::Defect({
              message: "cannot register '\{resource}': async scope closed during acquire",
              location: "AsyncScope::acquire_release",
            })
        }
      } else {
        self.entries.push(Finalizer({ resource, release: e => release(r, e), }))
        @Concurrent.Outcome::Success(r)
      }
    other => other
  }
}

///|
/// Acquire a disposable resource `R` inside this `AsyncScope` and register `dispose`
/// to run when the scope closes (Effect `Effect.acquireDisposable` parity).
pub async fn[R, E] AsyncScope::acquire_disposable(
  self : AsyncScope,
  name : String,
  acquire : async () -> @Concurrent.Outcome[R, E],
  dispose : async (R) -> Unit,
) -> @Concurrent.Outcome[R, E] noraise {
  self.acquire_release(name, acquire, (r, _exit) => {
    dispose(r)
    Ok(())
  })
}

///|
async fn run_one_bounded_finalizer(
  fin : AsyncFinalizer,
  exit : @Concurrent.ExitStatus,
  cleanup_timeout_ms : Int32,
  clock : AsyncClock,
) -> @Concurrent.CleanupFailure? noraise {
  let release_res : Ref[Result[Unit, String]?] = { val: None, }
  let timed_out : Ref[Bool] = { val: false, }
  @async.protect_from_cancel(() => {
    @async.with_task_group(group => {
      let task = group.spawn(() => {
        let r = (fin.release)(exit)
        release_res.val = Some(r)
      })
      if cleanup_timeout_ms > 0 {
        group.spawn_bg(no_wait=true, () => {
          if clock.sleep_ms(cleanup_timeout_ms.to_int64()) &&
            release_res.val is None {
            timed_out.val = true
            task.cancel()
          }
        })
      }
      task.wait() catch {
        err =>
          if !timed_out.val {
            release_res.val = Some(Err(@debug.to_string(err)))
          }
      }
    }) catch {
      err =>
        if !timed_out.val && release_res.val is None {
          release_res.val = Some(Err(@debug.to_string(err)))
        }
    }
  }) catch {
    err =>
      if !timed_out.val && release_res.val is None {
        release_res.val = Some(Err(@debug.to_string(err)))
      }
  }
  if timed_out.val {
    Some({
      resource: fin.resource,
      message: "async finalizer timed out after \{cleanup_timeout_ms}ms",
      timed_out: true,
    })
  } else {
    match release_res.val {
      Some(Ok(_)) => None
      Some(Err(msg)) =>
        Some({ resource: fin.resource, message: msg, timed_out: false, })
      None =>
        Some({
          resource: fin.resource,
          message: "async finalizer terminated without result",
          timed_out: false,
        })
    }
  }
}

///|
/// Close `AsyncScope` and any open child scopes sequentially in unified registration-order
/// LIFO, shielded from outer cancellation and collecting all cleanup failures without loss
/// (Effect `Scope.close`).
#alias(close)
pub async fn AsyncScope::close_sequential(
  self : AsyncScope,
  exit : @Concurrent.ExitStatus,
  cleanup_timeout_ms : Int32,
  clock? : AsyncClock,
) -> Array[@Concurrent.CleanupFailure] noraise {
  if self.closed {
    return self.late_failures.copy()
  }
  self.closed = true
  self.close_exit = Some(exit)
  match self.parent {
    Some(p) => {
      p.detach_child(self.id)
      self.parent = None
    }
    None => ()
  }
  let eff_clock = clock.unwrap_or(self.clock)
  let failures : Array[@Concurrent.CleanupFailure] = []
  let entries_snapshot = self.entries.copy()
  self.entries.clear()
  let mut i = entries_snapshot.length()
  while i > 0 {
    i = i - 1
    match entries_snapshot[i] {
      Child(child) => {
        let child_fs = child.close_sequential(
          exit,
          cleanup_timeout_ms,
          clock=eff_clock,
        )
        for cf in child_fs {
          failures.push(cf)
        }
      }
      Finalizer(fin) =>
        match
          run_one_bounded_finalizer(fin, exit, cleanup_timeout_ms, eff_clock) {
          Some(cf) => failures.push(cf)
          None => ()
        }
    }
  }
  for lf in self.late_failures {
    failures.push(lf)
  }
  failures
}

///|
/// Close `AsyncScope` with all entries (children and finalizers) running in parallel,
/// shielded from outer cancellation, with each finalizer bounded by `cleanup_timeout_ms`
/// measured on `clock` (or the scope's configured clock).
/// A failing finalizer never cancels sibling finalizers; all failures are collected.
pub async fn AsyncScope::close_parallel(
  self : AsyncScope,
  exit : @Concurrent.ExitStatus,
  cleanup_timeout_ms : Int32,
  clock? : AsyncClock,
) -> Array[@Concurrent.CleanupFailure] noraise {
  if self.closed {
    return self.late_failures.copy()
  }
  self.closed = true
  self.close_exit = Some(exit)
  match self.parent {
    Some(p) => {
      p.detach_child(self.id)
      self.parent = None
    }
    None => ()
  }
  let eff_clock = clock.unwrap_or(self.clock)
  let failures : Array[@Concurrent.CleanupFailure] = []
  let entries_snapshot = self.entries.copy()
  self.entries.clear()
  let n = entries_snapshot.length()
  if n > 0 {
    let slots : Array[Array[@Concurrent.CleanupFailure]] = Array::make(n, [])
    @async.protect_from_cancel(() => {
      @async.with_task_group(group => {
        for i in 0..<n {
          let idx = i
          let entry = entries_snapshot[idx]
          group.spawn_bg(() => {
            match entry {
              Child(ch) =>
                slots[idx] = ch.close_parallel(
                  exit,
                  cleanup_timeout_ms,
                  clock=eff_clock,
                )
              Finalizer(fin) =>
                match
                  run_one_bounded_finalizer(
                    fin, exit, cleanup_timeout_ms, eff_clock,
                  ) {
                  Some(cf) => slots[idx] = [cf]
                  None => ()
                }
            }
          })
        }
      })
    }) catch {
      _ => ()
    }
    for list in slots {
      for cf in list {
        failures.push(cf)
      }
    }
  }
  for lf in self.late_failures {
    failures.push(lf)
  }
  failures
}

///|
/// Run `body` with this existing scope and then close the scope with the body's exit
/// status, whatever the outcome (Effect `Scope.use`). Cleanup failures are attached to
/// the returned `Outcome`.
pub async fn[A, E] AsyncScope::use_(
  self : AsyncScope,
  body : async (AsyncScope) -> @Concurrent.Outcome[A, E],
  strategy~ : @Concurrent.FinalizerStrategy = Sequential,
  cleanup_timeout_ms~ : Int32 = 5000,
) -> @Concurrent.Outcome[A, E] noraise {
  let primary : @Concurrent.Outcome[A, E] = if @async.is_being_cancelled() {
    @Concurrent.Outcome::Interrupted(
      UserRequested("AsyncScope::use_ cancelled before start"),
    )
  } else {
    match
      (@async.handle_cancellation(() => body(self)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "AsyncScope::use_ body raised: \{@debug.to_string(err)}",
              location: "AsyncScope::use_",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("AsyncScope::use_ body cancelled"),
        )
    }
  }
  let exit_status = primary.exit_status()
  let cleanup_failures = match strategy {
    Parallel => self.close_parallel(exit_status, cleanup_timeout_ms)
    Sequential => self.close_sequential(exit_status, cleanup_timeout_ms)
  }
  primary.attach_cleanup_failures(
    cleanup_failures[:],
    location="AsyncScope::use_",
  )
}

///|
/// Execute `body` with a fresh `AsyncScope`, closing it with `strategy` (`Sequential` or
/// `Parallel`) on exit and returning both the lossless `Outcome[A, E]` and flat `Cause[E]`.
pub async fn[A, E] with_async_scope(
  strategy : @Concurrent.FinalizerStrategy,
  cleanup_timeout_ms : Int32,
  body : async (AsyncScope) -> @Concurrent.Outcome[A, E],
  clock~ : AsyncClock = AsyncClock::live(),
) -> (@Concurrent.Outcome[A, E], @Concurrent.Cause[E]) noraise {
  let scope = AsyncScope::new(clock~)
  let primary : @Concurrent.Outcome[A, E] = match
    (@async.handle_cancellation(() => body(scope)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "with_async_scope body raised: \{@debug.to_string(err)}",
            location: "Async::with_async_scope",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("with_async_scope body cancelled"),
      )
  }
  let exit_status = primary.exit_status()
  let cleanup_failures = match strategy {
    Parallel => scope.close_parallel(exit_status, cleanup_timeout_ms)
    Sequential => scope.close_sequential(exit_status, cleanup_timeout_ms)
  }
  let mut cause = primary.to_cause()
  for cf in cleanup_failures {
    cause = cause.append_reason(Cleanup(cf))
  }
  let final_out = primary.attach_cleanup_failures(
    cleanup_failures[:],
    location="Async::with_async_scope",
  )
  (final_out, cause)
}

///|
/// Cancellation-gap-free, duration-bounded async resource bracket returning BOTH
/// the lossless `Outcome[A, E]` and flat chronological `Cause[E]`.
///
/// Guarantees (Effect v4 `uninterruptibleMask` semantics):
/// - If already cancelled before entry, returns `Interrupted` without calling `acquire`.
/// - Once `acquire` begins, it runs inside `@async.protect_from_cancel` so an acquired
///   resource is NEVER leaked by a mid-acquire cancellation.
/// - `use_fn` runs with outer cancellation re-enabled (`@async.handle_cancellation`).
/// - `release` runs inside `@async.protect_from_cancel` bounded by `cleanup_timeout_ms`,
///   measured on the live clock (use `bracket_protected_with_cause_clock` for a
///   `TestClock`-driven timeout).
pub async fn[R, A, E] bracket_protected_with_cause(
  resource_name : String,
  cleanup_timeout_ms : Int32,
  acquire : async () -> @Concurrent.Outcome[R, E],
  release : async (R) -> Result[Unit, String],
  use_fn : async (R) -> @Concurrent.Outcome[A, E],
) -> (@Concurrent.Outcome[A, E], @Concurrent.Cause[E]) noraise {
  bracket_protected_with_cause_clock(
    resource_name,
    cleanup_timeout_ms,
    acquire,
    release,
    use_fn,
    clock=AsyncClock::live(),
  )
}

///|
/// Like `bracket_protected_with_cause`, but the `cleanup_timeout_ms` bound on `release`
/// is measured on `clock` (for example `AsyncClock::from_test_clock(tc)`, so a hanging
/// release can be timed out deterministically by advancing the `TestClock`).
/// `cleanup_timeout_ms <= 0` disables the bound.
pub async fn[R, A, E] bracket_protected_with_cause_clock(
  resource_name : String,
  cleanup_timeout_ms : Int32,
  acquire : async () -> @Concurrent.Outcome[R, E],
  release : async (R) -> Result[Unit, String],
  use_fn : async (R) -> @Concurrent.Outcome[A, E],
  clock~ : AsyncClock,
) -> (@Concurrent.Outcome[A, E], @Concurrent.Cause[E]) noraise {
  if @async.is_being_cancelled() {
    let out : @Concurrent.Outcome[A, E] = @Concurrent.Outcome::Interrupted(
      UserRequested("cancelled before acquire"),
    )
    return (out, out.to_cause())
  }
  let acquired : @Concurrent.Outcome[R, E] = @async.protect_from_cancel(() => {
    acquire()
  }) catch {
    err =>
      @Concurrent.Outcome::Defect({
        message: "acquire raised unexpected error: \{@debug.to_string(err)}",
        location: "Async::bracket_protected",
      })
  }
  let resource : R = match acquired {
    Success(r) => r
    Failure(e) =>
      return (@Concurrent.Outcome::Failure(e), @Concurrent.Cause::fail(e))
    Interrupted(r) =>
      return (
        @Concurrent.Outcome::Interrupted(r),
        @Concurrent.Cause::interrupt(r),
      )
    InterruptedWithCleanup(r, fs) => {
      let out : @Concurrent.Outcome[A, E] = @Concurrent.Outcome::InterruptedWithCleanup(
        r, fs,
      )
      return (out, out.to_cause())
    }
    Defect(d) =>
      return (@Concurrent.Outcome::Defect(d), @Concurrent.Cause::die(d))
    FailureWithCleanup(e, fs) => {
      let out : @Concurrent.Outcome[A, E] = @Concurrent.Outcome::FailureWithCleanup(
        e, fs,
      )
      return (out, out.to_cause())
    }
  }
  let primary : @Concurrent.Outcome[A, E] = if @async.is_being_cancelled() {
    @Concurrent.Outcome::Interrupted(UserRequested("cancelled after acquire"))
  } else {
    match
      (@async.handle_cancellation(() => use_fn(resource)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "use_fn raised unexpected error: \{@debug.to_string(err)}",
              location: "Async::bracket_protected",
            }),
          )
      }) {
      Some(out) => out
      None =>
        @Concurrent.Outcome::Interrupted(UserRequested("cancelled during body"))
    }
  }
  let maybe_cf = run_one_bounded_finalizer(
    { resource: resource_name, release: _exit => release(resource), },
    primary.exit_status(),
    cleanup_timeout_ms,
    clock,
  )
  let cleanup_failures : Array[@Concurrent.CleanupFailure] = match maybe_cf {
    Some(cf) => [cf]
    None => []
  }
  let mut cause = primary.to_cause()
  for cf in cleanup_failures {
    cause = cause.append_reason(Cleanup(cf))
  }
  let final_out = primary.attach_cleanup_failures(
    cleanup_failures[:],
    location="Async::bracket_protected",
  )
  (final_out, cause)
}

///|
/// Cancellation-gap-free, duration-bounded async resource bracket returning `Outcome[A, E]`.
pub async fn[R, A, E] bracket_protected(
  resource_name : String,
  cleanup_timeout_ms : Int32,
  acquire : async () -> @Concurrent.Outcome[R, E],
  release : async (R) -> Result[Unit, String],
  use_fn : async (R) -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  bracket_protected_with_cause(
    resource_name, cleanup_timeout_ms, acquire, release, use_fn,
  ).0
}

///|
/// Like `bracket_protected`, but the `cleanup_timeout_ms` bound on `release` is
/// measured on `clock` (see `bracket_protected_with_cause_clock`).
pub async fn[R, A, E] bracket_protected_clock(
  resource_name : String,
  cleanup_timeout_ms : Int32,
  acquire : async () -> @Concurrent.Outcome[R, E],
  release : async (R) -> Result[Unit, String],
  use_fn : async (R) -> @Concurrent.Outcome[A, E],
  clock~ : AsyncClock,
) -> @Concurrent.Outcome[A, E] noraise {
  bracket_protected_with_cause_clock(
    resource_name,
    cleanup_timeout_ms,
    acquire,
    release,
    use_fn,
    clock~,
  ).0
}

///|
/// Fail-fast concurrent runner over tasks returning `Outcome[A, E]`.
/// Inspects each task's returned `Outcome` and explicitly cancels sibling tasks on any
/// non-`Success` outcome while preserving the first failure without error overwriting.
pub async fn[A, E] run_fail_fast_outcomes(
  tasks : ArrayView[(String, async () -> @Concurrent.Outcome[A, E])],
) -> @Concurrent.Outcome[Array[A], E] noraise {
  let n = tasks.length()
  let slots : Array[A?] = Array::make(n, None)
  let first_failure : Ref[@Concurrent.Outcome[Array[A], E]?] = { val: None, }
  let group_status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<n {
        let idx = i
        let (name, task_fn) = tasks[idx]
        group.spawn_bg(() => {
          let out = task_fn()
          match out {
            Success(v) => slots[idx] = Some(v)
            Failure(e) => {
              if first_failure.val is None {
                first_failure.val = Some(@Concurrent.Outcome::Failure(e))
              }
              raise SiblingAbort(name)
            }
            FailureWithCleanup(e, fs) => {
              if first_failure.val is None {
                first_failure.val = Some(
                  @Concurrent.Outcome::FailureWithCleanup(e, fs),
                )
              }
              raise SiblingAbort(name)
            }
            Interrupted(r) => {
              if first_failure.val is None {
                first_failure.val = Some(@Concurrent.Outcome::Interrupted(r))
              }
              raise SiblingAbort(name)
            }
            InterruptedWithCleanup(r, fs) => {
              if first_failure.val is None {
                first_failure.val = Some(
                  @Concurrent.Outcome::InterruptedWithCleanup(r, fs),
                )
              }
              raise SiblingAbort(name)
            }
            Defect(d) => {
              if first_failure.val is None {
                first_failure.val = Some(@Concurrent.Outcome::Defect(d))
              }
              raise SiblingAbort(name)
            }
          }
        })
      }
    })
  }) catch {
    SiblingAbort(_) => Some(())
    err => {
      if first_failure.val is None {
        first_failure.val = Some(
          @Concurrent.Outcome::Defect({
            message: "task group raised unexpected error: \{@debug.to_string(err)}",
            location: "Async::run_fail_fast_outcomes",
          }),
        )
      }
      Some(())
    }
  }
  match group_status {
    None =>
      return @Concurrent.Outcome::Interrupted(
        UserRequested("fail-fast group cancelled"),
      )
    Some(_) => ()
  }
  match first_failure.val {
    Some(fail_out) => fail_out
    None => {
      let values : Array[A] = []
      for i in 0..<n {
        match slots[i] {
          Some(v) => values.push(v)
          None =>
            return @Concurrent.Outcome::Defect({
              message: "missing result slot \{i}",
              location: "Async::run_fail_fast_outcomes",
            })
        }
      }
      @Concurrent.Outcome::Success(values)
    }
  }
}

///|
/// Speculative parallel wave runner collecting each task's `Outcome[A, E]` independently
/// so one failing task never cancels sibling tasks.
pub async fn[A, E] run_speculative_wave(
  tasks : ArrayView[async () -> @Concurrent.Outcome[A, E]],
) -> Array[@Concurrent.Outcome[A, E]] noraise {
  let n = tasks.length()
  let results : Array[@Concurrent.Outcome[A, E]] = Array::make(
    n,
    @Concurrent.Outcome::Interrupted(UserRequested("not started")),
  )
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<n {
        let idx = i
        let task_fn = tasks[idx]
        group.spawn_bg(() => {
          let out = task_fn() catch {
            err =>
              @Concurrent.Outcome::Defect({
                message: "speculative task raised: \{@debug.to_string(err)}",
                location: "Async::run_speculative_wave",
              })
          }
          results[idx] = out
        })
      }
    })
  }) catch {
    _ => Some(())
  }
  if status is None {
    for i in 0..<n {
      if results[i] is Interrupted(_) {
        results[i] = @Concurrent.Outcome::Interrupted(
          UserRequested("wave cancelled"),
        )
      }
    }
  }
  results
}

///|
/// Race concurrent tasks, returning `(winner_name, outcome)` of the first task to settle
/// and immediately cancelling all losing siblings (including startup-race losers) before
/// returning.
pub async fn[A, E] race_outcomes(
  tasks : ArrayView[(String, async () -> @Concurrent.Outcome[A, E])],
) -> (String, @Concurrent.Outcome[A, E]) noraise {
  if tasks.is_empty() {
    return (
      "",
      @Concurrent.Outcome::Defect({
        message: "race_outcomes requires at least one task",
        location: "Async::race_outcomes",
      }),
    )
  }
  let winner : Ref[(String, @Concurrent.Outcome[A, E])?] = { val: None, }
  let status = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      for i in 0..<tasks.length() {
        let (name, task_fn) = tasks[i]
        group.spawn_bg(() => {
          if winner.val is Some(_) {
            return
          }
          let out = task_fn() catch {
            err =>
              @Concurrent.Outcome::Defect({
                message: "raced task raised: \{@debug.to_string(err)}",
                location: "Async::race_outcomes",
              })
          }
          if winner.val is None {
            winner.val = Some((name, out))
            raise RaceSettled
          }
        })
      }
    })
  }) catch {
    RaceSettled => Some(())
    err => {
      if winner.val is None {
        winner.val = Some(
          (
            "",
            @Concurrent.Outcome::Defect({
              message: "race group raised: \{@debug.to_string(err)}",
              location: "Async::race_outcomes",
            }),
          ),
        )
      }
      Some(())
    }
  }
  match winner.val {
    Some(w) => w
    None =>
      if status is None {
        (
          "",
          @Concurrent.Outcome::Interrupted(
            UserRequested("race_outcomes cancelled"),
          ),
        )
      } else {
        (
          "",
          @Concurrent.Outcome::Defect({
            message: "race_outcomes finished without winner",
            location: "Async::race_outcomes",
          }),
        )
      }
  }
}
