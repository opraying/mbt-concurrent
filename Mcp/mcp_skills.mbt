/// - **Overlay**: sum-view — MCP Skills extension SEP-2640 (Effect `McpServer.registerSkill` / `skill`).

///|
/// Extension id declared in `capabilities.extensions` once any skill is
/// registered (Effect `io.modelcontextprotocol/skills`).
pub const SKILLS_EXTENSION_ID : String = "io.modelcontextprotocol/skills"

///|
let directory_mime_type : String = "inode/directory"

///|
let max_files_per_skill : Int32 = 512

///|
let max_bytes_per_skill : Int32 = 16 * 1024 * 1024

///|
/// A file of a static skill, `SKILL.md` included, with its path relative to
/// the skill root (Effect `McpServer` skill `files` entry).
pub(all) struct SkillFile {
  path : String
  content : Bytes
  mime_type : String?
}

///|
/// A UTF-8 text skill file.
pub fn SkillFile::text(
  path : String,
  text : String,
  mime_type? : String,
) -> SkillFile {
  { path, content: @utf8.encode(text), mime_type, }
}

///|
/// A binary skill file.
pub fn SkillFile::bytes(
  path : String,
  content : Bytes,
  mime_type? : String,
) -> SkillFile {
  { path, content, mime_type, }
}

///|
pub(all) struct SkillResource {
  uri : String
  digest : String
  size : Int32
}

///|
pub fn SkillResource::to_json(self : SkillResource) -> Json {
  Json::object({
    "uri": Json::string(self.uri),
    "digest": Json::string(self.digest),
    "size": Json::number(self.size.to_double()),
  })
}

///|
pub(all) struct SkillDirectoryChild {
  uri : String
  name : String
  mime_type : String
  size : Int32?
  description : String?
}

///|
fn SkillDirectoryChild::to_json(self : SkillDirectoryChild) -> Json {
  let m : Map[String, Json] = {
    "uri": Json::string(self.uri),
    "name": Json::string(self.name),
    "mimeType": Json::string(self.mime_type),
  }
  if self.size is Some(n) {
    m["size"] = Json::number(n.to_double())
  }
  set_string(m, "description", self.description)
  Json::object(m)
}

///|
pub(all) struct Skill {
  uri : String
  frontmatter : Json
  resources : Array[SkillResource]
}

///|
pub fn Skill::to_json(self : Skill) -> Json {
  Json::object({
    "uri": Json::string(self.uri),
    "frontmatter": self.frontmatter,
    "resources": Json::array(self.resources.map(r => r.to_json())),
  })
}

///|
priv struct ServedSkillFile {
  resource : SkillDirectoryChild
  content : Bytes
  text : String?
}

///|
priv struct StaticSkill {
  entry : Skill
  files : Array[ServedSkillFile]
  directories : Map[String, Array[SkillDirectoryChild]]
}

///|
priv struct SkillRecord {
  skill : StaticSkill
  middleware : Array[McpMiddleware]
}

///|
fn is_safe_relative_path(path : String) -> Bool {
  if path == "" || path.contains("\\") {
    return false
  }
  for segment in path.split("/") {
    if segment == "" || segment == "." || segment == ".." {
      return false
    }
  }
  true
}

///|

///|
fn str_index_of(s : String, needle : String) -> Int32? {
  let n = s.length()
  let m = needle.length()
  if m == 0 {
    return Some(0)
  }
  for i = 0; i + m <= n; i = i + 1 {
    if s.unsafe_substring(start=i, end=i + m) == needle {
      return Some(i)
    }
  }
  None
}

///|
fn str_slice(s : String, start : Int32, end : Int32) -> String {
  s.unsafe_substring(start~, end~)
}

///|
fn split_path(s : String) -> Array[String] {
  s.split("/").map(p => p.to_owned()).to_array()
}

///|
fn is_skill_name(name : String) -> Bool {
  if name.length() == 0 || name.length() > 64 {
    return false
  }
  let chars : Array[Char] = []
  for c in name {
    chars.push(c)
  }
  let n = chars.length()
  let mut i = 0
  while i < n {
    let c = chars[i]
    let ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
    if !ok {
      return false
    }
    i = i + 1
    if i < n && chars[i] == '-' {
      i = i + 1
      if i >= n {
        return false
      }
    }
  }
  true
}

///|
fn skill_root(uri : String) -> String {
  str_slice(uri, 0, uri.length() - "/SKILL.md".length())
}

///|
fn mime_type_for_skill_path(path : String, declared : String?) -> String {
  if declared is Some(m) {
    return m
  }
  if path.has_suffix(".ts") || path.has_suffix(".TS") {
    return "text/x-typescript"
  }
  @Http.Mime::get_type(path).unwrap_or("application/octet-stream")
}

///|
fn is_textual_mime(mime : String) -> Bool {
  mime.has_prefix("text/") ||
  mime == "application/json" ||
  mime == "application/yaml" ||
  mime == "image/svg+xml"
}

///|
fn decode_skill_text(mime : String, content : Bytes) -> String? {
  guard is_textual_mime(mime) else { return None }
  Some(@utf8.decode(content, ignore_bom=true)) catch {
    _ => None
  }
}

///|
fn parse_frontmatter(markdown : String) -> Json? {
  let mut text = markdown
  if text.has_prefix("\u{FEFF}") {
    text = str_slice(text, 1, text.length())
  }
  guard text.has_prefix("---") else { return None }
  let rest = str_slice(text, 3, text.length())
  // Opening marker must be followed by a newline (CRLF or LF).
  let body = if rest.has_prefix("\r\n") {
    str_slice(rest, 2, rest.length())
  } else if rest.has_prefix("\n") {
    str_slice(rest, 1, rest.length())
  } else {
    return None
  }
  // Closing: \n--- or \r\n---, optional trailing spaces, then EOL or end.
  let mut close = -1
  let mut i = 0
  let n = body.length()
  while i < n {
    if i + 3 <= n && str_slice(body, i, i + 3) == "---" {
      let at_line = i == 0 ||
        str_slice(body, i - 1, i) == "\n" ||
        (i >= 2 && str_slice(body, i - 2, i) == "\r\n")
      if at_line {
        close = i
        break
      }
    }
    i = i + 1
  }
  guard close >= 0 else { return None }
  let block = str_slice(body, 0, close)
  // drop a trailing CR from the last line of the block
  let yaml = if block.has_suffix("\r") {
    str_slice(block, 0, block.length() - 1)
  } else {
    block
  }
  let parsed = @Encoding.Yaml::parse(yaml) catch { _ => return None }
  guard parsed is Object(_) else { return None }
  // Keep only what JSON carries (Effect: `.inf` / `.nan` become `null`).
  Some(@json.parse(parsed.stringify())) catch {
    _ => None
  }
}

///|
fn frontmatter_string(front : Json, key : String) -> String? {
  guard front is Object(m) else { return None }
  match m.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn validate_frontmatter(front : Json, expected_name : String) -> String? {
  guard front is Object(_) else {
    return Some("SKILL.md must begin with YAML frontmatter holding a mapping")
  }
  let name = frontmatter_string(front, "name")
  guard name is Some(n) else {
    return Some(
      "the frontmatter is not valid Agent Skills frontmatter: name is required",
    )
  }
  if n != expected_name {
    return Some("the frontmatter name \"\{n}\" must equal \"\{expected_name}\"")
  }
  if !is_skill_name(n) {
    return Some(
      "the frontmatter name must equal \"\{expected_name}\" and follow the Agent Skills naming rules",
    )
  }
  match frontmatter_string(front, "description") {
    Some(d) if d.length() >= 1 && d.length() <= 1024 => ()
    _ =>
      return Some(
        "the frontmatter description must be a string of 1 to 1024 characters",
      )
  }
  if front is Object(m) && m.get("compatibility") is Some(String(c)) {
    if c.length() < 1 || c.length() > 500 {
      return Some(
        "the frontmatter is not valid Agent Skills frontmatter: compatibility must be 1 to 500 characters",
      )
    }
  }
  None
}

///|
fn skill_fail(
  uri : String,
  reason : String,
) -> @Concurrent.IllegalArgumentError {
  @Concurrent.IllegalArgumentError::make("Skill \{uri}: \{reason}")
}

///|
fn make_static_skill(
  uri : String,
  files : ArrayView[SkillFile],
) -> StaticSkill raise McpIllegalArgumentError {
  let scheme_end = str_index_of(uri, "://")
  guard scheme_end is Some(se) && se > 0 && uri.has_suffix("/SKILL.md") else {
    raise McpIllegalArgumentError(
      skill_fail(
        uri, "the URI must have the form <scheme>://<skill-path>/SKILL.md",
      ),
    )
  }
  let scheme = str_slice(uri, 0, scheme_end.unwrap() + 3)
  let skill_path = str_slice(
    uri,
    scheme.length(),
    uri.length() - "/SKILL.md".length(),
  )
  guard is_safe_relative_path(skill_path) else {
    raise McpIllegalArgumentError(
      skill_fail(uri, "the skill path must have no empty, '.' or '..' segment"),
    )
  }
  let segs = split_path(skill_path)
  let name = segs[segs.length() - 1]
  if files.length() > max_files_per_skill {
    raise McpIllegalArgumentError(
      skill_fail(
        uri,
        "it has \{files.length()} files; the limit is \{max_files_per_skill}",
      ),
    )
  }
  let mut total = 0
  for f in files {
    total = total + f.content.length()
  }
  if total > max_bytes_per_skill {
    raise McpIllegalArgumentError(
      skill_fail(
        uri,
        "it has \{total} bytes; the limit is \{max_bytes_per_skill}",
      ),
    )
  }
  let paths : Map[String, Bool] = Map([])
  let mut skill_md : SkillFile? = None
  for f in files {
    if !is_safe_relative_path(f.path) {
      raise McpIllegalArgumentError(
        skill_fail(uri, "the file path \"\{f.path}\" escapes the skill"),
      )
    }
    if paths.contains(f.path) {
      raise McpIllegalArgumentError(
        skill_fail(uri, "the file \"\{f.path}\" is given twice"),
      )
    }
    paths[f.path] = true
    if f.path == "SKILL.md" {
      skill_md = Some(f)
    }
  }
  guard skill_md is Some(md) else {
    raise McpIllegalArgumentError(skill_fail(uri, "SKILL.md is missing"))
  }
  let markdown = decode_skill_text("text/markdown", md.content).unwrap_or("")
  guard parse_frontmatter(markdown) is Some(front) else {
    raise McpIllegalArgumentError(
      skill_fail(
        uri, "SKILL.md must begin with YAML frontmatter holding a mapping",
      ),
    )
  }
  if validate_frontmatter(front, name) is Some(reason) {
    raise McpIllegalArgumentError(skill_fail(uri, reason))
  }
  let description = frontmatter_string(front, "description").unwrap()
  let digest = @Crypto.Digest::make()
  let sorted = files.to_owned()
  sorted.sort_by(fn(a, b) { a.path.compare(b.path) })
  let resources : Array[SkillResource] = []
  let served : Array[ServedSkillFile] = []
  let children : Map[String, Map[String, SkillDirectoryChild]] = Map([])
  for file in sorted {
    let file_uri = "\{scheme}\{skill_path}/\{file.path}"
    let file_digest = "sha256:\{digest.digest_hex(@Crypto.Sha256, file.content)}"
    let mime = mime_type_for_skill_path(file.path, file.mime_type)
    let size = file.content.length()
    let resource : SkillDirectoryChild = if file.path == "SKILL.md" {
      {
        uri: file_uri,
        name,
        mime_type: mime,
        size: Some(size),
        description: Some(description),
      }
    } else {
      let parts = split_path(file.path)
      {
        uri: file_uri,
        name: parts[parts.length() - 1],
        mime_type: mime,
        size: Some(size),
        description: None,
      }
    }
    served.push({
      resource,
      content: file.content,
      text: decode_skill_text(mime, file.content),
    })
    resources.push({ uri: file_uri, digest: file_digest, size, })
    let segments = split_path("\{skill_path}/\{file.path}")
    for depth = 1; depth < segments.length(); depth = depth + 1 {
      let directory = "\{scheme}\{segments[:depth].join("/")}"
      let child : SkillDirectoryChild = if depth == segments.length() - 1 {
        resource
      } else {
        {
          uri: "\{scheme}\{segments[:depth + 1].join("/")}",
          name: segments[depth],
          mime_type: directory_mime_type,
          size: None,
          description: None,
        }
      }
      let siblings = match children.get(directory) {
        Some(s) => s
        None => {
          let s : Map[String, SkillDirectoryChild] = Map([])
          children[directory] = s
          s
        }
      }
      siblings[child.uri] = child
    }
  }
  let directories : Map[String, Array[SkillDirectoryChild]] = Map([])
  for directory, siblings in children {
    directories[directory] = siblings.values().to_array()
  }
  {
    entry: { uri, frontmatter: front, resources, },
    files: served,
    directories,
  }
}

///|
fn skills_overlap(a : String, b : String) -> Bool {
  let ra = skill_root(a)
  let rb = skill_root(b)
  ra == rb || ra.has_prefix(rb + "/") || rb.has_prefix(ra + "/")
}

///|
/// Register an Agent Skill under the MCP Skills extension (Effect
/// `McpServer.registerSkill`). Each file is registered as a resource, and the
/// skill is listed by `skills/list` and `skills/get`. Fails with
/// `IllegalArgumentError` when the skill breaks the extension's rules.
pub fn McpServer::register_skill(
  self : McpServer,
  uri : String,
  files : ArrayView[SkillFile],
  middleware? : ArrayView[McpMiddleware],
) -> Unit raise McpIllegalArgumentError {
  let skill = make_static_skill(uri, files)
  for existing in self.skills {
    if skills_overlap(existing.skill.entry.uri, uri) {
      raise McpIllegalArgumentError(
        skill_fail(
          uri, "its directory contains or lies inside another skill's directory",
        ),
      )
    }
  }
  for f in skill.files {
    if self.resources.contains(f.resource.uri) {
      raise McpIllegalArgumentError(
        skill_fail(
          uri,
          "the file \{f.resource.uri} is already registered as a resource",
        ),
      )
    }
  }
  let mw = match middleware {
    Some(m) => m.to_owned()
    None => []
  }
  for f in skill.files {
    let uri = f.resource.uri
    let mime = f.resource.mime_type
    let text = f.text
    let bytes = f.content
    let desc = Resource::make(
      uri,
      f.resource.name,
      description?=f.resource.description,
      mime_type=mime,
      size?=f.resource.size.map(n => n.to_int64()),
    )
    self.resources[uri] = {
      descriptor: desc,
      content: fn(_ctx) {
        match text {
          Some(t) => ResourceText(t)
          None => ResourceBytes(bytes)
        }
      },
      middleware: mw,
    }
  }
  self.skills.push({ skill, middleware: mw, })
  self.notify(ResourceListChanged)
}

///|
fn skills_experimental() -> Json {
  Json::object(
    Map::from_array([
      (
        SKILLS_EXTENSION_ID,
        Json::object(Map::from_array([("directoryRead", Json::boolean(true))])),
      ),
    ]),
  )
}
