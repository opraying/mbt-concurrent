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
/// `Task[A, E]` settles—whether on success, failure, defect, or external cancellation
/// (Effect `onExit`; ignore the argument for Effect's exit-less `ensuring`).
#alias(on_exit)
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
/// Execute all `tasks` respecting `concurrency` with fail-fast sibling cancellation,
/// returning all success values in strict input order.
pub fn[A, E] Task::all(
  tasks : ArrayView[Task[A, E]],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Array[A], E] {
  let copied : Array[Task[A, E]] = []
  for t in tasks {
    copied.push(t)
  }
  Task(async fn() -> @Concurrent.Exit[Array[A], E] noraise {
    for_each_exit(copied[:], concurrency, (t, _) => t.run())
  })
}

///|
/// Execute all `tasks` respecting `concurrency` without fail-fast cancellation,
/// accumulating EVERY failure cause into a single lossless `@Concurrent.Cause[E]` in input order.
pub fn[A, E] Task::all_validate(
  tasks : ArrayView[Task[A, E]],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Array[A], E] {
  let copied : Array[Task[A, E]] = []
  for t in tasks {
    copied.push(t)
  }
  Task(async fn() -> @Concurrent.Exit[Array[A], E] noraise {
    all_validate_exit(copied[:], concurrency)
  })
}

///|
/// Run two heterogeneous tasks concurrently with fail-fast sibling cancellation,
/// returning `(A, B)` when both succeed.
pub fn[A, B, E] Task::all2(t1 : Task[A, E], t2 : Task[B, E]) -> Task[(A, B), E] {
  Task(async fn() -> @Concurrent.Exit[(A, B), E] noraise {
    all2_exit(() => t1.run(), () => t2.run())
  })
}

///|
/// Run three heterogeneous tasks concurrently with fail-fast sibling cancellation,
/// returning `(A, B, C)` when all three succeed.
pub fn[A, B, C, E] Task::all3(
  t1 : Task[A, E],
  t2 : Task[B, E],
  t3 : Task[C, E],
) -> Task[(A, B, C), E] {
  Task(async fn() -> @Concurrent.Exit[(A, B, C), E] noraise {
    all3_exit(() => t1.run(), () => t2.run(), () => t3.run())
  })
}

///|
/// Run four heterogeneous tasks concurrently with fail-fast sibling cancellation,
/// returning `(A, B, C, D)` when all four succeed.
pub fn[A, B, C, D, E] Task::all4(
  t1 : Task[A, E],
  t2 : Task[B, E],
  t3 : Task[C, E],
  t4 : Task[D, E],
) -> Task[(A, B, C, D), E] {
  Task(async fn() -> @Concurrent.Exit[(A, B, C, D), E] noraise {
    all4_exit(() => t1.run(), () => t2.run(), () => t3.run(), () => t4.run())
  })
}

///|
/// Map each `(item, index)` in `items` to a `Task[B, E]` and execute them respecting
/// `concurrency` with fail-fast sibling cancellation, preserving input order.
pub fn[A, B, E] Task::for_each(
  items : ArrayView[A],
  f : (A, Int32) -> Task[B, E],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Array[B], E] {
  let copied : Array[A] = []
  for item in items {
    copied.push(item)
  }
  Task(async fn() -> @Concurrent.Exit[Array[B], E] noraise {
    for_each_exit(copied[:], concurrency, (item, idx) => f(item, idx).run())
  })
}

///|
/// Race `tasks` concurrently and return the first `ExitSuccess`, cancelling all losing
/// tasks. If every task fails, combines all lossless causes in input order.
pub fn[A, E] Task::race_all(tasks : ArrayView[Task[A, E]]) -> Task[A, E] {
  let copied : Array[Task[A, E]] = []
  for t in tasks {
    copied.push(t)
  }
  Task(async fn() -> @Concurrent.Exit[A, E] noraise { race_all_exit(copied[:]) })
}

///|
/// Race `tasks` concurrently and return the first task to settle (whether success or failure),
/// cancelling all losing tasks immediately (Effect `raceAllFirst`).
#alias(race_all_first)
pub fn[A, E] Task::race_first(tasks : ArrayView[Task[A, E]]) -> Task[A, E] {
  let copied : Array[Task[A, E]] = []
  for t in tasks {
    copied.push(t)
  }
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    race_first_exit(copied[:])
  })
}

///|
/// Open a fresh `AsyncScope`, construct and run the inner `Task[A, E]` with it, then close
/// the scope according to `strategy` (`Sequential` or `Parallel`) bounded by `cleanup_timeout_ms`.
/// Any cleanup failures are merged into the lossless `@Concurrent.Cause[E]` (Effect `scopedWith`).
#alias(scoped_with)
pub fn[A, E] Task::scoped(
  body : async (AsyncScope) -> Task[A, E],
  strategy~ : @Concurrent.FinalizerStrategy = Sequential,
  cleanup_timeout_ms~ : Int32 = 5000,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::scoped cancelled before start"),
      )
    }
    let scope = AsyncScope::new()
    let primary : @Concurrent.Exit[A, E] = match
      (@async.handle_cancellation(() => body(scope)) catch {
        err =>
          Some(
            Task::die({
              message: "Task::scoped body raised: \{@debug.to_string(err)}",
              location: "Task::scoped",
            }),
          )
      }) {
      Some(inner_task) =>
        if @async.is_being_cancelled() {
          @Concurrent.Exit::interrupt(
            UserRequested("Task::scoped cancelled before inner task"),
          )
        } else {
          inner_task.run()
        }
      None =>
        @Concurrent.Exit::interrupt(UserRequested("Task::scoped cancelled"))
    }
    let exit_status = primary.to_outcome().exit_status()
    let cleanup_failures = match strategy {
      Parallel => scope.close_parallel(exit_status, cleanup_timeout_ms)
      Sequential => scope.close_sequential(exit_status, cleanup_timeout_ms)
    }
    if cleanup_failures.is_empty() {
      primary
    } else {
      let mut cause : @Concurrent.Cause[E] = match primary {
        ExitSuccess(_) => @Concurrent.Cause::empty()
        ExitFailure(c) => c
      }
      for cf in cleanup_failures {
        cause = cause.append_reason(Cleanup(cf))
      }
      ExitFailure(cause)
    }
  })
}

///|
/// Cancellation-gap-free, duration-bounded resource bracket for `Task`.
/// Acquires `R` under `@async.protect_from_cancel`, runs `use_(r)` cancellably, and guarantees
/// `release(r, exit_status)` executes under `@async.protect_from_cancel` bounded by `cleanup_timeout_ms`.
pub fn[R, A, E] Task::acquire_use_release(
  acquire~ : Task[R, E],
  use_~ : (R) -> Task[A, E],
  release~ : async (R, @Concurrent.ExitStatus) -> Result[Unit, String],
  resource~ : String = "Task::acquire_use_release",
  cleanup_timeout_ms~ : Int32 = 5000,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::acquire_use_release cancelled before acquire"),
      )
    }
    let acquired : @Concurrent.Exit[R, E] = @async.protect_from_cancel(() => {
      acquire.run()
    }) catch {
      err =>
        @Concurrent.Exit::die({
          message: "acquire raised unexpected error: \{@debug.to_string(err)}",
          location: "Task::acquire_use_release",
        })
    }
    let res_val : R = match acquired {
      ExitSuccess(r) => r
      ExitFailure(cause) => return ExitFailure(cause)
    }
    let primary : @Concurrent.Exit[A, E] = if @async.is_being_cancelled() {
      @Concurrent.Exit::interrupt(
        UserRequested("Task::acquire_use_release cancelled after acquire"),
      )
    } else {
      use_(res_val).run()
    }
    let exit_status = primary.to_outcome().exit_status()
    let maybe_cf = run_one_bounded_finalizer(
      { resource, release: st => release(res_val, st), },
      exit_status,
      cleanup_timeout_ms,
      AsyncClock::live(),
    )
    match maybe_cf {
      None => primary
      Some(cf) =>
        match primary {
          ExitSuccess(_) => ExitFailure(@Concurrent.Cause::cleanup(cf))
          ExitFailure(cause) => ExitFailure(cause.append_reason(Cleanup(cf)))
        }
    }
  })
}

///|
/// Lazily construct and run the `Task[A, E]` produced by `thunk()` on each execution.
pub fn[A, E] Task::suspend(thunk : () -> Task[A, E]) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::suspend cancelled before start"),
      )
    }
    thunk().run()
  })
}

///|
/// Construct a `Task[A, E]` that suspends indefinitely on a `Deferred` until externally interrupted.
pub fn[A, E] Task::never() -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::never cancelled before start"),
      )
    }
    let gate : Deferred[A, E] = Deferred::new()
    gate.wait()
  })
}

///|
/// Sleep cancellably for `duration` on `clock` before executing this `Task[A, E]`.
pub fn[A, E, D : @Concurrent.ToDuration] Task::delay(
  self : Task[A, E],
  duration : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[A, E] {
  let dur = duration.to_duration()
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if !clock.sleep(dur) || @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(UserRequested("Task::delay cancelled"))
    }
    self.run()
  })
}

///|
/// Measure the elapsed execution duration of this `Task[A, E]` using `clock`,
/// returning `(elapsed, value)` on success while preserving failure causes verbatim.
pub fn[A, E] Task::timed(
  self : Task[A, E],
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[(@Concurrent.Duration, A), E] {
  Task(async fn() -> @Concurrent.Exit[(@Concurrent.Duration, A), E] noraise {
    let start = clock.now_ms()
    match self.run() {
      ExitSuccess(a) => {
        let elapsed = clock.now_ms() - start
        let dur = if elapsed <= 0L {
          @Concurrent.Duration::zero()
        } else {
          @Concurrent.Duration::millis(elapsed)
        }
        ExitSuccess((dur, a))
      }
      ExitFailure(cause) => ExitFailure(cause)
    }
  })
}

///|
/// Expose the full lossless `@Concurrent.Cause[E]` of a failed `Task[A, E]`
/// as a typed domain failure in `Task[A, @Concurrent.Cause[E]]`.
pub fn[A, E] Task::sandbox(self : Task[A, E]) -> Task[A, @Concurrent.Cause[E]] {
  Task(async fn() -> @Concurrent.Exit[A, @Concurrent.Cause[E]] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(cause) => @Concurrent.Exit::fail(cause)
    }
  })
}

///|
/// Inverse of `Task::sandbox`: restore a sandboxed `@Concurrent.Cause[E]` back into the
/// native lossless failure channel, preserving any outer defects, interrupts, or cleanup reasons.
pub fn[A, E] Task::unsandbox(
  self : Task[A, @Concurrent.Cause[E]],
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(outer) => {
        let reasons : Array[@Concurrent.Reason[E]] = []
        for r in outer.reasons {
          match r {
            Fail(inner) =>
              for ir in inner.reasons {
                reasons.push(ir)
              }
            Die(d) => reasons.push(Die(d))
            Interrupt(c) => reasons.push(Interrupt(c))
            Cleanup(cf) => reasons.push(Cleanup(cf))
          }
        }
        ExitFailure({ reasons, })
      }
    }
  })
}

///|
/// Swap `ExitSuccess(a)` and typed `Fail(e)` into `Task[E, A]` while preserving
/// defects, interruptions, and cleanup failures untouched.
pub fn[A, E] Task::flip(self : Task[A, E]) -> Task[E, A] {
  Task(async fn() -> @Concurrent.Exit[E, A] noraise {
    match self.run() {
      ExitSuccess(a) => @Concurrent.Exit::fail(a)
      ExitFailure(cause) =>
        if cause.find_die() is Some(_) || cause.has_interrupt() {
          ExitFailure(cause_recast_non_failures(cause))
        } else {
          match cause.find_fail() {
            Some(e) => ExitSuccess(e)
            None => ExitFailure(cause_recast_non_failures(cause))
          }
        }
    }
  })
}

///|
/// Convert typed domain failures into `ExitSuccess(None)` and successes into `ExitSuccess(Some(a))`,
/// while preserving defects, interruptions, and non-failure causes verbatim.
pub fn[A, E] Task::option(self : Task[A, E]) -> Task[A?, E] {
  Task(async fn() -> @Concurrent.Exit[A?, E] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(Some(a))
      ExitFailure(cause) =>
        if cause.find_die() is Some(_) || cause.has_interrupt() {
          ExitFailure(cause)
        } else {
          match cause.find_fail() {
            Some(_) => ExitSuccess(None)
            None => ExitFailure(cause)
          }
        }
    }
  })
}

///|
/// Convert typed domain failures `Fail(e)` into `ExitSuccess(Err(e))` and successes into
/// `ExitSuccess(Ok(a))`, while preserving defects and interruptions verbatim.
pub fn[A, E] Task::result(self : Task[A, E]) -> Task[Result[A, E], Unit] {
  Task(async fn() -> @Concurrent.Exit[Result[A, E], Unit] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(Ok(a))
      ExitFailure(cause) =>
        if cause.find_die() is Some(_) || cause.has_interrupt() {
          ExitFailure(cause_recast_non_failures(cause))
        } else {
          match cause.find_fail() {
            Some(e) => ExitSuccess(Err(e))
            None => ExitFailure(cause_recast_non_failures(cause))
          }
        }
    }
  })
}

///|
/// Observe the full lossless `@Concurrent.Cause[E]` when this `Task[A, E]` fails,
/// defects, or is interrupted, without modifying its exit.
pub fn[A, E] Task::tap_cause(
  self : Task[A, E],
  f : (@Concurrent.Cause[E]) -> Unit,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let ex = self.run()
    match ex {
      ExitFailure(cause) => f(cause)
      ExitSuccess(_) => ()
    }
    ex
  })
}

///|
/// Run `handler(reason)` inside `@async.protect_from_cancel` ONLY when this `Task[A, E]`
/// settles with an interruption reason.
pub fn[A, E] Task::on_interrupt(
  self : Task[A, E],
  handler : async (@Concurrent.CancelReason) -> Unit,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let ex = self.run()
    match ex {
      ExitFailure(cause) =>
        match cause.find_interrupt() {
          Some(reason) => {
            let mut handler_err : String? = None
            @async.protect_from_cancel(() => handler(reason)) catch {
              err => handler_err = Some(@debug.to_string(err))
            }
            match handler_err {
              None => ex
              Some(msg) =>
                ExitFailure(
                  cause.append_reason(
                    Cleanup({
                      resource: "Task::on_interrupt",
                      message: msg,
                      timed_out: false,
                    }),
                  ),
                )
            }
          }
          None => ex
        }
      ExitSuccess(_) => ex
    }
  })
}

///|
/// Repeatedly execute this `Task[A, E]` until it fails, defects, or is externally interrupted.
pub fn[A, E] Task::forever(self : Task[A, E]) -> Task[Unit, E] {
  Task(async fn() -> @Concurrent.Exit[Unit, E] noraise {
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("Task::forever cancelled"),
        )
      }
      match self.run() {
        // Yield between iterations so a synchronous body cannot starve the scheduler
        // (and thereby the timeout or interrupt meant to stop it), as in Effect.
        ExitSuccess(_) =>
          if !yield_now() {
            return @Concurrent.Exit::interrupt(
              UserRequested("Task::forever cancelled"),
            )
          }
        ExitFailure(cause) => return ExitFailure(cause)
      }
    }
  })
}

///|
/// Execute this `Task[A, E]` `count` times respecting `concurrency` with fail-fast
/// sibling cancellation, returning all success values in strict index order.
pub fn[A, E] Task::replicate(
  self : Task[A, E],
  count : Int32,
  concurrency~ : Concurrency = Unbounded,
) -> Task[Array[A], E] {
  Task(async fn() -> @Concurrent.Exit[Array[A], E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::replicate cancelled before start"),
      )
    }
    if count <= 0 {
      return @Concurrent.Exit::succeed([])
    }
    let indices : Array[Int32] = Array::makei(count, i => i)
    for_each_exit(indices[:], concurrency, (_, _) => self.run())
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
  priv cancel_reason : Ref[@Concurrent.CancelReason?]
  priv id_val : UInt64
  // Callbacks run once when the fiber settles (used to unregister scope finalizers).
  priv on_settle : Array[() -> Unit]
}

///|
let next_fiber_id : Ref[UInt64] = { val: 1UL, }

///|
let active_fiber_ids : Array[UInt64] = []

///|
fn push_active_fiber_id(id_val : UInt64) -> Unit {
  active_fiber_ids.push(id_val)
}

///|
fn pop_active_fiber_id(id_val : UInt64) -> Unit {
  let mut idx = active_fiber_ids.length()
  while idx > 0 {
    idx = idx - 1
    if active_fiber_ids[idx] == id_val {
      ignore(active_fiber_ids.remove(idx))
      return
    }
  }
}

///|
fn promote_active_fiber_id(id_val : UInt64) -> Unit {
  let mut idx = active_fiber_ids.length()
  while idx > 0 {
    idx = idx - 1
    if active_fiber_ids[idx] == id_val {
      if idx != active_fiber_ids.length() - 1 {
        ignore(active_fiber_ids.remove(idx))
        active_fiber_ids.push(id_val)
      }
      return
    }
  }
}

///|
/// Return the currently executing fiber's id, or `None` when called outside a
/// forked `Fiber` (and outside `Task::with_fiber`) (Effect `Fiber.getCurrent` parity).
pub fn Fiber::get_current() -> UInt64? {
  if active_fiber_ids.is_empty() {
    None
  } else {
    Some(active_fiber_ids[active_fiber_ids.length() - 1])
  }
}

///|
fn fiber_interrupt_reason(
  reason : Ref[@Concurrent.CancelReason?],
  fallback : String,
) -> @Concurrent.CancelReason {
  match reason.val {
    Some(r) => r
    None => UserRequested(fallback)
  }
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
  let cancel_reason : Ref[@Concurrent.CancelReason?] = { val: None, }
  let id_val = next_fiber_id.val
  next_fiber_id.val = id_val + 1UL
  let on_settle : Array[() -> Unit] = []
  let task = group.spawn(allow_failure=true, no_wait~, () => {
    push_active_fiber_id(id_val)
    defer pop_active_fiber_id(id_val)
    let exit_ref : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
    defer {
      let final_exit : @Concurrent.Exit[A, E] = match exit_ref.val {
        Some(ex) => ex
        None =>
          @Concurrent.Exit::interrupt(
            fiber_interrupt_reason(cancel_reason, "fiber interrupted"),
          )
      }
      ignore(settled.complete(final_exit))
      run_fiber_settle_hooks(on_settle)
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
    // The body is always entered, even when the fiber was interrupted before it was
    // scheduled: it then starts in the cancelled state (its first suspension raises
    // the cancellation), but `defer` blocks at its start still run. Short-circuiting
    // here used to skip them, leaking whatever the caller registered for the body to
    // release (in-flight tables, scope finalizers, permits).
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
      Some(ex) =>
        match (cancel_reason.val, ex) {
          (Some(reason), ExitFailure(cause)) if cancel_requested.val &&
            cause.is_interrupted_only() => @Concurrent.Exit::interrupt(reason)
          _ => ex
        }
      None =>
        @Concurrent.Exit::interrupt(
          fiber_interrupt_reason(cancel_reason, "fiber interrupted"),
        )
    }
    exit_ref.val = Some(res)
    res
  })
  { task, settled, cancel_requested, cancel_reason, id_val, on_settle, }
}

///|
fn run_fiber_settle_hooks(hooks : Array[() -> Unit]) -> Unit {
  while hooks.pop() is Some(hook) {
    hook()
  }
}

///|
/// Fork a new `Fiber[A, E]` inside `group` running `f`.
/// `f` is always entered, even when the fiber is interrupted (or its group cancelled)
/// before it was first scheduled: it then starts in the cancelled state, so its first
/// suspension point raises the cancellation, but `defer` blocks at its start still run
/// (the `@async.TaskGroup::spawn` guarantee). A lazy `Task` run inside the body keeps
/// Effect semantics and does not start when already interrupted.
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
  // Once the fiber settles on its own its finalizer is dead weight: unregister it so a
  // long-lived scope (e.g. a `ManagedRuntime` fiber scope) does not grow without bound.
  let registered : Ref[
    (async (@Concurrent.ExitStatus) -> Result[Unit, String])?,
  ] = { val: None, }
  let fiber = Fiber::fork(group, () => {
    defer (match registered.val {
      Some(fin) => scope.remove_finalizer_identity(fin)
      None => ()
    })
    f()
  })
  let finalizer : async (@Concurrent.ExitStatus) -> Result[Unit, String] = _exit => {
    fiber.interrupt_for_finalizer()
    Ok(())
  }
  match scope.add_finalizer("Fiber::fork_in", finalizer) {
    Ok(_) => {
      registered.val = Some(finalizer)
      Ok(fiber)
    }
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
/// Suspend (cancellably) until this `Fiber[A, E]` settles, returning its `@Concurrent.Exit[A, E]`
/// (Effect `Fiber.await` parity; delegates to `Fiber::join`).
pub async fn[A, E] Fiber::wait(
  self : Fiber[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  self.join()
}

///|
/// Cancel this `Fiber[A, E]` and back-pressure (under `@async.protect_from_cancel`) until
/// the coroutine and all of its finalizers have completely settled, returning its final `Exit`.
/// A fiber may interrupt itself: the call then returns an interrupt `Exit` immediately and the
/// fiber unwinds at its next suspension point (waiting for its own termination would
/// deadlock).
pub async fn[A, E] Fiber::interrupt(
  self : Fiber[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  let was_cancelled = @async.is_being_cancelled()
  self.cancel_requested.val = true
  self.task.cancel()
  if !was_cancelled && @async.is_being_cancelled() {
    // Cancelling the fiber cancelled the current coroutine: this is a self-interrupt.
    return @Concurrent.Exit::interrupt(
      fiber_interrupt_reason(self.cancel_reason, "fiber interrupted itself"),
    )
  }
  @async.protect_from_cancel(() => ignore(self.task.wait())) catch {
    _ => ()
  }
  match self.settled.poll() {
    Some(ex) => ex
    None => {
      let ex : @Concurrent.Exit[A, E] = @Concurrent.Exit::interrupt(
        fiber_interrupt_reason(
          self.cancel_reason,
          "fiber interrupted before start",
        ),
      )
      ignore(self.settled.complete(ex))
      run_fiber_settle_hooks(self.on_settle)
      ex
    }
  }
}

///|
/// Scope-finalizer flavour of `interrupt`: request cancellation, then wait for the fiber to
/// settle *cancellably*, so the scope's per-finalizer cleanup timeout can bound a teardown
/// that never finishes (or a fiber that closes its own scope). `interrupt` waits under
/// `protect_from_cancel`, which the timeout cannot break.
async fn[A, E] Fiber::interrupt_for_finalizer(
  self : Fiber[A, E],
) -> Unit noraise {
  self.interrupt_fork()
  ignore(self.settled.wait())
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

///|
/// Return this fiber's process-unique, monotonically increasing id (Effect `fiber.id`).
pub fn[A, E] Fiber::id(self : Fiber[A, E]) -> UInt64 {
  self.id_val
}

///|
/// Like `Fiber::interrupt`, but record `reason` as the interruption reason: a fiber that
/// is torn down by this cancellation settles with `Exit::interrupt(reason)` (Effect
/// `interruptAs`, with a `CancelReason` in place of the interruptor's fiber id).
/// A fiber whose body converts the cancellation into its own `Exit` keeps that exit.
pub async fn[A, E] Fiber::interrupt_as(
  self : Fiber[A, E],
  reason : @Concurrent.CancelReason,
) -> @Concurrent.Exit[A, E] noraise {
  if self.cancel_reason.val is None && !self.settled.is_done() {
    self.cancel_reason.val = Some(reason)
  }
  self.interrupt()
}

///|
/// Cancel every fiber in `fibers` with `reason` (see `Fiber::interrupt_as`) and
/// back-pressure until all of them settle, returning their exits in input order.
pub async fn[A, E] Fiber::interrupt_all_as(
  fibers : ArrayView[Fiber[A, E]],
  reason : @Concurrent.CancelReason,
) -> Array[@Concurrent.Exit[A, E]] noraise {
  for f in fibers {
    if f.cancel_reason.val is None && !f.settled.is_done() {
      f.cancel_reason.val = Some(reason)
    }
    f.interrupt_fork()
  }
  let exits : Array[@Concurrent.Exit[A, E]] = []
  for f in fibers {
    exits.push(f.interrupt())
  }
  exits
}

///|
/// Suspend (cancellably) until every fiber in `fibers` settles, returning their exits in
/// input order without failing. If the waiting fiber is cancelled, the exits of fibers
/// that had not settled yet are reported as `Exit::interrupt(...)`; the awaited fibers
/// themselves are not interrupted.
pub async fn[A, E] Fiber::await_all(
  fibers : ArrayView[Fiber[A, E]],
) -> Array[@Concurrent.Exit[A, E]] noraise {
  let exits : Array[@Concurrent.Exit[A, E]] = []
  for f in fibers {
    exits.push(f.join())
  }
  exits
}

///|
/// Join `fibers` one after another in input order, succeeding with all their values or
/// settling with the first failing fiber's cause without waiting for the remaining ones.
pub async fn[A, E] Fiber::join_all(
  fibers : ArrayView[Fiber[A, E]],
) -> @Concurrent.Exit[Array[A], E] noraise {
  let values : Array[A] = []
  for f in fibers {
    match f.join() {
      ExitSuccess(a) => values.push(a)
      ExitFailure(cause) => return ExitFailure(cause)
    }
  }
  ExitSuccess(values)
}

///|
/// Bind this already running fiber to `scope`: closing the scope interrupts the fiber and
/// waits for its teardown (Effect `Fiber.runIn`). If `scope` is already closed the fiber is
/// asked to cancel and `Err` is returned. The finalizer is unregistered as soon as the
/// fiber settles (immediately when it already has), so a long-lived scope does not grow.
pub fn[A, E] Fiber::run_in(
  self : Fiber[A, E],
  scope : AsyncScope,
) -> Result[Unit, String] {
  let finalizer : async (@Concurrent.ExitStatus) -> Result[Unit, String] = _exit => {
    self.interrupt_for_finalizer()
    Ok(())
  }
  match scope.add_finalizer("Fiber::run_in", finalizer) {
    Ok(_) => {
      // Once the fiber settles its finalizer is dead weight: unregister it so a
      // long-lived scope does not accumulate one entry per bound fiber.
      if self.settled.is_done() {
        scope.remove_finalizer_identity(finalizer)
      } else {
        self.on_settle.push(() => scope.remove_finalizer_identity(finalizer))
      }
      Ok(())
    }
    Err(msg) => {
      self.interrupt_fork()
      Err(msg)
    }
  }
}
