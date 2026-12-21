// Mcp: Streamable HTTP server admission, session lifecycle, JSON-RPC methods
// (initialize, tools, resources, resource templates, prompts, completions,
// logging, ping, errors), end-to-end McpClient <-> McpServer over HTTP, and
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
      for (const ver of ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05", "1999-01-01"]) {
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
        { id: "rpc.method_not_found", method: "no/suchMethod", params: {} },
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

    return cases
  },
}

