/// - **Overlay**: sum-view — Typed MCP client failure reasons with Effect's messages (Effect McpClientError).

///|
/// Why an MCP client operation failed (Effect `McpClientError.McpClientErrorReason`).
#derive(Eq, @debug.Debug)
pub(all) enum McpClientErrorReason {
  /// The transport failed (process exit, socket error, closed stdout).
  TransportError(description~ : String?)
  /// The server answered with a JSON-RPC error or broke the protocol.
  ProtocolError(code~ : Int32?, data~ : Json?, description~ : String?)
  /// Streamable HTTP returned a non-success status.
  HttpError(
    status~ : Int32,
    code~ : Int32?,
    data~ : Json?,
    description~ : String?,
    www_authenticate~ : String?,
    retry_after~ : String?,
  )
  /// The server or the negotiated revision does not support the operation.
  UnsupportedError(description~ : String)
  /// The client or its session is closed.
  ClosedError(session_expired~ : Bool, description~ : String?)
  /// An operation exceeded its deadline.
  TimeoutError(operation~ : String)
  /// A size or discovery limit was exceeded.
  LimitError(description~ : String)
  /// Invalid client configuration.
  ConfigurationError(description~ : String)
  /// A result failed schema validation.
  ValidationError(description~ : String)
  /// `tools/call` returned `isError: true`.
  ToolError(result~ : CallToolResult)
}

///|
/// Effect's message for the reason (e.g. `"MCP tools/call deadline exceeded"`).
pub fn McpClientErrorReason::message(self : McpClientErrorReason) -> String {
  match self {
    TransportError(description~) =>
      description.unwrap_or("MCP transport failed")
    ProtocolError(code~, description~, ..) => {
      let message = description.unwrap_or("MCP protocol error")
      match code {
        None => message
        Some(c) => "\{message} (code \{c})"
      }
    }
    HttpError(status~, description~, ..) =>
      match description {
        None => "MCP HTTP status \{status}"
        Some(d) => "MCP HTTP status \{status}: \{d}"
      }
    UnsupportedError(description~)
    | LimitError(description~)
    | ConfigurationError(description~)
    | ValidationError(description~) => description
    ClosedError(session_expired~, description~) =>
      if session_expired {
        "MCP session expired"
      } else {
        description.unwrap_or("MCP connection closed")
      }
    TimeoutError(operation~) => "MCP \{operation} deadline exceeded"
    ToolError(result~) => {
      for block in result.content {
        if block is TextContent(text~, ..) {
          return "MCP tool reported an error: \{text}"
        }
      }
      "MCP tool reported an error"
    }
  }
}

///|
/// An MCP client failure (Effect `McpClientError.McpClientError`).
#derive(Eq, @debug.Debug)
pub(all) suberror McpClientError {
  McpClientError(reason~ : McpClientErrorReason)
}

///|
/// Wrap a reason.
pub fn McpClientError::make(reason : McpClientErrorReason) -> McpClientError {
  McpClientError(reason~)
}

///|
/// The failure reason.
pub fn McpClientError::reason(self : McpClientError) -> McpClientErrorReason {
  match self {
    McpClientError(reason~) => reason
  }
}

///|
/// The reason's message.
pub fn McpClientError::message(self : McpClientError) -> String {
  self.reason().message()
}

///|
/// Render as the reason's message.
pub impl Show for McpClientError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
fn McpClientError::from_mcp(err : McpError) -> McpClientError {
  McpClientError(
    reason=ProtocolError(
      code=Some(err.code()),
      data=err.data(),
      description=Some(err.message()),
    ),
  )
}

///|
fn client_protocol_error(description : String) -> McpClientError {
  McpClientError(
    reason=ProtocolError(code=None, data=None, description=Some(description)),
  )
}

///|
fn client_transport_error(description : String) -> McpClientError {
  McpClientError(reason=TransportError(description=Some(description)))
}

///|
fn client_closed_error() -> McpClientError {
  McpClientError(reason=ClosedError(session_expired=false, description=None))
}
