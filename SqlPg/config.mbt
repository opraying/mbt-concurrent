/// - **Overlay**: builder-values — PostgreSQL connection configuration with secure defaults and `postgres://` URL parsing.

///|
/// TLS policy (libpq `sslmode`).
#derive(Eq, @debug.Debug)
pub(all) enum SslMode {
  /// Never use TLS.
  Disable
  /// Try TLS without certificate verification; fall back to plaintext when the server
  /// declines (libpq default).
  Prefer
  /// Require TLS without certificate verification.
  Require
  /// Require TLS with a verified certificate chain (verified like `VerifyFull`).
  VerifyCa
  /// Require TLS with a verified certificate chain and host name.
  VerifyFull
}

///|
/// SCRAM channel-binding policy (libpq `channel_binding`).
#derive(Eq, @debug.Debug)
pub(all) enum ChannelBindingMode {
  NoChannelBinding
  PreferChannelBinding
  RequireChannelBinding
}

///|
/// Connection and safety settings for `PgClient`.
pub(all) struct PgConfig {
  host : String
  port : Int32
  database : String
  user : String
  password : String?
  ssl_mode : SslMode
  /// A PEM file of trusted roots for VerifyCa/VerifyFull (system roots otherwise).
  ssl_root_cert : String?
  /// The TLS server name, when it differs from `host`.
  ssl_server_name : String?
  channel_binding : ChannelBindingMode
  application_name : String?
  /// Server-side `statement_timeout` in milliseconds (None leaves the server default).
  statement_timeout_ms : Int32?
  connect_timeout_ms : Int32
  /// Bound on the CancelRequest side connection sent when a query is interrupted.
  cancel_timeout_ms : Int32
  max_connections : Int32
  /// Largest accepted backend message.
  max_message_size : Int32
  /// Rows a non-streaming query may return before it fails.
  max_result_rows : Int32
  /// Value bytes a non-streaming query may return before it fails.
  max_result_bytes : Int32
  /// Rows fetched per round trip by streams.
  stream_batch_rows : Int32
  prepared_cache_size : Int32
  allow_cleartext_password : Bool
  allow_md5_password : Bool
  /// Extra startup parameters (GUCs such as `search_path`).
  startup_params : Array[(String, String)]
  /// Cache prepared statements by name (Effect `prepare`). Disable it behind poolers
  /// that cannot keep named statements, such as PgBouncer in transaction mode;
  /// statements then use the unnamed statement.
  prepare : Bool
  /// Sessions the pool opens eagerly and keeps (Effect `minConnections`).
  min_connections : Int32
  /// Idle time after which a pooled session above `min_connections` is closed (0
  /// keeps idle sessions; Effect `idleTimeout`).
  idle_timeout_ms : Int32
  /// Lifetime after which a session is closed when returned to the pool (0: no
  /// limit; Effect `connectionTTL`).
  connection_ttl_ms : Int32
  /// Bound on waiting for a pooled session (None waits; Effect `acquireTimeout`).
  acquire_timeout_ms : Int32?
  /// Extra span attributes reported by the client (Effect `spanAttributes`).
  span_attributes : Array[(String, String)]
  /// Largest CopyData message sent by COPY FROM STDIN; bigger chunks are split.
  copy_chunk_size : Int32
  /// Bytes one COPY may transfer in either direction before it is aborted (None: no
  /// limit; memory stays bounded by `copy_chunk_size` and `max_message_size`).
  max_copy_bytes : Int64?
}

///|
/// A configuration with secure defaults: TLS preferred, SCRAM only (cleartext and MD5
/// disabled), 16 MiB messages, 1,000,000 rows / 64 MiB per non-streamed result, 10
/// connections, 5 s connect and cancel timeouts, 100 cached prepared statements, 64 KiB
/// COPY chunks.
pub fn PgConfig::make(
  host~ : String = "localhost",
  port~ : Int32 = 5432,
  database~ : String = "postgres",
  user~ : String = "postgres",
  password? : String,
  ssl_mode~ : SslMode = Prefer,
  ssl_root_cert? : String,
  ssl_server_name? : String,
  channel_binding~ : ChannelBindingMode = PreferChannelBinding,
  application_name? : String,
  statement_timeout_ms? : Int32,
  connect_timeout_ms~ : Int32 = 5000,
  cancel_timeout_ms~ : Int32 = 5000,
  max_connections~ : Int32 = 10,
  max_message_size~ : Int32 = 16 * 1024 * 1024,
  max_result_rows~ : Int32 = 1_000_000,
  max_result_bytes~ : Int32 = 64 * 1024 * 1024,
  stream_batch_rows~ : Int32 = 256,
  prepared_cache_size~ : Int32 = 100,
  allow_cleartext_password~ : Bool = false,
  allow_md5_password~ : Bool = false,
  startup_params~ : ArrayView[(String, String)] = [],
  prepare~ : Bool = true,
  min_connections~ : Int32 = 0,
  idle_timeout_ms~ : Int32 = 0,
  connection_ttl_ms~ : Int32 = 0,
  acquire_timeout_ms? : Int32,
  span_attributes~ : ArrayView[(String, String)] = [],
  copy_chunk_size~ : Int32 = 64 * 1024,
  max_copy_bytes? : Int64,
) -> PgConfig {
  {
    host,
    port,
    database,
    user,
    password,
    ssl_mode,
    ssl_root_cert,
    ssl_server_name,
    channel_binding,
    application_name,
    statement_timeout_ms,
    connect_timeout_ms,
    cancel_timeout_ms,
    max_connections,
    max_message_size,
    max_result_rows,
    max_result_bytes,
    stream_batch_rows,
    prepared_cache_size,
    allow_cleartext_password,
    allow_md5_password,
    startup_params: startup_params.to_owned(),
    prepare,
    min_connections,
    idle_timeout_ms,
    connection_ttl_ms,
    acquire_timeout_ms,
    span_attributes: span_attributes.to_owned(),
    copy_chunk_size,
    max_copy_bytes,
  }
}

///|
fn config_error(message : String) -> @Sql.SqlError {
  @Sql.SqlError::connection(message, operation="config")
}

///|
fn percent_decode(s : StringView) -> String raise @Sql.SqlError {
  let bytes = @buffer.Buffer()
  let src = @utf8.encode(s)
  let mut i = 0
  while i < src.length() {
    let b = src[i]
    if b == b'%' {
      if i + 2 >= src.length() {
        raise config_error("invalid percent-encoding in connection URL")
      }
      let hi = hex_digit(src[i + 1].to_int())
      let lo = hex_digit(src[i + 2].to_int())
      if hi < 0 || lo < 0 {
        raise config_error("invalid percent-encoding in connection URL")
      }
      bytes.write_byte((hi * 16 + lo).to_byte())
      i += 3
    } else {
      bytes.write_byte(b)
      i += 1
    }
  }
  @utf8.decode(bytes.to_bytes()) catch {
    _ => raise config_error("connection URL is not valid UTF-8")
  }
}

///|
fn parse_ssl_mode(s : String) -> SslMode raise @Sql.SqlError {
  match s {
    "disable" => Disable
    "allow" | "prefer" => Prefer
    "require" => Require
    "verify-ca" => VerifyCa
    "verify-full" => VerifyFull
    _ => raise config_error("unsupported sslmode: " + s)
  }
}

///|
fn parse_positive(name : String, s : String) -> Int32 raise @Sql.SqlError {
  let v = @string.parse_int(s) catch {
    _ => raise config_error("invalid \{name}: \{s}")
  }
  if v < 0 {
    raise config_error("invalid \{name}: \{s}")
  }
  v
}

///|
/// Startup parameters the driver owns; they cannot be set through `startup_params`.
let reserved_params : Array[String] = [
  "user", "database", "replication", "client_encoding", "DateStyle",
]

///|
/// Parses `postgres://user:password@host:port/database?params` (also
/// `postgresql://`) over `base`'s settings. Supported query parameters: `sslmode`,
/// `sslrootcert`, `channel_binding`, `application_name`, `connect_timeout` (seconds),
/// `statement_timeout` (ms), `options` is rejected; any other key is passed as a startup
/// parameter, except reserved ones (user, database, replication, client_encoding,
/// DateStyle).
pub fn PgConfig::from_url(
  url : String,
  base~ : PgConfig = PgConfig::make(),
) -> PgConfig raise @Sql.SqlError {
  let rest = if url.has_prefix("postgres://") {
    url.clamped_view(start=11)
  } else if url.has_prefix("postgresql://") {
    url.clamped_view(start=13)
  } else {
    raise config_error(
      "connection URL must start with postgres:// or postgresql://",
    )
  }
  let (main, query) = match rest.find("?") {
    Some(i) => (rest.clamped_view(end=i), rest.clamped_view(start=i + 1))
    None => (rest, "")
  }
  let (authority, path) = match main.find("/") {
    Some(i) => (main.clamped_view(end=i), main.clamped_view(start=i + 1))
    None => (main, "")
  }
  let (userinfo, hostport) = match authority.rev_find("@") {
    Some(i) =>
      (Some(authority.clamped_view(end=i)), authority.clamped_view(start=i + 1))
    None => (None, authority)
  }
  let mut cfg = base
  match userinfo {
    Some(ui) =>
      match ui.find(":") {
        Some(i) =>
          cfg = {
            ..cfg,
            user: percent_decode(ui.clamped_view(end=i)),
            password: Some(percent_decode(ui.clamped_view(start=i + 1))),
          }
        None => cfg = { ..cfg, user: percent_decode(ui), }
      }
    None => ()
  }
  if hostport.has_prefix("[") {
    guard hostport.find("]") is Some(close) else {
      raise config_error("invalid IPv6 host in connection URL")
    }
    cfg = { ..cfg, host: hostport.clamped_view(start=1, end=close).to_owned(), }
    let after = hostport.clamped_view(start=close + 1)
    if after.has_prefix(":") {
      cfg = {
        ..cfg,
        port: parse_positive("port", after.clamped_view(start=1).to_owned()),
      }
    }
  } else if hostport != "" {
    match hostport.rev_find(":") {
      Some(i) =>
        cfg = {
          ..cfg,
          host: percent_decode(hostport.clamped_view(end=i)),
          port: parse_positive(
            "port",
            hostport.clamped_view(start=i + 1).to_owned(),
          ),
        }
      None => cfg = { ..cfg, host: percent_decode(hostport), }
    }
  }
  if cfg.port < 1 || cfg.port > 65535 {
    raise config_error("invalid port: \{cfg.port}")
  }
  if path != "" {
    cfg = { ..cfg, database: percent_decode(path), }
  }
  let extra = cfg.startup_params.copy()
  if query != "" {
    for pair in query.split("&") {
      if pair == "" {
        continue
      }
      let (k, v) = match pair.find("=") {
        Some(i) =>
          (
            percent_decode(pair.clamped_view(end=i)),
            percent_decode(pair.clamped_view(start=i + 1)),
          )
        None => (percent_decode(pair), "")
      }
      match k {
        "sslmode" => cfg = { ..cfg, ssl_mode: parse_ssl_mode(v), }
        "sslrootcert" => cfg = { ..cfg, ssl_root_cert: Some(v), }
        "channel_binding" =>
          cfg = {
            ..cfg,
            channel_binding: match v {
              "disable" => NoChannelBinding
              "prefer" => PreferChannelBinding
              "require" => RequireChannelBinding
              _ => raise config_error("unsupported channel_binding: " + v)
            },
          }
        "application_name" => cfg = { ..cfg, application_name: Some(v), }
        "connect_timeout" =>
          cfg = { ..cfg, connect_timeout_ms: parse_positive(k, v) * 1000, }
        "statement_timeout" =>
          cfg = { ..cfg, statement_timeout_ms: Some(parse_positive(k, v)), }
        "options" =>
          raise config_error("the options startup parameter is not supported")
        _ => {
          if reserved_params.contains(k) {
            raise config_error("startup parameter \{k} is reserved")
          }
          extra.push((k, v))
        }
      }
    }
  }
  { ..cfg, startup_params: extra, }
}

///|
/// The startup parameters sent to the server.
pub fn PgConfig::startup_parameters(
  self : PgConfig,
) -> Array[(String, String)] raise @Sql.SqlError {
  let out : Array[(String, String)] = [
    ("user", self.user),
    ("database", self.database),
    ("client_encoding", "UTF8"),
    ("DateStyle", "ISO, MDY"),
  ]
  if self.application_name is Some(a) {
    out.push(("application_name", a))
  }
  if self.statement_timeout_ms is Some(ms) {
    out.push(("statement_timeout", ms.to_string()))
  }
  for p in self.startup_params {
    if reserved_params.contains(p.0) || p.0 == "options" {
      raise config_error("startup parameter \{p.0} is reserved")
    }
    out.push(p)
  }
  out
}

///|
/// Milliseconds of a duration, clamped to the Int32 range (infinite: the maximum).
fn duration_ms(d : @Concurrent.Duration) -> Int32 {
  match d.to_millis() {
    Some(ms) if ms <= 0L => 0
    Some(ms) if ms < 2147483647L => ms.to_int()
    _ => 2147483647
  }
}

///|
fn[A] config_field(
  c : @Config.Config[PgConfig],
  f : @Config.Config[A]?,
  set : (PgConfig, A) -> PgConfig,
) -> @Config.Config[PgConfig] {
  match f {
    Some(f) => c.zip(f).map(p => set(p.0, p.1))
    None => c
  }
}

///|
/// A `@Config.Config` descriptor of a `PgConfig` assembled from optional per-field
/// configs (Effect `Config.Wrap<PgPoolConfig>` for `PgClient.layerConfig`): `url` is
/// parsed over `base` first, then each given field overrides it, as in
/// @effect/sql-pg. Every given config must load; wrap one with
/// `@Config.Config::option` or `with_default` to make it optional. `ssl_mode` takes
/// libpq names (`disable`, `prefer`, `require`, `verify-ca`, `verify-full`). An invalid
/// URL or sslmode is reported as invalid data. For example
/// `PgConfig::config(url=@Config.Config::redacted("DATABASE_URL"))` reads a
/// `postgres://` URL from `DATABASE_URL`.
pub fn PgConfig::config(
  url? : @Config.Config[@Config.Redacted[String]],
  host? : @Config.Config[String],
  port? : @Config.Config[Int32],
  database? : @Config.Config[String],
  username? : @Config.Config[String],
  password? : @Config.Config[@Config.Redacted[String]],
  ssl_mode? : @Config.Config[String],
  application_name? : @Config.Config[String],
  max_connections? : @Config.Config[Int32],
  min_connections? : @Config.Config[Int32],
  connect_timeout? : @Config.Config[@Concurrent.Duration],
  idle_timeout? : @Config.Config[@Concurrent.Duration],
  connection_ttl? : @Config.Config[@Concurrent.Duration],
  acquire_timeout? : @Config.Config[@Concurrent.Duration],
  statement_timeout? : @Config.Config[@Concurrent.Duration],
  base~ : PgConfig = PgConfig::make(),
) -> @Config.Config[PgConfig] {
  let mut c : @Config.Config[PgConfig] = @Config.Config::succeed(base)
  if url is Some(u) {
    c = c
      .zip(u)
      .map_or_fail(p => {
        Ok(PgConfig::from_url(p.1.value(), base=p.0)) catch {
          e => Err(e.message())
        }
      })
  }
  c = config_field(c, host, (cfg, v) => { ..cfg, host: v, })
  c = config_field(c, port, (cfg, v) => { ..cfg, port: v, })
  c = config_field(c, database, (cfg, v) => { ..cfg, database: v, })
  c = config_field(c, username, (cfg, v) => { ..cfg, user: v, })
  c = config_field(c, password, (cfg, v) => {
    ..cfg,
    password: Some(v.value()),
  })
  if ssl_mode is Some(s) {
    c = c
      .zip(s)
      .map_or_fail(p => {
        Ok({ ..p.0, ssl_mode: parse_ssl_mode(p.1), }) catch {
          e => Err(e.message())
        }
      })
  }
  c = config_field(c, application_name, (cfg, v) => {
    ..cfg,
    application_name: Some(v),
  })
  c = config_field(c, max_connections, (cfg, v) => {
    ..cfg,
    max_connections: v,
  })
  c = config_field(c, min_connections, (cfg, v) => {
    ..cfg,
    min_connections: v,
  })
  c = config_field(c, connect_timeout, (cfg, v) => {
    ..cfg,
    connect_timeout_ms: duration_ms(v),
  })
  c = config_field(c, idle_timeout, (cfg, v) => {
    ..cfg,
    idle_timeout_ms: duration_ms(v),
  })
  c = config_field(c, connection_ttl, (cfg, v) => {
    ..cfg,
    connection_ttl_ms: duration_ms(v),
  })
  c = config_field(c, acquire_timeout, (cfg, v) => {
    ..cfg,
    acquire_timeout_ms: Some(duration_ms(v)),
  })
  c = config_field(c, statement_timeout, (cfg, v) => {
    ..cfg,
    statement_timeout_ms: Some(duration_ms(v)),
  })
  c
}
