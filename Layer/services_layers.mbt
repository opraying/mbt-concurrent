/// - **Overlay**: higher-order — Built-in service tags and `Layer` builders for `ConfigProvider`, `Logger`, `ErrorReporter`, and `FiberRuntimeMetrics`.

///|
/// Built-in `ServiceTag[@Config.ConfigProvider]` identifying the active config provider in a `Context`.
pub let config_provider_tag : ServiceTag[@Config.ConfigProvider] = ServiceTag::new(
  "effect/ConfigProvider",
)

///|
/// Namespace for Effect-v4 `ConfigProvider.layer` and `ConfigProvider.layerAdd` constructors.
pub(all) struct ConfigProviderLayer {}

///|
/// Construct a `Layer[E]` providing `provider` under `config_provider_tag`, replacing any
/// existing provider (Effect `ConfigProvider.layer` parity).
pub fn[E] ConfigProviderLayer::layer(
  provider : @Config.ConfigProvider,
) -> Layer[E] {
  Layer::succeed(config_provider_tag, provider)
}

///|
/// Construct a `Layer[E]` composing `provider` with any existing `config_provider_tag` in the
/// input `Context` via `ConfigProvider::or_else`. When `as_primary` is `false` (default),
/// `provider` acts as a fallback; when `true`, `provider` takes precedence over the existing one
/// (Effect `ConfigProvider.layerAdd` parity).
pub fn[E] ConfigProviderLayer::layer_add(
  provider : @Config.ConfigProvider,
  as_primary~ : Bool = false,
) -> Layer[E] {
  Layer::sync_outcome(config_provider_tag, input => {
    let merged = match input.get(config_provider_tag) {
      Some(existing) =>
        if as_primary {
          provider.or_else(existing)
        } else {
          existing.or_else(provider)
        }
      None => provider
    }
    @Concurrent.Outcome::Success(merged)
  })
}

///|
/// Built-in `ServiceTag[@Observe.Logger]` identifying the active logger in a `Context`.
pub let logger_tag : ServiceTag[@Observe.Logger] = ServiceTag::new(
  "effect/Logger",
)

///|
/// Namespace for Effect-v4 `Logger.layer` constructor.
pub(all) struct LoggerLayer {}

///|
/// Construct a `Layer[E]` providing `logger` under `logger_tag`. When `merge_existing` is `true`
/// and the input `Context` already contains a logger, combines them with `@Observe.Logger::combine`
/// (Effect `Logger.layer` parity).
pub fn[E] LoggerLayer::layer(
  logger : @Observe.Logger,
  merge_existing~ : Bool = false,
) -> Layer[E] {
  Layer::sync_outcome(logger_tag, input => {
    let resolved = if merge_existing {
      match input.get(logger_tag) {
        Some(existing) => existing.combine(logger)
        None => logger
      }
    } else {
      logger
    }
    @Concurrent.Outcome::Success(resolved)
  })
}

///|
/// Built-in `ServiceTag[@Concurrent.ErrorReporter]` identifying the active error reporter in a `Context`.
pub let error_reporter_tag : ServiceTag[@Concurrent.ErrorReporter] = ServiceTag::new(
  "effect/ErrorReporter",
)

///|
/// Namespace for Effect-v4 `ErrorReporter.layer` constructor.
pub(all) struct ErrorReporterLayer {}

///|
/// Construct a `Layer[E]` providing `reporter` under `error_reporter_tag`. When `merge_existing`
/// is `true` and the input `Context` already contains a reporter, combines them with
/// `@Concurrent.ErrorReporter::combine` (Effect `ErrorReporter.layer` parity).
pub fn[E] ErrorReporterLayer::layer(
  reporter : @Concurrent.ErrorReporter,
  merge_existing~ : Bool = false,
) -> Layer[E] {
  Layer::sync_outcome(error_reporter_tag, input => {
    let resolved = if merge_existing {
      match input.get(error_reporter_tag) {
        Some(existing) => existing.combine(reporter)
        None => reporter
      }
    } else {
      reporter
    }
    @Concurrent.Outcome::Success(resolved)
  })
}

///|
/// Runtime fiber lifecycle metrics recorder backed by `@Observe.MetricRegistry`
/// (`fibers_started`, `fibers_active`, `fibers_succeeded`, `fibers_errored`, `fibers_interrupted`;
/// Effect `Metric.FiberRuntimeMetrics` parity).
pub struct FiberRuntimeMetrics {
  priv registry_val : @Observe.MetricRegistry
  priv started_val : @Observe.Counter
  priv active_val : @Observe.Gauge
  priv succeeded_val : @Observe.Counter
  priv errored_val : @Observe.Counter
  priv interrupted_val : @Observe.Counter
}

///|
/// Built-in `@Async.EnvRef[FiberRuntimeMetrics?]` controlling fiber runtime metrics on an
/// `@Async.Env` (defaults to `None` / disabled).
pub let fiber_runtime_metrics_ref : @Async.EnvRef[FiberRuntimeMetrics?] = @Async.EnvRef::make(
  "effect/Metric/FiberRuntimeMetrics",
  None,
)

///|
/// Built-in `ServiceTag[FiberRuntimeMetrics?]` providing optional `FiberRuntimeMetrics` through a `Layer`.
pub let fiber_runtime_metrics_tag : ServiceTag[FiberRuntimeMetrics?] = ServiceTag::new(
  "effect/Metric/FiberRuntimeMetrics",
)

///|
/// Construct a `FiberRuntimeMetrics` instance recording `fibers_started`, `fibers_active`,
/// `fibers_succeeded`, `fibers_errored`, and `fibers_interrupted` into `registry`.
pub fn FiberRuntimeMetrics::make(
  registry : @Observe.MetricRegistry,
) -> FiberRuntimeMetrics {
  let started_val = registry.counter(
    "fibers_started",
    description="Total number of fibers started",
    incremental=true,
  )
  let active_val = registry.gauge(
    "fibers_active",
    description="Current number of active fibers",
  )
  let succeeded_val = registry.counter(
    "fibers_succeeded",
    description="Total number of fibers that succeeded",
    incremental=true,
  )
  let errored_val = registry.counter(
    "fibers_errored",
    description="Total number of fibers that failed or died",
    incremental=true,
  )
  let interrupted_val = registry.counter(
    "fibers_interrupted",
    description="Total number of fibers that were interrupted",
    incremental=true,
  )
  {
    registry_val: registry,
    started_val,
    active_val,
    succeeded_val,
    errored_val,
    interrupted_val,
  }
}

///|
/// Return the underlying `@Observe.MetricRegistry` backing this `FiberRuntimeMetrics`.
pub fn FiberRuntimeMetrics::registry(
  self : FiberRuntimeMetrics,
) -> @Observe.MetricRegistry {
  self.registry_val
}

///|
/// Return the `fibers_started` counter.
pub fn FiberRuntimeMetrics::fibers_started(
  self : FiberRuntimeMetrics,
) -> @Observe.Counter {
  self.started_val
}

///|
/// Return the `fibers_active` gauge.
pub fn FiberRuntimeMetrics::fibers_active(
  self : FiberRuntimeMetrics,
) -> @Observe.Gauge {
  self.active_val
}

///|
/// Return the `fibers_succeeded` counter.
pub fn FiberRuntimeMetrics::fibers_succeeded(
  self : FiberRuntimeMetrics,
) -> @Observe.Counter {
  self.succeeded_val
}

///|
/// Return the `fibers_errored` counter.
pub fn FiberRuntimeMetrics::fibers_errored(
  self : FiberRuntimeMetrics,
) -> @Observe.Counter {
  self.errored_val
}

///|
/// Return the `fibers_interrupted` counter.
pub fn FiberRuntimeMetrics::fibers_interrupted(
  self : FiberRuntimeMetrics,
) -> @Observe.Counter {
  self.interrupted_val
}

///|
/// Record that a fiber has started (`fibers_started += 1`, `fibers_active += 1`).
pub fn FiberRuntimeMetrics::record_fiber_start(
  self : FiberRuntimeMetrics,
) -> Unit {
  self.started_val.inc(delta=1.0)
  self.active_val.inc(delta=1.0)
}

///|
/// Record that a fiber has finished with `exit`, decrementing `fibers_active` and
/// incrementing `fibers_succeeded`, `fibers_interrupted`, or `fibers_errored`.
pub fn[A, E] FiberRuntimeMetrics::record_fiber_end(
  self : FiberRuntimeMetrics,
  exit : @Concurrent.Exit[A, E],
) -> Unit {
  self.active_val.dec(delta=1.0)
  match exit {
    ExitSuccess(_) => self.succeeded_val.inc(delta=1.0)
    ExitFailure(cause) =>
      if cause.is_interrupted_only() {
        self.interrupted_val.inc(delta=1.0)
      } else {
        self.errored_val.inc(delta=1.0)
      }
  }
}

///|
/// Return a new `@Async.Env` with fiber runtime metrics enabled using `registry`
/// (or a fresh `@Observe.MetricRegistry` when omitted).
pub fn FiberRuntimeMetrics::enable_runtime_metrics(
  env : @Async.Env,
  registry? : @Observe.MetricRegistry,
) -> @Async.Env {
  let reg = match registry {
    Some(r) => r
    None => @Observe.MetricRegistry::new()
  }
  env.with_ref(fiber_runtime_metrics_ref, Some(FiberRuntimeMetrics::make(reg)))
}

///|
/// Return a new `@Async.Env` with fiber runtime metrics disabled (`None`).
pub fn FiberRuntimeMetrics::disable_runtime_metrics(
  env : @Async.Env,
) -> @Async.Env {
  env.with_ref(fiber_runtime_metrics_ref, None)
}

///|
/// Construct a `Layer[E]` enabling fiber runtime metrics under `fiber_runtime_metrics_tag`
/// using `registry` (or a fresh `@Observe.MetricRegistry` when omitted).
pub fn[E] FiberRuntimeMetrics::enable_runtime_metrics_layer(
  registry? : @Observe.MetricRegistry,
) -> Layer[E] {
  Layer::sync(fiber_runtime_metrics_tag, () => {
    let reg = match registry {
      Some(r) => r
      None => @Observe.MetricRegistry::new()
    }
    Some(FiberRuntimeMetrics::make(reg))
  })
}

///|
/// Construct a `Layer[E]` disabling fiber runtime metrics (`None`) under `fiber_runtime_metrics_tag`.
pub fn[E] FiberRuntimeMetrics::disable_runtime_metrics_layer() -> Layer[E] {
  Layer::succeed(fiber_runtime_metrics_tag, None)
}

///|
/// Built-in `ServiceTag[@Async.Supervisor]` identifying the supervisor that a
/// `ManagedRuntime` reports its `run` / `run_task` / `fork_task` work to
/// (Effect `Supervisor` reference).
pub let supervisor_tag : ServiceTag[@Async.Supervisor] = ServiceTag::new(
  "effect/Supervisor",
)

///|
/// Namespace for the Effect-v4 `Supervisor.layer` constructor.
pub(all) struct SupervisorLayer {}

///|
/// Construct a `Layer[E]` providing `supervisor` under `supervisor_tag`, combined with any
/// supervisor already in the input `Context` as `existing.combine(supervisor)` (Effect v4
/// `Supervisor.layer`). A `ManagedRuntime` built from the layer reports every
/// `run`, `run_task` and `fork_task` to it via `on_start` / `on_end`.
pub fn[E] SupervisorLayer::layer(supervisor : @Async.Supervisor) -> Layer[E] {
  Layer::sync_outcome(supervisor_tag, input => {
    let resolved = match input.get(supervisor_tag) {
      Some(existing) => existing.combine(supervisor)
      None => supervisor
    }
    @Concurrent.Outcome::Success(resolved)
  })
}
