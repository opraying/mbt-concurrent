/// - **Overlay**: higher-order — Effect-v4 `LanguageModel` with scripted/mock providers, tool resolution, and structured output.

///|
/// How the model should format its reply (Effect `LanguageModel.ProviderOptions.responseFormat`).
#derive(Eq, @debug.Debug)
pub(all) enum ResponseFormat {
  Text
  Json(object_name~ : String, schema~ : Json)
}

///|
/// Tool choice for a generate call (Effect `ToolChoice`).
#derive(Eq, @debug.Debug)
pub(all) enum ToolChoice {
  Auto
  None_
  Required
  Named(name~ : String)
}

///|
/// Effect literal / object of this tool choice.
pub fn ToolChoice::to_json(self : ToolChoice) -> Json {
  match self {
    Auto => Json::string("auto")
    None_ => Json::string("none")
    Required => Json::string("required")
    Named(name~) =>
      Json::object({ "type": Json::string("tool"), "name": Json::string(name) })
  }
}

///|
/// Options passed to a provider implementation (Effect
/// `LanguageModel.ProviderOptions`).
#derive(Eq, @debug.Debug)
pub(all) struct ProviderRequest {
  prompt : Prompt
  tools : Array[Tool]
  response_format : ResponseFormat
  tool_choice : ToolChoice
  previous_response_id : String?
  incremental_prompt : Prompt?
  incremental_fallback : Bool
}

///|
/// Options for `generate_text` / `stream_text` / `generate_object`.
pub(all) struct GenerateOptions {
  prompt : Prompt
  toolkit : Toolkit?
  tool_choice : ToolChoice
  disable_tool_call_resolution : Bool
  allow_empty : Bool
  object_name : String?
  schema : Json?
  tracker : ResponseIdTracker?
  /// The most model rounds `Chat.stream_text` may run (Effect `maxSteps`).
  /// Defaults to `1`. `LanguageModel` ignores this field.
  max_steps : Int32
}

///|
/// Builds generate options. `prompt` is required; the rest default to text
/// generation without tools.
pub fn GenerateOptions::make(
  prompt~ : Prompt,
  toolkit? : Toolkit,
  tool_choice~ : ToolChoice = Auto,
  disable_tool_call_resolution~ : Bool = false,
  allow_empty~ : Bool = false,
  object_name? : String,
  schema? : Json,
  tracker? : ResponseIdTracker,
  max_steps~ : Int32 = 1,
) -> GenerateOptions {
  {
    prompt,
    toolkit,
    tool_choice,
    disable_tool_call_resolution,
    allow_empty,
    object_name,
    schema,
    tracker,
    max_steps: if max_steps < 1 {
      1
    } else {
      max_steps
    },
  }
}

///|
/// A completed text generation (Effect `LanguageModel.GenerateTextResponse`).
#derive(Eq, @debug.Debug)
pub(all) struct GenerateTextResponse {
  content : Array[ResponsePart]
}

///|
/// Builds a text response from parts.
pub fn GenerateTextResponse::make(
  content : ArrayView[ResponsePart],
) -> GenerateTextResponse {
  { content: content.to_owned(), }
}

///|
/// Concatenate complete text parts (Effect `GenerateTextResponse.text`).
pub fn GenerateTextResponse::text(self : GenerateTextResponse) -> String {
  response_text(self.content[:])
}

///|
/// Complete reasoning parts.
pub fn GenerateTextResponse::reasoning(
  self : GenerateTextResponse,
) -> Array[ResponsePart] {
  response_reasoning(self.content[:])
}

///|
/// Concatenated reasoning text, if any.
pub fn GenerateTextResponse::reasoning_text(
  self : GenerateTextResponse,
) -> String? {
  response_reasoning_text(self.content[:])
}

///|
/// Complete tool-call parts.
pub fn GenerateTextResponse::tool_calls(
  self : GenerateTextResponse,
) -> Array[ResponsePart] {
  response_tool_calls(self.content[:])
}

///|
/// Complete tool-result parts.
pub fn GenerateTextResponse::tool_results(
  self : GenerateTextResponse,
) -> Array[ResponsePart] {
  response_tool_results(self.content[:])
}

///|
/// Finish reason, or `Unknown` when no finish part is present.
pub fn GenerateTextResponse::finish_reason(
  self : GenerateTextResponse,
) -> FinishReason {
  response_finish_reason(self.content[:])
}

///|
/// Usage from the finish part, or empty usage.
pub fn GenerateTextResponse::usage(self : GenerateTextResponse) -> Usage {
  response_usage(self.content[:])
}

///|
/// A structured-object generation (Effect `LanguageModel.GenerateObjectResponse`).
#derive(Eq, @debug.Debug)
pub(all) struct GenerateObjectResponse {
  content : Array[ResponsePart]
  value : Json?
}

///|
/// Builds an object response.
pub fn GenerateObjectResponse::make(
  content : ArrayView[ResponsePart],
  value? : Json,
) -> GenerateObjectResponse {
  { content: content.to_owned(), value, }
}

///|
/// Concatenate complete text parts.
pub fn GenerateObjectResponse::text(self : GenerateObjectResponse) -> String {
  response_text(self.content[:])
}

///|
/// Finish reason, or `Unknown`.
pub fn GenerateObjectResponse::finish_reason(
  self : GenerateObjectResponse,
) -> FinishReason {
  response_finish_reason(self.content[:])
}

///|
/// Usage from the finish part, or empty usage.
pub fn GenerateObjectResponse::usage(self : GenerateObjectResponse) -> Usage {
  response_usage(self.content[:])
}

///|
/// A language model built from generate / stream hooks (Effect
/// `LanguageModel.make`).
pub(all) struct LanguageModel {
  generate_text_fn : (ProviderRequest) -> Array[ResponsePart] raise AiError
  stream_text_fn : ((ProviderRequest) -> Array[ResponsePart] raise AiError)?
  stream_parts_fn : ((ProviderRequest) -> @Stream.Stream[ResponsePart, AiError])?
  supports_system_messages_in_history : Bool
  codec_transformer : CodecTransformer
}

///|
/// Default structured-output schema codec transformer (Effect
/// `LanguageModel.defaultCodecTransformer`).
pub fn LanguageModel::default_codec_transformer(schema : Json) -> Json {
  default_codec_transformer(schema)
}

///|
/// Derive a default object name from a JSON Schema title or identifier, or
/// `"schema"` (Effect `LanguageModel.getObjectName`).
pub fn get_object_name(schema : Json, fallback~ : String = "schema") -> String {
  match schema {
    Object(m) => {
      match m.get("title") {
        Some(String(s)) if s.length() > 0 => return s
        _ => ()
      }
      match m.get("identifier") {
        Some(String(s)) if s.length() > 0 => return s
        _ => ()
      }
      fallback
    }
    _ => fallback
  }
}

///|
fn resolve_tools(
  parts : Array[ResponsePart],
  toolkit : Toolkit,
) -> Array[ResponsePart] raise AiError {
  let out : Array[ResponsePart] = []
  for part in parts {
    out.push(part)
    match part {
      ToolCall(id~, name~, params~, provider_executed~, metadata~) => {
        ignore(metadata)
        if provider_executed {
          continue
        }
        match toolkit.get(name) {
          None => ()
          Some(tool) =>
            if tool.is_client_executed() {
              ()
            } else {
              let result = toolkit.handle(name, params, tool_call_id=id)
              out.push(
                tool_result_response(
                  id~,
                  name~,
                  is_failure=result.is_failure,
                  result=result.result,
                  encoded_result=result.encoded_result,
                  provider_executed=false,
                  preliminary=result.preliminary,
                ),
              )
            }
        }
      }
      _ => ()
    }
  }
  out
}

///|
fn prepare_request(
  options : GenerateOptions,
  response_format : ResponseFormat,
) -> ProviderRequest {
  let mut previous : String? = None
  let mut incremental : Prompt? = None
  match options.tracker {
    Some(tracker) =>
      match tracker.prepare_unsafe(options.prompt) {
        Some(prepared) => {
          previous = Some(prepared.previous_response_id)
          incremental = Some(prepared.prompt)
        }
        None => ()
      }
    None => ()
  }
  let tools = match options.toolkit {
    Some(tk) => tk.tool_list()
    None => []
  }
  let tool_choice = if tools.is_empty() { None_ } else { options.tool_choice }
  {
    prompt: options.prompt,
    tools,
    response_format,
    tool_choice,
    previous_response_id: previous,
    incremental_prompt: incremental,
    incremental_fallback: false,
  }
}

///|
fn maybe_mark_tracker(
  options : GenerateOptions,
  request : ProviderRequest,
  parts : ArrayView[ResponsePart],
) -> Unit {
  match options.tracker {
    None => ()
    Some(tracker) => {
      let mut response_id : String? = None
      for part in parts {
        match part {
          ResponseMetadata(id~, ..) =>
            if id is Some(v) {
              response_id = Some(v)
            }
          _ => ()
        }
      }
      if response_id is Some(id) {
        let messages = match request.incremental_prompt {
          Some(p) => p.content
          None => request.prompt.content
        }
        tracker.mark_parts(messages[:], id)
      }
    }
  }
}

///|
/// Build a language model from a generate hook (Effect `LanguageModel.make`).
/// When `stream_text` is omitted, `stream_text` emits the generate hook's
/// parts in order.
pub fn LanguageModel::make(
  generate_text : (ProviderRequest) -> Array[ResponsePart] raise AiError,
  stream_text? : (ProviderRequest) -> Array[ResponsePart] raise AiError,
  stream_parts? : (ProviderRequest) -> @Stream.Stream[ResponsePart, AiError],
  supports_system_messages_in_history~ : Bool = true,
  codec_transformer~ : CodecTransformer = default_codec_transformer,
) -> LanguageModel {
  {
    generate_text_fn: generate_text,
    stream_text_fn: stream_text,
    stream_parts_fn: stream_parts,
    supports_system_messages_in_history,
    codec_transformer,
  }
}

///|
/// A scripted model that returns the next prepared turn on each call.
/// Turns are consumed in order; a call past the last turn fails with
/// `InvalidResponseError`.
pub fn LanguageModel::scripted(
  turns : ArrayView[Array[ResponsePart]],
) -> LanguageModel {
  let remaining : @State.Ref[Array[Array[ResponsePart]]] = @State.Ref::new(
    turns.iter().map(t => t).to_array(),
  )
  LanguageModel::make(fn(_request) -> Array[ResponsePart] raise AiError {
    let all = remaining.get()
    if all.is_empty() {
      raise AiError::make(
        source="LanguageModel",
        operation="generateText",
        reason=InvalidResponseError(
          description="no scripted turn remaining",
          metadata=Map([]),
          http=None,
        ),
      )
    }
    let head = all[0]
    let tail : Array[Array[ResponsePart]] = []
    let mut i = 1
    while i < all.length() {
      tail.push(all[i])
      i = i + 1
    }
    remaining.set(tail)
    head
  })
}

///|
fn LanguageModel::run_generate(
  self : LanguageModel,
  options : GenerateOptions,
  response_format : ResponseFormat,
  operation~ : String,
) -> Array[ResponsePart] raise AiError {
  ignore(operation)
  let request = prepare_request(options, response_format)
  let raw = (self.generate_text_fn)(request)
  let resolved = if options.disable_tool_call_resolution {
    raw
  } else {
    match options.toolkit {
      Some(tk) => resolve_tools(raw, tk)
      None => raw
    }
  }
  maybe_mark_tracker(options, request, resolved[:])
  resolved
}

///|
/// Generate a text response (Effect `LanguageModel.generateText`).
pub fn LanguageModel::generate_text(
  self : LanguageModel,
  options : GenerateOptions,
) -> GenerateTextResponse raise AiError {
  let parts = self.run_generate(options, Text, operation="generateText")
  GenerateTextResponse::make(parts[:])
}

///|
/// Generate a text response from a raw user-text prompt.
pub fn LanguageModel::generate_text_from(
  self : LanguageModel,
  prompt : String,
  toolkit? : Toolkit,
) -> GenerateTextResponse raise AiError {
  self.generate_text(
    GenerateOptions::make(prompt=Prompt::make(prompt), toolkit?),
  )
}

///|
fn parse_object_value(text : String, allow_empty : Bool) -> Json? raise AiError {
  let trimmed = text.trim().to_owned()
  if trimmed.length() == 0 {
    if allow_empty {
      return None
    }
    raise AiError::make(
      source="LanguageModel",
      operation="generateObject",
      reason=StructuredOutputError(
        description="model returned empty output",
        response_text=text,
        metadata=Map([]),
        usage=None,
      ),
    )
  }
  match unsafe_secure_json_parse(trimmed) {
    Err(msg) =>
      raise AiError::make(
        source="LanguageModel",
        operation="generateObject",
        reason=StructuredOutputError(
          description=msg,
          response_text=text,
          metadata=Map([]),
          usage=None,
        ),
      )
    Ok(json) => Some(json)
  }
}

///|
/// Generate a structured JSON object (Effect `LanguageModel.generateObject`).
/// The model is asked for JSON; the first complete text part is parsed. When
/// `allow_empty` is set, an empty reply becomes `value = None`.
pub fn LanguageModel::generate_object(
  self : LanguageModel,
  options : GenerateOptions,
) -> GenerateObjectResponse raise AiError {
  let object_name = match options.object_name {
    Some(n) => n
    None =>
      match options.schema {
        Some(s) => get_object_name(s)
        None => "schema"
      }
  }
  let schema = (self.codec_transformer)(
    options.schema.unwrap_or(Json::object(Map([]))),
  )
  let parts = self.run_generate(
    options,
    Json(object_name~, schema~),
    operation="generateObject",
  )
  let value = parse_object_value(response_text(parts[:]), options.allow_empty)
  GenerateObjectResponse::make(parts[:], value?)
}

///|
/// Stream one raw part, then a resolved tool result when the toolkit can
/// handle that call on the server.
fn resolve_stream_part(
  part : ResponsePart,
  toolkit : Toolkit,
) -> @Stream.Stream[ResponsePart, AiError] {
  match part {
    ToolCall(id~, name~, params~, provider_executed~, metadata~) => {
      ignore(metadata)
      if provider_executed {
        return @Stream.Stream::succeed(part)
      }
      match toolkit.get(name) {
        None => @Stream.Stream::succeed(part)
        Some(tool) =>
          if tool.is_client_executed() {
            @Stream.Stream::succeed(part)
          } else {
            let result = toolkit.handle(name, params, tool_call_id=id) catch {
              e => return @Stream.Stream::fail(e)
            }
            @Stream.Stream::from_array([
              part,
              tool_result_response(
                id~,
                name~,
                is_failure=result.is_failure,
                result=result.result,
                encoded_result=result.encoded_result,
                provider_executed=false,
                preliminary=result.preliminary,
              ),
            ])
          }
      }
    }
    _ => @Stream.Stream::succeed(part)
  }
}

///|
/// Stream text parts (Effect `LanguageModel.streamText`). When a `stream_parts`
/// hook is provided, parts are pulled incrementally; otherwise the array hook
/// (or `generate_text`) is collected and then emitted one part at a time.
/// Server tool calls are resolved as they appear, so a `tool-result` follows
/// its `tool-call` before later parts.
pub fn LanguageModel::stream_text(
  self : LanguageModel,
  options : GenerateOptions,
) -> @Stream.Stream[ResponsePart, AiError] {
  let request = prepare_request(options, Text)
  let raw = match self.stream_parts_fn {
    Some(h) => h(request)
    None => {
      let hook = match self.stream_text_fn {
        Some(h) => h
        None => self.generate_text_fn
      }
      let parts = hook(request) catch { e => return @Stream.Stream::fail(e) }
      @Stream.Stream::from_iter(parts.iter())
    }
  }
  let resolved = if options.disable_tool_call_resolution {
    raw
  } else {
    match options.toolkit {
      Some(tk) => raw.flat_map(fn(part) { resolve_stream_part(part, tk) })
      None => raw
    }
  }
  let acc : @State.Ref[Array[ResponsePart]] = @State.Ref::new([])
  resolved
  .tap(fn(part) { acc.get().push(part) })
  .ensuring(() => maybe_mark_tracker(options, request, acc.get()[:]))
}
