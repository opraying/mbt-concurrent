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
/// Stream text, appending the completed turn to history when the stream
/// finishes successfully (Effect `Chat.streamText`).
pub fn Chat::stream_text(
  self : Chat,
  model : LanguageModel,
  options : GenerateOptions,
) -> @Stream.Stream[ResponsePart, AiError] raise AiError {
  let response = self.generate_text(model, options)
  @Stream.Stream::from_iter(response.content.iter())
}
