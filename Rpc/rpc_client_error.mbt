/// - **Overlay**: sum-view — Client-side RPC transport, protocol, and call error types.

///|
/// Client-side protocol or transport failure raised before a remote RPC handler
/// returns its declared typed error (Effect `RpcClientError`).
#derive(Eq, @debug.Debug)
pub(all) suberror RpcClientError {
  HttpError(@Http.HttpClientError)
  Defect(message~ : String, cause~ : String)
  ProtocolError(message~ : String)
  DecodeError(message~ : String)
  EncodeError(message~ : String)
  Disconnected(message~ : String)
}

///|
/// Construct an `RpcClientError::Defect` representing a client-side protocol
/// violation or malformed frame.
pub fn RpcClientError::defect(
  message : String,
  cause~ : String = "",
) -> RpcClientError {
  Defect(message~, cause~)
}

///|
/// Construct an `RpcClientError::HttpError` wrapping an HTTP transport failure.
pub fn RpcClientError::http(err : @Http.HttpClientError) -> RpcClientError {
  HttpError(err)
}

///|
/// Construct an `RpcClientError::ProtocolError`.
pub fn RpcClientError::protocol(message : String) -> RpcClientError {
  ProtocolError(message~)
}

///|
/// Construct an `RpcClientError::DecodeError`.
pub fn RpcClientError::decode(message : String) -> RpcClientError {
  DecodeError(message~)
}

///|
/// Construct an `RpcClientError::EncodeError`.
pub fn RpcClientError::encode(message : String) -> RpcClientError {
  EncodeError(message~)
}

///|
/// Construct an `RpcClientError::Disconnected`.
pub fn RpcClientError::disconnected(message : String) -> RpcClientError {
  Disconnected(message~)
}

///|
/// Human-readable message describing this client error.
pub fn RpcClientError::message(self : RpcClientError) -> String {
  match self {
    HttpError(err) => "HttpError: \{err.message()}"
    Defect(message~, cause~) =>
      if cause == "" {
        "RpcClientDefect: \{message}"
      } else {
        "RpcClientDefect: \{message} (\{cause})"
      }
    ProtocolError(message~) => "ProtocolError: \{message}"
    DecodeError(message~) => "DecodeError: \{message}"
    EncodeError(message~) => "EncodeError: \{message}"
    Disconnected(message~) => "Disconnected: \{message}"
  }
}

///|
/// Format this error for `Show`.
pub fn RpcClientError::output(self : RpcClientError, logger : &Logger) -> Unit {
  logger.write_string(self.message())
}

///|
pub impl Show for RpcClientError with fn output(self, logger) {
  self.output(logger)
}

///|
/// Combined error type returned by `RpcClient::call` and `RpcClient::call_stream`,
/// distinguishing typed remote procedure errors (`RpcError(E)`) from client
/// transport/protocol errors (`ClientError(RpcClientError)`).
#derive(Eq, @debug.Debug)
pub(all) enum RpcCallError[E] {
  RpcError(E)
  MiddlewareError(middleware~ : String, error~ : Json)
  ClientError(RpcClientError)
}

///|
/// Extract the typed RPC error if this is `RpcError`.
pub fn[E] RpcCallError::as_rpc_error(self : RpcCallError[E]) -> E? {
  match self {
    RpcError(e) => Some(e)
    MiddlewareError(..) | ClientError(_) => None
  }
}

///|
/// Extract the middleware name and encoded JSON error if this is `MiddlewareError`.
pub fn[E] RpcCallError::as_middleware_error(
  self : RpcCallError[E],
) -> (String, Json)? {
  match self {
    MiddlewareError(middleware~, error~) => Some((middleware, error))
    RpcError(_) | ClientError(_) => None
  }
}

///|
/// Decode a `MiddlewareError`'s JSON payload using `schema`, returning `None`
/// if this error is not a `MiddlewareError`.
pub fn[E, M] RpcCallError::decode_middleware_error(
  self : RpcCallError[E],
  schema : @Schema.Schema[M],
) -> Result[M, String]? {
  match self {
    MiddlewareError(error~, ..) =>
      match schema.decode_result(error) {
        Ok(v) => Some(Ok(v))
        Err(issue) => Some(Err(issue.format()))
      }
    RpcError(_) | ClientError(_) => None
  }
}

///|
/// Extract the client transport/protocol error if this is `ClientError`.
pub fn[E] RpcCallError::as_client_error(
  self : RpcCallError[E],
) -> RpcClientError? {
  match self {
    RpcError(_) | MiddlewareError(..) => None
    ClientError(err) => Some(err)
  }
}

///|
/// Returns `true` when this error originated from the remote RPC's declared error schema.
pub fn[E] RpcCallError::is_rpc_error(self : RpcCallError[E]) -> Bool {
  self is RpcError(_)
}

///|
/// Returns `true` when this error originated from an attached middleware's error schema.
pub fn[E] RpcCallError::is_middleware_error(self : RpcCallError[E]) -> Bool {
  self is MiddlewareError(..)
}

///|
/// Returns `true` when this error is a client transport or protocol error.
pub fn[E] RpcCallError::is_client_error(self : RpcCallError[E]) -> Bool {
  self is ClientError(_)
}

///|
/// Map the inner RPC error value while preserving middleware and client errors.
pub fn[E, E2] RpcCallError::map_rpc_error(
  self : RpcCallError[E],
  f : (E) -> E2,
) -> RpcCallError[E2] {
  match self {
    RpcError(e) => RpcError(f(e))
    MiddlewareError(middleware~, error~) => MiddlewareError(middleware~, error~)
    ClientError(err) => ClientError(err)
  }
}

///|
/// Format this call error for `Show`.
pub fn[E : @debug.Debug] RpcCallError::output(
  self : RpcCallError[E],
  logger : &Logger,
) -> Unit {
  match self {
    RpcError(e) => {
      logger.write_string("RpcError(")
      logger.write_string(@debug.to_string(e))
      logger.write_string(")")
    }
    MiddlewareError(middleware~, error~) => {
      logger.write_string("MiddlewareError(")
      logger.write_string(middleware)
      logger.write_string(": ")
      logger.write_string(error.stringify())
      logger.write_string(")")
    }
    ClientError(err) => {
      logger.write_string("ClientError(")
      logger.write_string(err.message())
      logger.write_string(")")
    }
  }
}

///|
pub impl[E : @debug.Debug] Show for RpcCallError[E] with fn output(self, logger) {
  self.output(logger)
}
