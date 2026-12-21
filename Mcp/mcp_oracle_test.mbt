// Effect parity: each transcript feeds the same NDJSON lines that were fed to
// Effect v4.2.0 `McpServer.layerStdio` (Node, `Stdio.layerTest`), and the
// expected lines are Effect's output with these documented normalizations:
// - Schema package differences: Effect's `Schema.Int` adds safe-integer
//   `minimum`/`maximum`; this repo's `Schema::int` is 32-bit and emits the
//   int32 bounds instead. Schema issue text also says
//   `Expected number, got "x"`.
// - Effect's `McpServer.resource` helper always sets `annotations: {}`; here
//   annotations are whatever the registered `Resource` carries.
// - An object-valued request id makes Effect emit a defect frame
//   (`{"id":-32603,"error":{"_tag":"Defect",...}}`); this server answers
//   `Invalid Request` with id null, as for every undecodable stdio message.
// Lines are compared as multisets: Effect writes parse errors before the
// responses of requests read earlier, this server writes in completion order.

///|
fn oracle_server(full : Bool) -> @Mcp.McpServer raise {
  let server = wire_server()
  if full {
    server.register_resource(
      @Mcp.Resource::make(
        "file:///readme.md",
        "readme",
        mime_type="text/markdown",
      ),
      content=_ => ResourceText("# Hello"),
    )
    server.register_prompt(
      {
        name: "greet",
        title: None,
        description: Some("Greet someone"),
        arguments: Some([@Mcp.PromptArgument::make("name", required=true)]),
        icons: None,
        meta: None,
      },
      content=(args, _) => {
        PromptText("Hello, \{args.get("name").unwrap_or("")}!")
      },
    )
  }
  server
}

///|
/// Feed `lines` to a fresh stdio session, end the input, and return every
/// output line once the server has drained.
async fn transcript(full : Bool, lines : ArrayView[String]) -> Array[String] {
  let peer = Peer::new()
  for line in lines {
    peer.send(line)
  }
  peer.end()
  oracle_server(full).serve_ndjson(
    queue_stream(peer.input),
    line_sink(peer.output),
  )
  let out : Array[String] = []
  while peer.output.try_get() is Some(line) {
    out.push(line)
  }
  out
}

///|
async fn assert_effect_parity(
  full : Bool,
  lines : ArrayView[String],
  effect : ArrayView[String],
) -> Unit {
  let got = transcript(full, lines)
  got.sort()
  let want = effect.to_owned()
  want.sort()
  assert_eq(got, want)
}

///|
async test "Effect parity: handshake, tools and JSON-RPC errors" {
  assert_effect_parity(
    false,
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":2,\"b\":40}}}",
      "not json", "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"no/such\"}", "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":5}}",
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/list\",\"params\":{\"cursor\":\"x\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\",\"params\":{\"_meta\":5}}",
      "[{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}]", "{\"id\":9,\"method\":\"ping\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":\"x\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"ping\"}",
    ],
    [
      "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"logging\":{},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"add\",\"description\":\"Add two integers\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647},\"b\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"a\",\"b\"],\"additionalProperties\":true},\"outputSchema\":{\"type\":\"object\",\"properties\":{\"sum\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"sum\"],\"additionalProperties\":true},\"annotations\":{\"readOnlyHint\":false,\"destructiveHint\":true,\"idempotentHint\":false,\"openWorldHint\":true}}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"sum\\\":42}\"}],\"structuredContent\":{\"sum\":42},\"isError\":false}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32601,\"message\":\"Method not found: no/such\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32602,\"message\":\"Invalid method parameters\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"error\":{\"code\":-32602,\"message\":\"Unknown cursor\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32602,\"message\":\"Invalid method parameters\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"JSON-RPC batches are not supported\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{}}", "{\"jsonrpc\":\"2.0\",\"id\":10,\"result\":{\"_meta\":{\"website.effect/toolError\":{\"kind\":\"invalidInput\"}},\"content\":[{\"type\":\"text\",\"text\":\"Invalid parameters for tool 'add': Expected number, got \\\"x\\\"\\n  at [\\\"a\\\"]\\nMissing key\\n  at [\\\"b\\\"]\"}],\"isError\":true}}",
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"result\":{}}",
    ],
  )
}

///|
async test "Effect parity: malformed envelopes and feature errors" {
  assert_effect_parity(
    true,
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"ping\",\"params\":{\"_meta\":{\"progressToken\":true}}}",
      "{\"jsonrpc\":\"1.0\",\"id\":13,\"method\":\"ping\"}", "{\"jsonrpc\":\"2.0\",\"id\":14}",
      "{\"jsonrpc\":\"2.0\",\"id\":{\"x\":1},\"method\":\"ping\"}", "{\"jsonrpc\":\"2.0\",\"method\":\"ping\"}",
      "5", "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"resources/read\",\"params\":{\"uri\":\"x://y\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"prompts/get\",\"params\":{\"name\":\"x\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":18,\"method\":\"logging/setLevel\",\"params\":{\"level\":\"bogus\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":19,\"method\":\"completion/complete\",\"params\":{\"ref\":{\"type\":\"ref/prompt\",\"name\":\"x\"},\"argument\":{\"name\":\"a\",\"value\":\"\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"resources/list\"}", "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"prompts/list\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":23,\"method\":\"logging/setLevel\",\"params\":{\"level\":\"debug\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":24,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":[1]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":25,\"method\":\"tools/call\",\"params\":{\"name\":\"add\"}}",
    ],
    [
      "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"logging\":{},\"prompts\":{\"listChanged\":true},\"resources\":{\"subscribe\":true,\"listChanged\":true},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"error\":{\"code\":-32602,\"message\":\"Invalid method parameters\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"result\":{}}", "{\"jsonrpc\":\"2.0\",\"id\":-32603,\"error\":{\"_tag\":\"Defect\",\"code\":1,\"message\":\"A defect occurred\",\"data\":\"Invalid request id: [object Object]\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":15,\"error\":{\"code\":-32602,\"message\":\"Tool 'nope' not found\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":16,\"error\":{\"code\":-32002,\"message\":\"Resource 'x://y' not found\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":17,\"error\":{\"code\":-32602,\"message\":\"Prompt 'x' not found\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":18,\"error\":{\"code\":-32602,\"message\":\"Invalid method parameters\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":19,\"error\":{\"code\":-32602,\"message\":\"Unknown completion reference or argument\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":20,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"logging\":{},\"prompts\":{\"listChanged\":true},\"resources\":{\"subscribe\":true,\"listChanged\":true},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":21,\"result\":{\"resources\":[{\"uri\":\"file:///readme.md\",\"name\":\"readme\",\"mimeType\":\"text/markdown\"}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":22,\"result\":{\"prompts\":[{\"name\":\"greet\",\"description\":\"Greet someone\",\"arguments\":[{\"name\":\"name\",\"required\":true}]}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":23,\"result\":{}}", "{\"jsonrpc\":\"2.0\",\"id\":24,\"error\":{\"code\":-32602,\"message\":\"Invalid method parameters\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":25,\"result\":{\"_meta\":{\"website.effect/toolError\":{\"kind\":\"invalidInput\"}},\"content\":[{\"type\":\"text\",\"text\":\"Invalid parameters for tool 'add': Missing key\\n  at [\\\"a\\\"]\\nMissing key\\n  at [\\\"b\\\"]\"}],\"isError\":true}}",
    ],
  )
}

///|
async test "Effect parity: 2025-03-26 batches" {
  assert_effect_parity(
    true,
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", "[{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"},{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"no/such\"}]",
      "[]", "[{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}]", "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/list\"}",
    ],
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{\"logging\":{},\"prompts\":{\"listChanged\":true},\"resources\":{\"subscribe\":true,\"listChanged\":true},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "[{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}},{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32601,\"message\":\"Method not found: no/such\"}}]",
      "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"JSON-RPC batches are not supported\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"tools\":[{\"name\":\"add\",\"description\":\"Add two integers\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647},\"b\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"a\",\"b\"]},\"annotations\":{\"readOnlyHint\":false,\"destructiveHint\":true,\"idempotentHint\":false,\"openWorldHint\":true}}]}}",
    ],
  )
}

///|
async test "Effect parity: 2024-11-05 projection" {
  assert_effect_parity(
    true,
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"resources/list\"}", "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"prompts/list\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":1,\"b\":2}}}",
    ],
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"logging\":{},\"prompts\":{\"listChanged\":true},\"resources\":{\"subscribe\":true,\"listChanged\":true},\"tools\":{\"listChanged\":true}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"add\",\"description\":\"Add two integers\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647},\"b\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"a\",\"b\"]}}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"resources\":[{\"uri\":\"file:///readme.md\",\"name\":\"readme\",\"mimeType\":\"text/markdown\"}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"prompts\":[{\"name\":\"greet\",\"description\":\"Greet someone\",\"arguments\":[{\"name\":\"name\",\"required\":true}]}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"sum\\\":3}\"}],\"isError\":false}}",
    ],
  )
}

///|
async test "Effect parity: unknown revision negotiates the newest" {
  assert_effect_parity(
    false,
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}",
    ],
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"logging\":{},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}",
    ],
  )
}

///|
async test "Effect parity: 2025-06-18 resources and prompts" {
  assert_effect_parity(
    true,
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"resources/read\",\"params\":{\"uri\":\"file:///readme.md\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"prompts/get\",\"params\":{\"name\":\"greet\",\"arguments\":{\"name\":\"Ada\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"prompts/get\",\"params\":{\"name\":\"greet\"}}",
    ],
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"logging\":{},\"prompts\":{\"listChanged\":true},\"resources\":{\"subscribe\":true,\"listChanged\":true},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"add\",\"description\":\"Add two integers\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647},\"b\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"a\",\"b\"],\"additionalProperties\":true},\"outputSchema\":{\"type\":\"object\",\"properties\":{\"sum\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"sum\"],\"additionalProperties\":true},\"annotations\":{\"readOnlyHint\":false,\"destructiveHint\":true,\"idempotentHint\":false,\"openWorldHint\":true}}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"contents\":[{\"uri\":\"file:///readme.md\",\"mimeType\":\"text/markdown\",\"text\":\"# Hello\"}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"description\":\"Greet someone\",\"messages\":[{\"role\":\"user\",\"content\":{\"type\":\"text\",\"text\":\"Hello, Ada!\"}}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32602,\"message\":\"Missing key\\n  at [\\\"name\\\"]\"}}",
    ],
  )
}

///|
async test "Effect parity: requests before initialize" {
  assert_effect_parity(
    true,
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":1,\"b\":2}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"logging/setLevel\",\"params\":{\"level\":\"debug\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"no/such\"}", "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/list\",\"params\":{\"cursor\":\"x\"}}",
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"wire\",\"version\":\"1\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/list\"}", "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"prompts/get\",\"params\":{\"name\":\"greet\",\"arguments\":{}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"prompts/get\",\"params\":{\"name\":\"greet\",\"arguments\":{\"name\":5}}}",
    ],
    [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32601,\"message\":\"Method not found: no/such\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"logging\":{},\"prompts\":{\"listChanged\":true},\"resources\":{\"subscribe\":true,\"listChanged\":true},\"tools\":{\"listChanged\":true},\"completions\":{}},\"serverInfo\":{\"name\":\"wire\",\"version\":\"1.0.0\"}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":{\"tools\":[{\"name\":\"add\",\"description\":\"Add two integers\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647},\"b\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"a\",\"b\"],\"additionalProperties\":true},\"outputSchema\":{\"type\":\"object\",\"properties\":{\"sum\":{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}},\"required\":[\"sum\"],\"additionalProperties\":true},\"annotations\":{\"readOnlyHint\":false,\"destructiveHint\":true,\"idempotentHint\":false,\"openWorldHint\":true}}]}}",
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32602,\"message\":\"Missing key\\n  at [\\\"name\\\"]\"}}",
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"error\":{\"code\":-32602,\"message\":\"Invalid method parameters\"}}",
    ],
  )
}
