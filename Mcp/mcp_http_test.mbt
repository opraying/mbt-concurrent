// Streamable HTTP admission pinned against Effect v4.1.7: the same request
// sequence was sent to `McpServer.layerHttp` through
// `HttpRouter.toWebHandler` (allowedOrigins ["http://allowed.test"],
// allowSessionTermination: true). Expected lines are
// `status|content-type|has mcp-session-id|allow|body` with Effect's bodies
// normalized as in mcp_oracle_test.mbt, plus: Effect adds an internal
// `"_tag"` member to some error objects, which is not part of MCP.

///|
fn http_step_request(
  method_name : String,
  headers : ArrayView[(String, String)],
  body : String?,
  session : String?,
) -> @Http.HttpClientRequest {
  let h = @Http.Headers::from_input(
    headers
    .to_owned()
    .map(kv => if kv.1 == "$SID" { (kv.0, session.unwrap_or("")) } else { kv }),
  )
  let verb : @Http.HttpMethod = match method_name {
    "GET" => Get
    "PUT" => Put
    "DELETE" => Delete
    _ => Post
  }
  let req = @Http.HttpClientRequest::make(
    verb,
    "http://mcp.test/mcp",
    headers=h,
  )
  match body {
    Some(text) =>
      req.body_text(
        text,
        content_type=h.get("content-type").unwrap_or("text/plain"),
      )
    None => req
  }
}

///|
async test "Effect parity: streamable HTTP admission, sessions and errors" {
  @async.with_task_group(tg => {
    let server = wire_server()
    let client = server
      .http_router(
        tg,
        allowed_origins=["http://allowed.test"],
        allow_session_termination=true,
        session_id_generator=() => "session-1",
      )
      .to_client()
    let steps : Array[(String, Array[(String, String)], String?)] = [
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("origin", "http://evil.test"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
        ),
      ),
      (
        "POST",
        [
          ("content-type", "text/plain"),
          ("accept", "application/json, text/event-stream"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
        ),
      ),
      (
        "POST",
        [("content-type", "application/json"), ("accept", "application/json")],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
        ),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
        ],
        Some("not json"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
        ],
        Some("[]"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
        ],
        Some(
          "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}]",
        ),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("origin", "http://allowed.test"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
        ),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
        ),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"}"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":1,\"b\":2}}}",
        ),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "1999-01-01"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\"}"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-06-18"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"ping\"}"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"id\":7}"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some("[{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}]"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "nope"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"ping\"}"),
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"resources/subscribe\",\"params\":{\"uri\":\"x\"}}",
        ),
      ),
      (
        "GET",
        [("accept", "text/event-stream"), ("mcp-session-id", "$SID")],
        None,
      ),
      ("PUT", [], None),
      ("DELETE", [], None),
      (
        "DELETE",
        [("mcp-session-id", "$SID"), ("mcp-protocol-version", "2025-11-25")],
        None,
      ),
      (
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("mcp-session-id", "$SID"),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"ping\"}"),
      ),
    ]
    let mut session : String? = None
    let got : Array[String] = []
    for step in steps {
      let (method_name, headers, body) = step
      let resp = match
        client.execute(http_step_request(method_name, headers, body, session)) {
        Success(r) => r
        _ => fail("request failed")
      }
      let text = match resp.text() {
        Success(t) => t
        _ => fail("body failed")
      }
      let sid = resp.headers.get("mcp-session-id")
      if session is None && sid is Some(_) {
        session = sid
      }
      let content_type = match resp.headers.get("content-type") {
        Some(ct) => ct.split(";").next().unwrap().trim().to_owned()
        None => "-"
      }
      let has_session = if sid is Some(_) { "yes" } else { "no" }
      let allow = resp.headers.get("allow").unwrap_or("-")
      got.push("\{resp.status}|\{content_type}|\{has_session}|\{allow}|\{text}")
    }
    assert_eq(got, [
      "403|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Origin 'http://evil.test' is not allowed\"}}",
      "415|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Content-Type must be application/json\"}}",
      "406|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Accept header must include both application/json and text/event-stream\"}}",
      "200|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}",
      "400|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32600,\"message\":\"MCP-Session-Id header is required; send initialize to start a session\"}}",
      "400|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}",
      "400|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"JSON-RPC batches are not supported; send each message in its own POST request\"}}",
      "200|application/json|yes|-|{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"logging\":{},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "400|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32600,\"message\":\"initialize must not include an MCP-Session-Id header\"}}",
      "202|-|no|-|", "200|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"tools\":[{\"name\":\"add\",\"description\":\"Add two integers\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647},\"b\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"a\",\"b\"],\"additionalProperties\":true},\"outputSchema\":{\"type\":\"object\",\"properties\":{\"sum\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"sum\"],\"additionalProperties\":true},\"annotations\":{\"readOnlyHint\":false,\"destructiveHint\":true,\"idempotentHint\":false,\"openWorldHint\":true}}]}}",
      "200|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"sum\\\":3}\"}],\"structuredContent\":{\"sum\":3},\"isError\":false}}",
      "400|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32022,\"message\":\"Unsupported protocol version '1999-01-01'; supported versions: 2025-11-25, 2025-06-18, 2025-03-26, 2024-11-05\",\"data\":{\"supported\":[\"2025-11-25\",\"2025-06-18\",\"2025-03-26\",\"2024-11-05\"],\"requested\":\"1999-01-01\"}}}",
      "400|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":6,\"error\":{\"code\":-32020,\"message\":\"MCP-Protocol-Version header '2025-06-18' does not match negotiated protocol version '2025-11-25'\"}}",
      "200|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}",
      "400|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"JSON-RPC batches are not supported; send each message in its own POST request\"}}",
      "404|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":9,\"error\":{\"code\":-32600,\"message\":\"Unknown or expired MCP-Session-Id; send initialize without an MCP-Session-Id header to start a new session\"}}",
      "200|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":10,\"error\":{\"code\":-32601,\"message\":\"Resource subscriptions are not supported\"}}",
      "405|-|no|POST, DELETE|", "405|-|no|POST, DELETE|", "400|-|no|-|", "204|-|no|-|",
      "404|application/json|no|-|{\"jsonrpc\":\"2.0\",\"id\":11,\"error\":{\"code\":-32600,\"message\":\"Unknown or expired MCP-Session-Id; send initialize without an MCP-Session-Id header to start a new session\"}}",
    ])
    assert_eq(server.session_count(), 0)
  })
}

///|
async test "McpTest over streamable HTTP: SSE progress, logs and reverse requests" {
  @async.with_task_group(tg => {
    let server = e2e_server()
    server.register_tool(reverse_tool())
    let handlers = @Mcp.McpClientHandlers::make(
      sampling=_ => {
        role: Assistant,
        content: [@Mcp.ContentBlock::text("ok")],
        model: "http-model",
        stop_reason: None,
        meta: None,
      },
      roots=() => [{ uri: "file:///srv", name: None, meta: None, }],
      elicitation=_ => {
        ElicitAccept(Some(Json::object({ "name": Json::string("Grace") })))
      },
    )
    let client = @Mcp.McpTest::make_http_client(tg, server, handlers~)
    assert_eq(client.protocol_version(), V2025_11_25)
    // Subscriptions need a standalone stream, which this transport omits.
    assert_false(client.capabilities().resources_subscribe)
    assert_eq(server.session_count(), 1)
    let meta = Json::object({ "progressToken": Json::number(7) })
    let result = client.call_tool(
      "add",
      arguments=Json::object({ "a": Json::number(20), "b": Json::number(22) }),
      meta~,
    )
    assert_eq(
      result.structured_content,
      Some(Json::object({ "sum": Json::number(42) })),
    )
    assert_eq(
      next_notification(client),
      Progress(
        progress_token=Json::number(7),
        progress=0.5,
        total=Some(1.0),
        message=Some("halfway"),
      ),
    )
    guard next_notification(client) is LoggingMessage(level=Info, ..) else {
      fail("expected the tool log")
    }
    let reversed = client.call_tool("reverse")
    assert_eq(text_of(reversed), "http-model|file:///srv|Grace")
    // Broadcasts are buffered per session and delivered on the next request.
    ignore(server.remove_tool("fail"))
    client.ping()
    assert_eq(next_notification(client), ToolListChanged)
    assert_eq(client.list_resources().length(), 1)
    let prompt = client.get_prompt("greet", arguments=[("name", "HTTP")])
    assert_eq(prompt.messages, [@Mcp.PromptMessage::user_text("Hello, HTTP!")])
    client.close()
    // close() sends DELETE, which ends the server session.
    assert_eq(server.session_count(), 0)
    let closed = client_error(() => client.ping())
    guard closed.reason() is ClosedError(..) else {
      fail("expected ClosedError")
    }
  })
}

///|
async test "HTTP client errors: expired sessions, HTTP statuses and content types" {
  @async.with_task_group(tg => {
    let server = wire_server()
    let router = server.http_router(tg, allow_session_termination=true, session_id_generator=() => {
      "fixed-session"
    })
    let client = @Mcp.McpClient::http(
      tg,
      "http://mcp.test/mcp",
      http_client=router.to_client(),
    )
    // Terminate the session behind the client's back: the next request sees
    // 404 and reports an expired session.
    guard router
      .to_client()
      .del(
        "http://mcp.test/mcp",
        headers=@Http.Headers::empty().set("mcp-session-id", "fixed-session"),
      )
      is Success(deleted) &&
      deleted.status == 204 else {
      fail("DELETE failed")
    }
    let expired = client_error(() => client.ping())
    assert_eq(
      expired.reason(),
      ClosedError(session_expired=true, description=None),
    )
    assert_eq(expired.message(), "MCP session expired")
    client.close()
    // A non-MCP endpoint: 404 before any session is an HTTP error.
    let missing = client_error(() => {
      @Mcp.McpClient::http(
        tg,
        "http://mcp.test/other",
        http_client=router.to_client(),
      )
    })
    guard missing.reason() is HttpError(status=404, ..) else {
      fail("expected HttpError 404, got \{missing}")
    }
    // A text/plain 200 is not an MCP response.
    let plain = @Http.HttpRouter::empty()
      .post("/mcp", _ => Success(@Http.HttpServerResponse::text("hello")))
      .to_client()
    let bad_type = client_error(() => {
      @Mcp.McpClient::http(tg, "http://mcp.test/mcp", http_client=plain)
    })
    assert_eq(bad_type.message(), "Unsupported MCP response Content-Type")
    // 202 to a request carries no response.
    let accepted = @Http.HttpRouter::empty()
      .post("/mcp", _ => Success(@Http.HttpServerResponse::empty(status=202)))
      .to_client()
    let no_response = client_error(() => {
      @Mcp.McpClient::http(tg, "http://mcp.test/mcp", http_client=accepted)
    })
    assert_eq(no_response.message(), "MCP request received no response")
    // A JSON-RPC error body on a 4xx is surfaced on the HttpError.
    let rejecting = @Http.HttpRouter::empty()
      .post("/mcp", _ => {
        Success(
          @Http.HttpServerResponse::json(
            Json::object({
              "jsonrpc": Json::string("2.0"),
              "id": Json::null(),
              "error": Json::object({
                "code": Json::number(-32600),
                "message": Json::string("nope"),
              }),
            }),
            status=403,
            headers=@Http.Headers::empty().set("www-authenticate", "Bearer"),
          ),
        )
      })
      .to_client()
    let forbidden = client_error(() => {
      @Mcp.McpClient::http(tg, "http://mcp.test/mcp", http_client=rejecting)
    })
    assert_eq(
      forbidden.reason(),
      HttpError(
        status=403,
        code=Some(-32600),
        data=None,
        description=Some("nope"),
        www_authenticate=Some("Bearer"),
        retry_after=None,
      ),
    )
    assert_eq(forbidden.message(), "MCP HTTP status 403: nope")
  })
}
