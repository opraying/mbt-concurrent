/// - **Overlay**: higher-order — User-extensible typed `Env` references (`EnvRef[T]`, Effect v4 `Context.Reference` / `References`), plus logging and tracing context carried by the immutable `Env`.

///|
let next_env_ref_id : Ref[UInt64] = { val: 1UL, }

///|
let bit_current_concurrency : UInt64 = 1UL << 0

///|
let bit_current_log_level : UInt64 = 1UL << 1

///|
let bit_minimum_log_level : UInt64 = 1UL << 2

///|
let bit_current_log_annotations : UInt64 = 1UL << 3

///|
let bit_current_log_spans : UInt64 = 1UL << 4

///|
let bit_tracer_enabled : UInt64 = 1UL << 5

///|
let bit_tracer_span_annotations : UInt64 = 1UL << 6

///|
let bit_tracer_span_links : UInt64 = 1UL << 7

///|
let bit_max_ops_before_yield : UInt64 = 1UL << 8

///|
let bit_prevent_scheduler_yield : UInt64 = 1UL << 9

///|
let bit_tracer_timing_enabled : UInt64 = 1UL << 10

///|
let bit_unhandled_log_level : UInt64 = 1UL << 11

///|
let bit_log_to_stderr : UInt64 = 1UL << 12

///|
let bit_current_stack_frame : UInt64 = 1UL << 13

///|
let bit_current_loggers : UInt64 = 1UL << 14

///|
fn clear_builtin_bit(mask : UInt64, bit : UInt64) -> UInt64 {
  mask & (bit ^ 0xFFFF_FFFF_FFFF_FFFFUL)
}

///|
/// Typed, defaulted key into an `Env` (Effect v4 `Context.Reference`).
/// `env.get(key)` returns the value installed with `env.with_ref(key, value)`, or the
/// key's default when the `Env` carries no override. Because `Env` is immutable and
/// passed explicitly, every override is locally scoped to the `Env` copy it was made on.
pub struct EnvRef[T] {
  priv name_val : String
  priv getter : (Env) -> T
  priv setter : (Env, T) -> Env
  priv has_override : (Env) -> Bool
  priv unsetter : (Env) -> Env
}

///|
/// Create a new user-defined `EnvRef[T]` named `name` whose value is `default_value`
/// in every `Env` that does not override it. Each call creates a distinct key, even
/// when two keys share the same `name`.
#alias(new)
pub fn[T] EnvRef::make(name : String, default_value : T) -> EnvRef[T] {
  let id = next_env_ref_id.val
  next_env_ref_id.val = id + 1UL
  // Zero-FFI universal slot: an override is stored as a closure that deposits its
  // typed value into this key's private cell.
  let slot : Ref[T?] = { val: None, }
  {
    name_val: name,
    getter: env => {
      let mut i = env.refs_val.length()
      while i > 0 {
        i = i - 1
        let (entry_id, inject) = env.refs_val[i]
        if entry_id == id {
          slot.val = None
          inject()
          match slot.val {
            Some(v) => {
              slot.val = None
              return v
            }
            None => ()
          }
        }
      }
      default_value
    },
    setter: (env, value) => {
      let next : Array[(UInt64, () -> Unit)] = []
      for entry in env.refs_val {
        if entry.0 != id {
          next.push(entry)
        }
      }
      next.push((id, () => slot.val = Some(value)))
      { ..env, refs_val: next, }
    },
    has_override: env => {
      for entry in env.refs_val {
        if entry.0 == id {
          return true
        }
      }
      false
    },
    unsetter: env => {
      let next : Array[(UInt64, () -> Unit)] = []
      for entry in env.refs_val {
        if entry.0 != id {
          next.push(entry)
        }
      }
      { ..env, refs_val: next, }
    },
  }
}

///|
/// Return the diagnostic name this `EnvRef[T]` was created with.
pub fn[T] EnvRef::name(self : EnvRef[T]) -> String {
  self.name_val
}

///|
/// Built-in reference to the default `Concurrency` policy (Effect `References.CurrentConcurrency`).
/// Shares storage with `Env::concurrency` / `Env::with_concurrency`.
pub let current_concurrency : EnvRef[Concurrency] = {
  name_val: "current_concurrency",
  getter: env => env.concurrency_val,
  setter: (env, value) => {
    ..env,
    concurrency_val: value,
    overridden_builtins_val: env.overridden_builtins_val |
    bit_current_concurrency,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_current_concurrency) != 0UL
  },
  unsetter: env => {
    ..env,
    concurrency_val: Unbounded,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_current_concurrency,
    ),
  },
}

///|
/// Built-in reference to the level used by `Env::log` (Effect `References.CurrentLogLevel`, default `Info`).
pub let current_log_level : EnvRef[@Observe.LogLevel] = {
  name_val: "current_log_level",
  getter: env => env.current_log_level_val,
  setter: (env, value) => {
    ..env,
    current_log_level_val: value,
    overridden_builtins_val: env.overridden_builtins_val | bit_current_log_level,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_current_log_level) != 0UL
  },
  unsetter: env => {
    ..env,
    current_log_level_val: Info,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_current_log_level,
    ),
  },
}

///|
/// Built-in reference to the minimum level emitted by the `Env::log*` helpers
/// (Effect `References.MinimumLogLevel`). Defaults to `Trace` so every entry reaches
/// the installed `Logger`, which may filter further.
pub let minimum_log_level : EnvRef[@Observe.LogLevel] = {
  name_val: "minimum_log_level",
  getter: env => env.minimum_log_level_val,
  setter: (env, value) => {
    ..env,
    minimum_log_level_val: value,
    overridden_builtins_val: env.overridden_builtins_val | bit_minimum_log_level,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_minimum_log_level) != 0UL
  },
  unsetter: env => {
    ..env,
    minimum_log_level_val: Trace,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_minimum_log_level,
    ),
  },
}

///|
/// Built-in reference to the annotations appended to every entry logged through the
/// `Env::log*` helpers (Effect `References.CurrentLogAnnotations`).
pub let current_log_annotations : EnvRef[Array[(String, String)]] = {
  name_val: "current_log_annotations",
  getter: env => env.log_annotations_val.copy(),
  setter: (env, value) => {
    ..env,
    log_annotations_val: value.copy(),
    overridden_builtins_val: env.overridden_builtins_val |
    bit_current_log_annotations,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_current_log_annotations) != 0UL
  },
  unsetter: env => {
    ..env,
    log_annotations_val: [],
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_current_log_annotations,
    ),
  },
}

///|
/// Built-in reference to the active log spans as `(label, start_ms)` pairs
/// (Effect `References.CurrentLogSpans`).
pub let current_log_spans : EnvRef[Array[(String, Int64)]] = {
  name_val: "current_log_spans",
  getter: env => env.log_spans_val.copy(),
  setter: (env, value) => {
    ..env,
    log_spans_val: value.copy(),
    overridden_builtins_val: env.overridden_builtins_val | bit_current_log_spans,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_current_log_spans) != 0UL
  },
  unsetter: env => {
    ..env,
    log_spans_val: [],
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_current_log_spans,
    ),
  },
}

///|
/// Built-in reference controlling whether `Env::in_span` / `Env::make_span` record spans on
/// the installed `Tracer` (Effect `References.TracerEnabled`, default `true`).
pub let tracer_enabled : EnvRef[Bool] = {
  name_val: "tracer_enabled",
  getter: env => env.tracer_enabled_val,
  setter: (env, value) => {
    ..env,
    tracer_enabled_val: value,
    overridden_builtins_val: env.overridden_builtins_val | bit_tracer_enabled,
  },
  has_override: env => (env.overridden_builtins_val & bit_tracer_enabled) != 0UL,
  unsetter: env => {
    ..env,
    tracer_enabled_val: true,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_tracer_enabled,
    ),
  },
}

///|
/// Built-in reference to the attributes added to every span created through this `Env`
/// (Effect `References.TracerSpanAnnotations`).
pub let tracer_span_annotations : EnvRef[Array[(String, String)]] = {
  name_val: "tracer_span_annotations",
  getter: env => env.span_annotations_val.copy(),
  setter: (env, value) => {
    ..env,
    span_annotations_val: value.copy(),
    overridden_builtins_val: env.overridden_builtins_val |
    bit_tracer_span_annotations,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_tracer_span_annotations) != 0UL
  },
  unsetter: env => {
    ..env,
    span_annotations_val: [],
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_tracer_span_annotations,
    ),
  },
}

///|
/// Built-in reference to the links added to every span created through this `Env`
/// (Effect `References.TracerSpanLinks`).
pub let tracer_span_links : EnvRef[Array[@Observe.SpanLink]] = {
  name_val: "tracer_span_links",
  getter: env => env.span_links_val.copy(),
  setter: (env, value) => {
    ..env,
    span_links_val: value.copy(),
    overridden_builtins_val: env.overridden_builtins_val | bit_tracer_span_links,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_tracer_span_links) != 0UL
  },
  unsetter: env => {
    ..env,
    span_links_val: [],
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_tracer_span_links,
    ),
  },
}

///|
/// Built-in reference to the maximum number of operations a fiber performs before
/// yielding to the scheduler (Effect `Scheduler.MaxOpsBeforeYield`, default `2048`).
pub let max_ops_before_yield : EnvRef[Int32] = {
  name_val: "max_ops_before_yield",
  getter: env => env.max_ops_before_yield_val,
  setter: (env, value) => {
    ..env,
    max_ops_before_yield_val: value,
    overridden_builtins_val: env.overridden_builtins_val |
    bit_max_ops_before_yield,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_max_ops_before_yield) != 0UL
  },
  unsetter: env => {
    ..env,
    max_ops_before_yield_val: 2048,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_max_ops_before_yield,
    ),
  },
}

///|
/// Built-in reference controlling whether scheduler yield checks are bypassed
/// (Effect `Scheduler.PreventSchedulerYield`, default `false`).
pub let prevent_scheduler_yield : EnvRef[Bool] = {
  name_val: "prevent_scheduler_yield",
  getter: env => env.prevent_scheduler_yield_val,
  setter: (env, value) => {
    ..env,
    prevent_scheduler_yield_val: value,
    overridden_builtins_val: env.overridden_builtins_val |
    bit_prevent_scheduler_yield,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_prevent_scheduler_yield) != 0UL
  },
  unsetter: env => {
    ..env,
    prevent_scheduler_yield_val: false,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_prevent_scheduler_yield,
    ),
  },
}

///|
/// Built-in reference controlling whether trace span timing is recorded
/// (Effect `References.TracerTimingEnabled`, default `true`). Shares storage with
/// `Env::tracer_timing_enabled` / `Env::with_tracer_timing`.
pub let tracer_timing_enabled : EnvRef[Bool] = {
  name_val: "tracer_timing_enabled",
  getter: env => env.tracer_timing_enabled_val,
  setter: (env, value) => {
    ..env,
    tracer_timing_enabled_val: value,
    overridden_builtins_val: env.overridden_builtins_val |
    bit_tracer_timing_enabled,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_tracer_timing_enabled) != 0UL
  },
  unsetter: env => {
    ..env,
    tracer_timing_enabled_val: true,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_tracer_timing_enabled,
    ),
  },
}

///|
/// Built-in reference to the log severity used for unhandled background errors
/// (Effect `References.UnhandledLogLevel`, default `Some(Debug)`).
pub let unhandled_log_level : EnvRef[@Observe.LogLevel?] = {
  name_val: "unhandled_log_level",
  getter: env => env.unhandled_log_level_val,
  setter: (env, value) => {
    ..env,
    unhandled_log_level_val: value,
    overridden_builtins_val: env.overridden_builtins_val |
    bit_unhandled_log_level,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_unhandled_log_level) != 0UL
  },
  unsetter: env => {
    ..env,
    unhandled_log_level_val: Some(@Observe.LogLevel::Debug),
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_unhandled_log_level,
    ),
  },
}

///|
/// Built-in reference controlling whether built-in console loggers write to stderr
/// (Effect `References.LogToStderr`, default `false`).
pub let log_to_stderr : EnvRef[Bool] = {
  name_val: "log_to_stderr",
  getter: env => env.log_to_stderr_val,
  setter: (env, value) => {
    ..env,
    log_to_stderr_val: value,
    overridden_builtins_val: env.overridden_builtins_val | bit_log_to_stderr,
  },
  has_override: env => (env.overridden_builtins_val & bit_log_to_stderr) != 0UL,
  unsetter: env => {
    ..env,
    log_to_stderr_val: false,
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_log_to_stderr,
    ),
  },
}

///|
/// Built-in reference to the diagnostic stack-frame labels captured on this `Env`
/// (Effect `References.CurrentStackFrame`, default `[]`).
pub let current_stack_frame : EnvRef[Array[String]] = {
  name_val: "current_stack_frame",
  getter: env => env.current_stack_frame_val.copy(),
  setter: (env, value) => {
    ..env,
    current_stack_frame_val: value.copy(),
    overridden_builtins_val: env.overridden_builtins_val |
    bit_current_stack_frame,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_current_stack_frame) != 0UL
  },
  unsetter: env => {
    ..env,
    current_stack_frame_val: [],
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_current_stack_frame,
    ),
  },
}

///|
/// Built-in reference to the extra loggers registered on this `Env`
/// (Effect `References.CurrentLoggers`, default `[]`).
pub let current_loggers : EnvRef[Array[@Observe.Logger]] = {
  name_val: "current_loggers",
  getter: env => env.current_loggers_val.copy(),
  setter: (env, value) => {
    ..env,
    current_loggers_val: value.copy(),
    overridden_builtins_val: env.overridden_builtins_val | bit_current_loggers,
  },
  has_override: env => {
    (env.overridden_builtins_val & bit_current_loggers) != 0UL
  },
  unsetter: env => {
    ..env,
    current_loggers_val: [],
    overridden_builtins_val: clear_builtin_bit(
      env.overridden_builtins_val,
      bit_current_loggers,
    ),
  },
}

///|
/// Read the value of `key` in this `Env`, falling back to the key's default.
pub fn[T] Env::get(self : Env, key : EnvRef[T]) -> T {
  (key.getter)(self)
}

///|
/// Return `Some(value)` when `key` has been explicitly overridden in this `Env`,
/// or `None` otherwise (Effect `Effect.serviceOption` parity).
pub fn[T] Env::service_option(self : Env, key : EnvRef[T]) -> T? {
  if (key.has_override)(self) {
    Some((key.getter)(self))
  } else {
    None
  }
}

///|
/// Return a new `Env` in which `key` is overridden with `value` (Effect `provideService`
/// on a `Context.Reference`). The receiver is left untouched.
pub fn[T] Env::with_ref(self : Env, key : EnvRef[T], value : T) -> Env {
  (key.setter)(self, value)
}

///|
/// Return a new `Env` in which `key` holds `f(current)` (Effect `updateService`).
pub fn[T] Env::update_ref(self : Env, key : EnvRef[T], f : (T) -> T) -> Env {
  (key.setter)(self, f((key.getter)(self)))
}

///|
/// Update `key` in `env_ref.val` via `f` for the lifetime of this `AsyncScope`,
/// registering a finalizer on `self` that restores the previous value (or unsets the
/// override if none was present) when `self` closes
/// (Effect `Effect.updateServiceScoped` parity).
pub fn[T, E] AsyncScope::update_service_scoped(
  self : AsyncScope,
  env_ref : Ref[Env],
  key : EnvRef[T],
  f : (T) -> T,
) -> @Concurrent.Outcome[Env, E] {
  if self.is_closed() {
    return @Concurrent.Outcome::Defect({
      message: "cannot update service '\{key.name()}': async scope already closed",
      location: "AsyncScope::update_service_scoped",
    })
  }
  let prev_env = env_ref.val
  let prev_override = prev_env.service_option(key)
  let updated = prev_env.update_ref(key, f)
  env_ref.val = updated
  match
    self.add_finalizer("update_service_scoped:\{key.name()}", _status => {
      match prev_override {
        Some(old_val) => env_ref.val = env_ref.val.with_ref(key, old_val)
        None => env_ref.val = (key.unsetter)(env_ref.val)
      }
      Ok(())
    }) {
    Ok(_) => @Concurrent.Outcome::Success(updated)
    Err(msg) => {
      env_ref.val = prev_env
      @Concurrent.Outcome::Defect({
        message: msg,
        location: "AsyncScope::update_service_scoped",
      })
    }
  }
}

///|
fn Env::emit_log(
  self : Env,
  level : @Observe.LogLevel,
  message : String,
  annotations : ArrayView[(String, String)],
) -> Unit {
  if !level.is_enabled(self.minimum_log_level_val) {
    return
  }
  if self.log_annotations_val.is_empty() && self.log_spans_val.is_empty() {
    self.logger_val.log(
      level,
      message,
      annotations~,
      span?=self.current_span_val,
    )
    return
  }
  let merged : Array[(String, String)] = self.log_annotations_val.copy()
  let now = self.clock_val.now_ms()
  for entry in self.log_spans_val {
    let (label, start_ms) = entry
    let elapsed = if now > start_ms { now - start_ms } else { 0L }
    merged.push((label, "\{elapsed}ms"))
  }
  for pair in annotations {
    merged.push(pair)
  }
  self.logger_val.log(
    level,
    message,
    annotations=merged[:],
    span?=self.current_span_val,
  )
}

///|
fn Env::merged_span_attributes(
  self : Env,
  attributes : ArrayView[(String, String)],
) -> Array[(String, String)] {
  let merged : Array[(String, String)] = self.span_annotations_val.copy()
  for pair in attributes {
    merged.push(pair)
  }
  merged
}

///|
fn Env::span_tracer(self : Env) -> @Observe.Tracer {
  if self.tracer_enabled_val {
    self.tracer_val
  } else {
    @Observe.Tracer::new(clock=self.clock_val.as_clock(), max_completed=1)
  }
}

///|
/// Emit a structured log entry at this `Env`'s `current_log_level` (default `Info`),
/// correlated with `self.current_span()` and carrying the `Env`'s log annotations and
/// log spans. Entries below `minimum_log_level` are dropped.
pub fn Env::log(
  self : Env,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.emit_log(self.current_log_level_val, message, annotations)
}

///|
/// Emit a structured log entry at an explicit `level` (Effect `logWithLevel`).
pub fn Env::log_with_level(
  self : Env,
  level : @Observe.LogLevel,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.emit_log(level, message, annotations)
}

///|
/// Emit a `Fatal`-level structured log entry automatically correlated with `self.current_span()`.
pub fn Env::log_fatal(
  self : Env,
  message : String,
  annotations~ : ArrayView[(String, String)] = [][:],
) -> Unit {
  self.emit_log(Fatal, message, annotations)
}

///|
/// Return a new `Env` whose `Env::log*` helpers append `annotations` to every entry.
/// A later annotation with the same key replaces the earlier one.
pub fn Env::annotate_logs(
  self : Env,
  annotations : ArrayView[(String, String)],
) -> Env {
  let next : Array[(String, String)] = []
  for existing in self.log_annotations_val {
    let mut replaced = false
    for pair in annotations {
      if pair.0 == existing.0 {
        replaced = true
        break
      }
    }
    if !replaced {
      next.push(existing)
    }
  }
  for pair in annotations {
    next.push(pair)
  }
  {
    ..self,
    log_annotations_val: next,
    overridden_builtins_val: self.overridden_builtins_val |
    bit_current_log_annotations,
  }
}

///|
fn Env::snapshot_log_annotations(
  self : Env,
  annotations : ArrayView[(String, String)],
) -> Array[(String, String?)] {
  let keys : Array[String] = []
  for pair in annotations {
    let mut seen = false
    for k in keys {
      if k == pair.0 {
        seen = true
        break
      }
    }
    if !seen {
      keys.push(pair.0)
    }
  }
  let prior : Array[(String, String?)] = []
  for k in keys {
    let mut found : String? = None
    for existing in self.log_annotations_val {
      if existing.0 == k {
        found = Some(existing.1)
      }
    }
    prior.push((k, found))
  }
  prior
}

///|
fn Env::restore_log_annotations(
  self : Env,
  prior : ArrayView[(String, String?)],
) -> Env {
  let next : Array[(String, String)] = []
  for existing in self.log_annotations_val {
    let mut matched = false
    for p in prior {
      if p.0 == existing.0 {
        matched = true
        break
      }
    }
    if !matched {
      next.push(existing)
    }
  }
  for p in prior {
    match p.1 {
      Some(old_val) => next.push((p.0, old_val))
      None => ()
    }
  }
  { ..self, log_annotations_val: next, }
}

///|
/// Return a new `Env` with a log span named `label` started now on this `Env`'s clock.
/// Every entry logged through the returned `Env` carries a `label=<elapsed>ms` annotation.
pub fn Env::with_log_span(self : Env, label : String) -> Env {
  let next = self.log_spans_val.copy()
  next.push((label, self.clock_val.now_ms()))
  {
    ..self,
    log_spans_val: next,
    overridden_builtins_val: self.overridden_builtins_val |
    bit_current_log_spans,
  }
}

///|
/// Return a new `Env` with span recording switched on or off (Effect `withTracerEnabled`).
/// While disabled, `Env::in_span` still runs its body with a span, but that span is
/// created on a throwaway tracer and never reaches `self.tracer()`.
pub fn Env::with_tracer_enabled(self : Env, enabled : Bool) -> Env {
  {
    ..self,
    tracer_enabled_val: enabled,
    overridden_builtins_val: self.overridden_builtins_val | bit_tracer_enabled,
  }
}

///|
/// Return a new `Env` that adds `attributes` to every span it creates (Effect `annotateSpans`).
pub fn Env::annotate_spans(
  self : Env,
  attributes : ArrayView[(String, String)],
) -> Env {
  let next = self.span_annotations_val.copy()
  for pair in attributes {
    next.push(pair)
  }
  {
    ..self,
    span_annotations_val: next,
    overridden_builtins_val: self.overridden_builtins_val |
    bit_tracer_span_annotations,
  }
}

///|
/// Return the span attributes installed with `Env::annotate_spans`.
pub fn Env::span_annotations(self : Env) -> Array[(String, String)] {
  self.span_annotations_val.copy()
}

///|
/// Return a new `Env` that adds `links` to every span it creates (Effect `linkSpans`).
pub fn Env::link_spans(self : Env, links : ArrayView[@Observe.SpanLink]) -> Env {
  let next = self.span_links_val.copy()
  for link in links {
    next.push(link)
  }
  {
    ..self,
    span_links_val: next,
    overridden_builtins_val: self.overridden_builtins_val |
    bit_tracer_span_links,
  }
}

///|
/// Return the span links installed with `Env::link_spans`.
pub fn Env::span_links(self : Env) -> Array[@Observe.SpanLink] {
  self.span_links_val.copy()
}

///|
/// Set attribute `key` to `value` on the currently active span.
/// Returns `false` (and does nothing) when this `Env` has no active span.
pub fn Env::annotate_current_span(
  self : Env,
  key : String,
  value : String,
) -> Bool {
  match self.current_span_val {
    Some(span) => {
      span.set_attribute(key, value)
      true
    }
    None => false
  }
}

///|
/// Start a span as a child of `self.current_span()` without managing its lifetime:
/// the caller must call `span.end(...)` (Effect `makeSpan`).
pub fn Env::make_span(
  self : Env,
  name : String,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> @Observe.Span {
  let merged = self.merged_span_attributes(attributes)
  self
  .span_tracer()
  .start_span(
    name,
    parent?=self.current_span_val,
    attributes=merged[:],
    kind~,
    links=self.span_links_val[:],
  )
}

///|
/// Start a span as a child of `self.current_span()` and end it with the scope's exit
/// status when `scope` closes (Effect `makeSpanScoped`).
/// Returns `Err` without starting a span when `scope` is already closed.
pub fn Env::make_span_scoped(
  self : Env,
  scope : AsyncScope,
  name : String,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Result[@Observe.Span, String] {
  if scope.is_closed() {
    return Err("cannot start span '\{name}': async scope already closed")
  }
  let span = self.make_span(name, kind~, attributes~)
  match
    scope.add_finalizer("span:\{name}", status => {
      span.end(status~)
      Ok(())
    }) {
    Ok(_) => Ok(span)
    Err(msg) => {
      span.end(status=Failed(msg))
      Err(msg)
    }
  }
}

///|
/// Start a scoped span (see `Env::make_span_scoped`) and return a new `Env` in which it
/// is the active span (Effect `withSpanScoped`).
pub fn Env::with_span_scoped(
  self : Env,
  scope : AsyncScope,
  name : String,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Result[Env, String] {
  match self.make_span_scoped(scope, name, kind~, attributes~) {
    Ok(span) => Ok(self.with_span(span))
    Err(msg) => Err(msg)
  }
}
