// Differential oracle for Effect 4.2.0 AI SDK + live HTTP providers:
//   - @effect/ai-openai-compat (Chat Completions)
//   - @effect/ai-openai (Responses API)
//   - @effect/ai-anthropic (Messages API)
//   - LanguageModel.defaultCodecTransformer
//   - OpenAiStructuredOutput.toCodecOpenAI
//   - AnthropicStructuredOutput.toCodecAnthropic
//   - Prompt (concat, setSystem, prependSystem, appendSystem, fromResponseParts)
//   - Chat (empty, fromPrompt, exportJson, fromJson round-trip)
//   - AiError (reasonFromHttpStatus, buildErrorDescription)

import { existsSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"

function findEffectNodeModules() {
  const here = dirname(fileURLToPath(import.meta.url))
  const root = resolve(here, "..", "..", "..")
  const candidates = [
    process.env.EFFECT_DIR ? dirname(resolve(process.env.EFFECT_DIR)) : null,
    join(root, "..", "mbt-effect", "node_modules"),
    join(root, "node_modules"),
  ].filter(Boolean)
  for (const c of candidates) {
    if (existsSync(join(c, "@effect", "ai-openai", "dist", "OpenAiLanguageModel.js"))) {
      return c
    }
  }
  throw new Error("oracle ai: @effect/ai-* packages not found in node_modules")
}

export const suite = {
  name: "ai",
  pkg: "Ai",
  async cases({ load }) {
    const nm = findEffectNodeModules()
    const loadPkg = (subpath) => import(pathToFileURL(join(nm, subpath)).href)

    const Effect = await load("Effect")
    const Ref = await load("Ref")
    const Exit = await load("Exit")
    const Cause = await load("Cause")
    const Layer = await load("Layer")
    const Stream = await load("Stream")
    const Redacted = await load("Redacted")
    const Schema = await load("Schema")
    const HttpClient = await load("http/HttpClient")
    const HttpClientResponse = await load("http/HttpClientResponse")
    const LanguageModel = await load("ai/LanguageModel")
    const Prompt = await load("ai/Prompt")
    const Response = await load("ai/Response")
    const Chat = await load("ai/Chat")
    const Tool = await load("ai/Tool")
    const Toolkit = await load("ai/Toolkit")
    const AiError = await load("ai/AiError")
    const OpenAiSO = await load("ai/OpenAiStructuredOutput")
    const AnthropicSO = await load("ai/AnthropicStructuredOutput")
    const InternalSO = await load("ai/internal/structured-output")

    const OaiCompatClient = await loadPkg("@effect/ai-openai-compat/dist/OpenAiClient.js")
    const OaiCompatLM = await loadPkg("@effect/ai-openai-compat/dist/OpenAiLanguageModel.js")
    const OaiClient = await loadPkg("@effect/ai-openai/dist/OpenAiClient.js")
    const OaiLM = await loadPkg("@effect/ai-openai/dist/OpenAiLanguageModel.js")
    const AnthClient = await loadPkg("@effect/ai-anthropic/dist/AnthropicClient.js")
    const AnthLM = await loadPkg("@effect/ai-anthropic/dist/AnthropicLanguageModel.js")

    const cases = []
    const add = (id, op, input, out) => cases.push({ id, op, in: input, out })

    function makeFakeHttp(handler) {
      const captured = []
      const client = HttpClient.makeWith(
        Effect.fnUntraced(function*(requestEffect) {
          const req = yield* requestEffect
          let bodyText = null
          if (req.body && req.body._tag === "Uint8Array") {
            bodyText = new TextDecoder().decode(req.body.body)
          }
          const parsed = bodyText ? JSON.parse(bodyText) : null
          captured.push({
            method: req.method,
            url: req.url,
            headers: { ...req.headers },
            body: parsed,
          })
          const res = handler(req, parsed)
          if (res.sseChunks) {
            const enc = new TextEncoder()
            const stream = new ReadableStream({
              start(controller) {
                for (const c of res.sseChunks) controller.enqueue(enc.encode(c))
                controller.close()
              },
            })
            const webRes = new globalThis.Response(stream, {
              status: res.status ?? 200,
              headers: res.headers ?? { "content-type": "text/event-stream" },
            })
            return HttpClientResponse.fromWeb(req, webRes)
          }
          const webRes = new globalThis.Response(res.body, {
            status: res.status ?? 200,
            headers: res.headers ?? { "content-type": "application/json" },
          })
          return HttpClientResponse.fromWeb(req, webRes)
        }),
        Effect.succeed
      )
      return { client, captured }
    }

    function normalizeUsage(u) {
      if (!u) return null
      const out = {}
      const inp = {}
      if (u.inputTokens?.uncached !== undefined) inp.uncached = u.inputTokens.uncached
      if (u.inputTokens?.total !== undefined) inp.total = u.inputTokens.total
      if (u.inputTokens?.cacheRead !== undefined) inp.cacheRead = u.inputTokens.cacheRead
      if (u.inputTokens?.cacheWrite !== undefined) inp.cacheWrite = u.inputTokens.cacheWrite
      out.inputTokens = inp
      const outp = {}
      if (u.outputTokens?.total !== undefined) outp.total = u.outputTokens.total
      if (u.outputTokens?.text !== undefined) outp.text = u.outputTokens.text
      if (u.outputTokens?.reasoning !== undefined) outp.reasoning = u.outputTokens.reasoning
      out.outputTokens = outp
      return out
    }

    function normalizeReqBody(provider, body) {
      const clean = JSON.parse(JSON.stringify(body))
      if (provider === "anthropic") {
        if (Array.isArray(clean.system)) {
          clean.system = clean.system.map((b) => ({ type: b.type, text: b.text }))
        }
        if (Array.isArray(clean.messages)) {
          clean.messages = clean.messages.map((m) => ({
            role: m.role,
            content: Array.isArray(m.content)
              ? m.content.map((b) => {
                  const cp = { ...b }
                  if (cp.cache_control === null) delete cp.cache_control
                  if (cp.type === "tool_result" && cp.is_error === false) delete cp.is_error
                  return cp
                })
              : m.content,
          }))
        }
      }
      if (provider === "openai_compat" && clean.response_format?.json_schema) {
        delete clean.response_format.json_schema.description
      }
      if (provider === "openai_responses") {
        if (clean.text?.format) {
          delete clean.text.format.description
        }
        if (Array.isArray(clean.input)) {
          clean.input = clean.input.map((item) => {
            if (item.role === "assistant" && item.type === "message") {
              const txt = (item.content || []).map((c) => c.text || "").join("")
              return { role: "assistant", content: txt }
            }
            return item
          })
        }
      }
      return clean
    }

    function makeProviderLayer(provider, client, cfg = {}) {
      if (provider === "openai_compat") {
        return OaiCompatLM.layer({ model: cfg.model ?? "gpt-4o", config: cfg.lmConfig }).pipe(
          Layer.provide(OaiCompatClient.layer({ apiKey: Redacted.make("sk-test") })),
          Layer.provide(Layer.succeed(HttpClient.HttpClient, client))
        )
      }
      if (provider === "openai_responses") {
        return OaiLM.layer({ model: cfg.model ?? "gpt-4o", config: cfg.lmConfig }).pipe(
          Layer.provide(OaiClient.layer({ apiKey: Redacted.make("sk-test") })),
          Layer.provide(Layer.succeed(HttpClient.HttpClient, client))
        )
      }
      if (provider === "anthropic") {
        return AnthLM.layer({
          model: cfg.model ?? "claude-sonnet-4-5",
          config: { max_tokens: cfg.maxTokens ?? 4096, ...(cfg.lmConfig ?? {}) },
        }).pipe(
          Layer.provide(AnthClient.layer({ apiKey: Redacted.make("sk-ant-test") })),
          Layer.provide(Layer.succeed(HttpClient.HttpClient, client))
        )
      }
      throw new Error("unknown provider: " + provider)
    }

    const AddTool = Tool.make("add", {
      description: "Add two numbers",
      parameters: Schema.Struct({ a: Schema.Finite, b: Schema.Finite }),
      success: Schema.Finite,
    })
    const MyToolkit = Toolkit.make(AddTool)
    const MyToolkitHandlers = MyToolkit.toLayer({ add: ({ a, b }) => Effect.succeed(a + b) })

    const PersonSchema = Schema.Struct({
      name: Schema.String,
      age: Schema.Finite,
    })

    const multiPromptDesc = [
      { role: "system", content: "You are helpful." },
      { role: "user", content: [{ type: "text", text: "What is 2+3?" }] },
      {
        role: "assistant",
        content: [
          { type: "text", text: "Let me add." },
          { type: "tool-call", id: "call_1", name: "add", params: { a: 2, b: 3 }, providerExecuted: false },
        ],
      },
      {
        role: "tool",
        content: [
          { type: "tool-result", id: "call_1", name: "add", isFailure: false, result: 5 },
        ],
      },
    ]
    const multiPrompt = Prompt.make(multiPromptDesc)

    const cannedOk = (provider, text = "ok") => {
      if (provider === "openai_compat") {
        return {
          body: JSON.stringify({
            id: "chatcmpl-1",
            object: "chat.completion",
            created: 1700000000,
            model: "gpt-4o",
            choices: [{ index: 0, message: { role: "assistant", content: text }, finish_reason: "stop" }],
            usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 },
          }),
        }
      }
      if (provider === "openai_responses") {
        return {
          body: JSON.stringify({
            id: "resp_1",
            object: "response",
            created_at: 1700000000,
            status: "completed",
            model: "gpt-4o",
            output: [{
              type: "message",
              id: "msg_1",
              status: "completed",
              role: "assistant",
              content: [{ type: "output_text", text, annotations: [] }],
            }],
            usage: { input_tokens: 10, output_tokens: 5, total_tokens: 15 },
          }),
        }
      }
      return {
        body: JSON.stringify({
          id: "msg_1",
          type: "message",
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [{ type: "text", text }],
          stop_reason: "end_turn",
          stop_sequence: null,
          usage: { input_tokens: 10, output_tokens: 5 },
        }),
      }
    }

    // =========================================================================
    // 1. Provider Request Serialization (all 3 live Effect 4.2.0 providers)
    // =========================================================================
    for (const provider of ["openai_compat", "openai_responses", "anthropic"]) {
      const model = provider === "anthropic" ? "claude-sonnet-4-5" : "gpt-4o"

      // 1a. Simple generateText
      {
        const { client, captured } = makeFakeHttp(() => cannedOk(provider))
        const layer = makeProviderLayer(provider, client, { model })
        await Effect.runPromise(LanguageModel.generateText({ prompt: "Hello" }).pipe(Effect.provide(layer)))
        add(
          "req/" + provider + "/simple",
          "provider_req",
          { provider, model, kind: "generate_text", prompt: [{ role: "user", content: [{ type: "text", text: "Hello" }] }] },
          {
            method: captured[0].method,
            path: new URL(captured[0].url).pathname,
            body: normalizeReqBody(provider, captured[0].body),
          }
        )
      }

      // 1b. Multi-turn + temperature + max_tokens
      {
        const { client, captured } = makeFakeHttp(() => cannedOk(provider))
        const lmConfig = provider === "openai_responses"
          ? { temperature: 0.25, max_output_tokens: 256 }
          : { temperature: 0.25, max_tokens: 256 }
        const layer = makeProviderLayer(provider, client, { model, maxTokens: 256, lmConfig })
        await Effect.runPromise(LanguageModel.generateText({ prompt: multiPrompt }).pipe(Effect.provide(layer)))
        add(
          "req/" + provider + "/multi_turn",
          "provider_req",
          {
            provider,
            model,
            kind: "generate_text",
            temperature: 0.25,
            maxTokens: 256,
            prompt: multiPromptDesc,
          },
          {
            method: captured[0].method,
            path: new URL(captured[0].url).pathname,
            body: normalizeReqBody(provider, captured[0].body),
          }
        )
      }

      // 1c. Tools + all 4 toolChoice variants
      for (const tc of ["auto", "none", "required", { tool: "add" }]) {
        const tcLabel = typeof tc === "string" ? tc : "named_" + tc.tool
        const { client, captured } = makeFakeHttp(() => cannedOk(provider))
        const layer = makeProviderLayer(provider, client, { model })
        await Effect.runPromise(
          LanguageModel.generateText({
            prompt: "add 1 and 2",
            toolkit: MyToolkit,
            toolChoice: tc,
          }).pipe(Effect.provide(Layer.mergeAll(layer, MyToolkitHandlers)))
        )
        add(
          "req/" + provider + "/tool_choice_" + tcLabel,
          "provider_req",
          {
            provider,
            model,
            kind: "generate_text",
            prompt: [{ role: "user", content: [{ type: "text", text: "add 1 and 2" }] }],
            tools: [{
              name: "add",
              description: "Add two numbers",
              schema: {
                type: "object",
                properties: { a: { type: "number" }, b: { type: "number" } },
                required: ["a", "b"],
                additionalProperties: false,
              },
            }],
            toolChoice: tc,
          },
          {
            method: captured[0].method,
            path: new URL(captured[0].url).pathname,
            body: normalizeReqBody(provider, captured[0].body),
          }
        )
      }

      // 1d. generateObject request
      {
        const { client, captured } = makeFakeHttp(() => cannedOk(provider, JSON.stringify({ name: "Ada", age: 36 })))
        const layer = makeProviderLayer(provider, client, { model })
        await Effect.runPromise(
          LanguageModel.generateObject({
            prompt: "person",
            schema: PersonSchema,
            objectName: "Person",
          }).pipe(Effect.provide(layer))
        )
        add(
          "req/" + provider + "/generate_object",
          "provider_req",
          {
            provider,
            model,
            kind: "generate_object",
            prompt: [{ role: "user", content: [{ type: "text", text: "person" }] }],
            objectName: "Person",
            schema: {
              type: "object",
              properties: { name: { type: "string" }, age: { type: "number" } },
              required: ["name", "age"],
              additionalProperties: false,
            },
          },
          {
            method: captured[0].method,
            path: new URL(captured[0].url).pathname,
            body: normalizeReqBody(provider, captured[0].body),
          }
        )
      }

      // 1e. streamText request
      {
        const sseChunks = provider === "openai_compat"
          ? [
              'data: {"id":"s1","object":"chat.completion.chunk","created":1700000000,"model":"gpt-4o","choices":[{"index":0,"delta":{"role":"assistant","content":"hi"},"finish_reason":"stop"}]}\n\n',
              'data: [DONE]\n\n',
            ]
          : provider === "openai_responses"
          ? [
              'event: response.created\ndata: {"type":"response.created","sequence_number":0,"response":{"id":"r1","object":"response","created_at":1700000000,"status":"in_progress","model":"gpt-4o","output":[]}}\n\n',
              'event: response.completed\ndata: {"type":"response.completed","sequence_number":1,"response":{"id":"r1","object":"response","created_at":1700000000,"status":"completed","model":"gpt-4o","output":[],"usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}}\n\n',
            ]
          : [
              'event: message_start\ndata: {"type":"message_start","message":{"id":"m1","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":1,"output_tokens":0}}}\n\n',
              'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":1}}\n\n',
              'event: message_stop\ndata: {"type":"message_stop"}\n\n',
            ]
        const { client, captured } = makeFakeHttp(() => ({ sseChunks }))
        const layer = makeProviderLayer(provider, client, { model })
        await Effect.runPromise(
          Stream.runCollect(LanguageModel.streamText({ prompt: "stream me" })).pipe(Effect.provide(layer))
        )
        add(
          "req/" + provider + "/stream_text",
          "provider_req",
          {
            provider,
            model,
            kind: "stream_text",
            prompt: [{ role: "user", content: [{ type: "text", text: "stream me" }] }],
          },
          {
            method: captured[0].method,
            path: new URL(captured[0].url).pathname,
            body: normalizeReqBody(provider, captured[0].body),
          }
        )
      }
    }

    // =========================================================================
    // 2. Provider Response Decoding (Unary JSON & SSE Streaming)
    // =========================================================================

    // 2a. OpenAI-compat unary responses
    for (const [label, bodyObj, kind] of [
      [
        "text_and_usage",
        {
          id: "chatcmpl-10",
          object: "chat.completion",
          created: 1700000000,
          model: "gpt-4o",
          choices: [{ index: 0, message: { role: "assistant", content: "Hello world" }, finish_reason: "stop" }],
          usage: {
            prompt_tokens: 10,
            completion_tokens: 5,
            total_tokens: 15,
            prompt_tokens_details: { cached_tokens: 2 },
            completion_tokens_details: { reasoning_tokens: 1 },
          },
        },
        "text",
      ],
      [
        "finish_length",
        {
          id: "chatcmpl-11",
          object: "chat.completion",
          created: 1700000000,
          model: "gpt-4o",
          choices: [{ index: 0, message: { role: "assistant", content: "truncated" }, finish_reason: "length" }],
          usage: { prompt_tokens: 4, completion_tokens: 100, total_tokens: 104 },
        },
        "text",
      ],
      [
        "finish_content_filter",
        {
          id: "chatcmpl-12",
          object: "chat.completion",
          created: 1700000000,
          model: "gpt-4o",
          choices: [{ index: 0, message: { role: "assistant", content: "" }, finish_reason: "content_filter" }],
          usage: { prompt_tokens: 3, completion_tokens: 0, total_tokens: 3 },
        },
        "text",
      ],
      [
        "tool_call",
        {
          id: "chatcmpl-13",
          object: "chat.completion",
          created: 1700000000,
          model: "gpt-4o",
          choices: [{
            index: 0,
            message: {
              role: "assistant",
              content: "Calling add",
              tool_calls: [{ id: "call_99", type: "function", function: { name: "add", arguments: '{"a":7,"b":8}' } }],
            },
            finish_reason: "tool_calls",
          }],
          usage: { prompt_tokens: 12, completion_tokens: 6, total_tokens: 18 },
        },
        "tool_call",
      ],
      [
        "generate_object",
        {
          id: "chatcmpl-14",
          object: "chat.completion",
          created: 1700000000,
          model: "gpt-4o",
          choices: [{ index: 0, message: { role: "assistant", content: '{"name":"Grace","age":85}' }, finish_reason: "stop" }],
          usage: { prompt_tokens: 9, completion_tokens: 7, total_tokens: 16 },
        },
        "object",
      ],
    ]) {
      const bodyStr = JSON.stringify(bodyObj)
      const { client } = makeFakeHttp(() => ({ body: bodyStr }))
      const layer = makeProviderLayer("openai_compat", client)
      if (kind === "object") {
        const resp = await Effect.runPromise(
          LanguageModel.generateObject({ prompt: "p", schema: PersonSchema, objectName: "Person" }).pipe(Effect.provide(layer))
        )
        add(
          "resp/openai_compat/" + label,
          "provider_resp",
          { provider: "openai_compat", kind: "generate_object", responseBody: bodyStr },
          { value: resp.value, finishReason: resp.finishReason, usage: normalizeUsage(resp.usage) }
        )
      } else {
        const resp = await Effect.runPromise(
          LanguageModel.generateText({
            prompt: "p",
            ...(kind === "tool_call" ? { toolkit: MyToolkit, disableToolCallResolution: true } : {}),
          }).pipe(Effect.provide(kind === "tool_call" ? Layer.mergeAll(layer, MyToolkitHandlers) : layer))
        )
        add(
          "resp/openai_compat/" + label,
          "provider_resp",
          { provider: "openai_compat", kind: "generate_text", responseBody: bodyStr },
          {
            text: resp.text,
            finishReason: resp.finishReason,
            usage: normalizeUsage(resp.usage),
            toolCalls: resp.toolCalls.map((tc) => ({ id: tc.id, name: tc.name, params: tc.params })),
          }
        )
      }
    }

    // 2b. OpenAI Responses unary responses
    for (const [label, bodyObj, kind] of [
      [
        "text_and_usage",
        {
          id: "resp_10",
          object: "response",
          created_at: 1700000000,
          status: "completed",
          model: "gpt-4o",
          output: [{
            type: "message",
            id: "msg_10",
            status: "completed",
            role: "assistant",
            content: [{ type: "output_text", text: "Hi from Responses!", annotations: [] }],
          }],
          usage: {
            input_tokens: 12,
            input_tokens_details: { cached_tokens: 3 },
            output_tokens: 7,
            output_tokens_details: { reasoning_tokens: 2 },
            total_tokens: 19,
          },
        },
        "text",
      ],
      [
        "tool_call",
        {
          id: "resp_11",
          object: "response",
          created_at: 1700000000,
          status: "completed",
          model: "gpt-4o",
          output: [{
            type: "function_call",
            id: "fc_1",
            call_id: "call_r1",
            name: "add",
            arguments: '{"a":3,"b":4}',
            status: "completed",
          }],
          usage: { input_tokens: 8, output_tokens: 6, total_tokens: 14 },
        },
        "tool_call",
      ],
      [
        "incomplete_length",
        {
          id: "resp_12",
          object: "response",
          created_at: 1700000000,
          status: "incomplete",
          incomplete_details: { reason: "max_output_tokens" },
          model: "gpt-4o",
          output: [{
            type: "message",
            id: "msg_12",
            status: "incomplete",
            role: "assistant",
            content: [{ type: "output_text", text: "cut off", annotations: [] }],
          }],
          usage: { input_tokens: 5, output_tokens: 50, total_tokens: 55 },
        },
        "text",
      ],
      [
        "generate_object",
        {
          id: "resp_13",
          object: "response",
          created_at: 1700000000,
          status: "completed",
          model: "gpt-4o",
          output: [{
            type: "message",
            id: "msg_13",
            status: "completed",
            role: "assistant",
            content: [{ type: "output_text", text: '{"name":"Alan","age":41}', annotations: [] }],
          }],
          usage: { input_tokens: 6, output_tokens: 8, total_tokens: 14 },
        },
        "object",
      ],
    ]) {
      const bodyStr = JSON.stringify(bodyObj)
      const { client } = makeFakeHttp(() => ({ body: bodyStr }))
      const layer = makeProviderLayer("openai_responses", client)
      if (kind === "object") {
        const resp = await Effect.runPromise(
          LanguageModel.generateObject({ prompt: "p", schema: PersonSchema, objectName: "Person" }).pipe(Effect.provide(layer))
        )
        add(
          "resp/openai_responses/" + label,
          "provider_resp",
          { provider: "openai_responses", kind: "generate_object", responseBody: bodyStr },
          { value: resp.value, finishReason: resp.finishReason, usage: normalizeUsage(resp.usage) }
        )
      } else {
        const resp = await Effect.runPromise(
          LanguageModel.generateText({
            prompt: "p",
            ...(kind === "tool_call" ? { toolkit: MyToolkit, disableToolCallResolution: true } : {}),
          }).pipe(Effect.provide(kind === "tool_call" ? Layer.mergeAll(layer, MyToolkitHandlers) : layer))
        )
        add(
          "resp/openai_responses/" + label,
          "provider_resp",
          { provider: "openai_responses", kind: "generate_text", responseBody: bodyStr },
          {
            text: resp.text,
            finishReason: resp.finishReason,
            usage: normalizeUsage(resp.usage),
            toolCalls: resp.toolCalls.map((tc) => ({ id: tc.id, name: tc.name, params: tc.params })),
          }
        )
      }
    }

    // 2c. Anthropic unary responses
    for (const [label, bodyObj, kind] of [
      [
        "text_thinking_and_cache_usage",
        {
          id: "msg_10",
          type: "message",
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [
            { type: "thinking", thinking: "Step 1", signature: "sig1" },
            { type: "text", text: "Final answer" },
          ],
          stop_reason: "end_turn",
          stop_sequence: null,
          usage: {
            input_tokens: 15,
            output_tokens: 8,
            cache_creation_input_tokens: 4,
            cache_read_input_tokens: 2,
          },
        },
        "text",
      ],
      [
        "finish_max_tokens",
        {
          id: "msg_11",
          type: "message",
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [{ type: "text", text: "partial" }],
          stop_reason: "max_tokens",
          stop_sequence: null,
          usage: { input_tokens: 5, output_tokens: 100 },
        },
        "text",
      ],
      [
        "finish_refusal",
        {
          id: "msg_12",
          type: "message",
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [{ type: "text", text: "cannot comply" }],
          stop_reason: "refusal",
          stop_sequence: null,
          usage: { input_tokens: 5, output_tokens: 3 },
        },
        "text",
      ],
      [
        "finish_pause_turn",
        {
          id: "msg_13",
          type: "message",
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [{ type: "text", text: "pausing" }],
          stop_reason: "pause_turn",
          stop_sequence: null,
          usage: { input_tokens: 5, output_tokens: 2 },
        },
        "text",
      ],
      [
        "tool_use",
        {
          id: "msg_14",
          type: "message",
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [
            { type: "text", text: "Using add" },
            { type: "tool_use", id: "toolu_1", name: "add", input: { a: 9, b: 1 } },
          ],
          stop_reason: "tool_use",
          stop_sequence: null,
          usage: { input_tokens: 14, output_tokens: 9 },
        },
        "tool_call",
      ],
      [
        "generate_object",
        {
          id: "msg_15",
          type: "message",
          role: "assistant",
          model: "claude-sonnet-4-5",
          content: [{ type: "text", text: '{"name":"Claude","age":3}' }],
          stop_reason: "end_turn",
          stop_sequence: null,
          usage: { input_tokens: 10, output_tokens: 6 },
        },
        "object",
      ],
    ]) {
      const bodyStr = JSON.stringify(bodyObj)
      const { client } = makeFakeHttp(() => ({ body: bodyStr }))
      const layer = makeProviderLayer("anthropic", client)
      if (kind === "object") {
        const resp = await Effect.runPromise(
          LanguageModel.generateObject({ prompt: "p", schema: PersonSchema, objectName: "Person" }).pipe(Effect.provide(layer))
        )
        add(
          "resp/anthropic/" + label,
          "provider_resp",
          { provider: "anthropic", kind: "generate_object", responseBody: bodyStr },
          { value: resp.value, finishReason: resp.finishReason, usage: normalizeUsage(resp.usage) }
        )
      } else {
        const resp = await Effect.runPromise(
          LanguageModel.generateText({
            prompt: "p",
            ...(kind === "tool_call" ? { toolkit: MyToolkit, disableToolCallResolution: true } : {}),
          }).pipe(Effect.provide(kind === "tool_call" ? Layer.mergeAll(layer, MyToolkitHandlers) : layer))
        )
        add(
          "resp/anthropic/" + label,
          "provider_resp",
          { provider: "anthropic", kind: "generate_text", responseBody: bodyStr },
          {
            text: resp.text,
            reasoningText: resp.reasoningText ?? null,
            finishReason: resp.finishReason,
            usage: normalizeUsage(resp.usage),
            toolCalls: resp.toolCalls.map((tc) => ({ id: tc.id, name: tc.name, params: tc.params })),
          }
        )
      }
    }

    // 2d. SSE Streaming across all 3 providers
    const sseSuites = [
      [
        "openai_compat",
        "text_and_usage",
        [
          'data: {"id":"chatcmpl-s1","object":"chat.completion.chunk","created":1700000000,"model":"gpt-4o","choices":[{"index":0,"delta":{"role":"assistant","content":"Hel"},"finish_reason":null}]}\n\n',
          'data: {"id":"chatcmpl-s1","object":"chat.completion.chunk","created":1700000000,"model":"gpt-4o","choices":[{"index":0,"delta":{"content":"lo"},"finish_reason":"stop"}]}\n\n',
          'data: {"id":"chatcmpl-s1","object":"chat.completion.chunk","created":1700000000,"model":"gpt-4o","choices":[],"usage":{"prompt_tokens":8,"completion_tokens":4,"total_tokens":12,"prompt_tokens_details":{"cached_tokens":1},"completion_tokens_details":{"reasoning_tokens":1}}}\n\n',
          'data: [DONE]\n\n',
        ],
      ],
      [
        "openai_responses",
        "text_and_usage",
        [
          'event: response.created\ndata: {"type":"response.created","sequence_number":0,"response":{"id":"resp_s1","object":"response","created_at":1700000000,"status":"in_progress","model":"gpt-4o","output":[]}}\n\n',
          'event: response.output_item.added\ndata: {"type":"response.output_item.added","sequence_number":1,"output_index":0,"item":{"type":"message","id":"msg_1","status":"in_progress","role":"assistant","content":[]}}\n\n',
          'event: response.content_part.added\ndata: {"type":"response.content_part.added","sequence_number":2,"item_id":"msg_1","output_index":0,"content_index":0,"part":{"type":"output_text","text":"","annotations":[]}}\n\n',
          'event: response.output_text.delta\ndata: {"type":"response.output_text.delta","sequence_number":3,"item_id":"msg_1","output_index":0,"content_index":0,"delta":"Hi "}\n\n',
          'event: response.output_text.delta\ndata: {"type":"response.output_text.delta","sequence_number":4,"item_id":"msg_1","output_index":0,"content_index":0,"delta":"there"}\n\n',
          'event: response.output_text.done\ndata: {"type":"response.output_text.done","sequence_number":5,"item_id":"msg_1","output_index":0,"content_index":0,"text":"Hi there"}\n\n',
          'event: response.completed\ndata: {"type":"response.completed","sequence_number":6,"response":{"id":"resp_s1","object":"response","created_at":1700000000,"status":"completed","model":"gpt-4o","output":[],"usage":{"input_tokens":10,"input_tokens_details":{"cached_tokens":2},"output_tokens":5,"output_tokens_details":{"reasoning_tokens":1},"total_tokens":15}}}\n\n',
        ],
      ],
      [
        "anthropic",
        "text_and_usage",
        [
          'event: message_start\ndata: {"type":"message_start","message":{"id":"msg_s1","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":11,"output_tokens":0,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}}}\n\n',
          'event: content_block_start\ndata: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}\n\n',
          'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Bon"}}\n\n',
          'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"jour"}}\n\n',
          'event: content_block_stop\ndata: {"type":"content_block_stop","index":0}\n\n',
          'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":6}}\n\n',
          'event: message_stop\ndata: {"type":"message_stop"}\n\n',
        ],
      ],
    ]
    for (const [provider, label, sseChunks] of sseSuites) {
      const { client } = makeFakeHttp(() => ({ sseChunks }))
      const layer = makeProviderLayer(provider, client)
      const parts = await Effect.runPromise(
        Stream.runCollect(LanguageModel.streamText({ prompt: "hi" })).pipe(Effect.provide(layer))
      )
      const text = [...parts].filter((p) => p.type === "text-delta").map((p) => p.delta).join("")
      const finish = [...parts].find((p) => p.type === "finish")
      const meta = [...parts].find((p) => p.type === "response-metadata")
      add(
        "sse/" + provider + "/" + label,
        "provider_sse",
        { provider, chunks: sseChunks },
        {
          text,
          metadataId: meta?.id ?? null,
          metadataModel: meta?.modelId ?? null,
          finishReason: finish?.reason ?? null,
          usage: normalizeUsage(finish?.usage),
        }
      )
    }

    // =========================================================================
    // 3. Provider Error Mapping (all 3 live Effect 4.2.0 providers)
    // =========================================================================
    const errScenarios = [
      ["400", 400, { "content-type": "application/json" }, JSON.stringify({ error: { message: "bad param", type: "invalid_request_error", code: "invalid_param" } })],
      ["401", 401, { "content-type": "application/json" }, JSON.stringify({ error: { message: "bad key", type: "authentication_error" } })],
      ["403", 403, { "content-type": "application/json" }, JSON.stringify({ error: { message: "forbidden", type: "permission_error" } })],
      ["429", 429, { "content-type": "application/json", "retry-after": "5" }, JSON.stringify({ error: { message: "rate limited", type: "rate_limit_error" } })],
      ["500", 500, { "content-type": "application/json" }, JSON.stringify({ error: { message: "server boom", type: "server_error" } })],
      ["503", 503, { "content-type": "application/json" }, JSON.stringify({ error: { message: "unavailable", type: "server_error" } })],
      ["invalid_json", 200, { "content-type": "application/json" }, "not-json"],
    ]
    for (const provider of ["openai_compat", "openai_responses", "anthropic"]) {
      for (const [label, status, headers, body] of errScenarios) {
        const { client } = makeFakeHttp(() => ({ status, headers, body }))
        const layer = makeProviderLayer(provider, client)
        const exit = await Effect.runPromiseExit(
          LanguageModel.generateText({ prompt: "hi" }).pipe(Effect.provide(layer))
        )
        const err = Exit.isFailure(exit) ? Cause.squash(exit.cause) : null
        add(
          "err/" + provider + "/" + label,
          "provider_err",
          { provider, status, headers, body },
          {
            reasonTag: err?.reason?._tag ?? null,
            authKind: err?.reason?.kind ?? null,
          }
        )
      }
    }

    // =========================================================================
    // 4. Structured Output Codecs & LanguageModel.defaultCodecTransformer
    // =========================================================================
    const docToJson = (doc) => {
      const out = { ...doc.schema }
      if (Object.keys(doc.definitions).length > 0) {
        out.$defs = doc.definitions
      }
      return out
    }
    const rawDefaultDocOf = (schema) => docToJson(Schema.toJsonSchemaDocument(schema))
    const rawProviderDocOf = (schema) =>
      docToJson(
        Schema.toJsonSchemaDocument(InternalSO.toCodec(schema), {
          generateDescriptions: true,
          onExcessProperty: "error",
        })
      )

    const schemaCases = [
      [
        "basic_object",
        Schema.Struct({
          name: Schema.String,
          count: Schema.Finite.check(Schema.isGreaterThanOrEqualTo(0), Schema.isLessThanOrEqualTo(100)),
        }),
      ],
      [
        "formats_and_patterns",
        Schema.Struct({
          email: Schema.String.annotate({ format: "email" }),
          homepage: Schema.String.annotate({ format: "uri" }),
          custom: Schema.String.annotate({ format: "x-custom" }),
          code: Schema.String.check(Schema.isPattern(/^[A-Z]+$/), Schema.isPattern(/[0-9]/)),
        }),
      ],
      [
        "array_bounds_and_empty_obj",
        Schema.Struct({
          tags: Schema.Array(Schema.String).check(Schema.isMinLength(1), Schema.isMaxLength(5)),
          empty: Schema.Struct({}),
        }),
      ],
      [
        "literal_const_and_enum",
        Schema.Struct({
          kind: Schema.Literal("user"),
          role: Schema.Literals(["admin", "member"]),
        }),
      ],
    ]

    for (const [label, schema] of schemaCases) {
      const defDoc = rawDefaultDocOf(schema)
      const provDoc = rawProviderDocOf(schema)
      const defRes = LanguageModel.defaultCodecTransformer(schema)
      add("codec/default/" + label, "default_codec_transformer", defDoc, defRes.jsonSchema)
      const oaiRes = OpenAiSO.toCodecOpenAI(schema)
      add("codec/openai/" + label, "to_codec_openai", provDoc, oaiRes.jsonSchema)
      const anthRes = AnthropicSO.toCodecAnthropic(schema)
      add("codec/anthropic/" + label, "to_codec_anthropic", provDoc, anthRes.jsonSchema)
    }

    // =========================================================================
    // 5. Prompt Operations
    // =========================================================================
    const stripMeta = (prompt) =>
      prompt.content.map((m) => {
        if (m.role === "system") return { role: "system", content: m.content }
        return {
          role: m.role,
          content: m.content.map((p) => {
            if (p.type === "text") return { type: "text", text: p.text }
            if (p.type === "reasoning") return { type: "reasoning", text: p.text }
            if (p.type === "tool-call") return { type: "tool-call", id: p.id, name: p.name, params: p.params }
            if (p.type === "tool-result") return { type: "tool-result", id: p.id, name: p.name, isFailure: p.isFailure, result: p.result }
            return { type: p.type }
          }),
        }
      })

    const basePrompt = Prompt.make([
      { role: "system", content: "sys1" },
      { role: "user", content: [{ type: "text", text: "u1" }] },
    ])
    const noSysPrompt = Prompt.make([{ role: "user", content: [{ type: "text", text: "u1" }] }])

    add("prompt/set_system_replace", "prompt_op", { op: "setSystem", hasSys: true, arg: "sys2" }, stripMeta(Prompt.setSystem(basePrompt, "sys2")))
    add("prompt/set_system_insert", "prompt_op", { op: "setSystem", hasSys: false, arg: "sys2" }, stripMeta(Prompt.setSystem(noSysPrompt, "sys2")))
    add("prompt/prepend_system_existing", "prompt_op", { op: "prependSystem", hasSys: true, arg: "pre:" }, stripMeta(Prompt.prependSystem(basePrompt, "pre:")))
    add("prompt/prepend_system_none", "prompt_op", { op: "prependSystem", hasSys: false, arg: "pre:" }, stripMeta(Prompt.prependSystem(noSysPrompt, "pre:")))
    add("prompt/append_system_existing", "prompt_op", { op: "appendSystem", hasSys: true, arg: ":post" }, stripMeta(Prompt.appendSystem(basePrompt, ":post")))
    add("prompt/append_system_none", "prompt_op", { op: "appendSystem", hasSys: false, arg: ":post" }, stripMeta(Prompt.appendSystem(noSysPrompt, ":post")))
    add("prompt/concat", "prompt_op", { op: "concat", hasSys: true, arg: "u2" }, stripMeta(Prompt.concat(basePrompt, Prompt.make("u2"))))
    add("prompt/concat_empty_left", "prompt_op", { op: "concatEmptyLeft", arg: "u2" }, stripMeta(Prompt.concat(Prompt.empty, Prompt.make("u2"))))
    add("prompt/concat_empty_right", "prompt_op", { op: "concatEmptyRight", hasSys: true }, stripMeta(Prompt.concat(basePrompt, Prompt.empty)))

    const fromResp = Prompt.fromResponseParts([
      Response.makePart("reasoning", { text: "think" }),
      Response.makePart("text", { text: "answer" }),
      Response.makePart("tool-call", { id: "c1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false }),
      Response.makePart("tool-result", { id: "c1", name: "add", isFailure: false, encodedResult: 3, result: 3, providerExecuted: false }),
    ])
    add("prompt/from_response_parts", "prompt_from_response_parts", {}, stripMeta(fromResp))

    // =========================================================================
    // 6. Chat JSON Export & Round-Trip
    // =========================================================================
    for (const [label, msgs] of [
      ["empty", []],
      [
        "conversation",
        [
          { role: "system", content: "Be concise." },
          { role: "user", content: [{ type: "text", text: "Hello" }] },
          { role: "assistant", content: [{ type: "text", text: "Hi!" }] },
        ],
      ],
    ]) {
      const chat = await Effect.runPromise(Chat.fromPrompt(Prompt.make(msgs)))
      const jsonStr = await Effect.runPromise(chat.exportJson)
      const restored = await Effect.runPromise(Chat.fromJson(jsonStr))
      const history = await Effect.runPromise(Ref.get(restored.history))
      add("chat/roundtrip_" + label, "chat_roundtrip", { messages: msgs, effectJson: jsonStr }, stripMeta(history))
    }

    // =========================================================================
    // 7. AiError Helpers
    // =========================================================================
    for (const status of [400, 401, 403, 404, 429, 500, 502, 503]) {
      const reason = AiError.reasonFromHttpStatus({ status })
      add("ai_error/status_" + status, "reason_from_http_status", { status }, { tag: reason._tag, kind: reason.kind ?? null })
    }
    for (const [label, args] of [
      ["with_message_and_code", { status: 400, message: "bad input", method: "POST", url: "https://api.example.com/v1", errorCode: "invalid_param", requestId: "req_1" }],
      ["with_type_no_message", { status: 500, method: "POST", url: "https://api.example.com/v1", errorType: "server_error", body: "internal failure" }],
      ["truncate_long_body", { status: 502, method: "POST", url: "https://api.example.com/v1", body: "x".repeat(250) }],
    ]) {
      const desc = AiError.buildErrorDescription(args)
      add("ai_error/desc_" + label, "build_error_description", args, desc)
    }

    return cases
  },
}
