/// - **Overlay**: higher-order — Effect-v4 `AgUi` conversions between
///   `RunAgentInput` / stream parts and AG-UI events (`toPrompt`,
///   `fromStreamParts`, `withRunLifecycle`).

///|
/// The marker `from_stream_parts` puts on failed tool results, which AG-UI
/// clients keep on the tool message they send back.
fn has_failure_marker(metadata : AgUiMetadata?) -> Bool {
  match metadata {
    None => false
    Some(m) =>
      match m.get("effect/ai") {
        Some(Object(marker)) =>
          match marker.get("isFailure") {
            Some(True) => true
            _ => false
          }
        _ => false
      }
  }
}

///|
fn parse_json_value(text : String) -> Json {
  @json.parse(text) catch {
    _ => Json::string(text)
  }
}

///|
/// A conservative WHATWG-style `URL.canParse` check: a non-empty scheme, a
/// `://` separator, and a host that is not empty or punctuation-only.
fn can_parse_url(s : String) -> Bool {
  let mut i = 0
  while i + 2 < s.length() {
    if s[i:i + 3].to_owned() == "://" {
      if i == 0 {
        return false
      }
      let rest = s[i + 3:].to_owned()
      return rest.length() > 0 &&
        !rest.has_prefix("/") &&
        !rest.has_prefix("?") &&
        !rest.has_prefix("#")
    }
    i = i + 1
  }
  false
}

///|
fn default_media_type(part : AgUiContentPart) -> String {
  match part {
    Image(..) => "image/*"
    Audio(..) => "audio/*"
    Video(..) => "video/*"
    Document(..) => "application/octet-stream"
    Text(..) => "text/plain"
  }
}

///|
fn user_parts(parts : Array[AgUiContentPart]) -> Array[PromptPart] {
  let out : Array[PromptPart] = []
  for part in parts {
    match part {
      Text(text~) => out.push(text_part(text~))
      media => {
        let source = match media {
          Image(source~)
          | Audio(source~)
          | Video(source~)
          | Document(source~) => Some(source)
          Text(..) => None
        }
        match source {
          None => ()
          Some(Data(mime_type~, value~)) =>
            out.push(file_part(media_type=mime_type, data=Base64(value)))
          Some(Url(mime_type~, value~)) =>
            if can_parse_url(value) {
              out.push(
                file_part(
                  media_type=mime_type.unwrap_or(default_media_type(media)),
                  data=Url(value),
                ),
              )
            }
          Some(FileHandle(..)) => ()
        }
      }
    }
  }
  out
}

///|
fn content_as_json(content : AgUiContent) -> Json {
  match content {
    Text(s) => parse_json_value(s)
    Parts(_) => content.to_json()
  }
}

///|
/// Convert the conversation in an AG-UI run input into a `Prompt` (Effect
/// `AgUi.toPrompt`).
///
/// User and assistant messages keep their text. Assistant tool calls become
/// tool-call parts with their JSON arguments parsed. Each tool message
/// becomes a tool-result named after the latest preceding assistant tool
/// call with its id. Activity and reasoning messages, provider file handles,
/// and tool messages that answer no preceding tool call are dropped.
///
/// By default `system` and `developer` messages and the input's `context`
/// are dropped, so a browser cannot replace the server's instructions. Set
/// `trust_client_instructions` to keep them: `system` and `developer`
/// messages then become system messages in place, and `context` becomes a
/// leading system message.
#alias(toPrompt)
pub fn to_prompt(
  input : RunAgentInput,
  trust_client_instructions~ : Bool = false,
) -> Prompt {
  let tool_names : Map[String, String] = Map([])
  let messages : Array[Message] = []
  if trust_client_instructions && input.context.length() > 0 {
    let lines : Array[String] = []
    for ctx in input.context {
      lines.push("\{ctx.description}:\n\{ctx.value}")
    }
    messages.push(system_message(content=lines.join("\n\n")))
  }
  for message in input.messages {
    match message {
      System(content~, ..) | Developer(content~, ..) =>
        if trust_client_instructions {
          messages.push(system_message(content~))
        }
      User(content~, ..) =>
        match content {
          Text(text) => messages.push(user_message_text(text))
          Parts(parts) =>
            messages.push(user_message(content=user_parts(parts)[:]))
        }
      Assistant(content~, tool_calls~, ..) => {
        let parts : Array[PromptPart] = []
        if content is Some(text) {
          if text.length() > 0 {
            parts.push(text_part(text~))
          }
        }
        for tool_call in tool_calls {
          tool_names[tool_call.id] = tool_call.name
          parts.push(
            tool_call_part(
              id=tool_call.id,
              name=tool_call.name,
              params=parse_json_value(tool_call.arguments),
            ),
          )
        }
        if parts.length() > 0 {
          messages.push(assistant_message(content=parts[:]))
        }
      }
      Tool(tool_call_id~, content~, error~, metadata~, ..) =>
        match tool_names.get(tool_call_id) {
          None => ()
          Some(name) => {
            let is_failure = error is Some(_) || has_failure_marker(metadata)
            let result = match error {
              Some(err) => Json::string(err)
              None => content_as_json(content)
            }
            messages.push(
              tool_message(content=[
                tool_result_part(id=tool_call_id, name~, is_failure~, result~),
              ]),
            )
          }
        }
      Activity(..) | Reasoning(..) => ()
    }
  }
  Prompt::from_messages(messages[:])
}

///|
let model_error_message : String = "The model reported an error."

///|
let run_error_message : String = "The agent run failed."

///|
let subagent_unfinished_message : String = "The subagent did not finish."

///|
fn failure_metadata() -> AgUiMetadata {
  let inner : Map[String, Json] = { "isFailure": Json::boolean(true) }
  let meta : AgUiMetadata = Map([])
  meta["effect/ai"] = Json::object(inner)
  meta
}

///|
fn encode_result_content(encoded : Json) -> String {
  match encoded {
    String(s) => s
    _ => encoded.stringify()
  }
}

///|
fn tool_call_start_event(
  id : String,
  name : String,
  parent_message_id : String?,
) -> AgUiEvent {
  ToolCallStart(
    tool_call_id=id,
    tool_call_name=name,
    parent_message_id~,
    subagent_run_id=None,
  )
}

///|
/// Convert one model response part into zero or more AG-UI events, updating
/// the streaming bookkeeping (Effect `AgUi.fromStreamParts` inner `toEvents`).
fn events_for_part(
  part : ResponsePart,
  id_generator : IdGenerator,
  parent_message_id : @State.Ref[String?],
  streamed_tool_calls : @State.Ref[Map[String, Unit]],
  in_step : @State.Ref[Bool],
  step : @State.Ref[Int32],
) -> Array[AgUiEvent] {
  let prefix : Array[AgUiEvent] = []
  if !in_step.get() {
    in_step.set(true)
    step.set(step.get() + 1)
    prefix.push(
      StepStarted(step_name="step-\{step.get()}", subagent_run_id=None),
    )
  }
  let events : Array[AgUiEvent] = []
  match part {
    TextStart(id~, ..) => {
      parent_message_id.set(Some(id))
      events.push(
        TextMessageStart(message_id=id, role="assistant", subagent_run_id=None),
      )
    }
    TextDelta(id~, delta~, ..) =>
      events.push(
        TextMessageContent(message_id=id, delta~, subagent_run_id=None),
      )
    TextEnd(id~, ..) =>
      events.push(TextMessageEnd(message_id=id, subagent_run_id=None))
    ReasoningStart(id~, ..) => {
      events.push(ReasoningStart(message_id=id, subagent_run_id=None))
      events.push(
        ReasoningMessageStart(
          message_id=id,
          role="reasoning",
          subagent_run_id=None,
        ),
      )
    }
    ReasoningDelta(id~, delta~, ..) =>
      events.push(
        ReasoningMessageContent(message_id=id, delta~, subagent_run_id=None),
      )
    ReasoningEnd(id~, ..) => {
      events.push(ReasoningMessageEnd(message_id=id, subagent_run_id=None))
      events.push(ReasoningEnd(message_id=id, subagent_run_id=None))
    }
    ToolParamsStart(id~, name~, ..) => {
      streamed_tool_calls.get()[id] = ()
      events.push(tool_call_start_event(id, name, parent_message_id.get()))
    }
    ToolParamsDelta(id~, delta~, ..) =>
      events.push(ToolCallArgs(tool_call_id=id, delta~, subagent_run_id=None))
    ToolParamsEnd(id~, ..) =>
      events.push(ToolCallEnd(tool_call_id=id, subagent_run_id=None))
    ToolCall(id~, name~, params~, ..) =>
      if streamed_tool_calls.get().get(id) is Some(_) {
        ()
      } else {
        events.push(tool_call_start_event(id, name, parent_message_id.get()))
        events.push(
          ToolCallArgs(
            tool_call_id=id,
            delta=params.stringify(),
            subagent_run_id=None,
          ),
        )
        events.push(ToolCallEnd(tool_call_id=id, subagent_run_id=None))
      }
    ToolResult(id~, encoded_result~, is_failure~, preliminary~, ..) =>
      if preliminary {
        ()
      } else {
        let message_id = id_generator.generate_id()
        let content = encode_result_content(encoded_result)
        if is_failure {
          events.push(
            ToolCallResult(
              message_id~,
              tool_call_id=id,
              content~,
              metadata=Some(failure_metadata()),
              subagent_run_id=None,
            ),
          )
        } else {
          events.push(
            ToolCallResult(
              message_id~,
              tool_call_id=id,
              content~,
              metadata=None,
              subagent_run_id=None,
            ),
          )
        }
      }
    Finish(..) => {
      in_step.set(false)
      parent_message_id.set(None)
      events.push(
        StepFinished(step_name="step-\{step.get()}", subagent_run_id=None),
      )
    }
    Error(..) =>
      events.push(
        RunError(message=model_error_message, code=None, subagent_run_id=None),
      )
    Text(..)
    | Reasoning(..)
    | ToolApprovalRequest(..)
    | File(..)
    | Source(..)
    | ResponseMetadata(..) => ()
  }
  let out : Array[AgUiEvent] = []
  for e in prefix {
    out.push(e)
  }
  for e in events {
    out.push(e)
  }
  out
}

///|
/// Convert a list of model response parts into AG-UI events (array form of
/// Effect `AgUi.fromStreamParts`).
pub fn events_from_parts(
  parts : ArrayView[ResponsePart],
  id_generator~ : IdGenerator = default_id_generator(),
) -> Array[AgUiEvent] {
  let parent_message_id : @State.Ref[String?] = @State.Ref::new(None)
  let streamed : @State.Ref[Map[String, Unit]] = @State.Ref::new(Map([]))
  let in_step : @State.Ref[Bool] = @State.Ref::new(false)
  let step : @State.Ref[Int32] = @State.Ref::new(0)
  let out : Array[AgUiEvent] = []
  for part in parts {
    for
      ev in events_for_part(
        part, id_generator, parent_message_id, streamed, in_step, step,
      ) {
      out.push(ev)
    }
  }
  out
}

///|
/// Convert the parts streamed by `LanguageModel.stream_text` into AG-UI
/// events (Effect `AgUi.fromStreamParts`).
///
/// Each model round becomes a step named `step-1`, `step-2`, and so on.
/// Text parts become `TEXT_MESSAGE_*` events, reasoning parts become a
/// reasoning span, and tool calls become `TOOL_CALL_*` events. Failed tool
/// results carry `{ "effect/ai": { isFailure: true } }` as metadata.
/// Failures of the input stream are kept; use `with_run_lifecycle` to open
/// and close the run.
#alias(fromStreamParts)
pub fn[E] from_stream_parts(
  parts : @Stream.Stream[ResponsePart, E],
  id_generator~ : IdGenerator = default_id_generator(),
) -> @Stream.Stream[AgUiEvent, E] {
  let parent_message_id : @State.Ref[String?] = @State.Ref::new(None)
  let streamed : @State.Ref[Map[String, Unit]] = @State.Ref::new(Map([]))
  let in_step : @State.Ref[Bool] = @State.Ref::new(false)
  let step : @State.Ref[Int32] = @State.Ref::new(0)
  parts.flat_map(fn(part) {
    let evs = events_for_part(
      part, id_generator, parent_message_id, streamed, in_step, step,
    )
    @Stream.Stream::from_iter(evs.iter())
  })
}

///|
fn open_set(
  open : @State.Ref[Array[(String, AgUiEvent)]],
  key : String,
  event : AgUiEvent,
) -> Unit {
  let items = open.get()
  let next : Array[(String, AgUiEvent)] = []
  let mut replaced = false
  for kv in items {
    if kv.0 == key {
      next.push((key, event))
      replaced = true
    } else {
      next.push(kv)
    }
  }
  if !replaced {
    next.push((key, event))
  }
  open.set(next)
}

///|
fn open_delete(
  open : @State.Ref[Array[(String, AgUiEvent)]],
  key : String,
) -> Unit {
  let next : Array[(String, AgUiEvent)] = []
  for kv in open.get() {
    if kv.0 != key {
      next.push(kv)
    }
  }
  open.set(next)
}

///|
fn close_open(
  open : @State.Ref[Array[(String, AgUiEvent)]],
) -> Array[AgUiEvent] {
  let items = open.get()
  let events : Array[AgUiEvent] = []
  let mut i = items.length()
  while i > 0 {
    i = i - 1
    events.push(items[i].1)
  }
  open.set([])
  events
}

///|
fn step_key(step_name : String, subagent_run_id : String?) -> String {
  let owner = match subagent_run_id {
    Some(id) => id
    None => "null"
  }
  "step:\{owner}:\{step_name}"
}

///|
fn attributed(event : AgUiEvent, subagent_run_id : String?) -> AgUiEvent {
  event.with_subagent_run_id(subagent_run_id)
}

///|
fn track_event(
  event : AgUiEvent,
  open : @State.Ref[Array[(String, AgUiEvent)]],
  ended : @State.Ref[Bool],
) -> Array[AgUiEvent] {
  if ended.get() {
    return []
  }
  match event {
    RunStarted(..) => return []
    RunFinished(..) => {
      ended.set(true)
      let out = close_open(open)
      out.push(event)
      return out
    }
    RunError(..) => {
      ended.set(true)
      return [event]
    }
    TextMessageStart(message_id~, subagent_run_id~, ..) =>
      open_set(
        open,
        "text:\{message_id}",
        attributed(
          TextMessageEnd(message_id~, subagent_run_id=None),
          subagent_run_id,
        ),
      )
    TextMessageEnd(message_id~, ..) => open_delete(open, "text:\{message_id}")
    ToolCallStart(tool_call_id~, subagent_run_id~, ..) =>
      open_set(
        open,
        "tool:\{tool_call_id}",
        attributed(
          ToolCallEnd(tool_call_id~, subagent_run_id=None),
          subagent_run_id,
        ),
      )
    ToolCallEnd(tool_call_id~, ..) => open_delete(open, "tool:\{tool_call_id}")
    ReasoningStart(message_id~, subagent_run_id~) =>
      open_set(
        open,
        "reasoning:\{message_id}",
        attributed(
          ReasoningEnd(message_id~, subagent_run_id=None),
          subagent_run_id,
        ),
      )
    ReasoningEnd(message_id~, ..) =>
      open_delete(open, "reasoning:\{message_id}")
    ReasoningMessageStart(message_id~, subagent_run_id~, ..) =>
      open_set(
        open,
        "reasoning-message:\{message_id}",
        attributed(
          ReasoningMessageEnd(message_id~, subagent_run_id=None),
          subagent_run_id,
        ),
      )
    ReasoningMessageEnd(message_id~, ..) =>
      open_delete(open, "reasoning-message:\{message_id}")
    StepStarted(step_name~, subagent_run_id~) =>
      open_set(
        open,
        step_key(step_name, subagent_run_id),
        attributed(
          StepFinished(step_name~, subagent_run_id=None),
          subagent_run_id,
        ),
      )
    StepFinished(step_name~, subagent_run_id~) =>
      open_delete(open, step_key(step_name, subagent_run_id))
    SubagentStarted(subagent_run_id~) =>
      open_set(
        open,
        "subagent:\{subagent_run_id}",
        SubagentError(subagent_run_id~, message=subagent_unfinished_message),
      )
    SubagentFinished(subagent_run_id~) | SubagentError(subagent_run_id~, ..) =>
      open_delete(open, "subagent:\{subagent_run_id}")
    TextMessageContent(..)
    | ToolCallArgs(..)
    | ToolCallResult(..)
    | ReasoningMessageContent(..)
    | Other(..) => ()
  }
  [event]
}

///|
/// Wrap a stream of AG-UI events in the lifecycle of one run (Effect
/// `AgUi.withRunLifecycle`).
///
/// `RUN_STARTED` is emitted first, with the run's ids and the protocol
/// version. When the input stream ends, any text message, tool call,
/// reasoning span, step, or subagent it left open is closed, most recently
/// opened first, and `RUN_FINISHED` is emitted. A `RUN_FINISHED` or
/// `RUN_ERROR` from the input stream ends the run. When the input stream
/// fails, the run ends with a `RUN_ERROR` whose message carries no error
/// details (`"The agent run failed."`).
#alias(withRunLifecycle)
pub fn[E] with_run_lifecycle(
  events : @Stream.Stream[AgUiEvent, E],
  thread_id~ : String,
  run_id~ : String,
) -> @Stream.Stream[AgUiEvent, E] {
  let open : @State.Ref[Array[(String, AgUiEvent)]] = @State.Ref::new([])
  let ended : @State.Ref[Bool] = @State.Ref::new(false)
  let started = RunStarted(
    thread_id~,
    run_id~,
    protocol_version=Some(protocol_version),
  )
  let finished = RunFinished(thread_id~, run_id~, outcome=None, usage=None)
  let tracked = events
    .flat_map(fn(event) {
      @Stream.Stream::from_iter(track_event(event, open, ended).iter())
    })
    .take_until(fn(event) {
      event.event_type() == "RUN_FINISHED" || event.event_type() == "RUN_ERROR"
    })
    .catch_all(fn(err) {
      ignore(err)
      ended.set(true)
      @Stream.Stream::succeed(
        RunError(message=run_error_message, code=None, subagent_run_id=None),
      )
    })
  let tail : @Stream.Stream[AgUiEvent, E] = @Stream.Stream::from_iterable(fn() {
    if ended.get() {
      let empty : Array[AgUiEvent] = []
      empty.iter()
    } else {
      let evs = close_open(open)
      evs.push(finished)
      evs.iter()
    }
  })
  @Stream.Stream::succeed(started).concat(tracked).concat(tail)
}

///|
/// `with_run_lifecycle` taking ids from a `RunAgentInput`.
pub fn[E] with_run_lifecycle_input(
  events : @Stream.Stream[AgUiEvent, E],
  input : RunAgentInput,
) -> @Stream.Stream[AgUiEvent, E] {
  with_run_lifecycle(events, thread_id=input.thread_id, run_id=input.run_id)
}

///|
/// Apply run lifecycle bookkeeping to an already-collected event array
/// (useful in tests).
pub fn with_run_lifecycle_parts(
  events : ArrayView[AgUiEvent],
  thread_id~ : String,
  run_id~ : String,
) -> Array[AgUiEvent] {
  let open : @State.Ref[Array[(String, AgUiEvent)]] = @State.Ref::new([])
  let ended : @State.Ref[Bool] = @State.Ref::new(false)
  let out : Array[AgUiEvent] = [
    RunStarted(thread_id~, run_id~, protocol_version=Some(protocol_version)),
  ]
  for event in events {
    if ended.get() {
      break
    }
    for ev in track_event(event, open, ended) {
      out.push(ev)
      if ev.event_type() == "RUN_FINISHED" || ev.event_type() == "RUN_ERROR" {
        break
      }
    }
  }
  if !ended.get() {
    for ev in close_open(open) {
      out.push(ev)
    }
    out.push(RunFinished(thread_id~, run_id~, outcome=None, usage=None))
  }
  out
}
