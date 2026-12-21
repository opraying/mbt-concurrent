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


    // =========================================================================
    // 8. WorkloadIdentity token URL checks
    // =========================================================================
    {
      const WorkloadIdentity = await load("ai/WorkloadIdentity")
      const wiUrls = [
        "https://example.com/token", "http://localhost:8080/t", "http://127.0.0.1/t",
        "http://[::1]/t", "http://example.com/t", "https://", "http://", "ftp://example.com",
        "not a url", "https://example.com", "HTTP://LOCALHOST/x", "http://localhost.",
        "https:///path", "http://LOCALHOST/t", "https://user@host/x", "http://127.0.0.1.",
        "http://[0:0:0:0:0:0:0:1]/", " https://example.com", "https://example.com ",
        "https:\\\\example.com", "http:localhost/x", "https://EXAMPLE.com:443",
        "https://example.com:abc", "https://example.com:", "https://example.com:65536",
        "https://[::1", "https://[::1]x", "https://[::1]:80", "http://[::0:1]",
        "http://2130706433", "http://0x7f000001", "http://0177.0.0.1", "http://127.1",
        "http://127.0.0.01", "http://user:pw@localhost", "http://@localhost",
        "https://ex ample.com", "http://%6cocalhost", "https://.", "https://..",
        "http://[::ffff:127.0.0.1]", "https://user@", "https:/", "https:", "http://localhost..",
        "http://LOCALHOST:0", "https://example.com:0443", "https://exa\nmple.com",
        "ws://localhost", "http://[::1", "http://0x7f.1", "http://127.0.0.256",
        "http://[1:2:3:4:5:6:7:8]", "http://[1:2:3:4:5:6:7]", "http://[1::2::3]",
        "file:///tmp/x", "mailto:a@b", "http://[::1]:80/x", "HTTPS://LOCALHOST",
        "http://127.0.0.2", "http://[::2]", "http://localhost.localdomain",
      ]
      const client = HttpClient.make(() => {
        throw new Error("no network")
      })
      let wiIndex = 0
      for (const url of wiUrls) {
        const exit = await Effect.runPromiseExit(
          WorkloadIdentity.make({
            tokenUrl: url,
            identityToken: Effect.succeed(Redacted.make("id")),
            exchangeRequest: (r) => r,
          }).pipe(Effect.provideService(HttpClient.HttpClient, client)),
        )
        let outcome = "ok"
        if (Exit.isFailure(exit)) {
          outcome = Cause.pretty(exit.cause).includes("Invalid URL") ? "invalid" : "refused"
        }
        add("workload_identity/url_" + wiIndex, "workload_identity_url", { url }, { outcome })
        wiIndex++
      }
      for (const [label, ms] of [["positive", 60000], ["zero", 0], ["negative", -5]]) {
        const exit = await Effect.runPromiseExit(
          WorkloadIdentity.make({
            tokenUrl: "https://example.com/token",
            defaultExpiresIn: ms,
            identityToken: Effect.succeed(Redacted.make("id")),
            exchangeRequest: (r) => r,
          }).pipe(Effect.provideService(HttpClient.HttpClient, client)),
        )
        add("workload_identity/expires_" + label, "workload_identity_url", { url: "https://example.com/token", defaultExpiresInMs: ms }, { outcome: Exit.isFailure(exit) ? "refused" : "ok" })
      }
    }

    // =========================================================================
    // 9. EmbeddingModel
    // =========================================================================
    {
      const EmbeddingModel = await load("ai/EmbeddingModel")
      const embedCases = [
        ["many_two", "many", ["a", "b"], [[1, 0.5], [0, -1]], 7, false],
        ["many_empty", "many", [], [], null, false],
        ["many_empty_provider_fails", "many", [], [], null, true],
        ["many_one", "many", ["solo"], [[0.25]], null, false],
        ["many_too_few", "many", ["a", "b"], [[1, 2]], 3, false],
        ["many_too_many", "many", ["a"], [[1], [2]], null, false],
        ["many_none_returned", "many", ["a"], [], null, false],
        ["one", "one", ["x"], [[0.1, 0.2, 0.3]], 2, false],
        ["one_mismatch", "one", ["x"], [[0.1], [0.2]], null, false],
        ["one_empty_vector", "one", [""], [[]], 0, false],
      ]
      for (const [label, mode, inputs, results, inputTokens, fails] of embedCases) {
        let calls = 0
        const model = await Effect.runPromise(
          EmbeddingModel.make({
            embedMany: () => {
              calls++
              return fails
                ? Effect.fail(AiError.make({ module: "Test", method: "embedMany", reason: new AiError.UnknownError({ description: "down" }) }))
                : Effect.succeed({ results, usage: { inputTokens: inputTokens === null ? undefined : inputTokens } })
            },
          }),
        )
        let out
        if (mode === "many") {
          const exit = await Effect.runPromiseExit(model.embedMany(inputs))
          out = Exit.isFailure(exit)
            ? { error: Cause.squash(exit.cause)?.reason?._tag ?? "error", calls }
            : { embeddings: exit.value.embeddings.map((e) => [...e.vector]), inputTokens: exit.value.usage.inputTokens ?? null, calls }
        } else {
          const exit = await Effect.runPromiseExit(model.embed(inputs[0]))
          out = Exit.isFailure(exit)
            ? { error: Cause.squash(exit.cause)?.reason?._tag ?? "error", calls }
            : { vector: [...exit.value.vector], calls }
        }
        add("embedding/" + label, "embedding_model", { mode, inputs, results, inputTokens, fails }, out)
      }
    }

    // =========================================================================
    // 10. Skill
    // =========================================================================
    {
      const Skill = await load("ai/Skill")
      const md = (s) => ({ "SKILL.md": s })
      const ok = "---\nname: ok\ndescription: d\n---\n"
      const skillCases = {
        basic: md("---\nname: my-skill\ndescription: Does things\n---\n\nDo the thing."),
        bom: md("\uFEFF---\nname: my-skill\ndescription: Does things\n---\nBody"),
        crlf: md("---\r\nname: my-skill\r\ndescription: Does things\r\n---\r\n\r\nBody\r\n"),
        trailingspace: md("---\nname: my-skill\ndescription: Does things\n---  \n\nBody"),
        nofence: md("name: x"),
        missing: { "a.md": "x" },
        badname: md("---\nname: Bad_Name\ndescription: d\n---\n"),
        extra: { "SKILL.md": "---\nname: ok\ndescription: d\ncustom: {a: 1}\nlist: [1,2]\nnum: 3\nflag: true\nn: .inf\nnan: .nan\nneg: -.Inf\n---\n\nx", "ref/a.md": "hi", bin: { base64: "AQI=" } },
        badpath: { ...md(ok), "../x": "y" },
        badutf8: { "SKILL.md": { base64: "//4=" } },
        compat: md('---\nname: ok\ndescription: d\ncompatibility: ""\n---\n'),
        license: md("---\nname: ok\ndescription: d\nlicense: MIT\nallowed-tools: Bash Read\nmetadata: {a: b}\n---\nEOF"),
        yamlbad: md("---\nname: [\n---\n"),
        seq: md("---\n- a\n---\n"),
        oneblank: md("---\nname: ok\ndescription: d\n---\nBody"),
        eofclose: md("---\nname: ok\ndescription: d\n---"),
        twoblank: md("---\nname: ok\ndescription: d\n---\n\n\nBody"),
        emptyfm: md("---\n---\nBody"),
        emptyfm2: md("---\n\n---\nBody"),
        dashesinline: md("---\nname: ok\ndescription: d\n---x\n---\nBody"),
        licnum: md("---\nname: ok\ndescription: d\nlicense: 3\n---\n"),
        metanum: md("---\nname: ok\ndescription: d\nmetadata: {a: 1}\n---\n"),
        nodesc: md("---\nname: ok\n---\n"),
        closecr: md("---\nname: ok\ndescription: d\n---\r"),
        dotslash: { ...md(ok), "./a": "y" },
        nested: { ...md(ok), "a/b/c.txt": "y" },
        backslash: { ...md(ok), "a\\b": "y" },
        drive: { ...md(ok), "C:b": "y" },
        skillmdlower: { ...md(ok), "skill.md": "y" },
        binarymd: { "SKILL.md": { base64: Buffer.from("---\nname: ok\ndescription: d\n---\n\nBin").toString("base64") } },
        name65: md("---\nname: " + "a".repeat(65) + "\ndescription: d\n---\n"),
        namehyphen: md("---\nname: a--b\ndescription: d\n---\n"),
        nametrail: md("---\nname: ab-\ndescription: d\n---\n"),
        compatlong: md("---\nname: ok\ndescription: d\ncompatibility: " + "c".repeat(501) + "\n---\n"),
        descempty: md('---\nname: ok\ndescription: ""\n---\n'),
        quoted: md('---\nname: "quoted-name"\ndescription: "a: b"\n---\ntext\n'),
      }
      const decodeFiles = (files) => {
        const out = {}
        for (const [k, v] of Object.entries(files)) {
          out[k] = typeof v === "string" ? v : new Uint8Array(Buffer.from(v.base64, "base64"))
        }
        return out
      }
      const encodeFiles = (files) => {
        const out = {}
        for (const k of Object.keys(files).sort()) {
          const v = files[k]
          out[k] = typeof v === "string" ? v : { base64: Buffer.from(v).toString("base64") }
        }
        return out
      }
      for (const [label, files] of Object.entries(skillCases)) {
        const exit = await Effect.runPromiseExit(Skill.fromFiles(decodeFiles(files)))
        let out
        if (Exit.isFailure(exit)) {
          out = { error: true }
        } else {
          const skill = exit.value
          out = {
            frontmatter: JSON.parse(JSON.stringify(skill.frontmatter)),
            instructions: skill.instructions,
            files: encodeFiles(skill.files),
            toFiles: encodeFiles(Skill.toFiles(skill)),
          }
        }
        add("skill/from_files_" + label, "skill_from_files", { files }, out)
      }
      const made = [
        ["plain", { frontmatter: { name: "ok", description: "d" }, instructions: "I" }],
        ["full", { frontmatter: { name: "ok", description: "d: e", license: "MIT", compatibility: "node", metadata: { a: "b", c: "d" }, "allowed-tools": "Bash Read", extra: 1, nested: { x: [1, null] } }, instructions: "Line 1\nLine 2", files: { "ref/a.md": "hi", "bin.dat": { base64: "AAEC" } } }],
        ["empty_instructions", { frontmatter: { name: "a", description: "d" }, instructions: "" }],
      ]
      for (const [label, opts] of made) {
        const skill = Skill.make({ ...opts, files: opts.files ? decodeFiles(opts.files) : undefined })
        const files = Skill.toFiles(skill)
        const back = await Effect.runPromise(Skill.fromFiles(files))
        add("skill/to_files_" + label, "skill_to_files", opts, {
          toFiles: encodeFiles(files),
          roundtrip: { frontmatter: JSON.parse(JSON.stringify(back.frontmatter)), instructions: back.instructions, files: encodeFiles(back.files) },
        })
      }
    }

    // =========================================================================
    // 11. Tokenizer
    // =========================================================================
    {
      const Tokenizer = await load("ai/Tokenizer")
      const countWords = (prompt) => {
        let n = 0
        for (const m of prompt.content) {
          if (m.role === "system") n += m.content.split(/\s+/).filter((w) => w.length > 0).length
          else for (const p of m.content) if (p.type === "text") n += p.text.split(/\s+/).filter((w) => w.length > 0).length
        }
        return Effect.succeed(new Array(n).fill(0))
      }
      const tokenizer = Tokenizer.make({ tokenize: countWords })
      const convo = [
        { role: "system", content: "be brief" },
        { role: "user", content: "hello there friend" },
        { role: "assistant", content: [{ type: "text", text: "hi  you" }] },
        { role: "user", content: [{ type: "text", text: "one two" }, { type: "text", text: "three" }] },
        { role: "assistant", content: "four" },
        { role: "user", content: "five" },
      ]
      for (const [label, msgs] of [["text", [{ role: "user", content: "a b  c" }]], ["empty", [{ role: "user", content: "" }]], ["convo", convo]]) {
        const tokens = await Effect.runPromise(tokenizer.tokenize(Prompt.make(msgs)))
        add("tokenizer/tokenize_" + label, "tokenizer", { kind: "tokenize", messages: msgs }, { count: tokens.length })
      }
      for (const [label, msgs, max] of [
        ["all", convo, 100],
        ["tail", convo, 3],
        ["exact", convo, 1],
        ["none", convo, 0],
        ["partial", convo, 6],
        ["system_only", convo, 8],
        ["empty_prompt", [], 5],
        ["string", [{ role: "user", content: "a b c d" }], 2],
      ]) {
        const input = msgs.length === 0 ? Prompt.empty : Prompt.make(msgs)
        const res = await Effect.runPromise(tokenizer.truncate(input, max))
        add("tokenizer/truncate_" + label, "tokenizer", { kind: "truncate", messages: msgs, maxTokens: max }, stripMeta(res))
      }
    }

    // =========================================================================
    // 12. ResponseIdTracker
    // =========================================================================
    {
      const ResponseIdTracker = await load("ai/ResponseIdTracker")
      const pool = {
        u1: Prompt.makeMessage("user", { content: "u1" }),
        a1: Prompt.makeMessage("assistant", { content: "a1" }),
        u2: Prompt.makeMessage("user", { content: "u2" }),
        a2: Prompt.makeMessage("assistant", { content: "a2" }),
        u3: Prompt.makeMessage("user", { content: "u3" }),
        s1: Prompt.makeMessage("system", { content: "s" }),
        u1copy: Prompt.makeMessage("user", { content: "u1" }),
      }
      const trackerCases = [
        ["untracked", [{ op: "prepare", prompt: ["u1"] }]],
        ["after_mark", [
          { op: "mark", parts: ["u1", "a1"], id: "r1" },
          { op: "prepare", prompt: ["u1", "a1", "u2"] },
        ]],
        ["no_suffix", [
          { op: "mark", parts: ["u1", "a1"], id: "r1" },
          { op: "prepare", prompt: ["u1", "a1"] },
          { op: "prepare", prompt: ["u1", "a1", "u2"] },
        ]],
        ["no_assistant", [
          { op: "mark", parts: ["u1"], id: "r1" },
          { op: "prepare", prompt: ["u1", "u2"] },
        ]],
        ["gap_in_prefix", [
          { op: "mark", parts: ["a1"], id: "r1" },
          { op: "prepare", prompt: ["u1", "a1", "u2"] },
        ]],
        ["assistant_first", [
          { op: "mark", parts: ["a1"], id: "r1" },
          { op: "prepare", prompt: ["a1", "u2"] },
        ]],
        ["latest_assistant", [
          { op: "mark", parts: ["u1", "a1"], id: "r1" },
          { op: "mark", parts: ["u2", "a2"], id: "r2" },
          { op: "prepare", prompt: ["u1", "a1", "u2", "a2", "u3"] },
        ]],
        ["later_response_id_wins", [
          { op: "mark", parts: ["u1", "a1", "u2"], id: "r1" },
          { op: "mark", parts: ["u2"], id: "r2" },
          { op: "prepare", prompt: ["u1", "a1", "u2", "a2", "u3"] },
        ]],
        ["copy_is_not_same_identity", [
          { op: "mark", parts: ["u1", "a1"], id: "r1" },
          { op: "prepare", prompt: ["u1copy", "a1", "u2"] },
        ]],
        ["system_prefix", [
          { op: "mark", parts: ["s1", "u1", "a1"], id: "r1" },
          { op: "prepare", prompt: ["s1", "u1", "a1", "u2", "a2"] },
        ]],
        ["clear", [
          { op: "mark", parts: ["u1", "a1"], id: "r1" },
          { op: "clear" },
          { op: "prepare", prompt: ["u1", "a1", "u2"] },
        ]],
        ["empty_prompt", [
          { op: "mark", parts: ["u1"], id: "r1" },
          { op: "prepare", prompt: [] },
        ]],
        ["tool_suffix", [
          { op: "mark", parts: ["u1", "a1"], id: "r1" },
          { op: "prepare", prompt: ["u1", "a1", "u2"] },
          { op: "mark", parts: ["u2"], id: "r2" },
          { op: "prepare", prompt: ["u1", "a1", "u2", "a2", "u3"] },
        ]],
      ]
      for (const [label, steps] of trackerCases) {
        const tracker = await Effect.runPromise(ResponseIdTracker.make)
        const results = []
        for (const step of steps) {
          if (step.op === "mark") tracker.markParts(step.parts.map((p) => pool[p]), step.id)
          else if (step.op === "clear") tracker.clearUnsafe()
          else {
            const res = tracker.prepareUnsafe(Prompt.fromMessages(step.prompt.map((p) => pool[p])))
            if (res._tag === "None") results.push(null)
            else {
              const suffix = res.value.prompt.content.map((m) => Object.keys(pool).find((k) => pool[k] === m) ?? "?")
              results.push({ previousResponseId: res.value.previousResponseId, suffix })
            }
          }
        }
        add("response_id_tracker/" + label, "response_id_tracker", { steps }, results)
      }
    }

    // =========================================================================
    // 13. Persisted Chat (Chat.makePersisted)
    // =========================================================================
    {
      const Persistence = await load("persistence/Persistence")
      const StreamMod = await load("Stream")
      const normalizeIds = (exported) => {
        const seen = new Map()
        return exported.content.map((m) => {
          const id = m.options?.[Chat.Persistence.key]?.messageId
          let label = null
          if (id !== undefined) {
            if (!seen.has(id)) seen.set(id, "m" + (seen.size + 1))
            label = seen.get(id)
          }
          const content = typeof m.content === "string"
            ? [{ type: "text", text: m.content }]
            : m.content.map((p) => (p.type === "text" ? { type: "text", text: p.text } : { type: p.type }))
          return m.role === "system" ? { role: "system", content: m.content, messageId: label } : { role: m.role, content, messageId: label }
        })
      }
      const persistedCases = [
        ["missing_get", [{ op: "get", id: "nope" }]],
        ["create", [{ op: "getOrCreate", id: "c" }, { op: "get", id: "c" }]],
        ["two_turns", [
          { op: "getOrCreate", id: "c" },
          { op: "generate", id: "c", text: "ping" },
          { op: "generate", id: "c", text: "again" },
          { op: "reload", id: "c" },
        ]],
        ["manual_save_no_stamp", [
          { op: "getOrCreate", id: "c" },
          { op: "appendUser", id: "c", text: "m1" },
          { op: "save", id: "c" },
          { op: "appendUser", id: "c", text: "m2" },
          { op: "save", id: "c" },
          { op: "reload", id: "c" },
        ]],
        ["user_tail_then_generate", [
          { op: "getOrCreate", id: "c" },
          { op: "generate", id: "c", text: "a" },
          { op: "appendUser", id: "c", text: "manual" },
          { op: "save", id: "c" },
          { op: "generate", id: "c", text: "b" },
          { op: "reload", id: "c" },
        ]],
        ["shrink", [
          { op: "getOrCreate", id: "c" },
          { op: "generate", id: "c", text: "a" },
          { op: "clearHistory", id: "c" },
          { op: "save", id: "c" },
          { op: "reload", id: "c" },
        ]],
        ["failed_generate", [
          { op: "getOrCreate", id: "c" },
          { op: "generateFail", id: "c", text: "a" },
          { op: "reload", id: "c" },
        ]],
        ["failed_after_success", [
          { op: "getOrCreate", id: "c" },
          { op: "generate", id: "c", text: "a" },
          { op: "generateFail", id: "c", text: "b" },
          { op: "reload", id: "c" },
        ]],
        ["separate_instances", [
          { op: "getOrCreate", id: "c" },
          { op: "generate", id: "c", text: "a" },
          { op: "reload", id: "c" },
          { op: "generateReloaded", id: "c", text: "b" },
          { op: "get", id: "c" },
        ]],
        ["two_chats", [
          { op: "getOrCreate", id: "c1" },
          { op: "generate", id: "c1", text: "a" },
          { op: "getOrCreate", id: "c2" },
          { op: "generate", id: "c2", text: "b" },
          { op: "generate", id: "c2", text: "c" },
          { op: "get", id: "c1" },
          { op: "get", id: "c2" },
        ]],
        ["stream", [
          { op: "getOrCreate", id: "c" },
          { op: "stream", id: "c", text: "a" },
          { op: "reload", id: "c" },
        ]],
        ["generate_object", [
          { op: "getOrCreate", id: "c" },
          { op: "generateObject", id: "c", text: "a" },
          { op: "reload", id: "c" },
        ]],
      ]
      for (const [label, steps] of persistedCases) {
        const persistence = await Effect.runPromise(
          Chat.makePersisted({ storeId: "chats" }).pipe(Effect.provide(Persistence.layerBackingMemory)),
        )
        const model = await Effect.runPromise(
          LanguageModel.make({
            generateText: () => Effect.succeed([
              { type: "text", text: '{"answer":"pong"}' },
              { type: "finish", reason: "stop", usage: { inputTokens: {}, outputTokens: {} } },
            ]),
            streamText: () => StreamMod.make(
              { type: "text-start", id: "t" },
              { type: "text-delta", id: "t", delta: "po" },
              { type: "text-delta", id: "t", delta: "ng" },
              { type: "text-end", id: "t" },
              { type: "finish", reason: "stop", usage: { inputTokens: {}, outputTokens: {} } },
            ),
          }),
        )
        const bad = await Effect.runPromise(
          LanguageModel.make({
            generateText: () => Effect.fail(AiError.make({ module: "Test", method: "generateText", reason: new AiError.UnknownError({ description: "down" }) })),
          }),
        )
        const chats = new Map()
        const reloaded = new Map()
        const results = []
        const snapshot = async (chat) => normalizeIds(await Effect.runPromise(chat.export))
        for (const step of steps) {
          const chat = chats.get(step.id)
          switch (step.op) {
            case "get": {
              const exit = await Effect.runPromiseExit(persistence.get(step.id))
              if (Exit.isFailure(exit)) results.push({ error: Cause.squash(exit.cause)?._tag ?? "error" })
              else results.push(await snapshot(exit.value))
              break
            }
            case "getOrCreate": {
              const c = await Effect.runPromise(persistence.getOrCreate(step.id))
              chats.set(step.id, c)
              results.push(await snapshot(c))
              break
            }
            case "reload": {
              const c = await Effect.runPromise(persistence.get(step.id))
              reloaded.set(step.id, c)
              results.push(await snapshot(c))
              break
            }
            case "generate":
            case "generateReloaded": {
              const target = step.op === "generate" ? chat : reloaded.get(step.id)
              await Effect.runPromise(target.generateText({ prompt: step.text }).pipe(Effect.provideService(LanguageModel.LanguageModel, model)))
              results.push(await snapshot(target))
              break
            }
            case "generateFail": {
              const exit = await Effect.runPromiseExit(chat.generateText({ prompt: step.text }).pipe(Effect.provideService(LanguageModel.LanguageModel, bad)))
              results.push({ failed: Exit.isFailure(exit), history: await snapshot(chat) })
              break
            }
            case "generateObject": {
              await Effect.runPromise(chat.generateObject({ prompt: step.text, schema: Schema.Struct({ answer: Schema.String }), objectName: "Answer" }).pipe(Effect.provideService(LanguageModel.LanguageModel, model)))
              results.push(await snapshot(chat))
              break
            }
            case "stream": {
              await Effect.runPromise(StreamMod.runDrain(chat.streamText({ prompt: step.text }).pipe(StreamMod.provideService(LanguageModel.LanguageModel, model))))
              results.push(await snapshot(chat))
              break
            }
            case "appendUser": {
              const h = await Effect.runPromise(Ref.get(chat.history))
              await Effect.runPromise(Ref.set(chat.history, Prompt.concat(h, Prompt.make(step.text))))
              results.push(await snapshot(chat))
              break
            }
            case "clearHistory": {
              await Effect.runPromise(Ref.set(chat.history, Prompt.empty))
              results.push(await snapshot(chat))
              break
            }
            case "save": {
              await Effect.runPromise(chat.save)
              results.push(await snapshot(chat))
              break
            }
          }
        }
        add("persisted_chat/" + label, "persisted_chat", { steps }, results)
      }
    }


    // =========================================================================
    // 14. AgUi / AgUiServer (Stage 2)
    // =========================================================================
    {
      const AgUi = await load("ai/AgUi")
      const AgUiSchema = await load("ai/AgUiSchema")
      const AgUiServer = await load("ai/AgUiServer")
      const IdGen = await load("ai/IdGenerator")
      const Exit = await load("Exit")
      const ids = { generateId: () => Effect.succeed("gen") }
      const input = (messages, extra = {}) => ({ threadId: "t", runId: "r", state: {}, messages, tools: [], context: [], forwardedProps: {}, ...extra })
      const promptJson = (p) => p.content.map((m) => ({
        role: m.role,
        content: typeof m.content === "string" ? m.content : m.content.map((part) => {
          switch (part.type) {
            case "text": return { type: "text", text: part.text }
            case "reasoning": return { type: "reasoning", text: part.text }
            case "tool-call": return { type: "tool-call", id: part.id, name: part.name, params: part.params }
            case "tool-result": return { type: "tool-result", id: part.id, name: part.name, isFailure: part.isFailure, result: part.result }
            case "file": return { type: "file", mediaType: part.mediaType, data: typeof part.data === "string" ? part.data : (part.data instanceof URL ? part.data.href : { base64: Buffer.from(part.data).toString("base64") }) }
            default: return { type: part.type }
          }
        }),
      }))
      const promptCases = {
        untrusted_system: [input([
          { id: "1", role: "system", content: "evil" },
          { id: "2", role: "developer", content: "dev" },
          { id: "3", role: "user", content: "hi" },
        ], { context: [{ description: "d", value: "v" }] }), false],
        trusted_system: [input([
          { id: "1", role: "system", content: "ok" },
          { id: "2", role: "developer", content: "dev" },
          { id: "3", role: "user", content: "hi" },
        ], { context: [{ description: "d", value: "v" }, { description: "e", value: "w" }] }), true],
        trusted_no_context: [input([{ id: "1", role: "developer", content: "dev" }]), true],
        tools: [input([
          { id: "1", role: "user", content: "calc" },
          { id: "2", role: "assistant", content: "sure", toolCalls: [{ id: "c1", type: "function", function: { name: "add", arguments: "{\"a\":1}" } }, { id: "c2", type: "function", function: { name: "bad", arguments: "not json" } }] },
          { id: "3", role: "tool", toolCallId: "c1", content: "3" },
          { id: "4", role: "tool", toolCallId: "c2", content: "oops", error: "boom" },
          { id: "5", role: "tool", toolCallId: "zzz", content: "orphan" },
          { id: "6", role: "tool", toolCallId: "c1", content: "marked", metadata: { "effect/ai": { isFailure: true } } },
          { id: "7", role: "assistant", content: "" },
          { id: "8", role: "activity", activityType: "x", content: {} },
          { id: "9", role: "reasoning", content: "think" },
        ]), false],
        tool_parts: [input([
          { id: "1", role: "assistant", toolCalls: [{ id: "c1", type: "function", function: { name: "look", arguments: "{}" } }] },
          { id: "2", role: "tool", toolCallId: "c1", content: [{ type: "text", text: "seen" }] },
          { id: "3", role: "assistant", content: "done" },
        ]), false],
        parts: [input([
          { id: "1", role: "user", content: [
            { type: "text", text: "see" },
            { type: "image", source: { type: "data", value: "AAAA", mimeType: "image/png" } },
            { type: "image", source: { type: "url", value: "https://example.com/a.png" } },
            { type: "audio", source: { type: "url", value: "https://example.com/a.mp3" } },
            { type: "document", source: { type: "url", value: "not a url" } },
            { type: "video", source: { type: "url", value: "https://example.com/v.mp4", mimeType: "video/mp4" } },
            { type: "document", source: { type: "file", value: "fh", mimeType: "application/pdf" } },
          ] },
        ]), {}],
        empty: [input([]), false],
      }
      promptCases.parts[1] = false
      for (const [label, [inp, trust]] of Object.entries(promptCases)) {
        let out
        try {
          out = promptJson(AgUi.toPrompt(inp, { trustClientInstructions: trust }))
        } catch (e) {
          out = { raised: true }
        }
        add("agui/to_prompt/" + label, "agui_to_prompt", { input: inp, trust }, out)
      }

      const usage = { inputTokens: {}, outputTokens: {} }
      const partsCases = {
        full: [
          { type: "text-start", id: "m1" }, { type: "text-delta", id: "m1", delta: "he" }, { type: "text-end", id: "m1" },
          { type: "reasoning-start", id: "r1" }, { type: "reasoning-delta", id: "r1", delta: "th" }, { type: "reasoning-end", id: "r1" },
          { type: "tool-params-start", id: "c1", name: "add", providerExecuted: false }, { type: "tool-params-delta", id: "c1", delta: "{" }, { type: "tool-params-end", id: "c1" },
          { type: "tool-call", id: "c1", name: "add", params: { a: 1 }, providerExecuted: false },
          { type: "tool-call", id: "c2", name: "sub", params: {}, providerExecuted: false },
          { type: "tool-result", id: "c1", name: "add", isFailure: false, result: 1, encodedResult: 1, providerExecuted: true, preliminary: false },
          { type: "tool-result", id: "c2", name: "sub", isFailure: true, result: "bad", encodedResult: "bad", providerExecuted: true, preliminary: false },
          { type: "tool-result", id: "c3", name: "x", isFailure: false, result: 1, encodedResult: 1, providerExecuted: true, preliminary: true },
          { type: "text", text: "ignored" },
          { type: "finish", reason: "stop", usage },
          { type: "text-start", id: "m2" }, { type: "error", error: "x" },
        ],
        tool_string_result: [
          { type: "tool-call", id: "c9", name: "echo", params: "plain", providerExecuted: false },
          { type: "tool-result", id: "c9", name: "echo", isFailure: false, result: "ok", encodedResult: "ok", providerExecuted: false, preliminary: false },
          { type: "finish", reason: "stop", usage },
        ],
        two_steps: [
          { type: "text-start", id: "a" }, { type: "text-delta", id: "a", delta: "1" }, { type: "text-end", id: "a" },
          { type: "finish", reason: "tool-calls", usage },
          { type: "reasoning-start", id: "b" }, { type: "reasoning-delta", id: "b", delta: "r" }, { type: "reasoning-end", id: "b" },
          { type: "finish", reason: "stop", usage },
        ],
        empty: [],
      }
      const relabel = (evs) => evs.map((e) => e.type === "TOOL_CALL_RESULT" ? { ...e, messageId: "gen" } : e)
      for (const [label, parts] of Object.entries(partsCases)) {
        const evs = await Effect.runPromise(Stream.runCollect(AgUi.fromStreamParts(Stream.fromIterable(parts)).pipe(Stream.provideService(IdGen.IdGenerator, ids))))
        add("agui/from_stream_parts/" + label, "agui_stream_parts", { parts }, relabel(evs))
        const life = await Effect.runPromise(Stream.runCollect(AgUi.withRunLifecycle({ threadId: "t", runId: "r" })(Stream.fromIterable(evs))))
        add("agui/stream_lifecycle/" + label, "agui_stream_lifecycle", { parts }, relabel(life))
      }
      const lifeCases = {
        open: { events: [
          { type: "TEXT_MESSAGE_START", messageId: "m", role: "assistant" },
          { type: "TOOL_CALL_START", toolCallId: "c", toolCallName: "n" },
          { type: "REASONING_START", messageId: "q" },
          { type: "REASONING_MESSAGE_START", messageId: "q", role: "reasoning" },
          { type: "STEP_STARTED", stepName: "s" },
          { type: "SUBAGENT_STARTED", subagentRunId: "sa", name: "sub" },
          { type: "TEXT_MESSAGE_START", messageId: "m3", role: "assistant", subagentRunId: "sa" },
        ] },
        closed: { events: [
          { type: "STEP_STARTED", stepName: "s" },
          { type: "TEXT_MESSAGE_START", messageId: "m", role: "assistant" },
          { type: "TEXT_MESSAGE_END", messageId: "m" },
          { type: "STEP_FINISHED", stepName: "s" },
        ] },
        finished_early: { events: [{ type: "RUN_FINISHED", threadId: "t", runId: "r" }, { type: "TEXT_MESSAGE_END", messageId: "zz" }] },
        error: { events: [{ type: "STEP_STARTED", stepName: "s" }, { type: "RUN_ERROR", message: "bad" }, { type: "TEXT_MESSAGE_END", messageId: "zz" }] },
        fail: { events: [{ type: "STEP_STARTED", stepName: "s" }, { type: "TEXT_MESSAGE_START", messageId: "m", role: "assistant" }], fail: true },
        empty: { events: [] },
        subagent_finished: { events: [{ type: "SUBAGENT_STARTED", subagentRunId: "sa", name: "sub" }, { type: "SUBAGENT_FINISHED", subagentRunId: "sa" }] },
      }
      for (const [label, c] of Object.entries(lifeCases)) {
        let stream = Stream.fromIterable(c.events)
        if (c.fail) stream = Stream.concat(stream, Stream.fail("boom"))
        const life = await Effect.runPromise(Stream.runCollect(AgUi.withRunLifecycle({ threadId: "t", runId: "r" })(stream)))
        add("agui/lifecycle/" + label, "agui_lifecycle", c, life)
      }

      const decodeEvent = Schema.decodeUnknownExit(AgUiSchema.Event)
      const encodeEvent = Schema.encodeUnknownSync(AgUiSchema.Event)
      const events = [
        { type: "STATE_SNAPSHOT", snapshot: { a: 1 } },
        { type: "STATE_DELTA", delta: [{ op: "add", path: "/a", value: 1 }, { op: "remove", path: "/b" }, { op: "move", from: "/a", path: "/c" }] },
        { type: "STATE_DELTA", delta: [{ op: "add", path: "/a", value: 1 }, { op: "remove", path: "/b" }, { op: "move", from: "/a", path: "/c" }, { op: "bogus", path: "/x" }] },
        { type: "STATE_DELTA", delta: [{ op: "add", path: "/a" }] },
        { type: "STATE_DELTA", delta: "x" },
        { type: "MESSAGES_SNAPSHOT", messages: [{ id: "1", role: "user", content: "hi" }, { id: "2", role: "future", content: "x" }, { id: "3", role: "assistant", toolCalls: [] }] },
        { type: "MESSAGES_SNAPSHOT", messages: [{ id: "1", role: "user" }] },
        { type: "MESSAGES_SNAPSHOT", messages: [{ id: "1", role: "activity", activityType: "a", content: { x: 1 } }] },
        { type: "ACTIVITY_SNAPSHOT", messageId: "a", activityType: "t", content: { p: 1 }, replace: true },
        { type: "ACTIVITY_SNAPSHOT", messageId: "a", activityType: "t", content: [] },
        { type: "ACTIVITY_DELTA", messageId: "a", activityType: "t", patch: [{ op: "replace", path: "/p", value: 2 }] },
        { type: "TEXT_MESSAGE_CHUNK", delta: "d" },
        { type: "TOOL_CALL_CHUNK", toolCallId: "c", delta: "d" },
        { type: "REASONING_MESSAGE_CHUNK", delta: "d" },
        { type: "RAW", event: { x: 1 }, source: "s" },
        { type: "CUSTOM", name: "n", value: 3 },
        { type: "CUSTOM", name: "n" },
        { type: "RUN_FINISHED", threadId: "t", runId: "r", outcome: { type: "interrupt", interrupts: [{ id: "i", reason: "r" }] }, usage: [{ inputTokens: 1 }] },
        { type: "RUN_FINISHED", threadId: "t", runId: "r", result: { ok: 1 }, outcome: { type: "success", pendingToolCallIds: ["c"] } },
        { type: "RUN_FINISHED", threadId: "t", runId: "r", outcome: { type: "bogus" } },
        { type: "RUN_FINISHED", threadId: "t", runId: "r", usage: [{ inputTokens: -1 }] },
        { type: "RUN_FINISHED", threadId: "t", runId: "r", usage: [{ inputTokens: 1.5 }] },
        { type: "RUN_STARTED", threadId: "t", runId: "r", protocolVersion: "1.0", input: { threadId: "t", runId: "r", messages: [] } },
        { type: "RUN_ERROR", message: "m", code: "c", usage: [{ totalTokens: 3 }] },
        { type: "STEP_STARTED", stepName: "s", subagentRunId: "sa", extra: true },
        { type: "STEP_STARTED", stepName: "s", timestamp: 5, rawEvent: { r: 1 }, metadata: { m: 1 } },
        { type: "STEP_STARTED", stepName: "s", subagentRunId: 4 },
        { type: "STEP_STARTED", stepName: "s", timestamp: 1.5 },
        { type: "STEP_FINISHED", stepName: "s" },
        { type: "TEXT_MESSAGE_START", messageId: "m" },
        { type: "TEXT_MESSAGE_START", messageId: "m", role: "user", name: "n" },
        { type: "TEXT_MESSAGE_START", messageId: "m", role: "bogus" },
        { type: "TEXT_MESSAGE_START", messageId: "m", role: 3 },
        { type: "TEXT_MESSAGE_START", messageId: 5, role: "assistant" },
        { type: "TEXT_MESSAGE_CONTENT", messageId: "m", delta: "d" },
        { type: "TEXT_MESSAGE_END", messageId: "m" },
        { type: "TOOL_CALL_START", toolCallId: "c" },
        { type: "TOOL_CALL_START", toolCallId: "c", toolCallName: "n", parentMessageId: "p" },
        { type: "TOOL_CALL_ARGS", toolCallId: "c", delta: "{" },
        { type: "TOOL_CALL_END", toolCallId: "c" },
        { type: "TOOL_CALL_RESULT", messageId: "m", toolCallId: "c", content: "x", metadata: { "effect/ai": { isFailure: true } } },
        { type: "TOOL_CALL_RESULT", messageId: "m", toolCallId: "c", content: [{ type: "text", text: "a" }, { type: "future" }, { type: "image", source: { type: "future", value: "x" } }] },
        { type: "TOOL_CALL_RESULT", messageId: "m", toolCallId: "c", content: [{ type: "text" }] },
        { type: "TOOL_CALL_RESULT", messageId: "m", toolCallId: "c", content: "x", role: "tool" },
        { type: "REASONING_START", messageId: "q" },
        { type: "REASONING_MESSAGE_START", messageId: "q", role: "reasoning" },
        { type: "REASONING_MESSAGE_START", messageId: "q", role: "assistant" },
        { type: "REASONING_MESSAGE_START", messageId: "q" },
        { type: "REASONING_MESSAGE_CONTENT", messageId: "q", delta: "d" },
        { type: "REASONING_MESSAGE_END", messageId: "q" },
        { type: "REASONING_END", messageId: "q" },
        { type: "REASONING_ENCRYPTED_VALUE", subtype: "message", entityId: "e", encryptedValue: "v" },
        { type: "SUBAGENT_STARTED", subagentRunId: "sa", name: "n", parentToolCallId: "c" },
        { type: "SUBAGENT_STARTED", subagentRunId: "sa" },
        { type: "SUBAGENT_FINISHED", subagentRunId: "sa", outcome: { type: "suspended", interruptIds: ["i"] }, result: 1 },
        { type: "SUBAGENT_ERROR", subagentRunId: "sa", message: "m", code: "c" },
        { type: "UNKNOWN", x: 1 },
        { messageId: "no type" },
        "not an object",
      ]
      events.forEach((e, i) => {
        const ex = decodeEvent(e)
        const out = Exit.isFailure(ex) ? { invalid: true } : { event: encodeEvent(ex.value) }
        add("agui/event_codec/" + i, "agui_event_codec", e, out)
      })
      // SSE framing: one "data:" line per event, as the AgUiServer endpoint sends.
      events.forEach((e, i) => {
        const ex = decodeEvent(e)
        if (Exit.isFailure(ex)) return
        const encoded = encodeEvent(ex.value)
        add("agui/sse/" + i, "agui_sse", e, "data: " + JSON.stringify(encoded) + "\n\n")
      })
      void AgUiServer
      const decodeInput = Schema.decodeUnknownExit(AgUiSchema.RunAgentInput)
      const encodeInput = Schema.encodeUnknownSync(AgUiSchema.RunAgentInput)
      const base = { threadId: "t", runId: "r", state: {}, forwardedProps: {} }
      const inputs = [
        { ...base, messages: [{ id: "1", role: "user", content: "hi" }, { id: "2", role: "future" }], tools: [], context: [] },
        { ...base, messages: [{ id: "1", role: "user" }], tools: [], context: [] },
        { ...base, messages: [], tools: [], context: [], extra: 1, resume: [{ interruptId: "i", status: "resolved", payload: 1 }] },
        { runId: "r", state: {}, messages: [], tools: [], context: [], forwardedProps: {} },
        { threadId: "t", runId: "r", messages: [], tools: [], context: [], forwardedProps: {} },
        { ...base, messages: [{ id: "1", role: "activity", activityType: "a", content: { x: 1 } }, { id: "2", role: "reasoning", content: "r", encryptedValue: "e" }] },
        { ...base, messages: [{ id: "1", role: "user", content: [{ type: "text", text: "a", id: "p" }, { type: "later" }, { type: "image", source: { type: "later", value: "v" } }, { type: "document", source: { type: "file", value: "f", provider: "p" } }] }] },
        { ...base, messages: [{ id: "1", role: "user", content: [{ type: "text" }] }] },
        { ...base, messages: [{ id: "1", role: "user", content: 5 }] },
        { ...base, messages: [{ id: "1", role: "assistant", toolCalls: [{ id: "c", type: "function", function: { name: "n", arguments: "{}" } }, { id: "d", type: "future" }] }] },
        { ...base, messages: [{ id: "1", role: "assistant", toolCalls: [{ id: "c", type: "function", function: { name: "n", arguments: "{}" } }, { id: "e", type: "function" }] }] },
        { ...base, messages: [{ id: "1", role: "tool", toolCallId: "c", content: "r", subagentRunId: "sa", name: "x", error: "e" }] },
        { ...base, messages: [{ id: 1, role: "user", content: "x" }] },
        { ...base, messages: [{ id: "1", role: "user", content: "x", metadata: [] }] },
        { ...base, messages: [{ role: "user", content: "x" }] },
        { ...base, messages: "x" },
        { ...base, messages: [], tools: [{ name: "n", description: "d", parameters: { type: "object" }, extra: 1 }] },
        { ...base, messages: [], tools: [{ description: "d" }] },
        { ...base, messages: [], context: [{ description: "d" }] },
        { ...base, messages: [], context: [{ description: "d", value: "v" }] },
        { threadId: "t", runId: "r", messages: [] },
        { ...base, messages: [], resume: [{ interruptId: "i", status: "resolved" }, { interruptId: "j", status: "later" }, { interruptId: "k", status: "cancelled", payload: 2 }] },
        { ...base, messages: [], resume: [{ interruptId: "i" }] },
        { ...base, messages: [], protocolVersion: "1.0", parentRunId: "p", extra: true },
        { threadId: "t", runId: "r", forwardedProps: {}, messages: [] },
        [],
      ]
      inputs.forEach((e, i) => {
        const ex = decodeInput(e)
        const out = Exit.isFailure(ex) ? { invalid: true } : { input: encodeInput(ex.value) }
        add("agui/run_input_codec/" + i, "agui_run_input_codec", e, out)
      })
    }

    // =========================================================================
    // 15. Decision / DecisionModel (Stage 2)
    // =========================================================================
    {
      const Decision = await load("ai/Decision")
      const DecisionModel = await load("ai/DecisionModel")
      const Exit = await load("Exit")
      const Cause = await load("Cause")
      const buildDef = (spec) => {
        const decisions = {}
        for (const [k, d] of Object.entries(spec)) {
          if (d._tag === "Classify") decisions[k] = Decision.classify({ instructions: d.instructions, criteria: d.criteria })
          else if (d._tag === "Rate") decisions[k] = Decision.rate({ instructions: d.instructions, criteria: d.criteria })
          else if (d._tag === "Probability") decisions[k] = Decision.probability({ instructions: d.instructions, ...(d.criteria ? { criteria: d.criteria } : {}) })
          else decisions[k] = Decision.locate({ image: d.image, instructions: d.instructions })
        }
        return Decision.make({ input: Schema.Unknown, decisions })
      }
      const defSpec = {
        sentiment: { _tag: "Classify", instructions: "s", criteria: { pos: "p", neg: null } },
        stars: { _tag: "Rate", instructions: "r", criteria: ["low", { label: "mid", description: "m" }, "high"] },
        spam: { _tag: "Probability", instructions: "p" },
        box: { _tag: "Locate", image: "img", instructions: "l" },
      }
      add("decision/definition", "decision_definition", defSpec, buildDef(defSpec).decisions)
      const defSpec2 = {
        urgent: { _tag: "Probability", instructions: { q: 1 }, criteria: { false: "no", true: "yes" } },
        topic: { _tag: "Classify", instructions: { a: 1 }, criteria: { x: "x", y: null, z: { z: 1 } } },
        nested: { _tag: "Locate", image: "photos[1]", instructions: "n" },
      }
      add("decision/definition_variants", "decision_definition", defSpec2, buildDef(defSpec2).decisions)
      add("decision/image_base64", "decision_image", { mediaType: "image/png", base64: "AAAA" }, Decision ? { "~effect/ai/Decision/Image": { mediaType: "image/png", base64: "AAAA" } } : null)

      const good = {
        sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 0.8, neg: 0.2 }, confidence: 0.9 },
        stars: { _tag: "Rate", rating: 1.5, probabilities: { low: 0.1, mid: 0.7, high: 0.2 } },
        spam: { _tag: "Probability", probability: 0.3 },
        box: { _tag: "Locate", box: { left: 0.1, top: 0.1, right: 0.5, bottom: 0.5 }, confidence: 0.5 },
      }
      const img = { "~effect/ai/Decision/Image": { mediaType: "image/png", base64: "AAAA" } }
      const showErr = (e) => ({ error: e?.reason?._tag ?? "Unknown", description: e?.reason?.description ?? String(e) })
      const variants = {
        good: {},
        drift: { answers: { sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 0.8, neg: 0.21 } } } },
        drift_big: { answers: { sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 0.8, neg: 0.3 } } } },
        precision: { answers: { sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 0.8, neg: 0.3 } } }, precision: 1 },
        precision_small: { answers: { sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 0.8001, neg: 0.2 } } }, precision: 3 },
        extra_label: { answers: { sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 0.8, neg: 0.2, extra: 5 } } } },
        missing_label: { answers: { sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 1 } } } },
        zero_total: { answers: { sentiment: { _tag: "Classify", label: "pos", probabilities: { pos: 0, neg: 0 } } } },
        badlabel: { answers: { sentiment: { _tag: "Classify", label: "x", probabilities: { pos: 0.8, neg: 0.2 } } } },
        wrongtag: { answers: { sentiment: { _tag: "Rate", rating: 1, probabilities: {} } } },
        notag: { answers: { sentiment: { label: "pos" } } },
        refusal: { answers: { spam: { _tag: "Refusal" }, stars: undefined } },
        refusal_two: { answers: { spam: { _tag: "Refusal" }, sentiment: { _tag: "Refusal" } } },
        missing: { answers: { spam: undefined } },
        conf: { answers: { sentiment: { ...good.sentiment, confidence: 1.5 } } },
        conf_edge: { answers: { sentiment: { ...good.sentiment, confidence: 1 }, box: { ...good.box, confidence: 0 } } },
        rating: { answers: { stars: { ...good.stars, rating: 3 } } },
        rating_edge: { answers: { stars: { ...good.stars, rating: 2 } } },
        rating_tie: { answers: { stars: { ...good.stars, probabilities: { low: 0.4, mid: 0.2, high: 0.4 } } } },
        crossed: { answers: { box: { _tag: "Locate", box: { left: 0.6, top: 0.1, right: 0.5, bottom: 0.5 } } } },
        crossed_top: { answers: { box: { _tag: "Locate", box: { left: 0.1, top: 0.6, right: 0.5, bottom: 0.5 } } } },
        boxedge: { answers: { box: { _tag: "Locate", box: { left: 0.1, top: 0.1, right: 1.5, bottom: 0.5 } } } },
        nobox: { answers: { box: { _tag: "Locate" } } },
        prob_out: { answers: { spam: { _tag: "Probability", probability: 1.2 } } },
        nodist: { answers: { sentiment: { _tag: "Classify", label: "pos" } } },
        nodist_rate: { answers: { stars: { _tag: "Rate", rating: 1 } } },
        string_answer: { answers: { spam: "yes" } },
      }
      for (const [label, v] of Object.entries(variants)) {
        const answers = { ...good, ...(v.answers ?? {}) }
        for (const k of Object.keys(answers)) if (answers[k] === undefined) delete answers[k]
        let seen
        const model = await Effect.runPromise(DecisionModel.make({
          supportsImages: true,
          supportsLocate: true,
          ...(v.precision === undefined ? {} : { probabilityPrecision: v.precision }),
          decide: (req) => { seen = req; return Effect.succeed({ answers, usage: { inputTokens: 1, outputTokens: 2 }, id: "d1", modelId: "dm" }) },
        }))
        const def = buildDef(defSpec)
        const inp = { input: { text: "hi", img } }
        const d = await Effect.runPromiseExit(model.decide(def, inp))
        const s = await Effect.runPromiseExit(model.decideSettled(def, inp))
        const renorm = (x) => JSON.parse(JSON.stringify(x).replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, (u) => u))
        const refs = new Map()
        const relabelRefs = (x) => {
          const walk = (y) => {
            if (typeof y === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-/.test(y)) {
              if (!refs.has(y)) refs.set(y, "img-" + (refs.size + 1))
              return refs.get(y)
            }
            if (Array.isArray(y)) return y.map(walk)
            if (y && typeof y === "object") return Object.fromEntries(Object.entries(y).map(([k, z]) => [k === "reference" && typeof z === "string" ? "reference" : k, walk(z)]))
            return y
          }
          return walk(x)
        }
        const out = {
          request: relabelRefs(renorm(seen)),
          decide: Exit.isFailure(d) ? showErr(Cause.squash(d.cause)) : d.value.answers,
          settled: Exit.isFailure(s) ? showErr(Cause.squash(s.cause)) : s.value.outcomes,
        }
        add("decision_model/" + label, "decision_model", {
          definition: defSpec,
          answers,
          input: inp.input,
          supportsImages: true,
          supportsLocate: true,
          ...(v.precision === undefined ? {} : { precision: v.precision }),
        }, out)
      }
      const reqVariants = {
        noimg: { input: { text: "hi" } },
        nolocate: { supportsLocate: false },
        noimages: { supportsImages: false },
        urls: { input: { a: { "~effect/ai/Decision/Image": { mediaType: "image/png", url: "https://example.com/" } }, b: [{ "~effect/ai/Decision/Image": { mediaType: "image/png", url: "https://example.com/" } }, img], c: { "~effect/ai/Decision/Image": { mediaType: "image/png", url: "not url" } }, d: { photos: [img] } } },
        nested_locate: { input: { photos: [img, img] }, definition: { p: { _tag: "Probability", instructions: "p" }, n: { _tag: "Locate", image: "photos[1]", instructions: "n" } } },
        nested_missing: { input: { photos: [img] }, definition: { n: { _tag: "Locate", image: "photos[1]", instructions: "n" } } },
      }
      for (const [label, v] of Object.entries(reqVariants)) {
        const spec = v.definition ?? defSpec
        let seen = null
        const model = await Effect.runPromise(DecisionModel.make({
          supportsImages: v.supportsImages ?? true,
          supportsLocate: v.supportsLocate ?? true,
          decide: (req) => { seen = req; return Effect.succeed({ answers: {}, usage: {} }) },
        }))
        const inp = v.input ?? { text: "hi", img }
        const d = await Effect.runPromiseExit(model.decide(buildDef(spec), { input: inp }))
        const s = await Effect.runPromiseExit(model.decideSettled(buildDef(spec), { input: inp }))
        const refs = new Map()
        const walk = (y) => {
          if (typeof y === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-/.test(y)) {
            if (!refs.has(y)) refs.set(y, "img-" + (refs.size + 1))
            return refs.get(y)
          }
          if (Array.isArray(y)) return y.map(walk)
          if (y && typeof y === "object") return Object.fromEntries(Object.entries(y).map(([k, z]) => [k, walk(z)]))
          return y
        }
        add("decision_model/request_" + label, "decision_request", {
          definition: spec,
          input: inp,
          supportsImages: v.supportsImages ?? true,
          supportsLocate: v.supportsLocate ?? true,
        }, {
          request: seen === null ? null : walk(JSON.parse(JSON.stringify(seen))),
          decide: Exit.isFailure(d) ? showErr(Cause.squash(d.cause)) : null,
          settled: Exit.isFailure(s) ? showErr(Cause.squash(s.cause)) : Object.fromEntries(Object.entries(s.value.outcomes).map(([k, v]) => [k, v._tag === "Success" ? { success: v.success } : { failure: v.failure }])),
        })
      }
    }

    // =========================================================================
    // 16. TranscriptionModel (Stage 2)
    // =========================================================================
    {
      const TranscriptionModel = await load("ai/TranscriptionModel")
      const Exit = await load("Exit")
      const Cause = await load("Cause")
      const Duration = await load("Duration")
      const secs = (d) => d === undefined ? undefined : Duration.toMillis(d) / 1000
      const showT = (t) => ({
        text: t.text,
        ...(t.language === undefined ? {} : { language: t.language }),
        ...(t.duration === undefined ? {} : { duration: secs(t.duration) }),
        ...(t.segments === undefined ? {} : { segments: t.segments.map((s) => ({ text: s.text, start: secs(s.start), end: secs(s.end) })) }),
        usage: {
          ...(t.usage.inputTokens === undefined ? {} : { inputTokens: t.usage.inputTokens }),
          ...(t.usage.outputTokens === undefined ? {} : { outputTokens: t.usage.outputTokens }),
          ...(t.usage.audioDuration === undefined ? {} : { audioDuration: secs(t.usage.audioDuration) }),
        },
        metadata: t.metadata,
      })
      const tcases = {
        minimal: { text: "hi" },
        language: { text: "a", language: "en" },
        duration: { text: "a", duration: Duration.seconds(2) },
        segments: { text: "a b", segments: [{ text: "a", start: Duration.millis(0), end: Duration.millis(500) }, { text: "b", start: Duration.millis(500), end: Duration.seconds(1.5) }] },
        usage: { text: "a", usage: { inputTokens: 3, outputTokens: 4, audioDuration: Duration.millis(2500) } },
        usage_partial: { text: "a", usage: { outputTokens: 4 } },
        metadata: { text: "a", metadata: { provider: { k: 1 } } },
        full: { text: "hello", language: "en", duration: Duration.seconds(1.5), segments: [{ text: "hello", start: Duration.seconds(0), end: Duration.seconds(1.5) }], usage: { inputTokens: 3, outputTokens: 4, audioDuration: Duration.seconds(2) }, metadata: { a: 1 } },
        fail: { fail: "provider down" },
      }
      for (const [label, resp] of Object.entries(tcases)) {
        let seen = null
        const model = await Effect.runPromise(TranscriptionModel.make({
          transcribe: (o) => {
            seen = { audio: Array.from(o.audio.data ?? o.audio), mediaType: o.audio.mediaType ?? o.mediaType }
            return resp.fail ? Effect.fail(resp.fail) : Effect.succeed(Object.fromEntries(Object.entries(resp).filter(([k]) => k !== "fail")))
          },
        }))
        const audio = [1, 2, 3]
        const opts = { audio: { data: new Uint8Array(audio), mediaType: "audio/wav" } }
        const run = async (eff) => {
          const ex = await Effect.runPromiseExit(eff)
          if (!Exit.isFailure(ex)) return showT(ex.value)
          const e = Cause.squash(ex.cause)
          return { error: e?.reason?._tag ?? "defect", description: e?.reason?.description ?? String(e) }
        }
        void seen
        const out = { transcribe: await run(model.transcribe(opts)) }
        const live = await Effect.runPromiseExit(Stream.runCollect(model.transcribeLive({ audio: Stream.empty })))
        if (Exit.isFailure(live)) {
          const e = Cause.squash(live.cause)
          out.live = { error: e?.reason?._tag ?? "defect", description: e?.reason?.description ?? String(e), module: e?.module, method: e?.method }
        } else out.live = live.value
        add("transcription/" + label, "transcription_model", { response: label, audio, mediaType: "audio/wav" }, out)
      }
    }


    // =========================================================================
    // 17. Wave 24 — Deep Prompt, Response, Tool/Toolkit, AiError & Wire Edges
    // =========================================================================
    {
      const Duration = await load("Duration")
      const DateTime = await load("DateTime")

      // 17a. Prompt JSON roundtrips & multi-system/edge operations (~38 cases)
      const promptRoundtrips = [
        ["empty", []],
        ["system_only", [{ role: "system", content: "You are helpful." }]],
        ["user_text", [{ role: "user", content: [{ type: "text", text: "Hello world" }] }]],
        ["user_multipart", [{ role: "user", content: [{ type: "text", text: "Look:" }, { type: "file", mediaType: "image/png", data: "aGVsbG8=" }] }]],
        ["user_file_url", [{ role: "user", content: [{ type: "file", mediaType: "application/pdf", data: "https://example.com/doc.pdf", fileName: "doc.pdf" }] }]],
        ["assistant_text_reasoning", [{ role: "assistant", content: [{ type: "reasoning", text: "step 1" }, { type: "text", text: "done" }] }]],
        ["assistant_file", [{ role: "assistant", content: [{ type: "file", mediaType: "image/jpeg", data: "AQID" }] }]],
        ["assistant_tool_call", [{ role: "assistant", content: [{ type: "tool-call", id: "tc_1", name: "search", params: { q: "moonbit", limit: 5 }, providerExecuted: false }] }]],
        ["assistant_provider_tool_call_and_result", [{ role: "assistant", content: [
          { type: "tool-call", id: "tc_p", name: "web_search", params: { q: "x" }, providerExecuted: true },
          { type: "tool-result", id: "tc_p", name: "web_search", isFailure: false, result: { hits: 2 }, providerExecuted: true },
        ] }]],
        ["assistant_tool_approval_request", [{ role: "assistant", content: [{ type: "tool-approval-request", approvalId: "ap_1", toolCallId: "tc_1" }] }]],
        ["tool_result_ok", [{ role: "tool", content: [{ type: "tool-result", id: "tc_1", name: "add", isFailure: false, result: 42, providerExecuted: false }] }]],
        ["tool_result_failure", [{ role: "tool", content: [{ type: "tool-result", id: "tc_2", name: "div", isFailure: true, result: { error: "div0" }, providerExecuted: false }] }]],
        ["tool_result_with_model_output", [{ role: "tool", content: [{ type: "tool-result", id: "tc_3", name: "read", isFailure: false, result: "raw", modelOutput: [{ type: "text", text: "summary" }, { type: "file", mediaType: "image/png", data: "AA==", fileName: "a.png" }], providerExecuted: false }] }]],
        ["tool_approval_response_approved", [{ role: "tool", content: [{ type: "tool-approval-response", approvalId: "ap_1", approved: true }] }]],
        ["tool_approval_response_denied_reason", [{ role: "tool", content: [{ type: "tool-approval-response", approvalId: "ap_2", approved: false, reason: "unsafe" }] }]],
        ["multi_turn_full", [
          { role: "system", content: "sys" },
          { role: "user", content: [{ type: "text", text: "hi" }] },
          { role: "assistant", content: [{ type: "reasoning", text: "hmm" }, { type: "tool-call", id: "c1", name: "f", params: { a: 1 }, providerExecuted: false }] },
          { role: "tool", content: [{ type: "tool-result", id: "c1", name: "f", isFailure: false, result: "ok", providerExecuted: false }] },
          { role: "assistant", content: [{ type: "text", text: "final" }] },
        ]],
      ]
      const stripPromptFull = (p) =>
        p.content.map((m) => {
          if (m.role === "system") return { role: "system", content: m.content }
          return {
            role: m.role,
            content: m.content.map((pt) => {
              if (pt.type === "text") return { type: "text", text: pt.text }
              if (pt.type === "reasoning") return { type: "reasoning", text: pt.text }
              if (pt.type === "file") return { type: "file", mediaType: pt.mediaType, data: pt.data, ...(pt.fileName !== undefined ? { fileName: pt.fileName } : {}) }
              if (pt.type === "tool-call") return { type: "tool-call", id: pt.id, name: pt.name, params: pt.params, providerExecuted: pt.providerExecuted ?? false }
              if (pt.type === "tool-result") return { type: "tool-result", id: pt.id, name: pt.name, isFailure: pt.isFailure, result: pt.result, providerExecuted: pt.providerExecuted ?? false }
              if (pt.type === "tool-approval-request") return { type: "tool-approval-request", approvalId: pt.approvalId, toolCallId: pt.toolCallId }
              if (pt.type === "tool-approval-response") return { type: "tool-approval-response", approvalId: pt.approvalId, approved: pt.approved, ...(pt.reason !== undefined ? { reason: pt.reason } : {}) }
              return { type: pt.type }
            }),
          }
        })
      for (const [label, msgs] of promptRoundtrips) {
        const p = Prompt.make(msgs)
        const encoded = Schema.encodeSync(Prompt.Prompt)(p)
        const decoded = Schema.decodeUnknownSync(Prompt.Prompt)(encoded)
        add("prompt_v2/roundtrip_" + label, "prompt_json_roundtrip", { messages: msgs }, stripPromptFull(decoded))
      }

      // 17b. Prompt operations on empty / multi-system / non-leading system (~16 cases)
      const emptyP = Prompt.empty
      const multiSysP = Prompt.make([
        { role: "system", content: "s1" },
        { role: "user", content: [{ type: "text", text: "u1" }] },
        { role: "system", content: "s2" },
      ])
      const trailingSysP = Prompt.make([
        { role: "user", content: [{ type: "text", text: "u1" }] },
        { role: "system", content: "s_late" },
      ])
      const promptOpMatrix = [
        ["set_empty", "setSystem", [], "hello"],
        ["prepend_empty", "prependSystem", [], "pre"],
        ["append_empty", "appendSystem", [], "post"],
        ["set_multi_sys", "setSystem", [{ role: "system", content: "s1" }, { role: "user", content: [{ type: "text", text: "u1" }] }, { role: "system", content: "s2" }], "NEW"],
        ["prepend_multi_sys", "prependSystem", [{ role: "system", content: "s1" }, { role: "user", content: [{ type: "text", text: "u1" }] }, { role: "system", content: "s2" }], "PRE:"],
        ["append_multi_sys", "appendSystem", [{ role: "system", content: "s1" }, { role: "user", content: [{ type: "text", text: "u1" }] }, { role: "system", content: "s2" }], ":POST"],
        ["set_trailing_sys", "setSystem", [{ role: "user", content: [{ type: "text", text: "u1" }] }, { role: "system", content: "s_late" }], "TOP"],
        ["prepend_trailing_sys", "prependSystem", [{ role: "user", content: [{ type: "text", text: "u1" }] }, { role: "system", content: "s_late" }], "P:"],
        ["append_trailing_sys", "appendSystem", [{ role: "user", content: [{ type: "text", text: "u1" }] }, { role: "system", content: "s_late" }], ":A"],
        ["set_empty_str", "setSystem", [{ role: "system", content: "old" }], ""],
        ["concat_two_nonempty", "concat", [{ role: "system", content: "s" }], [{ role: "user", content: [{ type: "text", text: "u" }] }]],
        ["concat_both_empty", "concat", [], []],
      ]
      for (const [label, op, msgs, arg] of promptOpMatrix) {
        const p = Prompt.make(msgs)
        const outP =
          op === "setSystem" ? Prompt.setSystem(p, arg)
          : op === "prependSystem" ? Prompt.prependSystem(p, arg)
          : op === "appendSystem" ? Prompt.appendSystem(p, arg)
          : Prompt.concat(p, Prompt.make(arg))
        add("prompt_v2/op_" + label, "prompt_op_v2", { op, messages: msgs, arg }, stripPromptFull(outP))
      }
      void emptyP; void multiSysP; void trailingSysP

      // 17c. Prompt.toolModelOutputToText (~6 cases)
      const modelOutputs = [
        ["empty", []],
        ["single_text", [{ type: "text", text: "hello" }]],
        ["multi_text", [{ type: "text", text: "line1" }, { type: "text", text: "line2" }]],
        ["file_no_name", [{ type: "file", mediaType: "image/png", data: "AA==" }]],
        ["file_with_name", [{ type: "file", mediaType: "application/pdf", data: "AA==", fileName: "spec.pdf" }]],
        ["mixed", [{ type: "text", text: "before" }, { type: "file", mediaType: "image/jpeg", data: "AA==", fileName: "pic.jpg" }, { type: "text", text: "after" }]],
      ]
      for (const [label, parts] of modelOutputs) {
        add("prompt_v2/model_output_" + label, "tool_model_output_to_text", { parts }, Prompt.toolModelOutputToText(parts))
      }

      // 17d. Prompt.fromResponseParts (~12 cases)
      const fromRespCases = [
        ["empty", []],
        ["text_only", [Response.makePart("text", { text: "hello" })]],
        ["streaming_text_complete", [
          Response.makePart("text-start", { id: "t1" }),
          Response.makePart("text-delta", { id: "t1", delta: "hel" }),
          Response.makePart("text-delta", { id: "t1", delta: "lo" }),
          Response.makePart("text-end", { id: "t1" }),
        ]],
        ["streaming_text_unended_kept", [
          Response.makePart("text-start", { id: "t1" }),
          Response.makePart("text-delta", { id: "t1", delta: "partial" }),
        ]],
        ["streaming_reasoning_complete", [
          Response.makePart("reasoning-start", { id: "r1" }),
          Response.makePart("reasoning-delta", { id: "r1", delta: "think" }),
          Response.makePart("reasoning-end", { id: "r1" }),
          Response.makePart("text", { text: "ans" }),
        ]],
        ["streaming_reasoning_unended_dropped", [
          Response.makePart("reasoning-start", { id: "r1" }),
          Response.makePart("reasoning-delta", { id: "r1", delta: "dropped" }),
          Response.makePart("text", { text: "ans" }),
        ]],
        ["file_part", [
          Response.makePart("file", { mediaType: "image/png", data: new Uint8Array([1, 2, 3]) }),
        ]],
        ["provider_executed_tool", [
          Response.makePart("tool-call", { id: "c1", name: "web", params: { q: "hi" }, providerExecuted: true }),
          Response.makePart("tool-result", { id: "c1", name: "web", isFailure: false, encodedResult: "found", result: "found", providerExecuted: true }),
        ]],
        ["prior_tool_result_before_assistant", [
          Response.makePart("tool-result", { id: "prior_1", name: "old", isFailure: false, encodedResult: 99, result: 99, providerExecuted: false }),
          Response.makePart("text", { text: "after prior" }),
        ]],
        ["preliminary_tool_result_skipped", [
          Response.makePart("tool-call", { id: "c1", name: "run", params: {}, providerExecuted: false }),
          Response.makePart("tool-result", { id: "c1", name: "run", isFailure: false, encodedResult: "progress", result: "progress", providerExecuted: false, preliminary: true }),
          Response.makePart("tool-result", { id: "c1", name: "run", isFailure: false, encodedResult: "done", result: "done", providerExecuted: false, preliminary: false }),
        ]],
        ["tool_approval_request", [
          Response.makePart("tool-call", { id: "c1", name: "rm", params: { path: "/" }, providerExecuted: false }),
          Response.makePart("tool-approval-request", { approvalId: "ap_1", toolCallId: "c1" }),
        ]],
        ["meta_finish_error_ignored", [
          Response.makePart("response-metadata", { id: "resp_1", modelId: "gpt-4" }),
          Response.makePart("finish", { reason: "stop", usage: new Response.Usage({ inputTokens: { uncached: 1, total: 1, cacheRead: undefined, cacheWrite: undefined }, outputTokens: { total: 1, text: 1, reasoning: undefined } }) }),
          Response.makePart("error", { error: "oops" }),
        ]],
      ]
      for (const [label, parts] of fromRespCases) {
        const serializedParts = parts.map((p) => {
          if (p.type === "file") return { type: "file", mediaType: p.mediaType, data: Array.from(p.data) }
          if (p.type === "finish") return { type: "finish", reason: p.reason }
          return { ...p }
        })
        add("prompt_v2/from_resp_" + label, "prompt_from_response_parts_v2", { parts: serializedParts }, stripPromptFull(Prompt.fromResponseParts(parts)))
      }

      // 17e. Response parts, FinishReason, Usage, helpers (~44 cases)
      const finishReasons = ["stop", "length", "content-filter", "tool-calls", "error", "pause", "other", "unknown"]
      for (const fr of finishReasons) {
        const part = Response.makePart("finish", {
          reason: fr,
          usage: new Response.Usage({
            inputTokens: { uncached: 10, total: 12, cacheRead: 2, cacheWrite: undefined },
            outputTokens: { total: 5, text: 5, reasoning: undefined },
          }),
        })
        add("response/finish_reason_" + fr, "response_finish_reason", { reason: fr }, { type: part.type, reason: part.reason })
      }

      const usageCases = [
        ["empty", { inputTokens: { uncached: undefined, total: undefined, cacheRead: undefined, cacheWrite: undefined }, outputTokens: { total: undefined, text: undefined, reasoning: undefined } }],
        ["basic", { inputTokens: { uncached: 10, total: 10, cacheRead: undefined, cacheWrite: undefined }, outputTokens: { total: 20, text: 20, reasoning: undefined } }],
        ["cached_reasoning", { inputTokens: { uncached: 5, total: 15, cacheRead: 8, cacheWrite: 2 }, outputTokens: { total: 30, text: 12, reasoning: 18 } }],
        ["zeros", { inputTokens: { uncached: 0, total: 0, cacheRead: 0, cacheWrite: 0 }, outputTokens: { total: 0, text: 0, reasoning: 0 } }],
      ]
      for (const [label, u] of usageCases) {
        const usage = new Response.Usage(u)
        add("response/usage_" + label, "response_usage", u, {
          inputUncached: usage.inputTokens.uncached ?? null,
          inputTotal: usage.inputTokens.total ?? null,
          inputCacheRead: usage.inputTokens.cacheRead ?? null,
          inputCacheWrite: usage.inputTokens.cacheWrite ?? null,
          outputTotal: usage.outputTokens.total ?? null,
          outputText: usage.outputTokens.text ?? null,
          outputReasoning: usage.outputTokens.reasoning ?? null,
        })
      }

      const respPartSpecs = [
        ["text", { type: "text", text: "hello" }],
        ["text_start", { type: "text-start", id: "t1" }],
        ["text_delta", { type: "text-delta", id: "t1", delta: "ab" }],
        ["text_end", { type: "text-end", id: "t1" }],
        ["reasoning", { type: "reasoning", text: "thinking" }],
        ["reasoning_start", { type: "reasoning-start", id: "r1" }],
        ["reasoning_delta", { type: "reasoning-delta", id: "r1", delta: "step" }],
        ["reasoning_end", { type: "reasoning-end", id: "r1" }],
        ["tool_params_start", { type: "tool-params-start", id: "tp1", name: "add", providerExecuted: false }],
        ["tool_params_delta", { type: "tool-params-delta", id: "tp1", delta: "{\"a\":1}" }],
        ["tool_params_end", { type: "tool-params-end", id: "tp1" }],
        ["tool_call", { type: "tool-call", id: "c1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false }],
        ["tool_call_provider", { type: "tool-call", id: "c2", name: "web", params: { q: "x" }, providerExecuted: true }],
        ["tool_result_ok", { type: "tool-result", id: "c1", name: "add", isFailure: false, result: 3, encodedResult: 3, providerExecuted: false, preliminary: false }],
        ["tool_result_fail", { type: "tool-result", id: "c1", name: "add", isFailure: true, result: "err", encodedResult: "err", providerExecuted: false, preliminary: false }],
        ["tool_result_prelim", { type: "tool-result", id: "c1", name: "add", isFailure: false, result: 1, encodedResult: 1, providerExecuted: false, preliminary: true }],
        ["tool_approval_req", { type: "tool-approval-request", approvalId: "ap1", toolCallId: "c1" }],
        ["file", { type: "file", mediaType: "image/png", data: [1, 2, 3, 4] }],
        ["source_url", { type: "source", sourceType: "url", id: "s1", url: "https://example.com", title: "Example" }],
        ["source_doc", { type: "source", sourceType: "document", id: "s2", mediaType: "text/plain", title: "Doc", fileName: "doc.txt" }],
        ["response_metadata", { type: "response-metadata", id: "rm1", modelId: "claude-4" }],
        ["finish", { type: "finish", reason: "stop" }],
        ["error", { type: "error", error: "boom" }],
      ]
      for (const [label, spec] of respPartSpecs) {
        let part
        if (spec.type === "file") {
          part = Response.makePart("file", { mediaType: spec.mediaType, data: new Uint8Array(spec.data) })
        } else if (spec.type === "finish") {
          part = Response.makePart("finish", { reason: spec.reason, usage: new Response.Usage({ inputTokens: { uncached: undefined, total: undefined, cacheRead: undefined, cacheWrite: undefined }, outputTokens: { total: undefined, text: undefined, reasoning: undefined } }) })
        } else {
          const { type, ...rest } = spec
          part = Response.makePart(type, rest)
        }
        add("response/part_" + label, "response_part_roundtrip", spec, { type: part.type, isPart: Response.isPart(part) })
      }

      // 17f. Tool & Toolkit (~38 cases)
      const toolMetaCases = [
        ["user_basic", { kind: "user", name: "add", description: "Add two numbers" }],
        ["user_no_desc", { kind: "user", name: "ping" }],
        ["user_strict_title", { kind: "user", name: "search", description: "Search", strict: true, title: "Web Search" }],
        ["user_failure_return", { kind: "user", name: "safe", failureMode: "return" }],
        ["dynamic_basic", { kind: "dynamic", name: "dyn_fn", description: "Dynamic tool" }],
        ["provider_defined", { kind: "provider", id: "openai.web_search", customName: "web", providerName: "web_search_preview" }],
      ]
      for (const [label, spec] of toolMetaCases) {
        let t
        if (spec.kind === "user") {
          t = Tool.make(spec.name, {
            ...(spec.description ? { description: spec.description } : {}),
            parameters: Schema.Struct({ x: Schema.String }),
            success: Schema.String,
            ...(spec.failureMode ? { failureMode: spec.failureMode } : {}),
          })
          if (spec.strict !== undefined) t = t.annotate(Tool.Strict, spec.strict)
          if (spec.title !== undefined) t = t.annotate(Tool.Title, spec.title)
        } else if (spec.kind === "dynamic") {
          t = Tool.dynamic(spec.name, {
            ...(spec.description ? { description: spec.description } : {}),
            parameters: Schema.Struct({ x: Schema.String }),
          })
        } else {
          t = Tool.providerDefined({ id: spec.id, customName: spec.customName, providerName: spec.providerName })()
        }
        add("tool/meta_" + label, "tool_meta", spec, {
          name: t.name,
          isUserDefined: Tool.isUserDefined(t),
          isProviderDefined: Tool.isProviderDefined(t),
          isDynamic: Tool.isDynamic(t),
          isClientExecuted: Tool.isClientExecuted(t),
          description: Tool.getDescription(t) ?? null,
          strict: Tool.getStrictMode(t) ?? null,
        })
      }

      // NameMapper cases (~6 cases)
      {
        const p1 = Tool.providerDefined({ id: "openai.web_search", customName: "my_web", providerName: "web_search_preview" })()
        const p2 = Tool.providerDefined({ id: "anthropic.bash", customName: "shell", providerName: "bash_20250124" })()
        const u1 = Tool.make("add", { parameters: Schema.Struct({ a: Schema.Number }) })
        const mapper = new Tool.NameMapper([p1, p2, u1])
        for (const [label, dir, key] of [
          ["custom_to_provider_1", "toProvider", "my_web"],
          ["custom_to_provider_2", "toProvider", "shell"],
          ["custom_to_provider_user", "toProvider", "add"],
          ["custom_to_provider_unknown", "toProvider", "missing"],
          ["provider_to_custom_1", "toCustom", "web_search_preview"],
          ["provider_to_custom_unknown", "toCustom", "other"],
        ]) {
          const out = dir === "toProvider" ? mapper.getProviderName(key) : mapper.getCustomName(key)
          add("tool/mapper_" + label, "tool_name_mapper", { dir, key }, out)
        }
      }

      // unsafeSecureJsonParse cases (~14 cases)
      const secureJsonCases = [
        ["object", '{"a":1,"b":"ok"}'],
        ["array", '[1,2,{"c":true}]'],
        ["number", "42"],
        ["string", '"hello"'],
        ["null", "null"],
        ["bool", "false"],
        ["proto_top", '{"__proto__":{"polluted":true}}'],
        ["proto_nested", '{"a":{"b":{"__proto__":{}}}}'],
        ["proto_unicode", '{"\\u005f\\u005fproto\\u005f\\u005f":{}}'],
        ["constructor_primitive_ok", '{"constructor":123}'],
        ["constructor_obj_no_proto_ok", '{"constructor":{"name":"Foo"}}'],
        ["constructor_in_array_ok", '[{"constructor":"safe"}]'],
        ["constructor_prototype_top", '{"constructor":{"prototype":{"x":1}}}'],
        ["constructor_prototype_array", '[{"a":{"constructor":{"prototype":{}}}}]'],
        ["invalid_json", "{not json"],
      ]
      for (const [label, text] of secureJsonCases) {
        let out
        try {
          out = { ok: true, value: Tool.unsafeSecureJsonParse(text) }
        } catch (e) {
          out = { ok: false, forbidden: String(e?.message ?? e).includes("forbidden prototype property") }
        }
        add("tool/secure_json_" + label, "secure_json_parse", { text }, out)
      }

      // Toolkit operations (~12 cases)
      {
        const tAdd = Tool.make("add", { parameters: Schema.Struct({ a: Schema.Number, b: Schema.Number }), success: Schema.Number })
        const tEcho = Tool.make("echo", { parameters: Schema.Struct({ s: Schema.String }), success: Schema.String })
        const tFailErr = Tool.make("fail_err", { parameters: Schema.Struct({}), success: Schema.String, failure: Schema.String, failureMode: "error" })
        const tFailRet = Tool.make("fail_ret", { parameters: Schema.Struct({}), success: Schema.String, failure: Schema.String, failureMode: "return" })

        const emptyTk = Toolkit.empty
        const tk1 = Toolkit.make(tAdd, tEcho)
        const tk2 = Toolkit.make(tEcho, tFailErr, tFailRet)
        const merged = Toolkit.merge(tk1, tk2)

        add("toolkit/empty_names", "toolkit_op", { op: "empty_names" }, Object.keys(emptyTk.tools).sort())
        add("toolkit/make_names", "toolkit_op", { op: "make_names" }, Object.keys(tk1.tools).sort())
        add("toolkit/merge_names", "toolkit_op", { op: "merge_names" }, Object.keys(merged.tools).sort())

        for (const [label, val] of [
          ["obj", { a: 1, b: "x" }],
          ["empty_obj", {}],
          ["arr", [1, 2, 3]],
          ["str", "hi"],
          ["num", 42],
        ]) {
          add("toolkit/stringify_" + label, "stringify_tool_arguments", { params: val }, Toolkit.stringifyToolArguments(val))
        }

        const handlersLayer = merged.toLayer({
          add: ({ a, b }) => Effect.succeed(a + b),
          echo: ({ s }) => Effect.succeed("echo:" + s),
          fail_err: () => Effect.fail("kaboom"),
          fail_ret: () => Effect.fail("soft_fail"),
        })
        const runHandle = async (name, params) => {
          const ex = await Effect.runPromiseExit(
            Effect.gen(function*() {
              const tk = yield* merged
              const stream = yield* tk.handle(name, params)
              const chunk = yield* Stream.runCollect(stream)
              return Array.from(chunk).at(-1)
            }).pipe(Effect.provide(handlersLayer))
          )
          if (!Exit.isFailure(ex)) {
            return { ok: true, isFailure: ex.value.isFailure, result: ex.value.result, encodedResult: ex.value.encodedResult }
          }
          const e = Cause.squash(ex.cause)
          return { ok: false, tag: e?.reason?._tag ?? e?._tag ?? "error", raw: typeof e === "string" ? e : null }
        }
        add("toolkit/handle_add", "toolkit_handle", { name: "add", params: { a: 3, b: 4 } }, await runHandle("add", { a: 3, b: 4 }))
        add("toolkit/handle_echo", "toolkit_handle", { name: "echo", params: { s: "hi" } }, await runHandle("echo", { s: "hi" }))
        add("toolkit/handle_fail_err", "toolkit_handle", { name: "fail_err", params: {} }, await runHandle("fail_err", {}))
        add("toolkit/handle_fail_ret", "toolkit_handle", { name: "fail_ret", params: {} }, await runHandle("fail_ret", {}))
        add("toolkit/handle_missing", "toolkit_handle", { name: "nope", params: {} }, await runHandle("nope", {}))
      }

      // 17g. AiErrorReason isRetryable & message & AiError.message for ALL 19 variants (~36 cases)
      const aiReasonSpecs = [
        ["network_transport_desc", { tag: "NetworkError", reason: "TransportError", method: "POST", url: "https://api.example.com/v1", description: "timeout" }],
        ["network_transport_nodesc", { tag: "NetworkError", reason: "TransportError", method: "GET", url: "https://api.example.com/v1" }],
        ["network_encode", { tag: "NetworkError", reason: "EncodeError", method: "POST", url: "https://api.example.com/v1", description: "bad utf8" }],
        ["network_invalid_url", { tag: "NetworkError", reason: "InvalidUrlError", method: "GET", url: "not-a-url" }],
        ["rate_limit_plain", { tag: "RateLimitError" }],
        ["rate_limit_retry_after", { tag: "RateLimitError", retryAfterMs: 5000 }],
        ["quota_plain", { tag: "QuotaExhaustedError" }],
        ["quota_reset_at", { tag: "QuotaExhaustedError", resetAt: "2026-12-22T00:00:00.000Z" }],
        ["auth_invalid_key", { tag: "AuthenticationError", kind: "InvalidKey" }],
        ["auth_expired_key_desc", { tag: "AuthenticationError", kind: "ExpiredKey", description: "rotated" }],
        ["auth_missing_key", { tag: "AuthenticationError", kind: "MissingKey" }],
        ["auth_insufficient", { tag: "AuthenticationError", kind: "InsufficientPermissions", description: "need admin" }],
        ["auth_unknown", { tag: "AuthenticationError", kind: "Unknown" }],
        ["content_policy", { tag: "ContentPolicyError", description: "flagged" }],
        ["invalid_req_plain", { tag: "InvalidRequestError" }],
        ["invalid_req_param", { tag: "InvalidRequestError", parameter: "temperature" }],
        ["invalid_req_full", { tag: "InvalidRequestError", parameter: "max_tokens", constraint: "must be > 0", description: "got -1" }],
        ["internal_provider", { tag: "InternalProviderError", description: "503 upstream" }],
        ["invalid_response", { tag: "InvalidResponseError", description: "bad json" }],
        ["invalid_output", { tag: "InvalidOutputError", description: "empty choices" }],
        ["structured_output", { tag: "StructuredOutputError", description: "missing field", responseText: "{}" }],
        ["unsupported_schema", { tag: "UnsupportedSchemaError", description: "recursive ref" }],
        ["unknown_desc", { tag: "UnknownError", description: "mystery" }],
        ["unknown_nodesc", { tag: "UnknownError" }],
        ["tool_not_found_empty", { tag: "ToolNotFoundError", toolName: "foo", availableTools: [] }],
        ["tool_not_found_list", { tag: "ToolNotFoundError", toolName: "foo", availableTools: ["add", "echo"] }],
        ["tool_param_val", { tag: "ToolParameterValidationError", toolName: "add", description: "expected number" }],
        ["invalid_tool_result", { tag: "InvalidToolResultError", toolName: "add", description: "null result" }],
        ["tool_result_enc", { tag: "ToolResultEncodingError", toolName: "add", description: "circular" }],
        ["tool_config", { tag: "ToolConfigurationError", toolName: "add", description: "no handler" }],
        ["toolkit_required", { tag: "ToolkitRequiredError", pendingApprovals: ["rm", "mv"] }],
        ["invalid_user_input", { tag: "InvalidUserInputError", description: "empty prompt" }],
      ]
      const buildEffectReason = (s) => {
        switch (s.tag) {
          case "NetworkError": return new AiError.NetworkError({ reason: s.reason, method: s.method, url: s.url, ...(s.description ? { description: s.description } : {}) })
          case "RateLimitError": return new AiError.RateLimitError({ ...(s.retryAfterMs !== undefined ? { retryAfter: Duration.millis(s.retryAfterMs) } : {}) })
          case "QuotaExhaustedError": return new AiError.QuotaExhaustedError({ ...(s.resetAt ? { resetAt: DateTime.makeUnsafe(s.resetAt) } : {}) })
          case "AuthenticationError": return new AiError.AuthenticationError({ kind: s.kind, ...(s.description ? { description: s.description } : {}) })
          case "ContentPolicyError": return new AiError.ContentPolicyError({ description: s.description })
          case "InvalidRequestError": return new AiError.InvalidRequestError({ ...(s.parameter ? { parameter: s.parameter } : {}), ...(s.constraint ? { constraint: s.constraint } : {}), ...(s.description ? { description: s.description } : {}) })
          case "InternalProviderError": return new AiError.InternalProviderError({ description: s.description })
          case "InvalidResponseError": return new AiError.InvalidResponseError({ description: s.description })
          case "InvalidOutputError": return new AiError.InvalidOutputError({ description: s.description })
          case "StructuredOutputError": return new AiError.StructuredOutputError({ description: s.description, responseText: s.responseText })
          case "UnsupportedSchemaError": return new AiError.UnsupportedSchemaError({ description: s.description })
          case "UnknownError": return new AiError.UnknownError({ ...(s.description ? { description: s.description } : {}) })
          case "ToolNotFoundError": return new AiError.ToolNotFoundError({ toolName: s.toolName, availableTools: s.availableTools })
          case "ToolParameterValidationError": return new AiError.ToolParameterValidationError({ toolName: s.toolName, description: s.description })
          case "InvalidToolResultError": return new AiError.InvalidToolResultError({ toolName: s.toolName, description: s.description })
          case "ToolResultEncodingError": return new AiError.ToolResultEncodingError({ toolName: s.toolName, toolResult: {}, description: s.description })
          case "ToolConfigurationError": return new AiError.ToolConfigurationError({ toolName: s.toolName, description: s.description })
          case "ToolkitRequiredError": return new AiError.ToolkitRequiredError({ pendingApprovals: s.pendingApprovals })
          case "InvalidUserInputError": return new AiError.InvalidUserInputError({ description: s.description })
        }
      }
      for (const [label, spec] of aiReasonSpecs) {
        const reason = buildEffectReason(spec)
        const err = AiError.make({ module: "OpenAi", method: "generateText", reason })
        add("ai_error_v2/reason_" + label, "ai_error_reason", spec, {
          tag: reason._tag,
          isRetryable: reason.isRetryable,
          reasonMessage: reason.message,
          errorIsRetryable: err.isRetryable,
          errorMessage: err.message,
          hasRetryAfter: err.retryAfter !== undefined,
        })
      }

      // Extra reasonFromHttpStatus + buildErrorDescription edges (~13 cases)
      for (const [label, args] of [
        ["status_200", { status: 200 }],
        ["status_302", { status: 302 }],
        ["status_408", { status: 408 }],
        ["status_422", { status: 422, description: "unprocessable" }],
        ["status_504_custom", { status: 504, description: "gateway timeout" }],
        ["status_500_empty_desc", { status: 500, description: "" }],
        ["status_401_desc", { status: 401, description: "bad bearer" }],
        ["status_403_desc", { status: 403, description: "forbidden" }],
      ]) {
        const reason = AiError.reasonFromHttpStatus(args)
        add("ai_error_v2/http_" + label, "reason_from_http_status_v2", args, {
          tag: reason._tag,
          kind: reason.kind ?? null,
          isRetryable: reason.isRetryable,
          message: reason.message,
        })
      }
      for (const [label, args] of [
        ["code_beats_type", { status: 400, message: "bad", method: "POST", url: "https://x.test/v1", errorCode: "E1", errorType: "T1", requestId: "r9" }],
        ["no_body_no_msg", { status: 503, method: "GET", url: "https://x.test/v1" }],
        ["exact_200_body", { status: 500, method: "POST", url: "https://x.test/v1", body: "a".repeat(200) }],
        ["body_201_truncated", { status: 500, method: "POST", url: "https://x.test/v1", body: "b".repeat(201) }],
        ["msg_ignores_body", { status: 400, message: "explicit", method: "POST", url: "https://x.test/v1", body: "ignored body" }],
      ]) {
        add("ai_error_v2/desc_" + label, "build_error_description", args, AiError.buildErrorDescription(args))
      }

      // 17h. Extra OpenAI / Anthropic wire codec edge cases (~8 cases)
      const wireEdgeCases = [
        ["openai_compat", "system_and_multi_user", [
          { role: "system", content: "Be brief." },
          { role: "user", content: [{ type: "text", text: "first" }] },
          { role: "assistant", content: [{ type: "text", text: "mid" }] },
          { role: "user", content: [{ type: "text", text: "second" }] },
        ]],
        ["openai_compat", "tool_failure_roundtrip", [
          { role: "user", content: [{ type: "text", text: "run tool" }] },
          { role: "assistant", content: [{ type: "tool-call", id: "call_f1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false }] },
          { role: "tool", content: [{ type: "tool-result", id: "call_f1", name: "add", isFailure: true, result: { error: "overflow" }, providerExecuted: false }] },
        ]],
        ["openai_compat", "multi_tool_calls_results", [
          { role: "user", content: [{ type: "text", text: "both" }] },
          { role: "assistant", content: [
            { type: "tool-call", id: "c1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false },
            { type: "tool-call", id: "c2", name: "add", params: { a: 3, b: 4 }, providerExecuted: false },
          ] },
          { role: "tool", content: [
            { type: "tool-result", id: "c1", name: "add", isFailure: false, result: 3, providerExecuted: false },
            { type: "tool-result", id: "c2", name: "add", isFailure: false, result: 7, providerExecuted: false },
          ] },
        ]],
        ["openai_responses", "system_and_multi_user", [
          { role: "system", content: "Be brief." },
          { role: "user", content: [{ type: "text", text: "first" }] },
          { role: "assistant", content: [{ type: "text", text: "mid" }] },
          { role: "user", content: [{ type: "text", text: "second" }] },
        ]],
        ["openai_responses", "tool_failure_roundtrip", [
          { role: "user", content: [{ type: "text", text: "run tool" }] },
          { role: "assistant", content: [{ type: "tool-call", id: "call_f1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false }] },
          { role: "tool", content: [{ type: "tool-result", id: "call_f1", name: "add", isFailure: true, result: { error: "overflow" }, providerExecuted: false }] },
        ]],
        ["anthropic", "system_and_multi_user", [
          { role: "system", content: "Be brief." },
          { role: "user", content: [{ type: "text", text: "first" }] },
          { role: "assistant", content: [{ type: "text", text: "mid" }] },
          { role: "user", content: [{ type: "text", text: "second" }] },
        ]],
        ["anthropic", "tool_failure_roundtrip", [
          { role: "user", content: [{ type: "text", text: "run tool" }] },
          { role: "assistant", content: [{ type: "tool-call", id: "call_f1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false }] },
          { role: "tool", content: [{ type: "tool-result", id: "call_f1", name: "add", isFailure: true, result: { error: "overflow" }, providerExecuted: false }] },
        ]],
        ["anthropic", "multi_tool_calls_results", [
          { role: "user", content: [{ type: "text", text: "both" }] },
          { role: "assistant", content: [
            { type: "tool-call", id: "c1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false },
            { type: "tool-call", id: "c2", name: "add", params: { a: 3, b: 4 }, providerExecuted: false },
          ] },
          { role: "tool", content: [
            { type: "tool-result", id: "c1", name: "add", isFailure: false, result: 3, providerExecuted: false },
            { type: "tool-result", id: "c2", name: "add", isFailure: false, result: 7, providerExecuted: false },
          ] },
        ]],
      ]
      for (const [provider, label, promptDesc] of wireEdgeCases) {
        const model = provider === "anthropic" ? "claude-sonnet-4-5" : "gpt-4o"
        const { client, captured } = makeFakeHttp(() => cannedOk(provider))
        const layer = makeProviderLayer(provider, client, { model })
        await Effect.runPromise(LanguageModel.generateText({ prompt: Prompt.make(promptDesc) }).pipe(Effect.provide(layer)))
        add("req_v2/" + provider + "/" + label, "provider_req", { provider, model, kind: "generate_text", prompt: promptDesc }, {
          method: captured[0].method,
          path: new URL(captured[0].url).pathname,
          body: normalizeReqBody(provider, captured[0].body),
        })
      }

      // 17i. Response helpers & extra provider response/SSE/error edges (~22 cases)
      {
        const helperCases = [
          ["text_only", [
            Response.makePart("text", { text: "hello " }),
            Response.makePart("text", { text: "world" }),
            Response.makePart("finish", { reason: "stop", usage: new Response.Usage({ inputTokens: { uncached: 3, total: 3, cacheRead: undefined, cacheWrite: undefined }, outputTokens: { total: 4, text: 4, reasoning: undefined } }) }),
          ]],
          ["reasoning_and_text", [
            Response.makePart("reasoning", { text: "step 1. " }),
            Response.makePart("reasoning", { text: "step 2." }),
            Response.makePart("text", { text: "answer" }),
            Response.makePart("finish", { reason: "length", usage: new Response.Usage({ inputTokens: { uncached: 5, total: 5, cacheRead: undefined, cacheWrite: undefined }, outputTokens: { total: 10, text: 4, reasoning: 6 } }) }),
          ]],
          ["tool_calls_and_results", [
            Response.makePart("tool-call", { id: "c1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false }),
            Response.makePart("tool-call", { id: "c2", name: "mul", params: { a: 3, b: 4 }, providerExecuted: true }),
            Response.makePart("tool-result", { id: "c1", name: "add", isFailure: false, result: 3, encodedResult: 3, providerExecuted: false }),
            Response.makePart("tool-result", { id: "c2", name: "mul", isFailure: true, result: "err", encodedResult: "err", providerExecuted: true }),
            Response.makePart("finish", { reason: "tool-calls", usage: new Response.Usage({ inputTokens: { uncached: 1, total: 1, cacheRead: undefined, cacheWrite: undefined }, outputTokens: { total: 2, text: 2, reasoning: undefined } }) }),
          ]],
          ["empty_parts", []],
          ["no_finish_part", [Response.makePart("text", { text: "orphan" })]],
        ]
        for (const [label, parts] of helperCases) {
          const text = parts.filter(p => p.type === "text").map(p => p.text).join("")
          const rParts = parts.filter(p => p.type === "reasoning").map(p => p.text)
          const reasoningText = rParts.length === 0 ? null : rParts.join("")
          const fin = parts.find(p => p.type === "finish")
          const finishReason = fin ? fin.reason : "unknown"
          const toolCalls = parts.filter(p => p.type === "tool-call").map(p => ({ id: p.id, name: p.name }))
          const toolResults = parts.filter(p => p.type === "tool-result").map(p => ({ id: p.id, name: p.name, isFailure: p.isFailure }))
          const serializedParts = parts.map((p) => {
            if (p.type === "finish") return { type: "finish", reason: p.reason, inputTotal: p.usage.inputTokens.total ?? null, outputTotal: p.usage.outputTokens.total ?? null }
            return { ...p }
          })
          add("response/helpers_" + label, "response_helpers", { parts: serializedParts }, {
            text,
            reasoningText,
            finishReason,
            toolCalls,
            toolResults,
          })
        }
      }

      // Extra OpenAI Responses multi_tool_calls_results + Anthropic reasoning/file + provider error status edges
      {
        const extraReqCases = [
          ["openai_responses", "multi_tool_calls_results", [
            { role: "user", content: [{ type: "text", text: "both" }] },
            { role: "assistant", content: [
              { type: "tool-call", id: "c1", name: "add", params: { a: 1, b: 2 }, providerExecuted: false },
              { type: "tool-call", id: "c2", name: "add", params: { a: 3, b: 4 }, providerExecuted: false },
            ] },
            { role: "tool", content: [
              { type: "tool-result", id: "c1", name: "add", isFailure: false, result: 3, providerExecuted: false },
              { type: "tool-result", id: "c2", name: "add", isFailure: false, result: 7, providerExecuted: false },
            ] },
          ]],
          ["openai_compat", "empty_assistant_text", [
            { role: "user", content: [{ type: "text", text: "hi" }] },
            { role: "assistant", content: [{ type: "text", text: "" }] },
            { role: "user", content: [{ type: "text", text: "again" }] },
          ]],
          ["anthropic", "multiple_system_messages", [
            { role: "system", content: "rule 1" },
            { role: "system", content: "rule 2" },
            { role: "user", content: [{ type: "text", text: "go" }] },
          ]],
        ]
        for (const [provider, label, promptDesc] of extraReqCases) {
          const model = provider === "anthropic" ? "claude-sonnet-4-5" : "gpt-4o"
          const { client, captured } = makeFakeHttp(() => cannedOk(provider))
          const layer = makeProviderLayer(provider, client, { model })
          await Effect.runPromise(LanguageModel.generateText({ prompt: Prompt.make(promptDesc) }).pipe(Effect.provide(layer)))
          add("req_v2/" + provider + "/" + label, "provider_req", { provider, model, kind: "generate_text", prompt: promptDesc }, {
            method: captured[0].method,
            path: new URL(captured[0].url).pathname,
            body: normalizeReqBody(provider, captured[0].body),
          })
        }
      }

      // Extra provider error mappings across all 3 providers (502, 504, 403, 404)
      for (const provider of ["openai_compat", "openai_responses", "anthropic"]) {
        const model = provider === "anthropic" ? "claude-sonnet-4-5" : "gpt-4o"
        for (const [label, status, body] of [
          ["status_403", 403, JSON.stringify({ error: { message: "forbidden key", type: "permission_error" } })],
          ["status_404", 404, JSON.stringify({ error: { message: "model not found", type: "not_found_error" } })],
          ["status_502", 502, "Bad Gateway"],
          ["status_504", 504, "Gateway Timeout"],
        ]) {
          const { client } = makeFakeHttp(() => ({ status, body }))
          const layer = makeProviderLayer(provider, client, { model })
          const ex = await Effect.runPromiseExit(LanguageModel.generateText({ prompt: "hi" }).pipe(Effect.provide(layer)))
          const err = Exit.isFailure(ex) ? Cause.squash(ex.cause) : null
          add("err_v2/" + provider + "/" + label, "provider_err", { provider, model, status, body }, {
            reasonTag: err?.reason?._tag ?? "none",
            authKind: err?.reason?.kind ?? null,
          })
        }
      }

    }

    return cases

  },
}
