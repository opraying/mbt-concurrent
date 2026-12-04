/// - **Overlay**: builder-values — Redis command, protocol, connection, and configuration errors (Effect `persistence/Redis.RedisError`).

///|
/// Error raised by Redis command, script, or connection operations
/// (Effect `RedisError`).
#derive(Eq)
pub(all) suberror RedisError {
  /// A RESP framing or protocol violation.
  Protocol(String)
  /// The TCP/TLS transport failed or the connection is closed.
  Connection(String)
  /// The server returned a Redis error reply (including `NOSCRIPT`).
  Command(String)
  /// Timed out waiting to connect or to reserve a pooled connection.
  Timeout(String)
  /// A connection URL or configuration value is invalid.
  Config(String)
}

///|
pub fn RedisError::message(self : RedisError) -> String {
  match self {
    Protocol(m) => m
    Connection(m) => m
    Command(m) => m
    Timeout(m) => m
    Config(m) => m
  }
}

///|
pub impl Show for RedisError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
pub extend RedisError with Show::{output, to_string}

///|
/// Whether this error is a Redis `NOSCRIPT` reply, which means `EVALSHA` missed
/// the script cache and the client should `SCRIPT LOAD` again.
pub fn RedisError::is_noscript(self : RedisError) -> Bool {
  match self {
    Command(m) => m.has_prefix("NOSCRIPT")
    _ => false
  }
}

///|
fn redis_connection_error(message : String) -> RedisError {
  Connection(message)
}

///|
fn redis_protocol_error(message : String) -> RedisError {
  Protocol(message)
}

///|
fn redis_command_error(message : String) -> RedisError {
  Command(message)
}

///|
fn redis_timeout_error(message : String) -> RedisError {
  Timeout(message)
}

///|
fn redis_config_error(message : String) -> RedisError {
  Config(message)
}
