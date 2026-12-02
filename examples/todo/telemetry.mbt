/// - **Overlay**: observability — `Telemetry`: structured logger, metric registry, tracer and the HTTP metrics/logging/tracing middleware.

///|
/// Observability services shared by the HTTP and RPC handlers.
pub struct Telemetry {
  logger : @Observe.Logger
  registry : @Observe.MetricRegistry
  tracer : @Observe.Tracer
  priv in_flight : @Observe.Gauge
  priv clock : @Async.AsyncClock
}

///|
/// Histogram bucket boundaries (seconds) of `http_request_duration_seconds`.
let latency_buckets : Array[Double] = [
  0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0,
]

///|
/// Build the logger described by `config` writing lines to `sink` (stdout
/// by default).
pub fn make_logger(
  config : AppConfig,
  sink? : (String) -> Unit,
) -> @Observe.Logger {
  let base = match config.log_format {
    Json => @Observe.Logger::console_json(sink?)
    Logfmt => @Observe.Logger::console_logfmt(sink?)
    Pretty => @Observe.Logger::console_pretty(sink?, colors=false)
  }
  base
  .filter_min_level(config.log_level)
  .with_annotations([("service", config.service_name)])
}

///|
/// Ordered, unbuffered log output for a long-running process.
///
/// `println` is block-buffered when stdout is a pipe or a file (the normal
/// case under a supervisor or a container runtime), so log lines would reach
/// the collector only every few KiB, or at exit. `sink()` queues a line
/// without blocking; `run` writes the queued lines in order with `Stdio`
/// writes until `close` has been called and the queue is drained. Where
/// `Stdio` cannot write (the js target) lines fall back to `println`.
pub struct LogWriter {
  priv queue : @aqueue.Queue[String?]
  priv stdio : @Platform.Stdio
}

///|
/// Create a writer for `stdio` (default: `@Platform.Stdio::live()`).
pub fn LogWriter::new(stdio? : @Platform.Stdio) -> LogWriter {
  {
    queue: @aqueue.Queue(kind=Unbounded),
    stdio: stdio.unwrap_or(@Platform.Stdio::live()),
  }
}

///|
/// A logger sink that queues each line for `run` (printed directly once
/// the writer is closed).
pub fn LogWriter::sink(self : LogWriter) -> (String) -> Unit {
  line => {
    let queued = self.queue.try_put(Some(line)) catch { _ => false }
    if !queued {
      println(line)
    }
  }
}

///|
/// Write queued lines until `close` is reached. Run it protected from
/// cancellation so the lines logged while shutting down are not lost: it
/// returns once `close` has been called and everything before it written.
pub async fn LogWriter::run(self : LogWriter) -> Unit {
  let mut direct = false
  while true {
    let next = self.queue.get() catch { _ => break }
    guard next is Some(line) else { break }
    if direct {
      println(line)
    } else if !(self.stdio.write_stdout(line + "\n") is Success(_)) {
      direct = true
      println(line)
    }
  }
}

///|
/// Mark the end of the log: `run` returns after writing what was queued.
pub fn LogWriter::close(self : LogWriter) -> Unit {
  ignore(self.queue.try_put(None)) catch {
    _ => ()
  }
}

///|
/// Create the telemetry services. `tracer` defaults to a fresh in-process
/// tracer (the OTLP layer swaps in an exporting one).
pub fn Telemetry::make(
  logger : @Observe.Logger,
  registry? : @Observe.MetricRegistry,
  tracer? : @Observe.Tracer,
  clock? : @Async.AsyncClock,
) -> Telemetry {
  let registry = registry.unwrap_or(@Observe.MetricRegistry::new())
  {
    logger,
    registry,
    tracer: tracer.unwrap_or(@Observe.Tracer::new()),
    in_flight: registry.gauge(
      "http_requests_in_flight",
      description="HTTP requests currently being served",
    ),
    clock: clock.unwrap_or(@Async.AsyncClock::live()),
  }
}

///|
/// Service tag of the telemetry in the application `@Layer.Context`.
pub fn Telemetry::tag() -> @Layer.ServiceTag[Telemetry] {
  telemetry_tag
}

///|
let telemetry_tag : @Layer.ServiceTag[Telemetry] = @Layer.ServiceTag::new(
  "examples/todo/Telemetry",
)

///|
/// Low-cardinality route label for a request path (never the raw URL, so a
/// scan of random paths cannot blow up the metric registry).
pub fn route_label(path : String) -> String {
  match path {
    "/todos" | "/healthz" | "/readyz" | "/metrics" | "/rpc" | "/openapi.json" =>
      path
    _ =>
      if path.has_prefix("/todos/") && !path[7:].contains("/") {
        "/todos/:id"
      } else {
        "other"
      }
  }
}

///|
/// Middleware recording `http_requests_total{method,route,status}`,
/// `http_request_duration_seconds{method,route}` and the in-flight gauge.
pub fn Telemetry::metrics_middleware(self : Telemetry) -> @Http.HttpMiddleware {
  @Http.HttpMiddleware::make(app => {
    async fn(req) {
      let route = route_label(req.path())
      let verb = req.http_method.to_string()
      let start = self.clock.now_ms()
      self.in_flight.inc()
      let out = app(req)
      self.in_flight.dec()
      let status = match out {
        Success(resp) => resp.status
        Failure(e) => e.to_response().status
        _ => 500
      }
      self.registry
      .counter(
        "http_requests_total",
        labels=[
          ("method", verb),
          ("route", route),
          ("status", status.to_string()),
        ],
        description="HTTP requests handled",
      )
      .inc()
      self.registry
      .histogram(
        "http_request_duration_seconds",
        latency_buckets,
        labels=[("method", verb), ("route", route)],
        description="HTTP request latency",
      )
      .observe((self.clock.now_ms() - start).to_double() / 1000.0)
      out
    }
  })
}

///|
/// The full HTTP middleware stack: access log (outermost), server tracing
/// span, then metrics. Probe and scrape endpoints are not logged.
pub fn Telemetry::http_middleware(self : Telemetry) -> @Http.HttpMiddleware {
  let quiet = (req : @Http.HttpServerRequest) => {
    let p = req.path()
    p == "/healthz" || p == "/readyz" || p == "/metrics"
  }
  @Http.HttpMiddleware::logger(self.logger, disabled_when=quiet)
  .compose(@Http.HttpMiddleware::tracer(self.tracer, disabled_when=quiet))
  .compose(self.metrics_middleware())
}
