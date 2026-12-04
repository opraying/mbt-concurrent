/// - **Overlay**: constructor-arg — Effect-v4 `AgUiServer` HTTP/SSE API
///   surface (`endpoint`, `handler`, `layerHttp`, `agent`, `agentHandler`).
///   Full `HttpApi` router wiring is left to the caller; this module
///   produces the run stream and the endpoint declaration.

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
  { name, path, http_method: "POST" }
}

///|
/// Encode one event as a Server-Sent Event `data:` line.
pub fn encode_sse(event : AgUiEvent) -> String {
  "data: \{event.to_json().stringify()}\n\n"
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
  { name, path, cache_control: "no-cache" }
}

///|
/// A LanguageModel-backed AG-UI agent (Effect `AgUiServer.Agent`).
pub(all) struct AgUiAgent {
  toolkit : Toolkit
  system : String?
}

///|
/// Build an agent that serves a `LanguageModel` with server tools and
/// frontend (client-executed) tools from the run input (Effect
/// `AgUiServer.agent`). If a frontend tool reuses a server tool name, `run`
/// fails with `InvalidUserInputError`.
pub fn agent(toolkit : Toolkit, system? : String) -> AgUiAgent {
  { toolkit, system, }
}

///|
/// Run one AG-UI turn for `agent` against `model` (Effect
/// `AgUiServer.agentHandler` / `Agent.run` without HttpApi). Frontend tools
/// on the input become client-executed dynamic tools. The conversation is
/// converted with `to_prompt` (client instructions dropped by default) and
/// optionally prepended with the agent's system prompt. The resulting event
/// stream does not itself wrap `with_run_lifecycle`; `handler` does that.
#alias(agentHandler)
pub fn agent_handler(
  agent : AgUiAgent,
  input : RunAgentInput,
  model : LanguageModel,
) -> @Stream.Stream[AgUiEvent, AiError] raise AiError {
  for tool in input.tools {
    if agent.toolkit.get(tool.name) is Some(_) {
      raise AiError::make(
        source="AgUiServer",
        operation="agent",
        reason=InvalidUserInputError(
          description="frontend tool \"\{tool.name}\" conflicts with a server tool of the same name",
        ),
      )
    }
  }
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
  let parts = model.stream_text(GenerateOptions::make(prompt~, toolkit=toolkit))
  from_stream_parts(parts)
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
