/// - **Overlay**: sum-view — Effect-v4 `Prompt` messages and parts, with merge, system-message, and response-part conversion helpers.

///|
let next_message_id : @State.Ref[UInt64] = @State.Ref::new(1UL)

///|
fn alloc_message_id() -> UInt64 {
  let id = next_message_id.get()
  next_message_id.set(id + 1)
  id
}

///|
/// Provider-specific options keyed by provider name (Effect `Prompt.ProviderOptions`).
#derive(Eq, @debug.Debug)
pub(all) struct ProviderOptions {
  entries : Map[String, Json]
}

///|
/// An empty options map.
pub fn ProviderOptions::empty() -> ProviderOptions {
  { entries: Map([]), }
}

///|
/// Builds provider options from a map of provider name to metadata.
pub fn ProviderOptions::make(entries : Map[String, Json]) -> ProviderOptions {
  { entries, }
}

///|
/// Whether these options contain no providers.
pub fn ProviderOptions::is_empty(self : ProviderOptions) -> Bool {
  self.entries.is_empty()
}

///|
/// Merge two option maps, shallow-merging metadata objects per provider
/// (Effect `Prompt` internal `mergeOptions`).
pub fn ProviderOptions::merge(
  self : ProviderOptions,
  other : ProviderOptions,
) -> ProviderOptions {
  if other.entries.is_empty() {
    return self
  }
  let result : Map[String, Json] = Map([])
  for kv in self.entries {
    result[kv.0] = kv.1
  }
  for kv in other.entries {
    match result.get(kv.0) {
      Some(prev) =>
        match (prev, kv.1) {
          (Object(a), Object(b)) => {
            let merged : Map[String, Json] = Map([])
            for p in a {
              merged[p.0] = p.1
            }
            for p in b {
              merged[p.0] = p.1
            }
            result[kv.0] = Json::object(merged)
          }
          _ => result[kv.0] = kv.1
        }
      None => result[kv.0] = kv.1
    }
  }
  { entries: result, }
}

///|
/// Read the metadata stored under `key`, if any.
pub fn ProviderOptions::get(self : ProviderOptions, key : String) -> Json? {
  self.entries.get(key)
}

///|
/// Return a copy with `key` set to `value`.
pub fn ProviderOptions::set(
  self : ProviderOptions,
  key : String,
  value : Json,
) -> ProviderOptions {
  let entries : Map[String, Json] = Map([])
  for kv in self.entries {
    entries[kv.0] = kv.1
  }
  entries[key] = value
  { entries, }
}

///|
fn ProviderOptions::to_json(self : ProviderOptions) -> Json {
  Json::object(self.entries)
}

///|
fn provider_options_from_json(j : Json) -> ProviderOptions {
  match j {
    Object(m) => { entries: m, }
    _ => ProviderOptions::empty()
  }
}

///|
/// File payload of a prompt file part (string / bytes / URL).
#derive(Eq, @debug.Debug)
pub(all) enum FileData {
  Base64(String)
  Bytes(Bytes)
  Url(String)
}

///|
/// A prompt content part (Effect `Prompt.Part`).
#derive(Eq, @debug.Debug)
pub(all) enum PromptPart {
  Text(text~ : String, options~ : ProviderOptions)
  Reasoning(text~ : String, options~ : ProviderOptions)
  File(
    media_type~ : String,
    file_name~ : String?,
    data~ : FileData,
    options~ : ProviderOptions,
  )
  ToolCall(
    id~ : String,
    name~ : String,
    params~ : Json,
    provider_executed~ : Bool,
    options~ : ProviderOptions,
  )
  ToolResult(
    id~ : String,
    name~ : String,
    is_failure~ : Bool,
    result~ : Json,
    model_output~ : Array[PromptPart]?,
    provider_executed~ : Bool,
    options~ : ProviderOptions,
  )
  ToolApprovalResponse(
    approval_id~ : String,
    approved~ : Bool,
    reason~ : String?,
    options~ : ProviderOptions,
  )
  ToolApprovalRequest(
    approval_id~ : String,
    tool_call_id~ : String,
    options~ : ProviderOptions,
  )
}

///|
/// Effect `type` tag of this part (`"text"`, `"tool-call"`, ...).
pub fn PromptPart::part_type(self : PromptPart) -> String {
  match self {
    Text(..) => "text"
    Reasoning(..) => "reasoning"
    File(..) => "file"
    ToolCall(..) => "tool-call"
    ToolResult(..) => "tool-result"
    ToolApprovalResponse(..) => "tool-approval-response"
    ToolApprovalRequest(..) => "tool-approval-request"
  }
}

///|
/// Provider options attached to this part.
pub fn PromptPart::options(self : PromptPart) -> ProviderOptions {
  match self {
    Text(options~, ..)
    | Reasoning(options~, ..)
    | File(options~, ..)
    | ToolCall(options~, ..)
    | ToolResult(options~, ..)
    | ToolApprovalResponse(options~, ..)
    | ToolApprovalRequest(options~, ..) => options
  }
}

///|
/// A text part (Effect `Prompt.textPart` / `makePart("text", ...)`).
pub fn text_part(
  text~ : String,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> PromptPart {
  Text(text~, options~)
}

///|
/// A reasoning part (Effect `Prompt.reasoningPart`).
pub fn reasoning_part(
  text~ : String,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> PromptPart {
  Reasoning(text~, options~)
}

///|
/// A file part (Effect `Prompt.filePart`).
pub fn file_part(
  media_type~ : String,
  data~ : FileData,
  file_name? : String,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> PromptPart {
  File(media_type~, file_name~, data~, options~)
}

///|
/// A tool-call part (Effect `Prompt.toolCallPart`).
pub fn tool_call_part(
  id~ : String,
  name~ : String,
  params~ : Json,
  provider_executed~ : Bool = false,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> PromptPart {
  ToolCall(id~, name~, params~, provider_executed~, options~)
}

///|
/// A tool-result part (Effect `Prompt.toolResultPart`).
pub fn tool_result_part(
  id~ : String,
  name~ : String,
  is_failure~ : Bool,
  result~ : Json,
  model_output? : ArrayView[PromptPart],
  provider_executed~ : Bool = false,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> PromptPart {
  ToolResult(
    id~,
    name~,
    is_failure~,
    result~,
    model_output=model_output.map(fn(v) { v.to_owned() }),
    provider_executed~,
    options~,
  )
}

///|
/// A tool-approval-response part (Effect `Prompt.toolApprovalResponsePart`).
pub fn tool_approval_response_part(
  approval_id~ : String,
  approved~ : Bool,
  reason? : String,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> PromptPart {
  ToolApprovalResponse(approval_id~, approved~, reason~, options~)
}

///|
/// A tool-approval-request part (Effect `Prompt.toolApprovalRequestPart`).
pub fn tool_approval_request_part(
  approval_id~ : String,
  tool_call_id~ : String,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> PromptPart {
  ToolApprovalRequest(approval_id~, tool_call_id~, options~)
}

///|
/// Convert tool model output parts to text for providers that only accept
/// text tool results (Effect `Prompt.toolModelOutputToText`).
pub fn tool_model_output_to_text(parts : ArrayView[PromptPart]) -> String {
  let lines : Array[String] = []
  for part in parts {
    match part {
      Text(text~, ..) => lines.push(text)
      File(media_type~, file_name~, ..) => {
        let name = match file_name {
          Some(n) => " \{n}"
          None => ""
        }
        lines.push("[\{media_type}\{name} omitted]")
      }
      _ => ()
    }
  }
  lines.join("\n")
}

///|
fn file_data_to_json(data : FileData) -> Json {
  match data {
    Base64(s) => Json::string(s)
    Url(u) => Json::string(u)
    Bytes(b) => Json::string(@base64.encode(b[:]))
  }
}

///|
fn file_data_from_json(j : Json) -> FileData {
  match j {
    String(s) =>
      if s.has_prefix("http://") ||
        s.has_prefix("https://") ||
        s.has_prefix("file:") {
        Url(s)
      } else {
        Base64(s)
      }
    _ => Base64("")
  }
}

///|
fn optional_options_json(
  options : ProviderOptions,
  dest : Map[String, Json],
) -> Unit {
  if !options.is_empty() {
    dest["options"] = ProviderOptions::to_json(options)
  }
}

///|
/// JSON encoding of this part (Effect `Prompt.Part` encoded form).
pub fn PromptPart::to_json(self : PromptPart) -> Json {
  let m : Map[String, Json] = Map([])
  m["type"] = Json::string(self.part_type())
  match self {
    Text(text~, options~) => {
      m["text"] = Json::string(text)
      optional_options_json(options, m)
    }
    Reasoning(text~, options~) => {
      m["text"] = Json::string(text)
      optional_options_json(options, m)
    }
    File(media_type~, file_name~, data~, options~) => {
      m["mediaType"] = Json::string(media_type)
      if file_name is Some(n) {
        m["fileName"] = Json::string(n)
      }
      m["data"] = file_data_to_json(data)
      optional_options_json(options, m)
    }
    ToolCall(id~, name~, params~, provider_executed~, options~) => {
      m["id"] = Json::string(id)
      m["name"] = Json::string(name)
      m["params"] = params
      m["providerExecuted"] = Json::boolean(provider_executed)
      optional_options_json(options, m)
    }
    ToolResult(
      id~,
      name~,
      is_failure~,
      result~,
      model_output~,
      provider_executed~,
      options~,
    ) => {
      m["id"] = Json::string(id)
      m["name"] = Json::string(name)
      m["isFailure"] = Json::boolean(is_failure)
      m["result"] = result
      if model_output is Some(parts) {
        m["modelOutput"] = Json::array(parts.map(p => p.to_json()))
      }
      m["providerExecuted"] = Json::boolean(provider_executed)
      optional_options_json(options, m)
    }
    ToolApprovalResponse(approval_id~, approved~, reason~, options~) => {
      m["approvalId"] = Json::string(approval_id)
      m["approved"] = Json::boolean(approved)
      if reason is Some(r) {
        m["reason"] = Json::string(r)
      }
      optional_options_json(options, m)
    }
    ToolApprovalRequest(approval_id~, tool_call_id~, options~) => {
      m["approvalId"] = Json::string(approval_id)
      m["toolCallId"] = Json::string(tool_call_id)
      optional_options_json(options, m)
    }
  }
  Json::object(m)
}

///|
fn json_string_field(m : Map[String, Json], key : String) -> String? {
  match m.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_bool_field(m : Map[String, Json], key : String, default : Bool) -> Bool {
  match m.get(key) {
    Some(True) => true
    Some(False) => false
    _ => default
  }
}

///|
fn options_field(m : Map[String, Json]) -> ProviderOptions {
  match m.get("options") {
    Some(j) => provider_options_from_json(j)
    None => ProviderOptions::empty()
  }
}

///|
/// Decode a prompt part from its Effect-encoded JSON.
pub fn PromptPart::from_json(j : Json) -> PromptPart? {
  match j {
    Object(m) => {
      let typ = json_string_field(m, "type").unwrap_or("")
      let options = options_field(m)
      match typ {
        "text" =>
          Some(Text(text=json_string_field(m, "text").unwrap_or(""), options~))
        "reasoning" =>
          Some(
            Reasoning(text=json_string_field(m, "text").unwrap_or(""), options~),
          )
        "file" =>
          Some(
            File(
              media_type=json_string_field(m, "mediaType").unwrap_or(
                "application/octet-stream",
              ),
              file_name=json_string_field(m, "fileName"),
              data=match m.get("data") {
                Some(d) => file_data_from_json(d)
                None => Base64("")
              },
              options~,
            ),
          )
        "tool-call" =>
          Some(
            ToolCall(
              id=json_string_field(m, "id").unwrap_or(""),
              name=json_string_field(m, "name").unwrap_or(""),
              params=m.get("params").unwrap_or(Json::null()),
              provider_executed=json_bool_field(m, "providerExecuted", false),
              options~,
            ),
          )
        "tool-result" => {
          let model_output = match m.get("modelOutput") {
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
          Some(
            ToolResult(
              id=json_string_field(m, "id").unwrap_or(""),
              name=json_string_field(m, "name").unwrap_or(""),
              is_failure=json_bool_field(m, "isFailure", false),
              result=m.get("result").unwrap_or(Json::null()),
              model_output~,
              provider_executed=json_bool_field(m, "providerExecuted", false),
              options~,
            ),
          )
        }
        "tool-approval-response" =>
          Some(
            ToolApprovalResponse(
              approval_id=json_string_field(m, "approvalId").unwrap_or(""),
              approved=json_bool_field(m, "approved", false),
              reason=json_string_field(m, "reason"),
              options~,
            ),
          )
        "tool-approval-request" =>
          Some(
            ToolApprovalRequest(
              approval_id=json_string_field(m, "approvalId").unwrap_or(""),
              tool_call_id=json_string_field(m, "toolCallId").unwrap_or(""),
              options~,
            ),
          )
        _ => None
      }
    }
    String(text) => Some(Text(text~, options=ProviderOptions::empty()))
    _ => None
  }
}

///|
/// A prompt message (Effect `Prompt.Message`).
#derive(Eq, @debug.Debug)
pub(all) enum Message {
  System(content~ : String, options~ : ProviderOptions, identity~ : UInt64)
  User(
    content~ : Array[PromptPart],
    options~ : ProviderOptions,
    identity~ : UInt64,
  )
  Assistant(
    content~ : Array[PromptPart],
    options~ : ProviderOptions,
    identity~ : UInt64,
  )
  Tool(
    content~ : Array[PromptPart],
    options~ : ProviderOptions,
    identity~ : UInt64,
  )
}

///|
/// Effect `role` of this message.
pub fn Message::role(self : Message) -> String {
  match self {
    System(..) => "system"
    User(..) => "user"
    Assistant(..) => "assistant"
    Tool(..) => "tool"
  }
}

///|
/// Stable identity assigned when the message is constructed (used by
/// `ResponseIdTracker` in place of JavaScript object identity).
pub fn Message::identity(self : Message) -> UInt64 {
  match self {
    System(identity~, ..)
    | User(identity~, ..)
    | Assistant(identity~, ..)
    | Tool(identity~, ..) => identity
  }
}

///|
/// Provider options attached to this message.
pub fn Message::options(self : Message) -> ProviderOptions {
  match self {
    System(options~, ..)
    | User(options~, ..)
    | Assistant(options~, ..)
    | Tool(options~, ..) => options
  }
}

///|
/// A copy of this message with `options`, keeping the original identity.
pub fn Message::with_options(
  self : Message,
  options : ProviderOptions,
) -> Message {
  match self {
    System(content~, identity~, ..) => System(content~, options~, identity~)
    User(content~, identity~, ..) => User(content~, options~, identity~)
    Assistant(content~, identity~, ..) =>
      Assistant(content~, options~, identity~)
    Tool(content~, identity~, ..) => Tool(content~, options~, identity~)
  }
}

///|
/// A system message (Effect `Prompt.systemMessage`).
pub fn system_message(
  content~ : String,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> Message {
  System(content~, options~, identity=alloc_message_id())
}

///|
/// A user message (Effect `Prompt.userMessage`).
pub fn user_message(
  content~ : ArrayView[PromptPart],
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> Message {
  User(content=content.to_owned(), options~, identity=alloc_message_id())
}

///|
/// A user message whose content is a single text part.
pub fn user_message_text(
  text : String,
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> Message {
  user_message(content=[text_part(text~)], options~)
}

///|
/// An assistant message (Effect `Prompt.assistantMessage`).
pub fn assistant_message(
  content~ : ArrayView[PromptPart],
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> Message {
  Assistant(content=content.to_owned(), options~, identity=alloc_message_id())
}

///|
/// A tool message (Effect `Prompt.toolMessage`).
pub fn tool_message(
  content~ : ArrayView[PromptPart],
  options~ : ProviderOptions = ProviderOptions::empty(),
) -> Message {
  Tool(content=content.to_owned(), options~, identity=alloc_message_id())
}

///|
fn parts_from_content_json(j : Json) -> Array[PromptPart] {
  match j {
    String(text) => [text_part(text~)]
    Array(arr) => {
      let parts : Array[PromptPart] = []
      for p in arr {
        if PromptPart::from_json(p) is Some(part) {
          parts.push(part)
        }
      }
      parts
    }
    _ => []
  }
}

///|
/// JSON encoding of this message (Effect `Prompt.Message` encoded form).
pub fn Message::to_json(self : Message) -> Json {
  let m : Map[String, Json] = { "role": Json::string(self.role()) }
  match self {
    System(content~, options~, ..) => {
      m["content"] = Json::string(content)
      optional_options_json(options, m)
    }
    User(content~, options~, ..)
    | Assistant(content~, options~, ..)
    | Tool(content~, options~, ..) => {
      m["content"] = Json::array(content.map(p => p.to_json()))
      optional_options_json(options, m)
    }
  }
  Json::object(m)
}

///|
/// Decode a message from its Effect-encoded JSON.
pub fn Message::from_json(j : Json) -> Message? {
  match j {
    Object(m) => {
      let role = json_string_field(m, "role").unwrap_or("")
      let options = options_field(m)
      match role {
        "system" => {
          let content = match m.get("content") {
            Some(String(s)) => s
            Some(Array(arr)) => {
              let texts : Array[String] = []
              for p in arr {
                if PromptPart::from_json(p) is Some(Text(text~, ..)) {
                  texts.push(text)
                }
              }
              texts.join("")
            }
            _ => ""
          }
          Some(system_message(content~, options~))
        }
        "user" =>
          Some(
            user_message(
              content=parts_from_content_json(
                  m.get("content").unwrap_or(Json::array([])),
                )[:],
              options~,
            ),
          )
        "assistant" =>
          Some(
            assistant_message(
              content=parts_from_content_json(
                  m.get("content").unwrap_or(Json::array([])),
                )[:],
              options~,
            ),
          )
        "tool" =>
          Some(
            tool_message(
              content=parts_from_content_json(
                  m.get("content").unwrap_or(Json::array([])),
                )[:],
              options~,
            ),
          )
        _ => None
      }
    }
    _ => None
  }
}

///|
/// A conversation prompt (Effect `Prompt.Prompt`).
#derive(Eq, @debug.Debug)
pub(all) struct Prompt {
  content : Array[Message]
}

///|
/// An empty prompt (Effect `Prompt.empty`).
pub fn Prompt::empty() -> Prompt {
  { content: [], }
}

///|
/// Build a prompt from already-constructed messages (Effect `Prompt.fromMessages`).
pub fn Prompt::from_messages(messages : ArrayView[Message]) -> Prompt {
  { content: messages.to_owned(), }
}

///|
/// A prompt whose only message is a user text message (Effect `Prompt.make(string)`).
pub fn Prompt::make(text : String) -> Prompt {
  Prompt::from_messages([user_message_text(text)])
}

///|
/// Decode a prompt from an encoded message array (Effect `Prompt.make(iterable)`).
pub fn Prompt::from_encoded_messages(messages : ArrayView[Json]) -> Prompt {
  let out : Array[Message] = []
  for j in messages {
    if Message::from_json(j) is Some(msg) {
      out.push(msg)
    }
  }
  Prompt::from_messages(out[:])
}

///|
/// Decode a prompt from its Effect-encoded JSON `{ content: [...] }`, or from
/// a raw message array, or from a user-text string.
pub fn Prompt::from_json(j : Json) -> Prompt? {
  match j {
    String(text) => Some(Prompt::make(text))
    Array(arr) => Some(Prompt::from_encoded_messages(arr[:]))
    Object(m) =>
      match m.get("content") {
        Some(Array(arr)) => Some(Prompt::from_encoded_messages(arr[:]))
        _ => None
      }
    _ => None
  }
}

///|
/// JSON encoding `{ content: [...] }` (Effect `Prompt.Prompt` encoded form).
pub fn Prompt::to_json(self : Prompt) -> Json {
  Json::object({ "content": Json::array(self.content.map(m => m.to_json())) })
}

///|
/// Concatenate two prompts (Effect `Prompt.concat`). Empty sides are
/// returned unchanged so message identities are preserved.
pub fn Prompt::concat(self : Prompt, other : Prompt) -> Prompt {
  if self.content.is_empty() {
    return other
  }
  if other.content.is_empty() {
    return self
  }
  let messages : Array[Message] = []
  for m in self.content {
    messages.push(m)
  }
  for m in other.content {
    messages.push(m)
  }
  Prompt::from_messages(messages[:])
}

///|
/// Concatenate this prompt with a user-text prompt (Effect `Prompt.concat`).
pub fn Prompt::concat_text(self : Prompt, text : String) -> Prompt {
  self.concat(Prompt::make(text))
}

///|
/// Replace every system message with a single leading system message
/// (Effect `Prompt.setSystem`).
pub fn Prompt::set_system(self : Prompt, content : String) -> Prompt {
  let messages : Array[Message] = [system_message(content~)]
  for message in self.content {
    if message.role() != "system" {
      messages.push(message)
    }
  }
  Prompt::from_messages(messages[:])
}

///|
/// Prepend `content` to the first system message, or insert a new leading
/// system message. The original messages, including any existing system
/// message, stay after it (Effect `Prompt.prependSystem`).
pub fn Prompt::prepend_system(self : Prompt, content : String) -> Prompt {
  let mut system : Message? = None
  for message in self.content {
    match message {
      System(content=existing, ..) => {
        system = Some(system_message(content=content + existing))
        break
      }
      _ => ()
    }
  }
  let sys = match system {
    Some(s) => s
    None => system_message(content~)
  }
  let messages : Array[Message] = [sys]
  for message in self.content {
    messages.push(message)
  }
  Prompt::from_messages(messages[:])
}

///|
/// Append `content` to the first system message, or insert a new leading
/// system message. The original messages stay after it (Effect
/// `Prompt.appendSystem`).
pub fn Prompt::append_system(self : Prompt, content : String) -> Prompt {
  let mut system : Message? = None
  for message in self.content {
    match message {
      System(content=existing, ..) => {
        system = Some(system_message(content=existing + content))
        break
      }
      _ => ()
    }
  }
  let sys = match system {
    Some(s) => s
    None => system_message(content~)
  }
  let messages : Array[Message] = [sys]
  for message in self.content {
    messages.push(message)
  }
  Prompt::from_messages(messages[:])
}

///|
/// The first system message's text, if any.
pub fn Prompt::system_text(self : Prompt) -> String? {
  for message in self.content {
    match message {
      System(content~, ..) => return Some(content)
      _ => ()
    }
  }
  None
}

///|
/// Collect text parts from user and assistant messages, joined without a
/// separator. Used by simple tokenizers.
pub fn Prompt::plain_text(self : Prompt) -> String {
  let texts : Array[String] = []
  for message in self.content {
    match message {
      System(content~, ..) => texts.push(content)
      User(content~, ..) | Assistant(content~, ..) =>
        for part in content {
          match part {
            Text(text~, ..) => texts.push(text)
            _ => ()
          }
        }
      Tool(..) => ()
    }
  }
  texts.join("")
}
