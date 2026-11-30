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
/// Single provider/attempt stage in an `ExecutionPlan[A, E]`.
pub struct PlanStep[A, E] {
  name : String
  max_attempts : Int32
  backoff_ms : Int64
  while_error : (E) -> Bool
  action : async () -> @Concurrent.Outcome[A, E]
  priv make_retry_driver : (() -> (Int64, E) -> Int64?)?
  priv layer : @Layer.Layer[E]?
  priv ctx_action : (async (@Layer.Context) -> @Concurrent.Outcome[A, E])?
}

///|
/// Construct a `PlanStep[A, E]` with configurable attempts, backoff delay, and retry predicate.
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
    layer: None,
    ctx_action: None,
  }
}

///|
/// Construct a `PlanStep[A, E]` whose within-step retries and backoff delays are driven
/// by an isolated `@Schedule.StepSchedule[Out, E]` driver.
pub fn[A, E, Out] PlanStep::from_schedule(
  name~ : String,
  action~ : async () -> @Concurrent.Outcome[A, E],
  schedule~ : @Schedule.StepSchedule[Out, E],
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
    layer: Some(layer),
    ctx_action: Some(action),
  }
}

///|
/// Construct a `PlanStep[A, E]` combining a `@Schedule.StepSchedule[Out, E]` retry driver
/// with step-scoped `@Layer.Layer[E]` acquisition and LIFO teardown.
pub fn[A, E, Out] PlanStep::from_schedule_with_layer(
  name~ : String,
  layer~ : @Layer.Layer[E],
  action~ : async (@Layer.Context) -> @Concurrent.Outcome[A, E],
  schedule~ : @Schedule.StepSchedule[Out, E],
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
    layer: Some(layer),
    ctx_action: Some(action),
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
/// Execute the plan and return a detailed `PlanReport[A, E]` containing the final
/// `@Concurrent.Exit[A, E]`, the winning step name (if any), and attempt counts per step.
pub async fn[A, E] ExecutionPlan::run_with_report(
  self : ExecutionPlan[A, E],
) -> PlanReport[A, E] noraise {
  if self.steps.is_empty() {
    return {
      exit: @Concurrent.Exit::ExitFailure(
        @Concurrent.Cause::die({
          message: "execution plan contains zero steps",
          location: "ExecutionPlan::run_with_report",
        }),
      ),
      succeeded_step: None,
      attempts_by_step: [],
    }
  }
  let clock = self.clock.unwrap_or(@Async.AsyncClock::live())
  let mut combined_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
  let attempts_by_step : Array[(String, Int32)] = []
  for step_idx in 0..<self.steps.length() {
    let step = self.steps[step_idx]
    if @async.is_being_cancelled() {
      combined_cause = combined_cause.append_reason(
        Interrupt(UserRequested("execution plan cancelled")),
      )
      return {
        exit: @Concurrent.Exit::ExitFailure(combined_cause),
        succeeded_step: None,
        attempts_by_step,
      }
    }
    let mut step_scope : @Async.AsyncScope? = None
    let mut step_ctx : @Layer.Context? = None
    match step.layer {
      Some(layer) => {
        let scope = @Async.AsyncScope::new()
        let build_start = clock.now_ms()
        match layer.build_scoped(scope) {
          ExitSuccess(ctx) => {
            step_scope = Some(scope)
            step_ctx = Some(ctx)
          }
          ExitFailure(layer_cause) => {
            let cfs = close_plan_scope(
              scope,
              plan_cause_exit_status(layer_cause),
            )
            let mut full_cause = layer_cause
            for cf in cfs {
              full_cause = full_cause.append_reason(Cleanup(cf))
            }
            let elapsed = clock.now_ms() - build_start
            let duration_ms = if elapsed < 0L { 0L } else { elapsed }
            self.emit_event(
              AttemptStart(step=step.name, step_index=step_idx, attempt=1),
            )
            self.emit_event(
              AttemptFailure(
                step=step.name,
                step_index=step_idx,
                attempt=1,
                duration_ms~,
                cause=full_cause,
              ),
            )
            attempts_by_step.push((step.name, 1))
            combined_cause = combined_cause.combine(full_cause)
            if full_cause.has_interrupt() {
              return {
                exit: @Concurrent.Exit::ExitFailure(combined_cause),
                succeeded_step: None,
                attempts_by_step,
              }
            }
            continue
          }
        }
      }
      None => ()
    }
    let scope_closed : Ref[Bool] = { val: false, }
    let close_step_scope = async fn(
      status : @Concurrent.ExitStatus,
    ) -> Array[@Concurrent.CleanupFailure] noraise {
      if scope_closed.val {
        return []
      }
      scope_closed.val = true
      match step_scope {
        Some(sc) => close_plan_scope(sc, status)
        None => []
      }
    }
    defer (@async.protect_from_cancel(() => {
      if !scope_closed.val {
        match step_scope {
          Some(sc) => {
            scope_closed.val = true
            ignore(
              sc.close_sequential(
                Interrupted(UserRequested("execution plan step aborted")),
                5000,
              ),
            )
          }
          None => ()
        }
      }
    }) catch {
      _ => ()
    })
    let retry_driver : ((Int64, E) -> Int64?)? = match step.make_retry_driver {
      Some(make_fn) => Some(make_fn())
      None => None
    }
    let max_att = if step.max_attempts < 1 { 1 } else { step.max_attempts }
    let mut used = 0
    let mut last_status : @Concurrent.ExitStatus = Failed(
      "execution plan step exhausted",
    )
    for ;; {
      if @async.is_being_cancelled() {
        let cfs = close_step_scope(
          Interrupted(UserRequested("execution plan cancelled")),
        )
        attempts_by_step.push((step.name, used))
        combined_cause = combined_cause.append_reason(
          Interrupt(UserRequested("execution plan cancelled")),
        )
        for cf in cfs {
          combined_cause = combined_cause.append_reason(Cleanup(cf))
        }
        return {
          exit: @Concurrent.Exit::ExitFailure(combined_cause),
          succeeded_step: None,
          attempts_by_step,
        }
      }
      used = used + 1
      self.emit_event(
        AttemptStart(step=step.name, step_index=step_idx, attempt=used),
      )
      let started_ms = clock.now_ms()
      let out : @Concurrent.Outcome[A, E] = match
        (@async.handle_cancellation(() => {
          match (step.ctx_action, step_ctx) {
            (Some(ca), Some(ctx)) => ca(ctx)
            _ => (step.action)()
          }
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "plan step '\{step.name}' raised: \{@debug.to_string(err)}",
                location: "ExecutionPlan::run_with_report",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("plan step '\{step.name}' cancelled"),
          )
      }
      let raw_dur = clock.now_ms() - started_ms
      let duration_ms = if raw_dur < 0L { 0L } else { raw_dur }
      match out {
        Success(v) => {
          let cfs = close_step_scope(Succeeded)
          attempts_by_step.push((step.name, used))
          if cfs.is_empty() {
            self.emit_event(
              AttemptSuccess(
                step=step.name,
                step_index=step_idx,
                attempt=used,
                duration_ms~,
              ),
            )
            return {
              exit: @Concurrent.Exit::ExitSuccess(v),
              succeeded_step: Some(step.name),
              attempts_by_step,
            }
          } else {
            let mut cleanup_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
            for cf in cfs {
              cleanup_cause = cleanup_cause.append_reason(Cleanup(cf))
            }
            self.emit_event(
              AttemptFailure(
                step=step.name,
                step_index=step_idx,
                attempt=used,
                duration_ms~,
                cause=cleanup_cause,
              ),
            )
            combined_cause = combined_cause.combine(cleanup_cause)
            return {
              exit: @Concurrent.Exit::ExitFailure(combined_cause),
              succeeded_step: None,
              attempts_by_step,
            }
          }
        }
        Interrupted(_) | InterruptedWithCleanup(_, _) => {
          let step_cause = out.to_cause()
          let cfs = close_step_scope(out.exit_status())
          let mut full_step_cause = step_cause
          for cf in cfs {
            full_step_cause = full_step_cause.append_reason(Cleanup(cf))
          }
          self.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=used,
              duration_ms~,
              cause=full_step_cause,
            ),
          )
          attempts_by_step.push((step.name, used))
          combined_cause = combined_cause.combine(full_step_cause)
          return {
            exit: @Concurrent.Exit::ExitFailure(combined_cause),
            succeeded_step: None,
            attempts_by_step,
          }
        }
        Defect(_) => {
          let step_cause = out.to_cause()
          last_status = out.exit_status()
          self.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=used,
              duration_ms~,
              cause=step_cause,
            ),
          )
          combined_cause = combined_cause.combine(step_cause)
          break
        }
        Failure(e) | FailureWithCleanup(e, _) => {
          let step_cause = out.to_cause()
          last_status = out.exit_status()
          self.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=used,
              duration_ms~,
              cause=step_cause,
            ),
          )
          combined_cause = combined_cause.combine(step_cause)
          if !(step.while_error)(e) {
            break
          }
          let next_delay_ms : Int64? = match retry_driver {
            Some(driver_step) => driver_step(clock.now_ms(), e)
            None => if used < max_att { Some(step.backoff_ms) } else { None }
          }
          match next_delay_ms {
            None => break
            Some(delay_ms) =>
              if delay_ms > 0L {
                let slept = clock.sleep_ms(delay_ms)
                if !slept {
                  let cfs = close_step_scope(
                    Interrupted(
                      UserRequested("execution plan backoff cancelled"),
                    ),
                  )
                  attempts_by_step.push((step.name, used))
                  combined_cause = combined_cause.append_reason(
                    Interrupt(UserRequested("execution plan backoff cancelled")),
                  )
                  for cf in cfs {
                    combined_cause = combined_cause.append_reason(Cleanup(cf))
                  }
                  return {
                    exit: @Concurrent.Exit::ExitFailure(combined_cause),
                    succeeded_step: None,
                    attempts_by_step,
                  }
                }
              }
          }
        }
      }
    }
    let cfs = close_step_scope(last_status)
    for cf in cfs {
      combined_cause = combined_cause.append_reason(Cleanup(cf))
    }
    attempts_by_step.push((step.name, used))
  }
  {
    exit: @Concurrent.Exit::ExitFailure(combined_cause),
    succeeded_step: None,
    attempts_by_step,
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
