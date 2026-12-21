/// - **Overlay**: builder-values — Redis connection configuration, `redis://` URL parsing, and reserve-pool options.

///|
/// Options for the pool of connections behind `Redis::reserve`
/// (Effect `PoolOptions`).
#derive(Eq, @debug.Debug)
pub(all) struct PoolOptions {
  /// Maximum number of reserved connections, default `10`.
  max_connections : Int32
  /// Connections kept open while idle, default `0`.
  min_connections : Int32
  /// How long a connection above `min_connections` stays idle before it is
  /// closed, default 60 seconds. `0` disables idle expiry.
  idle_timeout_ms : Int64
  /// How long `reserve` waits for a connection before failing with a
  /// `RedisError::Timeout`. `None` means wait indefinitely.
  acquire_timeout_ms : Int32?
}

///|
/// Default reserve-pool options: at most 10 connections, none kept idle, 60 s
/// idle timeout, no acquire timeout.
pub fn PoolOptions::default() -> PoolOptions {
  {
    max_connections: 10,
    min_connections: 0,
    idle_timeout_ms: 60000L,
    acquire_timeout_ms: None,
  }
}

///|
/// Redis client configuration: address, credentials, database, TLS, and pools.
#derive(Eq)
pub(all) struct RedisConfig {
  host : String
  port : Int32
  username : String?
  password : String?
  /// Logical database index sent with `SELECT` after connect (`0` is the default).
  database : Int32
  /// Use TLS (`rediss://`). Supported on native and wasm; JS returns
  /// `UnsupportedError` from `@Net.Socket::connect_tls`.
  tls : Bool
  /// TLS trust policy when `tls` is true.
  tls_trust : @Net.TlsTrust
  connect_timeout_ms : Int32
  /// Maximum number of shared command connections, default `10`.
  max_connections : Int32
  /// Command connections kept open while idle, default `0`.
  min_connections : Int32
  idle_timeout_ms : Int64
  acquire_timeout_ms : Int32?
  /// Pool used by `Redis::reserve`.
  pool : PoolOptions
}

///|
pub impl @debug.Debug for RedisConfig with fn to_repr(self) {
  let redacted_password = match self.password {
    Some(_) => @debug.Repr::literal("Some(\"<redacted>\")")
    None => @debug.Repr::literal("None")
  }
  @debug.Repr::record({
    "host": @debug.Repr(self.host),
    "port": @debug.Repr(self.port),
    "username": @debug.Repr(self.username),
    "password": redacted_password,
    "database": @debug.Repr(self.database),
    "tls": @debug.Repr(self.tls),
    "tls_trust": @debug.Repr(self.tls_trust),
    "connect_timeout_ms": @debug.Repr(self.connect_timeout_ms),
    "max_connections": @debug.Repr(self.max_connections),
    "min_connections": @debug.Repr(self.min_connections),
    "idle_timeout_ms": @debug.Repr(self.idle_timeout_ms),
    "acquire_timeout_ms": @debug.Repr(self.acquire_timeout_ms),
    "pool": @debug.Repr(self.pool),
  })
}

///|
/// Default configuration: `127.0.0.1:6379`, database `0`, no auth, no TLS,
/// 5 s connect timeout, command and reserve pools of 10.
pub fn RedisConfig::make(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 6379,
  username? : String,
  password? : String,
  database~ : Int32 = 0,
  tls~ : Bool = false,
  tls_trust~ : @Net.TlsTrust = SystemRoot,
  connect_timeout_ms~ : Int32 = 5000,
  max_connections~ : Int32 = 10,
  min_connections~ : Int32 = 0,
  idle_timeout_ms~ : Int64 = 60000L,
  acquire_timeout_ms? : Int32,
  pool~ : PoolOptions = PoolOptions::default(),
) -> RedisConfig {
  {
    host,
    port,
    username,
    password,
    database,
    tls,
    tls_trust,
    connect_timeout_ms,
    max_connections,
    min_connections,
    idle_timeout_ms,
    acquire_timeout_ms,
    pool,
  }
}

///|
fn percent_decode(
  s : StringView,
  plus_as_space~ : Bool = false,
) -> String raise RedisError {
  let bytes = @buffer.Buffer()
  let src = @utf8.encode(s)
  let mut i = 0
  while i < src.length() {
    let b = src[i]
    if b == b'%' {
      if i + 2 >= src.length() {
        raise redis_config_error("invalid percent-encoding in connection URL")
      }
      let hi = hex_digit(src[i + 1].to_int())
      let lo = hex_digit(src[i + 2].to_int())
      if hi < 0 || lo < 0 {
        raise redis_config_error("invalid percent-encoding in connection URL")
      }
      bytes.write_byte((hi * 16 + lo).to_byte())
      i = i + 3
    } else if plus_as_space && b == b'+' {
      bytes.write_byte(b' ')
      i = i + 1
    } else {
      bytes.write_byte(b)
      i = i + 1
    }
  }
  @utf8.decode(bytes.to_bytes()) catch {
    _ => raise redis_config_error("connection URL is not valid UTF-8")
  }
}

///|
fn hex_digit(n : Int32) -> Int32 {
  if n >= 48 && n <= 57 {
    n - 48
  } else if n >= 65 && n <= 70 {
    n - 55
  } else if n >= 97 && n <= 102 {
    n - 87
  } else {
    -1
  }
}

///|
fn parse_positive(name : String, text : String) -> Int32 raise RedisError {
  let n = @string.parse_int(text) catch {
    _ => raise redis_config_error("invalid \{name}: \{text}")
  }
  if n < 1 {
    raise redis_config_error("invalid \{name}: \{text}")
  }
  n
}

///|
fn parse_non_negative_i64(
  name : String,
  text : String,
) -> Int64 raise RedisError {
  let n = @string.parse_int64(text) catch {
    _ => raise redis_config_error("invalid \{name}: \{text}")
  }
  if n < 0L {
    raise redis_config_error("invalid \{name}: \{text}")
  }
  n
}

///|
fn parse_non_negative_i32(
  name : String,
  text : String,
) -> Int32 raise RedisError {
  let n = parse_non_negative_i64(name, text)
  if n > 2147483647L {
    raise redis_config_error("invalid \{name}: \{text}")
  }
  n.to_int()
}

///|
/// Parses `redis://[username:password@]host[:port][/db][?params]` (also
/// `rediss://` for TLS). Supported query parameters: `db`, `username`,
/// `password`, `connect_timeout` (seconds), `max_connections`,
/// `min_connections`, `idle_timeout` (milliseconds), `acquire_timeout`
/// (milliseconds), `tls` (`true`/`false`), `tls_trust` (`system` /
/// `no_verification`).
pub fn RedisConfig::from_url(
  url : String,
  base~ : RedisConfig = RedisConfig::make(),
) -> RedisConfig raise RedisError {
  let (tls, rest) = if url.has_prefix("rediss://") {
    (true, url.clamped_view(start=9))
  } else if url.has_prefix("redis://") {
    (false, url.clamped_view(start=8))
  } else {
    raise redis_config_error(
      "connection URL must start with redis:// or rediss://",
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
  let mut cfg = { ..base, tls, }
  match userinfo {
    Some(ui) =>
      match ui.find(":") {
        Some(i) => {
          let user = percent_decode(ui.clamped_view(end=i))
          let pass = percent_decode(ui.clamped_view(start=i + 1))
          cfg = {
            ..cfg,
            username: if user == "" {
              None
            } else {
              Some(user)
            },
            password: Some(pass),
          }
        }
        None => {
          let token = percent_decode(ui)
          // `redis://:password@host` is a password only; a lone token is a password
          // (common Redis URL form) unless it is clearly a username-only value.
          cfg = { ..cfg, username: None, password: Some(token), }
        }
      }
    None => ()
  }
  if hostport.has_prefix("[") {
    guard hostport.find("]") is Some(close) else {
      raise redis_config_error("invalid IPv6 host in connection URL")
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
    raise redis_config_error("invalid port: \{cfg.port}")
  }
  if path != "" {
    let db_text = percent_decode(path)
    if db_text != "" {
      cfg = { ..cfg, database: parse_non_negative_i32("db", db_text), }
    }
  }
  if query != "" {
    for pair in query.split("&") {
      if pair == "" {
        continue
      }
      let (k, v) = match pair.find("=") {
        Some(i) =>
          (
            percent_decode(pair.clamped_view(end=i), plus_as_space=true),
            percent_decode(pair.clamped_view(start=i + 1), plus_as_space=true),
          )
        None => (percent_decode(pair, plus_as_space=true), "")
      }
      match k {
        "db" | "database" =>
          cfg = { ..cfg, database: parse_non_negative_i32("db", v), }
        "username" =>
          cfg = { ..cfg, username: if v == "" { None } else { Some(v) }, }
        "password" => cfg = { ..cfg, password: Some(v), }
        "connect_timeout" => {
          let secs = parse_positive(k, v)
          if secs > 2147483 {
            raise redis_config_error("invalid \{k}: \{v}")
          }
          cfg = { ..cfg, connect_timeout_ms: secs * 1000, }
        }
        "max_connections" =>
          cfg = { ..cfg, max_connections: parse_positive(k, v), }
        "min_connections" =>
          cfg = { ..cfg, min_connections: parse_non_negative_i32(k, v), }
        "idle_timeout" =>
          cfg = { ..cfg, idle_timeout_ms: parse_non_negative_i64(k, v), }
        "acquire_timeout" =>
          cfg = { ..cfg, acquire_timeout_ms: Some(parse_positive(k, v)), }
        "tls" =>
          cfg = {
            ..cfg,
            tls: match v {
              "true" | "1" | "yes" => true
              "false" | "0" | "no" => false
              _ => raise redis_config_error("unsupported tls: " + v)
            },
          }
        "tls_trust" =>
          cfg = {
            ..cfg,
            tls_trust: match v {
              "system" => SystemRoot
              "no_verification" | "insecure" => NoVerification
              _ => raise redis_config_error("unsupported tls_trust: " + v)
            },
          }
        _ => ()
      }
    }
  }
  if cfg.database < 0 {
    raise redis_config_error("invalid db: \{cfg.database}")
  }
  cfg
}

///|
/// Percent-encode `%` and `:` so store or rate-limit keys cannot overlap
/// (Effect `escapeKeySegment`).
pub fn escape_key_segment(segment : String) -> String {
  let sb = StringBuilder()
  for c in segment {
    match c {
      '%' => sb.write_string("%25")
      ':' => sb.write_string("%3A")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Store-id prefix `<escaped>:` (Effect `storeNamespace`).
pub fn store_namespace(store_id : String) -> String {
  escape_key_segment(store_id) + ":"
}

///|
/// Escape `\`, `*`, `?`, `[` and `]` so they are literal in a Redis `KEYS` /
/// `SCAN MATCH` glob (Effect `escapeRedisGlob`).
pub fn escape_redis_glob(pattern : String) -> String {
  let sb = StringBuilder()
  for c in pattern {
    match c {
      '\\' | '*' | '?' | '[' | ']' => {
        sb.write_char('\\')
        sb.write_char(c)
      }
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// A `@Config.Config[RedisConfig]` assembled from optional per-field configs
/// (Effect-style `layerConfig`). `url` is parsed over `base` first, then each
/// given field overrides it. Every given config must load.
pub fn RedisConfig::config(
  base~ : RedisConfig = RedisConfig::make(),
  url? : @Config.Config[String],
  host? : @Config.Config[String],
  port? : @Config.Config[Int32],
  username? : @Config.Config[String],
  password? : @Config.Config[String],
  database? : @Config.Config[Int32],
) -> @Config.Config[RedisConfig] {
  let mut c : @Config.Config[RedisConfig] = @Config.Config::succeed(base)
  if url is Some(u) {
    c = c
      .zip(u)
      .map_or_fail(p => {
        Ok(RedisConfig::from_url(p.1, base=p.0)) catch {
          e => Err(e.message())
        }
      })
  }
  c = redis_config_field(c, host, (cfg, v) => { ..cfg, host: v, })
  c = redis_config_field(c, port, (cfg, v) => { ..cfg, port: v, })
  c = redis_config_field(c, username, (cfg, v) => { ..cfg, username: Some(v), })
  c = redis_config_field(c, password, (cfg, v) => { ..cfg, password: Some(v), })
  c = redis_config_field(c, database, (cfg, v) => { ..cfg, database: v, })
  c
}

///|
fn[A] redis_config_field(
  c : @Config.Config[RedisConfig],
  f : @Config.Config[A]?,
  set : (RedisConfig, A) -> RedisConfig,
) -> @Config.Config[RedisConfig] {
  match f {
    Some(f) => c.zip(f).map(p => set(p.0, p.1))
    None => c
  }
}
