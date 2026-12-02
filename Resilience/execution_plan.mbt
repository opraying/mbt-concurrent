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
    layer,
    ctx_action: None,
  }
}

///|
/// Construct a reusable provider `PlanStep[Unit, E]` driven by a `@Schedule.StepSchedule`
/// with optional step-scoped `layer` and `while_error` predicate.
pub fn[E, Out] PlanStep::provider_with_schedule(
  name~ : String,
  schedule~ : @Schedule.StepSchedule[Out, E],
  layer? : @Layer.Layer[E],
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
  let mut global_attempt = 0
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
            global_attempt = global_attempt + 1
            self.emit_event(
              AttemptStart(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
              ),
            )
            self.emit_event(
              AttemptFailure(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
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
      global_attempt = global_attempt + 1
      self.emit_event(
        AttemptStart(
          step=step.name,
          step_index=step_idx,
          attempt=global_attempt,
        ),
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
                attempt=global_attempt,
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
                attempt=global_attempt,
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
              attempt=global_attempt,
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
              attempt=global_attempt,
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
              attempt=global_attempt,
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
/// Execute an arbitrary async action `run(ctx, meta)` under a reusable `ExecutionPlan[P, E]`,
/// tracking both global `attempt` across steps and per-step `step_attempt` in `PlanMetadata`,
/// tearing down each step's `@Layer.Layer` scope cleanly, isolating observer defects, and
/// stopping immediately without retrying on `Defect` or `Interrupted`
/// (Effect `Effect.withExecutionPlan` parity).
pub async fn[P, A, E] with_execution_plan(
  plan : ExecutionPlan[P, E],
  run : async (@Layer.Context, PlanMetadata) -> @Concurrent.Outcome[A, E],
  on_event? : async (PlanAttemptEvent[E]) -> Unit,
) -> @Concurrent.Exit[A, E] noraise {
  if plan.steps.is_empty() {
    return @Concurrent.Exit::ExitFailure(
      @Concurrent.Cause::die({
        message: "execution plan contains zero steps",
        location: "Resilience::with_execution_plan",
      }),
    )
  }
  let clock = plan.clock.unwrap_or(@Async.AsyncClock::live())
  let mut combined_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
  let mut global_attempt = 0
  for step_idx in 0..<plan.steps.length() {
    let step = plan.steps[step_idx]
    if @async.is_being_cancelled() {
      combined_cause = combined_cause.append_reason(
        Interrupt(UserRequested("execution plan cancelled")),
      )
      return @Concurrent.Exit::ExitFailure(combined_cause)
    }
    let mut step_scope : @Async.AsyncScope? = None
    let mut step_ctx = @Layer.Context::empty()
    match step.layer {
      Some(layer) => {
        let scope = @Async.AsyncScope::new()
        let build_start = clock.now_ms()
        match layer.build_scoped(scope) {
          ExitSuccess(ctx) => {
            step_scope = Some(scope)
            step_ctx = ctx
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
            global_attempt = global_attempt + 1
            let meta : PlanMetadata = {
              step_name: step.name,
              step_index: step_idx,
              attempt: global_attempt,
              step_attempt: 1,
            }
            plan.emit_event(
              AttemptStart(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
              ),
            )
            emit_observer_isolated(on_event, Start(meta~))
            plan.emit_event(
              AttemptFailure(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
                duration_ms~,
                cause=full_cause,
              ),
            )
            emit_observer_isolated(
              on_event,
              Failure(meta~, duration_ms~, cause=full_cause),
            )
            combined_cause = combined_cause.combine(full_cause)
            if full_cause.has_interrupt() || full_cause.has_dies() {
              return @Concurrent.Exit::ExitFailure(full_cause)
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
    let mut step_attempt = 0
    let mut last_status : @Concurrent.ExitStatus = Failed(
      "execution plan step exhausted",
    )
    for ;; {
      if @async.is_being_cancelled() {
        let cfs = close_step_scope(
          Interrupted(UserRequested("execution plan cancelled")),
        )
        combined_cause = combined_cause.append_reason(
          Interrupt(UserRequested("execution plan cancelled")),
        )
        for cf in cfs {
          combined_cause = combined_cause.append_reason(Cleanup(cf))
        }
        return @Concurrent.Exit::ExitFailure(combined_cause)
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
      let out : @Concurrent.Outcome[A, E] = match
        (@async.handle_cancellation(() => run(step_ctx, meta)) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "plan step '\{step.name}' raised: \{@debug.to_string(err)}",
                location: "Resilience::with_execution_plan",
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
            return @Concurrent.Exit::ExitSuccess(v)
          } else {
            let mut cleanup_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
            for cf in cfs {
              cleanup_cause = cleanup_cause.append_reason(Cleanup(cf))
            }
            plan.emit_event(
              AttemptFailure(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
                duration_ms~,
                cause=cleanup_cause,
              ),
            )
            emit_observer_isolated(
              on_event,
              Failure(meta~, duration_ms~, cause=cleanup_cause),
            )
            return @Concurrent.Exit::ExitFailure(
              combined_cause.combine(cleanup_cause),
            )
          }
        }
        Interrupted(_) | InterruptedWithCleanup(_, _) => {
          let step_cause = out.to_cause()
          let cfs = close_step_scope(out.exit_status())
          let mut full_cause = step_cause
          for cf in cfs {
            full_cause = full_cause.append_reason(Cleanup(cf))
          }
          plan.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=global_attempt,
              duration_ms~,
              cause=full_cause,
            ),
          )
          emit_observer_isolated(
            on_event,
            Failure(meta~, duration_ms~, cause=full_cause),
          )
          return @Concurrent.Exit::ExitFailure(
            combined_cause.combine(full_cause),
          )
        }
        Defect(_) => {
          let step_cause = out.to_cause()
          let cfs = close_step_scope(out.exit_status())
          let mut full_cause = step_cause
          for cf in cfs {
            full_cause = full_cause.append_reason(Cleanup(cf))
          }
          plan.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=global_attempt,
              duration_ms~,
              cause=full_cause,
            ),
          )
          emit_observer_isolated(
            on_event,
            Failure(meta~, duration_ms~, cause=full_cause),
          )
          return @Concurrent.Exit::ExitFailure(full_cause)
        }
        Failure(e) | FailureWithCleanup(e, _) => {
          let step_cause = out.to_cause()
          last_status = out.exit_status()
          plan.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=global_attempt,
              duration_ms~,
              cause=step_cause,
            ),
          )
          emit_observer_isolated(
            on_event,
            Failure(meta~, duration_ms~, cause=step_cause),
          )
          combined_cause = combined_cause.combine(step_cause)
          if !(step.while_error)(e) {
            break
          }
          let next_delay_ms : Int64? = match retry_driver {
            Some(driver_step) => driver_step(clock.now_ms(), e)
            None =>
              if step_attempt < max_att {
                Some(step.backoff_ms)
              } else {
                None
              }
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
                  combined_cause = combined_cause.append_reason(
                    Interrupt(UserRequested("execution plan backoff cancelled")),
                  )
                  for cf in cfs {
                    combined_cause = combined_cause.append_reason(Cleanup(cf))
                  }
                  return @Concurrent.Exit::ExitFailure(combined_cause)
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
  }
  @Concurrent.Exit::ExitFailure(combined_cause)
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
  if plan.steps.is_empty() {
    return @Concurrent.Exit::ExitFailure(
      @Concurrent.Cause::die({
        message: "execution plan contains zero steps",
        location: "Resilience::with_execution_plan_stream",
      }),
    )
  }
  let clock = plan.clock.unwrap_or(@Async.AsyncClock::live())
  let mut combined_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
  let mut global_attempt = 0
  for step_idx in 0..<plan.steps.length() {
    let step = plan.steps[step_idx]
    if @async.is_being_cancelled() {
      combined_cause = combined_cause.append_reason(
        Interrupt(UserRequested("execution plan stream cancelled")),
      )
      return @Concurrent.Exit::ExitFailure(combined_cause)
    }
    let mut step_scope : @Async.AsyncScope? = None
    let mut step_ctx = @Layer.Context::empty()
    match step.layer {
      Some(layer) => {
        let scope = @Async.AsyncScope::new()
        let build_start = clock.now_ms()
        match layer.build_scoped(scope) {
          ExitSuccess(ctx) => {
            step_scope = Some(scope)
            step_ctx = ctx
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
            global_attempt = global_attempt + 1
            let meta : PlanMetadata = {
              step_name: step.name,
              step_index: step_idx,
              attempt: global_attempt,
              step_attempt: 1,
            }
            plan.emit_event(
              AttemptStart(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
              ),
            )
            emit_observer_isolated(on_event, Start(meta~))
            plan.emit_event(
              AttemptFailure(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
                duration_ms~,
                cause=full_cause,
              ),
            )
            emit_observer_isolated(
              on_event,
              Failure(meta~, duration_ms~, cause=full_cause),
            )
            combined_cause = combined_cause.combine(full_cause)
            if full_cause.has_interrupt() || full_cause.has_dies() {
              return @Concurrent.Exit::ExitFailure(full_cause)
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
                Interrupted(UserRequested("execution plan stream step aborted")),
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
    let mut step_attempt = 0
    let mut last_status : @Concurrent.ExitStatus = Failed(
      "execution plan stream step exhausted",
    )
    for ;; {
      if @async.is_being_cancelled() {
        let cfs = close_step_scope(
          Interrupted(UserRequested("execution plan stream cancelled")),
        )
        combined_cause = combined_cause.append_reason(
          Interrupt(UserRequested("execution plan stream cancelled")),
        )
        for cf in cfs {
          combined_cause = combined_cause.append_reason(Cleanup(cf))
        }
        return @Concurrent.Exit::ExitFailure(combined_cause)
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
      let emitted_any : Ref[Bool] = { val: false, }
      let tracked_emit = fn(item : A) {
        emitted_any.val = true
        emit(item)
      }
      let started_ms = clock.now_ms()
      let out : @Concurrent.Outcome[Unit, E] = match
        (@async.handle_cancellation(() => {
          run_stream(step_ctx, meta, tracked_emit)
        }) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "plan stream step '\{step.name}' raised: \{@debug.to_string(err)}",
                location: "Resilience::with_execution_plan_stream",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("plan stream step '\{step.name}' cancelled"),
          )
      }
      let raw_dur = clock.now_ms() - started_ms
      let duration_ms = if raw_dur < 0L { 0L } else { raw_dur }
      match out {
        Success(_) => {
          let cfs = close_step_scope(Succeeded)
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
            return @Concurrent.Exit::ExitSuccess(())
          } else {
            let mut cleanup_cause : @Concurrent.Cause[E] = @Concurrent.Cause::empty()
            for cf in cfs {
              cleanup_cause = cleanup_cause.append_reason(Cleanup(cf))
            }
            plan.emit_event(
              AttemptFailure(
                step=step.name,
                step_index=step_idx,
                attempt=global_attempt,
                duration_ms~,
                cause=cleanup_cause,
              ),
            )
            emit_observer_isolated(
              on_event,
              Failure(meta~, duration_ms~, cause=cleanup_cause),
            )
            return @Concurrent.Exit::ExitFailure(
              combined_cause.combine(cleanup_cause),
            )
          }
        }
        Interrupted(_) | InterruptedWithCleanup(_, _) => {
          let step_cause = out.to_cause()
          let cfs = close_step_scope(out.exit_status())
          let mut full_cause = step_cause
          for cf in cfs {
            full_cause = full_cause.append_reason(Cleanup(cf))
          }
          plan.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=global_attempt,
              duration_ms~,
              cause=full_cause,
            ),
          )
          emit_observer_isolated(
            on_event,
            Failure(meta~, duration_ms~, cause=full_cause),
          )
          return @Concurrent.Exit::ExitFailure(
            combined_cause.combine(full_cause),
          )
        }
        Defect(_) => {
          let step_cause = out.to_cause()
          let cfs = close_step_scope(out.exit_status())
          let mut full_cause = step_cause
          for cf in cfs {
            full_cause = full_cause.append_reason(Cleanup(cf))
          }
          plan.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=global_attempt,
              duration_ms~,
              cause=full_cause,
            ),
          )
          emit_observer_isolated(
            on_event,
            Failure(meta~, duration_ms~, cause=full_cause),
          )
          return @Concurrent.Exit::ExitFailure(full_cause)
        }
        Failure(e) | FailureWithCleanup(e, _) => {
          let step_cause = out.to_cause()
          last_status = out.exit_status()
          plan.emit_event(
            AttemptFailure(
              step=step.name,
              step_index=step_idx,
              attempt=global_attempt,
              duration_ms~,
              cause=step_cause,
            ),
          )
          emit_observer_isolated(
            on_event,
            Failure(meta~, duration_ms~, cause=step_cause),
          )
          combined_cause = combined_cause.combine(step_cause)
          if prevent_fallback_on_partial_stream && emitted_any.val {
            let cfs = close_step_scope(last_status)
            let mut full_cause = step_cause
            for cf in cfs {
              full_cause = full_cause.append_reason(Cleanup(cf))
            }
            return @Concurrent.Exit::ExitFailure(full_cause)
          }
          if !(step.while_error)(e) {
            break
          }
          let next_delay_ms : Int64? = match retry_driver {
            Some(driver_step) => driver_step(clock.now_ms(), e)
            None =>
              if step_attempt < max_att {
                Some(step.backoff_ms)
              } else {
                None
              }
          }
          match next_delay_ms {
            None => break
            Some(delay_ms) =>
              if delay_ms > 0L {
                let slept = clock.sleep_ms(delay_ms)
                if !slept {
                  let cfs = close_step_scope(
                    Interrupted(
                      UserRequested("execution plan stream backoff cancelled"),
                    ),
                  )
                  combined_cause = combined_cause.append_reason(
                    Interrupt(
                      UserRequested("execution plan stream backoff cancelled"),
                    ),
                  )
                  for cf in cfs {
                    combined_cause = combined_cause.append_reason(Cleanup(cf))
                  }
                  return @Concurrent.Exit::ExitFailure(combined_cause)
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
  }
  @Concurrent.Exit::ExitFailure(combined_cause)
}
