/// - **Overlay**: product-view — Effect-v4 `SqliteClientConfig`: filename, read-only mode, WAL, busy timeout, statement cache size, and identifier transforms.

///|
let max_busy_timeout_ms : Int64 = 2147483647L

///|
/// Configuration for a host-engine SQLite client (Effect `SqliteClientConfig`).
pub(all) struct SqliteConfig {
  /// Database filename (`":memory:"` for an in-memory database).
  filename : String
  /// Open the database read-only.
  read_only : Bool
  /// Skip `PRAGMA journal_mode = WAL` (WAL is enabled by default on writable
  /// databases, as in Effect).
  disable_wal : Bool
  /// Maximum number of prepared statements to retain (Effect `prepareCacheSize`,
  /// default 200). `0` disables the cache.
  prepare_cache_size : Int32
  /// How long SQLite waits when the database is busy (Effect `busyTimeout`,
  /// default 5 seconds). `Duration::infinity()` is clamped to SQLite's maximum
  /// timeout of 2_147_483_647 milliseconds.
  busy_timeout : @Concurrent.Duration
  /// Maps identifiers when compiling (Effect `transformQueryNames`).
  transform_query_names : ((String) -> String)?
  /// Maps result column names (Effect `transformResultNames`).
  transform_result_names : ((String) -> String)?
  /// Extra span attributes; `db.system.name=sqlite` is always added.
  span_attributes : Array[(String, String)]
}

///|
fn busy_timeout_ms(timeout : @Concurrent.Duration) -> Int64 {
  match timeout.to_millis() {
    Some(ms) =>
      if ms < 0L {
        0L
      } else if ms > max_busy_timeout_ms {
        max_busy_timeout_ms
      } else {
        ms
      }
    None => max_busy_timeout_ms
  }
}

///|
/// Builds a `SqliteConfig`. `filename` is `":memory:"` for an in-memory database.
pub fn SqliteConfig::make(
  filename : String,
  read_only~ : Bool = false,
  disable_wal~ : Bool = false,
  prepare_cache_size~ : Int32 = 200,
  busy_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  span_attributes~ : ArrayView[(String, String)] = [],
) -> SqliteConfig {
  {
    filename,
    read_only,
    disable_wal,
    prepare_cache_size,
    busy_timeout,
    transform_query_names,
    transform_result_names,
    span_attributes: span_attributes.to_owned(),
  }
}

///|
/// An in-memory configuration (`filename = ":memory:"`).
pub fn SqliteConfig::memory(
  disable_wal~ : Bool = false,
  prepare_cache_size~ : Int32 = 200,
  busy_timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(5L),
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  span_attributes~ : ArrayView[(String, String)] = [],
) -> SqliteConfig {
  SqliteConfig::make(
    ":memory:",
    disable_wal~,
    prepare_cache_size~,
    busy_timeout~,
    transform_query_names?,
    transform_result_names?,
    span_attributes~,
  )
}

///|
fn[A] config_field(
  c : @Config.Config[SqliteConfig],
  f : @Config.Config[A]?,
  set : (SqliteConfig, A) -> SqliteConfig,
) -> @Config.Config[SqliteConfig] {
  match f {
    Some(f) => c.zip(f).map(p => set(p.0, p.1))
    None => c
  }
}

///|
/// A `@Config.Config` descriptor of a `SqliteConfig` (Effect
/// `SqliteClient.layerConfig`). Every given field must load; wrap one with
/// `@Config.Config::option` or `with_default` to make it optional. For example
/// `SqliteConfig::config(filename=@Config.Config::string("SQLITE_FILENAME"))`.
pub fn SqliteConfig::config(
  filename? : @Config.Config[String],
  read_only? : @Config.Config[Bool],
  disable_wal? : @Config.Config[Bool],
  prepare_cache_size? : @Config.Config[Int32],
  busy_timeout? : @Config.Config[@Concurrent.Duration],
  base~ : SqliteConfig = SqliteConfig::memory(),
) -> @Config.Config[SqliteConfig] {
  let mut c : @Config.Config[SqliteConfig] = @Config.Config::succeed(base)
  c = config_field(c, filename, (cfg, v) => { ..cfg, filename: v, })
  c = config_field(c, read_only, (cfg, v) => { ..cfg, read_only: v, })
  c = config_field(c, disable_wal, (cfg, v) => { ..cfg, disable_wal: v, })
  c = config_field(c, prepare_cache_size, (cfg, v) => {
    ..cfg,
    prepare_cache_size: v,
  })
  c = config_field(c, busy_timeout, (cfg, v) => { ..cfg, busy_timeout: v, })
  c
}
