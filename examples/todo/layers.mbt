/// - **Overlay**: di — `AppError` and the `@Layer.Layer` graph wiring config, KeyValueStore, telemetry, optional OTLP tracing and the store.

///|
/// Failures of the service outside a single request.
#derive(Debug)
pub(all) enum AppError {
  ConfigFailed(@Config.ConfigError)
  PlatformFailed(@Platform.PlatformError)
  StoreFailed(TodoError)
  ServerFailed(@Http.HttpServerError)
  MissingService(String)
}

///|
/// Human readable description of an `AppError`.
pub fn AppError::message(self : AppError) -> String {
  match self {
    ConfigFailed(e) => "invalid configuration: \{e.pretty()}"
    PlatformFailed(e) => "platform error: \{e}"
    StoreFailed(e) => e.message()
    ServerFailed(e) => "http server: \{e.message()}"
    MissingService(name) => "service \{name} missing from the layer context"
  }
}

///|
pub impl Show for AppError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
/// Read a required service from `ctx`.
pub fn[S] require(
  ctx : @Layer.Context,
  tag : @Layer.ServiceTag[S],
) -> Result[S, AppError] {
  match ctx.get(tag) {
    Some(s) => Ok(s)
    None => Err(MissingService(tag.name()))
  }
}

///|
/// The application layer graph:
///
/// - `AppConfig` (already loaded, see `AppConfig::load`);
/// - the `KeyValueStore`: `kv` when given (tests), else the file-system store
///   in `config.data_dir` (on top of the live `FileSystem` layer);
/// - `TodoStore` built on the key-value store;
/// - `Telemetry`: logger (to `log_sink`, stdout by default), metric registry and
///   tracer. When `config.otlp_endpoint` is set the tracer comes from
///   `@Otlp.OtlpTracer::layer`, which exports spans to
///   `<endpoint>/v1/traces` (in `group` when given) and flushes them when the
///   layer scope closes.
pub fn app_layer(
  config : AppConfig,
  kv? : @Persistence.KeyValueStore,
  log_sink? : (String) -> Unit,
  otlp_client? : @Http.HttpClient,
  group? : @async.TaskGroup,
  clock? : @Async.AsyncClock,
) -> @Layer.Layer[AppError] {
  let config_layer : @Layer.Layer[AppError] = @Layer.Layer::succeed(
    AppConfig::tag(),
    config,
  )
  let kv_tag = @Platform.key_value_store_tag()
  let kv_layer : @Layer.Layer[AppError] = match kv {
    Some(store) => @Layer.Layer::succeed(kv_tag, store)
    None =>
      @Platform.layer_kv_file_system(config.data_dir)
      .provide(@Platform.FileSystem::layer_live())
      .map_error(e => PlatformFailed(e))
  }
  let store_layer : @Layer.Layer[AppError] = @Layer.Layer::sync_outcome(
    TodoStore::tag(),
    ctx => {
      match require(ctx, kv_tag) {
        Ok(kv) => Success(TodoStore::make(kv, clock?))
        Err(e) => Failure(e)
      }
    },
  ).provide(kv_layer)
  let logger = make_logger(config, sink?=log_sink)
  let telemetry_layer : @Layer.Layer[AppError] = match config.otlp_endpoint {
    None =>
      @Layer.Layer::sync(Telemetry::tag(), () => Telemetry::make(logger, clock?))
    Some(endpoint) => {
      let base = if endpoint.has_suffix("/") {
        endpoint[:endpoint.length() - 1].to_owned()
      } else {
        endpoint
      }
      let serialization = if config.otlp_protocol == "http/json" {
        @Otlp.OtlpSerialization::json()
      } else {
        @Otlp.OtlpSerialization::protobuf()
      }
      let otlp : @Layer.Layer[AppError] = @Otlp.OtlpTracer::layer(
        url=base + "/v1/traces",
        service_name=config.service_name,
        client=otlp_client.unwrap_or(@Http.HttpClient::live()),
        serialization~,
        group?,
      )
      @Layer.Layer::sync_outcome(Telemetry::tag(), ctx => {
        match require(ctx, @Otlp.OtlpTracer::tag()) {
          Ok(tracer) => Success(Telemetry::make(logger, tracer~, clock?))
          Err(e) => Failure(e)
        }
      }).provide(otlp)
    }
  }
  @Layer.Layer::merge_all([config_layer, store_layer, telemetry_layer])
}
