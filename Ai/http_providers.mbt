/// - **Overlay**: higher-order — Pure-MoonBit live HTTP AI providers over `@Http.HttpClient`
///   (OpenAI Chat Completions & Responses, OpenAI-compatible, Anthropic Messages,
///   and Google Gemini generateContent / streamGenerateContent).

///|
/// Which OpenAI HTTP endpoint to call.
#derive(Eq, @debug.Debug)
pub(all) enum OpenAiApiMode {
  /// OpenAI Chat Completions API (`POST /chat/completions`).
  ChatCompletions
  /// OpenAI Responses API (`POST /responses`).
  Responses
}

///|
/// Configuration for the live HTTP OpenAI provider.
pub(all) struct OpenAiConfig {
  client : @Http.HttpClient
  api_key : String
  model : String
  base_url : String
  api_mode : OpenAiApiMode
  organization : String?
  project : String?
  headers : Map[String, String]
  temperature : Double?
  max_tokens : Int32?
  codec_transformer : CodecTransformer
}

///|
/// Build an `OpenAiConfig` with sensible defaults (`https://api.openai.com/v1`,
/// `ChatCompletions` mode, and `to_codec_openai`).
pub fn OpenAiConfig::make(
  client~ : @Http.HttpClient,
  api_key~ : String,
  model~ : String,
  base_url~ : String = "https://api.openai.com/v1",
  api_mode~ : OpenAiApiMode = ChatCompletions,
  organization? : String,
  project? : String,
  headers~ : Map[String, String] = Map([]),
  temperature? : Double,
  max_tokens? : Int32,
  codec_transformer~ : CodecTransformer = to_codec_openai,
) -> OpenAiConfig {
  {
    client,
    api_key,
    model,
    base_url,
    api_mode,
    organization,
    project,
    headers,
    temperature,
    max_tokens,
    codec_transformer,
  }
}

///|
/// Configuration for any OpenAI-compatible Chat Completions endpoint
/// (e.g. vLLM, Ollama, OpenRouter, xAI, Groq, Together).
pub(all) struct OpenAiCompatibleConfig {
  client : @Http.HttpClient
  provider_name : String
  base_url : String
  api_key : String?
  model : String
  headers : Map[String, String]
  temperature : Double?
  max_tokens : Int32?
  codec_transformer : CodecTransformer
}

///|
/// Build an `OpenAiCompatibleConfig`.
pub fn OpenAiCompatibleConfig::make(
  client~ : @Http.HttpClient,
  base_url~ : String,
  model~ : String,
  provider_name~ : String = "OpenAiCompatible",
  api_key? : String,
  headers~ : Map[String, String] = Map([]),
  temperature? : Double,
  max_tokens? : Int32,
  codec_transformer~ : CodecTransformer = default_codec_transformer,
) -> OpenAiCompatibleConfig {
  {
    client,
    provider_name,
    base_url,
    api_key,
    model,
    headers,
    temperature,
    max_tokens,
    codec_transformer,
  }
}

///|
/// Configuration for the live HTTP Anthropic Messages API provider.
pub(all) struct AnthropicConfig {
  client : @Http.HttpClient
  api_key : String
  model : String
  base_url : String
  anthropic_version : String
  max_tokens : Int32
  temperature : Double?
  headers : Map[String, String]
  codec_transformer : CodecTransformer
}

///|
/// Build an `AnthropicConfig` with defaults (`https://api.anthropic.com`,
/// `anthropic-version: 2023-06-01`, `max_tokens: 4096`, `to_codec_anthropic`).
pub fn AnthropicConfig::make(
  client~ : @Http.HttpClient,
  api_key~ : String,
  model~ : String,
  base_url~ : String = "https://api.anthropic.com",
  anthropic_version~ : String = "2023-06-01",
  max_tokens~ : Int32 = 4096,
  temperature? : Double,
  headers~ : Map[String, String] = Map([]),
  codec_transformer~ : CodecTransformer = to_codec_anthropic,
) -> AnthropicConfig {
  {
    client,
    api_key,
    model,
    base_url,
    anthropic_version,
    max_tokens,
    temperature,
    headers,
    codec_transformer,
  }
}

///|
/// Configuration for the live HTTP Google Gemini provider
/// (`generateContent` / `streamGenerateContent?alt=sse`).
pub(all) struct GoogleConfig {
  client : @Http.HttpClient
  api_key : String
  model : String
  base_url : String
  temperature : Double?
  max_output_tokens : Int32?
  headers : Map[String, String]
  codec_transformer : CodecTransformer
}

///|
/// Build a `GoogleConfig` with defaults
/// (`https://generativelanguage.googleapis.com/v1beta`,
/// `default_codec_transformer`).
pub fn GoogleConfig::make(
  client~ : @Http.HttpClient,
  api_key~ : String,
  model~ : String,
  base_url~ : String = "https://generativelanguage.googleapis.com/v1beta",
  temperature? : Double,
  max_output_tokens? : Int32,
  headers~ : Map[String, String] = Map([]),
  codec_transformer~ : CodecTransformer = default_codec_transformer,
) -> GoogleConfig {
  {
    client,
    api_key,
    model,
    base_url,
    temperature,
    max_output_tokens,
    headers,
    codec_transformer,
  }
}

///|
priv enum HttpProviderKind {
  OpenAi(OpenAiConfig)
  OpenAiCompatible(OpenAiCompatibleConfig)
  Anthropic(AnthropicConfig)
  Google(GoogleConfig)
}

///|
/// An async live HTTP language model backed by `@Http.HttpClient`.
pub struct HttpLanguageModel {
  priv kind : HttpProviderKind
}

///|
/// Create a live HTTP OpenAI language model (Chat Completions or Responses API).
pub fn HttpLanguageModel::openai(config : OpenAiConfig) -> HttpLanguageModel {
  { kind: OpenAi(config), }
}

///|
/// Create a live HTTP OpenAI-compatible language model.
pub fn HttpLanguageModel::openai_compatible(
  config : OpenAiCompatibleConfig,
) -> HttpLanguageModel {
  { kind: OpenAiCompatible(config), }
}

///|
/// Create a live HTTP Anthropic Messages API language model.
pub fn HttpLanguageModel::anthropic(
  config : AnthropicConfig,
) -> HttpLanguageModel {
  { kind: Anthropic(config), }
}

///|
/// Create a live HTTP Google Gemini language model.
pub fn HttpLanguageModel::google(config : GoogleConfig) -> HttpLanguageModel {
  { kind: Google(config), }
}

///|
/// Provider source name used in `AiError` reporting.
pub fn HttpLanguageModel::provider_name(self : HttpLanguageModel) -> String {
  match self.kind {
    OpenAi(_) => "OpenAiLanguageModel"
    OpenAiCompatible(c) => c.provider_name
    Anthropic(_) => "AnthropicLanguageModel"
    Google(_) => "GoogleLanguageModel"
  }
}

///|
/// Configured model identifier.
pub fn HttpLanguageModel::model_id(self : HttpLanguageModel) -> String {
  match self.kind {
    OpenAi(c) => c.model
    OpenAiCompatible(c) => c.model
    Anthropic(c) => c.model
    Google(c) => c.model
  }
}

///|
/// Configured structured-output JSON Schema codec transformer.
pub fn HttpLanguageModel::codec_transformer(
  self : HttpLanguageModel,
) -> CodecTransformer {
  match self.kind {
    OpenAi(c) => c.codec_transformer
    OpenAiCompatible(c) => c.codec_transformer
    Anthropic(c) => c.codec_transformer
    Google(c) => c.codec_transformer
  }
}

///|
fn trim_trailing_slash(url : String) -> String {
  let mut s = url
  while s.has_suffix("/") && s.length() > 1 {
    s = s[:s.length() - 1].to_owned()
  }
  s
}

///|
fn headers_to_map(headers : @Http.Headers) -> Map[String, String] {
  let m : Map[String, String] = Map([])
  for kv in headers.to_array() {
    m[kv.0] = kv.1
  }
  m
}

///|
fn parse_retry_after_seconds(headers : @Http.Headers) -> @Concurrent.Duration? {
  match headers.get("retry-after") {
    None => None
    Some(raw) => {
      let trimmed = raw.trim().to_owned()
      if trimmed.length() == 0 {
        return None
      }
      let mut acc = 0L
      for c in trimmed {
        if c < '0' || c > '9' {
          return None
        }
        acc = acc * 10L + (c.to_int() - '0'.to_int()).to_int64()
      }
      Some(@Concurrent.Duration::seconds(acc))
    }
  }
}

///|
fn extract_error_fields(body_text : String) -> (String?, String?, String?) {
  let parsed = @json.parse(body_text) catch { _ => return (None, None, None) }
  match parsed {
    Object(m) =>
      match m.get("error") {
        Some(Object(err_obj)) => {
          let msg = match err_obj.get("message") {
            Some(String(s)) => Some(s)
            _ => None
          }
          let code = match err_obj.get("code") {
            Some(String(s)) => Some(s)
            Some(Number(n, ..)) => Some(n.to_int().to_string())
            _ => None
          }
          let typ = match err_obj.get("type") {
            Some(String(s)) => Some(s)
            _ =>
              match err_obj.get("status") {
                Some(String(s)) => Some(s)
                _ => None
              }
          }
          (msg, code, typ)
        }
        Some(String(s)) => (Some(s), None, None)
        _ => {
          let msg = match m.get("message") {
            Some(String(s)) => Some(s)
            _ => None
          }
          (msg, None, None)
        }
      }
    _ => (None, None, None)
  }
}

///|
fn map_http_client_error(
  source : String,
  operation : String,
  url : String,
  err : @Http.HttpClientError,
) -> AiError {
  let (kind, desc) : (NetworkErrorKind, String) = match err {
    TransportError(description~, ..) => (TransportError, description)
    EncodeError(description~, ..) => (EncodeError, description)
    InvalidUrlError(description~, ..) => (InvalidUrlError, description)
    StatusCodeError(status~, description~, ..) =>
      (TransportError, "HTTP \{status}: \{description}")
    DecodeError(description~, ..) => (TransportError, description)
    EmptyBodyError(status~, ..) =>
      (TransportError, "Empty body (HTTP \{status})")
    _ => (TransportError, @debug.to_string(err))
  }
  AiError::make(
    source~,
    operation~,
    reason=NetworkError(
      reason=kind,
      operation~,
      url~,
      description=Some(desc),
      cause=None,
    ),
  )
}

///|
fn map_http_status_error(
  source : String,
  operation : String,
  url : String,
  status : Int32,
  headers : @Http.Headers,
  body_text : String,
) -> AiError {
  let (message, error_code, error_type) = extract_error_fields(body_text)
  let request_id = match headers.get("x-request-id") {
    Some(id) => Some(id)
    None => headers.get("request-id")
  }
  let desc = build_error_description(
    status,
    message?,
    operation~,
    url~,
    error_code?,
    error_type?,
    request_id?,
    body=body_text,
  )
  let http_ctx = HttpContext::make(
    response=HttpResponseDetails::make(status, headers=headers_to_map(headers)),
    body=body_text,
  )
  let reason : AiErrorReason = match status {
    429 =>
      RateLimitError(
        retry_after=parse_retry_after_seconds(headers),
        metadata=Map([]),
        http=Some(http_ctx),
      )
    401 =>
      AuthenticationError(
        kind=InvalidKey,
        description=Some(desc),
        metadata=Map([]),
        http=Some(http_ctx),
      )
    403 =>
      AuthenticationError(
        kind=InsufficientPermissions,
        description=Some(desc),
        metadata=Map([]),
        http=Some(http_ctx),
      )
    400 | 404 | 422 =>
      InvalidRequestError(
        parameter=None,
        constraint=None,
        description=Some(desc),
        metadata=Map([]),
        http=Some(http_ctx),
      )
    _ => reason_from_http_status(status, http=http_ctx, description=desc)
  }
  AiError::make(source~, operation~, reason~)
}

///|
fn json_str(m : Map[String, Json], key : String) -> String? {
  match m.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_int32(m : Map[String, Json], key : String) -> Int32? {
  match m.get(key) {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn json_obj(m : Map[String, Json], key : String) -> Map[String, Json]? {
  match m.get(key) {
    Some(Object(o)) => Some(o)
    _ => None
  }
}

///|
fn json_arr(m : Map[String, Json], key : String) -> Array[Json]? {
  match m.get(key) {
    Some(Array(a)) => Some(a)
    _ => None
  }
}

///|
fn parse_json_args(raw : String) -> Json {
  if raw.trim().length() == 0 {
    return Json::object(Map([]))
  }
  @json.parse(raw) catch {
    _ => Json::string(raw)
  }
}

///|
fn prompt_part_text_content(parts : Array[PromptPart]) -> String {
  let out : Array[String] = []
  for part in parts {
    match part {
      Text(text~, ..) => out.push(text)
      _ => ()
    }
  }
  out.join("")
}

///|
fn apply_extra_headers(
  req : @Http.HttpClientRequest,
  headers : Map[String, String],
) -> @Http.HttpClientRequest {
  let mut r = req
  for kv in headers {
    r = r.set_header(kv.0, kv.1)
  }
  r
}

// =============================================================================
// OpenAI Chat Completions (also used by OpenAI-compatible)
// =============================================================================

///|
fn openai_chat_messages_json(prompt : Prompt) -> Array[Json] {
  let out : Array[Json] = []
  for msg in prompt.content {
    match msg {
      System(content~, ..) =>
        out.push(
          Json::object({
            "role": Json::string("system"),
            "content": Json::string(content),
          }),
        )
      User(content~, ..) =>
        out.push(
          Json::object({
            "role": Json::string("user"),
            "content": Json::string(prompt_part_text_content(content)),
          }),
        )
      Assistant(content~, ..) => {
        let m : Map[String, Json] = { "role": Json::string("assistant") }
        let text = prompt_part_text_content(content)
        if text.length() > 0 {
          m["content"] = Json::string(text)
        }
        let tool_calls : Array[Json] = []
        for part in content {
          match part {
            ToolCall(id~, name~, params~, ..) =>
              tool_calls.push(
                Json::object({
                  "id": Json::string(id),
                  "type": Json::string("function"),
                  "function": Json::object({
                    "name": Json::string(name),
                    "arguments": Json::string(params.stringify()),
                  }),
                }),
              )
            _ => ()
          }
        }
        if !tool_calls.is_empty() {
          if !m.contains("content") {
            m["content"] = Json::null()
          }
          m["tool_calls"] = Json::array(tool_calls)
        } else if !m.contains("content") {
          m["content"] = Json::string("")
        }
        out.push(Json::object(m))
      }
      Tool(content~, ..) =>
        for part in content {
          match part {
            ToolResult(id~, result~, ..) => {
              let content_str = match result {
                String(s) => s
                other => other.stringify()
              }
              out.push(
                Json::object({
                  "role": Json::string("tool"),
                  "tool_call_id": Json::string(id),
                  "content": Json::string(content_str),
                }),
              )
            }
            _ => ()
          }
        }
    }
  }
  out
}

///|
fn build_openai_chat_body(
  model : String,
  request : ProviderRequest,
  temperature : Double?,
  max_tokens : Int32?,
  stream : Bool,
) -> Json {
  let body : Map[String, Json] = {
    "model": Json::string(model),
    "messages": Json::array(openai_chat_messages_json(request.prompt)),
  }
  if temperature is Some(t) {
    body["temperature"] = Json::number(t)
  }
  if max_tokens is Some(m) {
    body["max_tokens"] = Json::number(m.to_double())
  }
  if !request.tools.is_empty() {
    let tools_json : Array[Json] = []
    for tool in request.tools {
      let fn_obj : Map[String, Json] = {
        "name": Json::string(tool.name),
        "parameters": tool.json_schema,
        "strict": Json::boolean(true),
      }
      if tool.description is Some(d) {
        fn_obj["description"] = Json::string(d)
      }
      tools_json.push(
        Json::object({
          "type": Json::string("function"),
          "function": Json::object(fn_obj),
        }),
      )
    }
    body["tools"] = Json::array(tools_json)
    body["tool_choice"] = match request.tool_choice {
      Auto => Json::string("auto")
      None_ => Json::string("none")
      Required => Json::string("required")
      Named(name~) =>
        Json::object({
          "type": Json::string("function"),
          "function": Json::object({ "name": Json::string(name) }),
        })
    }
  }
  match request.response_format {
    Text => ()
    Json(object_name~, schema~) =>
      body["response_format"] = Json::object({
        "type": Json::string("json_schema"),
        "json_schema": Json::object({
          "name": Json::string(object_name),
          "schema": schema,
          "strict": Json::boolean(true),
        }),
      })
  }
  if stream {
    body["stream"] = Json::boolean(true)
    body["stream_options"] = Json::object({
      "include_usage": Json::boolean(true),
    })
  }
  Json::object(body)
}

///|
fn openai_finish_reason(raw : String?) -> FinishReason {
  match raw {
    Some("stop") => Stop
    Some("length") => Length
    Some("tool_calls") | Some("function_call") => ToolCalls
    Some("content_filter") => ContentFilter
    Some(_) => Other
    None => Unknown
  }
}

///|
fn openai_usage_from_json(u : Map[String, Json]) -> Usage {
  let prompt_total = json_int32(u, "prompt_tokens")
  let completion_total = json_int32(u, "completion_tokens")
  let cached = match json_obj(u, "prompt_tokens_details") {
    Some(d) => json_int32(d, "cached_tokens")
    None => None
  }
  let reasoning = match json_obj(u, "completion_tokens_details") {
    Some(d) => json_int32(d, "reasoning_tokens")
    None => None
  }
  let uncached = match prompt_total {
    Some(t) => Some(t - cached.unwrap_or(0))
    None => None
  }
  let text = match completion_total {
    Some(t) => Some(t - reasoning.unwrap_or(0))
    None => None
  }
  let cache_read = match prompt_total {
    Some(_) => Some(cached.unwrap_or(0))
    None => cached
  }
  let out_reasoning = match completion_total {
    Some(_) => Some(reasoning.unwrap_or(0))
    None => reasoning
  }
  Usage::make(
    input_tokens=InputTokenUsage::make(
      uncached?,
      total?=prompt_total,
      cache_read?,
    ),
    output_tokens=OutputTokenUsage::make(
      total?=completion_total,
      text?,
      reasoning?=out_reasoning,
    ),
  )
}

///|
fn parse_openai_chat_response(
  source : String,
  operation : String,
  body_text : String,
  response_details : HttpResponseDetails,
) -> Array[ResponsePart] raise AiError {
  let parsed = @json.parse(body_text) catch {
    err =>
      raise AiError::make(
        source~,
        operation~,
        reason=InvalidOutputError(
          description="Failed to parse OpenAI response JSON: \{@debug.to_string(err)}",
          metadata=Map([]),
          usage=None,
        ),
      )
  }
  guard parsed is Object(root) else {
    raise AiError::make(
      source~,
      operation~,
      reason=InvalidOutputError(
        description="OpenAI response is not a JSON object",
        metadata=Map([]),
        usage=None,
      ),
    )
  }
  let parts : Array[ResponsePart] = []
  let resp_id = json_str(root, "id")
  let model_id = json_str(root, "model")
  if resp_id is Some(_) || model_id is Some(_) {
    parts.push(
      ResponseMetadata(
        id=resp_id,
        model_id~,
        timestamp=None,
        metadata=ProviderOptions::empty(),
      ),
    )
  }
  let mut reason : FinishReason = Unknown
  match json_arr(root, "choices") {
    Some(choices) if !choices.is_empty() =>
      match choices[0] {
        Object(choice) => {
          reason = openai_finish_reason(json_str(choice, "finish_reason"))
          if json_obj(choice, "message") is Some(msg) {
            if json_str(msg, "reasoning_content") is Some(rtext) &&
              rtext.length() > 0 {
              parts.push(reasoning_response(text=rtext))
            }
            if json_str(msg, "content") is Some(text) && text.length() > 0 {
              parts.push(text_response(text~))
            }
            if json_arr(msg, "tool_calls") is Some(tcs) {
              for tc in tcs {
                match tc {
                  Object(tc_obj) => {
                    let id = json_str(tc_obj, "id").unwrap_or("call_0")
                    if json_obj(tc_obj, "function") is Some(fn_obj) {
                      let name = json_str(fn_obj, "name").unwrap_or("")
                      let args_raw = json_str(fn_obj, "arguments").unwrap_or(
                        "{}",
                      )
                      parts.push(
                        tool_call_response(
                          id~,
                          name~,
                          params=parse_json_args(args_raw),
                        ),
                      )
                    }
                  }
                  _ => ()
                }
              }
            }
          }
        }
        _ => ()
      }
    _ => ()
  }
  let usage = match json_obj(root, "usage") {
    Some(u) => openai_usage_from_json(u)
    None => Usage::empty()
  }
  parts.push(finish_response(reason~, usage~, response=response_details))
  parts
}

// =============================================================================
// OpenAI Responses API (/responses)
// =============================================================================

///|
fn build_openai_responses_body(
  model : String,
  request : ProviderRequest,
  temperature : Double?,
  max_tokens : Int32?,
  stream : Bool,
) -> Json {
  let body : Map[String, Json] = { "model": Json::string(model) }
  let active_prompt = request.incremental_prompt.unwrap_or(request.prompt)
  let input_items : Array[Json] = []
  for msg in active_prompt.content {
    match msg {
      System(content~, ..) =>
        input_items.push(
          Json::object({
            "role": Json::string("system"),
            "content": Json::array([
              Json::object({
                "type": Json::string("input_text"),
                "text": Json::string(content),
              }),
            ]),
          }),
        )
      User(content~, ..) =>
        input_items.push(
          Json::object({
            "role": Json::string("user"),
            "content": Json::array([
              Json::object({
                "type": Json::string("input_text"),
                "text": Json::string(prompt_part_text_content(content)),
              }),
            ]),
          }),
        )
      Assistant(content~, ..) => {
        let text = prompt_part_text_content(content)
        if text.length() > 0 {
          input_items.push(
            Json::object({
              "role": Json::string("assistant"),
              "content": Json::string(text),
            }),
          )
        }
        for part in content {
          match part {
            ToolCall(id~, name~, params~, ..) =>
              input_items.push(
                Json::object({
                  "type": Json::string("function_call"),
                  "call_id": Json::string(id),
                  "name": Json::string(name),
                  "arguments": Json::string(params.stringify()),
                }),
              )
            _ => ()
          }
        }
      }
      Tool(content~, ..) =>
        for part in content {
          match part {
            ToolResult(id~, result~, ..) => {
              let out_str = match result {
                String(s) => s
                other => other.stringify()
              }
              input_items.push(
                Json::object({
                  "type": Json::string("function_call_output"),
                  "call_id": Json::string(id),
                  "output": Json::string(out_str),
                }),
              )
            }
            _ => ()
          }
        }
    }
  }
  body["input"] = Json::array(input_items)
  if request.previous_response_id is Some(prev) {
    body["previous_response_id"] = Json::string(prev)
  }
  if temperature is Some(t) {
    body["temperature"] = Json::number(t)
  }
  if max_tokens is Some(m) {
    body["max_output_tokens"] = Json::number(m.to_double())
  }
  if !request.tools.is_empty() {
    let tools_json : Array[Json] = []
    for tool in request.tools {
      let t : Map[String, Json] = {
        "type": Json::string("function"),
        "name": Json::string(tool.name),
        "parameters": tool.json_schema,
        "strict": Json::boolean(true),
      }
      if tool.description is Some(d) {
        t["description"] = Json::string(d)
      }
      tools_json.push(Json::object(t))
    }
    body["tools"] = Json::array(tools_json)
    body["tool_choice"] = match request.tool_choice {
      Auto => Json::string("auto")
      None_ => Json::string("none")
      Required => Json::string("required")
      Named(name~) =>
        Json::object({
          "type": Json::string("function"),
          "name": Json::string(name),
        })
    }
  }
  match request.response_format {
    Text => ()
    Json(object_name~, schema~) =>
      body["text"] = Json::object({
        "format": Json::object({
          "type": Json::string("json_schema"),
          "name": Json::string(object_name),
          "schema": schema,
          "strict": Json::boolean(true),
        }),
      })
  }
  if stream {
    body["stream"] = Json::boolean(true)
  }
  Json::object(body)
}

///|
fn openai_responses_usage(u : Map[String, Json]) -> Usage {
  let input_total = json_int32(u, "input_tokens")
  let output_total = json_int32(u, "output_tokens")
  let cached = match json_obj(u, "input_tokens_details") {
    Some(d) => json_int32(d, "cached_tokens")
    None => None
  }
  let reasoning = match json_obj(u, "output_tokens_details") {
    Some(d) => json_int32(d, "reasoning_tokens")
    None => None
  }
  let uncached = match input_total {
    Some(t) => Some(t - cached.unwrap_or(0))
    None => None
  }
  let text = match output_total {
    Some(t) => Some(t - reasoning.unwrap_or(0))
    None => None
  }
  let cache_read = match input_total {
    Some(_) => Some(cached.unwrap_or(0))
    None => cached
  }
  let out_reasoning = match output_total {
    Some(_) => Some(reasoning.unwrap_or(0))
    None => reasoning
  }
  Usage::make(
    input_tokens=InputTokenUsage::make(
      uncached?,
      total?=input_total,
      cache_read?,
    ),
    output_tokens=OutputTokenUsage::make(
      total?=output_total,
      text?,
      reasoning?=out_reasoning,
    ),
  )
}

///|
fn parse_openai_responses_body(
  source : String,
  operation : String,
  body_text : String,
  response_details : HttpResponseDetails,
) -> Array[ResponsePart] raise AiError {
  let parsed = @json.parse(body_text) catch {
    err =>
      raise AiError::make(
        source~,
        operation~,
        reason=InvalidOutputError(
          description="Failed to parse OpenAI Responses JSON: \{@debug.to_string(err)}",
          metadata=Map([]),
          usage=None,
        ),
      )
  }
  guard parsed is Object(root) else {
    raise AiError::make(
      source~,
      operation~,
      reason=InvalidOutputError(
        description="OpenAI Responses payload is not a JSON object",
        metadata=Map([]),
        usage=None,
      ),
    )
  }
  let parts : Array[ResponsePart] = []
  let resp_id = json_str(root, "id")
  let model_id = json_str(root, "model")
  if resp_id is Some(_) || model_id is Some(_) {
    parts.push(
      ResponseMetadata(
        id=resp_id,
        model_id~,
        timestamp=None,
        metadata=ProviderOptions::empty(),
      ),
    )
  }
  let mut has_tool_call = false
  if json_arr(root, "output") is Some(items) {
    for item in items {
      match item {
        Object(obj) =>
          match json_str(obj, "type") {
            Some("message") =>
              if json_arr(obj, "content") is Some(blocks) {
                for b in blocks {
                  match b {
                    Object(bo) =>
                      if json_str(bo, "type") == Some("output_text") {
                        if json_str(bo, "text") is Some(t) && t.length() > 0 {
                          parts.push(text_response(text=t))
                        }
                      }
                    _ => ()
                  }
                }
              }
            Some("function_call") => {
              has_tool_call = true
              let id = json_str(obj, "call_id").unwrap_or(
                json_str(obj, "id").unwrap_or("call_0"),
              )
              let name = json_str(obj, "name").unwrap_or("")
              let args = json_str(obj, "arguments").unwrap_or("{}")
              parts.push(
                tool_call_response(id~, name~, params=parse_json_args(args)),
              )
            }
            _ => ()
          }
        _ => ()
      }
    }
  }
  let reason : FinishReason = match json_str(root, "status") {
    Some("completed") => if has_tool_call { ToolCalls } else { Stop }
    Some("incomplete") => Length
    Some("failed") => Error
    _ => Unknown
  }
  let usage = match json_obj(root, "usage") {
    Some(u) => openai_responses_usage(u)
    None => Usage::empty()
  }
  parts.push(finish_response(reason~, usage~, response=response_details))
  parts
}

// =============================================================================
// Anthropic Messages API (/v1/messages)
// =============================================================================

///|
fn build_anthropic_body(
  config : AnthropicConfig,
  request : ProviderRequest,
  stream : Bool,
) -> Json {
  let body : Map[String, Json] = {
    "model": Json::string(config.model),
    "max_tokens": Json::number(config.max_tokens.to_double()),
  }
  if config.temperature is Some(t) {
    body["temperature"] = Json::number(t)
  }
  let system_parts : Array[String] = []
  let messages : Array[Json] = []
  for msg in request.prompt.content {
    match msg {
      System(content~, ..) => system_parts.push(content)
      User(content~, ..) => {
        let blocks : Array[Json] = []
        for part in content {
          match part {
            Text(text~, ..) =>
              blocks.push(
                Json::object({
                  "type": Json::string("text"),
                  "text": Json::string(text),
                }),
              )
            _ => ()
          }
        }
        messages.push(
          Json::object({
            "role": Json::string("user"),
            "content": Json::array(blocks),
          }),
        )
      }
      Assistant(content~, ..) => {
        let blocks : Array[Json] = []
        for part in content {
          match part {
            Text(text~, ..) =>
              blocks.push(
                Json::object({
                  "type": Json::string("text"),
                  "text": Json::string(text),
                }),
              )
            ToolCall(id~, name~, params~, ..) =>
              blocks.push(
                Json::object({
                  "type": Json::string("tool_use"),
                  "id": Json::string(id),
                  "name": Json::string(name),
                  "input": params,
                }),
              )
            _ => ()
          }
        }
        messages.push(
          Json::object({
            "role": Json::string("assistant"),
            "content": Json::array(blocks),
          }),
        )
      }
      Tool(content~, ..) => {
        let blocks : Array[Json] = []
        for part in content {
          match part {
            ToolResult(id~, result~, is_failure~, ..) => {
              let content_str = match result {
                String(s) => s
                other => other.stringify()
              }
              let block : Map[String, Json] = {
                "type": Json::string("tool_result"),
                "tool_use_id": Json::string(id),
                "content": Json::string(content_str),
              }
              if is_failure {
                block["is_error"] = Json::boolean(true)
              }
              blocks.push(Json::object(block))
            }
            _ => ()
          }
        }
        if !blocks.is_empty() {
          messages.push(
            Json::object({
              "role": Json::string("user"),
              "content": Json::array(blocks),
            }),
          )
        }
      }
    }
  }
  if !system_parts.is_empty() {
    body["system"] = Json::array(
      system_parts.map(text => {
        Json::object({
          "type": Json::string("text"),
          "text": Json::string(text),
        })
      }),
    )
  }
  body["messages"] = Json::array(messages)
  if !request.tools.is_empty() && !(request.tool_choice is None_) {
    let tools_json : Array[Json] = []
    for tool in request.tools {
      let t : Map[String, Json] = {
        "name": Json::string(tool.name),
        "input_schema": tool.json_schema,
        "strict": Json::boolean(true),
      }
      if tool.description is Some(d) {
        t["description"] = Json::string(d)
      }
      tools_json.push(Json::object(t))
    }
    body["tools"] = Json::array(tools_json)
    body["tool_choice"] = match request.tool_choice {
      Auto => Json::object({ "type": Json::string("auto") })
      None_ => Json::object({ "type": Json::string("none") })
      Required => Json::object({ "type": Json::string("any") })
      Named(name~) =>
        Json::object({
          "type": Json::string("tool"),
          "name": Json::string(name),
        })
    }
  }
  match request.response_format {
    Text => ()
    Json(schema~, ..) =>
      body["output_config"] = Json::object({
        "format": Json::object({
          "type": Json::string("json_schema"),
          "schema": schema,
        }),
      })
  }
  if stream {
    body["stream"] = Json::boolean(true)
  }
  Json::object(body)
}

///|
fn anthropic_finish_reason(raw : String?) -> FinishReason {
  match raw {
    Some("end_turn") | Some("stop_sequence") => Stop
    Some("max_tokens") => Length
    Some("tool_use") => ToolCalls
    Some("refusal") => ContentFilter
    Some("pause_turn") => Pause
    Some(_) => Other
    None => Unknown
  }
}

///|
fn anthropic_usage_from_json(u : Map[String, Json]) -> Usage {
  let uncached = json_int32(u, "input_tokens")
  let cache_read = json_int32(u, "cache_read_input_tokens")
  let cache_write = json_int32(u, "cache_creation_input_tokens")
  let total = match uncached {
    Some(v) => Some(v + cache_read.unwrap_or(0) + cache_write.unwrap_or(0))
    None => None
  }
  let eff_cache_read = match uncached {
    Some(_) => Some(cache_read.unwrap_or(0))
    None => cache_read
  }
  let eff_cache_write = match uncached {
    Some(_) => Some(cache_write.unwrap_or(0))
    None => cache_write
  }
  Usage::make(
    input_tokens=InputTokenUsage::make(
      uncached?,
      total?,
      cache_read?=eff_cache_read,
      cache_write?=eff_cache_write,
    ),
    output_tokens=OutputTokenUsage::make(total?=json_int32(u, "output_tokens")),
  )
}

///|
fn parse_anthropic_response(
  source : String,
  operation : String,
  body_text : String,
  response_details : HttpResponseDetails,
) -> Array[ResponsePart] raise AiError {
  let parsed = @json.parse(body_text) catch {
    err =>
      raise AiError::make(
        source~,
        operation~,
        reason=InvalidOutputError(
          description="Failed to parse Anthropic response JSON: \{@debug.to_string(err)}",
          metadata=Map([]),
          usage=None,
        ),
      )
  }
  guard parsed is Object(root) else {
    raise AiError::make(
      source~,
      operation~,
      reason=InvalidOutputError(
        description="Anthropic response is not a JSON object",
        metadata=Map([]),
        usage=None,
      ),
    )
  }
  let parts : Array[ResponsePart] = []
  let resp_id = json_str(root, "id")
  let model_id = json_str(root, "model")
  if resp_id is Some(_) || model_id is Some(_) {
    parts.push(
      ResponseMetadata(
        id=resp_id,
        model_id~,
        timestamp=None,
        metadata=ProviderOptions::empty(),
      ),
    )
  }
  if json_arr(root, "content") is Some(blocks) {
    for b in blocks {
      match b {
        Object(bo) =>
          match json_str(bo, "type") {
            Some("text") =>
              if json_str(bo, "text") is Some(t) && t.length() > 0 {
                parts.push(text_response(text=t))
              }
            Some("thinking") =>
              if json_str(bo, "thinking") is Some(t) && t.length() > 0 {
                parts.push(reasoning_response(text=t))
              }
            Some("tool_use") => {
              let id = json_str(bo, "id").unwrap_or("toolu_0")
              let name = json_str(bo, "name").unwrap_or("")
              let input = bo.get("input").unwrap_or(Json::object(Map([])))
              parts.push(tool_call_response(id~, name~, params=input))
            }
            _ => ()
          }
        _ => ()
      }
    }
  }
  let reason = anthropic_finish_reason(json_str(root, "stop_reason"))
  let usage = match json_obj(root, "usage") {
    Some(u) => anthropic_usage_from_json(u)
    None => Usage::empty()
  }
  parts.push(finish_response(reason~, usage~, response=response_details))
  parts
}

// =============================================================================
// Google Gemini API (:generateContent / :streamGenerateContent?alt=sse)
// =============================================================================

///|
fn build_google_body(config : GoogleConfig, request : ProviderRequest) -> Json {
  let body : Map[String, Json] = Map([])
  let system_parts : Array[Json] = []
  let contents : Array[Json] = []
  for msg in request.prompt.content {
    match msg {
      System(content~, ..) =>
        system_parts.push(Json::object({ "text": Json::string(content) }))
      User(content~, ..) => {
        let parts : Array[Json] = []
        for p in content {
          match p {
            Text(text~, ..) =>
              parts.push(Json::object({ "text": Json::string(text) }))
            _ => ()
          }
        }
        contents.push(
          Json::object({
            "role": Json::string("user"),
            "parts": Json::array(parts),
          }),
        )
      }
      Assistant(content~, ..) => {
        let parts : Array[Json] = []
        for p in content {
          match p {
            Text(text~, ..) =>
              parts.push(Json::object({ "text": Json::string(text) }))
            ToolCall(name~, params~, ..) =>
              parts.push(
                Json::object({
                  "functionCall": Json::object({
                    "name": Json::string(name),
                    "args": params,
                  }),
                }),
              )
            _ => ()
          }
        }
        contents.push(
          Json::object({
            "role": Json::string("model"),
            "parts": Json::array(parts),
          }),
        )
      }
      Tool(content~, ..) => {
        let parts : Array[Json] = []
        for p in content {
          match p {
            ToolResult(name~, result~, ..) => {
              let resp_obj = match result {
                Object(_) => result
                other => Json::object({ "result": other })
              }
              parts.push(
                Json::object({
                  "functionResponse": Json::object({
                    "name": Json::string(name),
                    "response": resp_obj,
                  }),
                }),
              )
            }
            _ => ()
          }
        }
        if !parts.is_empty() {
          contents.push(
            Json::object({
              "role": Json::string("user"),
              "parts": Json::array(parts),
            }),
          )
        }
      }
    }
  }
  if !system_parts.is_empty() {
    body["systemInstruction"] = Json::object({
      "parts": Json::array(system_parts),
    })
  }
  body["contents"] = Json::array(contents)
  if !request.tools.is_empty() {
    let decls : Array[Json] = []
    for tool in request.tools {
      let d : Map[String, Json] = {
        "name": Json::string(tool.name),
        "parameters": tool.json_schema,
      }
      if tool.description is Some(desc) {
        d["description"] = Json::string(desc)
      }
      decls.push(Json::object(d))
    }
    body["tools"] = Json::array([
      Json::object({ "functionDeclarations": Json::array(decls) }),
    ])
    let cfg : Map[String, Json] = match request.tool_choice {
      Auto => { "mode": Json::string("AUTO") }
      None_ => { "mode": Json::string("NONE") }
      Required => { "mode": Json::string("ANY") }
      Named(name~) =>
        {
          "mode": Json::string("ANY"),
          "allowedFunctionNames": Json::array([Json::string(name)]),
        }
    }
    body["toolConfig"] = Json::object({
      "functionCallingConfig": Json::object(cfg),
    })
  }
  let gen_cfg : Map[String, Json] = Map([])
  if config.temperature is Some(t) {
    gen_cfg["temperature"] = Json::number(t)
  }
  if config.max_output_tokens is Some(m) {
    gen_cfg["maxOutputTokens"] = Json::number(m.to_double())
  }
  match request.response_format {
    Text => ()
    Json(schema~, ..) => {
      gen_cfg["responseMimeType"] = Json::string("application/json")
      gen_cfg["responseJsonSchema"] = schema
    }
  }
  if !gen_cfg.is_empty() {
    body["generationConfig"] = Json::object(gen_cfg)
  }
  Json::object(body)
}

///|
fn google_finish_reason(raw : String?, has_tool_call : Bool) -> FinishReason {
  match raw {
    Some("STOP") => if has_tool_call { ToolCalls } else { Stop }
    Some("MAX_TOKENS") => Length
    Some("SAFETY")
    | Some("RECITATION")
    | Some("BLOCKLIST")
    | Some("PROHIBITED_CONTENT") => ContentFilter
    Some(_) => Other
    None => if has_tool_call { ToolCalls } else { Unknown }
  }
}

///|
fn google_usage_from_json(u : Map[String, Json]) -> Usage {
  Usage::make(
    input_tokens=InputTokenUsage::make(
      total?=json_int32(u, "promptTokenCount"),
      cache_read?=json_int32(u, "cachedContentTokenCount"),
    ),
    output_tokens=OutputTokenUsage::make(
      total?=json_int32(u, "candidatesTokenCount"),
      reasoning?=json_int32(u, "thoughtsTokenCount"),
    ),
  )
}

///|
fn parse_google_response(
  source : String,
  operation : String,
  body_text : String,
  response_details : HttpResponseDetails,
) -> Array[ResponsePart] raise AiError {
  let parsed = @json.parse(body_text) catch {
    err =>
      raise AiError::make(
        source~,
        operation~,
        reason=InvalidResponseError(
          description="Failed to parse Google Gemini response JSON: \{@debug.to_string(err)}",
          metadata=Map([]),
          http=Some(
            HttpContext::make(response=response_details, body=body_text),
          ),
        ),
      )
  }
  guard parsed is Object(root) else {
    raise AiError::make(
      source~,
      operation~,
      reason=InvalidResponseError(
        description="Google Gemini response is not a JSON object",
        metadata=Map([]),
        http=Some(HttpContext::make(response=response_details, body=body_text)),
      ),
    )
  }
  let parts : Array[ResponsePart] = []
  let resp_id = json_str(root, "responseId")
  let model_id = json_str(root, "modelVersion")
  if resp_id is Some(_) || model_id is Some(_) {
    parts.push(
      ResponseMetadata(
        id=resp_id,
        model_id~,
        timestamp=None,
        metadata=ProviderOptions::empty(),
      ),
    )
  }
  let mut raw_reason : String? = None
  let mut has_tool_call = false
  let mut call_seq = 0
  if json_arr(root, "candidates") is Some(cands) && !cands.is_empty() {
    match cands[0] {
      Object(cand) => {
        raw_reason = json_str(cand, "finishReason")
        if json_obj(cand, "content") is Some(content) &&
          json_arr(content, "parts") is Some(gparts) {
          for gp in gparts {
            match gp {
              Object(po) => {
                if json_str(po, "text") is Some(t) && t.length() > 0 {
                  if po.get("thought") == Some(Json::boolean(true)) {
                    parts.push(reasoning_response(text=t))
                  } else {
                    parts.push(text_response(text=t))
                  }
                }
                if json_obj(po, "functionCall") is Some(fc) {
                  has_tool_call = true
                  let name = json_str(fc, "name").unwrap_or("")
                  let args = fc.get("args").unwrap_or(Json::object(Map([])))
                  let id = json_str(fc, "id").unwrap_or("call_\{call_seq}")
                  call_seq = call_seq + 1
                  parts.push(tool_call_response(id~, name~, params=args))
                }
              }
              _ => ()
            }
          }
        }
      }
      _ => ()
    }
  }
  let reason = google_finish_reason(raw_reason, has_tool_call)
  let usage = match json_obj(root, "usageMetadata") {
    Some(u) => google_usage_from_json(u)
    None => Usage::empty()
  }
  parts.push(finish_response(reason~, usage~, response=response_details))
  parts
}

// =============================================================================
// Request builder & unary / streaming execution
// =============================================================================

///|
fn HttpLanguageModel::build_http_request(
  self : HttpLanguageModel,
  request : ProviderRequest,
  stream : Bool,
) -> (@Http.HttpClient, String, @Http.HttpClientRequest) {
  match self.kind {
    OpenAi(c) => {
      let base = trim_trailing_slash(c.base_url)
      let (url, body_json) = match c.api_mode {
        ChatCompletions =>
          (
            "\{base}/chat/completions",
            build_openai_chat_body(
              c.model,
              request,
              c.temperature,
              c.max_tokens,
              stream,
            ),
          )
        Responses =>
          (
            "\{base}/responses",
            build_openai_responses_body(
              c.model,
              request,
              c.temperature,
              c.max_tokens,
              stream,
            ),
          )
      }
      let mut req = @Http.HttpClientRequest::post(url)
        .bearer_token(c.api_key)
        .set_header("content-type", "application/json")
        .body_text(body_json.stringify(), content_type="application/json")
      if c.organization is Some(org) {
        req = req.set_header("openai-organization", org)
      }
      if c.project is Some(proj) {
        req = req.set_header("openai-project", proj)
      }
      if stream {
        req = req.set_header("accept", "text/event-stream")
      }
      (c.client, url, apply_extra_headers(req, c.headers))
    }
    OpenAiCompatible(c) => {
      let base = trim_trailing_slash(c.base_url)
      let url = "\{base}/chat/completions"
      let body_json = build_openai_chat_body(
        c.model,
        request,
        c.temperature,
        c.max_tokens,
        stream,
      )
      let mut req = @Http.HttpClientRequest::post(url)
        .set_header("content-type", "application/json")
        .body_text(body_json.stringify(), content_type="application/json")
      if c.api_key is Some(key) {
        req = req.bearer_token(key)
      }
      if stream {
        req = req.set_header("accept", "text/event-stream")
      }
      (c.client, url, apply_extra_headers(req, c.headers))
    }
    Anthropic(c) => {
      let base = trim_trailing_slash(c.base_url)
      let url = "\{base}/v1/messages"
      let body_json = build_anthropic_body(c, request, stream)
      let mut req = @Http.HttpClientRequest::post(url)
        .set_header("x-api-key", c.api_key)
        .set_header("anthropic-version", c.anthropic_version)
        .set_header("content-type", "application/json")
        .body_text(body_json.stringify(), content_type="application/json")
      if stream {
        req = req.set_header("accept", "text/event-stream")
      }
      (c.client, url, apply_extra_headers(req, c.headers))
    }
    Google(c) => {
      let base = trim_trailing_slash(c.base_url)
      let url = if stream {
        "\{base}/models/\{c.model}:streamGenerateContent?alt=sse"
      } else {
        "\{base}/models/\{c.model}:generateContent"
      }
      let body_json = build_google_body(c, request)
      let mut req = @Http.HttpClientRequest::post(url)
        .set_header("x-goog-api-key", c.api_key)
        .set_header("content-type", "application/json")
        .body_text(body_json.stringify(), content_type="application/json")
      if stream {
        req = req.set_header("accept", "text/event-stream")
      }
      (c.client, url, apply_extra_headers(req, c.headers))
    }
  }
}

///|
fn prepare_http_request(
  options : GenerateOptions,
  mcp_toolkit : McpToolkit?,
  response_format : ResponseFormat,
) -> ProviderRequest {
  let req = prepare_request(options, response_format)
  match mcp_toolkit {
    None => req
    Some(mtk) => {
      let merged : Array[Tool] = []
      for t in req.tools {
        merged.push(t)
      }
      for t in mtk.tool_list() {
        merged.push(t)
      }
      let tool_choice = if merged.is_empty() {
        None_
      } else {
        options.tool_choice
      }
      { ..req, tools: merged, tool_choice, }
    }
  }
}

///|
async fn resolve_tools_async(
  parts : Array[ResponsePart],
  toolkit : Toolkit?,
  mcp_toolkit : McpToolkit?,
) -> Array[ResponsePart] raise AiError {
  let out : Array[ResponsePart] = []
  for part in parts {
    out.push(part)
    match part {
      ToolCall(id~, name~, params~, provider_executed~, ..) => {
        if provider_executed {
          continue
        }
        let mut handled = false
        match toolkit {
          Some(tk) =>
            match tk.get(name) {
              Some(tool) =>
                if !tool.is_client_executed() {
                  handled = true
                  let result = tk.handle(name, params, tool_call_id=id)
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
              None => ()
            }
          None => ()
        }
        if !handled {
          match mcp_toolkit {
            Some(mtk) =>
              match mtk.get(name) {
                Some(tool) =>
                  if !tool.is_client_executed() {
                    let result = mtk.handle(name, params, tool_call_id=id)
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
                None => ()
              }
            None => ()
          }
        }
      }
      _ => ()
    }
  }
  out
}

///|
async fn HttpLanguageModel::run_unary(
  self : HttpLanguageModel,
  options : GenerateOptions,
  mcp_toolkit : McpToolkit?,
  response_format : ResponseFormat,
  operation~ : String,
) -> Array[ResponsePart] raise AiError {
  let source = self.provider_name()
  let req_data = prepare_http_request(options, mcp_toolkit, response_format)
  let (client, url, http_req) = self.build_http_request(req_data, false)
  let response = match client.execute(http_req) {
    Success(r) => r
    Failure(err) | FailureWithCleanup(err, _) =>
      raise map_http_client_error(source, operation, url, err)
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      raise AiError::make(
        source~,
        operation~,
        reason=NetworkError(
          reason=TransportError,
          operation~,
          url~,
          description=Some("HTTP request interrupted"),
          cause=None,
        ),
      )
    Defect(d) =>
      raise AiError::make(
        source~,
        operation~,
        reason=NetworkError(
          reason=TransportError,
          operation~,
          url~,
          description=Some(d.message),
          cause=None,
        ),
      )
  }
  let body_text = match response.text() {
    Success(t) => t
    Failure(err) | FailureWithCleanup(err, _) =>
      raise map_http_client_error(source, operation, url, err)
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      raise AiError::make(
        source~,
        operation~,
        reason=NetworkError(
          reason=TransportError,
          operation~,
          url~,
          description=Some("HTTP body read interrupted"),
          cause=None,
        ),
      )
    Defect(d) =>
      raise AiError::make(
        source~,
        operation~,
        reason=NetworkError(
          reason=TransportError,
          operation~,
          url~,
          description=Some(d.message),
          cause=None,
        ),
      )
  }
  if response.status < 200 || response.status >= 300 {
    raise map_http_status_error(
      source,
      operation,
      url,
      response.status,
      response.headers,
      body_text,
    )
  }
  let details = HttpResponseDetails::make(
    response.status,
    headers=headers_to_map(response.headers),
  )
  let raw_parts = match self.kind {
    OpenAi(c) =>
      match c.api_mode {
        ChatCompletions =>
          parse_openai_chat_response(source, operation, body_text, details)
        Responses =>
          parse_openai_responses_body(source, operation, body_text, details)
      }
    OpenAiCompatible(_) =>
      parse_openai_chat_response(source, operation, body_text, details)
    Anthropic(_) =>
      parse_anthropic_response(source, operation, body_text, details)
    Google(_) => parse_google_response(source, operation, body_text, details)
  }
  let resolved = if options.disable_tool_call_resolution {
    raw_parts
  } else {
    resolve_tools_async(raw_parts, options.toolkit, mcp_toolkit)
  }
  maybe_mark_tracker(options, req_data, resolved[:])
  resolved
}

///|
/// Generate a text response over HTTP (Effect `LanguageModel.generateText`).
pub async fn HttpLanguageModel::generate_text(
  self : HttpLanguageModel,
  options : GenerateOptions,
  mcp_toolkit? : McpToolkit,
) -> GenerateTextResponse raise AiError {
  let parts = self.run_unary(
    options,
    mcp_toolkit,
    Text,
    operation="generateText",
  )
  GenerateTextResponse::make(parts[:])
}

///|
/// Generate a structured JSON object over HTTP (Effect
/// `LanguageModel.generateObject`), transforming `options.schema` via the
/// provider's `codec_transformer`.
pub async fn HttpLanguageModel::generate_object(
  self : HttpLanguageModel,
  options : GenerateOptions,
  mcp_toolkit? : McpToolkit,
) -> GenerateObjectResponse raise AiError {
  let object_name = match options.object_name {
    Some(n) => n
    None =>
      match options.schema {
        Some(s) => get_object_name(s)
        None => "schema"
      }
  }
  let transformed = self.codec_transformer()(
    options.schema.unwrap_or(Json::object(Map([]))),
  )
  let parts = self.run_unary(
    options,
    mcp_toolkit,
    Json(object_name~, schema=transformed),
    operation="generateObject",
  )
  let value = parse_object_value(response_text(parts[:]), options.allow_empty)
  GenerateObjectResponse::make(parts[:], value?)
}

// =============================================================================
// Incremental SSE Streaming State Machine (OpenAI, Responses, Anthropic, Google)
// =============================================================================

///|
priv struct PendingToolCall {
  mut id : String
  mut name : String
  args : StringBuilder
}

///|
priv struct SseStreamState {
  source : String
  kind : HttpProviderKind
  response_details : HttpResponseDetails
  mut sent_metadata : Bool
  mut text_open : Bool
  mut text_id : String
  mut reasoning_open : Bool
  mut reasoning_id : String
  mut finish_reason : FinishReason
  mut usage : Usage
  mut finished : Bool
  mut tool_seq : Int32
  openai_tools : Map[Int32, PendingToolCall]
  anthropic_blocks : Map[Int32, String]
  anthropic_tools : Map[Int32, PendingToolCall]
  mut responses_tool : PendingToolCall?
}

///|
fn SseStreamState::new(
  source : String,
  kind : HttpProviderKind,
  response_details : HttpResponseDetails,
) -> SseStreamState {
  {
    source,
    kind,
    response_details,
    sent_metadata: false,
    text_open: false,
    text_id: "text_0",
    reasoning_open: false,
    reasoning_id: "reasoning_0",
    finish_reason: Unknown,
    usage: Usage::empty(),
    finished: false,
    tool_seq: 0,
    openai_tools: Map([]),
    anthropic_blocks: Map([]),
    anthropic_tools: Map([]),
    responses_tool: None,
  }
}

///|
fn SseStreamState::close_text(
  self : SseStreamState,
  out : Array[ResponsePart],
) -> Unit {
  if self.text_open {
    self.text_open = false
    out.push(text_end_response(id=self.text_id))
  }
}

///|
fn SseStreamState::close_reasoning(
  self : SseStreamState,
  out : Array[ResponsePart],
) -> Unit {
  if self.reasoning_open {
    self.reasoning_open = false
    out.push(reasoning_end_response(id=self.reasoning_id))
  }
}

///|
fn SseStreamState::emit_text_delta(
  self : SseStreamState,
  delta : String,
  out : Array[ResponsePart],
) -> Unit {
  if delta.length() == 0 {
    return
  }
  if !self.text_open {
    self.text_open = true
    out.push(text_start_response(id=self.text_id))
  }
  out.push(text_delta_response(id=self.text_id, delta~))
}

///|
fn SseStreamState::emit_reasoning_delta(
  self : SseStreamState,
  delta : String,
  out : Array[ResponsePart],
) -> Unit {
  if delta.length() == 0 {
    return
  }
  if !self.reasoning_open {
    self.reasoning_open = true
    out.push(reasoning_start_response(id=self.reasoning_id))
  }
  out.push(reasoning_delta_response(id=self.reasoning_id, delta~))
}

///|
fn SseStreamState::flush_openai_tools(
  self : SseStreamState,
  out : Array[ResponsePart],
) -> Unit {
  if self.openai_tools.is_empty() {
    return
  }
  let indices : Array[Int32] = []
  for kv in self.openai_tools {
    indices.push(kv.0)
  }
  indices.sort()
  for idx in indices {
    match self.openai_tools.get(idx) {
      Some(tc) =>
        out.push(
          tool_call_response(
            id=tc.id,
            name=tc.name,
            params=parse_json_args(tc.args.to_string()),
          ),
        )
      None => ()
    }
  }
  self.openai_tools.clear()
}

///|
fn SseStreamState::finalize(
  self : SseStreamState,
  out : Array[ResponsePart],
) -> Unit {
  if self.finished {
    return
  }
  self.finished = true
  self.close_reasoning(out)
  self.close_text(out)
  self.flush_openai_tools(out)
  out.push(
    finish_response(
      reason=self.finish_reason,
      usage=self.usage,
      response=self.response_details,
    ),
  )
}

///|
fn SseStreamState::handle_openai_chat_event(
  self : SseStreamState,
  data : String,
  out : Array[ResponsePart],
) -> Unit raise AiError {
  let trimmed = data.trim().to_owned()
  if trimmed == "[DONE]" {
    self.finalize(out)
    return
  }
  if trimmed.length() == 0 {
    return
  }
  let parsed = @json.parse(trimmed) catch {
    err =>
      raise AiError::make(
        source=self.source,
        operation="streamText",
        reason=InvalidResponseError(
          description="Invalid OpenAI SSE JSON: \{@debug.to_string(err)}",
          metadata=Map([]),
          http=Some(HttpContext::make(response=self.response_details)),
        ),
      )
  }
  guard parsed is Object(root) else { return }
  if !self.sent_metadata {
    let id = json_str(root, "id")
    let model = json_str(root, "model")
    if id is Some(_) || model is Some(_) {
      self.sent_metadata = true
      out.push(
        ResponseMetadata(
          id~,
          model_id=model,
          timestamp=None,
          metadata=ProviderOptions::empty(),
        ),
      )
    }
  }
  if json_obj(root, "usage") is Some(u) {
    self.usage = openai_usage_from_json(u)
  }
  if json_arr(root, "choices") is Some(choices) && !choices.is_empty() {
    match choices[0] {
      Object(choice) => {
        if json_obj(choice, "delta") is Some(delta) {
          if json_str(delta, "reasoning_content") is Some(r) {
            self.emit_reasoning_delta(r, out)
          }
          if json_str(delta, "content") is Some(t) {
            self.emit_text_delta(t, out)
          }
          if json_arr(delta, "tool_calls") is Some(tcs) {
            for tc in tcs {
              match tc {
                Object(tco) => {
                  let idx = json_int32(tco, "index").unwrap_or(0)
                  let entry = match self.openai_tools.get(idx) {
                    Some(e) => e
                    None => {
                      let e : PendingToolCall = {
                        id: "call_\{idx}",
                        name: "",
                        args: StringBuilder(),
                      }
                      self.openai_tools[idx] = e
                      e
                    }
                  }
                  if json_str(tco, "id") is Some(id) && id.length() > 0 {
                    entry.id = id
                  }
                  if json_obj(tco, "function") is Some(fn_obj) {
                    if json_str(fn_obj, "name") is Some(n) && n.length() > 0 {
                      entry.name = n
                    }
                    if json_str(fn_obj, "arguments") is Some(a) {
                      entry.args.write_string(a)
                    }
                  }
                }
                _ => ()
              }
            }
          }
        }
        if json_str(choice, "finish_reason") is Some(fr) {
          self.finish_reason = openai_finish_reason(Some(fr))
          self.close_reasoning(out)
          self.close_text(out)
          self.flush_openai_tools(out)
        }
      }
      _ => ()
    }
  }
}

///|
fn SseStreamState::handle_openai_responses_event(
  self : SseStreamState,
  event_name : String,
  data : String,
  out : Array[ResponsePart],
) -> Unit {
  let trimmed = data.trim().to_owned()
  if trimmed.length() == 0 || trimmed == "[DONE]" {
    if trimmed == "[DONE]" {
      self.finalize(out)
    }
    return
  }
  let parsed = @json.parse(trimmed) catch { _ => return }
  guard parsed is Object(root) else { return }
  let typ = json_str(root, "type").unwrap_or(event_name)
  match typ {
    "response.created" =>
      if !self.sent_metadata && json_obj(root, "response") is Some(resp) {
        self.sent_metadata = true
        out.push(
          ResponseMetadata(
            id=json_str(resp, "id"),
            model_id=json_str(resp, "model"),
            timestamp=None,
            metadata=ProviderOptions::empty(),
          ),
        )
      }
    "response.output_text.delta" =>
      if json_str(root, "delta") is Some(d) {
        self.emit_text_delta(d, out)
      }
    "response.output_text.done" => self.close_text(out)
    "response.output_item.added" =>
      if json_obj(root, "item") is Some(item) &&
        json_str(item, "type") == Some("function_call") {
        let id = json_str(item, "call_id").unwrap_or(
          json_str(item, "id").unwrap_or("call_0"),
        )
        let name = json_str(item, "name").unwrap_or("")
        self.responses_tool = Some({ id, name, args: StringBuilder(), })
      }
    "response.function_call_arguments.delta" =>
      if json_str(root, "delta") is Some(d) {
        match self.responses_tool {
          Some(tc) => tc.args.write_string(d)
          None => ()
        }
      }
    "response.output_item.done" =>
      if json_obj(root, "item") is Some(item) &&
        json_str(item, "type") == Some("function_call") {
        let id = json_str(item, "call_id").unwrap_or(
          json_str(item, "id").unwrap_or("call_0"),
        )
        let name = json_str(item, "name").unwrap_or("")
        let args = match json_str(item, "arguments") {
          Some(a) => a
          None =>
            match self.responses_tool {
              Some(tc) => tc.args.to_string()
              None => "{}"
            }
        }
        self.responses_tool = None
        self.finish_reason = ToolCalls
        out.push(tool_call_response(id~, name~, params=parse_json_args(args)))
      }
    "response.completed" | "response.incomplete" | "response.failed" => {
      if json_obj(root, "response") is Some(resp) {
        if json_obj(resp, "usage") is Some(u) {
          self.usage = openai_responses_usage(u)
        }
      }
      if self.finish_reason == Unknown {
        self.finish_reason = match typ {
          "response.completed" => Stop
          "response.incomplete" => Length
          _ => Error
        }
      }
      self.finalize(out)
    }
    _ => ()
  }
}

///|
fn SseStreamState::handle_anthropic_event(
  self : SseStreamState,
  event_name : String,
  data : String,
  out : Array[ResponsePart],
) -> Unit raise AiError {
  let trimmed = data.trim().to_owned()
  if trimmed.length() == 0 {
    return
  }
  let parsed = @json.parse(trimmed) catch {
    err =>
      raise AiError::make(
        source=self.source,
        operation="streamText",
        reason=InvalidResponseError(
          description="Invalid Anthropic SSE JSON: \{@debug.to_string(err)}",
          metadata=Map([]),
          http=Some(HttpContext::make(response=self.response_details)),
        ),
      )
  }
  guard parsed is Object(root) else { return }
  let typ = json_str(root, "type").unwrap_or(event_name)
  match typ {
    "message_start" =>
      if json_obj(root, "message") is Some(msg) {
        self.sent_metadata = true
        out.push(
          ResponseMetadata(
            id=json_str(msg, "id"),
            model_id=json_str(msg, "model"),
            timestamp=None,
            metadata=ProviderOptions::empty(),
          ),
        )
        if json_obj(msg, "usage") is Some(u) {
          self.usage = anthropic_usage_from_json(u)
        }
      }
    "content_block_start" => {
      let idx = json_int32(root, "index").unwrap_or(0)
      if json_obj(root, "content_block") is Some(cb) {
        match json_str(cb, "type") {
          Some("text") => {
            self.anthropic_blocks[idx] = "text"
            self.text_id = "text_\{idx}"
            self.text_open = true
            out.push(text_start_response(id=self.text_id))
            if json_str(cb, "text") is Some(t) && t.length() > 0 {
              out.push(text_delta_response(id=self.text_id, delta=t))
            }
          }
          Some("thinking") => {
            self.anthropic_blocks[idx] = "thinking"
            self.reasoning_id = "reasoning_\{idx}"
            self.reasoning_open = true
            out.push(reasoning_start_response(id=self.reasoning_id))
          }
          Some("tool_use") => {
            self.anthropic_blocks[idx] = "tool_use"
            let id = json_str(cb, "id").unwrap_or("toolu_\{idx}")
            let name = json_str(cb, "name").unwrap_or("")
            self.anthropic_tools[idx] = { id, name, args: StringBuilder(), }
          }
          _ => ()
        }
      }
    }
    "content_block_delta" => {
      let idx = json_int32(root, "index").unwrap_or(0)
      if json_obj(root, "delta") is Some(delta) {
        match json_str(delta, "type") {
          Some("text_delta") =>
            if json_str(delta, "text") is Some(t) {
              self.emit_text_delta(t, out)
            }
          Some("thinking_delta") =>
            if json_str(delta, "thinking") is Some(t) {
              self.emit_reasoning_delta(t, out)
            }
          Some("input_json_delta") =>
            if json_str(delta, "partial_json") is Some(pj) {
              match self.anthropic_tools.get(idx) {
                Some(tc) => tc.args.write_string(pj)
                None => ()
              }
            }
          _ => ()
        }
      }
    }
    "content_block_stop" => {
      let idx = json_int32(root, "index").unwrap_or(0)
      match self.anthropic_blocks.get(idx) {
        Some("text") => self.close_text(out)
        Some("thinking") => self.close_reasoning(out)
        Some("tool_use") =>
          match self.anthropic_tools.get(idx) {
            Some(tc) => {
              out.push(
                tool_call_response(
                  id=tc.id,
                  name=tc.name,
                  params=parse_json_args(tc.args.to_string()),
                ),
              )
              self.anthropic_tools.remove(idx)
            }
            None => ()
          }
        _ => ()
      }
    }
    "message_delta" => {
      if json_obj(root, "delta") is Some(d) {
        if json_str(d, "stop_reason") is Some(sr) {
          self.finish_reason = anthropic_finish_reason(Some(sr))
        }
      }
      if json_obj(root, "usage") is Some(u) {
        let out_tok = json_int32(u, "output_tokens")
        if out_tok is Some(_) {
          self.usage = Usage::make(
            input_tokens=self.usage.input_tokens,
            output_tokens=OutputTokenUsage::make(total?=out_tok),
          )
        }
      }
    }
    "message_stop" => self.finalize(out)
    "error" => {
      let msg = match json_obj(root, "error") {
        Some(eo) => json_str(eo, "message").unwrap_or("Anthropic stream error")
        None => "Anthropic stream error"
      }
      raise AiError::make(
        source=self.source,
        operation="streamText",
        reason=InternalProviderError(
          description=msg,
          metadata=Map([]),
          http=Some(HttpContext::make(response=self.response_details)),
        ),
      )
    }
    _ => ()
  }
}

///|
fn SseStreamState::handle_google_event(
  self : SseStreamState,
  data : String,
  out : Array[ResponsePart],
) -> Unit raise AiError {
  let trimmed = data.trim().to_owned()
  if trimmed.length() == 0 {
    return
  }
  let parsed = @json.parse(trimmed) catch {
    err =>
      raise AiError::make(
        source=self.source,
        operation="streamText",
        reason=InvalidResponseError(
          description="Invalid Google Gemini SSE JSON: \{@debug.to_string(err)}",
          metadata=Map([]),
          http=Some(HttpContext::make(response=self.response_details)),
        ),
      )
  }
  guard parsed is Object(root) else { return }
  if !self.sent_metadata {
    let id = json_str(root, "responseId")
    let model = json_str(root, "modelVersion")
    if id is Some(_) || model is Some(_) {
      self.sent_metadata = true
      out.push(
        ResponseMetadata(
          id~,
          model_id=model,
          timestamp=None,
          metadata=ProviderOptions::empty(),
        ),
      )
    }
  }
  if json_obj(root, "usageMetadata") is Some(u) {
    self.usage = google_usage_from_json(u)
  }
  if json_arr(root, "candidates") is Some(cands) && !cands.is_empty() {
    match cands[0] {
      Object(cand) => {
        let mut saw_tool = false
        if json_obj(cand, "content") is Some(content) &&
          json_arr(content, "parts") is Some(gparts) {
          for gp in gparts {
            match gp {
              Object(po) => {
                if json_str(po, "text") is Some(t) && t.length() > 0 {
                  if po.get("thought") == Some(Json::boolean(true)) {
                    self.emit_reasoning_delta(t, out)
                  } else {
                    self.emit_text_delta(t, out)
                  }
                }
                if json_obj(po, "functionCall") is Some(fc) {
                  saw_tool = true
                  let name = json_str(fc, "name").unwrap_or("")
                  let args = fc.get("args").unwrap_or(Json::object(Map([])))
                  let id = json_str(fc, "id").unwrap_or("call_\{self.tool_seq}")
                  self.tool_seq = self.tool_seq + 1
                  out.push(tool_call_response(id~, name~, params=args))
                }
              }
              _ => ()
            }
          }
        }
        if json_str(cand, "finishReason") is Some(fr) {
          self.finish_reason = google_finish_reason(Some(fr), saw_tool)
        } else if saw_tool {
          self.finish_reason = ToolCalls
        }
      }
      _ => ()
    }
  }
}

///|
fn SseStreamState::handle_sse_event(
  self : SseStreamState,
  ev : @Encoding.SseAnyEvent,
  out : Array[ResponsePart],
) -> Unit raise AiError {
  match ev {
    @Encoding.SseAnyEvent::Retry(_) => ()
    @Encoding.SseAnyEvent::Event(e) =>
      match self.kind {
        OpenAi(c) =>
          match c.api_mode {
            ChatCompletions => self.handle_openai_chat_event(e.data, out)
            Responses =>
              self.handle_openai_responses_event(e.event, e.data, out)
          }
        OpenAiCompatible(_) => self.handle_openai_chat_event(e.data, out)
        Anthropic(_) => self.handle_anthropic_event(e.event, e.data, out)
        Google(_) => self.handle_google_event(e.data, out)
      }
  }
}

///|
/// Stream text and tool-call parts over HTTP SSE (Effect
/// `LanguageModel.streamText`). Resolves tool calls against `options.toolkit`
/// and/or `mcp_toolkit` unless `options.disable_tool_call_resolution` is set,
/// and propagates cancellation cleanly.
pub fn HttpLanguageModel::stream_text(
  self : HttpLanguageModel,
  options : GenerateOptions,
  mcp_toolkit? : McpToolkit,
) -> @Stream.Stream[ResponsePart, AiError] {
  let source = self.provider_name()
  let req_data = prepare_http_request(options, mcp_toolkit, Text)
  let raw_stream : @Stream.Stream[ResponsePart, AiError] = @Stream.Stream::from_pull((
      scope,
      group,
    ) => {
      let initialized : Ref[Bool] = { val: false, }
      let done : Ref[Bool] = { val: false, }
      let byte_pull_ref : Ref[@Stream.Pull[Bytes, @Http.HttpClientError]?] = {
        val: None,
      }
      let state_ref : Ref[SseStreamState?] = { val: None, }
      let parser_ref : Ref[@Encoding.SseParser?] = { val: None, }
      let pending_events : Array[@Encoding.SseAnyEvent] = []
      @Stream.Pull::new(async fn() {
        if done.val {
          return @Stream.PullStep::End
        }
        if @async.is_being_cancelled() {
          done.val = true
          return @Stream.PullStep::Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("HttpLanguageModel::stream_text cancelled"),
            ),
          )
        }
        if !initialized.val {
          initialized.val = true
          let (client, url, http_req) = self.build_http_request(req_data, true)
          let response = match client.execute(http_req) {
            Success(r) => r
            Failure(err) | FailureWithCleanup(err, _) => {
              done.val = true
              return @Stream.PullStep::Halt(
                @Concurrent.Cause::fail(
                  map_http_client_error(source, "streamText", url, err),
                ),
              )
            }
            Interrupted(reason) | InterruptedWithCleanup(reason, _) => {
              done.val = true
              return @Stream.PullStep::Halt(
                @Concurrent.Cause::interrupt(reason),
              )
            }
            Defect(d) => {
              done.val = true
              return @Stream.PullStep::Halt(@Concurrent.Cause::die(d))
            }
          }
          if response.status < 200 || response.status >= 300 {
            done.val = true
            let err_body = match response.text() {
              Success(t) => t
              _ => ""
            }
            return @Stream.PullStep::Halt(
              @Concurrent.Cause::fail(
                map_http_status_error(
                  source,
                  "streamText",
                  url,
                  response.status,
                  response.headers,
                  err_body,
                ),
              ),
            )
          }
          let details = HttpResponseDetails::make(
            response.status,
            headers=headers_to_map(response.headers),
          )
          state_ref.val = Some(SseStreamState::new(source, self.kind, details))
          parser_ref.val = Some(
            @Encoding.Sse::make_parser(fn(ev) { pending_events.push(ev) }),
          )
          byte_pull_ref.val = Some(response.stream().to_pull(scope, group))
        }
        let bp = match byte_pull_ref.val {
          Some(p) => p
          None => {
            done.val = true
            return @Stream.PullStep::End
          }
        }
        let st = match state_ref.val {
          Some(s) => s
          None => {
            done.val = true
            return @Stream.PullStep::End
          }
        }
        let parser = match parser_ref.val {
          Some(p) => p
          None => {
            done.val = true
            return @Stream.PullStep::End
          }
        }
        while true {
          if @async.is_being_cancelled() {
            done.val = true
            return @Stream.PullStep::Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("HttpLanguageModel::stream_text cancelled"),
              ),
            )
          }
          match bp.next() {
            Emit(chunks) => {
              let out : Array[ResponsePart] = []
              for chunk in chunks {
                let text = @utf8.decode_lossy(chunk[:])
                match parser.feed(text) {
                  Some(sse_err) => {
                    done.val = true
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(
                        AiError::make(
                          source~,
                          operation="streamText",
                          reason=InvalidResponseError(
                            description="SSE parse error: \{sse_err.message()}",
                            metadata=Map([]),
                            http=Some(
                              HttpContext::make(response=st.response_details),
                            ),
                          ),
                        ),
                      ),
                    )
                  }
                  None => ()
                }
              }
              for ev in pending_events {
                st.handle_sse_event(ev, out) catch {
                  ai_err => {
                    done.val = true
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(ai_err),
                    )
                  }
                }
              }
              pending_events.clear()
              if !out.is_empty() {
                if options.disable_tool_call_resolution {
                  return @Stream.PullStep::Emit(out)
                } else {
                  let resolved = resolve_tools_async(
                    out,
                    options.toolkit,
                    mcp_toolkit,
                  ) catch {
                    ai_err => {
                      done.val = true
                      return @Stream.PullStep::Halt(
                        @Concurrent.Cause::fail(ai_err),
                      )
                    }
                  }
                  return @Stream.PullStep::Emit(resolved)
                }
              }
            }
            End => {
              done.val = true
              let out : Array[ResponsePart] = []
              let _ = parser.feed("\n\n")
              for ev in pending_events {
                st.handle_sse_event(ev, out) catch {
                  ai_err =>
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(ai_err),
                    )
                }
              }
              pending_events.clear()
              st.finalize(out)
              if out.is_empty() {
                return @Stream.PullStep::End
              }
              if options.disable_tool_call_resolution {
                return @Stream.PullStep::Emit(out)
              } else {
                let resolved = resolve_tools_async(
                  out,
                  options.toolkit,
                  mcp_toolkit,
                ) catch {
                  ai_err =>
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(ai_err),
                    )
                }
                return @Stream.PullStep::Emit(resolved)
              }
            }
            Halt(cause) => {
              done.val = true
              if cause.is_interrupted_only() {
                return @Stream.PullStep::Halt(
                  cause.map_error(_ => {
                    AiError::make(
                      source~,
                      operation="streamText",
                      reason=NetworkError(
                        reason=TransportError,
                        operation="streamText",
                        url="",
                        description=Some("SSE stream interrupted"),
                        cause=None,
                      ),
                    )
                  }),
                )
              }
              return @Stream.PullStep::Halt(
                @Concurrent.Cause::fail(
                  AiError::make(
                    source~,
                    operation="streamText",
                    reason=NetworkError(
                      reason=TransportError,
                      operation="streamText",
                      url="",
                      description=Some("HTTP response stream failed"),
                      cause=None,
                    ),
                  ),
                ),
              )
            }
          }
        }
        @Stream.PullStep::End
      })
    },
  )
  raw_stream
}
