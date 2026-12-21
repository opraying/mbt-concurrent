// Mcp: Streamable HTTP server admission, session lifecycle, JSON-RPC methods
// (initialize, tools, resources, resource templates, prompts, completions,
// logging, ping, errors), stdio NDJSON transport, end-to-end McpClient <-> McpServer over HTTP, and
// McpClient SSE response decoding against live Effect 4.2.0.

export const suite = {
  name: "mcp",
  pkg: "Mcp",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Layer = await load("Layer")
    const Logger = await load("Logger")
    const Schema = await load("Schema")
    const HttpRouter = await load("http/HttpRouter")
    const HttpClient = await load("http/HttpClient")
    const HttpClientResponse = await load("http/HttpClientResponse")
    const McpServer = await load("ai/McpServer")
    const McpClient = await load("ai/McpClient")
    const McpProtocol = await load("ai/McpProtocol")
    const McpSchema = await load("ai/McpSchema")
    const Tool = await load("ai/Tool")
    const Toolkit = await load("ai/Toolkit")

    const quietLogger = Logger.layer([])

    const AddTool = Tool.make("add", {
      description: "Add two numbers",
      parameters: Schema.Struct({ a: Schema.Number, b: Schema.Number }),
      success: Schema.Number,
    })
    const EchoTool = Tool.make("echo", {
      description: "Echo text",
      parameters: Schema.Struct({ text: Schema.String }),
      success: Schema.String,
    })
    const FailTool = Tool.make("fail_tool", {
      description: "Always fails",
      parameters: Schema.Struct({ msg: Schema.String }),
      success: Schema.String,
      failure: Schema.String,
    })
    const MyToolkit = Toolkit.make(AddTool, EchoTool, FailTool)
    const MyToolkitHandlers = MyToolkit.toLayer({
      add: ({ a, b }) => Effect.succeed(a + b),
      echo: ({ text }) => Effect.succeed(text),
      fail_tool: ({ msg }) => Effect.fail("boom:" + msg),
    })

    const allProtocols = [
      McpProtocol.v2025_11_25,
      McpProtocol.v2025_06_18,
      McpProtocol.v2025_03_26,
      McpProtocol.v2024_11_05,
    ]

    function buildServerLayer(opts = {}) {
      const httpOpts = {
        name: "oracle-mcp",
        version: "1.0.0",
        path: "/mcp",
        protocols: allProtocols,
        allowedOrigins: opts.allowedOrigins ?? ["http://allowed.test"],
        allowSessionTermination: opts.allowSessionTermination ?? true,
      }
      return Layer.mergeAll(
        McpServer.toolkit(MyToolkit).pipe(Layer.provide(MyToolkitHandlers)),
        McpServer.resource({
          uri: "memo://greeting",
          name: "greeting",
          description: "A greeting memo",
          mimeType: "text/plain",
          content: Effect.succeed("hello from resource"),
        }),
        McpServer.resource({
          uri: "memo://blob",
          name: "blob",
          description: "A binary memo",
          mimeType: "application/octet-stream",
          content: Effect.succeed(new Uint8Array([1, 2, 3, 4])),
        }),
        McpServer.resource(["memo://items/", ""], McpSchema.param("id", Schema.String))({
          name: "item",
          description: "Item by id",
          mimeType: "text/plain",
          completion: {
            id: (prefix) => Effect.succeed(["10", "11", "20"].filter((x) => x.startsWith(prefix))),
          },
          content: (_uri, id) => Effect.succeed("item:" + id),
        }),
        McpServer.prompt({
          name: "greet",
          description: "Greet someone",
          parameters: { name: Schema.String },
          completion: {
            name: (prefix) => Effect.succeed(["Alice", "Ada", "Bob"].filter((x) => x.startsWith(prefix))),
          },
          content: ({ name }) => Effect.succeed("Hello, " + name + "!"),
        }),
      ).pipe(
        Layer.provideMerge(McpServer.layerHttp(httpOpts)),
        Layer.provide(quietLogger),
      )
    }

    function normalizeRpcBody(text) {
      if (!text) return null
      try {
        const j = JSON.parse(text)
        if (j && typeof j === "object") {
          if (j.error && typeof j.error === "object") {
            const e = { code: j.error.code, hasMessage: typeof j.error.message === "string" && j.error.message.length > 0 }
            return { jsonrpc: j.jsonrpc, id: j.id ?? null, error: e }
          }
          if (j.result !== undefined) {
            return { jsonrpc: j.jsonrpc, id: j.id ?? null, result: j.result }
          }
        }
        return j
      } catch {
        return text
      }
    }

    const cases = []
    const add = (id, op, input, out) => cases.push({ id, op, in: input, out })

    // ------------------------------------------------------------------
    // 1. Streamable HTTP admission & session lifecycle
    // ------------------------------------------------------------------
    {
      const { handler, dispose } = HttpRouter.toWebHandler(buildServerLayer())
      const send = async (method, headers, body) => {
        const res = await handler(new Request("http://mcp.test/mcp", {
          method,
          headers,
          body: body ?? undefined,
        }))
        const text = await res.text()
        return {
          status: res.status,
          contentType: res.headers.get("content-type"),
          hasSessionId: res.headers.get("mcp-session-id") !== null,
          sessionId: res.headers.get("mcp-session-id"),
          allow: res.headers.get("allow"),
          body: normalizeRpcBody(text),
        }
      }

      const initBody = (version) => JSON.stringify({
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: {
          protocolVersion: version,
          capabilities: {},
          clientInfo: { name: "oracle-client", version: "1.0.0" },
        },
      })

      const admissionSteps = [
        {
          id: "http.admission.evil_origin",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://evil.test" },
          body: initBody("2025-11-25"),
        },
        {
          id: "http.admission.wrong_content_type",
          method: "POST",
          headers: { "content-type": "text/plain", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" },
          body: initBody("2025-11-25"),
        },
        {
          id: "http.admission.wrong_accept",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "text/plain", "origin": "http://allowed.test" },
          body: initBody("2025-11-25"),
        },
        {
          id: "http.admission.method_not_allowed_put",
          method: "PUT",
          headers: { "origin": "http://allowed.test" },
          body: null,
        },
        {
          id: "http.admission.missing_session",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" },
          body: JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/list", params: {} }),
        },
        {
          id: "http.admission.unknown_session",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test", "mcp-session-id": "no-such-session" },
          body: JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/list", params: {} }),
        },
        {
          id: "http.admission.parse_error",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" },
          body: "{not json",
        },
        {
          id: "http.admission.invalid_jsonrpc",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" },
          body: JSON.stringify({ jsonrpc: "1.0", id: 1, method: "ping" }),
        },
        {
          id: "http.admission.get_wrong_accept",
          method: "GET",
          headers: { "accept": "application/json", "origin": "http://allowed.test" },
          body: null,
        },
        {
          id: "http.admission.get_unknown_session",
          method: "GET",
          headers: { "accept": "text/event-stream", "origin": "http://allowed.test", "mcp-session-id": "no-such-session" },
          body: null,
        },
        {
          id: "http.admission.delete_unknown_session",
          method: "DELETE",
          headers: { "origin": "http://allowed.test", "mcp-session-id": "no-such-session" },
          body: null,
        },
        {
          id: "http.admission.delete_missing_session",
          method: "DELETE",
          headers: { "origin": "http://allowed.test" },
          body: null,
        },
        {
          id: "http.admission.get_missing_session",
          method: "GET",
          headers: { "accept": "text/event-stream", "origin": "http://allowed.test" },
          body: null,
        },
        {
          id: "http.admission.content_type_with_charset",
          method: "POST",
          headers: { "content-type": "application/json; charset=utf-8", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" },
          body: initBody("2025-11-25"),
        },
        {
          id: "http.admission.accept_wildcard",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "*/*", "origin": "http://allowed.test" },
          body: initBody("2025-11-25"),
        },
        {
          id: "http.admission.accept_json_only",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "application/json", "origin": "http://allowed.test" },
          body: initBody("2025-11-25"),
        },
        {
          id: "http.admission.accept_sse_only",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "text/event-stream", "origin": "http://allowed.test" },
          body: initBody("2025-11-25"),
        },
        {
          id: "http.admission.no_origin_header",
          method: "POST",
          headers: { "content-type": "application/json", "accept": "application/json, text/event-stream" },
          body: initBody("2025-11-25"),
        },
      ]

      for (const s of admissionSteps) {
        const res = await send(s.method, s.headers, s.body)
        add(s.id, "http_step", {
          allowSessionTermination: true,
          method: s.method,
          headers: s.headers,
          body: s.body,
          useSession: false,
        }, {
          status: res.status,
          contentType: res.contentType,
          hasSessionId: res.hasSessionId,
          allow: res.allow,
          errorCode: res.body?.error?.code ?? null,
        })
      }

      // Protocol version negotiation on initialize
      for (const ver of ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05", "1999-01-01", "2099-01-01", "", "latest"]) {
        const headers = { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" }
        const body = initBody(ver)
        const res = await send("POST", headers, body)
        add("http.init.version." + ver, "http_init", {
          protocolVersion: ver,
        }, {
          status: res.status,
          hasSessionId: res.hasSessionId,
          negotiatedVersion: res.body?.result?.protocolVersion ?? null,
          serverInfo: res.body?.result?.serverInfo ?? null,
          errorCode: res.body?.error?.code ?? null,
        })
      }

      // Header version mismatch on an active session
      const initRes = await send("POST", {
        "content-type": "application/json",
        "accept": "application/json, text/event-stream",
        "origin": "http://allowed.test",
      }, initBody("2025-11-25"))
      const sid = initRes.sessionId

      const mismatchRes = await send("POST", {
        "content-type": "application/json",
        "accept": "application/json, text/event-stream",
        "origin": "http://allowed.test",
        "mcp-session-id": sid,
        "mcp-protocol-version": "2025-03-26",
      }, JSON.stringify({ jsonrpc: "2.0", id: 9, method: "ping", params: {} }))
      add("http.session.protocol_version_mismatch", "http_step", {
        allowSessionTermination: true,
        method: "POST",
        headers: {
          "content-type": "application/json",
          "accept": "application/json, text/event-stream",
          "origin": "http://allowed.test",
          "mcp-protocol-version": "2025-03-26",
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 9, method: "ping", params: {} }),
        useSession: true,
      }, {
        status: mismatchRes.status,
        contentType: mismatchRes.contentType,
        hasSessionId: mismatchRes.hasSessionId,
        allow: mismatchRes.allow,
        errorCode: mismatchRes.body?.error?.code ?? null,
      })

      for (const [cid, extraHeaders] of [
        ["http.session.protocol_version_valid", { "mcp-protocol-version": "2025-11-25" }],
        ["http.session.protocol_version_missing", {}],
        ["http.session.protocol_version_unknown", { "mcp-protocol-version": "2099-01-01" }],
      ]) {
        const h = {
          "content-type": "application/json",
          "accept": "application/json, text/event-stream",
          "origin": "http://allowed.test",
          ...extraHeaders,
        }
        const r = await send("POST", { ...h, "mcp-session-id": sid }, JSON.stringify({ jsonrpc: "2.0", id: 9, method: "ping", params: {} }))
        add(cid, "http_step", {
          allowSessionTermination: true,
          method: "POST",
          headers: h,
          body: JSON.stringify({ jsonrpc: "2.0", id: 9, method: "ping", params: {} }),
          useSession: true,
        }, {
          status: r.status,
          contentType: r.contentType,
          hasSessionId: r.hasSessionId,
          allow: r.allow,
          errorCode: r.body?.error?.code ?? null,
        })
      }

      // Session termination via DELETE + post-delete 404
      const delRes = await send("DELETE", {
        "origin": "http://allowed.test",
        "mcp-session-id": sid,
        "mcp-protocol-version": "2025-11-25",
      }, null)
      const afterDelRes = await send("POST", {
        "content-type": "application/json",
        "accept": "application/json, text/event-stream",
        "origin": "http://allowed.test",
        "mcp-session-id": sid,
        "mcp-protocol-version": "2025-11-25",
      }, JSON.stringify({ jsonrpc: "2.0", id: 10, method: "ping", params: {} }))
      add("http.session.delete_and_after", "http_session_delete", {
        allowSessionTermination: true,
      }, {
        deleteStatus: delRes.status,
        afterStatus: afterDelRes.status,
      })

      await dispose()
    }

    // DELETE when allowSessionTermination: false
    {
      const { handler, dispose } = HttpRouter.toWebHandler(buildServerLayer({ allowSessionTermination: false }))
      const initRes = await handler(new Request("http://mcp.test/mcp", {
        method: "POST",
        headers: { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" },
        body: JSON.stringify({
          jsonrpc: "2.0", id: 1, method: "initialize",
          params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } },
        }),
      }))
      const sid = initRes.headers.get("mcp-session-id")
      const delRes = await handler(new Request("http://mcp.test/mcp", {
        method: "DELETE",
        headers: { "origin": "http://allowed.test", "mcp-session-id": sid, "mcp-protocol-version": "2025-11-25" },
      }))
      add("http.session.delete_disallowed", "http_session_delete", {
        allowSessionTermination: false,
      }, {
        deleteStatus: delRes.status,
        allow: delRes.headers.get("allow"),
      })
      await dispose()
    }

    // ------------------------------------------------------------------
    // 2. JSON-RPC methods over Streamable HTTP
    // ------------------------------------------------------------------
    {
      const { handler, dispose } = HttpRouter.toWebHandler(buildServerLayer())
      const post = async (headers, payload) => {
        const res = await handler(new Request("http://mcp.test/mcp", {
          method: "POST",
          headers,
          body: JSON.stringify(payload),
        }))
        const text = await res.text()
        return {
          status: res.status,
          sessionId: res.headers.get("mcp-session-id"),
          body: normalizeRpcBody(text),
        }
      }

      const initRes = await post({
        "content-type": "application/json",
        "accept": "application/json, text/event-stream",
        "origin": "http://allowed.test",
      }, {
        jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } },
      })
      const sid = initRes.sessionId
      const sessHeaders = {
        "content-type": "application/json",
        "accept": "application/json, text/event-stream",
        "origin": "http://allowed.test",
        "mcp-session-id": sid,
        "mcp-protocol-version": "2025-11-25",
      }

      const notifRes = await post(sessHeaders, { jsonrpc: "2.0", method: "notifications/initialized" })
      add("rpc.initialized_notification", "http_rpc", {
        method: "notifications/initialized",
        notification: true,
      }, {
        status: notifRes.status,
        body: notifRes.body,
      })

      const rpcCases = [
        { id: "rpc.ping", method: "ping", params: {} },
        { id: "rpc.tools.list", method: "tools/list", params: {}, summarize: "tools_list" },
        { id: "rpc.tools.call.add", method: "tools/call", params: { name: "add", arguments: { a: 3, b: 4 } } },
        { id: "rpc.tools.call.echo", method: "tools/call", params: { name: "echo", arguments: { text: "hello mcp" } } },
        { id: "rpc.tools.call.fail", method: "tools/call", params: { name: "fail_tool", arguments: { msg: "oops" } } },
        { id: "rpc.tools.call.unknown", method: "tools/call", params: { name: "no_such_tool", arguments: {} } },
        { id: "rpc.tools.call.bad_params", method: "tools/call", params: { name: "add", arguments: { a: "not_a_number", b: 2 } }, summarize: "tool_error" },
        { id: "rpc.resources.list", method: "resources/list", params: {}, summarize: "resources_list" },
        { id: "rpc.resources.read.text", method: "resources/read", params: { uri: "memo://greeting" } },
        { id: "rpc.resources.read.blob", method: "resources/read", params: { uri: "memo://blob" } },
        { id: "rpc.resources.templates.list", method: "resources/templates/list", params: {}, summarize: "templates_list" },
        { id: "rpc.resources.read.template", method: "resources/read", params: { uri: "memo://items/42" } },
        { id: "rpc.resources.read.missing", method: "resources/read", params: { uri: "memo://missing" } },
        { id: "rpc.prompts.list", method: "prompts/list", params: {}, summarize: "prompts_list" },
        { id: "rpc.prompts.get.greet", method: "prompts/get", params: { name: "greet", arguments: { name: "Ray" } } },
        { id: "rpc.prompts.get.unknown", method: "prompts/get", params: { name: "no_such_prompt", arguments: {} } },
        { id: "rpc.prompts.get.missing_arg", method: "prompts/get", params: { name: "greet", arguments: {} } },
        { id: "rpc.completion.prompt", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "A" } } },
        { id: "rpc.completion.resource", method: "completion/complete", params: { ref: { type: "ref/resource", uri: "memo://items/{id}" }, argument: { name: "id", value: "1" } } },
        { id: "rpc.logging.set_level", method: "logging/setLevel", params: { level: "debug" } },
        { id: "rpc.logging.set_level_warning", method: "logging/setLevel", params: { level: "warning" } },
        { id: "rpc.logging.set_level_emergency", method: "logging/setLevel", params: { level: "emergency" } },
        { id: "rpc.logging.set_level_invalid", method: "logging/setLevel", params: { level: "verbose" } },
        { id: "rpc.logging.set_level_missing", method: "logging/setLevel", params: {} },
        { id: "rpc.method_not_found", method: "no/suchMethod", params: {} },
        // tools/list & tools/call edges
        { id: "rpc.tools.list.with_cursor", method: "tools/list", params: { cursor: "abc" }, summarize: "tools_list" },
        { id: "rpc.tools.call.missing_name", method: "tools/call", params: { arguments: {} } },
        { id: "rpc.tools.call.non_string_name", method: "tools/call", params: { name: 123, arguments: {} } },
        { id: "rpc.tools.call.missing_arguments", method: "tools/call", params: { name: "add" }, summarize: "tool_error" },
        { id: "rpc.tools.call.arguments_null", method: "tools/call", params: { name: "add", arguments: null } },
        { id: "rpc.tools.call.arguments_array", method: "tools/call", params: { name: "add", arguments: [1, 2] } },
        { id: "rpc.tools.call.wrong_arg_type", method: "tools/call", params: { name: "add", arguments: { a: "1", b: 2 } }, summarize: "tool_error" },
        { id: "rpc.tools.call.extra_args", method: "tools/call", params: { name: "add", arguments: { a: 3, b: 4, extra: "ignored" } } },
        { id: "rpc.tools.call.negative_and_float", method: "tools/call", params: { name: "add", arguments: { a: -1.5, b: 2.25 } } },
        { id: "rpc.tools.call.echo_empty", method: "tools/call", params: { name: "echo", arguments: { text: "" } } },
        { id: "rpc.tools.call.echo_unicode", method: "tools/call", params: { name: "echo", arguments: { text: "你好 🚀 \n\t\"quote\"" } } },
        { id: "rpc.tools.call.empty_params", method: "tools/call", params: {} },
        // resources & templates edges
        { id: "rpc.resources.read.missing_uri", method: "resources/read", params: {} },
        { id: "rpc.resources.read.non_string_uri", method: "resources/read", params: { uri: 42 } },
        { id: "rpc.resources.read.empty_uri", method: "resources/read", params: { uri: "" } },
        { id: "rpc.resources.read.template_empty_param", method: "resources/read", params: { uri: "memo://items/" } },
        { id: "rpc.resources.read.template_special_chars", method: "resources/read", params: { uri: "memo://items/a%20b" } },
        { id: "rpc.resources.read.template_extra_slash", method: "resources/read", params: { uri: "memo://items/1/2" } },
        { id: "rpc.resources.subscribe", method: "resources/subscribe", params: { uri: "memo://greeting" } },
        { id: "rpc.resources.unsubscribe", method: "resources/unsubscribe", params: { uri: "memo://greeting" } },
        // prompts edges
        { id: "rpc.prompts.get.missing_name", method: "prompts/get", params: {} },
        { id: "rpc.prompts.get.no_arguments_field", method: "prompts/get", params: { name: "greet" } },
        { id: "rpc.prompts.get.empty_arg_value", method: "prompts/get", params: { name: "greet", arguments: { name: "" } } },
        { id: "rpc.prompts.get.extra_arg", method: "prompts/get", params: { name: "greet", arguments: { name: "Ada", extra: "x" } } },
        { id: "rpc.prompts.get.non_string_arg", method: "prompts/get", params: { name: "greet", arguments: { name: 123 } } },
        // completions edges
        { id: "rpc.completion.prompt_empty_prefix", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "" } } },
        { id: "rpc.completion.prompt_no_match", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "Z" } } },
        { id: "rpc.completion.prompt_unknown_name", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "nope" }, argument: { name: "name", value: "A" } } },
        { id: "rpc.completion.prompt_unknown_arg", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "other", value: "A" } } },
        { id: "rpc.completion.resource_empty_prefix", method: "completion/complete", params: { ref: { type: "ref/resource", uri: "memo://items/{id}" }, argument: { name: "id", value: "" } } },
        { id: "rpc.completion.resource_no_match", method: "completion/complete", params: { ref: { type: "ref/resource", uri: "memo://items/{id}" }, argument: { name: "id", value: "9" } } },
        { id: "rpc.completion.resource_unknown_uri", method: "completion/complete", params: { ref: { type: "ref/resource", uri: "memo://unknown/{id}" }, argument: { name: "id", value: "1" } } },
        { id: "rpc.completion.invalid_ref_type", method: "completion/complete", params: { ref: { type: "ref/other", name: "x" }, argument: { name: "a", value: "" } } },
        { id: "rpc.completion.empty_params", method: "completion/complete", params: {} },
      ]

      let nextId = 100
      for (const rc of rpcCases) {
        const reqId = nextId++
        const res = await post(sessHeaders, { jsonrpc: "2.0", id: reqId, method: rc.method, params: rc.params })
        let out
        if (rc.summarize === "tools_list") {
          out = {
            status: res.status,
            tools: (res.body?.result?.tools ?? []).map((t) => ({ name: t.name, description: t.description ?? null })),
          }
        } else if (rc.summarize === "resources_list") {
          out = {
            status: res.status,
            resources: (res.body?.result?.resources ?? []).map((r) => ({ uri: r.uri, name: r.name, mimeType: r.mimeType ?? null })),
          }
        } else if (rc.summarize === "templates_list") {
          out = {
            status: res.status,
            templates: (res.body?.result?.resourceTemplates ?? []).map((r) => ({ uriTemplate: r.uriTemplate, name: r.name, mimeType: r.mimeType ?? null })),
          }
        } else if (rc.summarize === "prompts_list") {
          out = {
            status: res.status,
            prompts: (res.body?.result?.prompts ?? []).map((p) => ({
              name: p.name,
              description: p.description ?? null,
              arguments: (p.arguments ?? []).map((a) => ({ name: a.name, required: a.required ?? false })),
            })),
          }
        } else if (rc.summarize === "tool_error") {
          const r = res.body?.result
          out = {
            status: res.status,
            isError: r?.isError ?? false,
            toolErrorKind: r?._meta?.["website.effect/toolError"]?.kind ?? null,
            hasText: Array.isArray(r?.content) && r.content.length > 0 && typeof r.content[0]?.text === "string" && r.content[0].text.length > 0,
          }
        } else if (res.body?.error) {
          out = {
            status: res.status,
            errorCode: res.body.error.code,
          }
        } else {
          out = {
            status: res.status,
            result: res.body?.result ?? null,
          }
        }
        add(rc.id, "http_rpc", {
          method: rc.method,
          params: rc.params,
          summarize: rc.summarize ?? null,
        }, out)
      }

      await dispose()
    }

    // ------------------------------------------------------------------
    // 3. End-to-end McpClient.layerHttp <-> McpServer.layerHttp
    // ------------------------------------------------------------------
    {
      const { handler, dispose } = HttpRouter.toWebHandler(buildServerLayer())
      const fakeClientLayer = Layer.succeed(HttpClient.HttpClient, HttpClient.make((req) =>
        Effect.promise(async () => {
          const headers = new Headers()
          for (const [k, v] of Object.entries(req.headers)) headers.set(k, v)
          let body = undefined
          if (req.body._tag === "Uint8Array") body = req.body.body
          const webRes = await handler(new Request(req.url, { method: req.method, headers, body }))
          return HttpClientResponse.fromWeb(req, webRes)
        })
      ))

      const clientLayer = McpClient.layerHttp({
        name: "oracle-client",
        version: "1.0.0",
        url: "http://mcp.test/mcp",
        protocol: McpProtocol.v2025_11_25,
        headers: { origin: "http://allowed.test" },
      }).pipe(Layer.provide(fakeClientLayer), Layer.provide(quietLogger))

      const runClient = (fn) => Effect.runPromise(
        Effect.gen(function* () {
          const client = yield* McpClient.McpClient
          return yield* fn(client)
        }).pipe(Effect.provide(clientLayer))
      )

      const handshake = await runClient((c) => Effect.succeed({
        protocolVersion: c.protocolVersion,
        serverInfo: c.serverInfo,
        hasTools: c.capabilities.tools !== undefined,
        hasResources: c.capabilities.resources !== undefined,
        hasPrompts: c.capabilities.prompts !== undefined,
      }))
      add("client.http.handshake", "client_op", { op: "handshake" }, handshake)

      const toolsOut = await runClient((c) => Effect.gen(function* () {
        const tools = yield* c.listTools()
        const addTool = tools.find((t) => t.name === "add")
        const failTool = tools.find((t) => t.name === "fail_tool")
        const okRes = yield* c.callTool({ tool: addTool, arguments: { a: 10, b: 25 } })
        const errRes = yield* c.callTool({ tool: failTool, arguments: { msg: "bad" } })
        return {
          toolNames: tools.map((t) => t.name),
          okContent: okRes.content,
          okIsError: okRes.isError ?? false,
          errContent: errRes.content,
          errIsError: errRes.isError ?? false,
        }
      }))
      add("client.http.tools", "client_op", { op: "tools" }, toolsOut)

      const resOut = await runClient((c) => Effect.gen(function* () {
        const resources = yield* c.listResources()
        const textRes = yield* c.readResource({ uri: "memo://greeting" })
        const blobRes = yield* c.readResource({ uri: "memo://blob" })
        const tmplRes = yield* c.readResource({ uri: "memo://items/99" })
        return {
          uris: resources.map((r) => r.uri),
          text: textRes.contents,
          blob: blobRes.contents.map((c) => ({ uri: c.uri, mimeType: c.mimeType ?? null, blob: c.blob instanceof Uint8Array ? Buffer.from(c.blob).toString("base64") : c.blob })),
          tmpl: tmplRes.contents,
        }
      }))
      add("client.http.resources", "client_op", { op: "resources" }, resOut)

      const promptOut = await runClient((c) => Effect.gen(function* () {
        const prompts = yield* c.listPrompts()
        const greet = prompts.find((p) => p.name === "greet")
        const got = yield* c.getPrompt({ prompt: greet, arguments: { name: "Effect" } })
        return {
          promptNames: prompts.map((p) => p.name),
          messages: got.messages,
        }
      }))
      add("client.http.prompts_and_complete", "client_op", { op: "prompts_and_complete" }, promptOut)

      const missingPromptErr = await runClient((c) =>
        c.getPrompt({ prompt: { name: "no_such_prompt" }, arguments: {} }).pipe(
          Effect.match({
            onSuccess: () => ({ ok: true }),
            onFailure: (e) => ({ ok: false, reasonTag: e.reason._tag, code: e.reason.code ?? null }),
          })
        )
      )
      add("client.http.error_missing_prompt", "client_op", { op: "error_missing_prompt" }, missingPromptErr)

      const missingResErr = await runClient((c) =>
        c.readResource({ uri: "memo://missing" }).pipe(
          Effect.match({
            onSuccess: () => ({ ok: true }),
            onFailure: (e) => ({ ok: false, reasonTag: e.reason._tag, code: e.reason.code ?? null }),
          })
        )
      )
      add("client.http.error_missing_resource", "client_op", { op: "error_missing_resource" }, missingResErr)

      await dispose()
    }

    // ------------------------------------------------------------------
    // 4. McpClient consuming SSE (text/event-stream) responses
    // ------------------------------------------------------------------
    {
      const sseClientLayer = (makeSseBody) => {
        const fakeHttp = Layer.succeed(HttpClient.HttpClient, HttpClient.make((req) =>
          Effect.promise(async () => {
            if (req.method === "DELETE") {
              return HttpClientResponse.fromWeb(req, new Response(null, { status: 204 }))
            }
            const raw = req.body._tag === "Uint8Array" ? new TextDecoder().decode(req.body.body) : ""
            const msg = raw ? JSON.parse(raw) : null
            if (msg && msg.method === "notifications/initialized") {
              return HttpClientResponse.fromWeb(req, new Response(null, { status: 202 }))
            }
            if (msg && msg.method === "initialize") {
              const body = makeSseBody(msg.id, {
                protocolVersion: "2025-11-25",
                capabilities: { tools: {} },
                serverInfo: { name: "sse-server", version: "1.0.0" },
              })
              return HttpClientResponse.fromWeb(req, new Response(body, {
                status: 200,
                headers: { "content-type": "text/event-stream", "mcp-session-id": "sse-sess-1" },
              }))
            }
            if (msg && msg.method === "tools/list") {
              const body = makeSseBody(msg.id, {
                tools: [{ name: "ping_tool", inputSchema: { type: "object", properties: {} } }],
              })
              return HttpClientResponse.fromWeb(req, new Response(body, {
                status: 200,
                headers: { "content-type": "text/event-stream" },
              }))
            }
            if (msg && msg.method === "tools/call") {
              const body = makeSseBody(msg.id, {
                content: [{ type: "text", text: "sse-pong" }],
                isError: false,
              })
              return HttpClientResponse.fromWeb(req, new Response(body, {
                status: 200,
                headers: { "content-type": "text/event-stream" },
              }))
            }
            return HttpClientResponse.fromWeb(req, new Response("{}", { status: 200, headers: { "content-type": "application/json" } }))
          })
        ))
        return McpClient.layerHttp({
          name: "sse-client",
          version: "1.0.0",
          url: "http://sse.test/mcp",
          protocol: McpProtocol.v2025_11_25,
        }).pipe(Layer.provide(fakeHttp), Layer.provide(quietLogger))
      }

      const sseBasic = await Effect.runPromise(
        Effect.gen(function* () {
          const client = yield* McpClient.McpClient
          const tools = yield* client.listTools()
          const res = yield* client.callTool({ tool: tools[0], arguments: {} })
          return {
            serverName: client.serverInfo?.name ?? null,
            toolNames: tools.map((t) => t.name),
            content: res.content,
          }
        }).pipe(Effect.provide(sseClientLayer((id, result) =>
          "event: message\ndata: " + JSON.stringify({ jsonrpc: "2.0", id, result }) + "\n\n"
        )))
      )
      add("client.sse.basic", "client_sse", { mode: "basic" }, sseBasic)

      const sseWithCommentAndNotif = await Effect.runPromise(
        Effect.gen(function* () {
          const client = yield* McpClient.McpClient
          const tools = yield* client.listTools()
          const res = yield* client.callTool({ tool: tools[0], arguments: {} })
          return {
            serverName: client.serverInfo?.name ?? null,
            toolNames: tools.map((t) => t.name),
            content: res.content,
          }
        }).pipe(Effect.provide(sseClientLayer((id, result) =>
          ": keepalive\nretry: 1000\nevent: message\ndata: " +
          JSON.stringify({ jsonrpc: "2.0", method: "notifications/message", params: { level: "info", data: "hi" } }) +
          "\n\nevent: message\ndata: " +
          JSON.stringify({ jsonrpc: "2.0", id, result }) +
          "\n\n"
        )))
      )
      add("client.sse.comment_and_notification", "client_sse", { mode: "comment_and_notification" }, sseWithCommentAndNotif)
    }


    // ------------------------------------------------------------------
    // 5. McpServer.layerStdio: NDJSON framing, lifecycle, dynamic
    //    registration, logging and feature methods over stdio
    // ------------------------------------------------------------------
    {
      const Queue = await load("Queue")
      const Fiber = await load("Fiber")
      const Stream = await load("Stream")
      const Sink = await load("Sink")
      const Stdio = await load("Stdio")
      const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
      const J = JSON.stringify
      const INIT = (v = "2025-11-25", id = 1) => J({
        jsonrpc: "2.0", id, method: "initialize",
        params: { protocolVersion: v, capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } },
      })
      const INITED = J({ jsonrpc: "2.0", method: "notifications/initialized" })
      const REQ = (id, method, params) => J(params === undefined ? { jsonrpc: "2.0", id, method } : { jsonrpc: "2.0", id, method, params })
      const L = (line) => ({ line })
      const A = (action) => ({ action })

      const DynTool = Tool.make("dyn", { description: "dyn tool", success: Schema.String })
      const DynToolkit = Toolkit.make(DynTool)
      const RegTool = Tool.make("reg_tool", { success: Schema.String })
      const RegResTool = Tool.make("reg_resource", { success: Schema.String })
      const RegPromptTool = Tool.make("reg_prompt", { success: Schema.String })
      const RegToolkit = Toolkit.make(RegTool, RegResTool, RegPromptTool)

      async function runStdio(steps) {
        const chunks = []
        const queue = Effect.runSync(Queue.unbounded())
        let srv = null
        const regs = Layer.mergeAll(
          McpServer.toolkit(MyToolkit).pipe(Layer.provide(MyToolkitHandlers)),
          McpServer.resource({
            uri: "memo://greeting", name: "greeting", description: "A greeting memo",
            mimeType: "text/plain", content: Effect.succeed("hello from resource"),
          }),
          McpServer.resource({
            uri: "memo://blob", name: "blob", description: "A binary memo",
            mimeType: "application/octet-stream", content: Effect.succeed(new Uint8Array([1, 2, 3, 4])),
          }),
          McpServer.resource(["memo://items/", ""], McpSchema.param("id", Schema.String))({
            name: "item", description: "Item by id", mimeType: "text/plain",
            completion: { id: (prefix) => Effect.succeed(["10", "11", "20"].filter((x) => x.startsWith(prefix))) },
            content: (_uri, id) => Effect.succeed("item:" + id),
          }),
          McpServer.prompt({
            name: "greet", description: "Greet someone", parameters: { name: Schema.String },
            completion: { name: (prefix) => Effect.succeed(["Alice", "Ada", "Bob"].filter((x) => x.startsWith(prefix))) },
            content: ({ name }) => Effect.succeed("Hello, " + name + "!"),
          }),
          McpServer.toolkit(RegToolkit).pipe(Layer.provide(RegToolkit.toLayer({
            reg_tool: () => Effect.gen(function* () {
              yield* McpServer.registerToolkit(DynToolkit).pipe(Effect.provide(DynToolkit.toLayer({ dyn: () => Effect.succeed("d") })))
              yield* Effect.sleep("20 millis")
              return "registered"
            }),
            reg_resource: () => Effect.gen(function* () {
              yield* McpServer.registerResource({ uri: "memo://fromtool", name: "fromtool", content: Effect.succeed("from tool") })
              yield* Effect.sleep("20 millis")
              return "registered"
            }),
            reg_prompt: () => Effect.gen(function* () {
              yield* McpServer.registerPrompt({ name: "fromtool", content: () => Effect.succeed("from tool prompt") })
              yield* Effect.sleep("20 millis")
              return "registered"
            }),
          }))),
          Layer.effectDiscard(Effect.map(McpServer.McpServer, (s) => { srv = s })),
        )
        const stdio = Stdio.make({
          args: Effect.succeed([]),
          stdin: Stream.fromQueue(queue),
          stdout: () => Sink.forEach((b) => Effect.sync(() => { chunks.push(typeof b === "string" ? b : new TextDecoder().decode(b)) })),
          stderr: () => Sink.drain,
        })
        const layer = regs.pipe(
          Layer.provideMerge(McpServer.layerStdio({ name: "oracle-mcp", version: "1.0.0", protocols: allProtocols })),
          Layer.provide(Layer.succeed(Stdio.Stdio, stdio)),
          Layer.provide(quietLogger),
        )
        const fiber = Effect.runFork(Layer.launch(layer).pipe(Effect.scoped))
        await sleep(150)
        const actions = {
          register_tool: () => Effect.runPromise(McpServer.registerToolkit(DynToolkit).pipe(
            Effect.provide(DynToolkit.toLayer({ dyn: () => Effect.succeed("d") })),
            Effect.provideService(McpServer.McpServer, srv))),
          register_resource: () => Effect.runPromise(McpServer.registerResource({ uri: "memo://dyn", name: "dynres", content: Effect.succeed("dyn content") }).pipe(
            Effect.provideService(McpServer.McpServer, srv))),
          register_prompt: () => Effect.runPromise(McpServer.registerPrompt({ name: "dynprompt", content: () => Effect.succeed("dyn prompt") }).pipe(
            Effect.provideService(McpServer.McpServer, srv))),
        }
        for (const level of ["debug", "info", "warning", "error", "critical"]) {
          actions["log_" + level] = () => Effect.runPromise(srv.notifications["notifications/message"]({ level, data: level + " msg" }))
        }
        const lines = () => chunks.join("").split("\n").filter((l) => l.length > 0)
        const settle = async () => {
          const start = Date.now()
          let last = lines().length
          let changed = Date.now()
          while (Date.now() - start < 2000) {
            await sleep(15)
            const n = lines().length
            if (n !== last) { last = n; changed = Date.now() }
            if (Date.now() - start >= 150 && Date.now() - changed >= 60) return
          }
        }
        for (const s of steps) {
          if (s.line !== undefined) {
            await Effect.runPromise(Queue.offer(queue, new TextEncoder().encode(s.line + "\n")))
          } else {
            await actions[s.action]()
          }
          await settle()
        }
        await Effect.runPromise(Queue.end(queue))
        await Effect.runPromise(Fiber.join(fiber).pipe(Effect.timeout("2 seconds"), Effect.catchCause(() => Effect.void)))
        return lines().map((l) => {
          let m
          try { m = JSON.parse(l) } catch { return l }
          if (m && typeof m === "object" && m.result && typeof m.result === "object") {
            const r = m.result
            if (Array.isArray(r.tools)) r.tools = r.tools.map((t) => t.name)
            if (Array.isArray(r.resources)) r.resources = r.resources.map((t) => t.uri)
            if (Array.isArray(r.prompts)) r.prompts = r.prompts.map((t) => t.name)
            if (Array.isArray(r.resourceTemplates)) r.resourceTemplates = r.resourceTemplates.map((t) => t.uriTemplate)
          }
          return m
        })
      }

      const init = [L(INIT()), L(INITED)]
      const stdioCases = [
        // framing & JSON-RPC edges
        ["stdio.framing.malformed_json", [...init, L("{bad"), L(REQ(2, "ping"))]],
        ["stdio.framing.trailing_junk", [...init, L(REQ(2, "ping") + " extra"), L(REQ(3, "ping"))]],
        ["stdio.framing.batch_empty", [...init, L("[]"), L(REQ(2, "ping"))]],
        ["stdio.framing.batch_one", [...init, L(J([{ jsonrpc: "2.0", id: 2, method: "ping" }])), L(REQ(3, "ping"))]],
        ["stdio.framing.non_object_number", [...init, L("5")]],
        ["stdio.framing.non_object_null", [...init, L("null")]],
        ["stdio.framing.non_object_true", [...init, L("true")]],
        ["stdio.framing.non_object_string", [...init, L("\"str\"")]],
        ["stdio.framing.blank_lines", [...init, L(""), L("   "), L("\t"), L(REQ(2, "ping"))]],
        ["stdio.framing.unknown_notification", [...init, L(J({ jsonrpc: "2.0", method: "notifications/unknown" })), L(REQ(2, "ping"))]],
        ["stdio.framing.client_responses", [...init, L(J({ jsonrpc: "2.0", id: 99, result: {} })), L(J({ jsonrpc: "2.0", id: 98, error: { code: -1, message: "x" } })), L(REQ(2, "ping"))]],
        ["stdio.framing.cancelled_notification", [...init, L(J({ jsonrpc: "2.0", method: "notifications/cancelled", params: { requestId: 5 } })), L(REQ(2, "ping"))]],
        ["stdio.framing.crlf", [L(INIT() + "\r"), L(INITED + "\r"), L(REQ(2, "ping") + "\r")]],
        ["stdio.framing.bom", [L("\ufeff" + INIT()), L(INITED), L(REQ(2, "ping"))]],
        ["stdio.framing.missing_jsonrpc", [...init, L(J({ id: 2, method: "ping" }))]],
        ["stdio.framing.jsonrpc_1_0", [...init, L(J({ jsonrpc: "1.0", id: 2, method: "ping" }))]],
        ["stdio.framing.jsonrpc_number", [...init, L(J({ jsonrpc: 2.0, id: 2, method: "ping" }))]],
        ["stdio.framing.jsonrpc_null", [...init, L(J({ jsonrpc: null, id: 2, method: "ping" }))]],
        ["stdio.framing.null_id", [...init, L(J({ jsonrpc: "2.0", id: null, method: "ping" })), L(REQ(3, "ping"))]],
        ["stdio.framing.fractional_id", [...init, L(J({ jsonrpc: "2.0", id: 1.5, method: "ping" }))]],
        ["stdio.framing.string_id", [...init, L(J({ jsonrpc: "2.0", id: "s7", method: "ping" }))]],
        // lifecycle & negotiation
        ["stdio.lifecycle.ping_before_initialize", [L(REQ(1, "ping")), L(INIT()), L(INITED), L(REQ(2, "ping"))]],
        ["stdio.lifecycle.tools_list_before_initialize", [L(REQ(1, "tools/list")), L(INIT()), L(INITED), L(REQ(2, "tools/list"))]],
        ["stdio.lifecycle.resources_list_before_initialize", [L(REQ(1, "resources/list"))]],
        ["stdio.lifecycle.reinitialize_keeps_version", [L(INIT("2024-11-05")), L(INITED), L(REQ(2, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "c", version: "1" } }))]],
        ["stdio.lifecycle.old_version", [L(INIT("1999-01-01")), L(INITED), L(REQ(2, "ping"))]],
        ["stdio.lifecycle.version_2024_11_05", [L(INIT("2024-11-05"))]],
        ["stdio.lifecycle.init_bad_params", [L(REQ(1, "initialize", {})), L(REQ(2, "initialize", { protocolVersion: 5, capabilities: {}, clientInfo: { name: "c", version: "1" } })), L(INIT())]],
        ["stdio.lifecycle.init_no_params", [L(J({ jsonrpc: "2.0", id: 1, method: "initialize" }))]],
        ["stdio.lifecycle.initialized_notification", [L(INIT()), L(INITED), L(REQ(2, "ping"))]],
        // dynamic registration
        ["stdio.dynamic.tool_from_tool_handler", [...init, L(REQ(2, "tools/list")), L(REQ(3, "tools/call", { name: "reg_tool", arguments: {} })), L(REQ(4, "tools/list")), L(REQ(5, "tools/call", { name: "dyn", arguments: {} }))]],
        ["stdio.dynamic.resource_from_tool_handler", [...init, L(REQ(2, "resources/list")), L(REQ(3, "tools/call", { name: "reg_resource", arguments: {} })), L(REQ(4, "resources/list")), L(REQ(5, "resources/read", { uri: "memo://fromtool" }))]],
        ["stdio.dynamic.prompt_from_tool_handler", [...init, L(REQ(2, "prompts/list")), L(REQ(3, "tools/call", { name: "reg_prompt", arguments: {} })), L(REQ(4, "prompts/list")), L(REQ(5, "prompts/get", { name: "fromtool" }))]],
        ["stdio.dynamic.register_tool_action", [...init, L(REQ(2, "tools/list")), A("register_tool"), L(REQ(3, "tools/list"))]],
        ["stdio.dynamic.register_resource_action", [...init, A("register_resource"), L(REQ(2, "resources/list")), L(REQ(3, "resources/read", { uri: "memo://dyn" }))]],
        ["stdio.dynamic.register_prompt_action", [...init, A("register_prompt"), L(REQ(2, "prompts/list")), L(REQ(3, "prompts/get", { name: "dynprompt" }))]],
        ["stdio.dynamic.register_before_initialize", [A("register_tool"), A("register_resource"), L(INIT()), L(INITED), L(REQ(2, "tools/list")), L(REQ(3, "resources/list"))]],
        // logging
        ["stdio.logging.default_level", [...init, A("log_debug"), A("log_info"), A("log_warning"), L(REQ(2, "ping"))]],
        ["stdio.logging.set_level_error", [...init, L(REQ(2, "logging/setLevel", { level: "error" })), A("log_info"), A("log_warning"), A("log_error"), A("log_critical"), L(REQ(3, "ping"))]],
        ["stdio.logging.set_level_debug", [...init, L(REQ(2, "logging/setLevel", { level: "debug" })), A("log_debug"), A("log_info"), A("log_warning"), A("log_error"), A("log_critical"), L(REQ(3, "ping"))]],
        ["stdio.logging.set_level_invalid", [...init, L(REQ(2, "logging/setLevel", { level: "verbose" })), L(REQ(3, "logging/setLevel", { level: "ERROR" })), L(REQ(4, "logging/setLevel", {}))]],
        // feature methods over stdio
        ["stdio.tools.call_fail", [...init, L(REQ(2, "tools/call", { name: "fail_tool", arguments: { msg: "oops" } }))]],
        // Summarized like `rpc.tools.call.bad_params`: the MoonBit oracle tool
        // declares `a`/`b` as `Int` while Effect uses `Schema.Number`, so the
        // schema error text differs although both answer `isError: true` with
        // tool error kind `invalidInput`.
        ["stdio.tools.call_bad_params", [...init, L(REQ(2, "tools/call", { name: "add", arguments: { a: "x", b: 2 } }))], "tool_error"],
        ["stdio.tools.call_unknown", [...init, L(REQ(2, "tools/call", { name: "no_such_tool", arguments: {} }))]],
        ["stdio.resources.read_missing", [...init, L(REQ(2, "resources/read", { uri: "memo://missing" }))]],
        ["stdio.resources.read_template", [...init, L(REQ(2, "resources/read", { uri: "memo://items/42" })), L(REQ(3, "resources/templates/list"))]],
        ["stdio.prompts.get", [...init, L(REQ(2, "prompts/get", { name: "greet", arguments: { name: "Ray" } })), L(REQ(3, "prompts/get", { name: "no_such_prompt", arguments: {} }))]],
        ["stdio.completion.prompt_and_resource", [...init, L(REQ(2, "completion/complete", { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "A" } })), L(REQ(3, "completion/complete", { ref: { type: "ref/resource", uri: "memo://items/{id}" }, argument: { name: "id", value: "1" } }))]],
        ["stdio.method_not_found", [...init, L(REQ(2, "no/suchMethod", { params: {} }))]],
        ["stdio.framing.empty_object", [...init, L("{}"), L(REQ(2, "ping"))]],
        ["stdio.framing.zero_and_neg_id", [...init, L(REQ(0, "ping")), L(REQ(-1, "ping"))]],
        ["stdio.lifecycle.notifications_before_initialize", [L(INITED), L(J({ jsonrpc: "2.0", method: "notifications/cancelled", params: { requestId: 1 } })), L(INIT()), L(REQ(2, "ping"))]],
        ["stdio.prompts.get_missing_arg", [...init, L(REQ(2, "prompts/get", { name: "greet", arguments: {} }))]],
        ["stdio.completion.unknown_targets", [...init, L(REQ(2, "completion/complete", { ref: { type: "ref/prompt", name: "nope" }, argument: { name: "name", value: "A" } })), L(REQ(3, "completion/complete", { ref: { type: "ref/resource", uri: "memo://nope/{id}" }, argument: { name: "id", value: "1" } }))]],
      ]
      for (const [id, steps, summarize] of stdioCases) {
        let messages = await runStdio(steps)
        if (summarize === "tool_error") {
          messages = messages.map((m) => {
            const r = m && typeof m === "object" ? m.result : undefined
            if (!r || typeof r !== "object" || r.isError !== true) return m
            const text = Array.isArray(r.content) && r.content.length > 0 ? r.content[0]?.text : undefined
            return {
              jsonrpc: m.jsonrpc,
              id: m.id,
              result: {
                isError: true,
                toolErrorKind: r._meta?.["website.effect/toolError"]?.kind ?? null,
                hasText: typeof text === "string" && text.length > 0,
              },
            }
          })
        }
        add(id, "stdio", summarize === undefined ? { steps } : { steps, summarize }, { messages })
      }
    }



    
    // ------------------------------------------------------------------
    // 6. Raw HTTP POST bodies: single-request ids (fractional, null,
    //    invalid), JSON-RPC batches, and JSON-RPC envelope edges
    // ------------------------------------------------------------------
    {
      const stripTags = (v) => {
        if (Array.isArray(v)) return v.map(stripTags)
        if (v && typeof v === "object") {
          const o = {}
          for (const [k, x] of Object.entries(v)) if (k !== "_tag") o[k] = stripTags(x)
          return o
        }
        return v
      }
      const J = JSON.stringify
      const baseHeaders = { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" }

      function buildProfileLayer(profile) {
        if (profile === "features") {
          const empty = Tool.EmptyParams
          const mk = (name, extra = {}) => Tool.make(name, { parameters: empty, success: Schema.String, ...extra })
          const tk = Toolkit.make(mk("plain"), mk("ro"), mk("hidden"), mk("secret"))
          const handlers = tk.toLayer({
            plain: () => Effect.succeed("p"),
            ro: () => Effect.succeed("r"),
            hidden: () => Effect.succeed("h"),
            secret: () => Effect.succeed("s"),
          })
          const regs = Layer.mergeAll(
            McpServer.toolkit(tk).pipe(Layer.provide(handlers)),
            McpServer.visibility(({ target }) => Effect.succeed(target !== "hidden")).layerGlobal,
            McpServer.resource({ uri: "memo://a", name: "a", content: Effect.succeed("A") }),
            McpServer.skill({
              uri: "skill://billing/refunds/SKILL.md",
              files: {
                "SKILL.md": "---\nname: refunds\ndescription: Process refunds\n---\n\nBody\n",
                "references/policy.md": "Policy\n",
                "img/logo.png": new Uint8Array([137, 80, 78, 71]),
              },
            }),
            McpServer.toolSource({
              list: Effect.succeed([
                new McpSchema.Tool({ name: "dyn_src", inputSchema: { type: "object", properties: {} } }),
                new McpSchema.Tool({ name: "plain", inputSchema: { type: "object" } }),
              ]),
              call: (name, payload) => name === "dyn_src"
                ? Effect.succeed({ content: [{ type: "text", text: "src:" + JSON.stringify(payload) }] })
                : Effect.fail(new NoSuchElementError()),
              owns: (n) => n.startsWith("dyn_"),
            }),
          )
          return regs.pipe(
            Layer.provideMerge(McpServer.layerHttp({ name: "oracle-mcp", version: "1.0.0", path: "/mcp", protocols: allProtocols, allowedOrigins: ["http://allowed.test"] })),
            Layer.provide(quietLogger),
          )
        }
        return buildServerLayer()
      }
      const Cause = await load("Cause")
      const NoSuchElementError = Cause.NoSuchElementError

      async function runRaw(profile, version, session, body, initialized) {
        const { handler, dispose } = HttpRouter.toWebHandler(buildProfileLayer(profile))
        try {
          const post = async (h, b) => {
            const res = await handler(new Request("http://mcp.test/mcp", { method: "POST", headers: h, body: b }))
            const text = await res.text()
            return { status: res.status, contentType: res.headers.get("content-type"), sid: res.headers.get("mcp-session-id"), text }
          }
          const headers = { ...baseHeaders }
          if (session === "active") {
            const init = await post(headers, J({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: version, capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } } }))
            headers["mcp-session-id"] = init.sid
            headers["mcp-protocol-version"] = version
            if (initialized) await post(headers, J({ jsonrpc: "2.0", method: "notifications/initialized" }))
          } else if (session === "unknown") {
            headers["mcp-session-id"] = "no-such-session"
          }
          const res = await post(headers, typeof body === "string" ? body : J(body))
          let parsed = null
          if (res.text.trim().length > 0) {
            try { parsed = stripTags(JSON.parse(res.text)) } catch { parsed = res.text }
          }
          return { status: res.status, contentType: res.contentType, body: parsed }
        } finally {
          await dispose()
        }
      }

      const P = (id, method, params) => params === undefined ? { jsonrpc: "2.0", id, method } : { jsonrpc: "2.0", id, method, params }
      const rawCases = [
        // [id, profile, version, session, body, initialized]
        ["http.raw.init_fractional_id", "default", "2025-11-25", "none", P(1.5, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "c", version: "1" } })],
        ["http.raw.ping_fractional_id", "default", "2025-03-26", "active", P(1.5, "ping")],
        ["http.raw.ping_negative_fractional_id", "default", "2025-03-26", "active", P(-2.25, "ping")],
        ["http.raw.ping_small_exponent_id", "default", "2025-03-26", "active", '{"jsonrpc":"2.0","id":1e-7,"method":"ping"}'],
        ["http.raw.ping_integral_float_id", "default", "2025-03-26", "active", '{"jsonrpc":"2.0","id":1.0,"method":"ping"}'],
        ["http.raw.ping_exponent_integral_id", "default", "2025-03-26", "active", '{"jsonrpc":"2.0","id":1e2,"method":"ping"}'],
        ["http.raw.tools_list_fractional_id", "default", "2025-11-25", "active", P(1.5, "tools/list", {})],
        ["http.raw.tools_call_fractional_id", "default", "2025-11-25", "active", P(1.5, "tools/call", { name: "add", arguments: { a: 1, b: 2 } })],
        ["http.raw.unknown_method_fractional_id", "default", "2025-11-25", "active", P(1.5, "no/such")],
        ["http.raw.invalid_request_fractional_id", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":1.5}'],
        ["http.raw.missing_session_fractional_id", "default", "2025-11-25", "none", P(1.5, "ping")],
        ["http.raw.unknown_session_fractional_id", "default", "2025-11-25", "unknown", P(1.5, "ping")],
        ["http.raw.bad_jsonrpc_fractional_id", "default", "2025-11-25", "none", { jsonrpc: "1.0", id: 1.5, method: "initialize" }],
        ["http.raw.null_id", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":null,"method":"ping"}'],
        ["http.raw.bool_id", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":true,"method":"ping"}'],
        ["http.raw.object_id", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":{},"method":"ping"}'],
        ["http.raw.array_id", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":[1],"method":"ping"}'],
        ["http.raw.string_id", "default", "2025-11-25", "active", P("s-1", "ping")],
        ["http.raw.client_response", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 77, result: {} }],
        ["http.raw.client_error_response", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 77, error: { code: -1, message: "x" } }],
        ["http.raw.params_scalar", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 5, method: "ping", params: 5 }],
        ["http.raw.method_not_string", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 5, method: 5 }],
        ["http.raw.tools_list_before_initialized", "default", "2025-11-25", "active", P(4, "tools/list", {}), false],
        ["http.raw.batch_mixed", "default", "2025-03-26", "active", [P(2, "ping"), { jsonrpc: "2.0", method: "notifications/unknown" }, 5, P(1.5, "ping"), { jsonrpc: "2.0", id: 3, result: {} }]],
        ["http.raw.batch_all_notifications", "default", "2025-03-26", "active", [{ jsonrpc: "2.0", method: "notifications/unknown" }, { jsonrpc: "2.0", method: "notifications/cancelled", params: { requestId: 1 } }]],
        ["http.raw.batch_empty", "default", "2025-03-26", "active", []],
        ["http.raw.batch_one", "default", "2025-03-26", "active", [P(2, "ping")]],
        ["http.raw.batch_with_initialize", "default", "2025-03-26", "active", [P(2, "initialize")]],
        ["http.raw.batch_invalid_items", "default", "2025-03-26", "active", [5, P(6, "ping"), { foo: 1 }, null]],
        ["http.raw.batch_invalid_items_only", "default", "2025-03-26", "active", [5, null]],
        ["http.raw.batch_invalid_object_fractional_id", "default", "2025-03-26", "active", [{ jsonrpc: "2.0", id: 1.5 }, P(6, "ping")]],
        ["http.raw.batch_responses_only", "default", "2025-03-26", "active", [{ jsonrpc: "2.0", id: 3, result: {} }, { jsonrpc: "2.0", id: 4, error: { code: -1, message: "x" } }]],
        ["http.raw.batch_tools", "default", "2025-03-26", "active", [P(7, "tools/list", {}), P(8, "nope"), P("s", "tools/call", { name: "add", arguments: { a: 2, b: 3 } }), P(1.5, "resources/read", { uri: "memo://greeting" })]],
        ["http.raw.batch_duplicate_ids", "default", "2025-03-26", "active", [P(9, "ping"), P(9, "ping")]],
        ["http.raw.batch_nested", "default", "2025-03-26", "active", [[P(9, "ping")]]],
        ["http.raw.batch_bad_params", "default", "2025-03-26", "active", [{ jsonrpc: "2.0", id: 3, method: "ping", params: 5 }, P(4, "ping")]],
        ["http.raw.batch_null_id", "default", "2025-03-26", "active", [P(null, "ping")]],
        ["http.raw.batch_no_session", "default", "2025-03-26", "none", [P(2, "ping")]],
        ["http.raw.batch_unknown_session", "default", "2025-03-26", "unknown", [P(2, "ping")]],
        ["http.raw.batch_on_2025_11_25", "default", "2025-11-25", "active", [P(2, "ping")]],
        ["http.raw.batch_on_2024_11_05", "default", "2024-11-05", "active", [P(2, "ping")]],
        ["http.raw.batch_on_2025_06_18", "default", "2025-06-18", "active", [P(2, "ping")]],
        ["http.raw.batch_initialize_request", "default", "2025-03-26", "none", [{ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "c", version: "1" } } }]],
        // features profile: visibility, tool sources, skills
        ["http.features.init", "features", "2025-11-25", "none", P(1, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "c", version: "1" } })],
        ["http.features.tools_list", "features", "2025-11-25", "active", P(2, "tools/list", {})],
        ["http.features.call_hidden", "features", "2025-11-25", "active", P(3, "tools/call", { name: "hidden", arguments: {} })],
        ["http.features.call_plain", "features", "2025-11-25", "active", P(3, "tools/call", { name: "plain", arguments: {} })],
        ["http.features.call_source", "features", "2025-11-25", "active", P(4, "tools/call", { name: "dyn_src", arguments: { x: 1 } })],
        ["http.features.call_source_missing", "features", "2025-11-25", "active", P(5, "tools/call", { name: "dyn_none", arguments: {} })],
        ["http.features.call_unknown", "features", "2025-11-25", "active", P(6, "tools/call", { name: "other", arguments: {} })],
        ["http.features.resources_list", "features", "2025-11-25", "active", P(7, "resources/list", {})],
        ["http.features.skills_list", "features", "2025-11-25", "active", P(8, "skills/list", {})],
        ["http.features.skills_get", "features", "2025-11-25", "active", P(9, "skills/get", { uri: "skill://billing/refunds/SKILL.md" })],
        ["http.features.skills_get_missing", "features", "2025-11-25", "active", P(10, "skills/get", { uri: "skill://nope/SKILL.md" })],
        ["http.features.skills_get_no_params", "features", "2025-11-25", "active", P(11, "skills/get")],
        ["http.features.skill_file_text", "features", "2025-11-25", "active", P(12, "resources/read", { uri: "skill://billing/refunds/references/policy.md" })],
        ["http.features.skill_file_blob", "features", "2025-11-25", "active", P(13, "resources/read", { uri: "skill://billing/refunds/img/logo.png" })],
        ["http.features.skill_md", "features", "2025-11-25", "active", P(14, "resources/read", { uri: "skill://billing/refunds/SKILL.md" })],
        ["http.features.directory_root", "features", "2025-11-25", "active", P(15, "resources/directory/read", { uri: "skill://billing/refunds/" })],
        ["http.features.directory_missing", "features", "2025-11-25", "active", P(16, "resources/directory/read", { uri: "skill://nope/" })],
        ["http.features.skills_list_default_server", "default", "2025-11-25", "active", P(17, "skills/list", {})],
        ["http.features.directory_default_server", "default", "2025-11-25", "active", P(18, "resources/directory/read", { uri: "skill://x/" })],
        // JSON-RPC 2.0 envelope, id, notification, batch & capabilities negotiation edges
        ["http.raw.empty_body", "default", "2025-11-25", "active", ""],
        ["http.raw.whitespace_body", "default", "2025-11-25", "active", "   \n\t  "],
        ["http.raw.scalar_number", "default", "2025-11-25", "active", "42"],
        ["http.raw.scalar_string", "default", "2025-11-25", "active", "\"hello\""],
        ["http.raw.scalar_bool", "default", "2025-11-25", "active", "true"],
        ["http.raw.scalar_null", "default", "2025-11-25", "active", "null"],
        ["http.raw.empty_object", "default", "2025-11-25", "active", "{}"],
        ["http.raw.missing_method", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 2 })],
        ["http.raw.empty_method", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 2, method: "" })],
        ["http.raw.jsonrpc_missing", "default", "2025-11-25", "active", J({ id: 2, method: "ping" })],
        ["http.raw.jsonrpc_wrong_version", "default", "2025-11-25", "active", J({ jsonrpc: "1.0", id: 2, method: "ping" })],
        ["http.raw.jsonrpc_number", "default", "2025-11-25", "active", J({ jsonrpc: 2, id: 2, method: "ping" })],
        ["http.raw.zero_id", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 0, method: "ping" })],
        ["http.raw.negative_int_id", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: -1, method: "ping" })],
        ["http.raw.empty_string_id", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: "", method: "ping" })],
        ["http.raw.notification_unknown", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", method: "notifications/custom" })],
        ["http.raw.notification_cancelled", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", method: "notifications/cancelled", params: { requestId: 999, reason: "user" } })],
        ["http.raw.notification_roots_list_changed", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", method: "notifications/roots/list_changed" })],
        ["http.raw.notification_ping_no_id", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", method: "ping" })],
        ["http.raw.notification_tools_list_no_id", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", method: "tools/list" })],
        ["http.raw.params_null", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 2, method: "ping", params: null })],
        ["http.raw.tools_list_params_null", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 2, method: "tools/list", params: null })],
        ["http.raw.tools_call_params_null", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 2, method: "tools/call", params: null })],
        ["http.raw.params_array", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 2, method: "ping", params: [] })],
        ["http.raw.params_empty_object", "default", "2025-11-25", "active", J({ jsonrpc: "2.0", id: 2, method: "ping", params: {} })],
        ["http.raw.batch_string_and_int_ids", "default", "2025-03-26", "active", J([P("s1", "ping"), P(0, "ping"), P(-5, "ping")])],
        ["http.raw.batch_with_errors_and_ok", "default", "2025-03-26", "active", J([P(1, "ping"), P(2, "no/such"), P(3, "tools/call", { name: "nope", arguments: {} })])],
        ["http.raw.batch_responses_and_notif", "default", "2025-03-26", "active", J([{ jsonrpc: "2.0", id: 9, result: {} }, { jsonrpc: "2.0", method: "notifications/initialized" }])],
        ["http.raw.batch_prompts_and_resources", "default", "2025-03-26", "active", J([P(1, "prompts/list"), P(2, "resources/list"), P(3, "completion/complete", { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "A" } })])],
        ["http.raw.reinitialize_over_http", "default", "2025-11-25", "active", P(2, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "c", version: "1" } })],
        ["http.raw.reinitialize_older_version", "default", "2025-11-25", "active", P(2, "initialize", { protocolVersion: "2024-11-05", capabilities: {}, clientInfo: { name: "c", version: "1" } })],
        ["http.raw.init_capabilities_default", "default", "2025-11-25", "none", P(1, "initialize", { protocolVersion: "2025-11-25", capabilities: { roots: { listChanged: true }, sampling: {}, elicitation: {} }, clientInfo: { name: "c", version: "1" } })],
        ["http.raw.init_missing_client_info", "default", "2025-11-25", "none", P(1, "initialize", { protocolVersion: "2025-11-25", capabilities: {} })],
        ["http.raw.init_missing_capabilities", "default", "2025-11-25", "none", P(1, "initialize", { protocolVersion: "2025-11-25", clientInfo: { name: "c", version: "1" } })],
        ["http.raw.init_missing_protocol_version", "default", "2025-11-25", "none", P(1, "initialize", { capabilities: {}, clientInfo: { name: "c", version: "1" } })],
        ["http.raw.init_non_string_protocol_version", "default", "2025-11-25", "none", P(1, "initialize", { protocolVersion: 123, capabilities: {}, clientInfo: { name: "c", version: "1" } })],
      ]
      for (const [id, profile, version, session, body, initialized] of rawCases) {
        const init = initialized ?? true
        const out = await runRaw(profile, version, session, body, init)
        add(id, "http_raw", { profile, version, session, body: typeof body === "string" ? body : J(body), initialized: init }, out)
      }
    }

    // ------------------------------------------------------------------
    // 7. McpClient SSE framing edge cases
    // ------------------------------------------------------------------
    {
      const sseClientLayer = (makeSseBody) => {
        const fakeHttp = Layer.succeed(HttpClient.HttpClient, HttpClient.make((req) =>
          Effect.promise(async () => {
            if (req.method === "DELETE") {
              return HttpClientResponse.fromWeb(req, new Response(null, { status: 204 }))
            }
            const raw = req.body._tag === "Uint8Array" ? new TextDecoder().decode(req.body.body) : ""
            const msg = raw ? JSON.parse(raw) : null
            if (msg && msg.method === "notifications/initialized") {
              return HttpClientResponse.fromWeb(req, new Response(null, { status: 202 }))
            }
            if (msg && msg.method === "initialize") {
              const body = makeSseBody(msg.id, {
                protocolVersion: "2025-11-25",
                capabilities: { tools: {} },
                serverInfo: { name: "sse-server", version: "1.0.0" },
              }, "initialize")
              return HttpClientResponse.fromWeb(req, new Response(body, {
                status: 200,
                headers: { "content-type": "text/event-stream", "mcp-session-id": "sse-sess-1" },
              }))
            }
            if (msg && msg.method === "tools/list") {
              const body = makeSseBody(msg.id, {
                tools: [{ name: "ping_tool", inputSchema: { type: "object", properties: {} } }],
              }, "tools/list")
              return HttpClientResponse.fromWeb(req, new Response(body, {
                status: 200,
                headers: { "content-type": "text/event-stream" },
              }))
            }
            return HttpClientResponse.fromWeb(req, new Response("{}", { status: 200, headers: { "content-type": "application/json" } }))
          })
        ))
        return McpClient.layerHttp({
          name: "sse-client",
          version: "1.0.0",
          url: "http://sse.test/mcp",
          protocol: McpProtocol.v2025_11_25,
        }).pipe(Layer.provide(fakeHttp), Layer.provide(quietLogger))
      }
      const R = (id, result) => JSON.stringify({ jsonrpc: "2.0", id, result })
      const modes = {
        crlf: (id, result) => "event: message\r\ndata: " + R(id, result) + "\r\n\r\n",
        cr_only: (id, result) => "data: " + R(id, result) + "\r\r",
        multiline_data: (id, result) => { const s = R(id, result); const i = s.indexOf(",") + 1; return "data: " + s.slice(0, i) + "\ndata: " + s.slice(i) + "\n\n" },
        no_space_after_colon: (id, result) => "data:" + R(id, result) + "\n\n",
        no_trailing_blank_line: (id, result) => "data: " + R(id, result),
        bom: (id, result) => "\ufeffdata: " + R(id, result) + "\n\n",
        id_and_retry_fields: (id, result) => "id: 42\nretry: 5\ndata: " + R(id, result) + "\n\n",
        other_event_type: (id, result) => "event: endpoint\ndata: " + R(id, result) + "\n\n",
        empty_data_then_response: (id, result) => "data:\n\ndata: " + R(id, result) + "\n\n",
        comments_only_then_response: (id, result) => ": a\n:\n\ndata: " + R(id, result) + "\n\n",
        unknown_fields: (id, result) => "foo: bar\ndata: " + R(id, result) + "\n\n",
        notification_before: (id, result) => "data: " + JSON.stringify({ jsonrpc: "2.0", method: "notifications/progress", params: { progressToken: 1, progress: 1 } }) + "\n\ndata: " + R(id, result) + "\n\n",
        request_before: (id, result) => "data: " + JSON.stringify({ jsonrpc: "2.0", id: "srv-1", method: "ping" }) + "\n\ndata: " + R(id, result) + "\n\n",
        other_id_before: (id, result) => "data: " + R(typeof id === "number" ? id + 1000 : id + "x", {}) + "\n\ndata: " + R(id, result) + "\n\n",
        error_response: (id) => "data: " + JSON.stringify({ jsonrpc: "2.0", id, error: { code: -32603, message: "Internal error" } }) + "\n\n",
        null_id_error_before: (id, result) => "data: " + JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } }) + "\n\ndata: " + R(id, result) + "\n\n",
        ends_without_response: () => ": keepalive\n\n",
        empty_body: () => "",
        malformed_json: () => "data: {not json\n\n",
        malformed_then_response: (id, result) => "data: {not json\n\ndata: " + R(id, result) + "\n\n",
        invalid_message: () => "data: " + JSON.stringify({ jsonrpc: "2.0", foo: 1 }) + "\n\n",
        data_after_response: (id, result) => "data: " + R(id, result) + "\n\ndata: " + R(id, { tools: [] }) + "\n\n",
        multiple_leading_spaces: (id, result) => "data:  " + R(id, result) + "\n\n",
        colon_in_comment: (id, result) => ":comment:with:colons\n\ndata: " + R(id, result) + "\n\n",
        multiple_blank_lines: (id, result) => "\n\n\ndata: " + R(id, result) + "\n\n\n",
        field_without_colon: (id, result) => "event\ndata: " + R(id, result) + "\n\n",
        utf8_comment_and_data: (id, result) => ": 你好 🚀\n\ndata: " + R(id, result) + "\n\n",
        two_notifications_before: (id, result) =>
          "data: " + JSON.stringify({ jsonrpc: "2.0", method: "notifications/tools/list_changed" }) +
          "\n\ndata: " + JSON.stringify({ jsonrpc: "2.0", method: "notifications/resources/list_changed" }) +
          "\n\ndata: " + R(id, result) + "\n\n",
        retry_non_numeric: (id, result) => "retry: abc\ndata: " + R(id, result) + "\n\n",
        event_message_explicit: (id, result) => "event: message\ndata: " + R(id, result) + "\n\n",

      mixed_crlf_lf: (id, result) => "event: message\r\ndata: " + R(id, result) + "\n\n",
      tab_after_colon: (id, result) => "data:\t" + R(id, result) + "\n\n",
      uppercase_data_field: (id, result) => "Data: " + R(id, result) + "\n\n",
      empty_event_field: (id, result) => "event:\ndata: " + R(id, result) + "\n\n",
      id_field_only: (id, result) => "id: abc\ndata: " + R(id, result) + "\n\n",
      retry_field_only: (id, result) => "retry: 2500\ndata: " + R(id, result) + "\n\n",
      leading_space_before_field: (id, result) => " data: " + R(id, result) + "\n\n",
      trailing_spaces_after_data: (id, result) => "data: " + R(id, result) + "   \n\n",
      three_data_lines: (id, result) => { const s = R(id, result); const a = Math.floor(s.length / 3); const b = Math.floor((2 * s.length) / 3); return "data: " + s.slice(0, a) + "\ndata: " + s.slice(a, b) + "\ndata: " + s.slice(b) + "\n\n" },
      crlf_multiline_data: (id, result) => { const s = R(id, result); const i = s.indexOf(",") + 1; return "data: " + s.slice(0, i) + "\r\ndata: " + s.slice(i) + "\r\n\r\n" },
      lf_then_cr_blank: (id, result) => "data: " + R(id, result) + "\n\r\n",
      json_array_data: () => "data: [1,2]\n\n",
      jsonrpc_1_0_response: (id, result) => "data: " + JSON.stringify({ jsonrpc: "1.0", id, result }) + "\n\n",
      result_and_error: (id, result) => "data: " + JSON.stringify({ jsonrpc: "2.0", id, result, error: { code: -32603, message: "both" } }) + "\n\n",
      comment_without_space: (id, result) => ":keepalive\ndata: " + R(id, result) + "\n\n",
      whitespace_only_body: () => "\n\n  \n",
      comment_only_body: () => ": keepalive\n\n",
      data_null: () => "data: null\n\n",
      data_scalar_string: () => 'data: "hello"\n\n',
      batch_array_response: (id, result) => "data: " + JSON.stringify([{ jsonrpc: "2.0", id, result }]) + "\n\n",
      crlf_no_trailing_blank: (id, result) => "data: " + R(id, result) + "\r\n",
      logging_notification_before: (id, result) => "data: " + JSON.stringify({ jsonrpc: "2.0", method: "notifications/message", params: { level: "info", data: "log" } }) + "\n\ndata: " + R(id, result) + "\n\n",
      string_id_mismatch_before: (id, result) => "data: " + R(String(id) + "-other", {}) + "\n\ndata: " + R(id, result) + "\n\n",
      error_after_response: (id, result) => "data: " + R(id, result) + "\n\ndata: " + JSON.stringify({ jsonrpc: "2.0", id, error: { code: -1, message: "late" } }) + "\n\n",
      data_with_json_whitespace: (id, result) => "data:   " + JSON.stringify({ jsonrpc: "2.0", id, result }, null, 0).replace(/,/g, ", ") + "\n\n",
      event_message_crlf: (id, result) => "event: message\r\nid: 1\r\ndata: " + R(id, result) + "\r\n\r\n",
      bom_then_comment: (id, result) => "\ufeff: bom comment\n\ndata: " + R(id, result) + "\n\n",
      empty_data_lines_between: (id, result) => { const s = R(id, result); const i = s.indexOf(",") + 1; return "data: " + s.slice(0, i) + "\ndata:\ndata: " + s.slice(i) + "\n\n" },
      }
      for (const [mode, make] of Object.entries(modes)) {
        const out = await Effect.runPromise(
          Effect.gen(function* () {
            const client = yield* McpClient.McpClient
            const tools = yield* client.listTools()
            return { ok: true, serverName: client.serverInfo?.name ?? null, toolNames: tools.map((t) => t.name) }
          }).pipe(
            Effect.provide(sseClientLayer(make)),
            Effect.catch((e) => Effect.succeed({ ok: false, reasonTag: e.reason?._tag ?? e._tag ?? null })),
            Effect.catchCause((c) => Effect.succeed({ ok: false, reasonTag: "defect" })),
          )
        )
        add("client.sse." + mode, "client_sse", { mode }, out)
      }
    }


    // ------------------------------------------------------------------
    // 8. Wave 26 expansion: admission / session header edges, JSON-RPC
    //    method edges, stdio sequences, raw HTTP bodies, SSE framing
    // ------------------------------------------------------------------
    {
      const { handler, dispose } = HttpRouter.toWebHandler(buildServerLayer())
      const send = async (method, headers, body) => {
        const res = await handler(new Request("http://mcp.test/mcp", { method, headers, body: body ?? undefined }))
        const text = await res.text()
        return {
          status: res.status,
          contentType: res.headers.get("content-type"),
          hasSessionId: res.headers.get("mcp-session-id") !== null,
          sessionId: res.headers.get("mcp-session-id"),
          allow: res.headers.get("allow"),
          body: normalizeRpcBody(text),
        }
      }
      const initBody = (version) => JSON.stringify({
        jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: version, capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } },
      })
      const ok = { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" }
      const ping = JSON.stringify({ jsonrpc: "2.0", id: 9, method: "ping", params: {} })
      const steps = [
        ["http.admission.method_patch", "PATCH", { "origin": "http://allowed.test" }, null, false],
        ["http.admission.method_head", "HEAD", { "origin": "http://allowed.test" }, null, false],
        ["http.admission.method_options", "OPTIONS", { "origin": "http://allowed.test" }, null, false],
        ["http.admission.content_type_uppercase", "POST", { ...ok, "content-type": "Application/JSON" }, initBody("2025-11-25"), false],
        ["http.admission.content_type_missing", "POST", { "accept": "application/json, text/event-stream", "origin": "http://allowed.test" }, initBody("2025-11-25"), false],
        ["http.admission.accept_missing", "POST", { "content-type": "application/json", "origin": "http://allowed.test" }, initBody("2025-11-25"), false],
        ["http.admission.accept_with_quality", "POST", { ...ok, "accept": "application/json;q=0.9, text/event-stream;q=0.8" }, initBody("2025-11-25"), false],
        ["http.admission.accept_uppercase", "POST", { ...ok, "accept": "APPLICATION/JSON, TEXT/EVENT-STREAM" }, initBody("2025-11-25"), false],
        ["http.admission.accept_json_wildcard_subtype", "POST", { ...ok, "accept": "application/*" }, initBody("2025-11-25"), false],
        ["http.admission.origin_uppercase_host", "POST", { ...ok, "origin": "http://ALLOWED.test" }, initBody("2025-11-25"), false],
        ["http.admission.origin_with_port", "POST", { ...ok, "origin": "http://allowed.test:80" }, initBody("2025-11-25"), false],
        ["http.admission.origin_null", "POST", { ...ok, "origin": "null" }, initBody("2025-11-25"), false],
        ["http.admission.origin_trailing_slash", "POST", { ...ok, "origin": "http://allowed.test/" }, initBody("2025-11-25"), false],
        ["http.admission.empty_body", "POST", ok, "", false],
        ["http.admission.whitespace_body", "POST", ok, "  \n ", false],
        ["http.admission.batch_initialize", "POST", ok, JSON.stringify([{ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "c", version: "1" } } }]), false],
        ["http.admission.init_missing_params", "POST", ok, JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize" }), false],
        ["http.admission.initialized_notification_without_session", "POST", ok, JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }), false],
        ["http.admission.get_with_session", "GET", { "accept": "text/event-stream", "origin": "http://allowed.test", "mcp-protocol-version": "2025-11-25" }, null, true],
        ["http.admission.get_session_wrong_accept", "GET", { "accept": "application/json", "origin": "http://allowed.test" }, null, true],
        ["http.admission.delete_with_session", "DELETE", { "origin": "http://allowed.test" }, null, true],
        ["http.admission.post_session_evil_origin", "POST", { ...ok, "origin": "http://evil.test" }, ping, true],
        ["http.admission.post_session_wrong_content_type", "POST", { ...ok, "content-type": "text/plain" }, ping, true],
        ["http.admission.post_session_wrong_accept", "POST", { ...ok, "accept": "text/html" }, ping, true],
        ["http.session.protocol_version_older_supported", "POST", { ...ok, "mcp-protocol-version": "2024-11-05" }, ping, true],
        ["http.session.protocol_version_2025_06_18_mismatch", "POST", { ...ok, "mcp-protocol-version": "2025-06-18" }, ping, true],
        ["http.session.protocol_version_empty", "POST", { ...ok, "mcp-protocol-version": "" }, ping, true],
        ["http.session.empty_session_id", "POST", { ...ok, "mcp-session-id": "" }, ping, false],
      ]
      for (const [id, method, headers, body, useSession] of steps) {
        const h = { ...headers }
        if (useSession) {
          const initRes = await send("POST", ok, initBody("2025-11-25"))
          h["mcp-session-id"] = initRes.sessionId
        }
        const res = await send(method, h, body)
        add(id, "http_step", {
          allowSessionTermination: true,
          method,
          headers,
          body,
          useSession,
        }, {
          status: res.status,
          contentType: res.contentType,
          hasSessionId: res.hasSessionId,
          allow: res.allow,
          errorCode: res.body?.error?.code ?? null,
        })
      }
      await dispose()
    }

    {
      const { handler, dispose } = HttpRouter.toWebHandler(buildServerLayer())
      const post = async (headers, payload) => {
        const res = await handler(new Request("http://mcp.test/mcp", { method: "POST", headers, body: JSON.stringify(payload) }))
        const text = await res.text()
        return { status: res.status, sessionId: res.headers.get("mcp-session-id"), body: normalizeRpcBody(text) }
      }
      const initRes = await post({
        "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test",
      }, { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } } })
      const sessHeaders = {
        "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test",
        "mcp-session-id": initRes.sessionId, "mcp-protocol-version": "2025-11-25",
      }
      await post(sessHeaders, { jsonrpc: "2.0", method: "notifications/initialized" })
      const notifs = [
        ["rpc.notification.initialized_again", "notifications/initialized", {}],
        ["rpc.notification.cancelled", "notifications/cancelled", { requestId: 1, reason: "stop" }],
        ["rpc.notification.progress", "notifications/progress", { progressToken: "t", progress: 1 }],
        ["rpc.notification.roots_list_changed", "notifications/roots/list_changed", {}],
        ["rpc.notification.unknown", "notifications/oracle/unknown", {}],
      ]
      for (const [id, method, params] of notifs) {
        const r = await post(sessHeaders, { jsonrpc: "2.0", method, params })
        add(id, "http_rpc", { method, notification: true, params }, { status: r.status, body: r.body })
      }
      const rpcCases = [
        { id: "rpc.logging.set_level_notice", method: "logging/setLevel", params: { level: "notice" } },
        { id: "rpc.logging.set_level_alert", method: "logging/setLevel", params: { level: "alert" } },
        { id: "rpc.logging.set_level_critical", method: "logging/setLevel", params: { level: "critical" } },
        { id: "rpc.logging.set_level_info", method: "logging/setLevel", params: { level: "info" } },
        { id: "rpc.logging.set_level_error", method: "logging/setLevel", params: { level: "error" } },
        { id: "rpc.logging.set_level_uppercase", method: "logging/setLevel", params: { level: "DEBUG" } },
        { id: "rpc.logging.set_level_number", method: "logging/setLevel", params: { level: 3 } },
        { id: "rpc.logging.set_level_null", method: "logging/setLevel", params: { level: null } },
        { id: "rpc.ping.with_meta", method: "ping", params: { _meta: { progressToken: 7 } } },
        { id: "rpc.ping.extra_param", method: "ping", params: { extra: true } },
        { id: "rpc.tools.list.empty_cursor", method: "tools/list", params: { cursor: "" }, summarize: "tools_list" },
        { id: "rpc.tools.list.null_cursor", method: "tools/list", params: { cursor: null }, summarize: "tools_list" },
        { id: "rpc.tools.list.numeric_cursor", method: "tools/list", params: { cursor: 5 }, summarize: "tools_list" },
        { id: "rpc.resources.list.with_cursor", method: "resources/list", params: { cursor: "next" }, summarize: "resources_list" },
        { id: "rpc.prompts.list.with_cursor", method: "prompts/list", params: { cursor: "next" }, summarize: "prompts_list" },
        { id: "rpc.resources.templates.list.with_cursor", method: "resources/templates/list", params: { cursor: "c" }, summarize: "templates_list" },
        { id: "rpc.tools.call.echo_missing_text", method: "tools/call", params: { name: "echo", arguments: {} }, summarize: "tool_error" },
        { id: "rpc.tools.call.echo_number_text", method: "tools/call", params: { name: "echo", arguments: { text: 5 } }, summarize: "tool_error" },
        { id: "rpc.tools.call.fail_empty_msg", method: "tools/call", params: { name: "fail_tool", arguments: { msg: "" } } },
        { id: "rpc.tools.call.add_missing_b", method: "tools/call", params: { name: "add", arguments: { a: 1 } }, summarize: "tool_error" },
        { id: "rpc.tools.call.name_empty", method: "tools/call", params: { name: "", arguments: {} } },
        { id: "rpc.tools.call.with_meta", method: "tools/call", params: { name: "add", arguments: { a: 20, b: 22 }, _meta: { progressToken: "p1" } } },
        { id: "rpc.resources.read.template_unicode", method: "resources/read", params: { uri: "memo://items/你好" } },
        { id: "rpc.resources.read.template_prefix_only", method: "resources/read", params: { uri: "memo://items" } },
        { id: "rpc.resources.subscribe.missing_uri", method: "resources/subscribe", params: {} },
        { id: "rpc.resources.subscribe.unknown", method: "resources/subscribe", params: { uri: "memo://unknown" } },
        { id: "rpc.prompts.get.unicode_arg", method: "prompts/get", params: { name: "greet", arguments: { name: "世界 🌍" } } },
        { id: "rpc.prompts.get.arguments_null", method: "prompts/get", params: { name: "greet", arguments: null } },
        { id: "rpc.prompts.get.name_number", method: "prompts/get", params: { name: 5 } },
        { id: "rpc.completion.prompt_full_match", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "Ada" } } },
        { id: "rpc.completion.prompt_lowercase_prefix", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "a" } } },
        { id: "rpc.completion.resource_prefix_2", method: "completion/complete", params: { ref: { type: "ref/resource", uri: "memo://items/{id}" }, argument: { name: "id", value: "2" } } },
        { id: "rpc.completion.missing_argument", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" } } },
        { id: "rpc.completion.missing_ref", method: "completion/complete", params: { argument: { name: "name", value: "A" } } },
        { id: "rpc.completion.argument_value_number", method: "completion/complete", params: { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: 1 } } },
        { id: "rpc.method_case_sensitive", method: "Ping", params: {} },
        { id: "rpc.method_tools_list_trailing_slash", method: "tools/list/", params: {} },
      ]
      let nextId = 200
      for (const rc of rpcCases) {
        const res = await post(sessHeaders, { jsonrpc: "2.0", id: nextId++, method: rc.method, params: rc.params })
        let out
        if (rc.summarize === "tools_list") {
          out = { status: res.status, tools: (res.body?.result?.tools ?? []).map((t) => ({ name: t.name, description: t.description ?? null })) }
        } else if (rc.summarize === "resources_list") {
          out = { status: res.status, resources: (res.body?.result?.resources ?? []).map((r) => ({ uri: r.uri, name: r.name, mimeType: r.mimeType ?? null })) }
        } else if (rc.summarize === "templates_list") {
          out = { status: res.status, templates: (res.body?.result?.resourceTemplates ?? []).map((r) => ({ uriTemplate: r.uriTemplate, name: r.name, mimeType: r.mimeType ?? null })) }
        } else if (rc.summarize === "prompts_list") {
          out = { status: res.status, prompts: (res.body?.result?.prompts ?? []).map((p) => ({ name: p.name, description: p.description ?? null, arguments: (p.arguments ?? []).map((a) => ({ name: a.name, required: a.required ?? false })) })) }
        } else if (rc.summarize === "tool_error") {
          const r = res.body?.result
          out = {
            status: res.status,
            isError: r?.isError ?? false,
            toolErrorKind: r?._meta?.["website.effect/toolError"]?.kind ?? null,
            hasText: Array.isArray(r?.content) && r.content.length > 0 && typeof r.content[0]?.text === "string" && r.content[0].text.length > 0,
          }
        } else if (res.body?.error) {
          out = { status: res.status, errorCode: res.body.error.code }
        } else {
          out = { status: res.status, result: res.body?.result ?? null }
        }
        add(rc.id, "http_rpc", { method: rc.method, params: rc.params, summarize: rc.summarize ?? null }, out)
      }
      await dispose()
    }

    {
      const Queue = await load("Queue")
      const Fiber = await load("Fiber")
      const Stream = await load("Stream")
      const Sink = await load("Sink")
      const Stdio = await load("Stdio")
      const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
      const J = JSON.stringify
      const INIT = (v = "2025-11-25", id = 1) => J({
        jsonrpc: "2.0", id, method: "initialize",
        params: { protocolVersion: v, capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } },
      })
      const INITED = J({ jsonrpc: "2.0", method: "notifications/initialized" })
      const REQ = (id, method, params) => J(params === undefined ? { jsonrpc: "2.0", id, method } : { jsonrpc: "2.0", id, method, params })
      const L = (line) => ({ line })
      const A = (action) => ({ action })
      const DynTool = Tool.make("dyn", { description: "dyn tool", success: Schema.String })
      const DynToolkit = Toolkit.make(DynTool)
      const RegTool = Tool.make("reg_tool", { success: Schema.String })
      const RegResTool = Tool.make("reg_resource", { success: Schema.String })
      const RegPromptTool = Tool.make("reg_prompt", { success: Schema.String })
      const RegToolkit = Toolkit.make(RegTool, RegResTool, RegPromptTool)
      async function runStdio(steps) {
        const chunks = []
        const queue = Effect.runSync(Queue.unbounded())
        let srv = null
        const regs = Layer.mergeAll(
          McpServer.toolkit(MyToolkit).pipe(Layer.provide(MyToolkitHandlers)),
          McpServer.resource({ uri: "memo://greeting", name: "greeting", description: "A greeting memo", mimeType: "text/plain", content: Effect.succeed("hello from resource") }),
          McpServer.resource({ uri: "memo://blob", name: "blob", description: "A binary memo", mimeType: "application/octet-stream", content: Effect.succeed(new Uint8Array([1, 2, 3, 4])) }),
          McpServer.resource(["memo://items/", ""], McpSchema.param("id", Schema.String))({
            name: "item", description: "Item by id", mimeType: "text/plain",
            completion: { id: (prefix) => Effect.succeed(["10", "11", "20"].filter((x) => x.startsWith(prefix))) },
            content: (_uri, id) => Effect.succeed("item:" + id),
          }),
          McpServer.prompt({
            name: "greet", description: "Greet someone", parameters: { name: Schema.String },
            completion: { name: (prefix) => Effect.succeed(["Alice", "Ada", "Bob"].filter((x) => x.startsWith(prefix))) },
            content: ({ name }) => Effect.succeed("Hello, " + name + "!"),
          }),
          McpServer.toolkit(RegToolkit).pipe(Layer.provide(RegToolkit.toLayer({
            reg_tool: () => Effect.gen(function* () {
              yield* McpServer.registerToolkit(DynToolkit).pipe(Effect.provide(DynToolkit.toLayer({ dyn: () => Effect.succeed("d") })))
              yield* Effect.sleep("20 millis")
              return "registered"
            }),
            reg_resource: () => Effect.gen(function* () {
              yield* McpServer.registerResource({ uri: "memo://fromtool", name: "fromtool", content: Effect.succeed("from tool") })
              yield* Effect.sleep("20 millis")
              return "registered"
            }),
            reg_prompt: () => Effect.gen(function* () {
              yield* McpServer.registerPrompt({ name: "fromtool", content: () => Effect.succeed("from tool prompt") })
              yield* Effect.sleep("20 millis")
              return "registered"
            }),
          }))),
          Layer.effectDiscard(Effect.map(McpServer.McpServer, (s) => { srv = s })),
        )
        const stdio = Stdio.make({
          args: Effect.succeed([]),
          stdin: Stream.fromQueue(queue),
          stdout: () => Sink.forEach((b) => Effect.sync(() => { chunks.push(typeof b === "string" ? b : new TextDecoder().decode(b)) })),
          stderr: () => Sink.drain,
        })
        const layer = regs.pipe(
          Layer.provideMerge(McpServer.layerStdio({ name: "oracle-mcp", version: "1.0.0", protocols: allProtocols })),
          Layer.provide(Layer.succeed(Stdio.Stdio, stdio)),
          Layer.provide(quietLogger),
        )
        const fiber = Effect.runFork(Layer.launch(layer).pipe(Effect.scoped))
        await sleep(150)
        const actions = {
          register_tool: () => Effect.runPromise(McpServer.registerToolkit(DynToolkit).pipe(
            Effect.provide(DynToolkit.toLayer({ dyn: () => Effect.succeed("d") })),
            Effect.provideService(McpServer.McpServer, srv))),
          register_resource: () => Effect.runPromise(McpServer.registerResource({ uri: "memo://dyn", name: "dynres", content: Effect.succeed("dyn content") }).pipe(
            Effect.provideService(McpServer.McpServer, srv))),
          register_prompt: () => Effect.runPromise(McpServer.registerPrompt({ name: "dynprompt", content: () => Effect.succeed("dyn prompt") }).pipe(
            Effect.provideService(McpServer.McpServer, srv))),
        }
        for (const level of ["debug", "info", "notice", "warning", "error", "critical", "alert", "emergency"]) {
          actions["log_" + level] = () => Effect.runPromise(srv.notifications["notifications/message"]({ level, data: level + " msg" }))
        }
        const lines = () => chunks.join("").split("\n").filter((l) => l.length > 0)
        const settle = async () => {
          const start = Date.now()
          let last = lines().length
          let changed = Date.now()
          while (Date.now() - start < 2000) {
            await sleep(15)
            const n = lines().length
            if (n !== last) { last = n; changed = Date.now() }
            if (Date.now() - start >= 150 && Date.now() - changed >= 60) return
          }
        }
        for (const s of steps) {
          if (s.line !== undefined) {
            await Effect.runPromise(Queue.offer(queue, new TextEncoder().encode(s.line + "\n")))
          } else {
            await actions[s.action]()
          }
          await settle()
        }
        await Effect.runPromise(Queue.end(queue))
        await Effect.runPromise(Fiber.join(fiber).pipe(Effect.timeout("2 seconds"), Effect.catchCause(() => Effect.void)))
        return lines().map((l) => {
          let m
          try { m = JSON.parse(l) } catch { return l }
          if (m && typeof m === "object" && m.result && typeof m.result === "object") {
            const r = m.result
            if (Array.isArray(r.tools)) r.tools = r.tools.map((t) => t.name)
            if (Array.isArray(r.resources)) r.resources = r.resources.map((t) => t.uri)
            if (Array.isArray(r.prompts)) r.prompts = r.prompts.map((t) => t.name)
            if (Array.isArray(r.resourceTemplates)) r.resourceTemplates = r.resourceTemplates.map((t) => t.uriTemplate)
          }
          return m
        })
      }
      const init = [L(INIT()), L(INITED)]
      const stdioCases = [
        ["stdio.w26.leading_whitespace", [...init, L("   " + REQ(2, "ping"))]],
        ["stdio.w26.trailing_whitespace", [...init, L(REQ(2, "ping") + "   \t")]],
        ["stdio.w26.large_integer_id", [...init, L('{"jsonrpc":"2.0","id":9007199254740993,"method":"ping"}')]],
        ["stdio.w26.exponent_id", [...init, L('{"jsonrpc":"2.0","id":1e3,"method":"ping"}')]],
        ["stdio.w26.empty_string_id", [...init, L(REQ("", "ping"))]],
        ["stdio.w26.unicode_string_id", [...init, L(REQ("标识-✓", "ping"))]],
        ["stdio.w26.boolean_id", [...init, L('{"jsonrpc":"2.0","id":false,"method":"ping"}')]],
        ["stdio.w26.array_id", [...init, L('{"jsonrpc":"2.0","id":[1],"method":"ping"}')]],
        ["stdio.w26.object_id", [...init, L('{"jsonrpc":"2.0","id":{"a":1},"method":"ping"}')]],
        ["stdio.w26.method_null", [...init, L('{"jsonrpc":"2.0","id":2,"method":null}')]],
        ["stdio.w26.method_number", [...init, L('{"jsonrpc":"2.0","id":2,"method":7}')]],
        ["stdio.w26.params_string", [...init, L('{"jsonrpc":"2.0","id":2,"method":"ping","params":"x"}')]],
        ["stdio.w26.extra_envelope_keys", [...init, L('{"jsonrpc":"2.0","id":2,"method":"ping","params":{},"extra":1}')]],
        ["stdio.w26.batch_two_requests", [...init, L(J([{ jsonrpc: "2.0", id: 2, method: "ping" }, { jsonrpc: "2.0", id: 3, method: "tools/list" }])), L(REQ(4, "ping"))]],
        ["stdio.w26.double_initialize_same_version", [L(INIT()), L(INITED), L(INIT("2025-11-25", 2)), L(REQ(3, "ping"))]],
        ["stdio.w26.initialize_notification", [L(J({ jsonrpc: "2.0", method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "c", version: "1" } } })), L(REQ(2, "ping"))]],
        ["stdio.w26.requests_before_initialized_notification", [L(INIT()), L(REQ(2, "tools/list")), L(INITED), L(REQ(3, "tools/list"))]],
        ["stdio.w26.version_2025_06_18", [L(INIT("2025-06-18")), L(INITED), L(REQ(2, "ping"))]],
        ["stdio.w26.version_2025_03_26_batch", [L(INIT("2025-03-26")), L(INITED), L(J([REQ(2, "ping")].map((s) => JSON.parse(s))))]],
        ["stdio.w26.future_version", [L(INIT("2099-01-01")), L(INITED), L(REQ(2, "ping"))]],
        ["stdio.w26.logging_notice_and_alert", [...init, L(REQ(2, "logging/setLevel", { level: "notice" })), A("log_debug"), A("log_notice"), A("log_warning"), L(REQ(3, "logging/setLevel", { level: "alert" })), A("log_error"), A("log_alert"), A("log_emergency"), L(REQ(4, "ping"))]],
        ["stdio.w26.logging_emergency_filters_all_but_emergency", [...init, L(REQ(2, "logging/setLevel", { level: "emergency" })), A("log_critical"), A("log_alert"), A("log_emergency"), L(REQ(3, "ping"))]],
        ["stdio.w26.logging_before_initialize", [A("log_error"), L(INIT()), L(INITED), L(REQ(2, "ping"))]],
        ["stdio.w26.register_twice", [...init, A("register_tool"), A("register_tool"), L(REQ(2, "tools/list")), A("register_resource"), A("register_resource"), L(REQ(3, "resources/list"))]],
        ["stdio.w26.register_prompt_twice", [...init, A("register_prompt"), A("register_prompt"), L(REQ(2, "prompts/list"))]],
        ["stdio.w26.resources_read_blob_and_text", [...init, L(REQ(2, "resources/read", { uri: "memo://blob" })), L(REQ(3, "resources/read", { uri: "memo://greeting" }))]],
        ["stdio.w26.tools_call_echo_unicode", [...init, L(REQ(2, "tools/call", { name: "echo", arguments: { text: "你好 🚀" } }))]],
        ["stdio.w26.tools_call_add", [...init, L(REQ(2, "tools/call", { name: "add", arguments: { a: 40, b: 2 } }))]],
        ["stdio.w26.prompts_list_and_resources_list", [...init, L(REQ(2, "prompts/list")), L(REQ(3, "resources/list")), L(REQ(4, "tools/list"))]],
        ["stdio.w26.logging_set_level_then_invalid", [...init, L(REQ(2, "logging/setLevel", { level: "warning" })), L(REQ(3, "logging/setLevel", { level: "nope" })), A("log_info"), A("log_error"), L(REQ(4, "ping"))]],
        ["stdio.w26.progress_notification", [...init, L(J({ jsonrpc: "2.0", method: "notifications/progress", params: { progressToken: 1, progress: 0.5 } })), L(REQ(2, "ping"))]],
        ["stdio.w26.roots_list_changed", [...init, L(J({ jsonrpc: "2.0", method: "notifications/roots/list_changed" })), L(REQ(2, "ping"))]],
        ["stdio.w26.completion_missing_fields", [...init, L(REQ(2, "completion/complete", { ref: { type: "ref/prompt", name: "greet" } })), L(REQ(3, "completion/complete", {}))]],
        ["stdio.w26.tools_call_missing_arguments_echo", [...init, L(REQ(2, "tools/call", { name: "echo" }))]],
        ["stdio.w26.subscribe_unsubscribe", [...init, L(REQ(2, "resources/subscribe", { uri: "memo://greeting" })), L(REQ(3, "resources/unsubscribe", { uri: "memo://greeting" }))]],
        ["stdio.w26.ping_with_string_id_unicode_params", [...init, L(REQ("p-✓", "tools/call", { name: "echo", arguments: { text: "é" } }))]],
      ]
      for (const [id, steps] of stdioCases) {
        const messages = await runStdio(steps)
        add(id, "stdio", { steps }, { messages })
      }
    }

    {
      const stripTags = (v) => {
        if (Array.isArray(v)) return v.map(stripTags)
        if (v && typeof v === "object") {
          const o = {}
          for (const [k, x] of Object.entries(v)) if (k !== "_tag") o[k] = stripTags(x)
          return o
        }
        return v
      }
      const J = JSON.stringify
      const baseHeaders = { "content-type": "application/json", "accept": "application/json, text/event-stream", "origin": "http://allowed.test" }
      const Cause = await load("Cause")
      const NoSuchElementError = Cause.NoSuchElementError
      function buildProfileLayer(profile) {
        if (profile === "features") {
          const empty = Tool.EmptyParams
          const mk = (name, extra = {}) => Tool.make(name, { parameters: empty, success: Schema.String, ...extra })
          const tk = Toolkit.make(mk("plain"), mk("ro"), mk("hidden"), mk("secret"))
          const handlers = tk.toLayer({
            plain: () => Effect.succeed("p"),
            ro: () => Effect.succeed("r"),
            hidden: () => Effect.succeed("h"),
            secret: () => Effect.succeed("s"),
          })
          const regs = Layer.mergeAll(
            McpServer.toolkit(tk).pipe(Layer.provide(handlers)),
            McpServer.visibility(({ target }) => Effect.succeed(target !== "hidden")).layerGlobal,
            McpServer.resource({ uri: "memo://a", name: "a", content: Effect.succeed("A") }),
            McpServer.skill({
              uri: "skill://billing/refunds/SKILL.md",
              files: {
                "SKILL.md": "---\nname: refunds\ndescription: Process refunds\n---\n\nBody\n",
                "references/policy.md": "Policy\n",
                "img/logo.png": new Uint8Array([137, 80, 78, 71]),
              },
            }),
            McpServer.toolSource({
              list: Effect.succeed([
                new McpSchema.Tool({ name: "dyn_src", inputSchema: { type: "object", properties: {} } }),
                new McpSchema.Tool({ name: "plain", inputSchema: { type: "object" } }),
              ]),
              call: (name, payload) => name === "dyn_src"
                ? Effect.succeed({ content: [{ type: "text", text: "src:" + JSON.stringify(payload) }] })
                : Effect.fail(new NoSuchElementError()),
              owns: (n) => n.startsWith("dyn_"),
            }),
          )
          return regs.pipe(
            Layer.provideMerge(McpServer.layerHttp({ name: "oracle-mcp", version: "1.0.0", path: "/mcp", protocols: allProtocols, allowedOrigins: ["http://allowed.test"] })),
            Layer.provide(quietLogger),
          )
        }
        return buildServerLayer()
      }
      async function runRaw(profile, version, session, body, initialized) {
        const { handler, dispose } = HttpRouter.toWebHandler(buildProfileLayer(profile))
        try {
          const post = async (h, b) => {
            const res = await handler(new Request("http://mcp.test/mcp", { method: "POST", headers: h, body: b }))
            const text = await res.text()
            return { status: res.status, contentType: res.headers.get("content-type"), sid: res.headers.get("mcp-session-id"), text }
          }
          const headers = { ...baseHeaders }
          if (session === "active") {
            const init = await post(headers, J({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: version, capabilities: {}, clientInfo: { name: "oracle-client", version: "1.0.0" } } }))
            headers["mcp-session-id"] = init.sid
            headers["mcp-protocol-version"] = version
            if (initialized) await post(headers, J({ jsonrpc: "2.0", method: "notifications/initialized" }))
          } else if (session === "unknown") {
            headers["mcp-session-id"] = "no-such-session"
          }
          const res = await post(headers, typeof body === "string" ? body : J(body))
          let parsed = null
          if (res.text.trim().length > 0) {
            try { parsed = stripTags(JSON.parse(res.text)) } catch { parsed = res.text }
          }
          return { status: res.status, contentType: res.contentType, body: parsed }
        } finally {
          await dispose()
        }
      }
      const P = (id, method, params) => params === undefined ? { jsonrpc: "2.0", id, method } : { jsonrpc: "2.0", id, method, params }
      const rawCases = [
        ["http.raw.w26.trailing_garbage", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":2,"method":"ping"} x'],
        ["http.raw.w26.truncated_json", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":2,'],
        ["http.raw.w26.leading_whitespace", "default", "2025-11-25", "active", '  \n{"jsonrpc":"2.0","id":2,"method":"ping"}'],
        ["http.raw.w26.bom_prefix", "default", "2025-11-25", "active", '\ufeff{"jsonrpc":"2.0","id":2,"method":"ping"}'],
        ["http.raw.w26.single_quoted", "default", "2025-11-25", "active", "{'jsonrpc':'2.0','id':2,'method':'ping'}"],
        ["http.raw.w26.trailing_comma", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":2,"method":"ping",}'],
        ["http.raw.w26.large_integer_id", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":9007199254740993,"method":"ping"}'],
        ["http.raw.w26.unicode_string_id", "default", "2025-11-25", "active", P("識別子-✓", "ping")],
        ["http.raw.w26.escaped_string_id", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":"a\\"b","method":"ping"}'],
        ["http.raw.w26.method_null", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 2, method: null }],
        ["http.raw.w26.method_array", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 2, method: ["ping"] }],
        ["http.raw.w26.params_string", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 2, method: "ping", params: "x" }],
        ["http.raw.w26.params_bool", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 2, method: "tools/list", params: true }],
        ["http.raw.w26.extra_keys", "default", "2025-11-25", "active", { jsonrpc: "2.0", id: 2, method: "ping", params: {}, extra: [1] }],
        ["http.raw.w26.jsonrpc_null", "default", "2025-11-25", "active", { jsonrpc: null, id: 2, method: "ping" }],
        ["http.raw.w26.jsonrpc_empty", "default", "2025-11-25", "active", { jsonrpc: "", id: 2, method: "ping" }],
        ["http.raw.w26.duplicate_keys", "default", "2025-11-25", "active", '{"jsonrpc":"2.0","id":2,"method":"ping","id":3}'],
        ["http.raw.w26.notification_initialized_again", "default", "2025-11-25", "active", { jsonrpc: "2.0", method: "notifications/initialized" }],
        ["http.raw.w26.notification_progress", "default", "2025-11-25", "active", { jsonrpc: "2.0", method: "notifications/progress", params: { progressToken: 1, progress: 2 } }],
        ["http.raw.w26.notification_before_initialized", "default", "2025-11-25", "active", { jsonrpc: "2.0", method: "notifications/cancelled", params: { requestId: 1 } }, false],
        ["http.raw.w26.ping_before_initialized", "default", "2025-11-25", "active", P(2, "ping"), false],
        ["http.raw.w26.initialize_without_session_2024", "default", "2024-11-05", "none", P(1, "initialize", { protocolVersion: "2024-11-05", capabilities: {}, clientInfo: { name: "c", version: "1" } })],
        ["http.raw.w26.initialize_client_info_missing_version", "default", "2025-11-25", "none", P(1, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "c" } })],
        ["http.raw.w26.initialize_capabilities_null", "default", "2025-11-25", "none", P(1, "initialize", { protocolVersion: "2025-11-25", capabilities: null, clientInfo: { name: "c", version: "1" } })],
        ["http.raw.w26.initialize_client_info_string", "default", "2025-11-25", "none", P(1, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: "c" })],
        ["http.raw.w26.batch_on_2025_03_26_with_notifications", "default", "2025-03-26", "active", [P(2, "ping"), { jsonrpc: "2.0", method: "notifications/initialized" }, P(3, "logging/setLevel", { level: "info" })]],
        ["http.raw.w26.batch_string_ids_unicode", "default", "2025-03-26", "active", [P("✓", "ping"), P("二", "tools/list", {})]],
        ["http.raw.w26.batch_invalid_jsonrpc_items", "default", "2025-03-26", "active", [{ jsonrpc: "1.0", id: 2, method: "ping" }, P(3, "ping")]],
        ["http.raw.w26.batch_nested_arrays_only", "default", "2025-03-26", "active", [[[]]]],
        ["http.raw.w26.batch_initialize_on_active", "default", "2025-03-26", "active", [P(2, "initialize", { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "c", version: "1" } }), P(3, "ping")]],
        ["http.raw.w26.batch_tool_errors", "default", "2025-03-26", "active", [P(2, "tools/call", { name: "fail_tool", arguments: { msg: "m" } }), P(3, "tools/call", { name: "echo", arguments: {} }), P(4, "prompts/get", { name: "greet", arguments: { name: "Bo" } })]],
        ["http.raw.w26.batch_before_initialized", "default", "2025-03-26", "active", [P(2, "ping"), P(3, "tools/list", {})], false],
        ["http.raw.w26.batch_on_2025_11_25_notifications_only", "default", "2025-11-25", "active", [{ jsonrpc: "2.0", method: "notifications/cancelled", params: { requestId: 2 } }]],
        ["http.raw.w26.resources_read_blob", "default", "2025-11-25", "active", P(2, "resources/read", { uri: "memo://blob" })],
        ["http.raw.w26.logging_set_level_notice", "default", "2025-11-25", "active", P(2, "logging/setLevel", { level: "notice" })],
        ["http.raw.w26.completion_prompt", "default", "2025-11-25", "active", P(2, "completion/complete", { ref: { type: "ref/prompt", name: "greet" }, argument: { name: "name", value: "B" } })],
        ["http.features.w26.call_ro", "features", "2025-11-25", "active", P(3, "tools/call", { name: "ro", arguments: {} })],
        ["http.features.w26.call_secret", "features", "2025-11-25", "active", P(3, "tools/call", { name: "secret", arguments: {} })],
        ["http.features.w26.call_hidden_listed_source_plain", "features", "2025-11-25", "active", P(4, "tools/call", { name: "plain", arguments: { unexpected: 1 } })],
        ["http.features.w26.skills_list_cursor", "features", "2025-11-25", "active", P(8, "skills/list", { cursor: "x" })],
        ["http.features.w26.skills_get_uri_number", "features", "2025-11-25", "active", P(9, "skills/get", { uri: 5 })],
        ["http.features.w26.skill_file_missing", "features", "2025-11-25", "active", P(12, "resources/read", { uri: "skill://billing/refunds/missing.md" })],
        ["http.features.w26.directory_references", "features", "2025-11-25", "active", P(15, "resources/directory/read", { uri: "skill://billing/refunds/references/" })],
        ["http.features.w26.directory_no_trailing_slash", "features", "2025-11-25", "active", P(15, "resources/directory/read", { uri: "skill://billing/refunds" })],
        ["http.features.w26.directory_no_params", "features", "2025-11-25", "active", P(15, "resources/directory/read")],
        ["http.features.w26.resources_read_a", "features", "2025-11-25", "active", P(7, "resources/read", { uri: "memo://a" })],
        ["http.features.w26.tools_list_2024", "features", "2024-11-05", "active", P(2, "tools/list", {})],
        ["http.features.w26.source_no_arguments", "features", "2025-11-25", "active", P(4, "tools/call", { name: "dyn_src" })],
      ]
      for (const [id, profile, version, session, body, initialized] of rawCases) {
        const init = initialized ?? true
        const out = await runRaw(profile, version, session, body, init)
        add(id, "http_raw", { profile, version, session, body: typeof body === "string" ? body : J(body), initialized: init }, out)
      }
    }

    return cases
  },
}

