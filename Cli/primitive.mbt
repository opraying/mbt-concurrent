/// - **Overlay**: builder-values — Effect-v4 `Primitive[A]` string-to-value parsers, `PrimitiveKind`, and literal helpers.

///|
/// Expected filesystem entry kind for `Path` primitives.
#derive(Eq, @debug.Debug)
pub(all) enum PathType {
  File
  Directory
  Either
}

///|
/// Existence constraint for `Path` primitives.
#derive(Eq, @debug.Debug)
pub(all) enum PathMustExist {
  Yes
  No
  Either
}

///|
/// Structural tag describing a primitive parser for help, completions, and `CommandSpec` (Effect `Primitive`).
#derive(Eq, @debug.Debug)
pub(all) enum PrimitiveKind {
  Boolean
  String
  Int
  Finite
  Date
  Choice(Array[String])
  Path(PathType)
  Redacted
  FileText
  FileParse
  FileSchema
  KeyValuePair
  Never
}

///|
/// Runtime environment services available while parsing CLI primitives and fallback parameters.
pub(all) struct CliEnv {
  file_system : @Platform.FileSystem?
  path : @Platform.Path?
  stdio : @Platform.Stdio?
  terminal : @Platform.Terminal?
  config_provider : @Config.ConfigProvider
  capabilities : TerminalCapabilities
  theme : PromptTheme
}

///|
/// Construct a default `CliEnv` from optional platform services and config provider.
pub fn CliEnv::make(
  file_system? : @Platform.FileSystem,
  path? : @Platform.Path,
  stdio? : @Platform.Stdio,
  terminal? : @Platform.Terminal,
  config_provider~ : @Config.ConfigProvider = @Config.ConfigProvider::from_env(),
  capabilities~ : TerminalCapabilities = TerminalCapabilities::make(),
  theme~ : PromptTheme = Prompt::make_theme(),
) -> CliEnv {
  { file_system, path, stdio, terminal, config_provider, capabilities, theme, }
}

///|
/// String-to-value parser backing `Flag` and `Argument` parameters (Effect `Primitive`).
pub struct Primitive[A] {
  priv kind : PrimitiveKind
  priv parse_fn : async (String, CliEnv) -> Result[A, String]
}

///|
/// Check whether `value` is a recognized CLI truthy literal (`true`, `1`, `y`, `yes`, `on`) (Effect `Primitive.isTrueLiteral`).
pub fn Primitive::is_true_literal(value : StringView) -> Bool {
  match cli_to_lower_ascii(value.to_owned()) {
    "true" | "1" | "y" | "yes" | "on" => true
    _ => false
  }
}

///|
/// Check whether `value` is a recognized CLI falsy literal (`false`, `0`, `n`, `no`, `off`) (Effect `Primitive.isFalseLiteral`).
pub fn Primitive::is_false_literal(value : StringView) -> Bool {
  match cli_to_lower_ascii(value.to_owned()) {
    "false" | "0" | "n" | "no" | "off" => true
    _ => false
  }
}

///|
/// Inspect the structural `PrimitiveKind` of this `Primitive`.
pub fn[A] Primitive::kind(self : Primitive[A]) -> PrimitiveKind {
  self.kind
}

///|
/// Return `true` when this `Primitive` parses boolean values (Effect `Primitive.isBoolean`).
pub fn[A] Primitive::is_boolean(self : Primitive[A]) -> Bool {
  match self.kind {
    Boolean => true
    _ => false
  }
}

///|
fn cli_primitive_kind_type_name(kind : PrimitiveKind) -> String {
  match kind {
    Boolean => "boolean"
    String => "string"
    Int => "integer"
    Finite => "float"
    Date => "date"
    Choice(keys) =>
      if keys.is_empty() {
        "choice"
      } else {
        cli_join_words(keys[:], "|")
      }
    Path(File) => "file"
    Path(Directory) => "directory"
    Path(Either) => "path"
    Redacted => "redacted"
    FileText => "file"
    FileParse => "file"
    FileSchema => "file"
    KeyValuePair => "key=value"
    Never => "never"
  }
}

///|
/// Human-readable type name used in help docs and `CommandSpec` (Effect `Primitive.getTypeName`).
pub fn[A] Primitive::get_type_name(self : Primitive[A]) -> String {
  cli_primitive_kind_type_name(self.kind)
}

///|
/// Return allowed choice keys if this is a `Choice` primitive (Effect `Primitive.getChoiceKeys`).
pub fn[A] Primitive::get_choice_keys(self : Primitive[A]) -> Array[String]? {
  match self.kind {
    Choice(keys) => Some(keys.copy())
    _ => None
  }
}

///|
/// Return the `PathType` if this is a `Path` primitive (Effect `Primitive.getPathType`).
pub fn[A] Primitive::get_path_type(self : Primitive[A]) -> PathType? {
  match self.kind {
    Path(pt) => Some(pt)
    _ => None
  }
}

///|
/// Parse a raw string using this `Primitive` (Effect `Primitive.parse`).
pub async fn[A] Primitive::parse(
  self : Primitive[A],
  value : String,
  env~ : CliEnv = CliEnv::make(),
) -> @Concurrent.Outcome[A, String] noraise {
  if @async.is_being_cancelled() {
    return Interrupted(UserRequested("Primitive.parse cancelled"))
  }
  match
    (@async.handle_cancellation(() => (self.parse_fn)(value, env)) catch {
      err => Some(Err(@debug.to_string(err)))
    }) {
    Some(Ok(v)) => Success(v)
    Some(Err(msg)) => Failure(msg)
    None => Interrupted(UserRequested("Primitive.parse cancelled"))
  }
}

///|
fn cli_is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn cli_is_valid_iso_date(s : String) -> Bool {
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  if chars.length() < 10 {
    return false
  }
  if !(cli_is_digit(chars[0]) &&
    cli_is_digit(chars[1]) &&
    cli_is_digit(chars[2]) &&
    cli_is_digit(chars[3]) &&
    chars[4] == '-' &&
    cli_is_digit(chars[5]) &&
    cli_is_digit(chars[6]) &&
    chars[7] == '-' &&
    cli_is_digit(chars[8]) &&
    cli_is_digit(chars[9])) {
    return false
  }
  let month = (chars[5].to_int() - 48) * 10 + (chars[6].to_int() - 48)
  let day = (chars[8].to_int() - 48) * 10 + (chars[9].to_int() - 48)
  if month < 1 || month > 12 || day < 1 || day > 31 {
    return false
  }
  if chars.length() == 10 {
    return true
  }
  chars[10] == 'T' || chars[10] == 't' || chars[10] == ' '
}

///|
/// Primitive parser for boolean literals (`true`/`false`/`yes`/`no`/`1`/`0`/`on`/`off`) (Effect `Primitive.Boolean`).
pub fn Primitive::boolean() -> Primitive[Bool] {
  {
    kind: Boolean,
    parse_fn: (raw, _) => {
      if Primitive::is_true_literal(raw[:]) {
        Ok(true)
      } else if Primitive::is_false_literal(raw[:]) {
        Ok(false)
      } else {
        Err("Expected boolean (true/false/yes/no/1/0/on/off)")
      }
    },
  }
}

///|
/// Primitive parser accepting any string unchanged (Effect `Primitive.String`).
pub fn Primitive::string() -> Primitive[String] {
  { kind: String, parse_fn: (raw, _) => Ok(raw), }
}

///|
/// Primitive parser for 32-bit integers (Effect `Primitive.Int`).
#alias(int)
pub fn Primitive::integer() -> Primitive[Int32] {
  { kind: Int, parse_fn: (raw, _) => cli_parse_int32_strict(raw), }
}

///|
/// Primitive parser for finite floating-point numbers (Effect `Primitive.Finite`).
#alias(finite)
pub fn Primitive::float() -> Primitive[Double] {
  { kind: Finite, parse_fn: (raw, _) => cli_parse_double_strict(raw), }
}

///|
/// Primitive parser for ISO 8601 date strings (`YYYY-MM-DD` or `YYYY-MM-DDTHH:MM:SS...`) (Effect `Primitive.Date`).
pub fn Primitive::date() -> Primitive[String] {
  {
    kind: Date,
    parse_fn: (raw, _) => {
      let trimmed = cli_trim(raw)
      if cli_is_valid_iso_date(trimmed) {
        Ok(trimmed)
      } else {
        Err("Expected ISO date (YYYY-MM-DD)")
      }
    },
  }
}

///|
/// Primitive parser matching one of `choices` and mapping to its associated value (Effect `Primitive.Choice`).
pub fn[A] Primitive::choice(choices : ArrayView[(String, A)]) -> Primitive[A] {
  let saved = choices.to_owned()
  let keys : Array[String] = Array(capacity=saved.length())
  for entry in saved {
    keys.push(entry.0)
  }
  let expected = "one of: \{cli_join_words(keys[:], ", ")}"
  {
    kind: Choice(keys),
    parse_fn: (raw, _) => {
      for entry in saved {
        if entry.0 == raw {
          return Ok(entry.1)
        }
      }
      Err("Expected \{expected}")
    },
  }
}

///|
/// Primitive parser matching one of the allowed string literals.
pub fn Primitive::literals(values : ArrayView[String]) -> Primitive[String] {
  let pairs : Array[(String, String)] = Array(capacity=values.length())
  for v in values {
    pairs.push((v, v))
  }
  Primitive::choice(pairs[:])
}

///|
/// Primitive parser for file, directory, or generic paths with optional existence validation (Effect `Primitive.Path`).
pub fn Primitive::path(
  path_type~ : PathType = Either,
  must_exist~ : PathMustExist = Either,
) -> Primitive[String] {
  {
    kind: Path(path_type),
    parse_fn: (raw, env) => {
      if raw.is_empty() {
        return Err("Path cannot be empty")
      }
      let resolved = match env.path {
        Some(p) => p.resolve([raw][:])
        None => raw
      }
      match env.file_system {
        Some(fs) => {
          match must_exist {
            Yes =>
              match fs.exists(resolved) {
                Success(false) => return Err("Path does not exist: \{raw}")
                Success(true) => ()
                _ => return Err("Could not check path existence: \{raw}")
              }
            No =>
              match fs.exists(resolved) {
                Success(true) => return Err("Path already exists: \{raw}")
                Success(false) => return Ok(raw)
                _ => return Err("Could not check path existence: \{raw}")
              }
            Either => ()
          }
          match path_type {
            File =>
              match fs.stat(resolved) {
                Success(info) =>
                  if info.file_type != @Platform.FileType::File {
                    return Err("Expected a file path, got directory: \{raw}")
                  }
                _ => ()
              }
            Directory =>
              match fs.stat(resolved) {
                Success(info) =>
                  if info.file_type != @Platform.FileType::Directory {
                    return Err("Expected a directory path, got file: \{raw}")
                  }
                _ => ()
              }
            Either => ()
          }
          Ok(raw)
        }
        None => Ok(raw)
      }
    },
  }
}

///|
/// Primitive parser for file paths.
pub fn Primitive::file(
  must_exist~ : PathMustExist = Either,
) -> Primitive[String] {
  Primitive::path(path_type=File, must_exist~)
}

///|
/// Primitive parser for directory paths.
pub fn Primitive::directory(
  must_exist~ : PathMustExist = Either,
) -> Primitive[String] {
  Primitive::path(path_type=Directory, must_exist~)
}

///|
/// Primitive parser wrapping input in `@Config.Redacted[String]` (Effect `Primitive.Redacted`).
pub fn Primitive::redacted() -> Primitive[@Config.Redacted[String]] {
  { kind: Redacted, parse_fn: (raw, _) => Ok(@Config.Redacted::make(raw)), }
}

///|
/// Primitive parser reading UTF-8 file contents via `@Platform.FileSystem` (Effect `Primitive.FileText`).
pub fn Primitive::file_text() -> Primitive[String] {
  {
    kind: FileText,
    parse_fn: (raw, env) => {
      match env.file_system {
        Some(fs) =>
          match fs.read_file_string(raw) {
            Success(text) => Ok(text)
            Failure(err) | FailureWithCleanup(err, _) => Err(err.message())
            Interrupted(_) | InterruptedWithCleanup(_, _) =>
              Err("Interrupted while reading file: \{raw}")
            Defect(d) => Err(d.message)
          }
        None => Err("FileSystem service is required to read file: \{raw}")
      }
    },
  }
}

///|
/// Primitive parser reading and JSON-parsing a file via `@Platform.FileSystem` (Effect `Primitive.FileParse`).
pub fn Primitive::file_parse() -> Primitive[@json.Json] {
  {
    kind: FileParse,
    parse_fn: (raw, env) => {
      match env.file_system {
        Some(fs) =>
          match fs.read_file_string(raw) {
            Success(text) => {
              let parsed : Result[@json.Json, String] = Ok(@json.parse(text[:])) catch {
                err =>
                  Err(
                    "Failed to parse JSON file \"\{raw}\": \{@debug.to_string(err)}",
                  )
              }
              parsed
            }
            Failure(err) | FailureWithCleanup(err, _) => Err(err.message())
            Interrupted(_) | InterruptedWithCleanup(_, _) =>
              Err("Interrupted while reading file: \{raw}")
            Defect(d) => Err(d.message)
          }
        None => Err("FileSystem service is required to parse file: \{raw}")
      }
    },
  }
}

///|
/// Primitive parser reading, JSON-parsing, and decoding a file with `@Schema.Schema[A]` (Effect `Primitive.FileSchema`).
pub fn[A] Primitive::file_schema(schema : @Schema.Schema[A]) -> Primitive[A] {
  let reader = Primitive::file_parse()
  {
    kind: FileSchema,
    parse_fn: (raw, env) => {
      match (reader.parse_fn)(raw, env) {
        Ok(json_val) =>
          match schema.decode_result(json_val) {
            Ok(v) => Ok(v)
            Err(issue) => Err(issue.format())
          }
        Err(msg) => Err(msg)
      }
    },
  }
}

///|
/// Primitive parser splitting a `KEY=VALUE` pair into `(String, String)` (Effect `Primitive.KeyValuePair`).
pub fn Primitive::key_value_pair() -> Primitive[(String, String)] {
  {
    kind: KeyValuePair,
    parse_fn: (raw, _) => {
      let chars : Array[Char] = []
      for c in raw {
        chars.push(c)
      }
      let mut eq_idx = -1
      for i in 0..<chars.length() {
        if chars[i] == '=' {
          eq_idx = i
          break
        }
      }
      if eq_idx <= 0 {
        return Err("Expected key=value pair")
      }
      let k = StringBuilder()
      for i in 0..<eq_idx {
        k.write_char(chars[i])
      }
      let v = StringBuilder()
      for i in (eq_idx + 1)..<chars.length() {
        v.write_char(chars[i])
      }
      Ok((k.to_string(), v.to_string()))
    },
  }
}

///|
/// Primitive parser that always fails (Effect `Primitive.Never`).
pub fn[A] Primitive::never() -> Primitive[A] {
  { kind: Never, parse_fn: (raw, _) => Err("Unexpected value: \"\{raw}\""), }
}
