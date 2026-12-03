/// - **Overlay**: sum-view — MCP JSON-RPC error model and the spec error codes (Effect McpSchema errors).

///|
/// JSON-RPC 2.0 parse error code (Effect `McpSchema.PARSE_ERROR_CODE`).
pub const PARSE_ERROR_CODE : Int32 = -32700

///|
/// JSON-RPC 2.0 invalid request code (Effect `McpSchema.INVALID_REQUEST_ERROR_CODE`).
pub const INVALID_REQUEST_ERROR_CODE : Int32 = -32600

///|
/// JSON-RPC 2.0 method not found code (Effect `McpSchema.METHOD_NOT_FOUND_ERROR_CODE`).
pub const METHOD_NOT_FOUND_ERROR_CODE : Int32 = -32601

///|
/// JSON-RPC 2.0 invalid params code (Effect `McpSchema.INVALID_PARAMS_ERROR_CODE`).
pub const INVALID_PARAMS_ERROR_CODE : Int32 = -32602

///|
/// JSON-RPC 2.0 internal error code (Effect `McpSchema.INTERNAL_ERROR_CODE`).
pub const INTERNAL_ERROR_CODE : Int32 = -32603

///|
/// MCP header mismatch code (Effect `McpSchema.HEADER_MISMATCH_ERROR_CODE`).
pub const HEADER_MISMATCH_ERROR_CODE : Int32 = -32020

///|
/// MCP unsupported protocol version code
/// (Effect `McpSchema.UNSUPPORTED_PROTOCOL_VERSION_ERROR_CODE`).
pub const UNSUPPORTED_PROTOCOL_VERSION_ERROR_CODE : Int32 = -32022

///|
/// Legacy MCP "resource not found" code used by `resources/read`
/// (Effect internal `LEGACY_RESOURCE_NOT_FOUND_ERROR_CODE`).
pub const RESOURCE_NOT_FOUND_ERROR_CODE : Int32 = -32002

///|
/// An MCP JSON-RPC error object `{ code, message, data? }` (Effect
/// `McpSchema.McpError`: `ParseError | InvalidRequest | MethodNotFound |
/// InvalidParams | InternalError | McpErrorBase`). Raising one from a server
/// handler answers the request with exactly this error.
#derive(Eq, @debug.Debug)
pub(all) suberror McpError {
  ParseError(message~ : String, data~ : Json?)
  InvalidRequest(message~ : String, data~ : Json?)
  MethodNotFound(message~ : String, data~ : Json?)
  InvalidParams(message~ : String, data~ : Json?)
  InternalError(message~ : String, data~ : Json?)
  McpErrorBase(code~ : Int32, message~ : String, data~ : Json?)
}

///|
/// Build an `McpError` from a raw code, choosing the tagged variant for the
/// five JSON-RPC codes and `McpErrorBase` for every other code.
pub fn McpError::make(code : Int32, message : String, data? : Json) -> McpError {
  match code {
    PARSE_ERROR_CODE => ParseError(message~, data~)
    INVALID_REQUEST_ERROR_CODE => InvalidRequest(message~, data~)
    METHOD_NOT_FOUND_ERROR_CODE => MethodNotFound(message~, data~)
    INVALID_PARAMS_ERROR_CODE => InvalidParams(message~, data~)
    INTERNAL_ERROR_CODE => InternalError(message~, data~)
    _ => McpErrorBase(code~, message~, data~)
  }
}

///|
/// `-32700 Parse error` (Effect `McpSchema.ParseError`).
pub fn McpError::parse_error(
  message~ : String = "Parse error",
  data? : Json,
) -> McpError {
  ParseError(message~, data~)
}

///|
/// `-32600` invalid request (Effect `McpSchema.InvalidRequest`).
pub fn McpError::invalid_request(message : String, data? : Json) -> McpError {
  InvalidRequest(message~, data~)
}

///|
/// `-32601` method not found (Effect `McpSchema.MethodNotFound`).
pub fn McpError::method_not_found(message : String, data? : Json) -> McpError {
  MethodNotFound(message~, data~)
}

///|
/// `-32602` invalid params (Effect `McpSchema.InvalidParams`).
pub fn McpError::invalid_params(message : String, data? : Json) -> McpError {
  InvalidParams(message~, data~)
}

///|
/// `-32603` internal error (Effect `McpSchema.InternalError`).
pub fn McpError::internal_error(message : String, data? : Json) -> McpError {
  InternalError(message~, data~)
}

///|
/// The JSON-RPC error code.
pub fn McpError::code(self : McpError) -> Int32 {
  match self {
    ParseError(..) => PARSE_ERROR_CODE
    InvalidRequest(..) => INVALID_REQUEST_ERROR_CODE
    MethodNotFound(..) => METHOD_NOT_FOUND_ERROR_CODE
    InvalidParams(..) => INVALID_PARAMS_ERROR_CODE
    InternalError(..) => INTERNAL_ERROR_CODE
    McpErrorBase(code~, ..) => code
  }
}

///|
/// The human readable JSON-RPC error message.
pub fn McpError::message(self : McpError) -> String {
  match self {
    ParseError(message~, ..)
    | InvalidRequest(message~, ..)
    | MethodNotFound(message~, ..)
    | InvalidParams(message~, ..)
    | InternalError(message~, ..)
    | McpErrorBase(message~, ..) => message
  }
}

///|
/// The optional JSON-RPC error `data` member.
pub fn McpError::data(self : McpError) -> Json? {
  match self {
    ParseError(data~, ..)
    | InvalidRequest(data~, ..)
    | MethodNotFound(data~, ..)
    | InvalidParams(data~, ..)
    | InternalError(data~, ..)
    | McpErrorBase(data~, ..) => data
  }
}

///|
/// Encode as the JSON-RPC error object `{ "code", "message", "data"? }`.
pub fn McpError::to_json(self : McpError) -> Json {
  let m : Map[String, Json] = Map([])
  m["code"] = Json::number(self.code().to_double())
  m["message"] = Json::string(self.message())
  if self.data() is Some(d) {
    m["data"] = d
  }
  Json::object(m)
}

///|
/// Decode a JSON-RPC error object; malformed input raises `InvalidRequest`.
pub fn McpError::from_json(json : Json) -> McpError raise McpError {
  let m = expect_object(json, "error")
  let code = req_int(m, "code", "error")
  let message = req_string(m, "message", "error")
  McpError::make(code, message, data?=m.get("data"))
}

///|
/// Render as `"<message> (code <code>)"`.
pub impl Show for McpError with fn output(self, logger) {
  logger.write_string(self.message())
  logger.write_string(" (code ")
  logger.write_string(self.code().to_string())
  logger.write_string(")")
}

///|
/// Name of an MCP protocol revision rejected by a peer.
fn unsupported_version_error(
  requested : String,
  supported : ArrayView[String],
) -> McpError {
  McpErrorBase(
    code=UNSUPPORTED_PROTOCOL_VERSION_ERROR_CODE,
    message="Unsupported protocol version '\{requested}'; supported versions: \{supported.join(", ")}",
    data=Some(
      Json::object({
        "supported": Json::array(supported.iter().map(Json::string).to_array()),
        "requested": Json::string(requested),
      }),
    ),
  )
}

///|
/// An invalid server option (Effect `Cause.IllegalArgumentError`): raised by
/// `McpServer::http_router` for a non-positive `max_sessions`.
pub(all) suberror McpIllegalArgumentError {
  McpIllegalArgumentError(@Concurrent.IllegalArgumentError)
}
