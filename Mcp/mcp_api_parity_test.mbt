/// API parity for Effect 4.2.0 `ai/Mcp*` additions: protocol constants,
/// `decodeNameHeader`, middleware / visibility, tool sources, skills, and
/// request-scoped HTTP.

///|
fn skill_md(
  name : String,
  description~ : String = "A short skill used in unit tests.",
) -> String {
  "---\nname: \{name}\ndescription: \{description}\n---\n\n# \{name}\n"
}

///|
fn has_mcp_session_id(resp : @Http.HttpClientResponse) -> Bool {
  resp.headers.get("mcp-session-id") is Some(_)
}

///|
async fn exec_http(
  client : @Http.HttpClient,
  method_name : String,
  headers : ArrayView[(String, String)],
  body : String?,
  session : String?,
) -> @Http.HttpClientResponse {
  match client.execute(http_step_request(method_name, headers, body, session)) {
    Success(r) => r
    _ => fail("request failed")
  }
}

///|
async fn http_body(resp : @Http.HttpClientResponse) -> String {
  match resp.text() {
    Success(t) => t
    _ => fail("body failed")
  }
}

///|
fn json_accept() -> Array[(String, String)] {
  [
    ("accept", "application/json, text/event-stream"),
    ("content-type", "application/json"),
  ]
}

///|
test "decodeNameHeader: printable, base64 wrap, BOM kept, fatal UTF-8" {
  assert_eq(@Mcp.McpServer::decode_name_header("tools/list"), Some("tools/list"))
  assert_eq(@Mcp.McpServer::decode_name_header("ok\tname"), Some("ok\tname"))
  assert_eq(@Mcp.McpServer::decode_name_header("bad\nname"), None)
  let hello = @Encoding.Base64::encode(@utf8.encode("café"))
  assert_eq(
    @Mcp.McpServer::decode_name_header("=?base64?\{hello}?="),
    Some("café"),
  )
  let bom = @Encoding.Base64::encode(@utf8.encode("\u{FEFF}tool"))
  assert_eq(
    @Mcp.McpServer::decode_name_header("=?base64?\{bom}?="),
    Some("\u{FEFF}tool"),
  )
  let invalid = @Encoding.Base64::encode(b"\xff\xfe")
  assert_eq(@Mcp.McpServer::decode_name_header("=?base64?\{invalid}?="), None)
  assert_eq(@Mcp.McpServer::decode_name_header("=?base64?%%%?="), None)
}

///|
test "registerSkill: validates URI, frontmatter and overlap" {
  let server = @Mcp.McpServer::make(name="skills", version="1.0")
  let files = [@Mcp.SkillFile::text("SKILL.md", skill_md("demo"))]
  server.register_skill("skill://demo/SKILL.md", files[:])
  let mut bad_uri = false
  ignore(server.register_skill("not-a-uri", files[:])) catch {
    @Mcp.McpIllegalArgumentError(e) => {
      bad_uri = e.message.contains("<scheme>://")
    }
  }
  assert_true(bad_uri)
  let mut bad_name = false
  ignore(
    server.register_skill(
      "skill://other/SKILL.md",
      [@Mcp.SkillFile::text("SKILL.md", skill_md("demo"))][:],
    ),
  ) catch {
    @Mcp.McpIllegalArgumentError(e) => {
      bad_name = e.message.contains("must equal")
    }
  }
  assert_true(bad_name)
  let mut overlap = false
  ignore(
    server.register_skill(
      "skill://demo/nested/SKILL.md",
      [@Mcp.SkillFile::text("SKILL.md", skill_md("nested"))][:],
    ),
  ) catch {
    @Mcp.McpIllegalArgumentError(e) => {
      overlap = e.message.contains("contains or lies inside")
    }
  }
  assert_true(overlap)
}

///|
async test "skills/list and skills/get work on a sessionful server" {
  @async.with_task_group(tg => {
    let server = @Mcp.McpServer::make(name="skills", version="1.0")
    server.register_skill(
      "skill://demo/SKILL.md",
      [
        @Mcp.SkillFile::text("SKILL.md", skill_md("demo")),
        @Mcp.SkillFile::text("notes.txt", "hello"),
      ][:],
    )
    let caps = server.capabilities().to_json()
    assert_true(caps.stringify().contains("io.modelcontextprotocol/skills"))
    let client = server.http_router(tg, allow_session_termination=true).to_client()
    let headers = json_accept()
    let init = exec_http(
      client,
      "POST",
      headers[:],
      Some(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"1\"}}}",
      ),
      None,
    )
    assert_eq(init.status, 200)
    let session = init.headers.get("mcp-session-id")
    let with_ver : Array[(String, String)] = [
      ("accept", "application/json, text/event-stream"),
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2025-11-25"),
      ("mcp-session-id", "$SID"),
    ]
    ignore(
      exec_http(
        client,
        "POST",
        with_ver[:],
        Some("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"),
        session,
      ),
    )
    let listed = exec_http(
      client,
      "POST",
      with_ver[:],
      Some("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"skills/list\"}"),
      session,
    )
    assert_eq(listed.status, 200)
    assert_true(http_body(listed).contains("skill://demo/SKILL.md"))
    let got = exec_http(
      client,
      "POST",
      with_ver[:],
      Some(
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"skills/get\",\"params\":{\"uri\":\"skill://demo/SKILL.md\"}}",
      ),
      session,
    )
    assert_eq(got.status, 200)
    assert_true(http_body(got).contains("demo"))
    let dir = exec_http(
      client,
      "POST",
      with_ver[:],
      Some(
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"resources/directory/read\",\"params\":{\"uri\":\"skill://demo\"}}",
      ),
      session,
    )
    assert_eq(dir.status, 200)
    assert_true(http_body(dir).contains("SKILL.md"))
  })
}

///|
async test "registered tools win over tool sources; visibility hides list and call" {
  @async.with_task_group(tg => {
    let server = @Mcp.McpServer::make(name="src", version="1.0")
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("shared"), handler=(_args, _ctx) => {
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("registered")])
      }),
    )
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("hidden"), handler=(_args, _ctx) => {
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("secret")])
      }),
      middleware=[@Mcp.McpServer::visibility(_opts => false)],
    )
    server.register_tool_source(
      @Mcp.McpToolSource::make(
        list=_ctx => [object_tool("shared"), object_tool("sourced")],
        call=(name, _args, _ctx) => {
          @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("source:\{name}")])
        },
      ),
    )
    let client = @Mcp.McpTest::make_client(tg, server)
    defer (@async.protect_from_cancel(() => client.close()) catch { _ => () })
    let names = client.list_tools().map(t => t.name)
    assert_eq(names.length(), 2)
    assert_true(names.contains("shared"))
    assert_true(names.contains("sourced"))
    assert_false(names.contains("hidden"))
    assert_eq(
      text_of(client.call_tool("shared", arguments=Json::object({}))),
      "registered",
    )
    assert_eq(
      text_of(client.call_tool("sourced", arguments=Json::object({}))),
      "source:sourced",
    )
    let mut hidden_missing = false
    ignore(client.call_tool("hidden", arguments=Json::object({}))) catch {
      _ => hidden_missing = true
    }
    assert_true(hidden_missing)
  })
}

///|
async test "layerHttpRequestScoped rejects sessionful protocols with Effect's wording" {
  @async.with_task_group(tg => {
    let app = @Mcp.McpServer::layer_http_request_scoped(tg).provide_merge(
      @Mcp.McpServer::layer(name="stateful", version="1.0"),
    )
    let scope = @Async.AsyncScope::new()
    defer (
      @async.protect_from_cancel(() => {
        ignore(scope.close_sequential(Succeeded, 5000))
      }) catch { _ => () }
    )
    match app.build_scoped(scope) {
      ExitSuccess(_) => fail("expected IllegalArgumentError")
      ExitFailure(cause) => {
        guard cause.first_failure() is Some(err) else {
          fail("missing IllegalArgumentError")
        }
        assert_eq(
          err.message,
          "McpServer.layerHttpRequestScoped does not support the sessionful MCP protocol 2025-11-25",
        )
      }
    }
  })
}

///|
async test "request-scoped HTTP: no session, no initialize, DELETE 405, listChanged false" {
  @async.with_task_group(tg => {
    let server = @Mcp.McpServer::make(
      name="stateless",
      version="1.0",
      protocols=[@Mcp.ProtocolVersion::v2026_07_28()],
    )
    server.register_tool(
      @Mcp.McpTool::make_raw(object_tool("ping"), handler=(_args, _ctx) => {
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("pong")])
      }),
    )
    let caps = server.capabilities(http=true, request_scoped=true).to_json()
    assert_true(caps.stringify().contains("\"listChanged\":false"))
    let client = server
      .http_router(tg, request_scoped=true, allow_session_termination=false)
      .to_client()
    let headers = json_accept()
    let init = exec_http(
      client,
      "POST",
      headers[:],
      Some(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2026-07-28\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"1\"}}}",
      ),
      None,
    )
    assert_eq(init.status, 200)
    assert_false(has_mcp_session_id(init))
    assert_true(http_body(init).contains("initialize is not supported"))
    let listed = exec_http(
      client,
      "POST",
      headers[:],
      Some("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}"),
      None,
    )
    assert_eq(listed.status, 200)
    assert_false(has_mcp_session_id(listed))
    let listed_text = http_body(listed)
    assert_true(listed_text.contains("ping"))
    assert_true(listed_text.contains("\"resultType\":\"complete\""))
    let del = exec_http(client, "DELETE", [][:], None, None)
    assert_eq(del.status, 405)
  })
}
