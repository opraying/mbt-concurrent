/// - **Overlay**: raii-async — Effect-aligned lazy `Task[A, E]` pipeline value and first-class back-pressured `Fiber[A, E]` handle.

///|
/// Lazy, composable, cancellation-safe async computation settling to a lossless `@Concurrent.Exit[A, E]`.
/// Represented as a single-field tuple struct (unboxed at runtime).
pub struct Task[A, E](async () -> @Concurrent.Exit[A, E] noraise)

///|
fn[E, F] cause_recast_non_failures(
  cause : @Concurrent.Cause[E],
) -> @Concurrent.Cause[F] {
  let out : Array[@Concurrent.Reason[F]] = []
  for r in cause.reasons {
    match r {
      Fail(_) => ()
      Die(d) => out.push(Die(d))
      Interrupt(c) => out.push(Interrupt(c))
      Cleanup(cf) => out.push(Cleanup(cf))
    }
  }
  { reasons: out, }
}

///|
/// Construct a `Task[A, E]` from an async computation returning `@Concurrent.Exit[A, E]`.
/// Captures unexpected raised errors as `Exit::die` and external cancellation as `Exit::interrupt`.
#alias(new)
pub fn[A, E] Task::make(f : async () -> @Concurrent.Exit[A, E]) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task cancelled before start"),
      )
    }
    match
      (@async.handle_cancellation(() => f()) catch {
        err =>
          Some(
            @Concurrent.Exit::die({
              message: "Task raised: \{@debug.to_string(err)}",
              location: "Task::make",
            }),
          )
      }) {
      Some(ex) => ex
      None => @Concurrent.Exit::interrupt(UserRequested("Task cancelled"))
    }
  })
}

///|
/// Construct a `Task[A, E]` from an async computation returning `@Concurrent.Outcome[A, E]`.
pub fn[A, E] Task::from_outcome(
  f : async () -> @Concurrent.Outcome[A, E],
) -> Task[A, E] {
  Task::make(() => @Concurrent.Exit::from_outcome(f()))
}

///|
/// Construct a `Task[A, E]` that immediately succeeds with `value`.
pub fn[A, E] Task::succeed(value : A) -> Task[A, E] {
  Task(() => @Concurrent.Exit::succeed(value))
}

///|
/// Construct a `Task[A, E]` that immediately fails with typed domain error `err`.
pub fn[A, E] Task::fail(err : E) -> Task[A, E] {
  Task(() => @Concurrent.Exit::fail(err))
}

///|
/// Construct a `Task[A, E]` that immediately fails with a lossless `@Concurrent.Cause[E]`.
pub fn[A, E] Task::fail_cause(cause : @Concurrent.Cause[E]) -> Task[A, E] {
  Task(() => @Concurrent.Exit::fail_cause(cause))
}

///|
/// Construct a `Task[A, E]` that immediately terminates with an unexpected `Defect`.
pub fn[A, E] Task::die(defect : @Concurrent.Defect) -> Task[A, E] {
  Task(() => @Concurrent.Exit::die(defect))
}

///|
/// Construct a `Task[A, E]` that immediately terminates as interrupted with `reason`.
pub fn[A, E] Task::interrupt(reason : @Concurrent.CancelReason) -> Task[A, E] {
  Task(() => @Concurrent.Exit::interrupt(reason))
}

///|
/// Construct a `Task[A, E]` that lazily evaluates pure synchronous thunk `f` when run.
pub fn[A, E] Task::sync(f : () -> A) -> Task[A, E] {
  Task(() => @Concurrent.Exit::succeed(f()))
}

///|
/// Construct a `Task[Unit, E]` that suspends cancellably for `duration` on `clock`.
pub fn[D : @Concurrent.ToDuration, E] Task::sleep(
  duration : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[Unit, E] {
  let dur = duration.to_duration()
  Task(async fn() -> @Concurrent.Exit[Unit, E] noraise {
    if clock.sleep(dur) {
      @Concurrent.Exit::succeed(())
    } else {
      @Concurrent.Exit::interrupt(UserRequested("Task::sleep cancelled"))
    }
  })
}

///|
/// Execute this `Task[A, E]`, returning its lossless `@Concurrent.Exit[A, E]` and
/// converting external coroutine cancellation into `Exit::interrupt`.
#alias(run_exit)
pub async fn[A, E] Task::run(
  self : Task[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Exit::interrupt(
      UserRequested("Task::run cancelled before start"),
    )
  }
  match
    (@async.handle_cancellation(() => (self.0)()) catch {
      err =>
        Some(
          @Concurrent.Exit::die({
            message: "Task::run raised: \{@debug.to_string(err)}",
            location: "Task::run",
          }),
        )
    }) {
    Some(ex) => ex
    None => @Concurrent.Exit::interrupt(UserRequested("Task::run cancelled"))
  }
}

///|
/// Execute this `Task[A, E]` and convert its `@Concurrent.Exit[A, E]` into `@Concurrent.Outcome[A, E]`.
pub async fn[A, E] Task::run_outcome(
  self : Task[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.run().to_outcome()
}

///|
/// Transform the success value of this `Task[A, E]` using `f`.
pub fn[A, B, E] Task::map(self : Task[A, E], f : (A) -> B) -> Task[B, E] {
  Task(async fn() -> @Concurrent.Exit[B, E] noraise { self.run().map(f) })
}

///|
/// Sequentially chain this `Task[A, E]` with `f`, short-circuiting on failure, defect, or cancellation.
#alias(and_then)
pub fn[A, B, E] Task::flat_map(
  self : Task[A, E],
  f : (A) -> Task[B, E],
) -> Task[B, E] {
  Task(async fn() -> @Concurrent.Exit[B, E] noraise {
    match self.run() {
      ExitSuccess(a) =>
        if @async.is_being_cancelled() {
          @Concurrent.Exit::interrupt(UserRequested("Task::flat_map cancelled"))
        } else {
          f(a).run()
        }
      ExitFailure(cause) => ExitFailure(cause)
    }
  })
}

///|
/// Transform typed domain errors inside this `Task[A, E]` while preserving defects,
/// interruptions, and cleanup failures verbatim.
pub fn[A, E, F] Task::map_error(self : Task[A, E], f : (E) -> F) -> Task[A, F] {
  Task(async fn() -> @Concurrent.Exit[A, F] noraise { self.run().map_error(f) })
}

///|
/// Recover from a typed domain failure in this `Task[A, E]` by running `f(err)`.
/// Defects and interruptions are preserved without invoking `f`.
pub fn[A, E, F] Task::catch_all(
  self : Task[A, E],
  f : (E) -> Task[A, F],
) -> Task[A, F] {
  Task(async fn() -> @Concurrent.Exit[A, F] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(cause) =>
        match cause.find_fail() {
          Some(e) =>
            if @async.is_being_cancelled() {
              @Concurrent.Exit::interrupt(
                UserRequested("Task::catch_all cancelled"),
              )
            } else {
              f(e).run()
            }
          None => ExitFailure(cause_recast_non_failures(cause))
        }
    }
  })
}

///|
/// Selectively recover from a typed domain failure when `f(err)` returns `Some(recovery)`.
/// Unmatched failures, defects, and interruptions are preserved verbatim.
pub fn[A, E] Task::catch_some(
  self : Task[A, E],
  f : (E) -> Task[A, E]?,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(cause) =>
        match cause.find_fail() {
          Some(e) =>
            match f(e) {
              Some(recovery) =>
                if @async.is_being_cancelled() {
                  @Concurrent.Exit::interrupt(
                    UserRequested("Task::catch_some cancelled"),
                  )
                } else {
                  recovery.run()
                }
              None => ExitFailure(cause)
            }
          None => ExitFailure(cause)
        }
    }
  })
}

///|
/// Recover from a typed domain failure by running `fallback()`.
/// Defects and interruptions are preserved verbatim.
pub fn[A, E, F] Task::or_else(
  self : Task[A, E],
  fallback : () -> Task[A, F],
) -> Task[A, F] {
  self.catch_all(_ => fallback())
}

///|
/// Observe the success value of this `Task[A, E]` via `f` without modifying its result.
pub fn[A, E] Task::tap(self : Task[A, E], f : (A) -> Unit) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise { self.run().tap(f) })
}

///|
/// Observe a typed domain failure of this `Task[A, E]` via `f` without modifying its result.
pub fn[A, E] Task::tap_error(self : Task[A, E], f : (E) -> Unit) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise { self.run().tap_error(f) })
}

///|
/// Guarantee `finalizer(exit)` executes inside `@async.protect_from_cancel` after this
/// `Task[A, E]` settles—whether on success, failure, defect, or external cancellation.
pub fn[A, E] Task::ensuring(
  self : Task[A, E],
  finalizer : async (@Concurrent.Exit[A, E]) -> Unit,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let exit = self.run()
    let mut fin_err : String? = None
    @async.protect_from_cancel(() => finalizer(exit)) catch {
      err => fin_err = Some(@debug.to_string(err))
    }
    match fin_err {
      None => exit
      Some(msg) => {
        let cf : @Concurrent.CleanupFailure = {
          resource: "Task::ensuring",
          message: msg,
          timed_out: false,
        }
        match exit {
          ExitSuccess(_) => ExitFailure(@Concurrent.Cause::cleanup(cf))
          ExitFailure(cause) => ExitFailure(cause.append_reason(Cleanup(cf)))
        }
      }
    }
  })
}

///|
/// Bound execution of this `Task[A, E]` by `duration` on `clock`.
/// On timeout, cancels the running task and settles with `Exit::interrupt(TimedOut(_))`.
pub fn[A, E, D : @Concurrent.ToDuration] Task::timeout(
  self : Task[A, E],
  duration : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[A, E] {
  let dur = duration.to_duration()
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    run_timeout_exit_flagged(dur, clock, () => self.run()).1
  })
}

///|
/// Bound execution of this `Task[A, E]` by `duration` on `clock`, returning
/// `ExitSuccess(Some(a))` on timely success, `ExitSuccess(None)` on timeout,
/// and preserving domain failures, defects, or external cancellation verbatim.
pub fn[A, E, D : @Concurrent.ToDuration] Task::timeout_option(
  self : Task[A, E],
  duration : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[A?, E] {
  self.timeout_to(duration, () => None, a => Some(a), clock~)
}

///|
/// Bound execution of this `Task[A, E]` by `duration` on `clock`, transforming a timely
/// success via `on_success` or a timeout via `on_timeout`. Domain failures, defects,
/// and external cancellation are preserved verbatim.
pub fn[A, B, E, D : @Concurrent.ToDuration] Task::timeout_to(
  self : Task[A, E],
  duration : D,
  on_timeout : () -> B,
  on_success : (A) -> B,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[B, E] {
  let dur = duration.to_duration()
  Task(async fn() -> @Concurrent.Exit[B, E] noraise {
    let (did_timeout, exit) = run_timeout_exit_flagged(dur, clock, () => {
      self.run()
    })
    if did_timeout {
      @Concurrent.Exit::succeed(on_timeout())
    } else {
      exit.map(on_success)
    }
  })
}

///|
/// Race this `Task[A, E]` concurrently against `other`, returning the first `ExitSuccess`
/// and cancelling the losing task. If both fail, combines their lossless causes.
pub fn[A, E] Task::race(self : Task[A, E], other : Task[A, E]) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    race_two_exits(() => self.run(), () => other.run())
  })
}

///|
/// Run this `Task[A, E]` and `other` concurrently with fail-fast sibling cancellation,
/// returning both success values as `(A, B)`.
pub fn[A, B, E] Task::zip_concurrent(
  self : Task[A, E],
  other : Task[B, E],
) -> Task[(A, B), E] {
  Task(async fn() -> @Concurrent.Exit[(A, B), E] noraise {
    all2_exit(() => self.run(), () => other.run())
  })
}

///|
/// Wrap execution of this `Task[A, E]` inside a child span on `env.tracer()`.
pub fn[A, E] Task::with_span(
  self : Task[A, E],
  env : Env,
  name : String,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Task[A, E] {
  let copied : Array[(String, String)] = []
  for pair in attributes {
    copied.push(pair)
  }
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    env.in_span_exit(
      name,
      (_child_env, _span) => self.run(),
      kind~,
      attributes=copied[:],
    )
  })
}

///|
/// Pipeline helper for `task |> map_task(f)`.
pub fn[A, B, E] map_task(task : Task[A, E], f : (A) -> B) -> Task[B, E] {
  task.map(f)
}

///|
/// Pipeline helper for `task |> flat_map_task(f)`.
pub fn[A, B, E] flat_map_task(
  task : Task[A, E],
  f : (A) -> Task[B, E],
) -> Task[B, E] {
  task.flat_map(f)
}

///|
/// Pipeline helper for `task |> catch_all_task(f)`.
pub fn[A, E, F] catch_all_task(
  task : Task[A, E],
  f : (E) -> Task[A, F],
) -> Task[A, F] {
  task.catch_all(f)
}

///|
/// Pipeline helper for `task |> ensuring_task(finalizer)`.
pub fn[A, E] ensuring_task(
  task : Task[A, E],
  finalizer : async (@Concurrent.Exit[A, E]) -> Unit,
) -> Task[A, E] {
  task.ensuring(finalizer)
}

///|
/// Pipeline helper for `task |> timeout_task(duration, clock=...)`.
pub fn[A, E, D : @Concurrent.ToDuration] timeout_task(
  task : Task[A, E],
  duration : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[A, E] {
  task.timeout(duration, clock~)
}

///|
/// Pipeline helper for `task |> race_task(other)`.
pub fn[A, E] race_task(task : Task[A, E], other : Task[A, E]) -> Task[A, E] {
  task.race(other)
}

///|
/// Pipeline helper for `task |> tap_task(f)`.
pub fn[A, E] tap_task(task : Task[A, E], f : (A) -> Unit) -> Task[A, E] {
  task.tap(f)
}

///|
/// Pipeline helper for `task |> with_span_task(env, name, kind=..., attributes=...)`.
pub fn[A, E] with_span_task(
  task : Task[A, E],
  env : Env,
  name : String,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Task[A, E] {
  task.with_span(env, name, kind~, attributes~)
}

///|
/// First-class handle to a forked concurrent fiber settling to a lossless `@Concurrent.Exit[A, E]`.
/// Supports joining, non-blocking polling, fire-and-forget cancellation (`interrupt_fork`),
/// and back-pressured cancellation (`interrupt`) that waits until the fiber and all its
/// finalizers have completely settled.
pub struct Fiber[A, E] {
  priv task : @async.Task[@Concurrent.Exit[A, E]]
  priv settled : Deferred[A, E]
  priv cancel_requested : Ref[Bool]
}

///|
fn[A, E] spawn_fiber_internal(
  group : @async.TaskGroup,
  f : async () -> @Concurrent.Exit[A, E],
  no_wait : Bool,
  error_reporter : @Concurrent.ErrorReporter?,
) -> Fiber[A, E] {
  let settled : Deferred[A, E] = Deferred::new()
  let cancel_requested : Ref[Bool] = { val: false, }
  let task = group.spawn(allow_failure=true, no_wait~, () => {
    let exit_ref : Ref[@Concurrent.Exit[A, E]] = {
      val: @Concurrent.Exit::interrupt(UserRequested("fiber interrupted")),
    }
    defer {
      let final_exit = exit_ref.val
      ignore(settled.complete(final_exit))
      match error_reporter {
        Some(rep) =>
          match final_exit {
            ExitFailure(cause) =>
              if !cause.is_empty() && !cause.is_interrupted_only() {
                rep.report_cause_with(cause, _ => "daemon fiber failure")
              }
            ExitSuccess(_) => ()
          }
        None => ()
      }
    }
    if cancel_requested.val || @async.is_being_cancelled() {
      return exit_ref.val
    }
    let res : @Concurrent.Exit[A, E] = match
      (@async.handle_cancellation(() => f()) catch {
        err =>
          Some(
            @Concurrent.Exit::die({
              message: "fiber raised: \{@debug.to_string(err)}",
              location: "Fiber::fork",
            }),
          )
      }) {
      Some(ex) => ex
      None => @Concurrent.Exit::interrupt(UserRequested("fiber interrupted"))
    }
    exit_ref.val = res
    res
  })
  { task, settled, cancel_requested, }
}

///|
/// Fork a new `Fiber[A, E]` inside `group` running `f`.
pub fn[A, E] Fiber::fork(
  group : @async.TaskGroup,
  f : async () -> @Concurrent.Exit[A, E],
) -> Fiber[A, E] {
  spawn_fiber_internal(group, f, false, None)
}

///|
/// Fork a new `Fiber[A, E]` inside `group` from an async `Outcome` computation.
pub fn[A, E] Fiber::fork_outcome(
  group : @async.TaskGroup,
  f : async () -> @Concurrent.Outcome[A, E],
) -> Fiber[A, E] {
  Fiber::fork(group, () => @Concurrent.Exit::from_outcome(f()))
}

///|
/// Fork a lazy `Task[A, E]` as a running `Fiber[A, E]` inside `group`.
pub fn[A, E] Fiber::fork_task(
  group : @async.TaskGroup,
  task : Task[A, E],
) -> Fiber[A, E] {
  Fiber::fork(group, () => task.run())
}

///|
/// Fork a new `Fiber[A, E]` bound to `scope`. Registers a finalizer on `scope` that
/// interrupts the fiber and back-pressures until full settlement when `scope` closes.
/// Returns `Err` without spawning if `scope` is already closed.
pub fn[A, E] Fiber::fork_in(
  group : @async.TaskGroup,
  scope : AsyncScope,
  f : async () -> @Concurrent.Exit[A, E],
) -> Result[Fiber[A, E], String] {
  if scope.is_closed() {
    return Err("cannot fork fiber: async scope already closed")
  }
  let fiber = Fiber::fork(group, f)
  match
    scope.add_finalizer("Fiber::fork_in", _exit => {
      ignore(fiber.interrupt())
      Ok(())
    }) {
    Ok(_) => Ok(fiber)
    Err(msg) => {
      fiber.interrupt_fork()
      Err(msg)
    }
  }
}

///|
/// Fork a background daemon `Fiber[A, E]` (`no_wait=true`) inside `group` that does not
/// block normal group completion and is automatically cancelled when `group` exits.
/// Optionally reports unhandled failures and defects to `error_reporter`.
pub fn[A, E] Fiber::fork_daemon(
  group : @async.TaskGroup,
  f : async () -> @Concurrent.Exit[A, E],
  error_reporter? : @Concurrent.ErrorReporter,
) -> Fiber[A, E] {
  spawn_fiber_internal(group, f, true, error_reporter)
}

///|
/// Suspend (cancellably) until this `Fiber[A, E]` settles, returning its `@Concurrent.Exit[A, E]`.
#alias(await_exit)
pub async fn[A, E] Fiber::join(
  self : Fiber[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  self.settled.wait()
}

///|
/// Cancel this `Fiber[A, E]` and back-pressure (under `@async.protect_from_cancel`) until
/// the coroutine and all of its finalizers have completely settled, returning its final `Exit`.
pub async fn[A, E] Fiber::interrupt(
  self : Fiber[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  self.cancel_requested.val = true
  self.task.cancel()
  @async.protect_from_cancel(() => ignore(self.task.wait())) catch {
    _ => ()
  }
  match self.settled.poll() {
    Some(ex) => ex
    None => {
      let ex : @Concurrent.Exit[A, E] = @Concurrent.Exit::interrupt(
        UserRequested("fiber interrupted before start"),
      )
      ignore(self.settled.complete(ex))
      ex
    }
  }
}

///|
/// Request cancellation of this `Fiber[A, E]` without waiting for teardown.
pub fn[A, E] Fiber::interrupt_fork(self : Fiber[A, E]) -> Unit {
  self.cancel_requested.val = true
  self.task.cancel()
}

///|
/// Non-blocking poll returning `Some(exit)` if this fiber has settled, or `None` if still running.
pub fn[A, E] Fiber::poll(self : Fiber[A, E]) -> @Concurrent.Exit[A, E]? {
  self.settled.poll()
}

///|
/// Return `true` if this fiber has finished and settled.
pub fn[A, E] Fiber::is_done(self : Fiber[A, E]) -> Bool {
  self.settled.is_done()
}

///|
/// Create a `Task[B, E]` that joins this fiber and maps its success value via `f`.
pub fn[A, B, E] Fiber::map(self : Fiber[A, E], f : (A) -> B) -> Task[B, E] {
  Task(async fn() -> @Concurrent.Exit[B, E] noraise { self.join().map(f) })
}

///|
/// Create a `Task[(A, B), E]` that joins both `self` and `other` and zips their exits.
pub fn[A, B, E] Fiber::zip(
  self : Fiber[A, E],
  other : Fiber[B, E],
) -> Task[(A, B), E] {
  Task(async fn() -> @Concurrent.Exit[(A, B), E] noraise {
    let a = self.join()
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(UserRequested("Fiber::zip cancelled"))
    }
    let b = other.join()
    a.zip(b)
  })
}

///|
/// Cancel every fiber in `fibers` concurrently and back-pressure until all of them settle,
/// returning their final `Exit` values in input order.
pub async fn[A, E] Fiber::interrupt_all(
  fibers : ArrayView[Fiber[A, E]],
) -> Array[@Concurrent.Exit[A, E]] noraise {
  for f in fibers {
    f.interrupt_fork()
  }
  let exits : Array[@Concurrent.Exit[A, E]] = []
  for f in fibers {
    exits.push(f.interrupt())
  }
  exits
}
