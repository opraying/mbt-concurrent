/// - **Overlay**: higher-order — Effect-v4 composable `Param[A]` core, parameter metadata, fallbacks, variadic bounds, and combinators.

///|
/// How a boolean flag's `--no-<name>` negation is configured.
#derive(Eq, @debug.Debug)
pub(all) enum NegationMode {
  Default
  Custom(String)
  Disabled
}

///|
/// Structural fallback description recorded on parameter metadata without evaluating it (Effect `Param.Fallback`).
#derive(Eq, @debug.Debug)
pub(all) enum ParamFallback {
  Default(String?)
  Config
  Prompt
}

///|
/// Lossless metadata for one single flag or positional argument extracted from a `Param` tree.
pub(all) struct SingleParamMeta {
  kind : ParamKind
  name : String
  aliases : Array[String]
  description : String?
  hidden : Bool
  primitive_kind : PrimitiveKind
  type_name : String
  metavar : String?
  required : Bool
  fallbacks : Array[ParamFallback]
  is_variadic : Bool
  variadic_min : Int32?
  variadic_max : Int32?
  optional_value : String?
  negation : NegationMode
  annotations : @Layer.Context
}

///|
/// Compute the effective long negation name for a single flag metadata entry, if enabled.
pub fn SingleParamMeta::effective_negation(self : SingleParamMeta) -> String? {
  match self.kind {
    Argument => None
    Flag =>
      match self.primitive_kind {
        Boolean =>
          match self.negation {
            Default => Some("no-\{self.name}")
            Custom(n) => Some(n)
            Disabled => None
          }
        _ => None
      }
  }
}

///|
/// Summary metadata returned by `Param::get_param_metadata`.
#derive(Eq, @debug.Debug)
pub(all) struct ParamMetadata {
  is_optional : Bool
  is_variadic : Bool
  variadic_min : Int32?
  variadic_max : Int32?
  fallbacks : Array[ParamFallback]
}

///|
/// Raw flag map and positional argument list passed into `Param` parsers.
pub(all) struct ParsedArgs {
  flags : Map[String, Array[String]]
  arguments : Array[String]
}

///|
/// Construct a `ParsedArgs` container from flag occurrences and positional argument strings.
pub fn ParsedArgs::make(
  flags~ : Map[String, Array[String]] = {},
  arguments~ : ArrayView[String] = [],
) -> ParsedArgs {
  { flags, arguments: arguments.to_owned(), }
}

///|
fn cli_clone_single_meta(m : SingleParamMeta) -> SingleParamMeta {
  {
    kind: m.kind,
    name: m.name,
    aliases: m.aliases.copy(),
    description: m.description,
    hidden: m.hidden,
    primitive_kind: m.primitive_kind,
    type_name: m.type_name,
    metavar: m.metavar,
    required: m.required,
    fallbacks: m.fallbacks.copy(),
    is_variadic: m.is_variadic,
    variadic_min: m.variadic_min,
    variadic_max: m.variadic_max,
    optional_value: m.optional_value,
    negation: m.negation,
    annotations: m.annotations,
  }
}

///|
fn cli_map_metas(
  metas : ArrayView[SingleParamMeta],
  f : (SingleParamMeta) -> SingleParamMeta,
) -> Array[SingleParamMeta] {
  let out : Array[SingleParamMeta] = Array(capacity=metas.length())
  for m in metas {
    out.push(f(cli_clone_single_meta(m)))
  }
  out
}

///|
fn cli_is_missing_error(err : CliError) -> Bool {
  match err {
    MissingOption(..) | MissingArgument(..) => true
    _ => false
  }
}

///|
/// Composable CLI parameter parser carrying both runtime parsing logic and static metadata (Effect `Param`).
pub struct Param[A] {
  priv metas : Array[SingleParamMeta]
  priv is_single_param : Bool
  priv parse_fn : async (ParsedArgs, Ref[Int32], CliEnv) -> @Concurrent.Outcome[
    A,
    CliError,
  ]
}

///|
/// Constant `ParamKind::Argument` tag (Effect `Param.argumentKind`).
pub fn Param::argument_kind() -> ParamKind {
  Argument
}

///|
/// Constant `ParamKind::Flag` tag (Effect `Param.flagKind`).
pub fn Param::flag_kind() -> ParamKind {
  Flag
}

///|
/// Check whether this `Param` represents a single underlying flag or argument (Effect `Param.isSingle`).
pub fn[A] Param::is_single(self : Param[A]) -> Bool {
  self.is_single_param && self.metas.length() == 1
}

///|
/// Check whether all single parameters in this `Param` are flags (Effect `Param.isFlagParam`).
pub fn[A] Param::is_flag_param(self : Param[A]) -> Bool {
  if self.metas.is_empty() {
    return false
  }
  for m in self.metas {
    if m.kind != Flag {
      return false
    }
  }
  true
}

///|
/// Extract all single flag/argument metadata entries from this `Param` (Effect `Param.extractSingleParams`).
pub fn[A] Param::extract_single_params(
  self : Param[A],
) -> Array[SingleParamMeta] {
  let out : Array[SingleParamMeta] = Array(capacity=self.metas.length())
  for m in self.metas {
    out.push(cli_clone_single_meta(m))
  }
  out
}

///|
/// Return the underlying single parameter metadata if this `Param` wraps one single parameter (Effect `Param.getUnderlyingSingleOrThrow`).
#alias(get_underlying_single_or_throw)
pub fn[A] Param::get_underlying_single(self : Param[A]) -> SingleParamMeta? {
  if self.metas.length() == 1 {
    Some(cli_clone_single_meta(self.metas[0]))
  } else {
    None
  }
}

///|
/// Inspect aggregated optionality, variadic bounds, and fallback metadata (Effect `Param.getParamMetadata`).
pub fn[A] Param::get_param_metadata(self : Param[A]) -> ParamMetadata {
  if self.metas.length() == 1 {
    let m = self.metas[0]
    {
      is_optional: !m.required,
      is_variadic: m.is_variadic,
      variadic_min: m.variadic_min,
      variadic_max: m.variadic_max,
      fallbacks: m.fallbacks.copy(),
    }
  } else {
    let mut all_optional = true
    for m in self.metas {
      if m.required {
        all_optional = false
        break
      }
    }
    {
      is_optional: all_optional,
      is_variadic: false,
      variadic_min: None,
      variadic_max: None,
      fallbacks: [],
    }
  }
}

///|
/// Create a `Param` that always succeeds with `value` without consuming any flags or arguments.
pub fn[A] Param::succeed(value : A) -> Param[A] {
  { metas: [], is_single_param: false, parse_fn: (_, _, _) => Success(value), }
}

///|
/// Construct a single flag or positional argument `Param` backed by `primitive` (Effect `Param.makeSingle`).
pub fn[A] Param::make_single(
  kind : ParamKind,
  name : String,
  primitive : Primitive[A],
  aliases~ : ArrayView[String] = [],
  description? : String,
  hidden~ : Bool = false,
  metavar? : String,
) -> Param[A] {
  let meta : SingleParamMeta = {
    kind,
    name,
    aliases: aliases.to_owned(),
    description,
    hidden,
    primitive_kind: primitive.kind(),
    type_name: primitive.get_type_name(),
    metavar,
    required: true,
    fallbacks: [],
    is_variadic: false,
    variadic_min: None,
    variadic_max: None,
    optional_value: None,
    negation: Default,
    annotations: @Layer.Context::empty(),
  }
  {
    metas: [meta],
    is_single_param: true,
    parse_fn: (args, cursor, env) => {
      match kind {
        Flag =>
          match args.flags.get(name) {
            Some(vals) if vals.length() > 1 =>
              // Effect `Param.parseFlag`: a non-repeatable flag given more than once is an
              // error rather than silently keeping one of the values.
              Failure(
                CliError::invalid_value(
                  option=name,
                  value="\{vals.length()} occurrences",
                  expected="at most 1 value",
                  kind=Flag,
                ),
              )
            Some(vals) if !vals.is_empty() => {
              let raw = vals[0]
              match primitive.parse(raw, env~) {
                Success(v) => Success(v)
                Failure(msg) =>
                  Failure(
                    CliError::invalid_value(
                      option=name,
                      value=raw,
                      expected=msg,
                      kind=Flag,
                    ),
                  )
                FailureWithCleanup(msg, cs) =>
                  FailureWithCleanup(
                    CliError::invalid_value(
                      option=name,
                      value=raw,
                      expected=msg,
                      kind=Flag,
                    ),
                    cs,
                  )
                Interrupted(r) => Interrupted(r)
                InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
                Defect(d) => Defect(d)
              }
            }
            _ => Failure(CliError::missing_option(name))
          }
        Argument => {
          if cursor.val >= args.arguments.length() {
            return Failure(CliError::missing_argument(name))
          }
          let raw = args.arguments[cursor.val]
          cursor.val += 1
          match primitive.parse(raw, env~) {
            Success(v) => Success(v)
            Failure(msg) =>
              Failure(
                CliError::invalid_value(
                  option=name,
                  value=raw,
                  expected=msg,
                  kind=Argument,
                ),
              )
            FailureWithCleanup(msg, cs) =>
              FailureWithCleanup(
                CliError::invalid_value(
                  option=name,
                  value=raw,
                  expected=msg,
                  kind=Argument,
                ),
                cs,
              )
            Interrupted(r) => Interrupted(r)
            InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
            Defect(d) => Defect(d)
          }
        }
      }
    },
  }
}

///|
/// Parse this `Param` directly from `ParsedArgs` and `env`.
pub async fn[A] Param::parse(
  self : Param[A],
  args : ParsedArgs,
  env~ : CliEnv = CliEnv::make(),
) -> @Concurrent.Outcome[A, CliError] noraise {
  if @async.is_being_cancelled() {
    return Interrupted(UserRequested("Param.parse cancelled"))
  }
  let cursor = Ref(0)
  match
    (@async.handle_cancellation(() => (self.parse_fn)(args, cursor, env)) catch {
      err =>
        Some(
          Defect({ message: @debug.to_string(err), location: "Param.parse", }),
        )
    }) {
    Some(outcome) => outcome
    None => Interrupted(UserRequested("Param.parse cancelled"))
  }
}

///|
/// Add an alias (e.g. `"v"` or `"output-file"`) to a flag `Param` (Effect `Param.withAlias`).
pub fn[A] Param::with_alias(self : Param[A], alias_name : String) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    let al = m.aliases.copy()
    let cleaned = if alias_name.has_prefix("--") {
      alias_name[2:].to_owned()
    } else if alias_name.has_prefix("-") && alias_name.length() > 1 {
      alias_name[1:].to_owned()
    } else {
      alias_name
    }
    al.push(cleaned)
    { ..m, aliases: al, }
  })
  { ..self, metas: next_metas, }
}

///|
/// Attach a help description to this `Param` (Effect `Param.withDescription`).
pub fn[A] Param::with_description(
  self : Param[A],
  description : String,
) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    ..m,
    description: Some(description),
  })
  { ..self, metas: next_metas, }
}

///|
/// Mark this `Param` as hidden from help and shell completions (Effect `Param.withHidden`).
pub fn[A] Param::with_hidden(
  self : Param[A],
  hidden~ : Bool = true,
) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => { ..m, hidden, })
  { ..self, metas: next_metas, }
}

///|
/// Set a custom metavar placeholder shown in help docs (Effect `Param.withMetavar`).
pub fn[A] Param::with_metavar(self : Param[A], metavar : String) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    ..m,
    metavar: Some(metavar),
  })
  { ..self, metas: next_metas, }
}

///|
/// Allow a value flag to be given without a value (`--flag` uses `default_raw`, `--flag=v` uses `v`) (Effect `Param.withOptionalValue`).
pub fn[A] Param::with_optional_value(
  self : Param[A],
  default_raw : String,
) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    ..m,
    optional_value: Some(default_raw),
  })
  { ..self, metas: next_metas, }
}

///|
/// Customize the long negation name of a boolean flag (e.g. `with_negation("quiet")`) (Effect `Param.withNegation`).
pub fn Param::with_negation(self : Param[Bool], name : String) -> Param[Bool] {
  let cleaned = if name.has_prefix("--") { name[2:].to_owned() } else { name }
  let next_metas = cli_map_metas(self.metas[:], m => {
    ..m,
    negation: Custom(cleaned),
  })
  { ..self, metas: next_metas, }
}

///|
/// Disable the automatic `--no-<name>` negation form for a boolean flag (Effect `Param.withoutNegation`).
pub fn Param::without_negation(self : Param[Bool]) -> Param[Bool] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    ..m,
    negation: Disabled,
  })
  { ..self, metas: next_metas, }
}

///|
/// Attach a typed metadata annotation to this `Param` (Effect `Param.annotate`).
pub fn[A, S] Param::annotate(
  self : Param[A],
  tag : @Layer.ServiceTag[S],
  value : S,
) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    ..m,
    annotations: m.annotations.add(tag, value),
  })
  { ..self, metas: next_metas, }
}

///|
/// Transform the parsed value synchronously with `f` (Effect `Param.map`).
pub fn[A, B] Param::map(self : Param[A], f : (A) -> B) -> Param[B] {
  {
    metas: self.extract_single_params(),
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => Success(f(v))
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Transform the parsed value asynchronously with an effectful callback (Effect `Param.mapEffect`).
#alias(map_effect)
pub fn[A, B] Param::map_async(
  self : Param[A],
  f : async (A) -> @Concurrent.Outcome[B, CliError],
) -> Param[B] {
  {
    metas: self.extract_single_params(),
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => f(v)
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Transform the parsed value with a raising callback, mapping errors to `InvalidValue` (Effect `Param.mapTryCatch`).
pub fn[A, B] Param::map_try_catch(
  self : Param[A],
  f : (A) -> B raise,
  on_error : (Error) -> String,
) -> Param[B] {
  let primary_name = if !self.metas.is_empty() {
    self.metas[0].name
  } else {
    "param"
  }
  let primary_kind = if !self.metas.is_empty() {
    self.metas[0].kind
  } else {
    Flag
  }
  {
    metas: self.extract_single_params(),
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => {
          let res : Result[B, String] = Ok(f(v)) catch {
            err => Err(on_error(err))
          }
          match res {
            Ok(out) => Success(out)
            Err(msg) =>
              Failure(
                CliError::invalid_value(
                  option=primary_name,
                  value="",
                  expected=msg,
                  kind=primary_kind,
                ),
              )
          }
        }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Validate the parsed value with `predicate`, failing with `ValidationError` on `false` (Effect `Param.filter`).
pub fn[A] Param::filter(
  self : Param[A],
  predicate : (A) -> Bool,
  on_false : (A) -> String,
) -> Param[A] {
  {
    metas: self.extract_single_params(),
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      match (self.parse_fn)(args, cursor, env) {
        Success(v) =>
          if predicate(v) {
            Success(v)
          } else {
            Failure(CliError::validation_error(on_false(v)))
          }
        other => other
      }
    },
  }
}

///|
/// Refine and transform the parsed value, failing with `ValidationError` on `None` (Effect `Param.filterMap`).
pub fn[A, B] Param::filter_map(
  self : Param[A],
  f : (A) -> B?,
  on_none : (A) -> String,
) -> Param[B] {
  {
    metas: self.extract_single_params(),
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      match (self.parse_fn)(args, cursor, env) {
        Success(v) =>
          match f(v) {
            Some(out) => Success(out)
            None => Failure(CliError::validation_error(on_none(v)))
          }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Decode the parsed value through a `@Schema.Schema[B]` (Effect `Param.withSchema`).
pub fn[A : @json.ToJson, B] Param::with_schema(
  self : Param[A],
  schema : @Schema.Schema[B],
) -> Param[B] {
  let primary_name = if !self.metas.is_empty() {
    self.metas[0].name
  } else {
    "param"
  }
  let primary_kind = if !self.metas.is_empty() {
    self.metas[0].kind
  } else {
    Flag
  }
  {
    metas: self.extract_single_params(),
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      match (self.parse_fn)(args, cursor, env) {
        Success(v) =>
          match schema.decode_result(v.to_json()) {
            Ok(decoded) => Success(decoded)
            Err(issue) =>
              Failure(
                CliError::invalid_value(
                  option=primary_name,
                  value=v.to_json().stringify(),
                  expected=issue.format(),
                  kind=primary_kind,
                ),
              )
          }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Make this `Param` optional, returning `None` when absent (Effect `Param.optional`).
pub fn[A] Param::optional(self : Param[A]) -> Param[A?] {
  let next_metas = cli_map_metas(self.metas[:], m => { ..m, required: false, })
  {
    metas: next_metas,
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      let saved_cursor = cursor.val
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => Success(Some(v))
        Failure(err) if cli_is_missing_error(err) => {
          cursor.val = saved_cursor
          Success(None)
        }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Supply a default value when this `Param` is absent (Effect `Param.withDefault`).
pub fn[A] Param::with_default(self : Param[A], value : A) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    let fbs = m.fallbacks.copy()
    fbs.push(Default(None))
    { ..m, required: false, fallbacks: fbs, }
  })
  {
    metas: next_metas,
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      let saved_cursor = cursor.val
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => Success(v)
        Failure(err) if cli_is_missing_error(err) => {
          cursor.val = saved_cursor
          Success(value)
        }
        other => other
      }
    },
  }
}

///|
fn cli_format_config_path(path : ArrayView[String]) -> String {
  let parts : Array[String] = []
  for seg in path {
    parts.push(cli_quote_json_string(seg))
  }
  "[\{cli_join_words(parts[:], ", ")}]"
}

///|
fn cli_format_config_error(err : @Config.ConfigError) -> String {
  match err {
    @Config.ConfigError::InvalidData(path, msg) => {
      let detail = if msg.has_prefix("invalid Int32 value ") ||
        msg.has_prefix("invalid Int64 value ") ||
        msg.has_prefix("invalid Double value ") {
        "Expected a string representing a finite number"
      } else {
        msg
      }
      if path.is_empty() {
        "SchemaError(\{detail})"
      } else {
        "SchemaError(\{detail}\n  at \{cli_format_config_path(path[:])})"
      }
    }
    _ => err.pretty()
  }
}

///|
/// Fall back to loading `@Config.Config[A]` from `CliEnv.config_provider` when this `Param` is absent (Effect `Param.withFallbackConfig`).
pub fn[A] Param::with_fallback_config(
  self : Param[A],
  config : @Config.Config[A],
) -> Param[A] {
  let primary_name = if !self.metas.is_empty() {
    self.metas[0].name
  } else {
    "param"
  }
  let primary_kind = if !self.metas.is_empty() {
    self.metas[0].kind
  } else {
    Flag
  }
  let next_metas = cli_map_metas(self.metas[:], m => {
    let fbs = m.fallbacks.copy()
    fbs.push(Config)
    { ..m, fallbacks: fbs, }
  })
  {
    metas: next_metas,
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      let saved_cursor = cursor.val
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => Success(v)
        Failure(err) if cli_is_missing_error(err) => {
          cursor.val = saved_cursor
          match env.config_provider.load(config) {
            Ok(v) => Success(v)
            Err(@Config.ConfigError::Missing(_, _)) => Failure(err)
            Err(cfg_err) =>
              Failure(
                CliError::invalid_value(
                  option=primary_name,
                  value="config",
                  expected=cli_format_config_error(cfg_err),
                  kind=primary_kind,
                ),
              )
          }
        }
        other => other
      }
    },
  }
}

///|
/// Fall back to prompting interactively via `Prompt[A]` when this `Param` is absent and `TerminalCapabilities.can_prompt` is true (Effect `Param.withFallbackPrompt`).
pub fn[A] Param::with_fallback_prompt(
  self : Param[A],
  prompt : Prompt[A],
) -> Param[A] {
  let next_metas = cli_map_metas(self.metas[:], m => {
    let fbs = m.fallbacks.copy()
    fbs.push(Prompt)
    { ..m, fallbacks: fbs, }
  })
  {
    metas: next_metas,
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      let saved_cursor = cursor.val
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => Success(v)
        Failure(err) if cli_is_missing_error(err) => {
          cursor.val = saved_cursor
          if !env.capabilities.can_prompt {
            return Failure(err)
          }
          match env.terminal {
            Some(term) =>
              match
                prompt.run(
                  term,
                  theme=env.theme,
                  file_system?=env.file_system,
                  path?=env.path,
                ) {
                Success(v) => Success(v)
                Failure(q) =>
                  Failure(
                    CliError::user_error(q.message(), user_message=q.message()),
                  )
                FailureWithCleanup(q, cs) =>
                  FailureWithCleanup(
                    CliError::user_error(q.message(), user_message=q.message()),
                    cs,
                  )
                Interrupted(r) => Interrupted(r)
                InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
                Defect(d) => Defect(d)
              }
            None => Failure(err)
          }
        }
        other => other
      }
    },
  }
}

///|
// Effect's count expectation: "at least 1 value", "at most 2 values".
fn cli_variadic_expected(bound : String, n : Int32) -> String {
  "\{bound} \{n} value\{if n == 1 { "" } else { "s" }}"
}

///|
/// Repeat this single flag or argument, collecting all occurrences into `Array[A]` with optional `min`/`max` bounds (Effect `Param.variadic`).
pub fn[A] Param::variadic(
  self : Param[A],
  min? : Int32,
  max? : Int32,
) -> Param[Array[A]] {
  let req = match min {
    Some(m) => m > 0
    None => false
  }
  let next_metas = cli_map_metas(self.metas[:], m => {
    ..m,
    required: req,
    is_variadic: true,
    variadic_min: min,
    variadic_max: max,
  })
  let single = if self.metas.length() == 1 { Some(self.metas[0]) } else { None }
  {
    metas: next_metas,
    is_single_param: self.is_single_param,
    parse_fn: (args, cursor, env) => {
      let out : Array[A] = []
      match single {
        Some(meta) =>
          match meta.kind {
            Flag => {
              let raw_vals = match args.flags.get(meta.name) {
                Some(vs) => vs
                None => []
              }
              let count = raw_vals.length()
              match min {
                Some(lo) if count < lo.to_int() =>
                  if count == 0 {
                    return Failure(CliError::missing_option(meta.name))
                  } else {
                    return Failure(
                      CliError::invalid_value(
                        option=meta.name,
                        value="\{count} occurrences",
                        expected=cli_variadic_expected("at least", lo),
                        kind=Flag,
                      ),
                    )
                  }
                _ => ()
              }
              match max {
                Some(hi) if count > hi.to_int() =>
                  return Failure(
                    CliError::invalid_value(
                      option=meta.name,
                      value="\{count} occurrences",
                      expected=cli_variadic_expected("at most", hi),
                      kind=Flag,
                    ),
                  )
                _ => ()
              }
              for raw in raw_vals {
                let single_map : Map[String, Array[String]] = Map([])
                single_map.set(meta.name, [raw])
                let sub_args : ParsedArgs = {
                  flags: single_map,
                  arguments: [],
                }
                let sub_cursor = Ref(0)
                match (self.parse_fn)(sub_args, sub_cursor, env) {
                  Success(v) => out.push(v)
                  Failure(e) => return Failure(e)
                  FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
                  Interrupted(r) => return Interrupted(r)
                  InterruptedWithCleanup(r, cs) =>
                    return InterruptedWithCleanup(r, cs)
                  Defect(d) => return Defect(d)
                }
              }
              Success(out)
            }
            Argument => {
              let available = args.arguments.length() - cursor.val
              let limit = match max {
                Some(hi) =>
                  if available < hi.to_int() {
                    available
                  } else {
                    hi.to_int()
                  }
                None => available
              }
              match min {
                Some(lo) if limit < lo.to_int() =>
                  if available == 0 {
                    return Failure(CliError::missing_argument(meta.name))
                  } else {
                    return Failure(
                      CliError::invalid_value(
                        option=meta.name,
                        value="\{limit} values",
                        expected=cli_variadic_expected("at least", lo),
                        kind=Argument,
                      ),
                    )
                  }
                _ => ()
              }
              for _ in 0..<limit {
                match (self.parse_fn)(args, cursor, env) {
                  Success(v) => out.push(v)
                  Failure(e) => return Failure(e)
                  FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
                  Interrupted(r) => return Interrupted(r)
                  InterruptedWithCleanup(r, cs) =>
                    return InterruptedWithCleanup(r, cs)
                  Defect(d) => return Defect(d)
                }
              }
              Success(out)
            }
          }
        None => Success(out)
      }
    },
  }
}

///|
/// Require at least `min` occurrences of this parameter (Effect `Param.atLeast`).
pub fn[A] Param::at_least(self : Param[A], min : Int32) -> Param[Array[A]] {
  self.variadic(min~)
}

///|
/// Allow at most `max` occurrences of this parameter (Effect `Param.atMost`).
pub fn[A] Param::at_most(self : Param[A], max : Int32) -> Param[Array[A]] {
  self.variadic(max~)
}

///|
/// Require between `min` and `max` occurrences (inclusive) of this parameter (Effect `Param.between`).
pub fn[A] Param::between(
  self : Param[A],
  min : Int32,
  max : Int32,
) -> Param[Array[A]] {
  self.variadic(min~, max~)
}

///|
/// Try parsing with `self`, falling back to `fallback()` if `self` is absent (Effect `Param.orElse`).
pub fn[A] Param::or_else(
  self : Param[A],
  fallback : () -> Param[A],
) -> Param[A] {
  let other = fallback()
  let merged = self.extract_single_params()
  for m in other.extract_single_params() {
    merged.push(m)
  }
  {
    metas: merged,
    is_single_param: false,
    parse_fn: (args, cursor, env) => {
      let saved_cursor = cursor.val
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => Success(v)
        Failure(err) if cli_is_missing_error(err) => {
          cursor.val = saved_cursor
          (other.parse_fn)(args, cursor, env)
        }
        other_outcome => other_outcome
      }
    },
  }
}

///|
/// Try parsing with `self` (`Ok`), falling back to `fallback()` (`Err`) if `self` is absent (Effect `Param.orElseResult`).
pub fn[A, B] Param::or_else_result(
  self : Param[A],
  fallback : () -> Param[B],
) -> Param[Result[A, B]] {
  let other = fallback()
  let merged = self.extract_single_params()
  for m in other.extract_single_params() {
    merged.push(m)
  }
  {
    metas: merged,
    is_single_param: false,
    parse_fn: (args, cursor, env) => {
      let saved_cursor = cursor.val
      match (self.parse_fn)(args, cursor, env) {
        Success(v) => Success(Ok(v))
        Failure(err) if cli_is_missing_error(err) => {
          cursor.val = saved_cursor
          match (other.parse_fn)(args, cursor, env) {
            Success(b) => Success(Err(b))
            Failure(e) => Failure(e)
            FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
            Interrupted(r) => Interrupted(r)
            InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
            Defect(d) => Defect(d)
          }
        }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Combine two parameters sequentially into a tuple `(A, B)`.
#alias(combine)
pub fn[A, B] Param::zip(self : Param[A], other : Param[B]) -> Param[(A, B)] {
  let merged = self.extract_single_params()
  for m in other.extract_single_params() {
    merged.push(m)
  }
  {
    metas: merged,
    is_single_param: false,
    parse_fn: (args, cursor, env) => {
      match (self.parse_fn)(args, cursor, env) {
        Success(a) =>
          match (other.parse_fn)(args, cursor, env) {
            Success(b) => Success((a, b))
            Failure(e) => Failure(e)
            FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
            Interrupted(r) => Interrupted(r)
            InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
            Defect(d) => Defect(d)
          }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
}

///|
/// Combine three parameters sequentially into a 3-tuple `(A, B, C)`.
pub fn[A, B, C] Param::zip3(
  p1 : Param[A],
  p2 : Param[B],
  p3 : Param[C],
) -> Param[(A, B, C)] {
  p1.zip(p2).zip(p3).map(ab_c => (ab_c.0.0, ab_c.0.1, ab_c.1))
}

///|
/// Combine four parameters sequentially into a 4-tuple `(A, B, C, D)`.
pub fn[A, B, C, D] Param::zip4(
  p1 : Param[A],
  p2 : Param[B],
  p3 : Param[C],
  p4 : Param[D],
) -> Param[(A, B, C, D)] {
  Param::zip3(p1, p2, p3)
  .zip(p4)
  .map(abc_d => (abc_d.0.0, abc_d.0.1, abc_d.0.2, abc_d.1))
}

///|
/// Combine an array of homogeneous parameters into `Param[Array[A]]`.
pub fn[A] Param::all(params : ArrayView[Param[A]]) -> Param[Array[A]] {
  let saved = params.to_owned()
  let merged : Array[SingleParamMeta] = []
  for p in saved {
    for m in p.extract_single_params() {
      merged.push(m)
    }
  }
  {
    metas: merged,
    is_single_param: false,
    parse_fn: (args, cursor, env) => {
      let out : Array[A] = Array(capacity=saved.length())
      for p in saved {
        match (p.parse_fn)(args, cursor, env) {
          Success(v) => out.push(v)
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Success(out)
    },
  }
}
