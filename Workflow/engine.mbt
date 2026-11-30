/// - **Overlay**: raii-async — Crash-resumable `WorkflowContext`, `Workflow[In, Out, E]`, and `WorkflowEngine` backed by `@Persistence.KeyValueStore`.

///|
/// Error domain returned by workflow step execution and `WorkflowEngine::start`/`resume`.
#derive(Eq, @debug.Debug)
pub(all) enum WorkflowError[E] {
  Domain(E)
  Store(@Persistence.StoreError)
  Codec(String)
  Suspended(reason~ : String)
  Cancelled(String)
}

///|
pub impl[E : @debug.Debug] Show for WorkflowError[E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend WorkflowError with Show::{output, to_string}

///|
/// Durable lifecycle status of a workflow run.
#derive(Eq, @debug.Debug)
pub(all) enum WorkflowStatus[Out, E] {
  Running
  Suspended(String)
  Completed(Out)
  Failed(E)
  Cancelled(String)
}

///|
pub impl[Out : @debug.Debug, E : @debug.Debug] Show for WorkflowStatus[Out, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend WorkflowStatus with Show::{output, to_string}

///|
fn parse_i64_str(s : String) -> Int64? {
  let len = s.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  if s[0] == '-' {
    neg = true
    idx = 1
  } else if s[0] == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let mut acc = 0L
  while idx < len {
    let ch = s[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    idx = idx + 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn[A, E] encode_result_json(
  res : Result[A, E],
  encode_ok : (A) -> @json.Json,
  encode_err : (E) -> @json.Json,
) -> String {
  let obj : Map[String, @json.Json] = Map([])
  match res {
    Ok(a) => {
      obj["kind"] = @json.Json::string("ok")
      obj["v"] = encode_ok(a)
    }
    Err(e) => {
      obj["kind"] = @json.Json::string("err")
      obj["v"] = encode_err(e)
    }
  }
  @json.Json::object(obj).stringify()
}

///|
fn[A, E] decode_result_json(
  raw : String,
  decode_ok : (@json.Json) -> Result[A, String],
  decode_err : (@json.Json) -> Result[E, String],
) -> Result[Result[A, E], String] {
  let parsed = @json.parse(raw) catch {
    err => return Err("invalid workflow JSON: \{@debug.to_string(err)}")
  }
  match parsed {
    @json.Json::Object(obj) => {
      let kind = match obj.get("kind") {
        Some(@json.Json::String(s)) => s
        _ => return Err("missing kind field in workflow entry")
      }
      let v = match obj.get("v") {
        Some(x) => x
        None => @json.Json::null()
      }
      if kind == "ok" {
        match decode_ok(v) {
          Ok(a) => Ok(Ok(a))
          Err(msg) => Err(msg)
        }
      } else if kind == "err" {
        match decode_err(v) {
          Ok(e) => Ok(Err(e))
          Err(msg) => Err(msg)
        }
      } else {
        Err("unknown workflow entry kind: " + kind)
      }
    }
    _ => Err("expected JSON object in workflow entry")
  }
}

///|
/// Execution context passed to a running `Workflow` providing idempotent journaled
/// activities, durable clock sleeps, external signals, and durable queues.
pub struct WorkflowContext {
  priv store : @Persistence.KeyValueStore
  priv prefix : String
  priv run_id_ : String
  priv clock : @Async.AsyncClock
  priv signal_cond : @cond_var.Cond
  priv mut replayed_steps_ : Int32
  priv mut executed_steps_ : Int32
}

///|
/// Return the unique run identifier of this workflow execution.
pub fn WorkflowContext::run_id(self : WorkflowContext) -> String {
  self.run_id_
}

///|
/// Return the number of journaled steps satisfied from persisted state without re-executing.
pub fn WorkflowContext::replayed_steps(self : WorkflowContext) -> Int32 {
  self.replayed_steps_
}

///|
/// Return the number of journaled steps freshly executed during this invocation.
pub fn WorkflowContext::executed_steps(self : WorkflowContext) -> Int32 {
  self.executed_steps_
}

///|
fn WorkflowContext::step_key(self : WorkflowContext, key : String) -> String {
  self.prefix + "run:" + self.run_id_ + ":step:" + key
}

///|
fn WorkflowContext::sleep_key(self : WorkflowContext, key : String) -> String {
  self.prefix + "run:" + self.run_id_ + ":sleep:" + key
}

///|
fn WorkflowContext::sig_key(self : WorkflowContext, name : String) -> String {
  self.prefix + "run:" + self.run_id_ + ":sig:" + name
}

///|
fn WorkflowContext::queue_key(self : WorkflowContext, name : String) -> String {
  self.prefix + "run:" + self.run_id_ + ":queue:" + name
}

///|
fn WorkflowContext::qstep_key(self : WorkflowContext, key : String) -> String {
  self.prefix + "run:" + self.run_id_ + ":qstep:" + key
}

///|
/// Execute or replay `activity` under unique `step_key`.
/// If `step_key` is already persisted in the run journal, decodes and returns the cached
/// outcome immediately without re-executing `activity` (incrementing `replayed_steps`).
pub async fn[A, E] WorkflowContext::run_activity(
  self : WorkflowContext,
  step_key : String,
  activity : Activity[A, E],
) -> @Concurrent.Outcome[A, WorkflowError[E]] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("WorkflowContext::run_activity cancelled"),
    )
  }
  let full_key = self.step_key(step_key)
  match self.store.get(full_key) {
    Success(Some(raw)) =>
      match decode_result_json(raw, activity.decode_, activity.decode_err_) {
        Ok(Ok(val)) => {
          self.replayed_steps_ = self.replayed_steps_ + 1
          return @Concurrent.Outcome::Success(val)
        }
        Ok(Err(err)) => {
          self.replayed_steps_ = self.replayed_steps_ + 1
          return @Concurrent.Outcome::Failure(Domain(err))
        }
        Err(msg) => return @Concurrent.Outcome::Failure(Codec(msg))
      }
    Success(None) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }

  let retry_driver : ((Int64, E) -> Int64?)? = match
    activity.make_retry_driver {
    Some(mk) => Some(mk())
    None => None
  }
  let mut attempt = 1
  for ;; {
    let out = match
      (@async.handle_cancellation(() => (activity.run_)(attempt)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "Activity '\{activity.name_}' raised: \{@debug.to_string(err)}",
              location: "WorkflowContext::run_activity",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("Activity '\{activity.name_}' cancelled"),
        )
    }
    match out {
      Success(val) => {
        let encoded = encode_result_json(
          Ok(val),
          activity.encode_,
          activity.encode_err_,
        )
        match self.store.set(full_key, encoded) {
          Success(_) => {
            self.executed_steps_ = self.executed_steps_ + 1
            return @Concurrent.Outcome::Success(val)
          }
          Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
          FailureWithCleanup(se, cs) =>
            return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
          Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
          InterruptedWithCleanup(r, cs) =>
            return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
          Defect(d) => return @Concurrent.Outcome::Defect(d)
        }
      }
      Failure(err) => {
        match retry_driver {
          Some(step_fn) =>
            match step_fn(self.clock.now_ms(), err) {
              Some(delay_ms) => {
                if delay_ms > 0L {
                  if !self.clock.sleep_ms(delay_ms) {
                    return @Concurrent.Outcome::Interrupted(
                      UserRequested("Activity retry sleep cancelled"),
                    )
                  }
                }
                attempt = attempt + 1
                continue
              }
              None => ()
            }
          None => ()
        }
        let encoded = encode_result_json(
          Err(err),
          activity.encode_,
          activity.encode_err_,
        )
        match self.store.set(full_key, encoded) {
          Success(_) => {
            self.executed_steps_ = self.executed_steps_ + 1
            return @Concurrent.Outcome::Failure(Domain(err))
          }
          Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
          FailureWithCleanup(se, cs) =>
            return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
          Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
          InterruptedWithCleanup(r, cs) =>
            return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
          Defect(d) => return @Concurrent.Outcome::Defect(d)
        }
      }
      FailureWithCleanup(err, cs) =>
        return @Concurrent.Outcome::FailureWithCleanup(Domain(err), cs)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, cs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }
}

///|
/// Durable clock sleep keyed by `step_key`.
/// Persists the absolute `wake_at_ms` timestamp on first visit so replays after the
/// deadline complete immediately without sleeping again.
pub async fn[D : @Concurrent.ToDuration, E] WorkflowContext::sleep(
  self : WorkflowContext,
  step_key : String,
  duration : D,
) -> @Concurrent.Outcome[Unit, WorkflowError[E]] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("WorkflowContext::sleep cancelled"),
    )
  }
  let full_key = self.sleep_key(step_key)
  let wake_at_ms : Int64 = match self.store.get(full_key) {
    Success(Some(raw)) =>
      match parse_i64_str(raw) {
        Some(ts) => {
          let now = self.clock.now_ms()
          if now >= ts {
            self.replayed_steps_ = self.replayed_steps_ + 1
            return @Concurrent.Outcome::Success(())
          }
          ts
        }
        None =>
          return @Concurrent.Outcome::Failure(
            Codec("invalid durable sleep wake timestamp"),
          )
      }
    Success(None) => {
      let dur_ms = match duration.to_duration().to_millis() {
        Some(ms) => if ms < 0L { 0L } else { ms }
        None => 9_223_372_036_854_775_807L
      }
      let target = self.clock.now_ms() + dur_ms
      match self.store.set(full_key, target.to_string()) {
        Success(_) => target
        Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
        FailureWithCleanup(se, cs) =>
          return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
        Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
        InterruptedWithCleanup(r, cs) =>
          return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
        Defect(d) => return @Concurrent.Outcome::Defect(d)
      }
    }
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  let rem = wake_at_ms - self.clock.now_ms()
  if rem > 0L {
    if !self.clock.sleep_ms(rem) {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("WorkflowContext::sleep cancelled"),
      )
    }
  }
  self.executed_steps_ = self.executed_steps_ + 1
  @Concurrent.Outcome::Success(())
}

///|
/// Await external completion of `deferred`.
/// If the signal is already persisted in the store, decodes and returns it immediately.
/// When absent and `suspend_if_pending=true`, returns `Failure(WorkflowError::Suspended(...))`
/// so the workflow can pause durably and be resumed later once `complete_deferred` is called.
pub async fn[A, E] WorkflowContext::await_deferred(
  self : WorkflowContext,
  deferred : DurableDeferred[A, E],
  suspend_if_pending~ : Bool = false,
) -> @Concurrent.Outcome[A, WorkflowError[E]] noraise {
  let full_key = self.sig_key(deferred.name_)
  for ;; {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("WorkflowContext::await_deferred cancelled"),
      )
    }
    match self.store.get(full_key) {
      Success(Some(raw)) =>
        match decode_result_json(raw, deferred.decode_, deferred.decode_err_) {
          Ok(Ok(val)) => return @Concurrent.Outcome::Success(val)
          Ok(Err(err)) => return @Concurrent.Outcome::Failure(Domain(err))
          Err(msg) => return @Concurrent.Outcome::Failure(Codec(msg))
        }
      Success(None) =>
        if suspend_if_pending {
          return @Concurrent.Outcome::Failure(
            Suspended(reason="waiting for deferred: " + deferred.name_),
          )
        } else {
          let waited : Unit? = @async.handle_cancellation(() => {
            self.signal_cond.wait()
          }) catch {
            _ => None
          }
          if waited is None {
            return @Concurrent.Outcome::Interrupted(
              UserRequested("WorkflowContext::await_deferred cancelled"),
            )
          }
        }
      Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
      FailureWithCleanup(se, cs) =>
        return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, cs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }
}

///|
/// Append `item` to `queue` inside this workflow run's durable storage namespace.
pub async fn[A, E] WorkflowContext::offer_queue(
  self : WorkflowContext,
  queue : DurableQueue[A],
  item : A,
) -> @Concurrent.Outcome[Unit, WorkflowError[E]] noraise {
  let qkey = self.queue_key(queue.name_)
  let items : Array[@json.Json] = match self.store.get(qkey) {
    Success(None) => []
    Success(Some(raw)) =>
      match (@json.parse(raw) catch { _ => @json.Json::null() }) {
        @json.Json::Array(arr) => arr
        _ =>
          return @Concurrent.Outcome::Failure(
            Codec("DurableQueue corrupted JSON"),
          )
      }
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  items.push((queue.encode_)(item))
  self.store
  .set(qkey, @json.Json::array(items).stringify())
  .map_error(se => Store(se))
}

///|
/// Idempotently dequeue the next item from `queue` keyed by `step_key`.
/// Replaying `step_key` always returns the exact same `A?` item without re-popping the queue.
pub async fn[A, E] WorkflowContext::poll_queue(
  self : WorkflowContext,
  step_key : String,
  queue : DurableQueue[A],
) -> @Concurrent.Outcome[A?, WorkflowError[E]] noraise {
  let skey = self.qstep_key(step_key)
  match self.store.get(skey) {
    Success(Some(raw)) => {
      let parsed = @json.parse(raw) catch {
        err =>
          return @Concurrent.Outcome::Failure(
            Codec("poll_queue journal invalid JSON: \{@debug.to_string(err)}"),
          )
      }
      match parsed {
        @json.Json::Object(obj) =>
          match obj.get("present") {
            Some(@json.Json::True) =>
              match obj.get("v") {
                Some(vj) =>
                  match (queue.decode_)(vj) {
                    Ok(v) => {
                      self.replayed_steps_ = self.replayed_steps_ + 1
                      return @Concurrent.Outcome::Success(Some(v))
                    }
                    Err(msg) => return @Concurrent.Outcome::Failure(Codec(msg))
                  }
                None =>
                  return @Concurrent.Outcome::Failure(
                    Codec("poll_queue missing v"),
                  )
              }
            _ => {
              self.replayed_steps_ = self.replayed_steps_ + 1
              return @Concurrent.Outcome::Success(None)
            }
          }
        _ =>
          return @Concurrent.Outcome::Failure(
            Codec("poll_queue journal expected object"),
          )
      }
    }
    Success(None) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }

  let qkey = self.queue_key(queue.name_)
  let items : Array[@json.Json] = match self.store.get(qkey) {
    Success(None) => []
    Success(Some(raw)) =>
      match (@json.parse(raw) catch { _ => @json.Json::null() }) {
        @json.Json::Array(arr) => arr
        _ =>
          return @Concurrent.Outcome::Failure(
            Codec("DurableQueue corrupted JSON"),
          )
      }
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }

  if items.is_empty() {
    let rec : Map[String, @json.Json] = Map([])
    rec["present"] = @json.Json::boolean(false)
    match self.store.set(skey, @json.Json::object(rec).stringify()) {
      Success(_) => {
        self.executed_steps_ = self.executed_steps_ + 1
        return @Concurrent.Outcome::Success(None)
      }
      Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
      FailureWithCleanup(se, cs) =>
        return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
      Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, cs) =>
        return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
      Defect(d) => return @Concurrent.Outcome::Defect(d)
    }
  }

  let head_json = items[0]
  let decoded = match (queue.decode_)(head_json) {
    Ok(v) => v
    Err(msg) => return @Concurrent.Outcome::Failure(Codec(msg))
  }
  let rest : Array[@json.Json] = []
  for i in 1..<items.length() {
    rest.push(items[i])
  }
  match self.store.set(qkey, @json.Json::array(rest).stringify()) {
    Success(_) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  let rec : Map[String, @json.Json] = Map([])
  rec["present"] = @json.Json::boolean(true)
  rec["v"] = head_json
  match self.store.set(skey, @json.Json::object(rec).stringify()) {
    Success(_) => {
      self.executed_steps_ = self.executed_steps_ + 1
      @Concurrent.Outcome::Success(Some(decoded))
    }
    Failure(se) => @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Durable workflow definition pairing typed input/output/error JSON codecs with
/// an async orchestration body receiving `(WorkflowContext, In)`.
pub struct Workflow[In, Out, E] {
  priv name_ : String
  priv encode_in_ : (In) -> @json.Json
  priv decode_in_ : (@json.Json) -> Result[In, String]
  priv encode_out_ : (Out) -> @json.Json
  priv decode_out_ : (@json.Json) -> Result[Out, String]
  priv encode_err_ : (E) -> @json.Json
  priv decode_err_ : (@json.Json) -> Result[E, String]
  priv execute_ : async (WorkflowContext, In) -> @Concurrent.Outcome[
    Out,
    WorkflowError[E],
  ]
}

///|
/// Construct a `Workflow[In, Out, E]`.
#alias(new)
pub fn[In, Out, E] Workflow::make(
  name~ : String,
  encode_in~ : (In) -> @json.Json,
  decode_in~ : (@json.Json) -> Result[In, String],
  encode_out~ : (Out) -> @json.Json,
  decode_out~ : (@json.Json) -> Result[Out, String],
  encode_err~ : (E) -> @json.Json,
  decode_err~ : (@json.Json) -> Result[E, String],
  execute~ : async (WorkflowContext, In) -> @Concurrent.Outcome[
    Out,
    WorkflowError[E],
  ],
) -> Workflow[In, Out, E] {
  {
    name_: name,
    encode_in_: encode_in,
    decode_in_: decode_in,
    encode_out_: encode_out,
    decode_out_: decode_out,
    encode_err_: encode_err,
    decode_err_: decode_err,
    execute_: execute,
  }
}

///|
/// Return the workflow's diagnostic name.
pub fn[In, Out, E] Workflow::name(self : Workflow[In, Out, E]) -> String {
  self.name_
}

///|
/// Durable workflow execution engine backed by `@Persistence.KeyValueStore`.
/// Survives restarts: constructing a new `WorkflowEngine` over the same store and
/// calling `resume` replays all completed steps from the journal without re-running them.
pub struct WorkflowEngine {
  priv store : @Persistence.KeyValueStore
  priv prefix : String
  priv clock : @Async.AsyncClock
  priv signal_cond : @cond_var.Cond
}

///|
/// Construct a `WorkflowEngine` persisting all workflow journals under `prefix` in `store`.
#alias(new)
pub fn WorkflowEngine::make(
  store : @Persistence.KeyValueStore,
  prefix~ : String = "workflow:",
  clock? : @Async.AsyncClock,
) -> WorkflowEngine {
  {
    store,
    prefix,
    clock: clock.unwrap_or(@Async.AsyncClock::live()),
    signal_cond: @cond_var.Cond(),
  }
}

///|
fn WorkflowEngine::runs_key(self : WorkflowEngine) -> String {
  self.prefix + "runs"
}

///|
fn WorkflowEngine::input_key(self : WorkflowEngine, run_id : String) -> String {
  self.prefix + "run:" + run_id + ":input"
}

///|
fn WorkflowEngine::status_key(self : WorkflowEngine, run_id : String) -> String {
  self.prefix + "run:" + run_id + ":status"
}

///|
fn WorkflowEngine::sig_key(
  self : WorkflowEngine,
  run_id : String,
  name : String,
) -> String {
  self.prefix + "run:" + run_id + ":sig:" + name
}

///|
fn WorkflowEngine::queue_key(
  self : WorkflowEngine,
  run_id : String,
  name : String,
) -> String {
  self.prefix + "run:" + run_id + ":queue:" + name
}

///|
fn[Out, E] encode_status(
  st : WorkflowStatus[Out, E],
  encode_out : (Out) -> @json.Json,
  encode_err : (E) -> @json.Json,
) -> String {
  let obj : Map[String, @json.Json] = Map([])
  match st {
    Running => obj["kind"] = @json.Json::string("running")
    Suspended(reason) => {
      obj["kind"] = @json.Json::string("suspended")
      obj["reason"] = @json.Json::string(reason)
    }
    Completed(out) => {
      obj["kind"] = @json.Json::string("completed")
      obj["v"] = encode_out(out)
    }
    Failed(err) => {
      obj["kind"] = @json.Json::string("failed")
      obj["v"] = encode_err(err)
    }
    Cancelled(reason) => {
      obj["kind"] = @json.Json::string("cancelled")
      obj["reason"] = @json.Json::string(reason)
    }
  }
  @json.Json::object(obj).stringify()
}

///|
fn[Out, E] decode_status(
  raw : String,
  decode_out : (@json.Json) -> Result[Out, String],
  decode_err : (@json.Json) -> Result[E, String],
) -> Result[WorkflowStatus[Out, E], @Persistence.StoreError] {
  let parsed = @json.parse(raw) catch {
    err =>
      return Err(
        @Persistence.StoreError::CodecError(
          "invalid workflow status JSON: \{@debug.to_string(err)}",
        ),
      )
  }
  match parsed {
    @json.Json::Object(obj) =>
      match obj.get("kind") {
        Some(@json.Json::String("running")) => Ok(Running)
        Some(@json.Json::String("suspended")) => {
          let r = match obj.get("reason") {
            Some(@json.Json::String(s)) => s
            _ => ""
          }
          Ok(Suspended(r))
        }
        Some(@json.Json::String("cancelled")) => {
          let r = match obj.get("reason") {
            Some(@json.Json::String(s)) => s
            _ => ""
          }
          Ok(Cancelled(r))
        }
        Some(@json.Json::String("completed")) =>
          match obj.get("v") {
            Some(v) =>
              match decode_out(v) {
                Ok(out) => Ok(Completed(out))
                Err(msg) => Err(@Persistence.StoreError::CodecError(msg))
              }
            None =>
              Err(
                @Persistence.StoreError::CodecError(
                  "missing completed output value",
                ),
              )
          }
        Some(@json.Json::String("failed")) =>
          match obj.get("v") {
            Some(v) =>
              match decode_err(v) {
                Ok(e) => Ok(Failed(e))
                Err(msg) => Err(@Persistence.StoreError::CodecError(msg))
              }
            None =>
              Err(
                @Persistence.StoreError::CodecError(
                  "missing failed error value",
                ),
              )
          }
        _ =>
          Err(
            @Persistence.StoreError::CodecError("unknown workflow status kind"),
          )
      }
    _ =>
      Err(
        @Persistence.StoreError::CodecError("workflow status expected object"),
      )
  }
}

///|
async fn WorkflowEngine::register_run_id(
  self : WorkflowEngine,
  run_id : String,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  match self.list_run_ids() {
    Success(ids) => {
      for existing in ids {
        if existing == run_id {
          return @Concurrent.Outcome::Success(())
        }
      }
      ids.push(run_id)
      let arr : Array[@json.Json] = Array(capacity=ids.length())
      for id in ids {
        arr.push(@json.Json::string(id))
      }
      self.store.set(self.runs_key(), @json.Json::array(arr).stringify())
    }
    Failure(se) => @Concurrent.Outcome::Failure(se)
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(se, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
async fn[In, Out, E] WorkflowEngine::execute_run(
  self : WorkflowEngine,
  workflow : Workflow[In, Out, E],
  run_id : String,
  input : In,
) -> @Concurrent.Outcome[WorkflowStatus[Out, E], WorkflowError[E]] noraise {
  match
    self.store.set(
      self.status_key(run_id),
      encode_status(
        (Running : WorkflowStatus[Out, E]),
        workflow.encode_out_,
        workflow.encode_err_,
      ),
    ) {
    Success(_) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }

  let ctx : WorkflowContext = {
    store: self.store,
    prefix: self.prefix,
    run_id_: run_id,
    clock: self.clock,
    signal_cond: self.signal_cond,
    replayed_steps_: 0,
    executed_steps_: 0,
  }
  let res = match
    (@async.handle_cancellation(() => (workflow.execute_)(ctx, input)) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "Workflow '\{workflow.name_}' raised: \{@debug.to_string(err)}",
            location: "WorkflowEngine::execute_run",
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("Workflow '\{workflow.name_}' cancelled"),
      )
  }
  let final_status : WorkflowStatus[Out, E] = match res {
    Success(out) => Completed(out)
    Failure(Domain(err)) => Failed(err)
    Failure(Suspended(reason~)) => Suspended(reason)
    Failure(Cancelled(reason)) => Cancelled(reason)
    Failure(Store(se)) => return @Concurrent.Outcome::Failure(Store(se))
    Failure(Codec(msg)) => return @Concurrent.Outcome::Failure(Codec(msg))
    FailureWithCleanup(e, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(e, cs)
    Interrupted(r) => Cancelled("interrupted: \{r}")
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  match
    self.store.set(
      self.status_key(run_id),
      encode_status(final_status, workflow.encode_out_, workflow.encode_err_),
    ) {
    Success(_) => @Concurrent.Outcome::Success(final_status)
    Failure(se) => @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Start a new durable workflow run under `run_id` with `input`.
/// If `run_id` has already completed or failed, returns the persisted terminal status idempotently.
pub async fn[In, Out, E] WorkflowEngine::start(
  self : WorkflowEngine,
  workflow : Workflow[In, Out, E],
  run_id~ : String,
  input~ : In,
) -> @Concurrent.Outcome[WorkflowStatus[Out, E], WorkflowError[E]] noraise {
  match self.status(workflow, run_id~) {
    Success(Some(Completed(out))) =>
      return @Concurrent.Outcome::Success(Completed(out))
    Success(Some(Failed(err))) =>
      return @Concurrent.Outcome::Success(Failed(err))
    Success(Some(Cancelled(r))) =>
      return @Concurrent.Outcome::Success(Cancelled(r))
    Success(_) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  match self.register_run_id(run_id) {
    Success(_) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  let encoded_in = (workflow.encode_in_)(input).stringify()
  match self.store.set(self.input_key(run_id), encoded_in) {
    Success(_) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  self.execute_run(workflow, run_id, input)
}

///|
/// Resume an existing workflow run `run_id` by loading its persisted input and replaying
/// all already-journaled steps without re-executing them.
pub async fn[In, Out, E] WorkflowEngine::resume_run(
  self : WorkflowEngine,
  workflow : Workflow[In, Out, E],
  run_id~ : String,
) -> @Concurrent.Outcome[WorkflowStatus[Out, E], WorkflowError[E]] noraise {
  match self.status(workflow, run_id~) {
    Success(Some(Completed(out))) =>
      return @Concurrent.Outcome::Success(Completed(out))
    Success(Some(Failed(err))) =>
      return @Concurrent.Outcome::Success(Failed(err))
    Success(Some(Cancelled(r))) =>
      return @Concurrent.Outcome::Success(Cancelled(r))
    Success(_) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  match self.store.get(self.input_key(run_id)) {
    Success(None) =>
      @Concurrent.Outcome::Failure(
        Store(@Persistence.StoreError::NotFound("workflow run: " + run_id)),
      )
    Success(Some(raw)) => {
      let parsed = @json.parse(raw) catch {
        err =>
          return @Concurrent.Outcome::Failure(
            Codec("invalid workflow input JSON: \{@debug.to_string(err)}"),
          )
      }
      match (workflow.decode_in_)(parsed) {
        Ok(input) => self.execute_run(workflow, run_id, input)
        Err(msg) => @Concurrent.Outcome::Failure(Codec(msg))
      }
    }
    Failure(se) => @Concurrent.Outcome::Failure(Store(se))
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(Store(se), cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Durably complete external signal `deferred` for `run_id`, returning `true` if this
/// call wrote the signal (or `false` if it was already completed).
pub async fn[A, E] WorkflowEngine::complete_deferred(
  self : WorkflowEngine,
  run_id~ : String,
  deferred : DurableDeferred[A, E],
  value : Result[A, E],
) -> @Concurrent.Outcome[Bool, @Persistence.StoreError] noraise {
  let key = self.sig_key(run_id, deferred.name_)
  match self.store.has(key) {
    Success(true) => return @Concurrent.Outcome::Success(false)
    Success(false) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(se)
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(se, cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  let encoded = encode_result_json(
    value,
    deferred.encode_,
    deferred.encode_err_,
  )
  match self.store.set(key, encoded) {
    Success(_) => {
      self.signal_cond.broadcast()
      @Concurrent.Outcome::Success(true)
    }
    Failure(se) => @Concurrent.Outcome::Failure(se)
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(se, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Append `item` to durable inbox `queue` for `run_id`.
pub async fn[A] WorkflowEngine::send_queue(
  self : WorkflowEngine,
  run_id~ : String,
  queue : DurableQueue[A],
  item : A,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let qkey = self.queue_key(run_id, queue.name_)
  let items : Array[@json.Json] = match self.store.get(qkey) {
    Success(None) => []
    Success(Some(raw)) =>
      match (@json.parse(raw) catch { _ => @json.Json::null() }) {
        @json.Json::Array(arr) => arr
        _ =>
          return @Concurrent.Outcome::Failure(
            @Persistence.StoreError::CodecError("DurableQueue corrupted JSON"),
          )
      }
    Failure(se) => return @Concurrent.Outcome::Failure(se)
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(se, cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  items.push((queue.encode_)(item))
  self.store.set(qkey, @json.Json::array(items).stringify())
}

///|
/// Mark workflow run `run_id` as durably `Cancelled(reason)`.
pub async fn WorkflowEngine::cancel(
  self : WorkflowEngine,
  run_id~ : String,
  reason~ : String = "cancelled",
) -> @Concurrent.Outcome[Bool, @Persistence.StoreError] noraise {
  let skey = self.status_key(run_id)
  match self.store.has(skey) {
    Success(false) => return @Concurrent.Outcome::Success(false)
    Success(true) => ()
    Failure(se) => return @Concurrent.Outcome::Failure(se)
    FailureWithCleanup(se, cs) =>
      return @Concurrent.Outcome::FailureWithCleanup(se, cs)
    Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => return @Concurrent.Outcome::Defect(d)
  }
  let obj : Map[String, @json.Json] = Map([])
  obj["kind"] = @json.Json::string("cancelled")
  obj["reason"] = @json.Json::string(reason)
  self.store.set(skey, @json.Json::object(obj).stringify()).map(_ => true)
}

///|
/// Read the persisted `WorkflowStatus[Out, E]` for `run_id`, or `None` if unknown.
pub async fn[In, Out, E] WorkflowEngine::status(
  self : WorkflowEngine,
  workflow : Workflow[In, Out, E],
  run_id~ : String,
) -> @Concurrent.Outcome[WorkflowStatus[Out, E]?, @Persistence.StoreError] noraise {
  match self.store.get(self.status_key(run_id)) {
    Success(None) => @Concurrent.Outcome::Success(None)
    Success(Some(raw)) =>
      match decode_status(raw, workflow.decode_out_, workflow.decode_err_) {
        Ok(st) => @Concurrent.Outcome::Success(Some(st))
        Err(se) => @Concurrent.Outcome::Failure(se)
      }
    Failure(se) => @Concurrent.Outcome::Failure(se)
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(se, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}

///|
/// Return all workflow run IDs registered in this engine's store namespace.
pub async fn WorkflowEngine::list_run_ids(
  self : WorkflowEngine,
) -> @Concurrent.Outcome[Array[String], @Persistence.StoreError] noraise {
  match self.store.get(self.runs_key()) {
    Success(None) => @Concurrent.Outcome::Success([])
    Success(Some(raw)) => {
      let parsed = @json.parse(raw) catch {
        err =>
          return @Concurrent.Outcome::Failure(
            @Persistence.StoreError::CodecError(
              "invalid runs index JSON: \{@debug.to_string(err)}",
            ),
          )
      }
      match parsed {
        @json.Json::Array(arr) => {
          let out : Array[String] = []
          for item in arr {
            match item {
              @json.Json::String(s) => out.push(s)
              _ => ()
            }
          }
          @Concurrent.Outcome::Success(out)
        }
        _ =>
          @Concurrent.Outcome::Failure(
            @Persistence.StoreError::CodecError("runs index expected array"),
          )
      }
    }
    Failure(se) => @Concurrent.Outcome::Failure(se)
    FailureWithCleanup(se, cs) =>
      @Concurrent.Outcome::FailureWithCleanup(se, cs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, cs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
  }
}
