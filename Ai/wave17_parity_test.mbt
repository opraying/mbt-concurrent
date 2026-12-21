///|
test "LanguageModel::default_codec_transformer resolves top-level $ref and preserves keywords" {
  let raw_schema : Json = Json::object({
    "$ref": Json::string("#/$defs/Person"),
    "description": Json::string("Top-level person"),
    "$defs": Json::object({
      "Person": Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "age": Json::object({
            "type": Json::string("integer"),
            "minimum": Json::number(0.0),
          }),
          "custom": Json::object({
            "type": Json::string("string"),
            "format": Json::string("custom-format"),
          }),
        }),
        "additionalProperties": Json::boolean(true),
      }),
    }),
  })
  let transformed = @Ai.LanguageModel::default_codec_transformer(raw_schema)
  match transformed {
    Object(m) => {
      assert_eq(m.get("$ref"), None)
      assert_eq(m.get("type"), Some(Json::string("object")))
      assert_eq(m.get("description"), Some(Json::string("Top-level person")))
      assert_eq(m.get("additionalProperties"), Some(Json::boolean(true)))
      assert_true(m.get("$defs") is Some(Object(_)))
    }
    _ => fail("expected JSON object from default_codec_transformer")
  }
  let legacy : Json = Json::object({
    "$ref": Json::string("#/definitions/Item"),
    "definitions": Json::object({
      "Item": Json::object({ "type": Json::string("string") }),
    }),
  })
  let legacy_out = @Ai.default_codec_transformer(legacy)
  match legacy_out {
    Object(m) => {
      assert_eq(m.get("type"), Some(Json::string("string")))
      assert_true(m.get("$defs") is Some(Object(_)))
      assert_eq(m.get("definitions"), None)
    }
    _ => fail("expected JSON object")
  }
  let (codec, js) = @Ai.default_codec_transformer_schema(
    @Schema.Schema::string(),
  )
  assert_eq(codec.decode(Json::string("ok")), "ok")
  assert_true(js is Object(_))
  let captured : Ref[Json?] = { val: None, }
  let lm = @Ai.LanguageModel::make(fn(req) {
    match req.response_format {
      Json(schema~, ..) => captured.val = Some(schema)
      Text => ()
    }
    [@Ai.text_response(text="{\"age\":42}")]
  })
  let obj_resp = lm.generate_object(
    @Ai.GenerateOptions::make(
      prompt=@Ai.Prompt::make("get person"),
      schema=raw_schema,
    ),
  )
  assert_true(obj_resp.value is Some(Object(_)))
  match captured.val {
    Some(Object(m)) => {
      assert_eq(m.get("$ref"), None)
      assert_eq(m.get("type"), Some(Json::string("object")))
    }
    _ => fail("expected transformed schema in ProviderRequest")
  }
}

///|
test "AgUiServer: endpoint defaults to 15s SSE keep_alive and allows override" {
  assert_eq(@Ai.agui_default_keep_alive(), @Concurrent.Duration::seconds(15L))
  let ep = @Ai.endpoint("agent", "/agent").http_api_endpoint()
  assert_eq(
    ep.success_sse_keep_alive(),
    Some(@Concurrent.Duration::seconds(15L)),
  )
  let ep_none = @Ai.endpoint("agent", "/agent").http_api_endpoint(
    keep_alive=None,
  )
  assert_eq(ep_none.success_sse_keep_alive(), None)
  let ep_custom = @Ai.endpoint("agent", "/agent").http_api_endpoint(
    keep_alive=Some(@Concurrent.Duration::seconds(5L)),
  )
  assert_eq(
    ep_custom.success_sse_keep_alive(),
    Some(@Concurrent.Duration::seconds(5L)),
  )
}

///|
fn make_mcp_tool_desc(
  name : String,
  description : String,
  input_schema : Json,
  annotations? : @Mcp.ToolAnnotations,
) -> @Mcp.Tool {
  {
    name,
    title: None,
    description: Some(description),
    input_schema,
    output_schema: None,
    annotations,
    icons: None,
    meta: None,
  }
}

///|
fn make_mcp_test_server() -> @Mcp.McpServer raise {
  let server = @Mcp.McpServer::make(name="toolkit-test", version="1.0.0")
  let obj_schema = Json::object({ "type": Json::string("object") })
  server.register_tool(
    @Mcp.McpTool::make_raw(
      make_mcp_tool_desc(
        "echo",
        "Echo a message",
        Json::object({
          "type": Json::string("object"),
          "properties": Json::object({
            "msg": Json::object({ "type": Json::string("string") }),
          }),
        }),
        annotations=@Mcp.ToolAnnotations::make(
          title="Echo Tool",
          read_only_hint=true,
          destructive_hint=false,
          idempotent_hint=true,
          open_world_hint=false,
        ),
      ),
      handler=fn(args, _ctx) {
        let msg = match args {
          Object(m) =>
            match m.get("msg") {
              Some(String(s)) => s
              _ => ""
            }
          _ => ""
        }
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("echo: \{msg}")])
      },
    ),
  )
  server.register_tool(
    @Mcp.McpTool::make_raw(
      make_mcp_tool_desc(
        "fail_tool", "Returns an MCP isError result", obj_schema,
      ),
      handler=fn(_args, _ctx) {
        @Mcp.CallToolResult::make(
          [@Mcp.ContentBlock::text("boom from server")],
          is_error=true,
        )
      },
    ),
  )
  server.register_tool(
    @Mcp.McpTool::make_raw(
      make_mcp_tool_desc("image_tool", "Returns an image block", obj_schema),
      handler=fn(_args, _ctx) {
        @Mcp.CallToolResult::make([
          @Mcp.ContentBlock::image(b"AQID", "image/png"),
        ])
      },
    ),
  )
  server.register_tool(
    @Mcp.McpTool::make_raw(
      make_mcp_tool_desc("slow_tool", "Sleeps past timeout", obj_schema),
      handler=async fn(_args, _ctx) {
        @async.sleep(200)
        @Mcp.CallToolResult::make([@Mcp.ContentBlock::text("late")])
      },
    ),
  )
  server
}

///|
async test "McpClient.toolkit: prefix, trustAnnotations, transformTool, resultMode, failureMode, timeout" {
  let server = make_mcp_test_server()
  @async.with_task_group(async fn(tg) {
    let client = @Mcp.McpTest::make_client(tg, server)
    let untrusted = @Ai.mcp_client_toolkit(client, prefix="srv__")
    let t_untrusted = untrusted.get("srv__echo").unwrap()
    assert_eq(t_untrusted.annotations.readonly_, false)
    assert_eq(t_untrusted.annotations.strict, Some(false))
    assert_true(t_untrusted.annotations.meta.contains("mcp.toolDescriptor"))

    let trusted = @Ai.McpToolkit::from_client(
      client,
      options=@Ai.McpToolkitOptions::make(
        prefix="mcp_",
        trust_annotations=true,
        transform_tool=fn(tool, _desc) {
          {
            ..tool,
            description: Some("transformed: " + tool.description.unwrap_or("")),
          }
        },
      ),
    )
    let t_echo = trusted.get("mcp_echo").unwrap()
    assert_eq(t_echo.annotations.readonly_, true)
    assert_eq(t_echo.annotations.destructive, false)
    assert_eq(t_echo.annotations.idempotent, true)
    assert_eq(t_echo.annotations.open_world, false)
    assert_eq(t_echo.annotations.title, Some("Echo Tool"))
    assert_eq(t_echo.description, Some("transformed: Echo a message"))

    let res = trusted.handle(
      "mcp_echo",
      Json::object({ "msg": Json::string("hello") }),
    )
    assert_eq(res.is_failure, false)
    assert_eq(res.result, Json::string("echo: hello"))

    let img_failed = try {
      let _ = trusted.handle("mcp_image_tool", Json::object(Map([])))
      false
    } catch {
      _ => true
    }
    assert_true(img_failed)

    let complete_tk = @Ai.McpToolkit::from_client(
      client,
      options=@Ai.McpToolkitOptions::make(result_mode=Complete),
    )
    let img_res = complete_tk.handle("image_tool", Json::object(Map([])))
    assert_eq(img_res.is_failure, false)
    assert_true(img_res.result is Object(_))
    let model_parts = @Ai.mcp_result_to_model_output(
      @Mcp.CallToolResult::make([@Mcp.ContentBlock::image(b"AQID", "image/png")]),
    )
    assert_eq(model_parts.length(), 1)
    assert_eq(model_parts[0].part_type(), "file")

    let return_tk = @Ai.McpToolkit::from_client(
      client,
      options=@Ai.McpToolkitOptions::make(
        failure_mode=Result,
        timeout=@Concurrent.Duration::millis(30L),
      ),
    )
    let err_res = return_tk.handle("fail_tool", Json::object(Map([])))
    assert_eq(err_res.is_failure, true)
    assert_eq(err_res.failure_origin, Some(@Ai.FailureOrigin::Handler))
    let bad_params = return_tk.handle("echo", Json::string("not-an-object"))
    assert_eq(bad_params.is_failure, true)
    assert_eq(bad_params.failure_origin, Some(@Ai.FailureOrigin::Parameters))
    let to_res = return_tk.handle("slow_tool", Json::object(Map([])))
    assert_eq(to_res.is_failure, true)
    match to_res.result {
      Object(m) => assert_eq(m.get("_tag"), Some(Json::string("TimeoutError")))
      _ => fail("expected TimeoutError JSON object")
    }

    let bad_name = try {
      let _ = @Ai.mcp_client_toolkit(client, prefix="bad name with spaces!")
      false
    } catch {
      @Mcp.McpClientError(reason=ConfigurationError(..)) => true
      _ => false
    }
    assert_true(bad_name)

    client.close()
  })
}

///|
fn mock_json_client(
  handler : (@Http.HttpClientRequest) -> (Int32, @Http.Headers, String),
) -> @Http.HttpClient {
  @Http.HttpClient::make(fn(req, _scope) {
    let (status, headers, body_str) = handler(req)
    Success(
      @Http.HttpClientResponse::make(
        req,
        status,
        headers~,
        body=@Http.HttpBody::text(body_str, content_type="application/json"),
      ),
    )
  })
}

///|
fn mock_sse_client(
  chunks : Array[String],
  inspect_req? : (@Http.HttpClientRequest) -> Unit,
) -> @Http.HttpClient {
  @Http.HttpClient::make(fn(req, _scope) {
    if inspect_req is Some(f) {
      f(req)
    }
    let bytes_arr : Array[Bytes] = chunks.map(c => @utf8.encode(c))
    let body_stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_array(
      bytes_arr,
    )
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        headers=@Http.Headers::empty().set("content-type", "text/event-stream"),
        body=@Http.HttpBody::stream(
          body_stream,
          content_type="text/event-stream",
        ),
      ),
    )
  })
}

///|
async test "HttpLanguageModel OpenAI ChatCompletions: unary, structured object, tool calls, and SSE streaming" {
  let seen_auth : Ref[String?] = { val: None, }
  let seen_url : Ref[String] = { val: "", }
  let client = mock_json_client(fn(req) {
    seen_auth.val = req.headers.get("authorization")
    seen_url.val = req.url
    let body = "{\"id\":\"chatcmpl-1\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"hello world\",\"tool_calls\":[{\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"add\",\"arguments\":\"{\\\"a\\\":2,\\\"b\\\":3}\"}}]},\"finish_reason\":\"tool_calls\"}],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5,\"prompt_tokens_details\":{\"cached_tokens\":2},\"completion_tokens_details\":{\"reasoning_tokens\":1}}}"
    (200, @Http.Headers::empty(), body)
  })
  let model = @Ai.HttpLanguageModel::openai(
    @Ai.OpenAiConfig::make(client~, api_key="sk-test", model="gpt-4o"),
  )
  let tk = @Ai.Toolkit::make([
    @Ai.Tool::make("add", description="Add two numbers"),
  ]).with_handler("add", fn(params) {
    match params {
      Object(m) => {
        let a = match m.get("a") {
          Some(Number(n, ..)) => n.to_int()
          _ => 0
        }
        let b = match m.get("b") {
          Some(Number(n, ..)) => n.to_int()
          _ => 0
        }
        Json::number((a + b).to_double())
      }
      _ => Json::number(0.0)
    }
  })
  let resp = model.generate_text(
    @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("add 2+3"), toolkit=tk),
  )
  assert_eq(seen_auth.val, Some("Bearer sk-test"))
  assert_eq(seen_url.val, "https://api.openai.com/v1/chat/completions")
  assert_eq(resp.text(), "hello world")
  assert_eq(resp.finish_reason(), @Ai.FinishReason::ToolCalls)
  assert_eq(resp.usage().input_tokens.total, Some(10))
  assert_eq(resp.usage().input_tokens.cache_read, Some(2))
  assert_eq(resp.usage().output_tokens.total, Some(5))
  assert_eq(resp.usage().output_tokens.reasoning, Some(1))
  assert_eq(resp.tool_calls().length(), 1)
  assert_eq(resp.tool_results().length(), 1)

  let obj_client = mock_json_client(fn(_req) {
    (
      200,
      @Http.Headers::empty(),
      "{\"id\":\"chatcmpl-2\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"{\\\"ok\\\":true}\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":4,\"completion_tokens\":3}}",
    )
  })
  let obj_model = @Ai.HttpLanguageModel::openai(
    @Ai.OpenAiConfig::make(client=obj_client, api_key="sk-test", model="gpt-4o"),
  )
  let obj = obj_model.generate_object(
    @Ai.GenerateOptions::make(
      prompt=@Ai.Prompt::make("json"),
      schema=Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "ok": Json::object({ "type": Json::string("boolean") }),
        }),
      }),
    ),
  )
  assert_eq(obj.value, Some(Json::object({ "ok": Json::boolean(true) })))

  let sse_client = mock_sse_client([
    "data: {\"id\":\"chatcmpl-s1\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hel\"}}]}\n\n",
    "data: {\"id\":\"chatcmpl-s1\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"lo\",\"tool_calls\":[{\"index\":0,\"id\":\"call_s\",\"function\":{\"name\":\"add\",\"arguments\":\"{\\\"a\\\":4\"}}]}}]}\n\n",
    "data: {\"id\":\"chatcmpl-s1\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\",\\\"b\\\":6}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n",
    "data: {\"id\":\"chatcmpl-s1\",\"model\":\"gpt-4o\",\"choices\":[],\"usage\":{\"prompt_tokens\":8,\"completion_tokens\":4}}\n\n",
    "data: [DONE]\n\n",
  ])
  let stream_model = @Ai.HttpLanguageModel::openai(
    @Ai.OpenAiConfig::make(client=sse_client, api_key="sk-test", model="gpt-4o"),
  )
  match
    stream_model
    .stream_text(
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("stream"), toolkit=tk),
    )
    .run_collect() {
    Success(parts) => {
      let mut text_acc = ""
      let mut saw_tool_result = false
      let mut saw_finish = false
      for p in parts {
        match p {
          TextDelta(delta~, ..) => text_acc = text_acc + delta
          ToolResult(result~, ..) => {
            saw_tool_result = true
            assert_eq(result, Json::number(10.0))
          }
          Finish(reason~, usage~, ..) => {
            saw_finish = true
            assert_eq(reason, @Ai.FinishReason::ToolCalls)
            assert_eq(usage.input_tokens.total, Some(8))
          }
          _ => ()
        }
      }
      assert_eq(text_acc, "Hello")
      assert_true(saw_tool_result)
      assert_true(saw_finish)
    }
    other =>
      fail(
        "expected Success streaming OpenAI SSE, got: \{@debug.to_string(other)}",
      )
  }
}

///|
async test "HttpLanguageModel OpenAI Responses API & OpenAI-compatible" {
  let seen_url : Ref[String] = { val: "", }
  let resp_client = mock_json_client(fn(req) {
    seen_url.val = req.url
    (
      200,
      @Http.Headers::empty(),
      "{\"id\":\"resp_1\",\"model\":\"gpt-4.1\",\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"from responses\"}]}],\"usage\":{\"input_tokens\":12,\"output_tokens\":6}}",
    )
  })
  let resp_model = @Ai.HttpLanguageModel::openai(
    @Ai.OpenAiConfig::make(
      client=resp_client,
      api_key="sk-r",
      model="gpt-4.1",
      api_mode=Responses,
    ),
  )
  let r = resp_model.generate_text(
    @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")),
  )
  assert_eq(seen_url.val, "https://api.openai.com/v1/responses")
  assert_eq(r.text(), "from responses")
  assert_eq(r.usage().input_tokens.total, Some(12))

  let compat_hdr : Ref[String?] = { val: None, }
  let compat_url : Ref[String] = { val: "", }
  let compat_client = mock_json_client(fn(req) {
    compat_hdr.val = req.headers.get("x-custom")
    compat_url.val = req.url
    (
      200,
      @Http.Headers::empty(),
      "{\"id\":\"c1\",\"model\":\"local-llama\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"compat ok\"},\"finish_reason\":\"stop\"}]}",
    )
  })
  let compat_model = @Ai.HttpLanguageModel::openai_compatible(
    @Ai.OpenAiCompatibleConfig::make(
      client=compat_client,
      base_url="http://localhost:11434/v1/",
      model="local-llama",
      provider_name="Ollama",
      headers={ "x-custom": "yes" },
    ),
  )
  assert_eq(compat_model.provider_name(), "Ollama")
  let cr = compat_model.generate_text(
    @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("ping")),
  )
  assert_eq(compat_url.val, "http://localhost:11434/v1/chat/completions")
  assert_eq(compat_hdr.val, Some("yes"))
  assert_eq(cr.text(), "compat ok")
}

///|
async test "HttpLanguageModel Anthropic: unary & SSE streaming" {
  let seen_key : Ref[String?] = { val: None, }
  let seen_ver : Ref[String?] = { val: None, }
  let client = mock_json_client(fn(req) {
    seen_key.val = req.headers.get("x-api-key")
    seen_ver.val = req.headers.get("anthropic-version")
    (
      200,
      @Http.Headers::empty(),
      "{\"id\":\"msg_1\",\"model\":\"claude-sonnet-4-5\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"let me think\"},{\"type\":\"text\",\"text\":\"answer\"},{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"lookup\",\"input\":{\"q\":\"moon\"}}],\"stop_reason\":\"tool_use\",\"usage\":{\"input_tokens\":20,\"output_tokens\":9,\"cache_read_input_tokens\":5}}",
    )
  })
  let model = @Ai.HttpLanguageModel::anthropic(
    @Ai.AnthropicConfig::make(
      client~,
      api_key="ant-key",
      model="claude-sonnet-4-5",
    ),
  )
  let resp = model.generate_text(
    @Ai.GenerateOptions::make(
      prompt=@Ai.Prompt::make("hi").set_system("be concise"),
      disable_tool_call_resolution=true,
    ),
  )
  assert_eq(seen_key.val, Some("ant-key"))
  assert_eq(seen_ver.val, Some("2023-06-01"))
  assert_eq(resp.text(), "answer")
  assert_eq(resp.reasoning_text(), Some("let me think"))
  assert_eq(resp.tool_calls().length(), 1)
  assert_eq(resp.finish_reason(), @Ai.FinishReason::ToolCalls)
  assert_eq(resp.usage().input_tokens.cache_read, Some(5))

  let sse_client = mock_sse_client([
    "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_s1\",\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":15}}}\n\n",
    "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n",
    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi \"}}\n\n",
    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Claude\"}}\n\n",
    "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n",
    "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":7}}\n\n",
    "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
  ])
  let s_model = @Ai.HttpLanguageModel::anthropic(
    @Ai.AnthropicConfig::make(
      client=sse_client,
      api_key="ant-key",
      model="claude-sonnet-4-5",
    ),
  )
  match
    s_model
    .stream_text(@Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")))
    .run_collect() {
    Success(parts) => {
      let mut out = ""
      let mut saw_finish = false
      for p in parts {
        match p {
          TextDelta(delta~, ..) => out = out + delta
          Finish(reason~, usage~, ..) => {
            saw_finish = true
            assert_eq(reason, @Ai.FinishReason::Stop)
            assert_eq(usage.input_tokens.total, Some(15))
            assert_eq(usage.output_tokens.total, Some(7))
          }
          _ => ()
        }
      }
      assert_eq(out, "Hi Claude")
      assert_true(saw_finish)
    }
    other =>
      fail(
        "expected Success streaming Anthropic SSE, got: \{@debug.to_string(other)}",
      )
  }
}

///|
async test "HttpLanguageModel Google Gemini: unary & SSE streaming" {
  let seen_key : Ref[String?] = { val: None, }
  let seen_url : Ref[String] = { val: "", }
  let client = mock_json_client(fn(req) {
    seen_key.val = req.headers.get("x-goog-api-key")
    seen_url.val = req.url
    (
      200,
      @Http.Headers::empty(),
      "{\"responseId\":\"gem_1\",\"modelVersion\":\"gemini-2.5-flash\",\"candidates\":[{\"content\":{\"role\":\"model\",\"parts\":[{\"text\":\"pondering\",\"thought\":true},{\"text\":\"gemini says hi\"},{\"functionCall\":{\"name\":\"weather\",\"args\":{\"city\":\"HK\"}}}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":11,\"candidatesTokenCount\":6,\"thoughtsTokenCount\":3}}",
    )
  })
  let model = @Ai.HttpLanguageModel::google(
    @Ai.GoogleConfig::make(
      client~,
      api_key="goog-key",
      model="gemini-2.5-flash",
    ),
  )
  let resp = model.generate_text(
    @Ai.GenerateOptions::make(
      prompt=@Ai.Prompt::make("weather?"),
      disable_tool_call_resolution=true,
    ),
  )
  assert_eq(seen_key.val, Some("goog-key"))
  assert_true(
    seen_url.val.has_suffix("/models/gemini-2.5-flash:generateContent"),
  )
  assert_eq(resp.text(), "gemini says hi")
  assert_eq(resp.reasoning_text(), Some("pondering"))
  assert_eq(resp.tool_calls().length(), 1)
  assert_eq(resp.finish_reason(), @Ai.FinishReason::ToolCalls)
  assert_eq(resp.usage().output_tokens.reasoning, Some(3))

  let sse_url : Ref[String] = { val: "", }
  let sse_client = mock_sse_client(
    [
      "data: {\"responseId\":\"gem_s1\",\"modelVersion\":\"gemini-2.5-flash\",\"candidates\":[{\"content\":{\"role\":\"model\",\"parts\":[{\"text\":\"Part 1 \"}]}}]}\n\n",
      "data: {\"candidates\":[{\"content\":{\"role\":\"model\",\"parts\":[{\"text\":\"Part 2\"}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":9,\"candidatesTokenCount\":4}}\n\n",
    ],
    inspect_req=fn(req) { sse_url.val = req.url },
  )
  let s_model = @Ai.HttpLanguageModel::google(
    @Ai.GoogleConfig::make(
      client=sse_client,
      api_key="goog-key",
      model="gemini-2.5-flash",
    ),
  )
  match
    s_model
    .stream_text(@Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("stream")))
    .run_collect() {
    Success(parts) => {
      assert_true(
        sse_url.val.has_suffix(
          "/models/gemini-2.5-flash:streamGenerateContent?alt=sse",
        ),
      )
      let mut out = ""
      let mut saw_finish = false
      for p in parts {
        match p {
          TextDelta(delta~, ..) => out = out + delta
          Finish(reason~, usage~, ..) => {
            saw_finish = true
            assert_eq(reason, @Ai.FinishReason::Stop)
            assert_eq(usage.input_tokens.total, Some(9))
          }
          _ => ()
        }
      }
      assert_eq(out, "Part 1 Part 2")
      assert_true(saw_finish)
    }
    other =>
      fail(
        "expected Success streaming Google SSE, got: \{@debug.to_string(other)}",
      )
  }
}

///|
async test "HttpLanguageModel: structured error mapping, cancellation, and McpToolkit end-to-end" {
  let rl_client = mock_json_client(fn(_req) {
    (
      429,
      @Http.Headers::empty().set("retry-after", "7"),
      "{\"error\":{\"message\":\"too many requests\"}}",
    )
  })
  let rl_model = @Ai.HttpLanguageModel::openai(
    @Ai.OpenAiConfig::make(client=rl_client, api_key="k", model="m"),
  )
  let got_rl = try {
    let _ = rl_model.generate_text(
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")),
    )
    false
  } catch {
    @Ai.AiError::Failed(reason=RateLimitError(retry_after~, ..), ..) =>
      retry_after == Some(@Concurrent.Duration::seconds(7L))
    _ => false
  }
  assert_true(got_rl)

  let auth_client = mock_json_client(fn(_req) {
    (401, @Http.Headers::empty(), "{\"error\":{\"message\":\"bad key\"}}")
  })
  let auth_model = @Ai.HttpLanguageModel::anthropic(
    @Ai.AnthropicConfig::make(client=auth_client, api_key="bad", model="m"),
  )
  let got_auth = try {
    let _ = auth_model.generate_text(
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")),
    )
    false
  } catch {
    @Ai.AiError::Failed(reason=AuthenticationError(kind=InvalidKey, ..), ..) =>
      true
    _ => false
  }
  assert_true(got_auth)

  let bad_client = mock_json_client(fn(_req) {
    (400, @Http.Headers::empty(), "{\"error\":{\"message\":\"invalid model\"}}")
  })
  let bad_model = @Ai.HttpLanguageModel::google(
    @Ai.GoogleConfig::make(client=bad_client, api_key="k", model="m"),
  )
  let got_bad = try {
    let _ = bad_model.generate_text(
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")),
    )
    false
  } catch {
    @Ai.AiError::Failed(reason=InvalidRequestError(..), ..) => true
    _ => false
  }
  assert_true(got_bad)

  let net_client = @Http.HttpClient::make(fn(req, _scope) {
    Failure(
      @Http.HttpClientError::TransportError(
        method_=@Http.HttpMethod::Post,
        url=req.url,
        description="connection refused",
      ),
    )
  })
  let net_model = @Ai.HttpLanguageModel::openai(
    @Ai.OpenAiConfig::make(client=net_client, api_key="k", model="m"),
  )
  let got_net = try {
    let _ = net_model.generate_text(
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")),
    )
    false
  } catch {
    @Ai.AiError::Failed(reason=NetworkError(reason=TransportError, ..), ..) =>
      true
    _ => false
  }
  assert_true(got_net)

  let slow_sse = @Http.HttpClient::make(fn(req, _scope) {
    let slow_body : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_pull((
        _s,
        _g,
      ) => {
        let sent : Ref[Bool] = { val: false, }
        @Stream.Pull::new(async fn() {
          if !sent.val {
            sent.val = true
            return @Stream.PullStep::Emit([
              @utf8.encode(
                "data: {\"id\":\"s\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"hi\"}}]}\n\n",
              ),
            ])
          }
          @async.sleep(10_000)
          @Stream.PullStep::End
        })
      },
    )
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        body=@Http.HttpBody::stream(slow_body, content_type="text/event-stream"),
      ),
    )
  })
  let slow_model = @Ai.HttpLanguageModel::openai(
    @Ai.OpenAiConfig::make(client=slow_sse, api_key="k", model="m"),
  )
  match
    slow_model
    .stream_text(@Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")))
    .take(2)
    .run_collect() {
    Success(parts) => assert_eq(parts.length(), 2)
    other =>
      fail(
        "expected early-stop stream cancellation to succeed, got: \{@debug.to_string(other)}",
      )
  }

  let server = make_mcp_test_server()
  @async.with_task_group(async fn(tg) {
    let mcp_client = @Mcp.McpTest::make_client(tg, server)
    let mtk = @Ai.mcp_client_toolkit(mcp_client, prefix="srv_")
    let e2e_http = mock_json_client(fn(_req) {
      (
        200,
        @Http.Headers::empty(),
        "{\"id\":\"c_mcp\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"tool_calls\":[{\"id\":\"call_mcp\",\"type\":\"function\",\"function\":{\"name\":\"srv_echo\",\"arguments\":\"{\\\"msg\\\":\\\"via-mcp\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}",
      )
    })
    let e2e_model = @Ai.HttpLanguageModel::openai(
      @Ai.OpenAiConfig::make(client=e2e_http, api_key="k", model="gpt-4o"),
    )
    let r = e2e_model.generate_text(
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("call echo")),
      mcp_toolkit=mtk,
    )
    assert_eq(r.tool_results().length(), 1)
    match r.tool_results()[0] {
      ToolResult(result~, is_failure~, ..) => {
        assert_eq(is_failure, false)
        assert_eq(result, Json::string("echo: via-mcp"))
      }
      _ => fail("expected ToolResult part")
    }
    mcp_client.close()
  })
}
