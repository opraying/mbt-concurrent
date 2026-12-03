/// - **Overlay**: higher-order — Multi-provider fallback `ExecutionPlan[A, E]` with per-step retry policy, schedule/layer integration, lifecycle events, and lossless combined `Cause[E]`.

///|
/// Lifecycle telemetry event emitted during `ExecutionPlan` execution.
#derive(Eq, @debug.Debug)
pub(all) enum PlanEvent[E] {
  AttemptStart(step~ : String, step_index~ : Int32, attempt~ : Int32)
  AttemptSuccess(
    step~ : String,
    step_index~ : Int32,
    attempt~ : Int32,
    duration_ms~ : Int64,
  )
  AttemptFailure(
    step~ : String,
    step_index~ : Int32,
    attempt~ : Int32,
    duration_ms~ : Int64,
    cause~ : @Concurrent.Cause[E],
  )
}

///|
pub impl[E : @debug.Debug] Show for PlanEvent[E] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PlanEvent with Show::{output}

///|
/// Per-attempt metadata tracking both global attempt count across the whole plan
/// and per-step attempt count within the active step (Effect `ExecutionPlan.Metadata` parity).
#derive(Eq, @debug.Debug)
pub(all) struct PlanMetadata {
  step_name : String
  step_index : Int32
  attempt : Int32
  step_attempt : Int32
}

///|
pub impl Show for PlanMetadata with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PlanMetadata with Show::{output}

///|
/// Rich attempt lifecycle event carrying `PlanMetadata` (global `attempt` + per-step
/// `step_attempt` + `step_index`) emitted by reusable `with_execution_plan` runners.
#derive(Eq, @debug.Debug)
pub(all) enum PlanAttemptEvent[E] {
  Start(meta~ : PlanMetadata)
  Success(meta~ : PlanMetadata, duration_ms~ : Int64)
  Failure(
    meta~ : PlanMetadata,
    duration_ms~ : Int64,
    cause~ : @Concurrent.Cause[E],
  )
}

///|
pub impl[E : @debug.Debug] Show for PlanAttemptEvent[E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PlanAttemptEvent with Show::{output}

///|
/// Single provider/attempt stage in an `ExecutionPlan[A, E]`.
pub struct PlanStep[A, E] {
  name : String
  max_attempts : Int32
  backoff_ms : Int64
  while_error : (E) -> Bool
  action : async () -> @Concurrent.Outcome[A, E]
  priv make_retry_driver : (() -> (Int64, E) -> Int64?)?
  priv schedule_attempts : Int32?
  priv layer : @Layer.Layer[E]?
  priv ctx_action : (async (@Layer.Context) -> @Concurrent.Outcome[A, E])?
}

///|
/// Construct a `PlanStep[A, E]` with configurable attempts, backoff delay, and retry predicate.
#alias(make)
pub fn[A, E] PlanStep::new(
  name~ : String,
  action~ : async () -> @Concurrent.Outcome[A, E],
  max_attempts~ : Int32 = 1,
  backoff_ms~ : Int64 = 0L,
  while_error~ : (E) -> Bool = _ => true,
) -> PlanStep[A, E] {
  let attempts = if max_attempts < 1 { 1 } else { max_attempts }
  let backoff = if backoff_ms < 0L { 0L } else { backoff_ms }
  {
    name,
    max_attempts: attempts,
    backoff_ms: backoff,
    while_error,
    action,
    make_retry_driver: None,
    schedule_attempts: None,
    layer: None,
    ctx_action: None,
  }
}

///|
/// Construct a `PlanStep[A, E]` whose retries and delays are driven by an isolated
/// `@Schedule.StepSchedule[Out, E]` driver (Effect `ExecutionPlan.make` step with
/// `schedule`), optionally capped at `max_attempts` runs of the step (Effect
/// `attempts`). As in Effect, a step other than the first feeds the previous
/// step's error to its schedule and `while_error` before its first run: the
/// schedule's first delay applies and a rejected error skips the step.
pub fn[A, E, Out] PlanStep::from_schedule(
  name~ : String,
  action~ : async () -> @Concurrent.Outcome[A, E],
  schedule~ : @Schedule.StepSchedule[Out, E],
  max_attempts? : Int32,
  while_error~ : (E) -> Bool = _ => true,
) -> PlanStep[A, E] {
  let make_driver : () -> (Int64, E) -> Int64? = () => {
    let driver = schedule.to_driver()
    (now_ms, err) => driver.step(now_ms, err).delay_ms()
  }
  {
    name,
    max_attempts: 1,
    backoff_ms: 0L,
    while_error,
    action,
    make_retry_driver: Some(make_driver),
    schedule_attempts: max_attempts.map(n => if n < 1 { 1 } else { n }),
    layer: None,
    ctx_action: None,
  }
}

///|
/// Construct a `PlanStep[A, E]` that builds `layer` inside an isolated `@Async.AsyncScope`,
/// passes the constructed `@Layer.Context` to `action`, and tears down the scope in reverse
/// LIFO order as soon as the step finishes.
pub fn[A, E] PlanStep::with_layer(
  name~ : String,
  layer~ : @Layer.Layer[E],
  action~ : async (@Layer.Context) -> @Concurrent.Outcome[A, E],
  max_attempts~ : Int32 = 1,
  backoff_ms~ : Int64 = 0L,
  while_error~ : (E) -> Bool = _ => true,
) -> PlanStep[A, E] {
  let attempts = if max_attempts < 1 { 1 } else { max_attempts }
  let backoff = if backoff_ms < 0L { 0L } else { backoff_ms }
  let fallback_action : async () -> @Concurrent.Outcome[A, E] = async fn() {
    let (out, _) = @Layer.with_layer(layer, action)
    out
  }
  {
    name,
    max_attempts: attempts,
    backoff_ms: backoff,
    while_error,
    action: fallback_action,
    make_retry_driver: None,
    schedule_attempts: None,
    layer: Some(layer),
    ctx_action: Some(action),
  }
}

///|
/// Construct a `PlanStep[A, E]` combining a `@Schedule.StepSchedule[Out, E]` retry driver
/// (optionally capped at `max_attempts` runs, see `PlanStep::from_schedule`) with
/// step-scoped `@Layer.Layer[E]` acquisition and LIFO teardown.
pub fn[A, E, Out] PlanStep::from_schedule_with_layer(
  name~ : String,
  layer~ : @Layer.Layer[E],
  action~ : async (@Layer.Context) -> @Concurrent.Outcome[A, E],
  schedule~ : @Schedule.StepSchedule[Out, E],
  max_attempts? : Int32,
  while_error~ : (E) -> Bool = _ => true,
) -> PlanStep[A, E] {
  let make_driver : () -> (Int64, E) -> Int64? = () => {
    let driver = schedule.to_driver()
    (now_ms, err) => driver.step(now_ms, err).delay_ms()
  }
  let fallback_action : async () -> @Concurrent.Outcome[A, E] = async fn() {
    let (out, _) = @Layer.with_layer(layer, action)
    out
  }
  {
    name,
    max_attempts: 1,
    backoff_ms: 0L,
    while_error,
    action: fallback_action,
    make_retry_driver: Some(make_driver),
    schedule_attempts: max_attempts.map(n => if n < 1 { 1 } else { n }),
    layer: Some(layer),
    ctx_action: Some(action),
  }
}

///|
/// Construct a reusable provider `PlanStep[Unit, E]` (for use with `with_execution_plan`,
/// `with_execution_plan_task`, and `with_execution_plan_stream`) with optional step-scoped
/// `layer`, `max_attempts`, `backoff_ms`, and `while_error` predicate.
pub fn[E] PlanStep::provider(
  name~ : String,
  layer? : @Layer.Layer[E],
  max_attempts~ : Int32 = 1,
  backoff_ms~ : Int64 = 0L,
  while_error~ : (E) -> Bool = _ => true,
) -> PlanStep[Unit, E] {
  let attempts = if max_attempts < 1 { 1 } else { max_attempts }
  let backoff = if backoff_ms < 0L { 0L } else { backoff_ms }
  {
    name,
    max_attempts: attempts,
    backoff_ms: backoff,
    while_error,
    action: () => @Concurrent.Outcome::Success(()),
    make_retry_driver: None,
    schedule_attempts: None,
    layer,
    ctx_action: None,
  }
}

///|
/// Construct a reusable provider `PlanStep[Unit, E]` driven by a `@Schedule.StepSchedule`
/// with optional step-scoped `layer`, `max_attempts` cap and `while_error` predicate
/// (see `PlanStep::from_schedule` for how later steps gate on the previous error).
pub fn[E, Out] PlanStep::provider_with_schedule(
  name~ : String,
  schedule~ : @Schedule.StepSchedule[Out, E],
  layer? : @Layer.Layer[E],
  max_attempts? : Int32,
  while_error~ : (E) -> Bool = _ => true,
) -> PlanStep[Unit, E] {
  let make_driver : () -> (Int64, E) -> Int64? = () => {
    let driver = schedule.to_driver()
    (now_ms, err) => driver.step(now_ms, err).delay_ms()
  }
  {
    name,
    max_attempts: 1,
    backoff_ms: 0L,
    while_error,
    action: () => @Concurrent.Outcome::Success(()),
    make_retry_driver: Some(make_driver),
    schedule_attempts: max_attempts.map(n => if n < 1 { 1 } else { n }),
    layer,
    ctx_action: None,
  }
}

///|
/// Detailed execution report returned by `ExecutionPlan::run_with_report`.
#derive(Eq, @debug.Debug)
pub(all) struct PlanReport[A, E] {
  exit : @Concurrent.Exit[A, E]
  succeeded_step : String?
  attempts_by_step : Array[(String, Int32)]
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for PlanReport[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PlanReport with Show::{output}

///|
/// Immutable multi-provider fallback plan executing `PlanStep`s in order.
/// If every step is exhausted, returns `ExitFailure` with the combined chronological
/// `@Concurrent.Cause[E]` across all failed steps.
pub struct ExecutionPlan[A, E] {
  priv steps : Array[PlanStep[A, E]]
  priv listeners : Array[(PlanEvent[E]) -> Unit]
  priv clock : @Async.AsyncClock?
}

///|
/// Construct an `ExecutionPlan[A, E]` from an ordered slice of `PlanStep`s.
#alias(make)
pub fn[A, E] ExecutionPlan::new(
  steps : ArrayView[PlanStep[A, E]],
) -> ExecutionPlan[A, E] {
  let copied : Array[PlanStep[A, E]] = []
  for s in steps {
    copied.push(s)
  }
  { steps: copied, listeners: [], clock: None, }
}

///|
/// Return a new `ExecutionPlan[A, E]` with `step` appended as the next fallback stage.
pub fn[A, E] ExecutionPlan::add_step(
  self : ExecutionPlan[A, E],
  step : PlanStep[A, E],
) -> ExecutionPlan[A, E] {
  let next = self.steps.copy()
  next.push(step)
  { steps: next, listeners: self.listeners.copy(), clock: self.clock, }
}

///|
/// Concatenate `other`'s fallback steps after `self`'s steps, returning a new immutable
/// `ExecutionPlan[A, E]`. Event listeners from both plans are preserved.
pub fn[A, E] ExecutionPlan::merge(
  self : ExecutionPlan[A, E],
  other : ExecutionPlan[A, E],
) -> ExecutionPlan[A, E] {
  let merged_steps = self.steps.copy()
  for s in other.steps {
    merged_steps.push(s)
  }
  let merged_listeners = self.listeners.copy()
  for l in other.listeners {
    merged_listeners.push(l)
  }
  let merged_clock = match self.clock {
    Some(c) => Some(c)
    None => other.clock
  }
  { steps: merged_steps, listeners: merged_listeners, clock: merged_clock, }
}

///|
/// Return a new `ExecutionPlan[A, E]` with `listener` attached to receive `PlanEvent[E]`
/// notifications for every attempt lifecycle transition.
pub fn[A, E] ExecutionPlan::on_event(
  self : ExecutionPlan[A, E],
  listener : (PlanEvent[E]) -> Unit,
) -> ExecutionPlan[A, E] {
  let next_listeners = self.listeners.copy()
  next_listeners.push(listener)
  { steps: self.steps.copy(), listeners: next_listeners, clock: self.clock, }
}

///|
/// Return a new `ExecutionPlan[A, E]` using `clock` for timestamps, event durations,
/// schedule progression, and retry backoff sleeps.
pub fn[A, E] ExecutionPlan::with_clock(
  self : ExecutionPlan[A, E],
  clock : @Async.AsyncClock,
) -> ExecutionPlan[A, E] {
  {
    steps: self.steps.copy(),
    listeners: self.listeners.copy(),
    clock: Some(clock),
  }
}

///|
/// Return the number of fallback steps configured in this plan.
pub fn[A, E] ExecutionPlan::step_count(self : ExecutionPlan[A, E]) -> Int32 {
  self.steps.length()
}

///|
fn[A, E] ExecutionPlan::emit_event(
  self : ExecutionPlan[A, E],
  event : PlanEvent[E],
) -> Unit {
  if self.listeners.is_empty() {
    return
  }
  for listener in self.listeners {
    listener(event)
  }
}

///|
fn[E] plan_cause_exit_status(
  cause : @Concurrent.Cause[E],
) -> @Concurrent.ExitStatus {
  match cause.find_interrupt() {
    Some(reason) => Interrupted(reason)
    None =>
      match cause.find_die() {
        Some(defect) => Defected(defect)
        None => Failed("execution plan step failed")
      }
  }
}

///|
async fn close_plan_scope(
  scope : @Async.AsyncScope,
  status : @Concurrent.ExitStatus,
) -> Array[@Concurrent.CleanupFailure] noraise {
  let result : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  @async.protect_from_cancel(() => {
    result.val = scope.close_sequential(status, 5000)
  }) catch {
    _ => ()
  }
  result.val
}

///|
/// Retry policy of one step, following Effect's `scheduleFromStep`: called with
/// the clock and the latest error, `Some(delay)` runs the step (again) after
/// `delay` and `None` stops it. On the plan's first step it is consulted after
/// each failure (`None` when the step runs once). On a later step its first call
/// takes the previous step's error and gates entry, so `while_error` and the
/// schedule's first delay apply before the step's first run, and `max_attempts`
/// then counts that entry decision.
fn[A, E] plan_step_policy(
  step : PlanStep[A, E],
  first : Bool,
) -> ((Int64, E) -> Int64?)? {
  let limit : Int32? = match step.make_retry_driver {
    Some(_) => step.schedule_attempts
    None => Some(if step.max_attempts < 1 { 1 } else { step.max_attempts })
  }
  if first && limit == Some(1) {
    return None
  }
  let decisions : Ref[Int32] = Ref(0)
  let driver : (Int64, E) -> Int64? = match step.make_retry_driver {
    Some(make) => make()
    None =>
      (_, _) => {
        Some(if !first && decisions.val == 1 { 0L } else { step.backoff_ms })
      }
  }
  let times = limit.map(n => if first { n - 1 } else { n })
  Some((now, err) => {
    decisions.val = decisions.val + 1
    let delay = driver(now, err)
    guard delay is Some(_) && (step.while_error)(err) else { return None }
    match times {
      Some(t) if decisions.val > t => None
      _ => delay
    }
  })
}

///|
/// Outcome of one plan attempt: a value, a retryable typed failure, or a fatal
/// cause (defect or interruption) that ends the plan.
priv enum PlanAttemptOutcome[A, E] {
  Done(A)
  Failed(E, @Concurrent.Cause[E], @Concurrent.ExitStatus)
  Fatal(@Concurrent.Cause[E], @Concurrent.ExitStatus)
}

///|
fn[A, E] plan_attempt_outcome(
  out : @Concurrent.Outcome[A, E],
) -> PlanAttemptOutcome[A, E] {
  match out {
    Success(v) => Done(v)
    Failure(e) | FailureWithCleanup(e, _) =>
      Failed(e, out.to_cause(), out.exit_status())
    _ => Fatal(out.to_cause(), out.exit_status())
  }
}

///|
/// Run `body` as one attempt, turning a raised error into a defect and caller
/// cancellation into an interruption.
async fn[A, E] plan_guard(
  location : String,
  step_name : String,
  body : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  match
    (@async.handle_cancellation(body) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "plan step '\{step_name}' raised: \{@debug.to_string(err)}",
            location,
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("plan step '\{step_name}' cancelled"),
      )
  }
}

///|
priv struct PlanRun[A, E] {
  exit : @Concurrent.Exit[A, E]
  succeeded_step : String?
  attempts_by_step : Array[(String, Int32)]
}

///|
/// Shared engine of `ExecutionPlan::run_with_report`, `with_execution_plan` and
/// `with_execution_plan_stream` (Effect `Effect.withExecutionPlan`). Steps run in
/// order until one succeeds; each step's retries follow `plan_step_policy`. A
/// step's layer is built (in its own scope) before its first successful attempt
/// and a failed build counts as a failed attempt. Typed failures are retried or
/// fall back; a defect or interruption ends the plan. The final failure combines
/// every attempt's cause in order. `attempt` may set its `abort` flag to end the
/// plan on a failure without retrying (the failure's own cause is returned).
async fn[P, A, E] plan_run(
  plan : ExecutionPlan[P, E],
  location : String,
  attempt : async (PlanStep[P, E], @Layer.Context, PlanMetadata, Ref[Bool]) -> @Concurrent.Outcome[
    A,
    E,
  ],
  on_event : (async (PlanAttemptEvent[E]) -> Unit)?,
) -> PlanRun[A, E] noraise {
  let attempts_by_step : Array[(String, Int32)] = []
  let failed = fn(cause : @Concurrent.Cause[E]) -> PlanRun[A, E] {
    { exit: ExitFailure(cause), succeeded_step: None, attempts_by_step, }
  }
  if plan.steps.is_empty() {
    return failed(
      @Concurrent.Cause::die({
        message: "execution plan contains zero steps",
        location,
      }),
    )
  }
  let clock = plan.clock.unwrap_or(@Async.AsyncClock::live())
  let mut combined : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
  let mut global_attempt = 0
  let mut last_error : E? = None
  for step_idx in 0..<plan.steps.length() {
    let step = plan.steps[step_idx]
    if @async.is_being_cancelled() {
      return failed(
        combined.append_reason(
          Interrupt(UserRequested("execution plan cancelled")),
        ),
      )
    }
    let policy = plan_step_policy(step, step_idx == 0)
    // A later step runs only if its policy accepts the previous step's error.
    if (last_error, policy) is (Some(prev), Some(decide)) {
      match decide(clock.now_ms(), prev) {
        None => {
          attempts_by_step.push((step.name, 0))
          continue
        }
        Some(delay) =>
          if delay > 0L && !clock.sleep_ms(delay) {
            return failed(
              combined.append_reason(
                Interrupt(UserRequested("execution plan backoff cancelled")),
              ),
            )
          }
      }
    }
    let scope : Ref[@Async.AsyncScope?] = Ref(None)
    let ctx : Ref[@Layer.Context?] = Ref(
      if step.layer is None {
        Some(@Layer.Context::empty())
      } else {
        None
      },
    )
    let close_scope = async fn(
      status : @Concurrent.ExitStatus,
    ) -> Array[@Concurrent.CleanupFailure] noraise {
      match scope.val {
        Some(sc) => {
          scope.val = None
          close_plan_scope(sc, status)
        }
        None => []
      }
    }
    defer (@async.protect_from_cancel(() => {
      if scope.val is Some(sc) {
        scope.val = None
        ignore(
          sc.close_sequential(
            Interrupted(UserRequested("execution plan step aborted")),
            5000,
          ),
        )
      }
    }) catch {
      _ => ()
    })
    let with_cleanups = fn(
      cause : @Concurrent.Cause[E],
      cfs : Array[@Concurrent.CleanupFailure],
    ) {
      let mut full = cause
      for cf in cfs {
        full = full.append_reason(Cleanup(cf))
      }
      full
    }
    let mut step_attempt = 0
    let mut last_status : @Concurrent.ExitStatus = Failed(
      "execution plan step exhausted",
    )
    for ;; {
      if @async.is_being_cancelled() {
        let cfs = close_scope(
          Interrupted(UserRequested("execution plan cancelled")),
        )
        attempts_by_step.push((step.name, step_attempt))
        return failed(
          with_cleanups(
            combined.append_reason(
              Interrupt(UserRequested("execution plan cancelled")),
            ),
            cfs,
          ),
        )
      }
      step_attempt = step_attempt + 1
      global_attempt = global_attempt + 1
      let meta : PlanMetadata = {
        step_name: step.name,
        step_index: step_idx,
        attempt: global_attempt,
        step_attempt,
      }
      plan.emit_event(
        AttemptStart(
          step=step.name,
          step_index=step_idx,
          attempt=global_attempt,
        ),
      )
      emit_observer_isolated(on_event, Start(meta~))
      let started_ms = clock.now_ms()
      let abort : Ref[Bool] = Ref(false)
      let result : PlanAttemptOutcome[A, E] = match (ctx.val, step.layer) {
        (Some(c), _) =>
          plan_attempt_outcome(
            plan_guard(location, step.name, () => attempt(step, c, meta, abort)),
          )
        (None, Some(layer)) => {
          let sc = @Async.AsyncScope::new()
          match layer.build_scoped(sc) {
            ExitSuccess(c) => {
              scope.val = Some(sc)
              ctx.val = Some(c)
              plan_attempt_outcome(
                plan_guard(location, step.name, () => {
                  attempt(step, c, meta, abort)
                }),
              )
            }
            ExitFailure(layer_cause) => {
              let status = plan_cause_exit_status(layer_cause)
              let full = with_cleanups(
                layer_cause,
                close_plan_scope(sc, status),
              )
              match full.find_fail() {
                Some(e) if !full.has_interrupt() && !full.has_dies() =>
                  Failed(e, full, status)
                _ => Fatal(full, status)
              }
            }
          }
        }
        (None, None) => Fatal(@Concurrent.Cause::empty(), Succeeded)
      }
      let raw_dur = clock.now_ms() - started_ms
      let duration_ms = if raw_dur < 0L { 0L } else { raw_dur }
      let report_failure = async fn(cause : @Concurrent.Cause[E]) noraise {
        plan.emit_event(
          AttemptFailure(
            step=step.name,
            step_index=step_idx,
            attempt=global_attempt,
            duration_ms~,
            cause~,
          ),
        )
        emit_observer_isolated(on_event, Failure(meta~, duration_ms~, cause~))
      }
      match result {
        Done(v) => {
          let cfs = close_scope(Succeeded)
          attempts_by_step.push((step.name, step_attempt))
          if cfs.is_empty() {
            plan.emit_event(
              AttemptSuccess(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
                duration_ms~,
              ),
            )
            emit_observer_isolated(on_event, Success(meta~, duration_ms~))
            return {
              exit: ExitSuccess(v),
              succeeded_step: Some(step.name),
              attempts_by_step,
            }
          }
          let cleanup_cause = with_cleanups(@Concurrent.Cause::empty(), cfs)
          report_failure(cleanup_cause)
          return failed(combined.combine(cleanup_cause))
        }
        Fatal(cause, status) => {
          let full = with_cleanups(cause, close_scope(status))
          report_failure(full)
          attempts_by_step.push((step.name, step_attempt))
          return failed(combined.combine(full))
        }
        Failed(e, cause, status) => {
          report_failure(cause)
          combined = combined.combine(cause)
          last_status = status
          last_error = Some(e)
          if abort.val {
            attempts_by_step.push((step.name, step_attempt))
            return failed(with_cleanups(cause, close_scope(status)))
          }
          let next = match policy {
            Some(decide) => decide(clock.now_ms(), e)
            None => None
          }
          match next {
            None => break
            Some(delay) =>
              if delay > 0L && !clock.sleep_ms(delay) {
                let cfs = close_scope(
                  Interrupted(UserRequested("execution plan backoff cancelled")),
                )
                attempts_by_step.push((step.name, step_attempt))
                return failed(
                  with_cleanups(
                    combined.append_reason(
                      Interrupt(
                        UserRequested("execution plan backoff cancelled"),
                      ),
                    ),
                    cfs,
                  ),
                )
              }
          }
        }
      }
    }
    combined = with_cleanups(combined, close_scope(last_status))
    attempts_by_step.push((step.name, step_attempt))
  }
  failed(combined)
}

///|
/// Execute the plan and return a detailed `PlanReport[A, E]` containing the final
/// `@Concurrent.Exit[A, E]`, the winning step name (if any), and attempt counts per
/// step (`0` for a step skipped because its `while_error` or schedule rejected the
/// previous step's error). Retries and fallback follow Effect's
/// `Effect.withExecutionPlan` (see `with_execution_plan`); a defect or
/// interruption ends the plan at once.
pub async fn[A, E] ExecutionPlan::run_with_report(
  self : ExecutionPlan[A, E],
) -> PlanReport[A, E] noraise {
  let r = plan_run(
    self,
    "ExecutionPlan::run_with_report",
    async fn(step, ctx, _meta, _abort) {
      match step.ctx_action {
        Some(ca) if step.layer is Some(_) => ca(ctx)
        _ => (step.action)()
      }
    },
    None,
  )
  {
    exit: r.exit,
    succeeded_step: r.succeeded_step,
    attempts_by_step: r.attempts_by_step,
  }
}

///|
/// Execute the fallback plan, returning `ExitSuccess(value)` from the first succeeding step
/// or `ExitFailure(combined_cause)` accumulating every failure across exhausted steps.
pub async fn[A, E] ExecutionPlan::run(
  self : ExecutionPlan[A, E],
) -> @Concurrent.Exit[A, E] noraise {
  self.run_with_report().exit
}

///|
/// Convert this `ExecutionPlan[A, E]` into a lazy, pipeline-friendly `@Async.Task[A, E]`.
pub fn[A, E] ExecutionPlan::to_task(
  self : ExecutionPlan[A, E],
) -> @Async.Task[A, E] {
  @Async.Task::make(() => self.run())
}

///|
async fn[E] emit_observer_isolated(
  on_event : (async (PlanAttemptEvent[E]) -> Unit)?,
  event : PlanAttemptEvent[E],
) -> Unit noraise {
  match on_event {
    None => ()
    Some(obs) =>
      @async.protect_from_cancel(() => obs(event)) catch {
        // Isolate observer defects so they never alter the execution outcome
        // or leave Start/Success/Failure pairs incomplete.
        _ => ()
      }
  }
}

///|
/// Execute an arbitrary async action `run(ctx, meta)` under a reusable `ExecutionPlan[P, E]`
/// (Effect `Effect.withExecutionPlan`), tracking both global `attempt` across steps and
/// per-step `step_attempt` in `PlanMetadata`, tearing down each step's `@Layer.Layer`
/// scope cleanly and isolating observer defects.
///
/// Steps run in order until one succeeds. The first step runs once, or up to
/// `max_attempts` times / as its schedule allows while `while_error` accepts the
/// error. A later step first feeds the previous step's error to its policy: if
/// `while_error` (or its schedule) rejects it the step is skipped, otherwise the
/// schedule's first delay elapses and the step runs up to `max_attempts` times in
/// total. A failed layer build is a failed attempt with the layer's error. A
/// `Defect` or `Interrupted` outcome ends the plan without retrying. When every
/// step fails, the failure combines the causes of all attempts in order (Effect
/// keeps only the last error).
pub async fn[P, A, E] with_execution_plan(
  plan : ExecutionPlan[P, E],
  run : async (@Layer.Context, PlanMetadata) -> @Concurrent.Outcome[A, E],
  on_event? : async (PlanAttemptEvent[E]) -> Unit,
) -> @Concurrent.Exit[A, E] noraise {
  plan_run(
    plan,
    "Resilience::with_execution_plan",
    async fn(_step, ctx, meta, _abort) { run(ctx, meta) },
    on_event,
  ).exit
}

///|
/// Apply a reusable `ExecutionPlan[P, E]` to an `@Async.Task[A, E]`, returning a lazy
/// `@Async.Task[A, E]` with global `attempt` + `step_attempt` tracking and observer defect
/// isolation (Effect `Effect.withExecutionPlan` parity).
pub fn[P, A, E] with_execution_plan_task(
  task : @Async.Task[A, E],
  plan : ExecutionPlan[P, E],
  on_event? : async (PlanAttemptEvent[E]) -> Unit,
) -> @Async.Task[A, E] {
  @Async.Task::make(() => {
    with_execution_plan(
      plan,
      (_ctx, _meta) => task.run().to_outcome(),
      on_event?,
    )
  })
}

///|
/// Apply this `ExecutionPlan[P, E]` to a context/metadata-aware task factory
/// `task_fn(ctx, meta)` with observer defect isolation.
pub fn[P, A, E] ExecutionPlan::with_task(
  self : ExecutionPlan[P, E],
  task_fn : (@Layer.Context, PlanMetadata) -> @Async.Task[A, E],
  on_event? : async (PlanAttemptEvent[E]) -> Unit,
) -> @Async.Task[A, E] {
  @Async.Task::make(() => {
    with_execution_plan(
      self,
      (ctx, meta) => task_fn(ctx, meta).run().to_outcome(),
      on_event?,
    )
  })
}

///|
/// Run a reusable streaming producer `run_stream(ctx, meta, emit)` under `plan`, forwarding
/// emitted items to `emit` and tracking global `attempt` + per-step `step_attempt` with
/// isolated observer defects.
/// When `prevent_fallback_on_partial_stream` is `true`, a failure occurring after at least
/// one item was emitted aborts immediately instead of retrying or falling back to later steps
/// (Effect `Stream.withExecutionPlan` parity).
pub async fn[P, A, E] with_execution_plan_stream(
  plan : ExecutionPlan[P, E],
  run_stream : async (@Layer.Context, PlanMetadata, (A) -> Unit) -> @Concurrent.Outcome[
    Unit,
    E,
  ],
  emit : (A) -> Unit,
  prevent_fallback_on_partial_stream~ : Bool = false,
  on_event? : async (PlanAttemptEvent[E]) -> Unit,
) -> @Concurrent.Exit[Unit, E] noraise {
  plan_run(
    plan,
    "Resilience::with_execution_plan_stream",
    async fn(_step, ctx, meta, abort) {
      let emitted_any : Ref[Bool] = Ref(false)
      let out = run_stream(ctx, meta, item => {
        emitted_any.val = true
        emit(item)
      })
      if prevent_fallback_on_partial_stream && emitted_any.val {
        abort.val = true
      }
      out
    },
    on_event,
  ).exit
}
