/// - **Overlay**: constructor-arg — Effect-v4 `AgUiServer` HTTP/SSE API
///   (`endpoint`, `handler`, `layerHttp`, `agent`, `agentHandler`).
///   `AgUiHttpLayer::mount` / `mount_agent` wire a live `HttpApi` POST
///   endpoint whose success body is a `text/event-stream` of AG-UI events
///   with `Cache-Control: no-cache`.

///|
/// The `POST` endpoint declaration for AG-UI runs (Effect `AgUiServer.endpoint`).
/// The payload is a JSON `RunAgentInput`; the success body is a
/// `text/event-stream` of AG-UI events sent as `data:` lines.
#derive(Eq, @debug.Debug)
pub(all) struct AgUiEndpoint {
  name : String
  path : String
  http_method : String
}

///|
/// Create the `POST` endpoint declaration for AG-UI runs (Effect
/// `AgUiServer.endpoint`).
pub fn endpoint(name : String, path : String) -> AgUiEndpoint {
  { name, path, http_method: "POST", }
}

///|
/// Encode one event as a Server-Sent Event `data:` line.
pub fn encode_sse(event : AgUiEvent) -> String {
  "data: \{event.to_json().stringify()}\n\n"
}

///|
/// JSON Schema wrapper for `RunAgentInput` used as the HttpApi payload.
pub fn run_agent_input_schema() -> @Schema.Schema[RunAgentInput] {
  @Schema.Schema::declare_(
    decode=j => {
      match j {
        Object(m) =>
          match (m.get("threadId"), m.get("runId")) {
            (Some(String(_)), Some(String(_))) =>
              match RunAgentInput::from_json(j) {
                Some(v) => v
                None => fail("invalid RunAgentInput")
              }
            _ => fail("RunAgentInput requires threadId and runId")
          }
        _ => fail("invalid RunAgentInput")
      }
    },
    encode=v => v.to_json(),
    expected="RunAgentInput",
  )
}

///|
/// JSON Schema wrapper for `AgUiEvent` used as the SSE event body.
pub fn agui_event_schema() -> @Schema.Schema[AgUiEvent] {
  @Schema.Schema::declare_(
    decode=j => {
      match AgUiEvent::from_json(j) {
        Some(v) => v
        None => fail("invalid AgUiEvent")
      }
    },
    encode=v => v.to_json(),
    expected="AgUiEvent",
  )
}

///|
/// Default SSE keep-alive interval for AG-UI endpoints (15 seconds, matching
/// Effect 4.2.0 AgUiServer.endpoint).
pub fn agui_default_keep_alive() -> @Concurrent.Duration {
  @Concurrent.Duration::seconds(15L)
}

///|
/// The live HttpApiEndpoint for this AG-UI route: POST JSON
/// RunAgentInput, success text/event-stream of AgUiEvent with a 15-second
/// SSE keep-alive comment interval by default (Effect AgUiServer.endpoint).
pub fn AgUiEndpoint::http_api_endpoint(
  self : AgUiEndpoint,
  keep_alive~ : @Concurrent.Duration? = Some(agui_default_keep_alive()),
) -> @HttpApi.HttpApiEndpoint[
  Unit,
  Unit,
  Unit,
  RunAgentInput,
  AgUiEvent,
  @HttpApi.HttpApiError,
] {
  let sse_schema = match keep_alive {
    Some(interval) =>
      @HttpApi.HttpApiSchema::as_stream_sse(
        agui_event_schema(),
        keep_alive=interval,
      )
    None => @HttpApi.HttpApiSchema::as_stream_sse(agui_event_schema())
  }
  @HttpApi.HttpApiEndpoint::post(self.name, self.path)
  .set_payload(run_agent_input_schema())
  .add_success_schema(sse_schema)
}

///|
/// Apply `with_run_lifecycle` to the stream returned by `run` (Effect
/// `AgUiServer.handler`). The client receives `RUN_STARTED` first and
/// exactly one `RUN_FINISHED` or `RUN_ERROR` last. Events are round-tripped
/// through JSON so an unencodable event becomes a sanitized `RUN_ERROR`.
pub fn[E] handler(
  run : (RunAgentInput) -> @Stream.Stream[AgUiEvent, E],
  input : RunAgentInput,
) -> @Stream.Stream[AgUiEvent, E] {
  let raw = run(input)
  let normalized = raw.flat_map(fn(event) {
    match AgUiEvent::from_json(event.to_json()) {
      Some(ok) => @Stream.Stream::succeed(ok)
      None =>
        @Stream.Stream::succeed(
          RunError(message=run_error_message, code=None, subagent_run_id=None),
        )
    }
  })
  with_run_lifecycle(normalized, thread_id=input.thread_id, run_id=input.run_id)
}

///|
/// A layer-style binding that serves AG-UI runs at `path` (Effect
/// `AgUiServer.layerHttp`). Mounting onto an `HttpRouter` is left to the
/// caller; this value carries the route and is enough to document and test
/// the contract (POST, JSON body, SSE response, `Cache-Control: no-cache`).
#derive(Eq, @debug.Debug)
pub(all) struct AgUiHttpLayer {
  name : String
  path : String
  cache_control : String
}

///|
/// Create a layer-style binding that serves AG-UI runs at `path` (Effect
/// `AgUiServer.layerHttp`).
#alias(layerHttp)
pub fn layer_http(path : String, name~ : String = "agui") -> AgUiHttpLayer {
  { name, path, cache_control: "no-cache", }
}

///|
/// A LanguageModel-backed AG-UI agent (Effect `AgUiServer.Agent`).
pub(all) struct AgUiAgent {
  toolkit : Toolkit
  system : String?
  max_steps : Int32
}

///|
/// Build an agent that serves a `LanguageModel` with server tools and
/// frontend (client-executed) tools from the run input (Effect
/// `AgUiServer.agent`). If a frontend tool reuses a server tool name, `run`
/// fails with `InvalidUserInputError` (or HTTP 400 when mounted). Rounds
/// follow `Chat.stream_text` with `max_steps`.
pub fn agent(
  toolkit : Toolkit,
  system? : String,
  max_steps~ : Int32 = 1,
) -> AgUiAgent {
  { toolkit, system, max_steps: if max_steps < 1 { 1 } else { max_steps }, }
}

///|
/// Run one AG-UI turn for `agent` against `model` (Effect
/// `AgUiServer.agentHandler` / `Agent.run` without HttpApi). Frontend tools
/// on the input become client-executed dynamic tools. The conversation is
/// converted with `to_prompt` (client instructions dropped by default) and
/// optionally prepended with the agent's system prompt. The resulting event
/// stream does not itself wrap `with_run_lifecycle`; `handler` does that.

///|
/// `true` when a frontend tool reuses a server tool name.
pub fn agent_has_tool_conflict(
  agent : AgUiAgent,
  input : RunAgentInput,
) -> Bool {
  for tool in input.tools {
    if agent.toolkit.get(tool.name) is Some(_) {
      return true
    }
  }
  false
}

///|
/// The first conflicting frontend tool name, if any.
fn agent_conflict_name(agent : AgUiAgent, input : RunAgentInput) -> String? {
  for tool in input.tools {
    if agent.toolkit.get(tool.name) is Some(_) {
      return Some(tool.name)
    }
  }
  None
}

///|
fn add_usage_token(
  usage : Map[String, Json],
  key : String,
  value : Int32?,
) -> Unit {
  match value {
    None => ()
    Some(n) => {
      let prev = match usage.get(key) {
        Some(Number(x, ..)) => x.to_int()
        _ => 0
      }
      usage[key] = Json::number((prev + n).to_double())
    }
  }
}

///|
/// Accumulates token usage and unanswered client-executed tool calls so
/// `RUN_FINISHED` can report them (Effect `AgUiServer` `makeRunSummary`).
fn observe_run_part(
  part : ResponsePart,
  client_tools : Array[String],
  pending : Array[String],
  usage : Map[String, Json],
) -> Unit {
  match part {
    ToolCall(id~, name~, ..) =>
      if client_tools.contains(name) && !pending.contains(id) {
        pending.push(id)
      }
    ToolResult(id~, preliminary~, ..) =>
      if !preliminary {
        let mut i = 0
        while i < pending.length() {
          if pending[i] == id {
            let _ = pending.remove(i)
            break
          }
          i = i + 1
        }
      }
    Finish(usage=part_usage, ..) => {
      add_usage_token(usage, "inputTokens", part_usage.input_tokens.total)
      add_usage_token(usage, "outputTokens", part_usage.output_tokens.total)
      add_usage_token(
        usage,
        "reasoningTokens",
        part_usage.output_tokens.reasoning,
      )
      add_usage_token(
        usage,
        "cachedInputTokens",
        part_usage.input_tokens.cache_read,
      )
      add_usage_token(
        usage,
        "cacheWriteInputTokens",
        part_usage.input_tokens.cache_write,
      )
      if part_usage.input_tokens.total is Some(_) ||
        part_usage.output_tokens.total is Some(_) {
        let input = part_usage.input_tokens.total.unwrap_or(0)
        let output = part_usage.output_tokens.total.unwrap_or(0)
        add_usage_token(usage, "totalTokens", Some(input + output))
      }
    }
    _ => ()
  }
}

///|
fn run_finished_event(
  input : RunAgentInput,
  pending : Array[String],
  usage : Map[String, Json],
) -> AgUiEvent {
  let outcome = if pending.is_empty() {
    None
  } else {
    Some(
      Json::object({
        "type": Json::string("success"),
        "pendingToolCallIds": Json::array(pending.map(id => Json::string(id))),
      }),
    )
  }
  let usage_json = if usage.is_empty() {
    None
  } else {
    Some(Json::array([Json::object(usage)]))
  }
  RunFinished(
    thread_id=input.thread_id,
    run_id=input.run_id,
    outcome~,
    usage=usage_json,
  )
}

///|
/// Event stream for one agent run, assuming frontend / server tool names do
/// not conflict. Uses `Chat.stream_text` so `max_steps` can loop resolved
/// server tools back to the model, and appends a summary `RUN_FINISHED`.
pub fn agent_stream(
  agent : AgUiAgent,
  input : RunAgentInput,
  model : LanguageModel,
) -> @Stream.Stream[AgUiEvent, AiError] {
  let frontend : Array[Tool] = []
  for tool in input.tools {
    frontend.push(
      Tool::dynamic(
        tool.name,
        description=tool.description,
        json_schema?=tool.parameters,
        execution=Client,
      ),
    )
  }
  let toolkit = agent.toolkit.merge(Toolkit::make(frontend[:]))
  let conversation = to_prompt(input)
  let prompt = match agent.system {
    None => conversation
    Some(sys) => conversation.prepend_system(sys)
  }
  let client_tools : Array[String] = []
  for tool in toolkit.tool_list() {
    if tool.is_client_executed() {
      client_tools.push(tool.name)
    }
  }
  let pending : Array[String] = []
  let usage : Map[String, Json] = Map([])
  let chat = Chat::empty()
  let parts = chat.stream_text(
    model,
    GenerateOptions::make(prompt~, toolkit~, max_steps=agent.max_steps),
  )
  let observed = parts.tap(fn(part) {
    observe_run_part(part, client_tools, pending, usage)
  })
  from_stream_parts(observed).concat(
    @Stream.Stream::suspend(() => {
      @Stream.Stream::succeed(run_finished_event(input, pending, usage))
    }),
  )
}

///|
#alias(agentHandler)
pub fn agent_handler(
  agent : AgUiAgent,
  input : RunAgentInput,
  model : LanguageModel,
) -> @Stream.Stream[AgUiEvent, AiError] raise AiError {
  if agent_conflict_name(agent, input) is Some(name) {
    raise AiError::make(
      source="AgUiServer",
      operation="agent",
      reason=InvalidUserInputError(
        description="frontend tool \"\{name}\" conflicts with a server tool of the same name",
      ),
    )
  }
  agent_stream(agent, input, model)
}

///|
/// The current run input, for tool handlers that need the original
/// `RunAgentInput` (Effect `AgUiServer.RunInput`).
#derive(Eq, @debug.Debug)
pub(all) struct RunInput {
  input : RunAgentInput
}

///|
/// Wrap a `RunAgentInput` as `RunInput`.
pub fn RunInput::make(input : RunAgentInput) -> RunInput {
  { input, }
}

///|
/// The wrapped run input (Effect `AgUiServer.RunInput` service value).
pub fn RunInput::value(self : RunInput) -> RunAgentInput {
  self.input
}

///|
fn[E] sse_response(
  events : @Stream.Stream[AgUiEvent, E],
  cache_control : String,
) -> @Http.HttpServerResponse {
  let sse = @HttpApi.HttpApiSchema::as_stream_sse(
    agui_event_schema(),
    keep_alive=agui_default_keep_alive(),
  )
  let body = sse.encode_sse_stream(events)
  let headers = @Http.Headers::empty()
    .set("content-type", "text/event-stream")
    .set("cache-control", cache_control)
  @Http.HttpServerResponse::stream(
    body,
    headers~,
    content_type="text/event-stream",
  )
}

///|
/// The `HttpApi` contract for this layer: group `agUi`, POST `run` at `path`.
pub fn AgUiHttpLayer::api(self : AgUiHttpLayer) -> @HttpApi.HttpApi {
  let ep = endpoint("run", self.path).http_api_endpoint()
  @HttpApi.HttpApi::make("effect/ai/AgUiServer").add(
    @HttpApi.HttpApiGroup::make("agUi").add(ep),
  )
}

///|
/// The `run` endpoint declaration used by `mount` / `mount_agent`.
pub fn AgUiHttpLayer::run_endpoint(
  self : AgUiHttpLayer,
) -> @HttpApi.HttpApiEndpoint[
  Unit,
  Unit,
  Unit,
  RunAgentInput,
  AgUiEvent,
  @HttpApi.HttpApiError,
] {
  endpoint("run", self.path).http_api_endpoint()
}

///|
/// Mount `run` as a live `HttpApi` POST + SSE route (Effect
/// `AgUiServer.layerHttp`). The event stream is wrapped with
/// `with_run_lifecycle`. The response includes `Cache-Control: no-cache`.
pub fn[E] AgUiHttpLayer::mount(
  self : AgUiHttpLayer,
  run : (RunAgentInput) -> @Stream.Stream[AgUiEvent, E],
) -> @HttpApi.HttpApiBuilder {
  let ep = self.run_endpoint()
  let cache_control = self.cache_control
  @HttpApi.HttpApiBuilder::make(self.api()).handle_raw(
    ep,
    fn(req) {
      let events = handler(run, req.payload)
      @Concurrent.Outcome::Success(sse_response(events, cache_control))
    },
    group_id="agUi",
  )
}

///|
/// `mount` plus `to_router()` for in-process or server use.
pub fn[E] AgUiHttpLayer::router(
  self : AgUiHttpLayer,
  run : (RunAgentInput) -> @Stream.Stream[AgUiEvent, E],
) -> @Http.HttpRouter {
  self.mount(run).to_router()
}

///|
/// Mount an `AgUiAgent` at this path (Effect `AgUiServer.layerHttp` +
/// `agent`). A frontend / server tool-name conflict is answered with HTTP
/// 400 before the event stream opens.
pub fn AgUiHttpLayer::mount_agent(
  self : AgUiHttpLayer,
  agent : AgUiAgent,
  model : LanguageModel,
) -> @HttpApi.HttpApiBuilder {
  let ep = self.run_endpoint()
  let cache_control = self.cache_control
  @HttpApi.HttpApiBuilder::make(self.api()).handle_raw(
    ep,
    fn(req) {
      if agent_conflict_name(agent, req.payload) is Some(name) {
        return @Concurrent.Outcome::Failure(
          @HttpApi.HttpApiError::bad_request(
            message="frontend tool \"\{name}\" conflicts with a server tool of the same name",
          ),
        )
      }
      let events = handler(
        fn(input) { agent_stream(agent, input, model) },
        req.payload,
      )
      @Concurrent.Outcome::Success(sse_response(events, cache_control))
    },
    group_id="agUi",
  )
}

///|
/// `mount_agent` plus `to_router()`.
pub fn AgUiHttpLayer::agent_router(
  self : AgUiHttpLayer,
  agent : AgUiAgent,
  model : LanguageModel,
) -> @Http.HttpRouter {
  self.mount_agent(agent, model).to_router()
}
