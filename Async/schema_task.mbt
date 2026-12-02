/// - **Overlay**: higher-order — Async `Task[A, @Schema.Issue]` bridges for `@Schema.Schema[A]` decoding, encoding, validation, checks, and bidirectional async transformations.

///|
/// Namespace type grouping async `Task[_, @Schema.Issue]` adapters over `@Schema.Schema`
/// (Effect `Schema.decodeUnknownEffect`, `encodeEffect`, `makeEffect`, `checkEffect`,
/// `transformEffect`, and `transformOptionalEffect` parity).
pub(all) struct SchemaTask {}

///|
/// Bidirectional async transformation bridging `From` and `To` via cancellation-safe
/// `Task[_, @Schema.Issue]` computations (Effect `SchemaTransformation.transformEffect`).
pub struct SchemaEffectTransformation[To, From] {
  priv decode_fn : async (From) -> @Concurrent.Exit[To, @Schema.Issue]
  priv encode_fn : async (To) -> @Concurrent.Exit[From, @Schema.Issue]
}

///|
/// Decode unknown JSON `input` using `schema` inside a lazy `Task[A, @Schema.Issue]`
/// (Effect `Schema.decodeUnknownEffect` parity).
pub fn[A] SchemaTask::decode_unknown_effect(
  schema : @Schema.Schema[A],
  input : @json.Json,
  errors? : @Schema.Errors,
  on_excess_property? : @Schema.OnExcessProperty,
  disable_checks? : Bool,
) -> Task[A, @Schema.Issue] {
  Task(fn() {
    schema.decode_unknown_exit(
      input,
      errors?,
      on_excess_property?,
      disable_checks?,
    )
  })
}

///|
/// Decode JSON `input` using `schema` inside a lazy `Task[A, @Schema.Issue]`
/// (Effect `Schema.decodeEffect` parity).
pub fn[A] SchemaTask::decode_effect(
  schema : @Schema.Schema[A],
  input : @json.Json,
  errors? : @Schema.Errors,
  on_excess_property? : @Schema.OnExcessProperty,
  disable_checks? : Bool,
) -> Task[A, @Schema.Issue] {
  Task(fn() {
    schema.decode_exit(input, errors?, on_excess_property?, disable_checks?)
  })
}

///|
/// Encode `value` into `@json.Json` using `schema` inside a lazy
/// `Task[@json.Json, @Schema.Issue]` (Effect `Schema.encodeUnknownEffect` parity).
pub fn[A] SchemaTask::encode_unknown_effect(
  schema : @Schema.Schema[A],
  value : A,
  errors? : @Schema.Errors,
  disable_checks? : Bool,
) -> Task[@json.Json, @Schema.Issue] {
  Task(fn() { schema.encode_unknown_exit(value, errors?, disable_checks?) })
}

///|
/// Encode typed `value` into `@json.Json` using `schema` inside a lazy
/// `Task[@json.Json, @Schema.Issue]` (Effect `Schema.encodeEffect` parity).
pub fn[A] SchemaTask::encode_effect(
  schema : @Schema.Schema[A],
  value : A,
  errors? : @Schema.Errors,
  disable_checks? : Bool,
) -> Task[@json.Json, @Schema.Issue] {
  Task(fn() { schema.encode_exit(value, errors?, disable_checks?) })
}

///|
/// Construct and validate `value` against `schema` inside a lazy
/// `Task[A, @Schema.Issue]` (Effect `Schema.makeEffect` parity).
pub fn[A] SchemaTask::make_effect(
  schema : @Schema.Schema[A],
  value : A,
  errors? : @Schema.Errors,
  disable_checks? : Bool,
) -> Task[A, @Schema.Issue] {
  Task(fn() {
    try schema.make(value, errors?, disable_checks?) catch {
      err => @Concurrent.Exit::fail(err.issue())
    } noraise {
      ok => @Concurrent.Exit::succeed(ok)
    }
  })
}

///|
/// Build an async validation check `(A) -> Task[A, @Schema.Issue]` from an async
/// predicate `pred`. Succeeds with the input when `pred` returns `Ok(true)`, fails
/// with a `Filter` issue when `Ok(false)`, or preserves the returned `@Schema.Issue`
/// on `Err(issue)` (Effect `Schema.checkEffect` parity).
pub fn[A] SchemaTask::check_effect(
  pred : async (A) -> Result[Bool, @Schema.Issue],
  expected? : String,
) -> (A) -> Task[A, @Schema.Issue] {
  let exp = match expected {
    Some(s) => s
    None => "check_effect"
  }
  value => {
    Task::make(() => {
      match pred(value) {
        Ok(true) => @Concurrent.Exit::succeed(value)
        Ok(false) =>
          @Concurrent.Exit::fail(
            @Schema.Issue::Filter(
              actual=None,
              expected=exp,
              issue=@Schema.Issue::InvalidValue(actual=None, message=""),
            ),
          )
        Err(issue) => @Concurrent.Exit::fail(issue)
      }
    })
  }
}

///|
/// Construct a bidirectional `SchemaEffectTransformation[To, From]` from async decode
/// and encode functions returning `@Concurrent.Exit[_, @Schema.Issue]`
/// (Effect `SchemaTransformation.transformEffect` parity).
pub fn[To, From] SchemaTask::transform_effect(
  decode~ : async (From) -> @Concurrent.Exit[To, @Schema.Issue],
  encode~ : async (To) -> @Concurrent.Exit[From, @Schema.Issue],
) -> SchemaEffectTransformation[To, From] {
  { decode_fn: decode, encode_fn: encode, }
}

///|
/// Decode `input : From` into `To` as a lazy cancellation-safe `Task[To, @Schema.Issue]`.
pub fn[To, From] SchemaEffectTransformation::decode_effect(
  self : SchemaEffectTransformation[To, From],
  input : From,
) -> Task[To, @Schema.Issue] {
  Task::make(() => (self.decode_fn)(input))
}

///|
/// Encode `value : To` back into `From` as a lazy cancellation-safe `Task[From, @Schema.Issue]`.
pub fn[To, From] SchemaEffectTransformation::encode_effect(
  self : SchemaEffectTransformation[To, From],
  value : To,
) -> Task[From, @Schema.Issue] {
  Task::make(() => (self.encode_fn)(value))
}

///|
/// Lift an async optional transformation `f : async (In?) -> @Concurrent.Exit[Out?, @Schema.Issue]`
/// into a reusable `(In?) -> Task[Out?, @Schema.Issue]` combinator
/// (Effect `SchemaGetter.transformOptionalEffect` parity).
pub fn[Out, In] SchemaTask::transform_optional_effect(
  f : async (In?) -> @Concurrent.Exit[Out?, @Schema.Issue],
) -> (In?) -> Task[Out?, @Schema.Issue] {
  input => Task::make(() => f(input))
}
