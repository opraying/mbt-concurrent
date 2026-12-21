/// - **Overlay**: higher-order — Effect-aligned `Task[A, E]` error surface, conveniences, collection helpers and memoisation.

///|
fn[E, F] cause_fail_to_die(
  cause : @Concurrent.Cause[E],
  f : (E) -> @Concurrent.Defect,
) -> @Concurrent.Cause[F] {
  let out : Array[@Concurrent.Reason[F]] = []
  for r in cause.reasons {
    match r {
      Fail(e) => out.push(Die(f(e)))
      Die(d) => out.push(Die(d))
      Interrupt(c) => out.push(Interrupt(c))
      Cleanup(cf) => out.push(Cleanup(cf))
    }
  }
  { reasons: out, }
}

///|
fn[E] cause_has_only_failures(cause : @Concurrent.Cause[E]) -> Bool {
  cause.find_fail() is Some(_) &&
  cause.find_die() is None &&
  !cause.has_interrupt()
}

///|
/// Recover from ANY failure of this `Task[A, E]` (typed failure, defect, or an
/// interruption produced by the task itself) by running `f(cause)` with the lossless
/// `@Concurrent.Cause[E]`. The handler is skipped when the calling fiber is itself
/// being cancelled.
pub fn[A, E, F] Task::catch_cause(
  self : Task[A, E],
  f : (@Concurrent.Cause[E]) -> Task[A, F],
) -> Task[A, F] {
  Task(async fn() -> @Concurrent.Exit[A, F] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(cause) =>
        if @async.is_being_cancelled() {
          @Concurrent.Exit::interrupt(
            UserRequested("Task::catch_cause cancelled"),
          )
        } else {
          f(cause).run()
        }
    }
  })
}

///|
/// Recover from failures whose full `@Concurrent.Cause[E]` satisfies `predicate` by running
/// `f(cause)`; every other cause is preserved verbatim (Effect `catchCauseIf` / `catchCauseFilter`).
#alias(catch_cause_filter)
pub fn[A, E] Task::catch_cause_if(
  self : Task[A, E],
  predicate : (@Concurrent.Cause[E]) -> Bool,
  f : (@Concurrent.Cause[E]) -> Task[A, E],
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(cause) =>
        if !@async.is_being_cancelled() && predicate(cause) {
          f(cause).run()
        } else {
          ExitFailure(cause)
        }
    }
  })
}

///|
/// Recover from an unexpected `Defect` by running `f(defect)`. Typed failures and
/// interruptions are preserved verbatim.
pub fn[A, E] Task::catch_defect(
  self : Task[A, E],
  f : (@Concurrent.Defect) -> Task[A, E],
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(cause) =>
        match cause.find_die() {
          Some(defect) =>
            if @async.is_being_cancelled() || cause.has_interrupt() {
              ExitFailure(cause)
            } else {
              f(defect).run()
            }
          None => ExitFailure(cause)
        }
    }
  })
}

///|
/// Recover from typed failures that satisfy `predicate` by running `f(err)`.
/// Non-matching failures, defects, and interruptions are preserved verbatim.
pub fn[A, E] Task::catch_if(
  self : Task[A, E],
  predicate : (E) -> Bool,
  f : (E) -> Task[A, E],
) -> Task[A, E] {
  self.catch_some(e => if predicate(e) { Some(f(e)) } else { None })
}

///|
/// Convert every typed failure into a `Defect` built by `to_defect(err)`, leaving a task
/// whose typed error channel `F` can never be populated.
pub fn[A, E, F] Task::or_die_with(
  self : Task[A, E],
  to_defect : (E) -> @Concurrent.Defect,
) -> Task[A, F] {
  Task(async fn() -> @Concurrent.Exit[A, F] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(a)
      ExitFailure(cause) => ExitFailure(cause_fail_to_die(cause, to_defect))
    }
  })
}

///|
/// Convert every typed failure into a `Defect` whose message is the `Show` rendering of
/// the error (Effect `orDie`).
pub fn[A, E : Show, F] Task::or_die(self : Task[A, E]) -> Task[A, F] {
  self.or_die_with(e => { message: e.to_string(), location: "Task::or_die", })
}

///|
/// Replace a typed failure with the success value `fallback()`.
/// Defects and interruptions are preserved verbatim.
pub fn[A, E, F] Task::or_else_succeed(
  self : Task[A, E],
  fallback : () -> A,
) -> Task[A, F] {
  self.catch_all(_ => Task::succeed(fallback()))
}

///|
/// Transform both channels: successes with `on_success` and typed failures with `on_failure`.
pub fn[A, B, E, F] Task::map_both(
  self : Task[A, E],
  on_failure~ : (E) -> F,
  on_success~ : (A) -> B,
) -> Task[B, F] {
  Task(async fn() -> @Concurrent.Exit[B, F] noraise {
    self.run().map(on_success).map_error(on_failure)
  })
}

///|
/// Fold both channels into a success value: `on_success(a)` or `on_failure(err)`
/// (Effect `match`). Defects and interruptions are preserved verbatim.
pub fn[A, B, E, F] Task::match_(
  self : Task[A, E],
  on_failure~ : (E) -> B,
  on_success~ : (A) -> B,
) -> Task[B, F] {
  Task(async fn() -> @Concurrent.Exit[B, F] noraise {
    match self.run() {
      ExitSuccess(a) => ExitSuccess(on_success(a))
      ExitFailure(cause) =>
        if cause_has_only_failures(cause) && cause.find_fail() is Some(e) {
          ExitSuccess(on_failure(e))
        } else {
          ExitFailure(cause_recast_non_failures(cause))
        }
    }
  })
}

///|
/// Fold the success value or the full lossless `@Concurrent.Cause[E]` (including defects
/// and interruptions) into a success value. The resulting task never fails.
pub fn[A, B, E, F] Task::match_cause(
  self : Task[A, E],
  on_failure~ : (@Concurrent.Cause[E]) -> B,
  on_success~ : (A) -> B,
) -> Task[B, F] {
  Task(async fn() -> @Concurrent.Exit[B, F] noraise {
    let exit = self.run()
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::match_cause cancelled"),
      )
    }
    match exit {
      ExitSuccess(a) => ExitSuccess(on_success(a))
      ExitFailure(cause) => ExitSuccess(on_failure(cause))
    }
  })
}

///|
/// Continue with `on_success(a)` or `on_failure(err)` (Effect `matchEffect`).
/// Defects and interruptions are preserved verbatim without invoking either handler.
pub fn[A, B, E, F] Task::match_async(
  self : Task[A, E],
  on_failure~ : (E) -> Task[B, F],
  on_success~ : (A) -> Task[B, F],
) -> Task[B, F] {
  Task(async fn() -> @Concurrent.Exit[B, F] noraise {
    let exit = self.run()
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::match_async cancelled"),
      )
    }
    match exit {
      ExitSuccess(a) => on_success(a).run()
      ExitFailure(cause) =>
        if cause_has_only_failures(cause) && cause.find_fail() is Some(e) {
          on_failure(e).run()
        } else {
          ExitFailure(cause_recast_non_failures(cause))
        }
    }
  })
}

///|
/// Continue with `on_success(a)` or `on_failure(cause)`, where `cause` is the full lossless
/// `@Concurrent.Cause[E]` (Effect `matchCauseEffect`). Handlers are skipped when the calling
/// fiber is being cancelled.
pub fn[A, B, E, F] Task::match_cause_async(
  self : Task[A, E],
  on_failure~ : (@Concurrent.Cause[E]) -> Task[B, F],
  on_success~ : (A) -> Task[B, F],
) -> Task[B, F] {
  Task(async fn() -> @Concurrent.Exit[B, F] noraise {
    let exit = self.run()
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::match_cause_async cancelled"),
      )
    }
    match exit {
      ExitSuccess(a) => on_success(a).run()
      ExitFailure(cause) => on_failure(cause).run()
    }
  })
}

///|
/// Expose the lossless `@Concurrent.Exit[A, E]` of this task as its success value.
/// The resulting task never fails.
pub fn[A, E, F] Task::exit(
  self : Task[A, E],
) -> Task[@Concurrent.Exit[A, E], F] {
  Task(async fn() -> @Concurrent.Exit[@Concurrent.Exit[A, E], F] noraise {
    ExitSuccess(self.run())
  })
}

///|
/// Discard the success value and any typed failure. Defects and interruptions are
/// preserved verbatim.
pub fn[A, E, F] Task::ignore(self : Task[A, E]) -> Task[Unit, F] {
  Task(async fn() -> @Concurrent.Exit[Unit, F] noraise {
    match self.run() {
      ExitSuccess(_) => ExitSuccess(())
      ExitFailure(cause) =>
        if cause_has_only_failures(cause) {
          ExitSuccess(())
        } else {
          ExitFailure(cause_recast_non_failures(cause))
        }
    }
  })
}

///|
/// Discard the success value and EVERY failure cause, including defects and
/// interruptions produced by the task itself.
pub fn[A, E, F] Task::ignore_cause(self : Task[A, E]) -> Task[Unit, F] {
  Task(async fn() -> @Concurrent.Exit[Unit, F] noraise {
    ignore(self.run())
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::ignore_cause cancelled"),
      )
    }
    ExitSuccess(())
  })
}

///|
/// Re-run this task until it succeeds, yielding to the scheduler between attempts.
/// Typed failures are swallowed; defects and interruptions stop the loop.
pub fn[A, E, F] Task::eventually(self : Task[A, E]) -> Task[A, F] {
  Task(async fn() -> @Concurrent.Exit[A, F] noraise {
    for ;; {
      match self.run() {
        ExitSuccess(a) => return ExitSuccess(a)
        ExitFailure(cause) =>
          if !cause_has_only_failures(cause) {
            return ExitFailure(cause_recast_non_failures(cause))
          }
      }
      if !yield_now() {
        return @Concurrent.Exit::interrupt(
          UserRequested("Task::eventually cancelled"),
        )
      }
    }
  })
}

///|
/// Observe an unexpected `Defect` of this task via `f` without modifying its exit.
pub fn[A, E] Task::tap_defect(
  self : Task[A, E],
  f : (@Concurrent.Defect) -> Unit,
) -> Task[A, E] {
  self.tap_cause(cause => {
    for defect in cause.all_defects() {
      f(defect)
    }
  })
}

///|
/// Observe the failure cause via `f` only when it satisfies `predicate`
/// (Effect `tapCauseIf` / `tapCauseFilter`).
#alias(tap_cause_filter)
pub fn[A, E] Task::tap_cause_if(
  self : Task[A, E],
  predicate : (@Concurrent.Cause[E]) -> Bool,
  f : (@Concurrent.Cause[E]) -> Unit,
) -> Task[A, E] {
  self.tap_cause(cause => if predicate(cause) { f(cause) })
}

///|
/// Replace the success value with `value` (Effect `as`).
pub fn[A, B, E] Task::as_(self : Task[A, E], value : B) -> Task[B, E] {
  self.map(_ => value)
}

///|
/// Discard the success value.
pub fn[A, E] Task::as_void(self : Task[A, E]) -> Task[Unit, E] {
  self.map(_ => ())
}

///|
/// Run this task and then `other`, pairing their success values. With `concurrent=true`
/// both run concurrently with fail-fast sibling cancellation (see `Task::zip_concurrent`).
pub fn[A, B, E] Task::zip(
  self : Task[A, E],
  other : Task[B, E],
  concurrent~ : Bool = false,
) -> Task[(A, B), E] {
  if concurrent {
    self.zip_concurrent(other)
  } else {
    self.flat_map(a => other.map(b => (a, b)))
  }
}

///|
/// Run this task and `other` (sequentially, or concurrently with `concurrent=true`) and
/// combine their success values with `f`.
pub fn[A, B, C, E] Task::zip_with(
  self : Task[A, E],
  other : Task[B, E],
  f : (A, B) -> C,
  concurrent~ : Bool = false,
) -> Task[C, E] {
  self.zip(other, concurrent~).map(pair => f(pair.0, pair.1))
}

///|
/// Run this task only when `condition()` (evaluated at run time) is `true`, yielding
/// `Some(a)`; otherwise succeed with `None` without running it.
pub fn[A, E] Task::when(
  self : Task[A, E],
  condition : () -> Bool,
) -> Task[A?, E] {
  Task(async fn() -> @Concurrent.Exit[A?, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(UserRequested("Task::when cancelled"))
    }
    if condition() {
      self.run().map(a => Some(a))
    } else {
      ExitSuccess(None)
    }
  })
}

///|
/// Keep the success value only when it satisfies `predicate`; otherwise fail with
/// `or_fail(a)`.
pub fn[A, E] Task::filter_or_fail(
  self : Task[A, E],
  predicate : (A) -> Bool,
  or_fail : (A) -> E,
) -> Task[A, E] {
  self.flat_map(a => {
    if predicate(a) {
      Task::succeed(a)
    } else {
      Task::fail(or_fail(a))
    }
  })
}

///|
/// Keep the success value only when it satisfies `predicate`; otherwise continue with
/// `or_else(a)`.
pub fn[A, E] Task::filter_or_else(
  self : Task[A, E],
  predicate : (A) -> Bool,
  or_else : (A) -> Task[A, E],
) -> Task[A, E] {
  self.flat_map(a => if predicate(a) { Task::succeed(a) } else { or_else(a) })
}

///|
/// Run the task produced by this task.
pub fn[A, E] Task::flatten(self : Task[Task[A, E], E]) -> Task[A, E] {
  self.flat_map(inner => inner)
}

///|
/// Lift a `Result[A, E]` into a `Task[A, E]`.
pub fn[A, E] Task::from_result(result : Result[A, E]) -> Task[A, E] {
  match result {
    Ok(a) => Task::succeed(a)
    Err(e) => Task::fail(e)
  }
}

///|
/// Lift an `A?` into a task that fails with `@Concurrent.NoSuchElementError` on `None`.
pub fn[A] Task::from_option(
  option : A?,
) -> Task[A, @Concurrent.NoSuchElementError] {
  match option {
    Some(a) => Task::succeed(a)
    None => Task::fail({ message: "Task::from_option: None", })
  }
}

///|
/// Turn a `@Concurrent.NoSuchElementError` failure into `Success(None)` and a success
/// into `Success(Some(a))`.
pub fn[A, F] Task::catch_no_such_element(
  self : Task[A, @Concurrent.NoSuchElementError],
) -> Task[A?, F] {
  self.map(a => Some(a)).catch_all(_ => Task::succeed(None))
}

///|
/// Run `tasks` one after another and settle with the first success. A typed failure
/// moves on to the next task; the last task's exit is returned verbatim. Defects and
/// interruptions stop the chain. An empty input dies.
pub fn[A, E] Task::first_success_of(
  tasks : ArrayView[Task[A, E]],
) -> Task[A, E] {
  let copied : Array[Task[A, E]] = []
  for t in tasks {
    copied.push(t)
  }
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let n = copied.length()
    if n == 0 {
      return @Concurrent.Exit::die({
        message: "received an empty collection of tasks",
        location: "Task::first_success_of",
      })
    }
    for i in 0..<n {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("Task::first_success_of cancelled"),
        )
      }
      let exit = copied[i].run()
      match exit {
        ExitSuccess(_) => return exit
        ExitFailure(cause) =>
          if i == n - 1 || !cause_has_only_failures(cause) {
            return exit
          }
      }
    }
    @Concurrent.Exit::die({
      message: "unreachable",
      location: "Task::first_success_of",
    })
  })
}

///|
/// Bound execution of this task by `duration` on `clock`. On timeout the task is cancelled,
/// its teardown is awaited, and `or_else()` runs in its place.
pub fn[A, E, D : @Concurrent.ToDuration] Task::timeout_or_else(
  self : Task[A, E],
  duration : D,
  or_else : () -> Task[A, E],
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[A, E] {
  let dur = duration.to_duration()
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let (did_timeout, exit) = run_timeout_exit_flagged(dur, clock, () => {
      self.run()
    })
    if did_timeout && !@async.is_being_cancelled() {
      or_else().run()
    } else {
      exit
    }
  })
}

///|
/// Construct a `Task[Unit, E]` that yields to the scheduler once (Effect `yieldNow` /
/// `yieldNowWith`). `priority` is accepted for Effect parity as a scheduling hint; the
/// `moonbitlang/core/async` scheduler is FIFO, so it does not reorder fibers.
pub fn[E] Task::yield_now(priority? : Int32) -> Task[Unit, E] {
  ignore(priority)
  Task(async fn() -> @Concurrent.Exit[Unit, E] noraise {
    if yield_now() {
      ExitSuccess(())
    } else {
      @Concurrent.Exit::interrupt(UserRequested("Task::yield_now cancelled"))
    }
  })
}

///|
/// Cooperatively yield to the scheduler so other ready fibers can run.
/// Returns `true` after resuming, or `false` if cancelled while yielding.
pub async fn yield_now() -> Bool noraise {
  suspend_preserving_fiber_noraise(() => {
    let r = @async.handle_cancellation(() => @async.pause()) catch { _ => None }
    r is Some(_)
  })
}

///|
async fn[A, B, E, F] collect_exits(
  items : Array[A],
  concurrency : Concurrency,
  f : (A, Int32) -> Task[B, E],
) -> @Concurrent.Exit[Array[@Concurrent.Exit[B, E]], F] noraise {
  for_each_exit(items[:], concurrency, (item, idx) => {
    ExitSuccess(f(item, idx).run())
  })
}

///|
/// Split per-item exits into successes, typed failures and the combined non-failure
/// reasons (defects, interruptions, cleanup failures).
fn[B, E, F] split_exits(
  exits : Array[@Concurrent.Exit[B, E]],
) -> (Array[B], Array[E], @Concurrent.Cause[F]) {
  let passes : Array[B] = []
  let fails : Array[E] = []
  let mut fatal : @Concurrent.Cause[F] = @Concurrent.Cause::empty()
  for exit in exits {
    match exit {
      ExitSuccess(b) => passes.push(b)
      ExitFailure(cause) => {
        for e in cause.all_failures() {
          fails.push(e)
        }
        fatal = fatal.combine(cause_recast_non_failures(cause))
      }
    }
  }
  (passes, fails, fatal)
}

///|
/// Run `f(item, index)` for every item respecting `concurrency` WITHOUT fail-fast, and
/// split the results into `(passes, fails)` in input order. Typed failures never fail the
/// resulting task; a defect or interruption in any item does.
pub fn[A, B, E, F] Task::partition(
  items : ArrayView[A],
  f : (A, Int32) -> Task[B, E],
  concurrency~ : Concurrency = Unbounded,
) -> Task[(Array[B], Array[E]), F] {
  let copied : Array[A] = items.to_owned()
  Task(async fn() -> @Concurrent.Exit[(Array[B], Array[E]), F] noraise {
    match collect_exits(copied, concurrency, f) {
      ExitFailure(cause) => ExitFailure(cause)
      ExitSuccess(exits) => {
        let (passes, fails, fatal) = split_exits(exits)
        if fatal.is_empty() {
          ExitSuccess((passes, fails))
        } else {
          ExitFailure(fatal)
        }
      }
    }
  })
}

///|
/// Run `f(item, index)` for EVERY item respecting `concurrency` and accumulate all typed
/// failures: succeeds with every result in input order, or fails with the non-empty array
/// of all errors (successes are discarded). Defects and interruptions are preserved.
pub fn[A, B, E] Task::validate(
  items : ArrayView[A],
  f : (A, Int32) -> Task[B, E],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Array[B], Array[E]] {
  let copied : Array[A] = items.to_owned()
  Task(async fn() -> @Concurrent.Exit[Array[B], Array[E]] noraise {
    match collect_exits(copied, concurrency, f) {
      ExitFailure(cause) => ExitFailure(cause)
      ExitSuccess(exits) => {
        let (passes, fails, fatal) = split_exits(exits)
        if !fatal.is_empty() {
          ExitFailure(fatal)
        } else if fails.is_empty() {
          ExitSuccess(passes)
        } else {
          @Concurrent.Exit::fail(fails)
        }
      }
    }
  })
}

///|
/// Run every task respecting `concurrency` WITHOUT fail-fast and collect each typed
/// result as `Result[A, E]` in input order (Effect `all` with `mode: "result"`).
/// Defects and interruptions still fail the resulting task.
pub fn[A, E, F] Task::all_result(
  tasks : ArrayView[Task[A, E]],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Array[Result[A, E]], F] {
  let copied : Array[Task[A, E]] = tasks.to_owned()
  Task(async fn() -> @Concurrent.Exit[Array[Result[A, E]], F] noraise {
    match collect_exits(copied, concurrency, (t, _) => t) {
      ExitFailure(cause) => ExitFailure(cause)
      ExitSuccess(exits) => {
        let out : Array[Result[A, E]] = []
        let mut fatal : @Concurrent.Cause[F] = @Concurrent.Cause::empty()
        for exit in exits {
          match exit {
            ExitSuccess(a) => out.push(Ok(a))
            ExitFailure(cause) =>
              if cause_has_only_failures(cause) && cause.find_fail() is Some(e) {
                out.push(Err(e))
              } else {
                fatal = fatal.combine(cause_recast_non_failures(cause))
              }
          }
        }
        if fatal.is_empty() {
          ExitSuccess(out)
        } else {
          ExitFailure(fatal)
        }
      }
    }
  })
}

///|
/// Run every task respecting `concurrency` with fail-fast sibling cancellation, discarding
/// the success values (Effect `all` with `discard: true`).
pub fn[A, E] Task::all_discard(
  tasks : ArrayView[Task[A, E]],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Unit, E] {
  Task::all(tasks, concurrency~).as_void()
}

///|
/// Run `f(item, index)` for every item respecting `concurrency` with fail-fast sibling
/// cancellation, discarding the results (Effect `forEach` with `discard: true`).
pub fn[A, B, E] Task::for_each_discard(
  items : ArrayView[A],
  f : (A, Int32) -> Task[B, E],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Unit, E] {
  Task::for_each(items, f, concurrency~).as_void()
}

///|
/// Keep the items for which `predicate(item, index)` succeeds with `true` (or `false` when
/// `negate=true`), evaluating predicates respecting `concurrency` with fail-fast and
/// preserving input order.
pub fn[A, E] Task::filter(
  items : ArrayView[A],
  predicate : (A, Int32) -> Task[Bool, E],
  concurrency~ : Concurrency = Unbounded,
  negate~ : Bool = false,
) -> Task[Array[A], E] {
  let copied : Array[A] = items.to_owned()
  Task::for_each(copied[:], predicate, concurrency~).map(flags => {
    let out : Array[A] = []
    for i in 0..<copied.length() {
      if flags[i] != negate {
        out.push(copied[i])
      }
    }
    out
  })
}

///|
/// Return the first item for which `predicate(item, index)` succeeds with `true`,
/// evaluating sequentially and short-circuiting on the first match or failure.
pub fn[A, E] Task::find_first(
  items : ArrayView[A],
  predicate : (A, Int32) -> Task[Bool, E],
) -> Task[A?, E] {
  let copied : Array[A] = items.to_owned()
  Task(async fn() -> @Concurrent.Exit[A?, E] noraise {
    for i in 0..<copied.length() {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("Task::find_first cancelled"),
        )
      }
      match predicate(copied[i], i).run() {
        ExitSuccess(true) => return ExitSuccess(Some(copied[i]))
        ExitSuccess(false) => ()
        ExitFailure(cause) => return ExitFailure(cause)
      }
    }
    ExitSuccess(None)
  })
}

///|
/// Fold `items` from left to right with the effectful step `f(acc, item, index)`,
/// stopping at the first failure. An empty input succeeds with `zero`.
pub fn[A, Z, E] Task::reduce(
  items : ArrayView[A],
  zero : Z,
  f : (Z, A, Int32) -> Task[Z, E],
) -> Task[Z, E] {
  let copied : Array[A] = items.to_owned()
  Task(async fn() -> @Concurrent.Exit[Z, E] noraise {
    let mut acc = zero
    for i in 0..<copied.length() {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("Task::reduce cancelled"),
        )
      }
      match f(acc, copied[i], i).run() {
        ExitSuccess(next) => acc = next
        ExitFailure(cause) => return ExitFailure(cause)
      }
    }
    ExitSuccess(acc)
  })
}

///|
priv struct CachedState[A, E] {
  mut exit : @Concurrent.Exit[A, E]?
  mut expires_at : Int64?
  mut generation : UInt64
  mut invalidation_epoch : UInt64
  mut settled_generation : UInt64
  mut settled_exit : @Concurrent.Exit[A, E]?
  mut in_flight : Deferred[Unit, Unit]?
}

///|
fn[A, E] make_cached(
  task : Task[A, E],
  ttl : @Concurrent.Duration,
  clock : AsyncClock,
) -> (Task[A, E], () -> Unit) {
  let state : CachedState[A, E] = {
    exit: None,
    expires_at: None,
    generation: 0UL,
    invalidation_epoch: 0UL,
    settled_generation: 0UL,
    settled_exit: None,
    in_flight: None,
  }
  let cached : Task[A, E] = Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("cached task cancelled"),
        )
      }
      match state.exit {
        Some(exit) =>
          match state.expires_at {
            None => return exit
            Some(deadline) =>
              if clock.now_ms() < deadline {
                return exit
              } else {
                state.exit = None
              }
          }
        None => ()
      }
      match state.in_flight {
        Some(signal) => {
          // Another fiber is computing: wait for it, then share its exit.
          let joined = state.generation
          ignore(signal.wait())
          if @async.is_being_cancelled() {
            return @Concurrent.Exit::interrupt(
              UserRequested("cached task wait cancelled"),
            )
          }
          if state.settled_generation == joined &&
            state.settled_exit is Some(exit) {
            return exit
          }
        }
        None => {
          let signal : Deferred[Unit, Unit] = Deferred::new()
          state.generation = state.generation + 1UL
          let my_gen = state.generation
          let my_epoch = state.invalidation_epoch
          state.in_flight = Some(signal)
          let exit = task.run()
          let still_current = state.generation == my_gen &&
            state.invalidation_epoch == my_epoch
          if still_current {
            state.in_flight = None
          }
          let is_interrupted = @async.is_being_cancelled() ||
            (match exit {
              ExitFailure(cause) => cause.has_interrupt()
              ExitSuccess(_) => false
            })
          if is_interrupted {
            // Interruption is abandonment: never cache it and wake waiters to retry.
            ignore(signal.succeed(()))
            return exit
          }
          if still_current {
            state.settled_generation = my_gen
            state.settled_exit = Some(exit)
            match ttl {
              Infinity => {
                state.exit = Some(exit)
                state.expires_at = None
              }
              Finite(_) =>
                match ttl.to_millis() {
                  Some(ms) if ms > 0L => {
                    state.exit = Some(exit)
                    state.expires_at = Some(clock.now_ms() + ms)
                  }
                  _ => state.exit = None
                }
            }
          }
          ignore(signal.succeed(()))
          return exit
        }
      }
    }
  })
  (
    cached,
    () => {
      state.invalidation_epoch = state.invalidation_epoch + 1UL
      state.exit = None
      state.in_flight = None
    },
  )
}

///|
/// Return a memoised version of this task: the first run computes and caches the
/// `Exit` (success OR typed failure/defect), every later run returns it without
/// re-running, and concurrent first runs share a single computation. Interrupted
/// runs are never cached.
pub fn[A, E] Task::cached(self : Task[A, E]) -> Task[A, E] {
  make_cached(self, @Concurrent.Duration::infinity(), AsyncClock::live()).0
}

///|
/// Like `Task::cached`, but the cached `Exit` expires `time_to_live` after it was computed
/// (measured on `clock`); the next run after expiry recomputes it.
pub fn[A, E, D : @Concurrent.ToDuration] Task::cached_with_ttl(
  self : Task[A, E],
  time_to_live : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[A, E] {
  make_cached(self, time_to_live.to_duration(), clock).0
}

///|
/// Like `Task::cached_with_ttl`, additionally returning an `invalidate` function that
/// drops the cached `Exit` (and detaches any in-flight run) so the next run recomputes it.
pub fn[A, E, D : @Concurrent.ToDuration] Task::cached_invalidate_with_ttl(
  self : Task[A, E],
  time_to_live : D,
  clock~ : AsyncClock = AsyncClock::live(),
) -> (Task[A, E], () -> Unit) {
  make_cached(self, time_to_live.to_duration(), clock)
}

///|
/// Return a task that runs `self` at most once across all invocations: the first
/// non-cancelled run executes `self` and returns its exit (discarding any success value),
/// while every subsequent invocation succeeds immediately with `()`. Concurrent callers
/// share the single execution without duplicating side effects.
pub fn[A, E] Task::once(self : Task[A, E]) -> Task[Unit, E] {
  let done : Ref[Bool] = { val: false, }
  let in_flight : Ref[Deferred[Unit, Unit]?] = { val: None, }
  Task(async fn() -> @Concurrent.Exit[Unit, E] noraise {
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("Task::once cancelled"),
        )
      }
      if done.val {
        return ExitSuccess(())
      }
      match in_flight.val {
        Some(signal) => {
          ignore(signal.wait())
          if @async.is_being_cancelled() {
            return @Concurrent.Exit::interrupt(
              UserRequested("Task::once wait cancelled"),
            )
          }
        }
        None => {
          let signal : Deferred[Unit, Unit] = Deferred::new()
          in_flight.val = Some(signal)
          let exit = self.run()
          in_flight.val = None
          let interrupted = @async.is_being_cancelled() ||
            (match exit {
              ExitFailure(cause) => cause.has_interrupt()
              ExitSuccess(_) => false
            })
          if !interrupted {
            done.val = true
          }
          ignore(signal.succeed(()))
          return exit.map(_ => ())
        }
      }
    }
  })
}

///|
/// Construct a `Task[A?, E]` that succeeds immediately with `Some(value)` (Effect `succeedSome`).
pub fn[A, E] Task::succeed_some(value : A) -> Task[A?, E] {
  Task::succeed(Some(value))
}

///|
/// Construct a `Task[A?, E]` that succeeds immediately with `None` (Effect `succeedNone`).
pub fn[A, E] Task::succeed_none() -> Task[A?, E] {
  Task::succeed(None)
}

///|
/// Wrap the success value of this task in `Some` (Effect `asSome`).
pub fn[A, E] Task::as_some(self : Task[A, E]) -> Task[A?, E] {
  self.map(a => Some(a))
}

///|
/// Lazily evaluate `f()` on each run and fail with its result (Effect `failSync`).
pub fn[A, E] Task::fail_sync(f : () -> E) -> Task[A, E] {
  Task::suspend(() => Task::fail(f()))
}

///|
/// Lazily evaluate `f()` on each run and fail with its lossless `Cause[E]` (Effect `failCauseSync`).
pub fn[A, E] Task::fail_cause_sync(
  f : () -> @Concurrent.Cause[E],
) -> Task[A, E] {
  Task::suspend(() => Task::fail_cause(f()))
}

///|
/// Return `true` on success and `false` on typed failure (Effect `isSuccess`).
/// Defects and interruptions are preserved verbatim.
pub fn[A, E, F] Task::is_success(self : Task[A, E]) -> Task[Bool, F] {
  self.match_(on_failure=_ => false, on_success=_ => true)
}

///|
/// Return `true` on typed failure and `false` on success (Effect `isFailure`).
/// Defects and interruptions are preserved verbatim.
pub fn[A, E, F] Task::is_failure(self : Task[A, E]) -> Task[Bool, F] {
  self.match_(on_failure=_ => true, on_success=_ => false)
}

///|
/// Lift `Task[A, E]?` into `Task[A?, E]` (Effect `transposeOption`): `None` succeeds with
/// `None`, while `Some(task)` runs `task` and wraps its success in `Some`.
pub fn[A, E] Task::transpose_option(opt : Task[A, E]?) -> Task[A?, E] {
  match opt {
    Some(task) => task.map(a => Some(a))
    None => Task::succeed(None)
  }
}

///|
/// Filter and transform `items` synchronously into a `Task[Array[B], E]` (Effect `filterMap`),
/// keeping every `Some(b)` in input order.
pub fn[A, B, E] Task::filter_map(
  items : ArrayView[A],
  f : (A, Int32) -> B?,
) -> Task[Array[B], E] {
  let copied : Array[A] = items.to_owned()
  Task::sync(() => {
    let out : Array[B] = []
    for i in 0..<copied.length() {
      match f(copied[i], i) {
        Some(b) => out.push(b)
        None => ()
      }
    }
    out
  })
}

///|
/// Filter and transform `items` effectfully respecting `concurrency` with fail-fast
/// cancellation, keeping every `Some(b)` in input order (Effect `filterMapEffect`).
pub fn[A, B, E] Task::filter_map_async(
  items : ArrayView[A],
  f : (A, Int32) -> Task[B?, E],
  concurrency~ : Concurrency = Unbounded,
) -> Task[Array[B], E] {
  Task::for_each(items, f, concurrency~).map(opts => {
    let out : Array[B] = []
    for opt in opts {
      if opt is Some(b) {
        out.push(b)
      }
    }
    out
  })
}

///|
/// Transform the success value with `f`; if `f(a)` returns `None`, fail with `or_fail(a)`
/// (Effect `filterMapOrFail`).
pub fn[A, B, E] Task::filter_map_or_fail(
  self : Task[A, E],
  f : (A) -> B?,
  or_fail : (A) -> E,
) -> Task[B, E] {
  self.flat_map(a => {
    match f(a) {
      Some(b) => Task::succeed(b)
      None => Task::fail(or_fail(a))
    }
  })
}

///|
/// Transform the success value with `f`; if `f(a)` returns `None`, continue with
/// `or_else(a)` (Effect `filterMapOrElse`).
pub fn[A, B, E] Task::filter_map_or_else(
  self : Task[A, E],
  f : (A) -> B?,
  or_else : (A) -> Task[B, E],
) -> Task[B, E] {
  self.flat_map(a => {
    match f(a) {
      Some(b) => Task::succeed(b)
      None => or_else(a)
    }
  })
}

///|
/// Evaluate `f(item, index)` sequentially across `items` and return the first `Some(b)`,
/// short-circuiting on the first match or failure (Effect `findFirstFilter`).
pub fn[A, B, E] Task::find_first_filter(
  items : ArrayView[A],
  f : (A, Int32) -> Task[B?, E],
) -> Task[B?, E] {
  let copied : Array[A] = items.to_owned()
  Task(async fn() -> @Concurrent.Exit[B?, E] noraise {
    for i in 0..<copied.length() {
      if @async.is_being_cancelled() {
        return @Concurrent.Exit::interrupt(
          UserRequested("Task::find_first_filter cancelled"),
        )
      }
      match f(copied[i], i).run() {
        ExitSuccess(Some(b)) => return ExitSuccess(Some(b))
        ExitSuccess(None) => ()
        ExitFailure(cause) => return ExitFailure(cause)
      }
    }
    ExitSuccess(None)
  })
}

///|
/// Execute a synchronous raising function `f`, converting raised errors via `on_error`
/// into the typed failure channel of `Task[A, E]` (Effect `Effect.try` parity).
pub fn[A, E, Err : Error] Task::try_sync(
  f : () -> A raise Err,
  on_error : (Err) -> E,
) -> Task[A, E] {
  Task(fn() {
    @Concurrent.Exit::succeed(f()) catch {
      err => @Concurrent.Exit::fail(on_error(err))
    }
  })
}

///|
/// Extract the first element from a task yielding an `Array[A]`, failing with
/// `on_empty()` when the array is empty (Effect `Effect.head` parity).
pub fn[A, E] Task::head(
  self : Task[Array[A], E],
  on_empty : () -> E,
) -> Task[A, E] {
  self.flat_map(items => {
    if items.is_empty() {
      Task::fail(on_empty())
    } else {
      Task::succeed(items[0])
    }
  })
}

///|
/// Decision returned by a schedule step callback in `Task::schedule_from`.
#derive(Eq, @debug.Debug)
pub(all) enum ScheduleStep[B] {
  /// Sleep `delay` on `clock` (when > 0), run the task, and feed its success value to the next step.
  Continue(@Concurrent.Duration, B)
  /// Stop repeating and settle with the final schedule output `B`.
  Done(B)
}

///|
/// Run `self` repeatedly according to a stateful schedule step callback `step`,
/// initialized with `initial` before the first execution (Effect `Effect.scheduleFrom` parity).
pub fn[A, B, E] Task::schedule_from(
  self : Task[A, E],
  initial : A,
  step : (A) -> ScheduleStep[B],
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[B, E] {
  Task(async fn() -> @Concurrent.Exit[B, E] noraise {
    let mut input = initial
    for ;; {
      match step(input) {
        Done(out) => return @Concurrent.Exit::succeed(out)
        Continue(delay, _interim) => {
          // A zero (or negative) delay still yields, so a schedule of immediate
          // recurrences over a synchronous task cannot starve the scheduler.
          let resumed = if delay.is_zero() || delay.is_negative() {
            yield_now()
          } else {
            clock.sleep(delay)
          }
          if !resumed {
            return @Concurrent.Exit::interrupt(
              UserRequested("Task::schedule_from cancelled"),
            )
          }
          match self.run() {
            ExitSuccess(a) => input = a
            ExitFailure(cause) => return ExitFailure(cause)
          }
        }
      }
    }
  })
}

///|
/// Update `metric` after each execution of `self` using `extract(exit)`, preserving
/// the exit unchanged (Effect `Effect.track` parity).
pub fn[A, E, In] Task::track(
  self : Task[A, E],
  metric : @Observe.MetricRecorder[In],
  extract : (@Concurrent.Exit[A, E]) -> In,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let exit = self.run()
    metric.record(extract(exit))
    exit
  })
}

///|
/// Update `metric` whenever `self` succeeds using `extract(value)`, preserving
/// the exit unchanged (Effect `Effect.trackSuccesses` parity).
pub fn[A, E, In] Task::track_successes(
  self : Task[A, E],
  metric : @Observe.MetricRecorder[In],
  extract : (A) -> In,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let exit = self.run()
    if exit is ExitSuccess(a) {
      metric.record(extract(a))
    }
    exit
  })
}

///|
/// Update `metric` for every typed domain error whenever `self` fails with expected
/// error(s), preserving the exit unchanged (Effect `Effect.trackErrors` parity).
pub fn[A, E, In] Task::track_errors(
  self : Task[A, E],
  metric : @Observe.MetricRecorder[In],
  extract : (E) -> In,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let exit = self.run()
    if exit is ExitFailure(cause) {
      for err in cause.all_failures() {
        metric.record(extract(err))
      }
    }
    exit
  })
}

///|
/// Update `metric` for every unexpected `@Concurrent.Defect` whenever `self` fails
/// with defect(s), preserving the exit unchanged (Effect `Effect.trackDefects` parity).
pub fn[A, E, In] Task::track_defects(
  self : Task[A, E],
  metric : @Observe.MetricRecorder[In],
  extract : (@Concurrent.Defect) -> In,
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let exit = self.run()
    if exit is ExitFailure(cause) {
      for defect in cause.all_defects() {
        metric.record(extract(defect))
      }
    }
    exit
  })
}

///|
/// Measure the elapsed execution duration of `self` on `clock` and record it into
/// `metric` upon completion, preserving the exit unchanged (Effect `Effect.trackDuration` parity).
pub fn[A, E] Task::track_duration(
  self : Task[A, E],
  metric : @Observe.MetricRecorder[@Concurrent.Duration],
  clock~ : AsyncClock = AsyncClock::live(),
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let start = clock.now_ms()
    let exit = self.run()
    let elapsed = clock.now_ms() - start
    let dur = if elapsed <= 0L {
      @Concurrent.Duration::zero()
    } else {
      @Concurrent.Duration::millis(elapsed)
    }
    metric.record(dur)
    exit
  })
}

///|
/// Construct a `Task[Unit, E]` that immediately succeeds with `()`
/// (Effect `Effect.void` parity).
pub fn[E] Task::void_() -> Task[Unit, E] {
  Task::succeed(())
}

///|
/// Construct a `Task[Env, E]` that succeeds with the provided runtime `env`
/// (Effect `Effect.context` direct-style parity).
pub fn[E] Task::context(env : Env) -> Task[Env, E] {
  Task::succeed(env)
}

///|
/// Derive and run a `Task[A, E]` lazily from `env` (Effect `Effect.contextWith` parity).
pub fn[A, E] Task::context_with(
  env : Env,
  f : (Env) -> Task[A, E],
) -> Task[A, E] {
  Task::suspend(() => f(env))
}

///|
/// Provide `env` to an environment-dependent task builder `build`
/// (Effect `Effect.provideContext` parity).
pub fn[A, E] Task::provide_context(
  env : Env,
  build : (Env) -> Task[A, E],
) -> Task[A, E] {
  Task::suspend(() => build(env))
}

///|
/// Run an environment-dependent task builder `build` with `env` as its complete runtime
/// environment (Effect `Effect.setContext` parity).
pub fn[A, E] Task::set_context(
  env : Env,
  build : (Env) -> Task[A, E],
) -> Task[A, E] {
  Task::suspend(() => build(env))
}

///|
/// Transform `env` via `transform` and run `build` with the updated environment
/// (Effect `Effect.updateContext` parity).
pub fn[A, E] Task::update_context(
  env : Env,
  transform : (Env) -> Env,
  build : (Env) -> Task[A, E],
) -> Task[A, E] {
  Task::suspend(() => build(transform(env)))
}

///|
/// Construct a `Task[AsyncScope, E]` yielding `scope` (Effect `Effect.scope` parity).
pub fn[E] Task::scope(scope : AsyncScope) -> Task[AsyncScope, E] {
  Task::succeed(scope)
}

///|
/// Run an environment-dependent task builder `build` with tracer timing enabled or disabled
/// on `env` (Effect `Effect.withTracerTiming` parity).
pub fn[A, E] Task::with_tracer_timing(
  env : Env,
  enabled : Bool,
  build : (Env) -> Task[A, E],
) -> Task[A, E] {
  Task::suspend(() => build(env.with_tracer_timing(enabled)))
}

///|
/// Attach log `annotations` onto `env_ref` for the lifetime of `scope`, restoring the
/// previous `Env` when `scope` closes (Effect `Effect.annotateLogsScoped` parity).
/// Fails with a diagnostic message if `scope` is already closed.
pub fn Task::annotate_logs_scoped(
  scope : AsyncScope,
  env_ref : Ref[Env],
  annotations : ArrayView[(String, String)],
) -> Task[Unit, String] {
  let copied : Array[(String, String)] = []
  for pair in annotations {
    copied.push(pair)
  }
  Task(fn() {
    if scope.is_closed() {
      return @Concurrent.Exit::fail(
        "cannot annotate logs: async scope already closed",
      )
    }
    let prev = env_ref.val
    let prior = prev.snapshot_log_annotations(copied[:])
    env_ref.val = prev.annotate_logs(copied[:])
    match
      scope.add_finalizer("annotate_logs_scoped", _status => {
        env_ref.val = env_ref.val.restore_log_annotations(prior[:])
        Ok(())
      }) {
      Ok(_) => @Concurrent.Exit::succeed(())
      Err(msg) => {
        env_ref.val = env_ref.val.restore_log_annotations(prior[:])
        @Concurrent.Exit::fail(msg)
      }
    }
  })
}

///|
/// Return the active fiber's id, or `0UL` when running outside a forked `Fiber`
/// (Effect `Effect.fiber` parity).
pub fn[E] Task::fiber() -> Task[UInt64, E] {
  Task(fn() {
    let id = match Fiber::get_current() {
      Some(fid) => fid
      None => 0UL
    }
    @Concurrent.Exit::succeed(id)
  })
}

///|
/// Run `f(fiber_id)` with the currently active fiber's id (`0UL` when running outside
/// a forked `Fiber`, pushing/popping `0UL` around the execution when no fiber is active)
/// (Effect `Effect.withFiber` parity).
pub fn[A, E] Task::with_fiber(f : (UInt64) -> Task[A, E]) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    match Fiber::get_current() {
      Some(fid) => f(fid).run()
      None => {
        let prev = current_fiber_id.val
        current_fiber_id.val = Some(0UL)
        defer {
          current_fiber_id.val = prev
        }
        f(0UL).run()
      }
    }
  })
}

///|
/// Synchronously derive a success value from the currently active fiber's id (`0UL`
/// when running outside a forked `Fiber`) (Effect `Effect.withFiberSucceed` parity).
pub fn[A, E] Task::with_fiber_succeed(f : (UInt64) -> A) -> Task[A, E] {
  Task(fn() {
    let id = match Fiber::get_current() {
      Some(fid) => fid
      None => 0UL
    }
    @Concurrent.Exit::succeed(f(id))
  })
}

///|
/// Execute `f(group)` inside a fresh structured `@async.TaskGroup`, awaiting every
/// child fiber spawned into `group` before settling with `f(group)`'s exit
/// (Effect `Effect.awaitAllChildren` parity).
pub fn[A, E] Task::await_all_children(
  f : (@async.TaskGroup) -> Task[A, E],
) -> Task[A, E] {
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    if @async.is_being_cancelled() {
      return @Concurrent.Exit::interrupt(
        UserRequested("Task::await_all_children cancelled before start"),
      )
    }
    let out : Ref[@Concurrent.Exit[A, E]?] = { val: None, }
    let completed = @async.handle_cancellation(() => {
      @async.with_task_group(group => out.val = Some(f(group).run()))
    }) catch {
      err =>
        return @Concurrent.Exit::die({
          message: "Task::await_all_children raised: \{@debug.to_string(err)}",
          location: "Task::await_all_children",
        })
    }
    match (completed, out.val) {
      (Some(_), Some(ex)) => ex
      (None, _) =>
        @Concurrent.Exit::interrupt(
          UserRequested("Task::await_all_children cancelled"),
        )
      (Some(_), None) =>
        @Concurrent.Exit::die({
          message: "Task::await_all_children finished without exit",
          location: "Task::await_all_children",
        })
    }
  })
}

///|
/// Provide `env` to an environment-dependent task builder `f`
/// (Effect `Effect.provide` parity).
pub fn[A, E] Task::provide(f : (Env) -> Task[A, E], env : Env) -> Task[A, E] {
  Task::suspend(() => f(env))
}

///|
/// Run `acquire` to obtain a service `T`, install it under `key` on `base_env`
/// (defaulting to `Env::live()`), and run `use_env` with the updated `Env`
/// (Effect `Effect.provideServiceEffect` parity).
pub fn[A, T, E] Task::provide_service_effect(
  acquire : Task[T, E],
  key : EnvRef[T],
  use_env : (Env) -> Task[A, E],
  base_env? : Env,
) -> Task[A, E] {
  acquire.flat_map(service => {
    let env = match base_env {
      Some(e) => e
      None => Env::live()
    }
    use_env(env.with_ref(key, service))
  })
}

///|
/// Low-level exit finalizer primitive supporting either uninterruptible cleanup
/// (`interruptible=false`, default) or interruptible cleanup (`interruptible=true`)
/// (Effect `Effect.onExitPrimitive` parity).
pub fn[A, E] Task::on_exit_primitive(
  self : Task[A, E],
  finalizer : async (@Concurrent.Exit[A, E]) -> Unit,
  interruptible? : Bool,
) -> Task[A, E] {
  let is_interruptible = match interruptible {
    Some(b) => b
    None => false
  }
  Task(async fn() -> @Concurrent.Exit[A, E] noraise {
    let exit = self.run()
    let mut fin_err : String? = None
    let mut fin_interrupted = false
    if is_interruptible {
      match
        (@async.handle_cancellation(() => finalizer(exit)) catch {
          err => {
            fin_err = Some(@debug.to_string(err))
            Some(())
          }
        }) {
        Some(_) => if @async.is_being_cancelled() { fin_interrupted = true }
        None => fin_interrupted = true
      }
    } else {
      @async.protect_from_cancel(() => finalizer(exit)) catch {
        err => fin_err = Some(@debug.to_string(err))
      }
    }
    if fin_interrupted {
      let reason = @Concurrent.CancelReason::UserRequested(
        "Task::on_exit_primitive finalizer interrupted",
      )
      match exit {
        ExitSuccess(_) => ExitFailure(@Concurrent.Cause::interrupt(reason))
        ExitFailure(cause) =>
          ExitFailure(cause.append_reason(Interrupt(reason)))
      }
    } else {
      match fin_err {
        None => exit
        Some(msg) => {
          let cf : @Concurrent.CleanupFailure = {
            resource: "Task::on_exit_primitive",
            message: msg,
            timed_out: false,
          }
          match exit {
            ExitSuccess(_) => ExitFailure(@Concurrent.Cause::cleanup(cf))
            ExitFailure(cause) => ExitFailure(cause.append_reason(Cleanup(cf)))
          }
        }
      }
    }
  })
}

///|
/// Transform the success value of this task with `f` (Effect `Effect.mapEager` parity).
pub fn[A, B, E] Task::map_eager(self : Task[A, E], f : (A) -> B) -> Task[B, E] {
  self.map(f)
}

///|
/// Transform the typed domain error of this task with `f`
/// (Effect `Effect.mapErrorEager` parity).
pub fn[A, E, F] Task::map_error_eager(
  self : Task[A, E],
  f : (E) -> F,
) -> Task[A, F] {
  self.map_error(f)
}

///|
/// Transform both channels of this task using `on_failure` and `on_success`
/// (Effect `Effect.mapBothEager` parity).
pub fn[A, B, E, F] Task::map_both_eager(
  self : Task[A, E],
  on_failure~ : (E) -> F,
  on_success~ : (A) -> B,
) -> Task[B, F] {
  self.map_both(on_failure~, on_success~)
}

///|
/// Sequentially chain this task with `f` (Effect `Effect.flatMapEager` parity).
pub fn[A, B, E] Task::flat_map_eager(
  self : Task[A, E],
  f : (A) -> Task[B, E],
) -> Task[B, E] {
  self.flat_map(f)
}

///|
/// Recover from a typed domain failure using `f` (Effect `Effect.catchEager` parity).
pub fn[A, E, F] Task::catch_eager(
  self : Task[A, E],
  f : (E) -> Task[A, F],
) -> Task[A, F] {
  self.catch_all(f)
}

///|
/// Fold both success and typed failure channels into a value
/// (Effect `Effect.matchEager` parity).
pub fn[A, B, E, F] Task::match_eager(
  self : Task[A, E],
  on_failure~ : (E) -> B,
  on_success~ : (A) -> B,
) -> Task[B, F] {
  self.match_(on_failure~, on_success~)
}

///|
/// Fold the success value or full `@Concurrent.Cause[E]` into a value
/// (Effect `Effect.matchCauseEager` parity).
pub fn[A, B, E, F] Task::match_cause_eager(
  self : Task[A, E],
  on_failure~ : (@Concurrent.Cause[E]) -> B,
  on_success~ : (A) -> B,
) -> Task[B, F] {
  self.match_cause(on_failure~, on_success~)
}

///|
/// Continue with `on_success(a)` or `on_failure(cause)` using full `@Concurrent.Cause[E]`
/// (Effect `Effect.matchCauseEffectEager` parity).
pub fn[A, B, E, F] Task::match_cause_effect_eager(
  self : Task[A, E],
  on_failure~ : (@Concurrent.Cause[E]) -> Task[B, F],
  on_success~ : (A) -> Task[B, F],
) -> Task[B, F] {
  self.match_cause_async(on_failure~, on_success~)
}
