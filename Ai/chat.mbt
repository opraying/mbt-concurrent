/// - **Overlay**: raii — Effect-v4 `Chat` conversation history on top of `LanguageModel`.

///|
/// Raised when a persisted chat id is not in the store (Effect
/// `Chat.ChatNotFoundError`).
#derive(Eq, @debug.Debug)
pub(all) suberror ChatNotFoundError {
  ChatNotFound(chat_id~ : String)
}

///|
/// Builds a `ChatNotFoundError`.
pub fn ChatNotFoundError::make(chat_id : String) -> ChatNotFoundError {
  ChatNotFound(chat_id~)
}

///|
/// The missing chat identifier.
pub fn ChatNotFoundError::chat_id(self : ChatNotFoundError) -> String {
  match self {
    ChatNotFound(chat_id~) => chat_id
  }
}

///|
/// A mutable conversation (Effect `Chat`).
pub(all) struct Chat {
  history : @State.Ref[Prompt]
}

///|
/// An empty chat (Effect `Chat.empty`).
pub fn Chat::empty() -> Chat {
  { history: @State.Ref::new(Prompt::empty()), }
}

///|
/// A chat whose history is `prompt` (Effect `Chat.fromPrompt`).
pub fn Chat::from_prompt(prompt : Prompt) -> Chat {
  { history: @State.Ref::new(prompt), }
}

///|
/// A chat reconstructed from an encoded prompt JSON value (Effect
/// `Chat.fromExport`).
pub fn Chat::from_export(data : Json) -> Chat raise AiError {
  match Prompt::from_json(data) {
    Some(prompt) => Chat::from_prompt(prompt)
    None =>
      raise AiError::make(
        source="Chat",
        operation="fromExport",
        reason=InvalidUserInputError(description="failed to decode chat export"),
      )
  }
}

///|
/// A chat reconstructed from a JSON string (Effect `Chat.fromJson`).
pub fn Chat::from_json(data : String) -> Chat raise AiError {
  let parsed = @json.parse(data) catch {
    e =>
      raise (
        AiError::make(
          source="Chat",
          operation="fromJson",
          reason=InvalidUserInputError(description=e.to_string()),
        ),
      )
  }
  Chat::from_export(parsed)
}

///|
/// Current history (Effect `Chat.history` via `Ref.get`).
pub fn Chat::history(self : Chat) -> Prompt {
  self.history.get()
}

///|
/// Replace the history.
pub fn Chat::set_history(self : Chat, prompt : Prompt) -> Unit {
  self.history.set(prompt)
}

///|
/// Encoded history JSON `{ content: [...] }` (Effect `Chat.export`).
pub fn Chat::export_history(self : Chat) -> Json {
  self.history().to_json()
}

///|
/// Encoded history as a JSON string (Effect `Chat` JSON export).
pub fn Chat::to_json(self : Chat) -> String {
  self.export_history().stringify()
}

///|
/// Generate text, appending the input prompt and the model response to
/// history (Effect `Chat.generateText`).
pub fn Chat::generate_text(
  self : Chat,
  model : LanguageModel,
  options : GenerateOptions,
) -> GenerateTextResponse raise AiError {
  let old = self.history()
  let prompt = old.concat(options.prompt)
  let next_options = GenerateOptions::make(
    prompt~,
    toolkit?=options.toolkit,
    tool_choice=options.tool_choice,
    disable_tool_call_resolution=options.disable_tool_call_resolution,
    allow_empty=options.allow_empty,
    object_name?=options.object_name,
    schema?=options.schema,
    tracker?=options.tracker,
  )
  let response = model.generate_text(next_options)
  self.set_history(
    prompt.concat(Prompt::from_response_parts(response.content[:])),
  )
  response
}

///|
/// Generate text from a user-text prompt, appending to history.
pub fn Chat::generate_text_from(
  self : Chat,
  model : LanguageModel,
  text : String,
  toolkit? : Toolkit,
) -> GenerateTextResponse raise AiError {
  self.generate_text(
    model,
    GenerateOptions::make(prompt=Prompt::make(text), toolkit?=toolkit),
  )
}

///|
/// Generate a structured object, appending the turn to history
/// (Effect `Chat.generateObject`).
pub fn Chat::generate_object(
  self : Chat,
  model : LanguageModel,
  options : GenerateOptions,
) -> GenerateObjectResponse raise AiError {
  let old = self.history()
  let prompt = old.concat(options.prompt)
  let next_options = GenerateOptions::make(
    prompt~,
    toolkit?=options.toolkit,
    tool_choice=options.tool_choice,
    disable_tool_call_resolution=options.disable_tool_call_resolution,
    allow_empty=options.allow_empty,
    object_name?=options.object_name,
    schema?=options.schema,
    tracker?=options.tracker,
  )
  let response = model.generate_object(next_options)
  self.set_history(
    prompt.concat(Prompt::from_response_parts(response.content[:])),
  )
  response
}

///|
/// A copy of `options` whose prompt is `prompt` (other fields unchanged).
fn generate_options_with_prompt(options : GenerateOptions, prompt : Prompt) -> GenerateOptions {
  GenerateOptions::make(
    prompt~,
    toolkit?=options.toolkit,
    tool_choice=options.tool_choice,
    disable_tool_call_resolution=options.disable_tool_call_resolution,
    allow_empty=options.allow_empty,
    object_name?=options.object_name,
    schema?=options.schema,
    tracker?=options.tracker,
    max_steps=options.max_steps,
  )
}

///|
/// A round continues the `max_steps` loop when it ended in tool calls that
/// all have a final (non-preliminary) result (Effect `Chat.streamText`
/// `shouldContinue`). A client-executed tool call or an approval request
/// has none, and an incomplete finish ends the loop.
pub fn should_continue_round(round : ArrayView[ResponsePart]) -> Bool {
  let mut finish_is_tool_calls = false
  for part in round {
    match part {
      Finish(reason~, ..) =>
        if reason is ToolCalls {
          finish_is_tool_calls = true
        }
      _ => ()
    }
  }
  if !finish_is_tool_calls {
    return false
  }
  let pending : Array[String] = []
  fn add_pending(id : String) -> Unit {
    if !pending.contains(id) {
      pending.push(id)
    }
  }
  fn remove_pending(id : String) -> Unit {
    let mut i = 0
    while i < pending.length() {
      if pending[i] == id {
        pending.remove(i) |> ignore
        break
      }
      i = i + 1
    }
  }
  let mut saw_tool_call = false
  for part in round {
    match part {
      ToolCall(id~, ..) => {
        saw_tool_call = true
        add_pending(id)
      }
      ToolResult(id~, preliminary~, ..) =>
        if !preliminary {
          remove_pending(id)
        }
      _ => ()
    }
  }
  pending.is_empty() && saw_tool_call
}

///|
/// Stream text incrementally, appending completed and in-progress parts to
/// history when the stream ends, fails, or is interrupted (Effect
/// `Chat.streamText`). With `max_steps`, the chat calls the model again when
/// a round ended in tool calls that were all resolved, for at most
/// `max_steps` rounds.
pub fn Chat::stream_text(
  self : Chat,
  model : LanguageModel,
  options : GenerateOptions,
) -> @Stream.Stream[ResponsePart, AiError] {
  @Stream.Stream::suspend(() => {
    let max_steps = options.max_steps
    let completed : @State.Ref[Prompt] = @State.Ref::new(
      self.history().concat(options.prompt),
    )
    let parts : @State.Ref[Array[ResponsePart]] = @State.Ref::new([])
    fn complete_round() -> Array[ResponsePart] {
      let round = parts.get()
      completed.set(completed.get().concat(Prompt::from_response_parts(round[:])))
      parts.set([])
      round
    }
    fn run_round(step : Int) -> @Stream.Stream[ResponsePart, AiError] {
      let round_options = generate_options_with_prompt(options, completed.get())
      model
      .stream_text(round_options)
      .tap(fn(part) { parts.get().push(part) })
      .concat(
        @Stream.Stream::suspend(() => {
          let round = complete_round()
          if step < max_steps && should_continue_round(round[:]) {
            run_round(step + 1)
          } else {
            @Stream.Stream::empty()
          }
        }),
      )
    }
    run_round(1).ensuring(() => {
      self.set_history(
        completed.get().concat(Prompt::from_response_parts(parts.get()[:])),
      )
    })
  })
}
