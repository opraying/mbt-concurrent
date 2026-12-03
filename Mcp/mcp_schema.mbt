/// - **Overlay**: builder-values — MCP wire types with spec JSON codecs (Effect McpSchema, revision 2025-11-25).

///|
/// Message author role (Effect `McpSchema.Role`).
#derive(Eq, @debug.Debug)
pub(all) enum Role {
  User
  Assistant
}

///|
/// Encode as `"user"` or `"assistant"`.
pub fn Role::to_json(self : Role) -> Json {
  match self {
    User => Json::string("user")
    Assistant => Json::string("assistant")
  }
}

///|
/// Decode `"user"` or `"assistant"`.
pub fn Role::from_json(json : Json) -> Role raise McpError {
  match json {
    String("user") => User
    String("assistant") => Assistant
    _ =>
      raise McpError::invalid_params(
        "Invalid role: expected 'user' or 'assistant'",
      )
  }
}

///|
/// An icon advertised for an implementation, tool, resource or prompt
/// (Effect `McpSchema.Icon`).
#derive(Eq, @debug.Debug)
pub(all) struct Icon {
  src : String
  mime_type : String?
  sizes : Array[String]?
  theme : String?
}

///|
/// Build an `Icon`.
pub fn Icon::make(
  src : String,
  mime_type? : String,
  sizes? : ArrayView[String],
  theme? : String,
) -> Icon {
  { src, mime_type, sizes: sizes.map(s => s.to_owned()), theme, }
}

///|
/// Encode as an MCP `Icon` object.
pub fn Icon::to_json(self : Icon) -> Json {
  let m : Map[String, Json] = { "src": Json::string(self.src) }
  set_string(m, "mimeType", self.mime_type)
  if self.sizes is Some(s) {
    m["sizes"] = json_strings(s)
  }
  set_string(m, "theme", self.theme)
  Json::object(m)
}

///|
/// Decode an MCP `Icon` object.
pub fn Icon::from_json(json : Json) -> Icon raise McpError {
  let m = expect_object(json, "icon")
  {
    src: req_string(m, "src", "icon"),
    mime_type: opt_string(m, "mimeType", "icon"),
    sizes: opt_string_array(m, "sizes", "icon"),
    theme: opt_string(m, "theme", "icon"),
  }
}

///|
fn icons_json(m : Map[String, Json], icons : Array[Icon]?) -> Unit {
  if icons is Some(xs) {
    m["icons"] = to_json_array(xs, Icon::to_json)
  }
}

///|
fn opt_icons(
  m : Map[String, Json],
  what : String,
) -> Array[Icon]? raise McpError {
  opt_map_array(opt_array(m, "icons", what), Icon::from_json)
}

///|
/// Name and version of an MCP client or server (Effect `McpSchema.Implementation`).
#derive(Eq, @debug.Debug)
pub(all) struct Implementation {
  name : String
  version : String
  title : String?
  description : String?
  website_url : String?
  icons : Array[Icon]?
}

///|
/// Build an `Implementation`.
pub fn Implementation::make(
  name : String,
  version : String,
  title? : String,
  description? : String,
  website_url? : String,
  icons? : ArrayView[Icon],
) -> Implementation {
  {
    name,
    version,
    title,
    description,
    website_url,
    icons: icons.map(i => i.to_owned()),
  }
}

///|
/// Encode as an MCP `Implementation` object.
pub fn Implementation::to_json(self : Implementation) -> Json {
  let m : Map[String, Json] = {
    "name": Json::string(self.name),
    "version": Json::string(self.version),
  }
  set_string(m, "title", self.title)
  set_string(m, "description", self.description)
  set_string(m, "websiteUrl", self.website_url)
  icons_json(m, self.icons)
  Json::object(m)
}

///|
/// Decode an MCP `Implementation` object.
pub fn Implementation::from_json(json : Json) -> Implementation raise McpError {
  let w = "implementation"
  let m = expect_object(json, w)
  {
    name: req_string(m, "name", w),
    version: req_string(m, "version", w),
    title: opt_string(m, "title", w),
    description: opt_string(m, "description", w),
    website_url: opt_string(m, "websiteUrl", w),
    icons: opt_icons(m, w),
  }
}

///|
/// Audience, priority and modification hints for content
/// (Effect `McpSchema.Annotations`).
#derive(Eq, @debug.Debug)
pub(all) struct Annotations {
  audience : Array[Role]?
  priority : Double?
  last_modified : String?
}

///|
/// Build `Annotations`.
pub fn Annotations::make(
  audience? : ArrayView[Role],
  priority? : Double,
  last_modified? : String,
) -> Annotations {
  { audience: audience.map(a => a.to_owned()), priority, last_modified, }
}

///|
/// Encode as an MCP `Annotations` object.
pub fn Annotations::to_json(self : Annotations) -> Json {
  let m : Map[String, Json] = Map([])
  if self.audience is Some(a) {
    m["audience"] = to_json_array(a, Role::to_json)
  }
  set_double(m, "priority", self.priority)
  set_string(m, "lastModified", self.last_modified)
  Json::object(m)
}

///|
/// Decode an MCP `Annotations` object.
pub fn Annotations::from_json(json : Json) -> Annotations raise McpError {
  let w = "annotations"
  let m = expect_object(json, w)
  {
    audience: opt_map_array(opt_array(m, "audience", w), Role::from_json),
    priority: opt_double(m, "priority", w),
    last_modified: opt_string(m, "lastModified", w),
  }
}

///|
fn opt_annotations(
  m : Map[String, Json],
  what : String,
) -> Annotations? raise McpError {
  match m.get("annotations") {
    None => None
    Some(j) => {
      ignore(what)
      Some(Annotations::from_json(j))
    }
  }
}

///|
/// The contents of a resource: UTF-8 text or base64 binary
/// (Effect `McpSchema.TextResourceContents | BlobResourceContents`).
#derive(Eq, @debug.Debug)
pub(all) enum ResourceContents {
  TextResourceContents(
    uri~ : String,
    mime_type~ : String?,
    text~ : String,
    meta~ : Json?,
  )
  BlobResourceContents(
    uri~ : String,
    mime_type~ : String?,
    blob~ : String,
    meta~ : Json?,
  )
}

///|
/// Text resource contents.
pub fn ResourceContents::text(
  uri : String,
  text : String,
  mime_type? : String,
) -> ResourceContents {
  TextResourceContents(uri~, mime_type~, text~, meta=None)
}

///|
/// Binary resource contents; `data` is base64-encoded for the wire.
pub fn ResourceContents::blob(
  uri : String,
  data : BytesView,
  mime_type? : String,
) -> ResourceContents {
  BlobResourceContents(
    uri~,
    mime_type~,
    blob=@Encoding.Base64::encode(data),
    meta=None,
  )
}

///|
/// The resource URI.
pub fn ResourceContents::uri(self : ResourceContents) -> String {
  match self {
    TextResourceContents(uri~, ..) | BlobResourceContents(uri~, ..) => uri
  }
}

///|
/// Encode as MCP `TextResourceContents` or `BlobResourceContents`.
pub fn ResourceContents::to_json(self : ResourceContents) -> Json {
  let m : Map[String, Json] = Map([])
  match self {
    TextResourceContents(uri~, mime_type~, text~, meta~) => {
      m["uri"] = Json::string(uri)
      set_string(m, "mimeType", mime_type)
      set_json(m, "_meta", meta)
      m["text"] = Json::string(text)
    }
    BlobResourceContents(uri~, mime_type~, blob~, meta~) => {
      m["uri"] = Json::string(uri)
      set_string(m, "mimeType", mime_type)
      set_json(m, "_meta", meta)
      m["blob"] = Json::string(blob)
    }
  }
  Json::object(m)
}

///|
/// Decode MCP resource contents (`text` or `blob` member).
pub fn ResourceContents::from_json(
  json : Json,
) -> ResourceContents raise McpError {
  let w = "resource contents"
  let m = expect_object(json, w)
  let uri = req_string(m, "uri", w)
  let mime_type = opt_string(m, "mimeType", w)
  let meta = opt_object_json(m, "_meta", w)
  match (m.get("text"), m.get("blob")) {
    (Some(t), None) =>
      TextResourceContents(
        uri~,
        mime_type~,
        text=as_string(t, "text", w),
        meta~,
      )
    (None, Some(b)) =>
      BlobResourceContents(
        uri~,
        mime_type~,
        blob=as_string(b, "blob", w),
        meta~,
      )
    _ =>
      raise McpError::invalid_params(
        "Invalid resource contents: exactly one of 'text' or 'blob' is required",
      )
  }
}

///|
/// A known resource (Effect `McpSchema.Resource`).
#derive(Eq, @debug.Debug)
pub(all) struct Resource {
  uri : String
  name : String
  title : String?
  description : String?
  mime_type : String?
  size : Int64?
  annotations : Annotations?
  icons : Array[Icon]?
  meta : Json?
}

///|
/// Build a `Resource` descriptor.
pub fn Resource::make(
  uri : String,
  name : String,
  title? : String,
  description? : String,
  mime_type? : String,
  size? : Int64,
  annotations? : Annotations,
  icons? : ArrayView[Icon],
  meta? : Json,
) -> Resource {
  {
    uri,
    name,
    title,
    description,
    mime_type,
    size,
    annotations,
    icons: icons.map(i => i.to_owned()),
    meta,
  }
}

///|
fn resource_fields(m : Map[String, Json], r : Resource) -> Unit {
  m["uri"] = Json::string(r.uri)
  m["name"] = Json::string(r.name)
  set_string(m, "title", r.title)
  set_string(m, "description", r.description)
  set_string(m, "mimeType", r.mime_type)
  // Effect's encoder order: annotations before size.
  if r.annotations is Some(a) {
    m["annotations"] = a.to_json()
  }
  if r.size is Some(s) {
    m["size"] = json_int64(s)
  }
  icons_json(m, r.icons)
  set_json(m, "_meta", r.meta)
}

///|
/// Encode as an MCP `Resource` object.
pub fn Resource::to_json(self : Resource) -> Json {
  let m : Map[String, Json] = Map([])
  resource_fields(m, self)
  Json::object(m)
}

///|
fn resource_from_map(
  m : Map[String, Json],
  w : String,
) -> Resource raise McpError {
  {
    uri: req_string(m, "uri", w),
    name: req_string(m, "name", w),
    title: opt_string(m, "title", w),
    description: opt_string(m, "description", w),
    mime_type: opt_string(m, "mimeType", w),
    size: opt_int64(m, "size", w),
    annotations: opt_annotations(m, w),
    icons: opt_icons(m, w),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// Decode an MCP `Resource` object.
pub fn Resource::from_json(json : Json) -> Resource raise McpError {
  resource_from_map(expect_object(json, "resource"), "resource")
}

///|
/// A parameterized resource family (Effect `McpSchema.ResourceTemplate`).
#derive(Eq, @debug.Debug)
pub(all) struct ResourceTemplate {
  uri_template : String
  name : String
  title : String?
  description : String?
  mime_type : String?
  annotations : Annotations?
  icons : Array[Icon]?
  meta : Json?
}

///|
/// Build a `ResourceTemplate` descriptor.
pub fn ResourceTemplate::make(
  uri_template : String,
  name : String,
  title? : String,
  description? : String,
  mime_type? : String,
  annotations? : Annotations,
  icons? : ArrayView[Icon],
  meta? : Json,
) -> ResourceTemplate {
  {
    uri_template,
    name,
    title,
    description,
    mime_type,
    annotations,
    icons: icons.map(i => i.to_owned()),
    meta,
  }
}

///|
/// Encode as an MCP `ResourceTemplate` object.
pub fn ResourceTemplate::to_json(self : ResourceTemplate) -> Json {
  let m : Map[String, Json] = {
    "uriTemplate": Json::string(self.uri_template),
    "name": Json::string(self.name),
  }
  set_string(m, "title", self.title)
  set_string(m, "description", self.description)
  set_string(m, "mimeType", self.mime_type)
  if self.annotations is Some(a) {
    m["annotations"] = a.to_json()
  }
  icons_json(m, self.icons)
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode an MCP `ResourceTemplate` object.
pub fn ResourceTemplate::from_json(
  json : Json,
) -> ResourceTemplate raise McpError {
  let w = "resource template"
  let m = expect_object(json, w)
  {
    uri_template: req_string(m, "uriTemplate", w),
    name: req_string(m, "name", w),
    title: opt_string(m, "title", w),
    description: opt_string(m, "description", w),
    mime_type: opt_string(m, "mimeType", w),
    annotations: opt_annotations(m, w),
    icons: opt_icons(m, w),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// The result of `resources/read` (Effect `McpSchema.ReadResourceResult`).
#derive(Eq, @debug.Debug)
pub(all) struct ReadResourceResult {
  contents : Array[ResourceContents]
  meta : Json?
}

///|
/// Encode as `{ contents, _meta? }`.
pub fn ReadResourceResult::to_json(self : ReadResourceResult) -> Json {
  let m : Map[String, Json] = {
    "contents": to_json_array(self.contents, ResourceContents::to_json),
  }
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode `{ contents, _meta? }`.
pub fn ReadResourceResult::from_json(
  json : Json,
) -> ReadResourceResult raise McpError {
  let w = "read resource result"
  let m = expect_object(json, w)
  {
    contents: map_array(
      req_array(m, "contents", w),
      ResourceContents::from_json,
    ),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// A content block of a tool result, prompt message or sampling message
/// (Effect `McpSchema.ContentBlock`, plus the sampling-only `tool_use` and
/// `tool_result` blocks). Binary `data` is base64 text.
#derive(Eq, @debug.Debug)
pub(all) enum ContentBlock {
  TextContent(text~ : String, annotations~ : Annotations?, meta~ : Json?)
  ImageContent(
    data~ : String,
    mime_type~ : String,
    annotations~ : Annotations?,
    meta~ : Json?,
  )
  AudioContent(
    data~ : String,
    mime_type~ : String,
    annotations~ : Annotations?,
    meta~ : Json?,
  )
  EmbeddedResource(
    resource~ : ResourceContents,
    annotations~ : Annotations?,
    meta~ : Json?,
  )
  ResourceLink(Resource)
  ToolUseContent(id~ : String, name~ : String, input~ : Json, meta~ : Json?)
  ToolResultContent(
    tool_use_id~ : String,
    content~ : Array[ContentBlock],
    structured_content~ : Json?,
    is_error~ : Bool?,
    meta~ : Json?,
  )
}

///|
/// A plain text content block.
pub fn ContentBlock::text(text : String) -> ContentBlock {
  TextContent(text~, annotations=None, meta=None)
}

///|
/// An image content block; `data` is base64-encoded for the wire.
pub fn ContentBlock::image(
  data : BytesView,
  mime_type : String,
) -> ContentBlock {
  ImageContent(
    data=@Encoding.Base64::encode(data),
    mime_type~,
    annotations=None,
    meta=None,
  )
}

///|
/// An audio content block; `data` is base64-encoded for the wire.
pub fn ContentBlock::audio(
  data : BytesView,
  mime_type : String,
) -> ContentBlock {
  AudioContent(
    data=@Encoding.Base64::encode(data),
    mime_type~,
    annotations=None,
    meta=None,
  )
}

///|
/// The wire `type` discriminator of the block.
pub fn ContentBlock::type_name(self : ContentBlock) -> String {
  match self {
    TextContent(..) => "text"
    ImageContent(..) => "image"
    AudioContent(..) => "audio"
    EmbeddedResource(..) => "resource"
    ResourceLink(_) => "resource_link"
    ToolUseContent(..) => "tool_use"
    ToolResultContent(..) => "tool_result"
  }
}

///|
/// Encode as an MCP content block object.
pub fn ContentBlock::to_json(self : ContentBlock) -> Json {
  if self is ResourceLink(r) {
    // Effect encodes `ResourceLink` as the resource fields, then `type`.
    let m : Map[String, Json] = Map([])
    resource_fields(m, r)
    m["type"] = Json::string("resource_link")
    return Json::object(m)
  }
  let m : Map[String, Json] = { "type": Json::string(self.type_name()) }
  match self {
    TextContent(text~, annotations~, meta~) => {
      m["text"] = Json::string(text)
      set_json(m, "annotations", annotations.map(Annotations::to_json))
      set_json(m, "_meta", meta)
    }
    ImageContent(data~, mime_type~, annotations~, meta~)
    | AudioContent(data~, mime_type~, annotations~, meta~) => {
      m["data"] = Json::string(data)
      m["mimeType"] = Json::string(mime_type)
      set_json(m, "annotations", annotations.map(Annotations::to_json))
      set_json(m, "_meta", meta)
    }
    EmbeddedResource(resource~, annotations~, meta~) => {
      m["resource"] = resource.to_json()
      set_json(m, "annotations", annotations.map(Annotations::to_json))
      set_json(m, "_meta", meta)
    }
    ResourceLink(_) => ()
    ToolUseContent(id~, name~, input~, meta~) => {
      m["id"] = Json::string(id)
      m["name"] = Json::string(name)
      m["input"] = input
      set_json(m, "_meta", meta)
    }
    ToolResultContent(
      tool_use_id~,
      content~,
      structured_content~,
      is_error~,
      meta~,
    ) => {
      m["toolUseId"] = Json::string(tool_use_id)
      m["content"] = to_json_array(content, ContentBlock::to_json)
      set_json(m, "structuredContent", structured_content)
      set_bool(m, "isError", is_error)
      set_json(m, "_meta", meta)
    }
  }
  Json::object(m)
}

///|
/// Decode an MCP content block object by its `type`.
pub fn ContentBlock::from_json(json : Json) -> ContentBlock raise McpError {
  let w = "content block"
  let m = expect_object(json, w)
  let annotations = opt_annotations(m, w)
  let meta = opt_object_json(m, "_meta", w)
  match req_string(m, "type", w) {
    "text" => TextContent(text=req_string(m, "text", w), annotations~, meta~)
    "image" =>
      ImageContent(
        data=req_string(m, "data", w),
        mime_type=req_string(m, "mimeType", w),
        annotations~,
        meta~,
      )
    "audio" =>
      AudioContent(
        data=req_string(m, "data", w),
        mime_type=req_string(m, "mimeType", w),
        annotations~,
        meta~,
      )
    "resource" =>
      EmbeddedResource(
        resource=ResourceContents::from_json(req_field(m, "resource", w)),
        annotations~,
        meta~,
      )
    "resource_link" => ResourceLink(resource_from_map(m, w))
    "tool_use" =>
      ToolUseContent(
        id=req_string(m, "id", w),
        name=req_string(m, "name", w),
        input=req_field(m, "input", w),
        meta~,
      )
    "tool_result" =>
      ToolResultContent(
        tool_use_id=req_string(m, "toolUseId", w),
        content=map_array(req_array(m, "content", w), ContentBlock::from_json),
        structured_content=m.get("structuredContent"),
        is_error=opt_bool(m, "isError", w),
        meta~,
      )
    other =>
      raise McpError::invalid_params(
        "Invalid content block: unknown type '\{other}'",
      )
  }
}

///|
/// A prompt argument descriptor (Effect `McpSchema.PromptArgument`).
#derive(Eq, @debug.Debug)
pub(all) struct PromptArgument {
  name : String
  title : String?
  description : String?
  required : Bool?
}

///|
/// Build a `PromptArgument`.
pub fn PromptArgument::make(
  name : String,
  title? : String,
  description? : String,
  required? : Bool,
) -> PromptArgument {
  { name, title, description, required, }
}

///|
/// Encode as an MCP `PromptArgument` object.
pub fn PromptArgument::to_json(self : PromptArgument) -> Json {
  let m : Map[String, Json] = { "name": Json::string(self.name) }
  set_string(m, "title", self.title)
  set_string(m, "description", self.description)
  set_bool(m, "required", self.required)
  Json::object(m)
}

///|
/// Decode an MCP `PromptArgument` object.
pub fn PromptArgument::from_json(json : Json) -> PromptArgument raise McpError {
  let w = "prompt argument"
  let m = expect_object(json, w)
  {
    name: req_string(m, "name", w),
    title: opt_string(m, "title", w),
    description: opt_string(m, "description", w),
    required: opt_bool(m, "required", w),
  }
}

///|
/// A prompt descriptor (Effect `McpSchema.Prompt`).
#derive(Eq, @debug.Debug)
pub(all) struct Prompt {
  name : String
  title : String?
  description : String?
  arguments : Array[PromptArgument]?
  icons : Array[Icon]?
  meta : Json?
}

///|
/// Encode as an MCP `Prompt` object.
pub fn Prompt::to_json(self : Prompt) -> Json {
  let m : Map[String, Json] = { "name": Json::string(self.name) }
  set_string(m, "title", self.title)
  set_string(m, "description", self.description)
  if self.arguments is Some(a) {
    m["arguments"] = to_json_array(a, PromptArgument::to_json)
  }
  icons_json(m, self.icons)
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode an MCP `Prompt` object.
pub fn Prompt::from_json(json : Json) -> Prompt raise McpError {
  let w = "prompt"
  let m = expect_object(json, w)
  {
    name: req_string(m, "name", w),
    title: opt_string(m, "title", w),
    description: opt_string(m, "description", w),
    arguments: opt_map_array(
      opt_array(m, "arguments", w),
      PromptArgument::from_json,
    ),
    icons: opt_icons(m, w),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// One message of a prompt (Effect `McpSchema.PromptMessage`).
#derive(Eq, @debug.Debug)
pub(all) struct PromptMessage {
  role : Role
  content : ContentBlock
}

///|
/// A `user` text prompt message.
pub fn PromptMessage::user_text(text : String) -> PromptMessage {
  { role: User, content: ContentBlock::text(text), }
}

///|
/// An `assistant` text prompt message.
pub fn PromptMessage::assistant_text(text : String) -> PromptMessage {
  { role: Assistant, content: ContentBlock::text(text), }
}

///|
/// Encode as `{ role, content }`.
pub fn PromptMessage::to_json(self : PromptMessage) -> Json {
  Json::object({
    "role": self.role.to_json(),
    "content": self.content.to_json(),
  })
}

///|
/// Decode `{ role, content }`.
pub fn PromptMessage::from_json(json : Json) -> PromptMessage raise McpError {
  let w = "prompt message"
  let m = expect_object(json, w)
  {
    role: Role::from_json(req_field(m, "role", w)),
    content: ContentBlock::from_json(req_field(m, "content", w)),
  }
}

///|
/// The result of `prompts/get` (Effect `McpSchema.GetPromptResult`).
#derive(Eq, @debug.Debug)
pub(all) struct GetPromptResult {
  description : String?
  messages : Array[PromptMessage]
  meta : Json?
}

///|
/// Encode as `{ description?, messages, _meta? }`.
pub fn GetPromptResult::to_json(self : GetPromptResult) -> Json {
  let m : Map[String, Json] = Map([])
  set_string(m, "description", self.description)
  m["messages"] = to_json_array(self.messages, PromptMessage::to_json)
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode `{ description?, messages, _meta? }`.
pub fn GetPromptResult::from_json(
  json : Json,
) -> GetPromptResult raise McpError {
  let w = "get prompt result"
  let m = expect_object(json, w)
  {
    description: opt_string(m, "description", w),
    messages: map_array(req_array(m, "messages", w), PromptMessage::from_json),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// Behavioural hints for a tool (Effect `McpSchema.ToolAnnotations`).
#derive(Eq, @debug.Debug)
pub(all) struct ToolAnnotations {
  title : String?
  read_only_hint : Bool?
  destructive_hint : Bool?
  idempotent_hint : Bool?
  open_world_hint : Bool?
}

///|
/// Build `ToolAnnotations`.
pub fn ToolAnnotations::make(
  title? : String,
  read_only_hint? : Bool,
  destructive_hint? : Bool,
  idempotent_hint? : Bool,
  open_world_hint? : Bool,
) -> ToolAnnotations {
  { title, read_only_hint, destructive_hint, idempotent_hint, open_world_hint, }
}

///|
/// Encode as an MCP `ToolAnnotations` object.
pub fn ToolAnnotations::to_json(self : ToolAnnotations) -> Json {
  let m : Map[String, Json] = Map([])
  set_string(m, "title", self.title)
  set_bool(m, "readOnlyHint", self.read_only_hint)
  set_bool(m, "destructiveHint", self.destructive_hint)
  set_bool(m, "idempotentHint", self.idempotent_hint)
  set_bool(m, "openWorldHint", self.open_world_hint)
  Json::object(m)
}

///|
/// Decode an MCP `ToolAnnotations` object.
pub fn ToolAnnotations::from_json(
  json : Json,
) -> ToolAnnotations raise McpError {
  let w = "tool annotations"
  let m = expect_object(json, w)
  {
    title: opt_string(m, "title", w),
    read_only_hint: opt_bool(m, "readOnlyHint", w),
    destructive_hint: opt_bool(m, "destructiveHint", w),
    idempotent_hint: opt_bool(m, "idempotentHint", w),
    open_world_hint: opt_bool(m, "openWorldHint", w),
  }
}

///|
/// A tool descriptor (Effect `McpSchema.Tool`). `input_schema` must be a
/// JSON Schema object with `"type": "object"`.
#derive(Eq, @debug.Debug)
pub(all) struct Tool {
  name : String
  title : String?
  description : String?
  input_schema : Json
  output_schema : Json?
  annotations : ToolAnnotations?
  icons : Array[Icon]?
  meta : Json?
}

///|
/// Encode as an MCP `Tool` object.
pub fn Tool::to_json(self : Tool) -> Json {
  let m : Map[String, Json] = { "name": Json::string(self.name) }
  set_string(m, "title", self.title)
  set_string(m, "description", self.description)
  m["inputSchema"] = self.input_schema
  set_json(m, "outputSchema", self.output_schema)
  set_json(m, "annotations", self.annotations.map(ToolAnnotations::to_json))
  icons_json(m, self.icons)
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode an MCP `Tool` object.
pub fn Tool::from_json(json : Json) -> Tool raise McpError {
  let w = "tool"
  let m = expect_object(json, w)
  let input_schema = req_field(m, "inputSchema", w)
  guard input_schema is Object(_) else {
    raise decode_error(w, "inputSchema", "an object")
  }
  {
    name: req_string(m, "name", w),
    title: opt_string(m, "title", w),
    description: opt_string(m, "description", w),
    input_schema,
    output_schema: opt_object_json(m, "outputSchema", w),
    annotations: match m.get("annotations") {
      None => None
      Some(a) => Some(ToolAnnotations::from_json(a))
    },
    icons: opt_icons(m, w),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// The result of `tools/call` (Effect `McpSchema.CallToolResult`).
#derive(Eq, @debug.Debug)
pub(all) struct CallToolResult {
  content : Array[ContentBlock]
  structured_content : Json?
  is_error : Bool?
  meta : Json?
}

///|
/// Build a `CallToolResult`.
pub fn CallToolResult::make(
  content : ArrayView[ContentBlock],
  structured_content? : Json,
  is_error? : Bool,
  meta? : Json,
) -> CallToolResult {
  { content: content.to_owned(), structured_content, is_error, meta, }
}

///|
/// Encode as an MCP `CallToolResult` object.
pub fn CallToolResult::to_json(self : CallToolResult) -> Json {
  // Effect's dated CallToolResult schemas put `_meta` first
  let m : Map[String, Json] = Map([])
  set_json(m, "_meta", self.meta)
  m["content"] = to_json_array(self.content, ContentBlock::to_json)
  set_json(m, "structuredContent", self.structured_content)
  set_bool(m, "isError", self.is_error)
  Json::object(m)
}

///|
/// Decode an MCP `CallToolResult` object (`content` defaults to `[]`).
pub fn CallToolResult::from_json(json : Json) -> CallToolResult raise McpError {
  let w = "call tool result"
  let m = expect_object(json, w)
  {
    content: map_array(
      opt_array(m, "content", w).unwrap_or([]),
      ContentBlock::from_json,
    ),
    structured_content: m.get("structuredContent"),
    is_error: opt_bool(m, "isError", w),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// Logging severity, ordered from `Debug` to `Emergency` (RFC 5424, Effect
/// `McpSchema.LoggingLevel`).
#derive(Eq, Compare, @debug.Debug)
pub(all) enum LoggingLevel {
  Debug
  Info
  Notice
  Warning
  Error
  Critical
  Alert
  Emergency
}

///|
/// The wire name (`"debug"` ... `"emergency"`).
pub fn LoggingLevel::to_string(self : LoggingLevel) -> String {
  match self {
    Debug => "debug"
    Info => "info"
    Notice => "notice"
    Warning => "warning"
    Error => "error"
    Critical => "critical"
    Alert => "alert"
    Emergency => "emergency"
  }
}

///|
/// Parse a wire level name.
pub fn LoggingLevel::parse(s : StringView) -> LoggingLevel? {
  match s {
    "debug" => Some(Debug)
    "info" => Some(Info)
    "notice" => Some(Notice)
    "warning" => Some(Warning)
    "error" => Some(Error)
    "critical" => Some(Critical)
    "alert" => Some(Alert)
    "emergency" => Some(Emergency)
    _ => None
  }
}

///|
/// Encode as the wire level name.
pub fn LoggingLevel::to_json(self : LoggingLevel) -> Json {
  Json::string(self.to_string())
}

///|
/// Decode a wire level name.
pub fn LoggingLevel::from_json(json : Json) -> LoggingLevel raise McpError {
  match json {
    String(s) =>
      match LoggingLevel::parse(s) {
        Some(l) => l
        None => raise McpError::invalid_params("Invalid logging level '\{s}'")
      }
    _ => raise McpError::invalid_params("Invalid logging level")
  }
}

///|
/// The target of `completion/complete` (Effect `McpSchema.PromptReference |
/// ResourceTemplateReference`).
#derive(Eq, @debug.Debug)
pub(all) enum CompletionReference {
  PromptReference(name~ : String, title~ : String?)
  ResourceTemplateReference(uri~ : String)
}

///|
/// Encode as `{ type: "ref/prompt", name }` or `{ type: "ref/resource", uri }`.
pub fn CompletionReference::to_json(self : CompletionReference) -> Json {
  match self {
    PromptReference(name~, title~) => {
      let m : Map[String, Json] = {
        "type": Json::string("ref/prompt"),
        "name": Json::string(name),
      }
      set_string(m, "title", title)
      Json::object(m)
    }
    ResourceTemplateReference(uri~) =>
      Json::object({
        "type": Json::string("ref/resource"),
        "uri": Json::string(uri),
      })
  }
}

///|
/// Decode a completion reference.
pub fn CompletionReference::from_json(
  json : Json,
) -> CompletionReference raise McpError {
  let w = "completion reference"
  let m = expect_object(json, w)
  match req_string(m, "type", w) {
    "ref/prompt" =>
      PromptReference(
        name=req_string(m, "name", w),
        title=opt_string(m, "title", w),
      )
    "ref/resource" => ResourceTemplateReference(uri=req_string(m, "uri", w))
    other =>
      raise McpError::invalid_params(
        "Invalid completion reference type '\{other}'",
      )
  }
}

///|
/// The result of `completion/complete` (Effect `McpSchema.CompleteResult`).
#derive(Eq, @debug.Debug)
pub(all) struct CompleteResult {
  values : Array[String]
  total : Int32?
  has_more : Bool?
}

///|
/// Build a `CompleteResult`.
pub fn CompleteResult::make(
  values : ArrayView[String],
  total? : Int32,
  has_more? : Bool,
) -> CompleteResult {
  { values: values.to_owned(), total, has_more, }
}

///|
/// Encode as `{ completion: { values, total?, hasMore? } }`.
pub fn CompleteResult::to_json(self : CompleteResult) -> Json {
  let c : Map[String, Json] = { "values": json_strings(self.values) }
  set_int(c, "total", self.total)
  set_bool(c, "hasMore", self.has_more)
  Json::object({ "completion": Json::object(c) })
}

///|
/// Decode `{ completion: { values, total?, hasMore? } }`.
pub fn CompleteResult::from_json(json : Json) -> CompleteResult raise McpError {
  let w = "complete result"
  let m = expect_object(req_field(expect_object(json, w), "completion", w), w)
  {
    values: req_array(m, "values", w).map(v => as_string(v, "values", w)),
    total: opt_int(m, "total", w),
    has_more: opt_bool(m, "hasMore", w),
  }
}

///|
/// A filesystem root exposed by the client (Effect `McpSchema.Root`).
#derive(Eq, @debug.Debug)
pub(all) struct Root {
  uri : String
  name : String?
  meta : Json?
}

///|
/// Encode as `{ uri, name?, _meta? }`.
pub fn Root::to_json(self : Root) -> Json {
  let m : Map[String, Json] = { "uri": Json::string(self.uri) }
  set_string(m, "name", self.name)
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode `{ uri, name?, _meta? }`.
pub fn Root::from_json(json : Json) -> Root raise McpError {
  let m = expect_object(json, "root")
  {
    uri: req_string(m, "uri", "root"),
    name: opt_string(m, "name", "root"),
    meta: opt_object_json(m, "_meta", "root"),
  }
}

///|
/// A message of a sampling conversation (Effect `McpSchema.SamplingMessage`).
/// One content block encodes as an object, several as an array.
#derive(Eq, @debug.Debug)
pub(all) struct SamplingMessage {
  role : Role
  content : Array[ContentBlock]
  meta : Json?
}

///|
fn content_one_or_many(content : Array[ContentBlock]) -> Json {
  if content.length() == 1 {
    content[0].to_json()
  } else {
    to_json_array(content, ContentBlock::to_json)
  }
}

///|
fn parse_one_or_many(json : Json) -> Array[ContentBlock] raise McpError {
  match json {
    Array(xs) => map_array(xs, ContentBlock::from_json)
    other => [ContentBlock::from_json(other)]
  }
}

///|
/// Encode as `{ role, content, _meta? }`.
pub fn SamplingMessage::to_json(self : SamplingMessage) -> Json {
  let m : Map[String, Json] = {
    "role": self.role.to_json(),
    "content": content_one_or_many(self.content),
  }
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode `{ role, content, _meta? }`.
pub fn SamplingMessage::from_json(
  json : Json,
) -> SamplingMessage raise McpError {
  let w = "sampling message"
  let m = expect_object(json, w)
  {
    role: Role::from_json(req_field(m, "role", w)),
    content: parse_one_or_many(req_field(m, "content", w)),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// Model selection preferences for sampling (Effect `McpSchema.ModelPreferences`).
#derive(Eq, @debug.Debug)
pub(all) struct ModelPreferences {
  hints : Array[String]?
  cost_priority : Double?
  speed_priority : Double?
  intelligence_priority : Double?
}

///|
/// Encode as an MCP `ModelPreferences` object (`hints` as `[{ name }]`).
pub fn ModelPreferences::to_json(self : ModelPreferences) -> Json {
  let m : Map[String, Json] = Map([])
  if self.hints is Some(h) {
    m["hints"] = to_json_array(h, n => Json::object({ "name": Json::string(n) }))
  }
  set_double(m, "costPriority", self.cost_priority)
  set_double(m, "speedPriority", self.speed_priority)
  set_double(m, "intelligencePriority", self.intelligence_priority)
  Json::object(m)
}

///|
/// Decode an MCP `ModelPreferences` object.
pub fn ModelPreferences::from_json(
  json : Json,
) -> ModelPreferences raise McpError {
  let w = "model preferences"
  let m = expect_object(json, w)
  {
    hints: opt_map_array(opt_array(m, "hints", w), h => {
      let hm = expect_object(h, w)
      opt_string(hm, "name", w).unwrap_or("")
    }),
    cost_priority: opt_double(m, "costPriority", w),
    speed_priority: opt_double(m, "speedPriority", w),
    intelligence_priority: opt_double(m, "intelligencePriority", w),
  }
}

///|
/// Parameters of the server-to-client `sampling/createMessage` request
/// (Effect `McpSchema.CreateMessage` payload).
#derive(Eq, @debug.Debug)
pub(all) struct CreateMessageRequest {
  messages : Array[SamplingMessage]
  model_preferences : ModelPreferences?
  system_prompt : String?
  include_context : String?
  temperature : Double?
  max_tokens : Int32
  stop_sequences : Array[String]?
  metadata : Json?
  tools : Array[Tool]?
  tool_choice : Json?
}

///|
/// Build a `CreateMessageRequest`.
pub fn CreateMessageRequest::make(
  messages : ArrayView[SamplingMessage],
  max_tokens : Int32,
  model_preferences? : ModelPreferences,
  system_prompt? : String,
  include_context? : String,
  temperature? : Double,
  stop_sequences? : ArrayView[String],
  metadata? : Json,
  tools? : ArrayView[Tool],
  tool_choice? : Json,
) -> CreateMessageRequest {
  {
    messages: messages.to_owned(),
    model_preferences,
    system_prompt,
    include_context,
    temperature,
    max_tokens,
    stop_sequences: stop_sequences.map(s => s.to_owned()),
    metadata,
    tools: tools.map(t => t.to_owned()),
    tool_choice,
  }
}

///|
/// Encode as `sampling/createMessage` params.
pub fn CreateMessageRequest::to_json(self : CreateMessageRequest) -> Json {
  let m : Map[String, Json] = {
    "messages": to_json_array(self.messages, SamplingMessage::to_json),
  }
  set_json(m, "modelPreferences", self.model_preferences.map(p => p.to_json()))
  set_string(m, "systemPrompt", self.system_prompt)
  set_string(m, "includeContext", self.include_context)
  set_double(m, "temperature", self.temperature)
  m["maxTokens"] = json_int(self.max_tokens)
  if self.stop_sequences is Some(s) {
    m["stopSequences"] = json_strings(s)
  }
  set_json(m, "metadata", self.metadata)
  if self.tools is Some(t) {
    m["tools"] = to_json_array(t, Tool::to_json)
  }
  set_json(m, "toolChoice", self.tool_choice)
  Json::object(m)
}

///|
/// Decode `sampling/createMessage` params.
pub fn CreateMessageRequest::from_json(
  json : Json,
) -> CreateMessageRequest raise McpError {
  let w = "create message request"
  let m = expect_object(json, w)
  {
    messages: map_array(req_array(m, "messages", w), SamplingMessage::from_json),
    model_preferences: match m.get("modelPreferences") {
      None => None
      Some(p) => Some(ModelPreferences::from_json(p))
    },
    system_prompt: opt_string(m, "systemPrompt", w),
    include_context: opt_string(m, "includeContext", w),
    temperature: opt_double(m, "temperature", w),
    max_tokens: req_int(m, "maxTokens", w),
    stop_sequences: opt_string_array(m, "stopSequences", w),
    metadata: opt_object_json(m, "metadata", w),
    tools: opt_map_array(opt_array(m, "tools", w), Tool::from_json),
    tool_choice: opt_object_json(m, "toolChoice", w),
  }
}

///|
/// The client's answer to `sampling/createMessage` (Effect
/// `McpSchema.CreateMessageResult`).
#derive(Eq, @debug.Debug)
pub(all) struct CreateMessageResult {
  role : Role
  content : Array[ContentBlock]
  model : String
  stop_reason : String?
  meta : Json?
}

///|
/// Encode as `{ role, content, model, stopReason?, _meta? }`.
pub fn CreateMessageResult::to_json(self : CreateMessageResult) -> Json {
  let m : Map[String, Json] = {
    "role": self.role.to_json(),
    "content": content_one_or_many(self.content),
    "model": Json::string(self.model),
  }
  set_string(m, "stopReason", self.stop_reason)
  set_json(m, "_meta", self.meta)
  Json::object(m)
}

///|
/// Decode `{ role, content, model, stopReason?, _meta? }`.
pub fn CreateMessageResult::from_json(
  json : Json,
) -> CreateMessageResult raise McpError {
  let w = "create message result"
  let m = expect_object(json, w)
  {
    role: Role::from_json(req_field(m, "role", w)),
    content: parse_one_or_many(req_field(m, "content", w)),
    model: req_string(m, "model", w),
    stop_reason: opt_string(m, "stopReason", w),
    meta: opt_object_json(m, "_meta", w),
  }
}

///|
/// Parameters of the server-to-client `elicitation/create` request
/// (Effect `McpSchema.ElicitRequest`): a form with a flat JSON Schema, or an
/// out-of-band URL.
#derive(Eq, @debug.Debug)
pub(all) enum ElicitRequest {
  FormElicitation(message~ : String, requested_schema~ : Json)
  UrlElicitation(message~ : String, url~ : String, elicitation_id~ : String)
}

///|
/// Encode as `elicitation/create` params.
pub fn ElicitRequest::to_json(self : ElicitRequest) -> Json {
  match self {
    FormElicitation(message~, requested_schema~) =>
      Json::object({
        "mode": Json::string("form"),
        "message": Json::string(message),
        "requestedSchema": requested_schema,
      })
    UrlElicitation(message~, url~, elicitation_id~) =>
      Json::object({
        "mode": Json::string("url"),
        "message": Json::string(message),
        "elicitationId": Json::string(elicitation_id),
        "url": Json::string(url),
      })
  }
}

///|
/// Decode `elicitation/create` params (a missing `mode` means `form`).
pub fn ElicitRequest::from_json(json : Json) -> ElicitRequest raise McpError {
  let w = "elicit request"
  let m = expect_object(json, w)
  match opt_string(m, "mode", w).unwrap_or("form") {
    "form" =>
      FormElicitation(
        message=req_string(m, "message", w),
        requested_schema=req_field(m, "requestedSchema", w),
      )
    "url" =>
      UrlElicitation(
        message=req_string(m, "message", w),
        url=req_string(m, "url", w),
        elicitation_id=req_string(m, "elicitationId", w),
      )
    other =>
      raise McpError::invalid_params("Invalid elicitation mode '\{other}'")
  }
}

///|
/// The client's answer to `elicitation/create` (Effect `McpSchema.ElicitResult`).
#derive(Eq, @debug.Debug)
pub(all) enum ElicitResult {
  ElicitAccept(Json?)
  ElicitDecline
  ElicitCancel
}

///|
/// Encode as `{ action, content? }`.
pub fn ElicitResult::to_json(self : ElicitResult) -> Json {
  match self {
    ElicitAccept(content) => {
      let m : Map[String, Json] = { "action": Json::string("accept") }
      set_json(m, "content", content)
      Json::object(m)
    }
    ElicitDecline => Json::object({ "action": Json::string("decline") })
    ElicitCancel => Json::object({ "action": Json::string("cancel") })
  }
}

///|
/// Decode `{ action, content? }`.
pub fn ElicitResult::from_json(json : Json) -> ElicitResult raise McpError {
  let w = "elicit result"
  let m = expect_object(json, w)
  match req_string(m, "action", w) {
    "accept" => ElicitAccept(opt_object_json(m, "content", w))
    "decline" => ElicitDecline
    "cancel" => ElicitCancel
    other =>
      raise McpError::invalid_params("Invalid elicitation action '\{other}'")
  }
}
