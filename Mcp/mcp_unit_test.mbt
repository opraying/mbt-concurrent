///|
test "ProtocolVersion: parsing, negotiation and per-revision features" {
  assert_eq(@Mcp.ProtocolVersion::latest(), V2025_11_25)
  assert_eq(@Mcp.ProtocolVersion::all(), [
    V2025_11_25,
    V2025_06_18,
    V2025_03_26,
    V2024_11_05,
  ])
  for v in @Mcp.ProtocolVersion::all() {
    assert_eq(@Mcp.ProtocolVersion::parse(v.to_string()), Some(v))
  }
  assert_eq(
    @Mcp.ProtocolVersion::parse("2026-07-28"),
    Some(@Mcp.ProtocolVersion::V2026_07_28),
  )
  assert_eq(
    @Mcp.ProtocolVersion::v2024_11_05(),
    @Mcp.ProtocolVersion::V2024_11_05,
  )
  assert_eq(
    @Mcp.ProtocolVersion::v2025_03_26(),
    @Mcp.ProtocolVersion::V2025_03_26,
  )
  assert_eq(
    @Mcp.ProtocolVersion::v2025_06_18(),
    @Mcp.ProtocolVersion::V2025_06_18,
  )
  assert_eq(
    @Mcp.ProtocolVersion::v2025_11_25(),
    @Mcp.ProtocolVersion::V2025_11_25,
  )
  assert_eq(
    @Mcp.ProtocolVersion::v2026_07_28(),
    @Mcp.ProtocolVersion::V2026_07_28,
  )
  assert_true(@Mcp.ProtocolVersion::V2026_07_28.is_stateless())
  assert_false(@Mcp.ProtocolVersion::V2025_11_25.is_stateless())
  // 2026 is parseable and constructible, but is not a default stateful revision.
  assert_false(
    @Mcp.ProtocolVersion::all().contains(@Mcp.ProtocolVersion::V2026_07_28),
  )
  assert_false(@Mcp.ProtocolVersion::V2026_07_28.requires_version_header())
  assert_true(@Mcp.ProtocolVersion::V2025_06_18.requires_version_header())
  assert_eq(
    @Mcp.ProtocolVersion::negotiate_stateful("2026-07-28", [
      @Mcp.ProtocolVersion::V2026_07_28,
      @Mcp.ProtocolVersion::V2025_11_25,
    ]),
    Some(@Mcp.ProtocolVersion::V2025_11_25),
  )
  let supported : Array[@Mcp.ProtocolVersion] = [V2025_06_18, V2024_11_05]
  assert_eq(
    @Mcp.ProtocolVersion::negotiate("2024-11-05", supported),
    V2024_11_05,
  )
  // Unknown or unsupported requests get the server's first (preferred) revision.
  assert_eq(
    @Mcp.ProtocolVersion::negotiate("2025-11-25", supported),
    V2025_06_18,
  )
  assert_eq(@Mcp.ProtocolVersion::negotiate("bogus", supported), V2025_06_18)
  assert_true(@Mcp.ProtocolVersion::V2025_03_26.accepts_batches())
  assert_false(@Mcp.ProtocolVersion::V2025_06_18.accepts_batches())
  assert_false(@Mcp.ProtocolVersion::V2025_03_26.requires_version_header())
  assert_true(@Mcp.ProtocolVersion::V2025_06_18.requires_version_header())
  assert_false(@Mcp.ProtocolVersion::V2024_11_05.supports_progress_message())
  assert_true(@Mcp.ProtocolVersion::V2025_03_26.supports_progress_message())
  assert_true(@Mcp.ProtocolVersion::V2025_11_25.tool_errors_as_results())
  assert_false(@Mcp.ProtocolVersion::V2025_06_18.tool_errors_as_results())
}

///|
test "McpError: JSON-RPC codes and round trip" {
  let errors : Array[@Mcp.McpError] = [
    @Mcp.McpError::parse_error(),
    @Mcp.McpError::invalid_request("bad"),
    @Mcp.McpError::method_not_found("nope"),
    @Mcp.McpError::invalid_params("params", data=Json::number(1)),
    @Mcp.McpError::internal_error("boom"),
    @Mcp.McpError::make(-32002, "Resource 'x' not found"),
  ]
  assert_eq(errors.map(e => e.code()), [
    -32700, -32600, -32601, -32602, -32603, -32002,
  ])
  for e in errors {
    assert_eq(@Mcp.McpError::from_json(e.to_json()), e)
  }
  inspect(
    errors[3].to_json().stringify(),
    content=(
      #|{"code":-32602,"message":"params","data":1}
    ),
  )
  assert_eq(@Mcp.HEADER_MISMATCH_ERROR_CODE, -32020)
  assert_eq(@Mcp.UNSUPPORTED_PROTOCOL_VERSION_ERROR_CODE, -32022)
}

///|
fn parse_error_of(text : String) -> @Mcp.McpError? {
  ignore(@Mcp.JsonRpcMessage::parse(text)) catch {
    e => return Some(e)
  }
  None
}

///|
test "JsonRpcMessage: envelopes" {
  let msgs : Array[@Mcp.JsonRpcMessage] = [
    Request(id=Numeric(1), method_name="ping", params=None),
    Request(
      id=Text("a"),
      method_name="tools/list",
      params=Some(Json::object({})),
    ),
    Notification(method_name="notifications/initialized", params=None),
    Response(id=Numeric(1), result=Json::object({})),
    ErrorResponse(id=None, error=@Mcp.McpError::parse_error()),
  ]
  for m in msgs {
    assert_eq(@Mcp.JsonRpcMessage::parse(m.to_text()), m)
  }
  assert_eq(parse_error_of("{"), Some(@Mcp.McpError::parse_error()))
  assert_eq(
    parse_error_of("{\"id\":true,\"method\":\"x\"}"),
    Some(@Mcp.McpError::invalid_request("Invalid Request")),
  )
}

///|
test "LoggingLevel ordering and names" {
  assert_true(@Mcp.LoggingLevel::Debug < @Mcp.LoggingLevel::Emergency)
  assert_eq(@Mcp.LoggingLevel::parse("warning"), Some(Warning))
  assert_eq(@Mcp.LoggingLevel::parse("WARN"), None)
  assert_eq(@Mcp.LoggingLevel::Critical.to_string(), "critical")
}

///|
test "McpClientError messages follow Effect" {
  let cases : Array[(@Mcp.McpClientErrorReason, String)] = [
    (TransportError(description=None), "MCP transport failed"),
    (
      ProtocolError(code=Some(-32601), data=None, description=Some("x")),
      "x (code -32601)",
    ),
    (
      HttpError(
        status=500,
        code=None,
        data=None,
        description=None,
        www_authenticate=None,
        retry_after=None,
      ),
      "MCP HTTP status 500",
    ),
    (ClosedError(session_expired=true, description=None), "MCP session expired"),
    (
      TimeoutError(operation="initialization"),
      "MCP initialization deadline exceeded",
    ),
    (
      ToolError(
        result=@Mcp.CallToolResult::make([@Mcp.ContentBlock::text("no")]),
      ),
      "MCP tool reported an error: no",
    ),
  ]
  for c in cases {
    assert_eq(@Mcp.McpClientError::make(c.0).message(), c.1)
  }
}

///|
test "random_uuid_v4 is an RFC 4122 version-4 UUID" {
  let seen : Map[String, Bool] = Map([])
  for _ in 0..<64 {
    let id = @Mcp.random_uuid_v4()
    assert_eq(id.length(), 36)
    let parts = id.split("-").map(p => p.to_owned()).to_array()
    assert_eq(parts.map(p => p.length()), [8, 4, 4, 4, 12])
    assert_true(parts[2].has_prefix("4"))
    assert_true(
      parts[3].has_prefix("8") ||
      parts[3].has_prefix("9") ||
      parts[3].has_prefix("a") ||
      parts[3].has_prefix("b"),
    )
    seen[id] = true
  }
  assert_eq(seen.length(), 64)
}

///|
test "tool_json_schema and registration of non-object parameter schemas" {
  inspect(
    @Mcp.tool_json_schema(add_args_schema()).stringify(),
    content=(
      #|{"type":"object","properties":{"a":{"type":"integer","minimum":-2147483648,"maximum":2147483647},"b":{"type":"integer","minimum":-2147483648,"maximum":2147483647}},"required":["a","b"],"additionalProperties":true}
    ),
  )
  let rejected = try {
    ignore(
      @Mcp.McpTool::make(
        "bad",
        parameters=@Schema.Schema::int(),
        success=@Schema.Schema::int(),
        handler=(x, _) => x,
      ),
    )
    None
  } catch {
    e => Some(e)
  }
  guard rejected is Some(InternalError(message~, ..)) &&
    message.contains("object root") else {
    fail("expected a registration error for a non-object input schema")
  }
}
