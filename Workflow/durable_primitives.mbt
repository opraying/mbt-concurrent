/// - **Overlay**: raii-async — Durable workflow primitives: journaled `Activity[A, E]`, external `DurableDeferred[A, E]`, and idempotent `DurableQueue[A]`.

///|
/// Journaled durable unit of side-effecting work with JSON result/error codecs
/// and optional `@Schedule.StepSchedule` retry policy.
pub struct Activity[A, E] {
  priv name_ : String
  priv encode_ : (A) -> @json.Json
  priv decode_ : (@json.Json) -> Result[A, String]
  priv encode_err_ : (E) -> @json.Json
  priv decode_err_ : (@json.Json) -> Result[E, String]
  priv run_ : async (Int32) -> @Concurrent.Outcome[A, E]
  priv make_retry_driver : (() -> (Int64, E) -> Int64?)?
}

///|
/// Construct a durable `Activity[A, E]` with JSON codecs for both success values and typed errors.
#alias(new)
pub fn[A, E] Activity::make(
  name~ : String,
  encode~ : (A) -> @json.Json,
  decode~ : (@json.Json) -> Result[A, String],
  encode_err~ : (E) -> @json.Json,
  decode_err~ : (@json.Json) -> Result[E, String],
  run~ : async (Int32) -> @Concurrent.Outcome[A, E],
) -> Activity[A, E] {
  {
    name_: name,
    encode_: encode,
    decode_: decode,
    encode_err_: encode_err,
    decode_err_: decode_err,
    run_: run,
    make_retry_driver: None,
  }
}

///|
/// Return the diagnostic name of this `Activity`.
pub fn[A, E] Activity::name(self : Activity[A, E]) -> String {
  self.name_
}

///|
/// Attach a `@Schedule.StepSchedule[Out, E]` retry policy to this `Activity`.
pub fn[A, E, Out] Activity::with_retry(
  self : Activity[A, E],
  schedule : @Schedule.StepSchedule[Out, E],
) -> Activity[A, E] {
  let make_driver : () -> (Int64, E) -> Int64? = () => {
    let driver = schedule.to_driver()
    (now_ms, err) => driver.step(now_ms, err).delay_ms()
  }
  {
    name_: self.name_,
    encode_: self.encode_,
    decode_: self.decode_,
    encode_err_: self.encode_err_,
    decode_err_: self.decode_err_,
    run_: self.run_,
    make_retry_driver: Some(make_driver),
  }
}

///|
/// Named durable external signal handle that can be completed out-of-band by
/// `WorkflowEngine::complete_deferred` and awaited across restarts via `WorkflowContext::await_deferred`.
pub struct DurableDeferred[A, E] {
  priv name_ : String
  priv encode_ : (A) -> @json.Json
  priv decode_ : (@json.Json) -> Result[A, String]
  priv encode_err_ : (E) -> @json.Json
  priv decode_err_ : (@json.Json) -> Result[E, String]
}

///|
/// Construct a named `DurableDeferred[A, E]` signal handle.
#alias(new)
pub fn[A, E] DurableDeferred::make(
  name~ : String,
  encode~ : (A) -> @json.Json,
  decode~ : (@json.Json) -> Result[A, String],
  encode_err~ : (E) -> @json.Json,
  decode_err~ : (@json.Json) -> Result[E, String],
) -> DurableDeferred[A, E] {
  {
    name_: name,
    encode_: encode,
    decode_: decode,
    encode_err_: encode_err,
    decode_err_: decode_err,
  }
}

///|
/// Return the signal name of this `DurableDeferred`.
pub fn[A, E] DurableDeferred::name(self : DurableDeferred[A, E]) -> String {
  self.name_
}

///|
/// Named durable inbox queue handle persisted inside a workflow run's storage namespace.
pub struct DurableQueue[A] {
  priv name_ : String
  priv encode_ : (A) -> @json.Json
  priv decode_ : (@json.Json) -> Result[A, String]
}

///|
/// Construct a named `DurableQueue[A]` handle.
#alias(new)
pub fn[A] DurableQueue::make(
  name~ : String,
  encode~ : (A) -> @json.Json,
  decode~ : (@json.Json) -> Result[A, String],
) -> DurableQueue[A] {
  { name_: name, encode_: encode, decode_: decode, }
}

///|
/// Return the queue name of this `DurableQueue`.
pub fn[A] DurableQueue::name(self : DurableQueue[A]) -> String {
  self.name_
}
