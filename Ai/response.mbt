/// - **Overlay**: sum-view — Effect-v4 `Response` parts, finish reasons, token usage, and generate-text helpers.

///|
/// Why a model stopped generating (Effect `Response.FinishReason`).
#derive(Eq, @debug.Debug)
pub(all) enum FinishReason {
  Stop
  Length
  ContentFilter
  ToolCalls
  Error
  Pause
  Other
  Unknown
}

///|
/// Effect literal of this finish reason (`"content-filter"`, `"tool-calls"`, ...).
pub fn FinishReason::to_string(self : FinishReason) -> String {
  match self {
    Stop => "stop"
    Length => "length"
    ContentFilter => "content-filter"
    ToolCalls => "tool-calls"
    Error => "error"
    Pause => "pause"
    Other => "other"
    Unknown => "unknown"
  }
}

///|
/// Parse an Effect finish-reason literal.
pub fn FinishReason::from_string(s : StringView) -> FinishReason {
  match s {
    "stop" => Stop
    "length" => Length
    "content-filter" => ContentFilter
    "tool-calls" => ToolCalls
    "error" => Error
    "pause" => Pause
    "other" => Other
    _ => Unknown
  }
}

///|
/// Input (prompt) token utilization (Effect `Response.Usage.inputTokens`).
#derive(Eq, @debug.Debug)
pub(all) struct InputTokenUsage {
  uncached : Int32?
  total : Int32?
  cache_read : Int32?
  cache_write : Int32?
}

///|
/// Builds `InputTokenUsage`.
pub fn InputTokenUsage::make(
  uncached? : Int32,
  total? : Int32,
  cache_read? : Int32,
  cache_write? : Int32,
) -> InputTokenUsage {
  { uncached, total, cache_read, cache_write, }
}

///|
/// An empty input-token usage record.
pub fn InputTokenUsage::empty() -> InputTokenUsage {
  InputTokenUsage::make()
}

///|
/// Output (response) token utilization (Effect `Response.Usage.outputTokens`).
#derive(Eq, @debug.Debug)
pub(all) struct OutputTokenUsage {
  total : Int32?
  text : Int32?
  reasoning : Int32?
}

///|
/// Builds `OutputTokenUsage`.
pub fn OutputTokenUsage::make(
  total? : Int32,
  text? : Int32,
  reasoning? : Int32,
) -> OutputTokenUsage {
  { total, text, reasoning, }
}

///|
/// An empty output-token usage record.
pub fn OutputTokenUsage::empty() -> OutputTokenUsage {
  OutputTokenUsage::make()
}

///|
/// Token usage for a language-model call (Effect `Response.Usage`).
#derive(Eq, @debug.Debug)
pub(all) struct Usage {
  input_tokens : InputTokenUsage
  output_tokens : OutputTokenUsage
}

///|
/// Builds `Usage`.
pub fn Usage::make(
  input_tokens~ : InputTokenUsage = InputTokenUsage::empty(),
  output_tokens~ : OutputTokenUsage = OutputTokenUsage::empty(),
) -> Usage {
  { input_tokens, output_tokens, }
}

///|
/// An empty usage record (Effect's default when no finish part is present).
pub fn Usage::empty() -> Usage {
  Usage::make()
}

///|
fn opt_int_field(m : Map[String, Json], key : String) -> Int32? {
  match m.get(key) {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn input_token_usage_from_json(j : Json) -> InputTokenUsage {
  match j {
    Object(m) =>
      InputTokenUsage::make(
        uncached?=opt_int_field(m, "uncached"),
        total?=opt_int_field(m, "total"),
        cache_read?=opt_int_field(m, "cacheRead"),
        cache_write?=opt_int_field(m, "cacheWrite"),
      )
    _ => InputTokenUsage::empty()
  }
}

///|
fn output_token_usage_from_json(j : Json) -> OutputTokenUsage {
  match j {
    Object(m) =>
      OutputTokenUsage::make(
        total?=opt_int_field(m, "total"),
        text?=opt_int_field(m, "text"),
        reasoning?=opt_int_field(m, "reasoning"),
      )
    _ => OutputTokenUsage::empty()
  }
}

///|
fn opt_int_json(n : Int32?) -> Json? {
  match n {
    Some(v) => Some(Json::number(v.to_double()))
    None => None
  }
}

///|
fn put_opt(m : Map[String, Json], key : String, value : Json?) -> Unit {
  if value is Some(v) {
    m[key] = v
  }
}

///|
/// JSON encoding of input token usage.
pub fn InputTokenUsage::to_json(self : InputTokenUsage) -> Json {
  let m : Map[String, Json] = Map([])
  put_opt(m, "uncached", opt_int_json(self.uncached))
  put_opt(m, "total", opt_int_json(self.total))
  put_opt(m, "cacheRead", opt_int_json(self.cache_read))
  put_opt(m, "cacheWrite", opt_int_json(self.cache_write))
  Json::object(m)
}

///|
/// JSON encoding of output token usage.
pub fn OutputTokenUsage::to_json(self : OutputTokenUsage) -> Json {
  let m : Map[String, Json] = Map([])
  put_opt(m, "total", opt_int_json(self.total))
  put_opt(m, "text", opt_int_json(self.text))
  put_opt(m, "reasoning", opt_int_json(self.reasoning))
  Json::object(m)
}

///|
/// JSON encoding of usage (Effect `Response.Usage` encoded form).
pub fn Usage::to_json(self : Usage) -> Json {
  Json::object({
    "inputTokens": self.input_tokens.to_json(),
    "outputTokens": self.output_tokens.to_json(),
  })
}

///|
/// Decode usage from JSON.
pub fn Usage::from_json(j : Json) -> Usage {
  match j {
    Object(m) =>
      Usage::make(
        input_tokens=match m.get("inputTokens") {
          Some(v) => input_token_usage_from_json(v)
          None => InputTokenUsage::empty()
        },
        output_tokens=match m.get("outputTokens") {
          Some(v) => output_token_usage_from_json(v)
          None => OutputTokenUsage::empty()
        },
      )
    _ => Usage::empty()
  }
}

///|
/// Provider metadata attached to a response part (Effect `Response.ProviderMetadata`).
pub type ResponseMetadata = ProviderOptions

///|
/// A document or URL source referenced by a response (Effect
/// `Response.DocumentSourcePart` / `UrlSourcePart`).
#derive(Eq, @debug.Debug)
pub(all) enum SourcePart {
  Document(
    id~ : String,
    media_type~ : String,
    title~ : String,
    file_name~ : String?,
    metadata~ : ResponseMetadata,
  )
  Url(
    id~ : String,
    url~ : String,
    title~ : String,
    metadata~ : ResponseMetadata,
  )
}

///|
/// A language-model response part (Effect `Response.AnyPart`).
#derive(Eq, @debug.Debug)
pub(all) enum ResponsePart {
  Text(text~ : String, metadata~ : ResponseMetadata)
  TextStart(id~ : String, metadata~ : ResponseMetadata)
  TextDelta(id~ : String, delta~ : String, metadata~ : ResponseMetadata)
  TextEnd(id~ : String, metadata~ : ResponseMetadata)
  Reasoning(text~ : String, metadata~ : ResponseMetadata)
  ReasoningStart(id~ : String, metadata~ : ResponseMetadata)
  ReasoningDelta(id~ : String, delta~ : String, metadata~ : ResponseMetadata)
  ReasoningEnd(id~ : String, metadata~ : ResponseMetadata)
  ToolParamsStart(
    id~ : String,
    name~ : String,
    provider_executed~ : Bool,
    metadata~ : ResponseMetadata,
  )
  ToolParamsDelta(id~ : String, delta~ : String, metadata~ : ResponseMetadata)
  ToolParamsEnd(id~ : String, metadata~ : ResponseMetadata)
  ToolCall(
    id~ : String,
    name~ : String,
    params~ : Json,
    provider_executed~ : Bool,
    metadata~ : ResponseMetadata,
  )
  ToolResult(
    id~ : String,
    name~ : String,
    is_failure~ : Bool,
    result~ : Json,
    encoded_result~ : Json,
    model_output~ : Array[PromptPart]?,
    provider_executed~ : Bool,
    preliminary~ : Bool,
    metadata~ : ResponseMetadata,
  )
  ToolApprovalRequest(
    approval_id~ : String,
    tool_call_id~ : String,
    metadata~ : ResponseMetadata,
  )
  File(media_type~ : String, data~ : Bytes, metadata~ : ResponseMetadata)
  Source(source~ : SourcePart)
  ResponseMetadata(
    id~ : String?,
    model_id~ : String?,
    timestamp~ : String?,
    metadata~ : ResponseMetadata,
  )
  Finish(
    reason~ : FinishReason,
    usage~ : Usage,
    response~ : HttpResponseDetails?,
    metadata~ : ResponseMetadata,
  )
  Error(error~ : Json, metadata~ : ResponseMetadata)
}

///|
/// Effect `type` tag of this part.
pub fn ResponsePart::part_type(self : ResponsePart) -> String {
  match self {
    Text(..) => "text"
    TextStart(..) => "text-start"
    TextDelta(..) => "text-delta"
    TextEnd(..) => "text-end"
    Reasoning(..) => "reasoning"
    ReasoningStart(..) => "reasoning-start"
    ReasoningDelta(..) => "reasoning-delta"
    ReasoningEnd(..) => "reasoning-end"
    ToolParamsStart(..) => "tool-params-start"
    ToolParamsDelta(..) => "tool-params-delta"
    ToolParamsEnd(..) => "tool-params-end"
    ToolCall(..) => "tool-call"
    ToolResult(..) => "tool-result"
    ToolApprovalRequest(..) => "tool-approval-request"
    File(..) => "file"
    Source(..) => "source"
    ResponseMetadata(..) => "response-metadata"
    Finish(..) => "finish"
    Error(..) => "error"
  }
}

///|
/// A complete text part (Effect `Response.makePart("text", ...)`).
pub fn text_response(
  text~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  Text(text~, metadata~)
}

///|
/// A complete reasoning part.
pub fn reasoning_response(
  text~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  Reasoning(text~, metadata~)
}

///|
/// A tool-call part (Effect `Response.toolCallPart`).
pub fn tool_call_response(
  id~ : String,
  name~ : String,
  params~ : Json,
  provider_executed~ : Bool = false,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  ToolCall(id~, name~, params~, provider_executed~, metadata~)
}

///|
/// A tool-result part (Effect `Response.toolResultPart`).
pub fn tool_result_response(
  id~ : String,
  name~ : String,
  is_failure~ : Bool,
  result~ : Json,
  encoded_result? : Json,
  model_output? : ArrayView[PromptPart],
  provider_executed~ : Bool = false,
  preliminary~ : Bool = false,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  ToolResult(
    id~,
    name~,
    is_failure~,
    result~,
    encoded_result=encoded_result.unwrap_or(result),
    model_output=model_output.map(fn(v) { v.to_owned() }),
    provider_executed~,
    preliminary~,
    metadata~,
  )
}

///|
/// A tool-approval-request part.
pub fn tool_approval_request_response(
  approval_id~ : String,
  tool_call_id~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  ToolApprovalRequest(approval_id~, tool_call_id~, metadata~)
}

///|
/// A finish part (Effect `Response.makePart("finish", ...)`).
pub fn finish_response(
  reason~ : FinishReason = Stop,
  usage~ : Usage = Usage::empty(),
  response? : HttpResponseDetails,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  Finish(reason~, usage~, response~, metadata~)
}

///|
/// Streaming text-start / text-delta / text-end constructors.
pub fn text_start_response(
  id~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  TextStart(id~, metadata~)
}

///|
pub fn text_delta_response(
  id~ : String,
  delta~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  TextDelta(id~, delta~, metadata~)
}

///|
pub fn text_end_response(
  id~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  TextEnd(id~, metadata~)
}

///|
pub fn reasoning_start_response(
  id~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  ReasoningStart(id~, metadata~)
}

///|
pub fn reasoning_delta_response(
  id~ : String,
  delta~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  ReasoningDelta(id~, delta~, metadata~)
}

///|
pub fn reasoning_end_response(
  id~ : String,
  metadata~ : ResponseMetadata = ProviderOptions::empty(),
) -> ResponsePart {
  ReasoningEnd(id~, metadata~)
}

///|
/// Concatenate every complete `"text"` part.
pub fn response_text(parts : ArrayView[ResponsePart]) -> String {
  let texts : Array[String] = []
  for part in parts {
    match part {
      Text(text~, ..) => texts.push(text)
      _ => ()
    }
  }
  texts.join("")
}

///|
/// Concatenate every complete `"reasoning"` part, or `None` when there are none.
pub fn response_reasoning_text(parts : ArrayView[ResponsePart]) -> String? {
  let texts : Array[String] = []
  for part in parts {
    match part {
      Reasoning(text~, ..) => texts.push(text)
      _ => ()
    }
  }
  if texts.is_empty() {
    None
  } else {
    Some(texts.join(""))
  }
}

///|
/// Complete reasoning parts, in order.
pub fn response_reasoning(
  parts : ArrayView[ResponsePart],
) -> Array[ResponsePart] {
  let out : Array[ResponsePart] = []
  for part in parts {
    match part {
      Reasoning(..) => out.push(part)
      _ => ()
    }
  }
  out
}

///|
/// Complete tool-call parts, in order.
pub fn response_tool_calls(
  parts : ArrayView[ResponsePart],
) -> Array[ResponsePart] {
  let out : Array[ResponsePart] = []
  for part in parts {
    match part {
      ToolCall(..) => out.push(part)
      _ => ()
    }
  }
  out
}

///|
/// Complete tool-result parts, in order.
pub fn response_tool_results(
  parts : ArrayView[ResponsePart],
) -> Array[ResponsePart] {
  let out : Array[ResponsePart] = []
  for part in parts {
    match part {
      ToolResult(..) => out.push(part)
      _ => ()
    }
  }
  out
}

///|
/// Finish reason of the first finish part, or `Unknown`.
pub fn response_finish_reason(parts : ArrayView[ResponsePart]) -> FinishReason {
  for part in parts {
    match part {
      Finish(reason~, ..) => return reason
      _ => ()
    }
  }
  Unknown
}

///|
/// Usage of the first finish part, or empty usage.
pub fn response_usage(parts : ArrayView[ResponsePart]) -> Usage {
  for part in parts {
    match part {
      Finish(usage~, ..) => return usage
      _ => ()
    }
  }
  Usage::empty()
}

///|
fn response_metadata_json(
  metadata : ResponseMetadata,
  dest : Map[String, Json],
) -> Unit {
  if !metadata.is_empty() {
    dest["metadata"] = ProviderOptions::to_json(metadata)
  }
}

///|
fn metadata_from_part_json(m : Map[String, Json]) -> ResponseMetadata {
  match m.get("metadata") {
    Some(j) => provider_options_from_json(j)
    None => ProviderOptions::empty()
  }
}

///|
/// JSON encoding of this part (Effect `Response` encoded form).
pub fn ResponsePart::to_json(self : ResponsePart) -> Json {
  let m : Map[String, Json] = { "type": Json::string(self.part_type()) }
  match self {
    Text(text~, metadata~) => {
      m["text"] = Json::string(text)
      response_metadata_json(metadata, m)
    }
    TextStart(id~, metadata~)
    | TextEnd(id~, metadata~)
    | ReasoningStart(id~, metadata~)
    | ReasoningEnd(id~, metadata~)
    | ToolParamsEnd(id~, metadata~) => {
      m["id"] = Json::string(id)
      response_metadata_json(metadata, m)
    }
    TextDelta(id~, delta~, metadata~)
    | ReasoningDelta(id~, delta~, metadata~)
    | ToolParamsDelta(id~, delta~, metadata~) => {
      m["id"] = Json::string(id)
      m["delta"] = Json::string(delta)
      response_metadata_json(metadata, m)
    }
    Reasoning(text~, metadata~) => {
      m["text"] = Json::string(text)
      response_metadata_json(metadata, m)
    }
    ToolParamsStart(id~, name~, provider_executed~, metadata~) => {
      m["id"] = Json::string(id)
      m["name"] = Json::string(name)
      m["providerExecuted"] = Json::boolean(provider_executed)
      response_metadata_json(metadata, m)
    }
    ToolCall(id~, name~, params~, provider_executed~, metadata~) => {
      m["id"] = Json::string(id)
      m["name"] = Json::string(name)
      m["params"] = params
      m["providerExecuted"] = Json::boolean(provider_executed)
      response_metadata_json(metadata, m)
    }
    ToolResult(
      id~,
      name~,
      is_failure~,
      result~,
      encoded_result~,
      model_output~,
      provider_executed~,
      preliminary~,
      metadata~,
    ) => {
      m["id"] = Json::string(id)
      m["name"] = Json::string(name)
      m["isFailure"] = Json::boolean(is_failure)
      m["result"] = result
      m["encodedResult"] = encoded_result
      if model_output is Some(parts) {
        m["modelOutput"] = Json::array(parts.map(p => p.to_json()))
      }
      m["providerExecuted"] = Json::boolean(provider_executed)
      m["preliminary"] = Json::boolean(preliminary)
      response_metadata_json(metadata, m)
    }
    ToolApprovalRequest(approval_id~, tool_call_id~, metadata~) => {
      m["approvalId"] = Json::string(approval_id)
      m["toolCallId"] = Json::string(tool_call_id)
      response_metadata_json(metadata, m)
    }
    File(media_type~, data~, metadata~) => {
      m["mediaType"] = Json::string(media_type)
      m["data"] = Json::string(@base64.encode(data[:]))
      response_metadata_json(metadata, m)
    }
    Source(source~) =>
      match source {
        Document(id~, media_type~, title~, file_name~, metadata~) => {
          m["sourceType"] = Json::string("document")
          m["id"] = Json::string(id)
          m["mediaType"] = Json::string(media_type)
          m["title"] = Json::string(title)
          if file_name is Some(n) {
            m["fileName"] = Json::string(n)
          }
          response_metadata_json(metadata, m)
        }
        Url(id~, url~, title~, metadata~) => {
          m["sourceType"] = Json::string("url")
          m["id"] = Json::string(id)
          m["url"] = Json::string(url)
          m["title"] = Json::string(title)
          response_metadata_json(metadata, m)
        }
      }
    ResponseMetadata(id~, model_id~, timestamp~, metadata~) => {
      if id is Some(v) {
        m["id"] = Json::string(v)
      }
      if model_id is Some(v) {
        m["modelId"] = Json::string(v)
      }
      if timestamp is Some(v) {
        m["timestamp"] = Json::string(v)
      }
      response_metadata_json(metadata, m)
    }
    Finish(reason~, usage~, response~, metadata~) => {
      m["reason"] = Json::string(reason.to_string())
      m["usage"] = usage.to_json()
      if response is Some(r) {
        let headers : Map[String, Json] = Map([])
        for kv in r.headers {
          headers[kv.0] = Json::string(kv.1)
        }
        m["response"] = Json::object({
          "status": Json::number(r.status.to_double()),
          "headers": Json::object(headers),
        })
      }
      response_metadata_json(metadata, m)
    }
    Error(error~, metadata~) => {
      m["error"] = error
      response_metadata_json(metadata, m)
    }
  }
  Json::object(m)
}

///|
fn opt_parts_from_model_output(m : Map[String, Json]) -> Array[PromptPart]? {
  match m.get("modelOutput") {
    Some(Array(arr)) => {
      let parts : Array[PromptPart] = []
      for p in arr {
        if PromptPart::from_json(p) is Some(part) {
          parts.push(part)
        }
      }
      Some(parts)
    }
    _ => None
  }
}

///|
/// Decode a response part from its Effect-encoded JSON.
pub fn ResponsePart::from_json(j : Json) -> ResponsePart? {
  match j {
    Object(m) => {
      let typ = json_string_field(m, "type").unwrap_or("")
      let metadata = metadata_from_part_json(m)
      match typ {
        "text" =>
          Some(Text(text=json_string_field(m, "text").unwrap_or(""), metadata~))
        "text-start" =>
          Some(
            TextStart(id=json_string_field(m, "id").unwrap_or(""), metadata~),
          )
        "text-delta" =>
          Some(
            TextDelta(
              id=json_string_field(m, "id").unwrap_or(""),
              delta=json_string_field(m, "delta").unwrap_or(""),
              metadata~,
            ),
          )
        "text-end" =>
          Some(TextEnd(id=json_string_field(m, "id").unwrap_or(""), metadata~))
        "reasoning" =>
          Some(
            Reasoning(
              text=json_string_field(m, "text").unwrap_or(""),
              metadata~,
            ),
          )
        "reasoning-start" =>
          Some(
            ReasoningStart(
              id=json_string_field(m, "id").unwrap_or(""),
              metadata~,
            ),
          )
        "reasoning-delta" =>
          Some(
            ReasoningDelta(
              id=json_string_field(m, "id").unwrap_or(""),
              delta=json_string_field(m, "delta").unwrap_or(""),
              metadata~,
            ),
          )
        "reasoning-end" =>
          Some(
            ReasoningEnd(id=json_string_field(m, "id").unwrap_or(""), metadata~),
          )
        "tool-params-start" =>
          Some(
            ToolParamsStart(
              id=json_string_field(m, "id").unwrap_or(""),
              name=json_string_field(m, "name").unwrap_or(""),
              provider_executed=json_bool_field(m, "providerExecuted", false),
              metadata~,
            ),
          )
        "tool-params-delta" =>
          Some(
            ToolParamsDelta(
              id=json_string_field(m, "id").unwrap_or(""),
              delta=json_string_field(m, "delta").unwrap_or(""),
              metadata~,
            ),
          )
        "tool-params-end" =>
          Some(
            ToolParamsEnd(
              id=json_string_field(m, "id").unwrap_or(""),
              metadata~,
            ),
          )
        "tool-call" =>
          Some(
            ToolCall(
              id=json_string_field(m, "id").unwrap_or(""),
              name=json_string_field(m, "name").unwrap_or(""),
              params=m.get("params").unwrap_or(Json::null()),
              provider_executed=json_bool_field(m, "providerExecuted", false),
              metadata~,
            ),
          )
        "tool-result" => {
          let result = m.get("result").unwrap_or(Json::null())
          Some(
            ToolResult(
              id=json_string_field(m, "id").unwrap_or(""),
              name=json_string_field(m, "name").unwrap_or(""),
              is_failure=json_bool_field(m, "isFailure", false),
              result~,
              encoded_result=m.get("encodedResult").unwrap_or(result),
              model_output=opt_parts_from_model_output(m),
              provider_executed=json_bool_field(m, "providerExecuted", false),
              preliminary=json_bool_field(m, "preliminary", false),
              metadata~,
            ),
          )
        }
        "tool-approval-request" =>
          Some(
            ToolApprovalRequest(
              approval_id=json_string_field(m, "approvalId").unwrap_or(""),
              tool_call_id=json_string_field(m, "toolCallId").unwrap_or(""),
              metadata~,
            ),
          )
        "file" => {
          let data = match json_string_field(m, "data") {
            Some(s) => @base64.decode(s) catch { _ => Bytes::make(0, b'\x00') }
            None => Bytes::make(0, b'\x00')
          }
          Some(
            File(
              media_type=json_string_field(m, "mediaType").unwrap_or(
                "application/octet-stream",
              ),
              data~,
              metadata~,
            ),
          )
        }
        "source" =>
          match json_string_field(m, "sourceType") {
            Some("url") =>
              Some(
                Source(
                  source=Url(
                    id=json_string_field(m, "id").unwrap_or(""),
                    url=json_string_field(m, "url").unwrap_or(""),
                    title=json_string_field(m, "title").unwrap_or(""),
                    metadata~,
                  ),
                ),
              )
            Some("document") =>
              Some(
                Source(
                  source=Document(
                    id=json_string_field(m, "id").unwrap_or(""),
                    media_type=json_string_field(m, "mediaType").unwrap_or(""),
                    title=json_string_field(m, "title").unwrap_or(""),
                    file_name=json_string_field(m, "fileName"),
                    metadata~,
                  ),
                ),
              )
            _ => None
          }
        "document-source" =>
          Some(
            Source(
              source=Document(
                id=json_string_field(m, "id").unwrap_or(""),
                media_type=json_string_field(m, "mediaType").unwrap_or(""),
                title=json_string_field(m, "title").unwrap_or(""),
                file_name=json_string_field(m, "fileName"),
                metadata~,
              ),
            ),
          )
        "url-source" =>
          Some(
            Source(
              source=Url(
                id=json_string_field(m, "id").unwrap_or(""),
                url=json_string_field(m, "url").unwrap_or(""),
                title=json_string_field(m, "title").unwrap_or(""),
                metadata~,
              ),
            ),
          )
        "response-metadata" =>
          Some(
            ResponseMetadata(
              id=json_string_field(m, "id"),
              model_id=json_string_field(m, "modelId"),
              timestamp=json_string_field(m, "timestamp"),
              metadata~,
            ),
          )
        "finish" => {
          let reason = FinishReason::from_string(
            json_string_field(m, "reason").unwrap_or("unknown"),
          )
          let usage = match m.get("usage") {
            Some(u) => Usage::from_json(u)
            None => Usage::empty()
          }
          let response = match m.get("response") {
            Some(Object(rm)) => {
              let status = opt_int_field(rm, "status").unwrap_or(0)
              let headers : Map[String, String] = Map([])
              match rm.get("headers") {
                Some(Object(h)) =>
                  for kv in h {
                    match kv.1 {
                      String(v) => headers[kv.0] = v
                      _ => ()
                    }
                  }
                _ => ()
              }
              Some(HttpResponseDetails::make(status, headers~))
            }
            _ => None
          }
          Some(Finish(reason~, usage~, response~, metadata~))
        }
        "error" =>
          Some(Error(error=m.get("error").unwrap_or(Json::null()), metadata~))
        _ => None
      }
    }
    _ => None
  }
}

///|
/// Convert response parts into a prompt of assistant / tool messages
/// (Effect `Prompt.fromResponseParts`).
pub fn Prompt::from_response_parts(parts : ArrayView[ResponsePart]) -> Prompt {
  if parts.length() == 0 {
    return Prompt::empty()
  }
  let assistant_parts : Array[PromptPart?] = []
  let tool_parts : Array[PromptPart] = []
  let prior_tool_parts : Array[PromptPart] = []
  let tool_call_ids : Map[String, Unit] = Map([])
  for part in parts {
    match part {
      ToolCall(id~, ..) => tool_call_ids[id] = ()
      _ => ()
    }
  }
  let active_text : Map[String, (Int32, String, ProviderOptions)] = Map([])
  let active_reasoning : Map[String, (Int32, String, ProviderOptions)] = Map([])
  fn push_assistant(part : PromptPart) -> Unit {
    assistant_parts.push(Some(part))
  }

  fn reserve_assistant() -> Int32 {
    let index = assistant_parts.length()
    assistant_parts.push(None)
    index
  }

  for part in parts {
    match part {
      Text(text~, metadata~) =>
        push_assistant(text_part(text~, options=metadata))
      TextStart(id~, metadata~) => {
        let index = reserve_assistant()
        active_text[id] = (index, "", metadata)
      }
      TextDelta(id~, delta~, metadata~) =>
        match active_text.get(id) {
          Some((index, text, options)) =>
            active_text[id] = (index, text + delta, options.merge(metadata))
          None => ()
        }
      TextEnd(id~, metadata~) =>
        match active_text.get(id) {
          Some((index, text, options)) => {
            let merged = options.merge(metadata)
            assistant_parts[index] = Some(text_part(text~, options=merged))
            active_text.remove(id)
          }
          None => ()
        }
      Reasoning(text~, metadata~) =>
        push_assistant(reasoning_part(text~, options=metadata))
      ReasoningStart(id~, metadata~) => {
        let index = reserve_assistant()
        active_reasoning[id] = (index, "", metadata)
      }
      ReasoningDelta(id~, delta~, metadata~) =>
        match active_reasoning.get(id) {
          Some((index, text, options)) =>
            active_reasoning[id] = (
              index,
              text + delta,
              options.merge(metadata),
            )
          None => ()
        }
      ReasoningEnd(id~, metadata~) =>
        match active_reasoning.get(id) {
          Some((index, text, options)) => {
            let merged = options.merge(metadata)
            assistant_parts[index] = Some(reasoning_part(text~, options=merged))
            active_reasoning.remove(id)
          }
          None => ()
        }
      File(media_type~, data~, metadata~) =>
        push_assistant(
          file_part(
            media_type~,
            data=Base64(@base64.encode(data[:])),
            options=metadata,
          ),
        )
      ToolCall(id~, name~, params~, provider_executed~, metadata~) =>
        push_assistant(
          tool_call_part(
            id~,
            name~,
            params~,
            provider_executed~,
            options=metadata,
          ),
        )
      ToolResult(
        id~,
        name~,
        is_failure~,
        encoded_result~,
        model_output~,
        provider_executed~,
        preliminary~,
        metadata~,
        ..
      ) =>
        if !preliminary {
          let result_part = tool_result_part(
            id~,
            name~,
            is_failure~,
            result=encoded_result,
            model_output?=model_output.map(fn(v) { v[:] }),
            provider_executed~,
            options=metadata,
          )
          if provider_executed {
            push_assistant(result_part)
          } else if tool_call_ids.contains(id) {
            tool_parts.push(result_part)
          } else {
            prior_tool_parts.push(result_part)
          }
        }
      ToolApprovalRequest(approval_id~, tool_call_id~, ..) =>
        push_assistant(tool_approval_request_part(approval_id~, tool_call_id~))
      _ => ()
    }
  }
  for kv in active_text {
    let (index, text, options) = kv.1
    if text.length() > 0 {
      assistant_parts[index] = Some(text_part(text~, options~))
    }
  }
  let assistant_content : Array[PromptPart] = []
  for part in assistant_parts {
    if part is Some(p) {
      assistant_content.push(p)
    }
  }
  if assistant_content.is_empty() &&
    tool_parts.is_empty() &&
    prior_tool_parts.is_empty() {
    return Prompt::empty()
  }
  let messages : Array[Message] = []
  if !prior_tool_parts.is_empty() {
    messages.push(tool_message(content=prior_tool_parts[:]))
  }
  if !assistant_content.is_empty() {
    messages.push(assistant_message(content=assistant_content[:]))
  }
  if !tool_parts.is_empty() {
    messages.push(tool_message(content=tool_parts[:]))
  }
  Prompt::from_messages(messages[:])
}
