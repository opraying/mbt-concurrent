/// - **Overlay**: higher-order — Type-safe CLI `Flag[A]` builders and combinators (Effect `Flag`).

///|
/// Zero-cost unboxed CLI flag parameter wrapping `Param[A]` with `ParamKind::Flag` (Effect `Flag`).
pub struct Flag[A](Param[A])

///|
/// Convert this `Flag[A]` into a generic `Param[A]` for composition with other flags and arguments.
pub fn[A] Flag::as_param(self : Flag[A]) -> Param[A] {
  self.0
}

///|
/// Construct a boolean flag (default negation `--no-<name>`) (Effect `Flag.Boolean`).
pub fn Flag::boolean(name : String) -> Flag[Bool] {
  Flag(Param::make_single(Flag, name, Primitive::boolean()))
}

///|
/// Construct a string flag (Effect `Flag.String`).
pub fn Flag::string(name : String) -> Flag[String] {
  Flag(Param::make_single(Flag, name, Primitive::string()))
}

///|
/// Construct a 32-bit integer flag (Effect `Flag.Int`).
#alias(int)
pub fn Flag::integer(name : String) -> Flag[Int32] {
  Flag(Param::make_single(Flag, name, Primitive::integer()))
}

///|
/// Construct a finite floating-point flag (Effect `Flag.Finite`).
#alias(finite)
pub fn Flag::float(name : String) -> Flag[Double] {
  Flag(Param::make_single(Flag, name, Primitive::float()))
}

///|
/// Construct an ISO date flag (`YYYY-MM-DD`) (Effect `Flag.Date`).
pub fn Flag::date(name : String) -> Flag[String] {
  Flag(Param::make_single(Flag, name, Primitive::date()))
}

///|
/// Construct a string choice flag constrained to `choices` (Effect `Flag.Literals`).
#alias(literals)
pub fn Flag::choice(name : String, choices : ArrayView[String]) -> Flag[String] {
  Flag(Param::make_single(Flag, name, Primitive::literals(choices)))
}

///|
/// Construct a choice flag mapping string keys to typed values (Effect `Flag.ChoiceWithValue`).
pub fn[A] Flag::choice_with_value(
  name : String,
  choices : ArrayView[(String, A)],
) -> Flag[A] {
  Flag(Param::make_single(Flag, name, Primitive::choice(choices)))
}

///|
/// Construct a file path flag (Effect `Flag.File`).
pub fn Flag::file(
  name : String,
  must_exist~ : PathMustExist = Either,
) -> Flag[String] {
  Flag(Param::make_single(Flag, name, Primitive::file(must_exist~)))
}

///|
/// Construct a directory path flag (Effect `Flag.Directory`).
pub fn Flag::directory(
  name : String,
  must_exist~ : PathMustExist = Either,
) -> Flag[String] {
  Flag(Param::make_single(Flag, name, Primitive::directory(must_exist~)))
}

///|
/// Construct a path flag with configurable path type and existence check (Effect `Flag.Path`).
pub fn Flag::path(
  name : String,
  path_type~ : PathType = Either,
  must_exist~ : PathMustExist = Either,
) -> Flag[String] {
  Flag(Param::make_single(Flag, name, Primitive::path(path_type~, must_exist~)))
}

///|
/// Construct a redacted secret string flag (Effect `Flag.Redacted`).
pub fn Flag::redacted(name : String) -> Flag[@Config.Redacted[String]] {
  Flag(Param::make_single(Flag, name, Primitive::redacted()))
}

///|
/// Construct a flag that reads UTF-8 file contents via `@Platform.FileSystem` (Effect `Flag.FileText`).
pub fn Flag::file_text(name : String) -> Flag[String] {
  Flag(Param::make_single(Flag, name, Primitive::file_text()))
}

///|
/// Construct a flag that reads and JSON-parses a file via `@Platform.FileSystem` (Effect `Flag.FileParse`).
pub fn Flag::file_parse(name : String) -> Flag[@json.Json] {
  Flag(Param::make_single(Flag, name, Primitive::file_parse()))
}

///|
/// Construct a flag that reads, JSON-parses, and decodes a file with `@Schema.Schema[A]` (Effect `Flag.FileSchema`).
pub fn[A] Flag::file_schema(
  name : String,
  schema : @Schema.Schema[A],
) -> Flag[A] {
  Flag(Param::make_single(Flag, name, Primitive::file_schema(schema)))
}

///|
/// Construct a repeatable `KEY=VALUE` flag collecting entries into `Map[String, String]` (Effect `Flag.KeyValuePair`).
pub fn Flag::key_value_pair(name : String) -> Flag[Map[String, String]] {
  let single = Param::make_single(Flag, name, Primitive::key_value_pair())
  Flag(
    single
    .variadic(min=1)
    .map(pairs => {
      let map : Map[String, String] = Map([])
      for pair in pairs {
        map.set(pair.0, pair.1)
      }
      map
    }),
  )
}

///|
/// Construct a flag that never succeeds if provided (Effect `Flag.Never`).
pub fn[A] Flag::never(name : String) -> Flag[A] {
  Flag(Param::make_single(Flag, name, Primitive::never()))
}

///|
/// Add an alias (short or long) to this flag (Effect `Flag.withAlias`).
pub fn[A] Flag::with_alias(self : Flag[A], alias_name : String) -> Flag[A] {
  Flag(self.0.with_alias(alias_name))
}

///|
/// Attach a help description to this flag (Effect `Flag.withDescription`).
pub fn[A] Flag::with_description(
  self : Flag[A],
  description : String,
) -> Flag[A] {
  Flag(self.0.with_description(description))
}

///|
/// Allow this value flag to be supplied without a value, using `default_raw` (Effect `Flag.withOptionalValue`).
pub fn[A] Flag::with_optional_value(
  self : Flag[A],
  default_raw : String,
) -> Flag[A] {
  Flag(self.0.with_optional_value(default_raw))
}

///|
/// Set a custom negation name for a boolean flag (Effect `Flag.withNegation`).
pub fn Flag::with_negation(self : Flag[Bool], name : String) -> Flag[Bool] {
  Flag(self.0.with_negation(name))
}

///|
/// Disable automatic `--no-<name>` negation for a boolean flag (Effect `Flag.withoutNegation`).
pub fn Flag::without_negation(self : Flag[Bool]) -> Flag[Bool] {
  Flag(self.0.without_negation())
}

///|
/// Set a custom metavar label in help docs (Effect `Flag.withMetavar`).
pub fn[A] Flag::with_metavar(self : Flag[A], metavar : String) -> Flag[A] {
  Flag(self.0.with_metavar(metavar))
}

///|
/// Hide this flag from help output and shell completions (Effect `Flag.withHidden`).
pub fn[A] Flag::with_hidden(self : Flag[A], hidden~ : Bool = true) -> Flag[A] {
  Flag(self.0.with_hidden(hidden~))
}

///|
/// Attach a typed annotation to this flag (Effect `Flag.annotate`).
pub fn[A, S] Flag::annotate(
  self : Flag[A],
  tag : @Layer.ServiceTag[S],
  value : S,
) -> Flag[A] {
  Flag(self.0.annotate(tag, value))
}

///|
/// Make this flag optional, returning `None` when omitted (Effect `Flag.optional`).
pub fn[A] Flag::optional(self : Flag[A]) -> Flag[A?] {
  Flag(self.0.optional())
}

///|
/// Supply a default value when this flag is omitted (Effect `Flag.withDefault`).
pub fn[A] Flag::with_default(self : Flag[A], value : A) -> Flag[A] {
  Flag(self.0.with_default(value))
}

///|
/// Fall back to loading `@Config.Config[A]` when this flag is omitted (Effect `Flag.withFallbackConfig`).
pub fn[A] Flag::with_fallback_config(
  self : Flag[A],
  config : @Config.Config[A],
) -> Flag[A] {
  Flag(self.0.with_fallback_config(config))
}

///|
/// Fall back to prompting interactively via `Prompt[A]` when this flag is omitted (Effect `Flag.withFallbackPrompt`).
pub fn[A] Flag::with_fallback_prompt(
  self : Flag[A],
  prompt : Prompt[A],
) -> Flag[A] {
  Flag(self.0.with_fallback_prompt(prompt))
}

///|
/// Allow this flag to be repeated zero or more times, collecting values into `Array[A]`.
#alias(variadic)
pub fn[A] Flag::repeated(self : Flag[A]) -> Flag[Array[A]] {
  Flag(self.0.variadic())
}

///|
/// Require this flag to be repeated at least `min` times (Effect `Flag.atLeast`).
pub fn[A] Flag::at_least(self : Flag[A], min : Int32) -> Flag[Array[A]] {
  Flag(self.0.at_least(min))
}

///|
/// Allow this flag to be repeated at most `max` times (Effect `Flag.atMost`).
pub fn[A] Flag::at_most(self : Flag[A], max : Int32) -> Flag[Array[A]] {
  Flag(self.0.at_most(max))
}

///|
/// Require this flag to be repeated between `min` and `max` times inclusive (Effect `Flag.between`).
pub fn[A] Flag::between(
  self : Flag[A],
  min : Int32,
  max : Int32,
) -> Flag[Array[A]] {
  Flag(self.0.between(min, max))
}

///|
/// Transform the parsed flag value synchronously (Effect `Flag.map`).
pub fn[A, B] Flag::map(self : Flag[A], f : (A) -> B) -> Flag[B] {
  Flag(self.0.map(f))
}

///|
/// Transform the parsed flag value asynchronously (Effect `Flag.mapEffect`).
#alias(map_effect)
pub fn[A, B] Flag::map_async(
  self : Flag[A],
  f : async (A) -> @Concurrent.Outcome[B, CliError],
) -> Flag[B] {
  Flag(self.0.map_async(f))
}

///|
/// Transform the parsed flag value with a raising callback (Effect `Flag.mapTryCatch`).
pub fn[A, B] Flag::map_try_catch(
  self : Flag[A],
  f : (A) -> B raise,
  on_error : (Error) -> String,
) -> Flag[B] {
  Flag(self.0.map_try_catch(f, on_error))
}

///|
/// Validate the parsed flag value with `predicate` (Effect `Flag.filter`).
pub fn[A] Flag::filter(
  self : Flag[A],
  predicate : (A) -> Bool,
  on_false : (A) -> String,
) -> Flag[A] {
  Flag(self.0.filter(predicate, on_false))
}

///|
/// Refine and transform the parsed flag value (Effect `Flag.filterMap`).
pub fn[A, B] Flag::filter_map(
  self : Flag[A],
  f : (A) -> B?,
  on_none : (A) -> String,
) -> Flag[B] {
  Flag(self.0.filter_map(f, on_none))
}

///|
/// Fall back to another flag when this flag is absent (Effect `Flag.orElse`).
pub fn[A] Flag::or_else(self : Flag[A], fallback : () -> Flag[A]) -> Flag[A] {
  Flag(self.0.or_else(() => fallback().0))
}

///|
/// Fall back to another flag with a different type wrapped in `Result[A, B]` (Effect `Flag.orElseResult`).
pub fn[A, B] Flag::or_else_result(
  self : Flag[A],
  fallback : () -> Flag[B],
) -> Flag[Result[A, B]] {
  Flag(self.0.or_else_result(() => fallback().0))
}

///|
/// Decode the parsed flag value using `@Schema.Schema[B]` (Effect `Flag.withSchema`).
pub fn[A : @json.ToJson, B] Flag::with_schema(
  self : Flag[A],
  schema : @Schema.Schema[B],
) -> Flag[B] {
  Flag(self.0.with_schema(schema))
}
