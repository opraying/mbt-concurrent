/// - **Overlay**: higher-order — Type-safe CLI positional `Argument[A]` builders and combinators (Effect `Argument`).

///|
/// Zero-cost unboxed positional argument parameter wrapping `Param[A]` with `ParamKind::Argument` (Effect `Argument`).
pub struct Argument[A](Param[A])

///|
/// Convert this `Argument[A]` into a generic `Param[A]` for composition with flags and other arguments.
pub fn[A] Argument::as_param(self : Argument[A]) -> Param[A] {
  self.0
}

///|
/// Construct a string positional argument (Effect `Argument.String`).
pub fn Argument::string(name : String) -> Argument[String] {
  Argument(Param::make_single(Argument, name, Primitive::string()))
}

///|
/// Construct a 32-bit integer positional argument (Effect `Argument.Int`).
#alias(int)
pub fn Argument::integer(name : String) -> Argument[Int32] {
  Argument(Param::make_single(Argument, name, Primitive::integer()))
}

///|
/// Construct a finite floating-point positional argument (Effect `Argument.Finite`).
#alias(finite)
pub fn Argument::float(name : String) -> Argument[Double] {
  Argument(Param::make_single(Argument, name, Primitive::float()))
}

///|
/// Construct an ISO date positional argument (Effect `Argument.Date`).
pub fn Argument::date(name : String) -> Argument[String] {
  Argument(Param::make_single(Argument, name, Primitive::date()))
}

///|
/// Construct a string choice positional argument constrained to `choices` (Effect `Argument.Literals`).
#alias(literals)
pub fn Argument::choice(
  name : String,
  choices : ArrayView[String],
) -> Argument[String] {
  Argument(Param::make_single(Argument, name, Primitive::literals(choices)))
}

///|
/// Construct a choice positional argument mapping string keys to typed values (Effect `Argument.ChoiceWithValue`).
pub fn[A] Argument::choice_with_value(
  name : String,
  choices : ArrayView[(String, A)],
) -> Argument[A] {
  Argument(Param::make_single(Argument, name, Primitive::choice(choices)))
}

///|
/// Construct a file path positional argument (Effect `Argument.File`).
pub fn Argument::file(
  name : String,
  must_exist~ : PathMustExist = Either,
) -> Argument[String] {
  Argument(Param::make_single(Argument, name, Primitive::file(must_exist~)))
}

///|
/// Construct a directory path positional argument (Effect `Argument.Directory`).
pub fn Argument::directory(
  name : String,
  must_exist~ : PathMustExist = Either,
) -> Argument[String] {
  Argument(
    Param::make_single(Argument, name, Primitive::directory(must_exist~)),
  )
}

///|
/// Construct a path positional argument with configurable path type and existence check (Effect `Argument.Path`).
pub fn Argument::path(
  name : String,
  path_type~ : PathType = Either,
  must_exist~ : PathMustExist = Either,
) -> Argument[String] {
  Argument(
    Param::make_single(Argument, name, Primitive::path(path_type~, must_exist~)),
  )
}

///|
/// Construct a redacted secret string positional argument (Effect `Argument.Redacted`).
pub fn Argument::redacted(name : String) -> Argument[@Config.Redacted[String]] {
  Argument(Param::make_single(Argument, name, Primitive::redacted()))
}

///|
/// Construct a positional argument reading UTF-8 file contents via `@Platform.FileSystem` (Effect `Argument.FileText`).
pub fn Argument::file_text(name : String) -> Argument[String] {
  Argument(Param::make_single(Argument, name, Primitive::file_text()))
}

///|
/// Construct a positional argument reading and JSON-parsing a file via `@Platform.FileSystem` (Effect `Argument.FileParse`).
pub fn Argument::file_parse(name : String) -> Argument[@json.Json] {
  Argument(Param::make_single(Argument, name, Primitive::file_parse()))
}

///|
/// Construct a positional argument reading, JSON-parsing, and decoding a file with `@Schema.Schema[A]` (Effect `Argument.FileSchema`).
pub fn[A] Argument::file_schema(
  name : String,
  schema : @Schema.Schema[A],
) -> Argument[A] {
  Argument(Param::make_single(Argument, name, Primitive::file_schema(schema)))
}

///|
/// Construct a positional argument that never succeeds if provided (Effect `Argument.Never`).
pub fn[A] Argument::never(name : String) -> Argument[A] {
  Argument(Param::make_single(Argument, name, Primitive::never()))
}

///|
/// Make this positional argument optional, returning `None` when omitted (Effect `Argument.optional`).
pub fn[A] Argument::optional(self : Argument[A]) -> Argument[A?] {
  Argument(self.0.optional())
}

///|
/// Attach a help description to this positional argument (Effect `Argument.withDescription`).
pub fn[A] Argument::with_description(
  self : Argument[A],
  description : String,
) -> Argument[A] {
  Argument(self.0.with_description(description))
}

///|
/// Set a custom metavar placeholder shown in help docs (Effect `Argument.withMetavar`).
pub fn[A] Argument::with_metavar(
  self : Argument[A],
  metavar : String,
) -> Argument[A] {
  Argument(self.0.with_metavar(metavar))
}

///|
/// Attach a typed annotation to this positional argument (Effect `Argument.annotate`).
pub fn[A, S] Argument::annotate(
  self : Argument[A],
  tag : @Layer.ServiceTag[S],
  value : S,
) -> Argument[A] {
  Argument(self.0.annotate(tag, value))
}

///|
/// Supply a default value when this positional argument is omitted (Effect `Argument.withDefault`).
pub fn[A] Argument::with_default(self : Argument[A], value : A) -> Argument[A] {
  Argument(self.0.with_default(value))
}

///|
/// Fall back to loading `@Config.Config[A]` when this positional argument is omitted (Effect `Argument.withFallbackConfig`).
pub fn[A] Argument::with_fallback_config(
  self : Argument[A],
  config : @Config.Config[A],
) -> Argument[A] {
  Argument(self.0.with_fallback_config(config))
}

///|
/// Fall back to prompting interactively via `Prompt[A]` when this positional argument is omitted (Effect `Argument.withFallbackPrompt`).
pub fn[A] Argument::with_fallback_prompt(
  self : Argument[A],
  prompt : Prompt[A],
) -> Argument[A] {
  Argument(self.0.with_fallback_prompt(prompt))
}

///|
/// Accept zero or more positional values with optional `min`/`max` bounds (Effect `Argument.variadic`).
pub fn[A] Argument::variadic(
  self : Argument[A],
  min? : Int32,
  max? : Int32,
) -> Argument[Array[A]] {
  Argument(self.0.variadic(min?, max?))
}

///|
/// Require at least `min` positional values (Effect `Argument.atLeast`).
pub fn[A] Argument::at_least(
  self : Argument[A],
  min : Int32,
) -> Argument[Array[A]] {
  Argument(self.0.at_least(min))
}

///|
/// Allow at most `max` positional values (Effect `Argument.atMost`).
pub fn[A] Argument::at_most(
  self : Argument[A],
  max : Int32,
) -> Argument[Array[A]] {
  Argument(self.0.at_most(max))
}

///|
/// Require between `min` and `max` positional values inclusive (Effect `Argument.between`).
pub fn[A] Argument::between(
  self : Argument[A],
  min : Int32,
  max : Int32,
) -> Argument[Array[A]] {
  Argument(self.0.between(min, max))
}

///|
/// Transform the parsed positional argument synchronously (Effect `Argument.map`).
pub fn[A, B] Argument::map(self : Argument[A], f : (A) -> B) -> Argument[B] {
  Argument(self.0.map(f))
}

///|
/// Transform the parsed positional argument asynchronously (Effect `Argument.mapEffect`).
#alias(map_effect)
pub fn[A, B] Argument::map_async(
  self : Argument[A],
  f : async (A) -> @Concurrent.Outcome[B, CliError],
) -> Argument[B] {
  Argument(self.0.map_async(f))
}

///|
/// Transform the parsed positional argument with a raising callback (Effect `Argument.mapTryCatch`).
pub fn[A, B] Argument::map_try_catch(
  self : Argument[A],
  f : (A) -> B raise,
  on_error : (Error) -> String,
) -> Argument[B] {
  Argument(self.0.map_try_catch(f, on_error))
}

///|
/// Validate the parsed positional argument with `predicate` (Effect `Argument.filter`).
pub fn[A] Argument::filter(
  self : Argument[A],
  predicate : (A) -> Bool,
  on_false : (A) -> String,
) -> Argument[A] {
  Argument(self.0.filter(predicate, on_false))
}

///|
/// Refine and transform the parsed positional argument (Effect `Argument.filterMap`).
pub fn[A, B] Argument::filter_map(
  self : Argument[A],
  f : (A) -> B?,
  on_none : (A) -> String,
) -> Argument[B] {
  Argument(self.0.filter_map(f, on_none))
}

///|
/// Fall back to another positional argument when this argument is absent (Effect `Argument.orElse`).
pub fn[A] Argument::or_else(
  self : Argument[A],
  fallback : () -> Argument[A],
) -> Argument[A] {
  Argument(self.0.or_else(() => fallback().0))
}

///|
/// Fall back to another positional argument with a different type wrapped in `Result[A, B]` (Effect `Argument.orElseResult`).
pub fn[A, B] Argument::or_else_result(
  self : Argument[A],
  fallback : () -> Argument[B],
) -> Argument[Result[A, B]] {
  Argument(self.0.or_else_result(() => fallback().0))
}

///|
/// Decode the parsed positional argument using `@Schema.Schema[B]` (Effect `Argument.withSchema`).
pub fn[A : @json.ToJson, B] Argument::with_schema(
  self : Argument[A],
  schema : @Schema.Schema[B],
) -> Argument[B] {
  Argument(self.0.with_schema(schema))
}
