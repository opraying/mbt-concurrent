/// - **Overlay**: constructor-arg — Effect-v4 `AgUiSchema` AG-UI protocol types,
///   `protocolVersion`, and JSON codecs for run input and events.

///|
/// AG-UI protocol version advertised on `RUN_STARTED` (Effect
/// `AgUiSchema.protocolVersion`).
pub let protocol_version : String = "1.0"

///|
/// The AG-UI protocol version as a function, so the API matrix can see it
/// (Effect `AgUiSchema.protocolVersion`).
#alias(protocolVersion)
pub fn agui_protocol_version() -> String {
  protocol_version
}

///|
/// Free-form metadata carried on AG-UI messages and events (Effect
/// `AgUiSchema.Metadata`).
pub type AgUiMetadata = Map[String, Json]

///|
/// A named piece of ambient information given to the agent (Effect
/// `AgUiSchema.Context`).
#derive(Eq, @debug.Debug)
pub(all) struct AgUiContext {
  description : String
  value : String
}

///|
/// A tool the application offers to the agent (Effect `AgUiSchema.Tool`).
#derive(Eq, @debug.Debug)
pub(all) struct AgUiTool {
  name : String
  description : String
  parameters : Json?
  metadata : AgUiMetadata?
}

///|
/// Where a media part's bytes come from (Effect `AgUiSchema.PartSource`).
#derive(Eq, @debug.Debug)
pub(all) enum AgUiPartSource {
  Data(mime_type~ : String, value~ : String)
  Url(mime_type~ : String?, value~ : String)
  FileHandle(mime_type~ : String?, value~ : String)
}

///|
/// A user or tool content part (Effect `AgUiSchema.ContentPart`).
#derive(Eq, @debug.Debug)
pub(all) enum AgUiContentPart {
  Text(text~ : String)
  Image(source~ : AgUiPartSource)
  Audio(source~ : AgUiPartSource)
  Video(source~ : AgUiPartSource)
  Document(source~ : AgUiPartSource)
}

///|
/// User or tool message content: a string or a list of parts (Effect
/// `AgUiSchema.Content`).
#derive(Eq, @debug.Debug)
pub(all) enum AgUiContent {
  Text(String)
  Parts(Array[AgUiContentPart])
}

///|
/// An assistant tool call in an AG-UI message (Effect `AgUiSchema.ToolCall`).
#derive(Eq, @debug.Debug)
pub(all) struct AgUiToolCall {
  id : String
  name : String
  arguments : String
}

///|
/// A message in an AG-UI conversation (Effect `AgUiSchema.Message`).
#derive(Eq, @debug.Debug)
pub(all) enum AgUiMessage {
  Developer(id~ : String, content~ : String, metadata~ : AgUiMetadata?)
  System(id~ : String, content~ : String, metadata~ : AgUiMetadata?)
  User(id~ : String, content~ : AgUiContent, metadata~ : AgUiMetadata?)
  Assistant(
    id~ : String,
    content~ : String?,
    tool_calls~ : Array[AgUiToolCall],
    metadata~ : AgUiMetadata?,
  )
  Tool(
    id~ : String,
    tool_call_id~ : String,
    content~ : AgUiContent,
    error~ : String?,
    metadata~ : AgUiMetadata?,
  )
  Activity(id~ : String, activity_type~ : String, metadata~ : AgUiMetadata?)
  Reasoning(id~ : String, content~ : String, metadata~ : AgUiMetadata?)
}

///|
/// An answer to an interrupt (Effect `AgUiSchema.ResumeEntry`).
#derive(Eq, @debug.Debug)
pub(all) struct AgUiResumeEntry {
  interrupt_id : String
  status : String
  payload : Json?
  metadata : AgUiMetadata?
}

///|
/// The request body that starts an agent run (Effect `AgUiSchema.RunAgentInput`).
#derive(Eq, @debug.Debug)
pub(all) struct RunAgentInput {
  thread_id : String
  run_id : String
  protocol_version : String?
  parent_run_id : String?
  state : Json?
  messages : Array[AgUiMessage]
  tools : Array[AgUiTool]
  context : Array[AgUiContext]
  forwarded_props : Json?
  resume_entry : AgUiResumeEntry?
}

///|
/// Build a run-agent input (Effect `AgUiSchema.RunAgentInput`).
pub fn RunAgentInput::make(
  thread_id~ : String,
  run_id~ : String,
  messages~ : ArrayView[AgUiMessage] = [],
  tools~ : ArrayView[AgUiTool] = [],
  context~ : ArrayView[AgUiContext] = [],
  protocol_version? : String,
  parent_run_id? : String,
  state? : Json,
  forwarded_props? : Json,
  resume_entry? : AgUiResumeEntry,
) -> RunAgentInput {
  {
    thread_id,
    run_id,
    protocol_version,
    parent_run_id,
    state,
    messages: messages.to_owned(),
    tools: tools.to_owned(),
    context: context.to_owned(),
    forwarded_props,
    resume_entry,
  }
}

///|
/// An event in the AG-UI protocol (Effect `AgUiSchema.Event`).
#derive(Eq, @debug.Debug)
pub(all) enum AgUiEvent {
  TextMessageStart(
    message_id~ : String,
    role~ : String,
    subagent_run_id~ : String?,
  )
  TextMessageContent(
    message_id~ : String,
    delta~ : String,
    subagent_run_id~ : String?,
  )
  TextMessageEnd(message_id~ : String, subagent_run_id~ : String?)
  ToolCallStart(
    tool_call_id~ : String,
    tool_call_name~ : String,
    parent_message_id~ : String?,
    subagent_run_id~ : String?,
  )
  ToolCallArgs(
    tool_call_id~ : String,
    delta~ : String,
    subagent_run_id~ : String?,
  )
  ToolCallEnd(tool_call_id~ : String, subagent_run_id~ : String?)
  ToolCallResult(
    message_id~ : String,
    tool_call_id~ : String,
    content~ : String,
    metadata~ : AgUiMetadata?,
    subagent_run_id~ : String?,
  )
  ReasoningStart(message_id~ : String, subagent_run_id~ : String?)
  ReasoningMessageStart(
    message_id~ : String,
    role~ : String,
    subagent_run_id~ : String?,
  )
  ReasoningMessageContent(
    message_id~ : String,
    delta~ : String,
    subagent_run_id~ : String?,
  )
  ReasoningMessageEnd(message_id~ : String, subagent_run_id~ : String?)
  ReasoningEnd(message_id~ : String, subagent_run_id~ : String?)
  StepStarted(step_name~ : String, subagent_run_id~ : String?)
  StepFinished(step_name~ : String, subagent_run_id~ : String?)
  RunStarted(thread_id~ : String, run_id~ : String, protocol_version~ : String?)
  RunFinished(
    thread_id~ : String,
    run_id~ : String,
    outcome~ : Json?,
    usage~ : Json?,
  )
  RunError(message~ : String, code~ : String?, subagent_run_id~ : String?)
  SubagentStarted(subagent_run_id~ : String)
  SubagentFinished(subagent_run_id~ : String)
  SubagentError(subagent_run_id~ : String, message~ : String)
  Other(event_type~ : String, fields~ : Map[String, Json])
}

///|
/// Effect `type` tag of this event (`"TEXT_MESSAGE_START"`, ...).
pub fn AgUiEvent::event_type(self : AgUiEvent) -> String {
  match self {
    TextMessageStart(..) => "TEXT_MESSAGE_START"
    TextMessageContent(..) => "TEXT_MESSAGE_CONTENT"
    TextMessageEnd(..) => "TEXT_MESSAGE_END"
    ToolCallStart(..) => "TOOL_CALL_START"
    ToolCallArgs(..) => "TOOL_CALL_ARGS"
    ToolCallEnd(..) => "TOOL_CALL_END"
    ToolCallResult(..) => "TOOL_CALL_RESULT"
    ReasoningStart(..) => "REASONING_START"
    ReasoningMessageStart(..) => "REASONING_MESSAGE_START"
    ReasoningMessageContent(..) => "REASONING_MESSAGE_CONTENT"
    ReasoningMessageEnd(..) => "REASONING_MESSAGE_END"
    ReasoningEnd(..) => "REASONING_END"
    StepStarted(..) => "STEP_STARTED"
    StepFinished(..) => "STEP_FINISHED"
    RunStarted(..) => "RUN_STARTED"
    RunFinished(..) => "RUN_FINISHED"
    RunError(..) => "RUN_ERROR"
    SubagentStarted(..) => "SUBAGENT_STARTED"
    SubagentFinished(..) => "SUBAGENT_FINISHED"
    SubagentError(..) => "SUBAGENT_ERROR"
    Other(event_type~, ..) => event_type
  }
}

///|
/// Optional subagent identifier attached to this event.
pub fn AgUiEvent::subagent_run_id(self : AgUiEvent) -> String? {
  match self {
    TextMessageStart(subagent_run_id~, ..)
    | TextMessageContent(subagent_run_id~, ..)
    | TextMessageEnd(subagent_run_id~, ..)
    | ToolCallStart(subagent_run_id~, ..)
    | ToolCallArgs(subagent_run_id~, ..)
    | ToolCallEnd(subagent_run_id~, ..)
    | ToolCallResult(subagent_run_id~, ..)
    | ReasoningStart(subagent_run_id~, ..)
    | ReasoningMessageStart(subagent_run_id~, ..)
    | ReasoningMessageContent(subagent_run_id~, ..)
    | ReasoningMessageEnd(subagent_run_id~, ..)
    | ReasoningEnd(subagent_run_id~, ..)
    | StepStarted(subagent_run_id~, ..)
    | StepFinished(subagent_run_id~, ..)
    | RunError(subagent_run_id~, ..) => subagent_run_id
    SubagentStarted(subagent_run_id~)
    | SubagentFinished(subagent_run_id~)
    | SubagentError(subagent_run_id~, ..) => Some(subagent_run_id)
    RunStarted(..) | RunFinished(..) | Other(..) => None
  }
}

///|
/// Copy this event, setting `subagentRunId` when one is provided (used when
/// auto-closing a span opened under a subagent).
pub fn AgUiEvent::with_subagent_run_id(
  self : AgUiEvent,
  subagent_run_id : String?,
) -> AgUiEvent {
  match subagent_run_id {
    None => self
    Some(_) =>
      match self {
        TextMessageStart(message_id~, role~, ..) =>
          TextMessageStart(message_id~, role~, subagent_run_id~)
        TextMessageContent(message_id~, delta~, ..) =>
          TextMessageContent(message_id~, delta~, subagent_run_id~)
        TextMessageEnd(message_id~, ..) =>
          TextMessageEnd(message_id~, subagent_run_id~)
        ToolCallStart(tool_call_id~, tool_call_name~, parent_message_id~, ..) =>
          ToolCallStart(
            tool_call_id~,
            tool_call_name~,
            parent_message_id~,
            subagent_run_id~,
          )
        ToolCallArgs(tool_call_id~, delta~, ..) =>
          ToolCallArgs(tool_call_id~, delta~, subagent_run_id~)
        ToolCallEnd(tool_call_id~, ..) =>
          ToolCallEnd(tool_call_id~, subagent_run_id~)
        ToolCallResult(message_id~, tool_call_id~, content~, metadata~, ..) =>
          ToolCallResult(
            message_id~,
            tool_call_id~,
            content~,
            metadata~,
            subagent_run_id~,
          )
        ReasoningStart(message_id~, ..) =>
          ReasoningStart(message_id~, subagent_run_id~)
        ReasoningMessageStart(message_id~, role~, ..) =>
          ReasoningMessageStart(message_id~, role~, subagent_run_id~)
        ReasoningMessageContent(message_id~, delta~, ..) =>
          ReasoningMessageContent(message_id~, delta~, subagent_run_id~)
        ReasoningMessageEnd(message_id~, ..) =>
          ReasoningMessageEnd(message_id~, subagent_run_id~)
        ReasoningEnd(message_id~, ..) =>
          ReasoningEnd(message_id~, subagent_run_id~)
        StepStarted(step_name~, ..) => StepStarted(step_name~, subagent_run_id~)
        StepFinished(step_name~, ..) =>
          StepFinished(step_name~, subagent_run_id~)
        RunError(message~, code~, ..) =>
          RunError(message~, code~, subagent_run_id~)
        other => other
      }
  }
}

///|
fn opt_put(m : Map[String, Json], key : String, value : String?) -> Unit {
  if value is Some(v) {
    m[key] = Json::string(v)
  }
}

///|
fn str_field(m : Map[String, Json], key : String) -> String? {
  match m.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn req_str(m : Map[String, Json], key : String) -> String {
  str_field(m, key).unwrap_or("")
}

///|
/// JSON encoding of this event (Effect `AgUiSchema.Event` encoded form).
pub fn AgUiEvent::to_json(self : AgUiEvent) -> Json {
  let m : Map[String, Json] = { "type": Json::string(self.event_type()) }
  match self {
    TextMessageStart(message_id~, role~, subagent_run_id~) => {
      m["messageId"] = Json::string(message_id)
      m["role"] = Json::string(role)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    TextMessageContent(message_id~, delta~, subagent_run_id~) => {
      m["messageId"] = Json::string(message_id)
      m["delta"] = Json::string(delta)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    TextMessageEnd(message_id~, subagent_run_id~) => {
      m["messageId"] = Json::string(message_id)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    ToolCallStart(
      tool_call_id~,
      tool_call_name~,
      parent_message_id~,
      subagent_run_id~,
    ) => {
      m["toolCallId"] = Json::string(tool_call_id)
      m["toolCallName"] = Json::string(tool_call_name)
      opt_put(m, "parentMessageId", parent_message_id)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    ToolCallArgs(tool_call_id~, delta~, subagent_run_id~) => {
      m["toolCallId"] = Json::string(tool_call_id)
      m["delta"] = Json::string(delta)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    ToolCallEnd(tool_call_id~, subagent_run_id~) => {
      m["toolCallId"] = Json::string(tool_call_id)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    ToolCallResult(
      message_id~,
      tool_call_id~,
      content~,
      metadata~,
      subagent_run_id~,
    ) => {
      m["messageId"] = Json::string(message_id)
      m["toolCallId"] = Json::string(tool_call_id)
      m["content"] = Json::string(content)
      if metadata is Some(meta) {
        m["metadata"] = Json::object(meta)
      }
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    ReasoningStart(message_id~, subagent_run_id~)
    | ReasoningEnd(message_id~, subagent_run_id~)
    | ReasoningMessageEnd(message_id~, subagent_run_id~) => {
      m["messageId"] = Json::string(message_id)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    ReasoningMessageStart(message_id~, role~, subagent_run_id~) => {
      m["messageId"] = Json::string(message_id)
      m["role"] = Json::string(role)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    ReasoningMessageContent(message_id~, delta~, subagent_run_id~) => {
      m["messageId"] = Json::string(message_id)
      m["delta"] = Json::string(delta)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    StepStarted(step_name~, subagent_run_id~)
    | StepFinished(step_name~, subagent_run_id~) => {
      m["stepName"] = Json::string(step_name)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    RunStarted(thread_id~, run_id~, protocol_version~) => {
      m["threadId"] = Json::string(thread_id)
      m["runId"] = Json::string(run_id)
      opt_put(m, "protocolVersion", protocol_version)
    }
    RunFinished(thread_id~, run_id~, outcome~, usage~) => {
      m["threadId"] = Json::string(thread_id)
      m["runId"] = Json::string(run_id)
      if outcome is Some(o) {
        m["outcome"] = o
      }
      if usage is Some(u) {
        m["usage"] = u
      }
    }
    RunError(message~, code~, subagent_run_id~) => {
      m["message"] = Json::string(message)
      opt_put(m, "code", code)
      opt_put(m, "subagentRunId", subagent_run_id)
    }
    SubagentStarted(subagent_run_id~) | SubagentFinished(subagent_run_id~) =>
      m["subagentRunId"] = Json::string(subagent_run_id)
    SubagentError(subagent_run_id~, message~) => {
      m["subagentRunId"] = Json::string(subagent_run_id)
      m["message"] = Json::string(message)
    }
    Other(fields~, ..) =>
      for kv in fields {
        if kv.0 != "type" {
          m[kv.0] = kv.1
        }
      }
  }
  Json::object(m)
}

///|
/// Decode an AG-UI event from its JSON encoding.
pub fn AgUiEvent::from_json(j : Json) -> AgUiEvent? {
  match j {
    Object(m) => {
      let typ = req_str(m, "type")
      let sid = str_field(m, "subagentRunId")
      match typ {
        "TEXT_MESSAGE_START" =>
          Some(
            TextMessageStart(
              message_id=req_str(m, "messageId"),
              role=str_field(m, "role").unwrap_or("assistant"),
              subagent_run_id=sid,
            ),
          )
        "TEXT_MESSAGE_CONTENT" =>
          Some(
            TextMessageContent(
              message_id=req_str(m, "messageId"),
              delta=req_str(m, "delta"),
              subagent_run_id=sid,
            ),
          )
        "TEXT_MESSAGE_END" =>
          Some(
            TextMessageEnd(
              message_id=req_str(m, "messageId"),
              subagent_run_id=sid,
            ),
          )
        "TOOL_CALL_START" =>
          Some(
            ToolCallStart(
              tool_call_id=req_str(m, "toolCallId"),
              tool_call_name=req_str(m, "toolCallName"),
              parent_message_id=str_field(m, "parentMessageId"),
              subagent_run_id=sid,
            ),
          )
        "TOOL_CALL_ARGS" =>
          Some(
            ToolCallArgs(
              tool_call_id=req_str(m, "toolCallId"),
              delta=req_str(m, "delta"),
              subagent_run_id=sid,
            ),
          )
        "TOOL_CALL_END" =>
          Some(
            ToolCallEnd(
              tool_call_id=req_str(m, "toolCallId"),
              subagent_run_id=sid,
            ),
          )
        "TOOL_CALL_RESULT" => {
          let content = match m.get("content") {
            Some(String(s)) => s
            Some(other) => other.stringify()
            None => ""
          }
          let metadata = match m.get("metadata") {
            Some(Object(meta)) => Some(meta)
            _ => None
          }
          Some(
            ToolCallResult(
              message_id=req_str(m, "messageId"),
              tool_call_id=req_str(m, "toolCallId"),
              content~,
              metadata~,
              subagent_run_id=sid,
            ),
          )
        }
        "REASONING_START" =>
          Some(
            ReasoningStart(
              message_id=req_str(m, "messageId"),
              subagent_run_id=sid,
            ),
          )
        "REASONING_MESSAGE_START" =>
          Some(
            ReasoningMessageStart(
              message_id=req_str(m, "messageId"),
              role=str_field(m, "role").unwrap_or("reasoning"),
              subagent_run_id=sid,
            ),
          )
        "REASONING_MESSAGE_CONTENT" =>
          Some(
            ReasoningMessageContent(
              message_id=req_str(m, "messageId"),
              delta=req_str(m, "delta"),
              subagent_run_id=sid,
            ),
          )
        "REASONING_MESSAGE_END" =>
          Some(
            ReasoningMessageEnd(
              message_id=req_str(m, "messageId"),
              subagent_run_id=sid,
            ),
          )
        "REASONING_END" =>
          Some(
            ReasoningEnd(
              message_id=req_str(m, "messageId"),
              subagent_run_id=sid,
            ),
          )
        "STEP_STARTED" =>
          Some(
            StepStarted(step_name=req_str(m, "stepName"), subagent_run_id=sid),
          )
        "STEP_FINISHED" =>
          Some(
            StepFinished(step_name=req_str(m, "stepName"), subagent_run_id=sid),
          )
        "RUN_STARTED" =>
          Some(
            RunStarted(
              thread_id=req_str(m, "threadId"),
              run_id=req_str(m, "runId"),
              protocol_version=str_field(m, "protocolVersion"),
            ),
          )
        "RUN_FINISHED" =>
          Some(
            RunFinished(
              thread_id=req_str(m, "threadId"),
              run_id=req_str(m, "runId"),
              outcome=m.get("outcome"),
              usage=m.get("usage"),
            ),
          )
        "RUN_ERROR" =>
          Some(
            RunError(
              message=req_str(m, "message"),
              code=str_field(m, "code"),
              subagent_run_id=sid,
            ),
          )
        "SUBAGENT_STARTED" =>
          Some(SubagentStarted(subagent_run_id=req_str(m, "subagentRunId")))
        "SUBAGENT_FINISHED" =>
          Some(SubagentFinished(subagent_run_id=req_str(m, "subagentRunId")))
        "SUBAGENT_ERROR" =>
          Some(
            SubagentError(
              subagent_run_id=req_str(m, "subagentRunId"),
              message=req_str(m, "message"),
            ),
          )
        other => Some(Other(event_type=other, fields=m))
      }
    }
    _ => None
  }
}

///|
/// Encode a `RunAgentInput` as JSON.
pub fn RunAgentInput::to_json(self : RunAgentInput) -> Json {
  let m : Map[String, Json] = {
    "threadId": Json::string(self.thread_id),
    "runId": Json::string(self.run_id),
    "messages": Json::array(self.messages.map(msg => msg.to_json())),
    "tools": Json::array(self.tools.map(t => t.to_json())),
    "context": Json::array(self.context.map(c => c.to_json())),
  }
  opt_put(m, "protocolVersion", self.protocol_version)
  opt_put(m, "parentRunId", self.parent_run_id)
  if self.state is Some(s) {
    m["state"] = s
  }
  if self.forwarded_props is Some(p) {
    m["forwardedProps"] = p
  }
  Json::object(m)
}

///|
pub fn AgUiContext::to_json(self : AgUiContext) -> Json {
  Json::object({
    "description": Json::string(self.description),
    "value": Json::string(self.value),
  })
}

///|
pub fn AgUiTool::to_json(self : AgUiTool) -> Json {
  let m : Map[String, Json] = {
    "name": Json::string(self.name),
    "description": Json::string(self.description),
  }
  if self.parameters is Some(p) {
    m["parameters"] = p
  }
  Json::object(m)
}

///|
pub fn AgUiMessage::role(self : AgUiMessage) -> String {
  match self {
    Developer(..) => "developer"
    System(..) => "system"
    User(..) => "user"
    Assistant(..) => "assistant"
    Tool(..) => "tool"
    Activity(..) => "activity"
    Reasoning(..) => "reasoning"
  }
}

///|
pub fn AgUiMessage::to_json(self : AgUiMessage) -> Json {
  let m : Map[String, Json] = { "role": Json::string(self.role()) }
  match self {
    Developer(id~, content~, metadata~) | System(id~, content~, metadata~) => {
      m["id"] = Json::string(id)
      m["content"] = Json::string(content)
      if metadata is Some(meta) {
        m["metadata"] = Json::object(meta)
      }
    }
    User(id~, content~, metadata~) => {
      m["id"] = Json::string(id)
      m["content"] = content.to_json()
      if metadata is Some(meta) {
        m["metadata"] = Json::object(meta)
      }
    }
    Assistant(id~, content~, tool_calls~, metadata~) => {
      m["id"] = Json::string(id)
      if content is Some(c) {
        m["content"] = Json::string(c)
      }
      if !tool_calls.is_empty() {
        m["toolCalls"] = Json::array(tool_calls.map(c => c.to_json()))
      }
      if metadata is Some(meta) {
        m["metadata"] = Json::object(meta)
      }
    }
    Tool(id~, tool_call_id~, content~, error~, metadata~) => {
      m["id"] = Json::string(id)
      m["toolCallId"] = Json::string(tool_call_id)
      m["content"] = content.to_json()
      opt_put(m, "error", error)
      if metadata is Some(meta) {
        m["metadata"] = Json::object(meta)
      }
    }
    Activity(id~, activity_type~, metadata~) => {
      m["id"] = Json::string(id)
      m["activityType"] = Json::string(activity_type)
      if metadata is Some(meta) {
        m["metadata"] = Json::object(meta)
      }
    }
    Reasoning(id~, content~, metadata~) => {
      m["id"] = Json::string(id)
      m["content"] = Json::string(content)
      if metadata is Some(meta) {
        m["metadata"] = Json::object(meta)
      }
    }
  }
  Json::object(m)
}

///|
pub fn AgUiContent::to_json(self : AgUiContent) -> Json {
  match self {
    Text(s) => Json::string(s)
    Parts(parts) => Json::array(parts.map(p => p.to_json()))
  }
}

///|
pub fn AgUiContentPart::to_json(self : AgUiContentPart) -> Json {
  match self {
    Text(text~) =>
      Json::object({ "type": Json::string("text"), "text": Json::string(text) })
    Image(source~) => source_part_json("image", source)
    Audio(source~) => source_part_json("audio", source)
    Video(source~) => source_part_json("video", source)
    Document(source~) => source_part_json("document", source)
  }
}

///|
fn source_part_json(typ : String, source : AgUiPartSource) -> Json {
  Json::object({ "type": Json::string(typ), "source": source.to_json() })
}

///|
pub fn AgUiPartSource::to_json(self : AgUiPartSource) -> Json {
  match self {
    Data(mime_type~, value~) =>
      Json::object({
        "type": Json::string("data"),
        "mimeType": Json::string(mime_type),
        "value": Json::string(value),
      })
    Url(mime_type~, value~) => {
      let m : Map[String, Json] = {
        "type": Json::string("url"),
        "value": Json::string(value),
      }
      opt_put(m, "mimeType", mime_type)
      Json::object(m)
    }
    FileHandle(mime_type~, value~) => {
      let m : Map[String, Json] = {
        "type": Json::string("file"),
        "value": Json::string(value),
      }
      opt_put(m, "mimeType", mime_type)
      Json::object(m)
    }
  }
}

///|
pub fn AgUiToolCall::to_json(self : AgUiToolCall) -> Json {
  Json::object({
    "id": Json::string(self.id),
    "type": Json::string("function"),
    "function": Json::object({
      "name": Json::string(self.name),
      "arguments": Json::string(self.arguments),
    }),
  })
}

///|
fn source_from_json(j : Json) -> AgUiPartSource? {
  match j {
    Object(m) => {
      let typ = req_str(m, "type")
      let value = req_str(m, "value")
      let mime = str_field(m, "mimeType")
      match typ {
        "data" =>
          Some(
            Data(mime_type=mime.unwrap_or("application/octet-stream"), value~),
          )
        "url" => Some(Url(mime_type=mime, value~))
        "file" => Some(FileHandle(mime_type=mime, value~))
        _ => None
      }
    }
    _ => None
  }
}

///|
fn content_part_from_json(j : Json) -> AgUiContentPart? {
  match j {
    Object(m) => {
      let typ = req_str(m, "type")
      match typ {
        "text" => Some(Text(text=req_str(m, "text")))
        "image" =>
          match m.get("source") {
            Some(s) =>
              match source_from_json(s) {
                Some(source) => Some(Image(source~))
                None => None
              }
            None => None
          }
        "audio" =>
          match m.get("source") {
            Some(s) =>
              match source_from_json(s) {
                Some(source) => Some(Audio(source~))
                None => None
              }
            None => None
          }
        "video" =>
          match m.get("source") {
            Some(s) =>
              match source_from_json(s) {
                Some(source) => Some(Video(source~))
                None => None
              }
            None => None
          }
        "document" =>
          match m.get("source") {
            Some(s) =>
              match source_from_json(s) {
                Some(source) => Some(Document(source~))
                None => None
              }
            None => None
          }
        _ => None
      }
    }
    _ => None
  }
}

///|
fn content_from_json(j : Json) -> AgUiContent {
  match j {
    String(s) => Text(s)
    Array(arr) => {
      let parts : Array[AgUiContentPart] = []
      for p in arr {
        if content_part_from_json(p) is Some(part) {
          parts.push(part)
        }
      }
      Parts(parts)
    }
    _ => Text("")
  }
}

///|
fn tool_call_from_json(j : Json) -> AgUiToolCall? {
  match j {
    Object(m) => {
      let id = req_str(m, "id")
      let (name, arguments) = match m.get("function") {
        Some(Object(fnm)) => (req_str(fnm, "name"), req_str(fnm, "arguments"))
        _ => (req_str(m, "name"), req_str(m, "arguments"))
      }
      Some({ id, name, arguments, })
    }
    _ => None
  }
}

///|
fn metadata_from_json(j : Json?) -> AgUiMetadata? {
  match j {
    Some(Object(m)) => Some(m)
    _ => None
  }
}

///|
/// Decode a conversation message from JSON.
pub fn AgUiMessage::from_json(j : Json) -> AgUiMessage? {
  match j {
    Object(m) => {
      let id = req_str(m, "id")
      let metadata = metadata_from_json(m.get("metadata"))
      match req_str(m, "role") {
        "developer" =>
          Some(Developer(id~, content=req_str(m, "content"), metadata~))
        "system" => Some(System(id~, content=req_str(m, "content"), metadata~))
        "user" =>
          Some(
            User(
              id~,
              content=content_from_json(
                m.get("content").unwrap_or(Json::string("")),
              ),
              metadata~,
            ),
          )
        "assistant" => {
          let tool_calls : Array[AgUiToolCall] = []
          match m.get("toolCalls") {
            Some(Array(arr)) =>
              for c in arr {
                if tool_call_from_json(c) is Some(call) {
                  tool_calls.push(call)
                }
              }
            _ => ()
          }
          Some(
            Assistant(
              id~,
              content=str_field(m, "content"),
              tool_calls~,
              metadata~,
            ),
          )
        }
        "tool" =>
          Some(
            Tool(
              id~,
              tool_call_id=req_str(m, "toolCallId"),
              content=content_from_json(
                m.get("content").unwrap_or(Json::string("")),
              ),
              error=str_field(m, "error"),
              metadata~,
            ),
          )
        "activity" =>
          Some(
            Activity(id~, activity_type=req_str(m, "activityType"), metadata~),
          )
        "reasoning" =>
          Some(Reasoning(id~, content=req_str(m, "content"), metadata~))
        _ => None
      }
    }
    _ => None
  }
}

///|
/// Decode a `RunAgentInput` from JSON.
pub fn RunAgentInput::from_json(j : Json) -> RunAgentInput? {
  match j {
    Object(m) => {
      let messages : Array[AgUiMessage] = []
      match m.get("messages") {
        Some(Array(arr)) =>
          for msg in arr {
            if AgUiMessage::from_json(msg) is Some(decoded) {
              messages.push(decoded)
            }
          }
        _ => ()
      }
      let tools : Array[AgUiTool] = []
      match m.get("tools") {
        Some(Array(arr)) =>
          for t in arr {
            match t {
              Object(tm) =>
                tools.push({
                  name: req_str(tm, "name"),
                  description: req_str(tm, "description"),
                  parameters: tm.get("parameters"),
                  metadata: metadata_from_json(tm.get("metadata")),
                })
              _ => ()
            }
          }
        _ => ()
      }
      let context : Array[AgUiContext] = []
      match m.get("context") {
        Some(Array(arr)) =>
          for c in arr {
            match c {
              Object(cm) =>
                context.push({
                  description: req_str(cm, "description"),
                  value: req_str(cm, "value"),
                })
              _ => ()
            }
          }
        _ => ()
      }
      Some(
        RunAgentInput::make(
          thread_id=req_str(m, "threadId"),
          run_id=req_str(m, "runId"),
          messages=messages[:],
          tools=tools[:],
          context=context[:],
          protocol_version?=str_field(m, "protocolVersion"),
          parent_run_id?=str_field(m, "parentRunId"),
          state?=m.get("state"),
          forwarded_props?=m.get("forwardedProps"),
        ),
      )
    }
    _ => None
  }
}
