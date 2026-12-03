/// - **Overlay**: config — `AppConfig`: environment-driven service configuration loaded through `@Config.Config` / `ConfigProvider`.

///|
/// Output format of the structured logger.
#derive(Eq, Debug)
pub(all) enum LogFormat {
  Json
  Logfmt
  Pretty
}

///|
/// Service configuration. Every field has a production-safe default and an
/// environment variable (see `AppConfig::config`).
#derive(Debug)
pub(all) struct AppConfig {
  /// `TODO_HOST` (default `127.0.0.1`: loopback only unless asked otherwise).
  host : String
  /// `TODO_PORT` (default `8080`; `0` picks a free port).
  port : Int32
  /// `TODO_DATA_DIR` (default `.todo-data`): KeyValueStore directory.
  data_dir : String
  /// `TODO_LOG_LEVEL` (default `info`).
  log_level : @Observe.LogLevel
  /// `TODO_LOG_FORMAT`: `json` (default), `logfmt` or `pretty`.
  log_format : LogFormat
  /// `TODO_SHUTDOWN_TIMEOUT` (default `10s`; units ms, s, m, h): graceful drain budget.
  shutdown_timeout : @Concurrent.Duration
  /// `TODO_IDLE_TIMEOUT` (default `60s`): idle keep-alive connections.
  idle_timeout : @Concurrent.Duration
  /// `TODO_HEADER_TIMEOUT` (default `10s`): slow-loris guard.
  header_read_timeout : @Concurrent.Duration
  /// `TODO_MAX_BODY_SIZE` (default `64KiB`): larger bodies get 413.
  max_body_size : Int64
  /// `TODO_MAX_CONNECTIONS` (default `1024`).
  max_connections : Int32
  /// `OTEL_EXPORTER_OTLP_ENDPOINT` (default unset = tracing stays in-process).
  otlp_endpoint : String?
  /// `OTEL_EXPORTER_OTLP_PROTOCOL`: `http/protobuf` (default) or `http/json`.
  otlp_protocol : String
  /// `OTEL_SERVICE_NAME` (default `todo`).
  service_name : String
  /// `TODO_AUTO_MIGRATE` (default `true`): `serve` migrates on start.
  auto_migrate : Bool
}

///|
fn parse_log_format(s : String) -> LogFormat {
  match s {
    "logfmt" => Logfmt
    "pretty" => Pretty
    _ => Json
  }
}

///|
/// The `@Config.Config` description of `AppConfig` (variable names and defaults).
pub fn AppConfig::config() -> @Config.Config[AppConfig] {
  let network = @Config.Config::zip4(
    @Config.Config::string("TODO_HOST").with_default("127.0.0.1"),
    @Config.Config::int("TODO_PORT")
    .validate("port must be within 0..65535", p => p >= 0 && p <= 65535)
    .with_default(8080),
    @Config.Config::non_empty_string("TODO_DATA_DIR").with_default(".todo-data"),
    @Config.Config::int("TODO_MAX_CONNECTIONS")
    .validate("must be positive", n => n > 0)
    .with_default(1024),
  )
  let logging = @Config.Config::zip(
    @Config.Config::string("TODO_LOG_LEVEL")
    .with_default("info")
    .map_or_fail(s => {
      match @Observe.LogLevel::from_string_lenient(s) {
        Some(l) => Ok(l)
        None => Err("unknown log level \{s}")
      }
    }),
    @Config.Config::literal("TODO_LOG_FORMAT", ["json", "logfmt", "pretty"])
    .with_default("json")
    .map(parse_log_format),
  )
  let limits = @Config.Config::zip4(
    @Config.Config::duration("TODO_SHUTDOWN_TIMEOUT").with_default(
      @Concurrent.Duration::seconds(10L),
    ),
    @Config.Config::duration("TODO_IDLE_TIMEOUT").with_default(
      @Concurrent.Duration::seconds(60L),
    ),
    @Config.Config::duration("TODO_HEADER_TIMEOUT").with_default(
      @Concurrent.Duration::seconds(10L),
    ),
    @Config.Config::byte_size("TODO_MAX_BODY_SIZE")
    .map(b => b.to_bytes())
    .with_default(64L * 1024L),
  )
  let ops = @Config.Config::zip4(
    @Config.Config::url("OTEL_EXPORTER_OTLP_ENDPOINT").option(),
    @Config.Config::literal("OTEL_EXPORTER_OTLP_PROTOCOL", [
      "http/protobuf", "http/json",
    ]).with_default("http/protobuf"),
    @Config.Config::non_empty_string("OTEL_SERVICE_NAME").with_default("todo"),
    @Config.Config::bool("TODO_AUTO_MIGRATE").with_default(true),
  )
  @Config.Config::zip4(network, logging, limits, ops).map(parts => {
    let (
      (host, port, data_dir, max_connections),
      (log_level, log_format),
      (shutdown_timeout, idle_timeout, header_read_timeout, max_body_size),
      (otlp_endpoint, otlp_protocol, service_name, auto_migrate),
    ) = parts
    {
      host,
      port,
      data_dir,
      log_level,
      log_format,
      shutdown_timeout,
      idle_timeout,
      header_read_timeout,
      max_body_size,
      max_connections,
      otlp_endpoint,
      otlp_protocol,
      service_name,
      auto_migrate,
    }
  })
}

///|
/// Load the configuration from `provider` (`ConfigProvider::from_env()` in
/// production, `from_entries` in tests).
pub fn AppConfig::load(
  provider : @Config.ConfigProvider,
) -> Result[AppConfig, @Config.ConfigError] {
  AppConfig::config().load(provider)
}

///|
/// Configuration with every default applied (no environment consulted).
pub fn AppConfig::defaults() -> AppConfig {
  match AppConfig::load(@Config.ConfigProvider::from_entries([])) {
    Ok(c) => c
    Err(e) => abort("AppConfig defaults must load: \{e}")
  }
}

///|
/// HTTP server limits derived from the configuration.
pub fn AppConfig::server_options(self : AppConfig) -> @Http.HttpServerOptions {
  @Http.HttpServerOptions::new(
    max_connections=Some(self.max_connections),
    idle_timeout=Some(self.idle_timeout),
    header_read_timeout=Some(self.header_read_timeout),
    max_body_size=Some(self.max_body_size),
    graceful_shutdown_timeout=self.shutdown_timeout,
  )
}

///|
/// Service tag of the configuration in the application `@Layer.Context`.
pub fn AppConfig::tag() -> @Layer.ServiceTag[AppConfig] {
  app_config_tag
}

///|
let app_config_tag : @Layer.ServiceTag[AppConfig] = @Layer.ServiceTag::new(
  "examples/todo/AppConfig",
)
