// Golden encodings of MCP schema values. Each expected JSON text is a fixpoint
// of Effect v4.1.7's codec for the named McpSchema type: decoding it with
// \`Schema.decodeUnknownSync(McpSchema.<Type>)\` and encoding the result again
// yields the same JSON text (checked in Node when the goldens were recorded).
// The one exception is `InitializeResult`, which is equal as JSON but keeps
// the capability key order of Effect's server wire output (see
// mcp_oracle_test.mbt) rather than the McpSchema class encoder's order. The
// tests also decode each value back and require the original.

///|
fn golden(json : Json) -> String {
  json.stringify()
}

///|
test "golden: content blocks" {
  let annotations = @Mcp.Annotations::make(audience=[User], priority=0.5)
  let text : @Mcp.ContentBlock = TextContent(
    text="hello",
    annotations=Some(annotations),
    meta=None,
  )
  inspect(
    golden(text.to_json()),
    content=(
      #|{"type":"text","text":"hello","annotations":{"audience":["user"],"priority":0.5}}
    ),
  )
  assert_eq(@Mcp.ContentBlock::from_json(text.to_json()), text)
  let image = @Mcp.ContentBlock::image(b"\x00\x01\x02", "image/png")
  inspect(
    golden(image.to_json()),
    content=(
      #|{"type":"image","data":"AAEC","mimeType":"image/png"}
    ),
  )
  let audio = @Mcp.ContentBlock::audio(b"RIFF", "audio/wav")
  inspect(
    golden(audio.to_json()),
    content=(
      #|{"type":"audio","data":"UklGRg==","mimeType":"audio/wav"}
    ),
  )
  let embedded : @Mcp.ContentBlock = EmbeddedResource(
    resource=@Mcp.ResourceContents::text(
      "file:///a.txt",
      "A",
      mime_type="text/plain",
    ),
    annotations=None,
    meta=None,
  )
  inspect(
    golden(embedded.to_json()),
    content=(
      #|{"type":"resource","resource":{"uri":"file:///a.txt","mimeType":"text/plain","text":"A"}}
    ),
  )
  let blob : @Mcp.ContentBlock = EmbeddedResource(
    resource=@Mcp.ResourceContents::blob("file:///b.bin", b"\xff\x00"),
    annotations=None,
    meta=None,
  )
  inspect(
    golden(blob.to_json()),
    content=(
      #|{"type":"resource","resource":{"uri":"file:///b.bin","blob":"/wA="}}
    ),
  )
  let link : @Mcp.ContentBlock = ResourceLink(
    @Mcp.Resource::make(
      "file:///c.md",
      "c",
      description="C file",
      mime_type="text/markdown",
    ),
  )
  inspect(
    golden(link.to_json()),
    content=(
      #|{"uri":"file:///c.md","name":"c","description":"C file","mimeType":"text/markdown","type":"resource_link"}
    ),
  )
  for block in [text, image, audio, embedded, blob, link] {
    assert_eq(@Mcp.ContentBlock::from_json(block.to_json()), block)
  }
}

///|
test "golden: tools, resources, templates and prompts" {
  let tool : @Mcp.Tool = {
    name: "search",
    title: Some("Search"),
    description: Some("Search the index"),
    input_schema: Json::object({
      "type": Json::string("object"),
      "properties": Json::object({
        "q": Json::object({ "type": Json::string("string") }),
      }),
      "required": Json::array([Json::string("q")]),
    }),
    output_schema: Some(Json::object({ "type": Json::string("object") })),
    annotations: Some(
      @Mcp.ToolAnnotations::make(
        read_only_hint=true,
        destructive_hint=false,
        idempotent_hint=true,
        open_world_hint=false,
      ),
    ),
    icons: Some([@Mcp.Icon::make("https://x.test/i.png", mime_type="image/png")]),
    meta: None,
  }
  inspect(
    golden(tool.to_json()),
    content=(
      #|{"name":"search","title":"Search","description":"Search the index","inputSchema":{"type":"object","properties":{"q":{"type":"string"}},"required":["q"]},"outputSchema":{"type":"object"},"annotations":{"readOnlyHint":true,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false},"icons":[{"src":"https://x.test/i.png","mimeType":"image/png"}]}
    ),
  )
  assert_eq(@Mcp.Tool::from_json(tool.to_json()), tool)
  let resource = @Mcp.Resource::make(
    "file:///r.txt",
    "r",
    title="R",
    mime_type="text/plain",
    size=42,
    annotations=@Mcp.Annotations::make(
      priority=1.0,
      last_modified="2025-01-01T00:00:00Z",
    ),
  )
  inspect(
    golden(resource.to_json()),
    content=(
      #|{"uri":"file:///r.txt","name":"r","title":"R","mimeType":"text/plain","annotations":{"priority":1,"lastModified":"2025-01-01T00:00:00Z"},"size":42}
    ),
  )
  assert_eq(@Mcp.Resource::from_json(resource.to_json()), resource)
  let template = @Mcp.ResourceTemplate::make(
    "users://{id}",
    "user",
    description="A user",
    mime_type="application/json",
  )
  inspect(
    golden(template.to_json()),
    content=(
      #|{"uriTemplate":"users://{id}","name":"user","description":"A user","mimeType":"application/json"}
    ),
  )
  assert_eq(@Mcp.ResourceTemplate::from_json(template.to_json()), template)
  let prompt : @Mcp.Prompt = {
    name: "greet",
    title: Some("Greeting"),
    description: None,
    arguments: Some([
      @Mcp.PromptArgument::make("name", description="Who", required=true),
    ]),
    icons: None,
    meta: None,
  }
  inspect(
    golden(prompt.to_json()),
    content=(
      #|{"name":"greet","title":"Greeting","arguments":[{"name":"name","description":"Who","required":true}]}
    ),
  )
  assert_eq(@Mcp.Prompt::from_json(prompt.to_json()), prompt)
  let message = @Mcp.PromptMessage::assistant_text("Hi")
  inspect(
    golden(message.to_json()),
    content=(
      #|{"role":"assistant","content":{"type":"text","text":"Hi"}}
    ),
  )
  assert_eq(@Mcp.PromptMessage::from_json(message.to_json()), message)
}

///|
test "golden: sampling, elicitation, roots and completion" {
  let request = @Mcp.CreateMessageRequest::make(
    [
      {
        role: User,
        content: [@Mcp.ContentBlock::text("What is 2+2?")],
        meta: None,
      },
    ],
    64,
    model_preferences={
      hints: Some(["claude"]),
      cost_priority: None,
      speed_priority: Some(0.25),
      intelligence_priority: Some(0.75),
    },
    system_prompt="Be brief",
    include_context="thisServer",
    temperature=0.5,
    stop_sequences=["\n\n"],
  )
  inspect(
    golden(request.to_json()),
    content=(
      #|{"messages":[{"role":"user","content":{"type":"text","text":"What is 2+2?"}}],"modelPreferences":{"hints":[{"name":"claude"}],"speedPriority":0.25,"intelligencePriority":0.75},"systemPrompt":"Be brief","includeContext":"thisServer","temperature":0.5,"maxTokens":64,"stopSequences":["\n\n"]}
    ),
  )
  assert_eq(@Mcp.CreateMessageRequest::from_json(request.to_json()), request)
  let result : @Mcp.CreateMessageResult = {
    role: Assistant,
    content: [@Mcp.ContentBlock::text("4")],
    model: "m-1",
    stop_reason: Some("endTurn"),
    meta: None,
  }
  inspect(
    golden(result.to_json()),
    content=(
      #|{"role":"assistant","content":{"type":"text","text":"4"},"model":"m-1","stopReason":"endTurn"}
    ),
  )
  assert_eq(@Mcp.CreateMessageResult::from_json(result.to_json()), result)
  let form : @Mcp.ElicitRequest = FormElicitation(
    message="Your name?",
    requested_schema=Json::object({
      "type": Json::string("object"),
      "properties": Json::object({
        "name": Json::object({ "type": Json::string("string") }),
      }),
      "required": Json::array([Json::string("name")]),
    }),
  )
  inspect(
    golden(form.to_json()),
    content=(
      #|{"mode":"form","message":"Your name?","requestedSchema":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}}
    ),
  )
  assert_eq(@Mcp.ElicitRequest::from_json(form.to_json()), form)
  let url : @Mcp.ElicitRequest = UrlElicitation(
    message="Sign in",
    url="https://auth.test/start",
    elicitation_id="e-1",
  )
  inspect(
    golden(url.to_json()),
    content=(
      #|{"mode":"url","message":"Sign in","elicitationId":"e-1","url":"https://auth.test/start"}
    ),
  )
  assert_eq(@Mcp.ElicitRequest::from_json(url.to_json()), url)
  let accept : @Mcp.ElicitResult = ElicitAccept(
    Some(Json::object({ "name": Json::string("Ada") })),
  )
  inspect(
    golden(accept.to_json()),
    content=(
      #|{"action":"accept","content":{"name":"Ada"}}
    ),
  )
  inspect(
    golden(@Mcp.ElicitResult::ElicitDecline.to_json()),
    content=(
      #|{"action":"decline"}
    ),
  )
  inspect(
    golden(@Mcp.ElicitResult::ElicitCancel.to_json()),
    content=(
      #|{"action":"cancel"}
    ),
  )
  for r in [accept, ElicitDecline, ElicitCancel] {
    assert_eq(@Mcp.ElicitResult::from_json(r.to_json()), r)
  }
  let root : @Mcp.Root = {
    uri: "file:///work",
    name: Some("work"),
    meta: None,
  }
  inspect(
    golden(root.to_json()),
    content=(
      #|{"uri":"file:///work","name":"work"}
    ),
  )
  assert_eq(@Mcp.Root::from_json(root.to_json()), root)
  let complete = @Mcp.CompleteResult::make(["a", "b"], total=10, has_more=true)
  inspect(
    golden(complete.to_json()),
    content=(
      #|{"completion":{"values":["a","b"],"total":10,"hasMore":true}}
    ),
  )
  assert_eq(@Mcp.CompleteResult::from_json(complete.to_json()), complete)
}

///|
test "golden: handshake, capabilities and notifications" {
  let caps = @Mcp.ClientCapabilities::make(
    roots=true,
    roots_list_changed=true,
    sampling={ context: false, tools: false, },
    elicitation={ form: true, url: true, },
  )
  inspect(
    golden(caps.to_json()),
    content=(
      #|{"roots":{"listChanged":true},"sampling":{},"elicitation":{"form":{},"url":{}}}
    ),
  )
  assert_eq(@Mcp.ClientCapabilities::from_json(caps.to_json()), caps)
  let init : @Mcp.InitializeResult = {
    protocol_version: "2025-11-25",
    capabilities: @Mcp.ServerCapabilities::make(
      logging=true,
      completions=true,
      prompts=true,
      resources=true,
      resources_subscribe=true,
      tools=true,
      tools_list_changed=true,
    ),
    server_info: @Mcp.Implementation::make(
      "srv",
      "1.0.0",
      title="Server",
      website_url="https://srv.test",
    ),
    instructions: Some("Be nice"),
  }
  inspect(
    golden(init.to_json()),
    content=(
      #|{"protocolVersion":"2025-11-25","capabilities":{"logging":{},"prompts":{"listChanged":false},"resources":{"subscribe":true,"listChanged":false},"tools":{"listChanged":true},"completions":{}},"serverInfo":{"name":"srv","version":"1.0.0","title":"Server","websiteUrl":"https://srv.test"},"instructions":"Be nice"}
    ),
  )
  assert_eq(@Mcp.InitializeResult::from_json(init.to_json()), init)
  let notifications : Array[@Mcp.McpNotification] = [
    Progress(
      progress_token=Json::string("t"),
      progress=1.0,
      total=Some(4.0),
      message=Some("step"),
    ),
    LoggingMessage(
      level=Warning,
      logger=Some("db"),
      data=Json::object({ "slow": Json::boolean(true) }),
    ),
    Cancelled(request_id=Numeric(7), reason=Some("timeout")),
    ResourceUpdated(uri="file:///r.txt"),
    ElicitationComplete(elicitation_id="e-1"),
  ]
  let lines : Array[String] = []
  for n in notifications {
    let msg : @Mcp.JsonRpcMessage = Notification(
      method_name=n.method_name(),
      params=n.params(),
    )
    assert_eq(
      @Mcp.McpNotification::from_message(n.method_name(), n.params()),
      n,
    )
    lines.push(msg.to_text())
  }
  inspect(
    lines.join("\n"),
    content=(
      #|{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"t","progress":1,"total":4,"message":"step"}}
      #|{"jsonrpc":"2.0","method":"notifications/message","params":{"level":"warning","logger":"db","data":{"slow":true}}}
      #|{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7,"reason":"timeout"}}
      #|{"jsonrpc":"2.0","method":"notifications/resources/updated","params":{"uri":"file:///r.txt"}}
      #|{"jsonrpc":"2.0","method":"notifications/elicitation/complete","params":{"elicitationId":"e-1"}}
    ),
  )
}
