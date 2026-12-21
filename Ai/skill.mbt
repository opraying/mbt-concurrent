/// - **Overlay**: sum-view — Agent Skill (`SKILL.md`) bundles as in Effect `ai/Skill`.

///|
let skill_name_pattern : String = "^[a-z0-9]+(?:-[a-z0-9]+)*$"

///|
/// YAML frontmatter of a Skill (Effect `Skill.Frontmatter`).
#derive(Eq, @debug.Debug)
pub(all) struct SkillFrontmatter {
  name : String
  description : String
  license : String?
  compatibility : String?
  metadata : Map[String, String]?
  allowed_tools : String?
  rest : Map[String, Json]
}

///|
/// Builds frontmatter after checking the Agent Skills name and length rules.
pub fn SkillFrontmatter::make(
  name~ : String,
  description~ : String,
  license? : String,
  compatibility? : String,
  metadata? : Map[String, String],
  allowed_tools? : String,
  rest~ : Map[String, Json] = Map([]),
) -> SkillFrontmatter raise AiIllegalArgumentError {
  match validate_frontmatter(name, description, compatibility) {
    Some(msg) => raise ai_illegal(msg)
    None =>
      {
        name,
        description,
        license,
        compatibility,
        metadata,
        allowed_tools,
        rest,
      }
  }
}

///|
fn is_skill_name(name : String) -> Bool {
  if name.length() == 0 || name.length() > 64 {
    return false
  }
  let mut i = 0
  let mut prev_hyphen = true
  while i < name.length() {
    let c = name.get_char(i).unwrap()
    let is_alnum = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
    if is_alnum {
      prev_hyphen = false
    } else if c == '-' {
      if prev_hyphen {
        return false
      }
      prev_hyphen = true
    } else {
      return false
    }
    i = i + 1
  }
  !prev_hyphen
}

///|
fn validate_frontmatter(
  name : String,
  description : String,
  compatibility : String?,
) -> String? {
  if !is_skill_name(name) {
    return Some(
      "Skill frontmatter name must be 1 to 64 lowercase letters, digits and hyphens, without a leading, trailing or consecutive hyphen",
    )
  }
  if description.length() == 0 || description.length() > 1024 {
    return Some("Skill frontmatter description must be 1 to 1024 characters")
  }
  match compatibility {
    Some(c) =>
      if c.length() == 0 || c.length() > 500 {
        return Some(
          "Skill frontmatter compatibility must be 1 to 500 characters",
        )
      }
    None => ()
  }
  ignore(skill_name_pattern)
  None
}

///|
/// A supporting skill file: text or binary bytes (Effect skill `files` entry).
#derive(Eq, @debug.Debug)
pub(all) enum SkillFileContent {
  Text(String)
  Binary(Bytes)
}

///|
fn is_safe_skill_file_path(path : String) -> Bool {
  if path == "" || path == "SKILL.md" || path.contains("\\") {
    return false
  }
  if path.length() >= 2 {
    let c0 = path.get_char(0).unwrap()
    let c1 = path.get_char(1).unwrap()
    if ((c0 >= 'A' && c0 <= 'Z') || (c0 >= 'a' && c0 <= 'z')) && c1 == ':' {
      return false
    }
  }
  let segments = path.split("/")
  for segment in segments {
    let s = segment.to_owned()
    if s == "" || s == "." || s == ".." {
      return false
    }
  }
  true
}

///|
/// An Agent Skill bundle (Effect `Skill`).
#derive(Eq, @debug.Debug)
pub(all) struct Skill {
  frontmatter : SkillFrontmatter
  instructions : String
  files : Map[String, SkillFileContent]
}

///|
/// Construct a skill from validated frontmatter (Effect `Skill.make`).
pub fn Skill::make(
  frontmatter~ : SkillFrontmatter,
  instructions~ : String,
  files~ : Map[String, SkillFileContent] = Map([]),
) -> Skill raise AiIllegalArgumentError {
  for kv in files {
    if !is_safe_skill_file_path(kv.0) {
      raise ai_illegal("Invalid skill file path \"\{kv.0}\"")
    }
  }
  { frontmatter, instructions, files, }
}

///|
fn json_escape_yaml_scalar(value : Json) -> String {
  value.stringify()
}

///|
/// Render this skill to a file map including `SKILL.md` (Effect `Skill.toFiles`).
/// Frontmatter keys and values are written with JSON stringification, matching
/// Effect.
pub fn Skill::to_files(self : Skill) -> Map[String, SkillFileContent] {
  let lines : Array[String] = []
  fn pair(key : String, value : Json) -> Unit {
    lines.push(
      "\{json_escape_yaml_scalar(Json::string(key))}: \{json_escape_yaml_scalar(value)}",
    )
  }

  let fm = self.frontmatter
  pair("name", Json::string(fm.name))
  pair("description", Json::string(fm.description))
  if fm.license is Some(v) {
    pair("license", Json::string(v))
  }
  if fm.compatibility is Some(v) {
    pair("compatibility", Json::string(v))
  }
  if fm.metadata is Some(meta) {
    let obj : Map[String, Json] = Map([])
    for kv in meta {
      obj[kv.0] = Json::string(kv.1)
    }
    pair("metadata", Json::object(obj))
  }
  if fm.allowed_tools is Some(v) {
    pair("allowed-tools", Json::string(v))
  }
  for kv in fm.rest {
    if kv.0 != "name" &&
      kv.0 != "description" &&
      kv.0 != "license" &&
      kv.0 != "compatibility" &&
      kv.0 != "metadata" &&
      kv.0 != "allowed-tools" {
      pair(kv.0, kv.1)
    }
  }
  let frontmatter = lines.join("\n")
  let skill_md = "---\n\{frontmatter}\n---\n\n\{self.instructions}"
  let out : Map[String, SkillFileContent] = Map([])
  out["SKILL.md"] = Text(skill_md)
  for kv in self.files {
    out[kv.0] = kv.1
  }
  out
}

///|
fn decode_utf8_file(content : SkillFileContent) -> String? {
  match content {
    Text(s) => Some(s)
    Binary(b) => {
      let decoded = @utf8.decode(b[:]) catch { _ => return None }
      Some(decoded)
    }
  }
}

///|
fn parse_skill_markdown(markdown0 : String) -> (Json, String)? {
  // Effect: FRONTMATTER = /^\uFEFF?---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/
  let markdown = if markdown0.has_prefix("\uFEFF") {
    markdown0[1:].to_owned()
  } else {
    markdown0
  }
  if !markdown.has_prefix("---") {
    return None
  }
  let mut pos = 3
  if markdown[pos:].has_prefix("\r\n") {
    pos = pos + 2
  } else if markdown[pos:].has_prefix("\n") {
    pos = pos + 1
  } else {
    return None
  }
  let body = markdown
  let n = body.length()
  let mut close = -1
  let mut yaml_end = -1
  let mut i = pos
  while i < n {
    // The closing fence must be preceded by \r?\n (the opening line break
    // counts when the frontmatter is empty).
    let before_lf = body.get_char(i).unwrap() == '\n'
    if before_lf && body[i + 1:].has_prefix("---") {
      let fence = i + 1
      let mut after = fence + 3
      while after < n &&
            (
              body.get_char(after).unwrap() == ' ' ||
              body.get_char(after).unwrap() == '\t'
            ) {
        after = after + 1
      }
      let ends = after == n ||
        body.get_char(after).unwrap() == '\n' ||
        (
          body.get_char(after).unwrap() == '\r' &&
          after + 1 < n &&
          body.get_char(after + 1).unwrap() == '\n'
        )
      if ends {
        close = after
        yaml_end = if i > 0 && body.get_char(i - 1).unwrap() == '\r' {
          i - 1
        } else {
          i
        }
        break
      }
    }
    i = i + 1
  }
  if close < 0 {
    return None
  }
  let yaml = if yaml_end > pos { body[pos:yaml_end].to_owned() } else { "" }
  // Consume the line break after the closing fence, if any.
  let mut after = close
  if after < n && body.get_char(after).unwrap() == '\r' {
    after = after + 1
  }
  if after < n && body.get_char(after).unwrap() == '\n' {
    after = after + 1
  }
  // Effect strips exactly one more leading line break from the instructions.
  if after < n && body.get_char(after).unwrap() == '\r' {
    after = after + 1
  }
  if after < n && body.get_char(after).unwrap() == '\n' {
    after = after + 1
  }
  let instructions = if after < n { body[after:].to_owned() } else { "" }
  let parsed = @Encoding.Yaml::parse(yaml) catch { _ => return None }
  // Effect keeps only JSON values, so .inf and .nan normalize to null.
  Some((json_normalize_non_finite(parsed), instructions))
}

///|
fn json_normalize_non_finite(j : Json) -> Json {
  match j {
    Number(d, ..) => if d.is_nan() || d.is_inf() { Json::null() } else { j }
    Array(items) => Json::array(items.map(json_normalize_non_finite))
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        out[k] = json_normalize_non_finite(v)
      }
      Json::object(out)
    }
    _ => j
  }
}

///|
fn string_map_from_json(j : Json) -> Map[String, String]? {
  match j {
    Object(m) => {
      let out : Map[String, String] = Map([])
      for kv in m {
        match kv.1 {
          String(s) => out[kv.0] = s
          _ => return None
        }
      }
      Some(out)
    }
    _ => None
  }
}

///|
fn frontmatter_from_yaml(
  j : Json,
) -> SkillFrontmatter raise AiIllegalArgumentError {
  match j {
    Object(m) => {
      let name = match m.get("name") {
        Some(String(s)) => s
        _ => raise ai_illegal("Skill frontmatter is missing a name")
      }
      let description = match m.get("description") {
        Some(String(s)) => s
        _ => raise ai_illegal("Skill frontmatter is missing a description")
      }
      let license = match m.get("license") {
        Some(String(s)) => Some(s)
        None => None
        Some(_) =>
          raise ai_illegal("Skill frontmatter license must be a string")
      }
      let compatibility = match m.get("compatibility") {
        Some(String(s)) => Some(s)
        None => None
        Some(_) =>
          raise ai_illegal("Skill frontmatter compatibility must be a string")
      }
      let metadata = match m.get("metadata") {
        Some(v) =>
          match string_map_from_json(v) {
            Some(mm) => Some(mm)
            None =>
              raise ai_illegal(
                "Skill frontmatter metadata must be a record of strings",
              )
          }
        None => None
      }
      let allowed_tools = match m.get("allowed-tools") {
        Some(String(s)) => Some(s)
        None => None
        Some(_) =>
          raise ai_illegal("Skill frontmatter allowed-tools must be a string")
      }
      let rest : Map[String, Json] = Map([])
      for kv in m {
        if kv.0 != "name" &&
          kv.0 != "description" &&
          kv.0 != "license" &&
          kv.0 != "compatibility" &&
          kv.0 != "metadata" &&
          kv.0 != "allowed-tools" {
          rest[kv.0] = kv.1
        }
      }
      SkillFrontmatter::make(
        name~,
        description~,
        license?,
        compatibility?,
        metadata?,
        allowed_tools?,
        rest~,
      )
    }
    _ => raise ai_illegal("SKILL.md is missing valid YAML frontmatter")
  }
}

///|
/// Parse a skill from a file map that must contain `SKILL.md` (Effect
/// `Skill.fromFiles`).
pub fn Skill::from_files(
  files : Map[String, SkillFileContent],
) -> Skill raise AiIllegalArgumentError {
  match files.get("SKILL.md") {
    None => raise ai_illegal("Skill is missing SKILL.md")
    Some(content) =>
      match decode_utf8_file(content) {
        None => raise ai_illegal("SKILL.md is not valid UTF-8")
        Some(markdown) =>
          match parse_skill_markdown(markdown) {
            None =>
              raise ai_illegal("SKILL.md is missing valid YAML frontmatter")
            Some((yaml, instructions)) => {
              let frontmatter = frontmatter_from_yaml(yaml)
              let supporting : Map[String, SkillFileContent] = Map([])
              for kv in files {
                if kv.0 != "SKILL.md" {
                  supporting[kv.0] = kv.1
                }
              }
              Skill::make(frontmatter~, instructions~, files=supporting)
            }
          }
      }
  }
}
