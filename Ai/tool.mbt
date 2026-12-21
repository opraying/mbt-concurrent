/// - **Overlay**: higher-order — Effect-v4 `Tool` definitions, annotations, JSON Schema export, and secure JSON parse.

///|
/// Where a tool runs (Effect `Tool.execution`). `"client"` means the
/// application executes the tool; `"provider"` means the model provider does.
#derive(Eq, @debug.Debug)
pub(all) enum ToolExecution {
  Client
  Server
}

///|
/// Effect literal of this execution mode.
pub fn ToolExecution::to_string(self : ToolExecution) -> String {
  match self {
    Client => "client"
    Server => "server"
  }
}

///|
/// How a tool failure is reported (Effect `Tool.failureMode`).
#derive(Eq, @debug.Debug)
pub(all) enum FailureMode {
  Error
  Result
}

///|
/// Effect literal of this failure mode.
pub fn FailureMode::to_string(self : FailureMode) -> String {
  match self {
    Error => "error"
    Result => "result"
  }
}

///|
/// Annotations a host may attach to a tool (Effect `Tool` Title / Meta /
/// Readonly / Destructive / Idempotent / OpenWorld / Strict).
#derive(Eq, @debug.Debug)
pub(all) struct ToolAnnotations {
  title : String?
  meta : Map[String, Json]
  readonly_ : Bool
  destructive : Bool
  idempotent : Bool
  open_world : Bool
  strict : Bool?
}

///|
/// Default annotations (Readonly=false, Destructive=true, Idempotent=false,
/// OpenWorld=true, Strict=undefined).
pub fn ToolAnnotations::default() -> ToolAnnotations {
  {
    title: None,
    meta: Map([]),
    readonly_: false,
    destructive: true,
    idempotent: false,
    open_world: true,
    strict: None,
  }
}

///|
/// Builds tool annotations.
pub fn ToolAnnotations::make(
  title? : String,
  meta~ : Map[String, Json] = Map([]),
  readonly_~ : Bool = false,
  destructive~ : Bool = true,
  idempotent~ : Bool = false,
  open_world~ : Bool = true,
  strict? : Bool,
) -> ToolAnnotations {
  { title, meta, readonly_, destructive, idempotent, open_world, strict, }
}

///|
/// Kind of a tool definition.
#derive(Eq, @debug.Debug)
pub(all) enum ToolKind {
  UserDefined
  ProviderDefined(
    id~ : String,
    provider_name~ : String,
    requires_handler~ : Bool,
    args~ : Json,
  )
  Dynamic(json_schema~ : Json?)
}

///|
/// A tool the model may call (Effect `Tool` / `Tool.dynamic` /
/// `Tool.providerDefined`).
#derive(Eq, @debug.Debug)
pub(all) struct Tool {
  name : String
  description : String?
  json_schema : Json
  execution : ToolExecution
  failure_mode : FailureMode
  annotations : ToolAnnotations
  kind : ToolKind
}

///|
/// An empty JSON Schema object (`additionalProperties` rejected), used when a
/// tool has no parameters (Effect `Tool.EmptyParams`).
pub fn empty_params_schema() -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object(Map([])),
    "additionalProperties": Json::boolean(false),
  })
}

///|
/// Create a user-defined tool (Effect `Tool.make`).
pub fn Tool::make(
  name : String,
  description? : String,
  json_schema~ : Json = empty_params_schema(),
  execution~ : ToolExecution = Server,
  failure_mode~ : FailureMode = Error,
  annotations~ : ToolAnnotations = ToolAnnotations::default(),
) -> Tool {
  {
    name,
    description,
    json_schema,
    execution,
    failure_mode,
    annotations,
    kind: UserDefined,
  }
}

///|
/// Create a dynamic tool whose parameters are a raw JSON Schema
/// (Effect `Tool.dynamic`).
pub fn Tool::dynamic(
  name : String,
  description? : String,
  json_schema? : Json,
  execution~ : ToolExecution = Server,
  failure_mode~ : FailureMode = Error,
  annotations~ : ToolAnnotations = ToolAnnotations::default(),
) -> Tool {
  {
    name,
    description,
    json_schema: json_schema.unwrap_or(empty_params_schema()),
    execution,
    failure_mode,
    annotations,
    kind: Dynamic(json_schema~),
  }
}

///|
/// Create a provider-defined tool (Effect `Tool.providerDefined`).
pub fn Tool::provider_defined(
  id~ : String,
  name~ : String,
  provider_name~ : String,
  description? : String,
  json_schema~ : Json = empty_params_schema(),
  requires_handler~ : Bool = false,
  args~ : Json = Json::null(),
  failure_mode~ : FailureMode = Error,
  annotations~ : ToolAnnotations = ToolAnnotations::default(),
) -> Tool {
  {
    name,
    description,
    json_schema,
    execution: Server,
    failure_mode,
    annotations,
    kind: ProviderDefined(id~, provider_name~, requires_handler~, args~),
  }
}

///|
/// Whether this is a user-defined (non-provider, non-dynamic) tool
/// (Effect `Tool.isUserDefined` at the type level).
pub fn Tool::is_user_defined(self : Tool) -> Bool {
  match self.kind {
    UserDefined => true
    _ => false
  }
}

///|
/// Whether this is a provider-defined tool (Effect `Tool.isProviderDefined`).
pub fn Tool::is_provider_defined(self : Tool) -> Bool {
  match self.kind {
    ProviderDefined(..) => true
    _ => false
  }
}

///|
/// Whether this is a dynamic tool (Effect `Tool.isDynamic`).
pub fn Tool::is_dynamic(self : Tool) -> Bool {
  match self.kind {
    Dynamic(..) => true
    _ => false
  }
}

///|
/// Whether the application (not the provider) executes this tool
/// (Effect `Tool.isClientExecuted`).
pub fn Tool::is_client_executed(self : Tool) -> Bool {
  self.execution is Client
}

///|
/// Description of this tool, if set (Effect `Tool.getDescription`).
pub fn Tool::get_description(self : Tool) -> String? {
  self.description
}

///|
/// JSON Schema of this tool's parameters (Effect `Tool.getJsonSchema`).
/// For a dynamic tool the stored schema is returned as-is; otherwise the
/// schema passed to `make` is used. Definitions, if present on a Schema
/// document, should already have been inlined into `json_schema`.
pub fn Tool::get_json_schema(self : Tool) -> Json {
  match self.kind {
    Dynamic(json_schema=Some(schema)) => schema
    _ => self.json_schema
  }
}

///|
/// Export a `@Schema.Schema` as a Draft 2020-12 JSON Schema document, inlining
/// `$defs` when definitions are present (Effect `Tool.getJsonSchemaFromSchema`).
pub fn[A] get_json_schema_from_schema(schema : @Schema.Schema[A]) -> Json {
  let document = schema.to_json_schema_document()
  if document.definitions.is_empty() {
    document.schema
  } else {
    match document.schema {
      Object(m) => {
        let copy : Map[String, Json] = Map([])
        for kv in m {
          copy[kv.0] = kv.1
        }
        copy["$defs"] = Json::object(document.definitions)
        Json::object(copy)
      }
      other => other
    }
  }
}

///|
/// Strict-mode annotation, if set (Effect `Tool.getStrictMode`).
pub fn Tool::get_strict_mode(self : Tool) -> Bool? {
  self.annotations.strict
}

///|
/// Title annotation, if set (Effect `Tool.Title`).
pub fn Tool::title(self : Tool) -> String? {
  self.annotations.title
}

///|
/// Maps custom names of provider-defined tools to provider names and back
/// (Effect `Tool.NameMapper`).
pub(all) struct NameMapper {
  custom_to_provider : Map[String, String]
  provider_to_custom : Map[String, String]
}

///|
/// Build a mapper from a list of tools.
pub fn NameMapper::new(tools : ArrayView[Tool]) -> NameMapper {
  let custom_to_provider : Map[String, String] = Map([])
  let provider_to_custom : Map[String, String] = Map([])
  for tool in tools {
    match tool.kind {
      ProviderDefined(provider_name~, ..) => {
        custom_to_provider[tool.name] = provider_name
        provider_to_custom[provider_name] = tool.name
      }
      _ => ()
    }
  }
  { custom_to_provider, provider_to_custom, }
}

///|
/// Custom names known to this mapper.
pub fn NameMapper::custom_names(self : NameMapper) -> Array[String] {
  let names : Array[String] = []
  for kv in self.custom_to_provider {
    names.push(kv.0)
  }
  names
}

///|
/// Provider names known to this mapper.
pub fn NameMapper::provider_names(self : NameMapper) -> Array[String] {
  let names : Array[String] = []
  for kv in self.provider_to_custom {
    names.push(kv.0)
  }
  names
}

///|
/// Look up the custom name for a provider name, or return the input.
pub fn NameMapper::get_custom_name(
  self : NameMapper,
  provider_name : String,
) -> String {
  self.provider_to_custom.get(provider_name).unwrap_or(provider_name)
}

///|
/// Look up the provider name for a custom name, or return the input.
pub fn NameMapper::get_provider_name(
  self : NameMapper,
  custom_name : String,
) -> String {
  self.custom_to_provider.get(custom_name).unwrap_or(custom_name)
}

///|
/// Execution-denied or execution-interrupted tool failure (Effect
/// `Tool.ExecutionFailure`).
#derive(Eq, @debug.Debug)
pub(all) enum ExecutionFailure {
  ExecutionDenied(reason~ : String)
  ExecutionInterrupted(reason~ : String)
}

///|
/// Effect `type` tag of this execution failure.
pub fn ExecutionFailure::failure_type(self : ExecutionFailure) -> String {
  match self {
    ExecutionDenied(..) => "execution-denied"
    ExecutionInterrupted(..) => "execution-interrupted"
  }
}

///|
/// JSON encoding of an execution failure.
pub fn ExecutionFailure::to_json(self : ExecutionFailure) -> Json {
  let reason = match self {
    ExecutionDenied(reason~) | ExecutionInterrupted(reason~) => reason
  }
  Json::object({
    "type": Json::string(self.failure_type()),
    "reason": Json::string(reason),
  })
}

///|
fn has_own_key(obj : Map[String, Json], key : String) -> Bool {
  obj.contains(key)
}

///|
fn collect_objects(root : Json) -> Array[Map[String, Json]] {
  let out : Array[Map[String, Json]] = []
  let stack : Array[Json] = [root]
  while !stack.is_empty() {
    let cur = stack[stack.length() - 1]
    ignore(stack.pop())
    match cur {
      Object(m) => {
        out.push(m)
        for kv in m {
          stack.push(kv.1)
        }
      }
      Array(arr) =>
        for v in arr {
          stack.push(v)
        }
      _ => ()
    }
  }
  out
}

///|
/// Parse JSON while rejecting `__proto__` and constructor-prototype pollution
/// (Effect `Tool.unsafeSecureJsonParse`, adapted from secure-json-parse).
pub fn unsafe_secure_json_parse(text : String) -> Result[Json, String] {
  let parsed = @json.parse(text) catch { e => return Err(e.to_string()) }
  match parsed {
    Object(_) | Array(_) => {
      let suspect = text.contains("\"__proto__\"") ||
        text.contains("\"constructor\"") ||
        text.contains("\\u")
      if !suspect {
        return Ok(parsed)
      }
      for obj in collect_objects(parsed) {
        if has_own_key(obj, "__proto__") {
          return Err("Object contains forbidden prototype property")
        }
        match obj.get("constructor") {
          Some(Object(ctor)) =>
            if has_own_key(ctor, "prototype") {
              return Err("Object contains forbidden prototype property")
            }
          _ => ()
        }
      }
      Ok(parsed)
    }
    other => Ok(other)
  }
}
