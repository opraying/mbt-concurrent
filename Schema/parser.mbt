/// - **Overlay**: higher-order — decoding, encoding, validation, predicate, assertion and JSON-string entry points.

///|
/// Decode an unknown `Json` value into `A`, raising `SchemaError` with the full `Issue` tree
/// on failure (Effect `Schema.decodeUnknownSync`).
#alias(decode_unknown_sync)
pub fn[A] Schema::decode_unknown(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> A raise SchemaError {
  self.dec(input, Ctx::make(errors, on_excess_property, disable_checks))
}

///|
/// Decode a `Json` value into `A`, raising `SchemaError` on failure (Effect `Schema.decodeSync`).
#alias(decode_sync)
pub fn[A] Schema::decode(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> A raise SchemaError {
  self.decode_unknown(input, errors~, on_excess_property~, disable_checks~)
}

///|
/// Encode a value of type `A` into `Json`, running checks unless `disable_checks=true`
/// (Effect `Schema.encodeSync`).
#alias(encode_sync)
#alias(encode_unknown_sync)
pub fn[A] Schema::encode(
  self : Schema[A],
  value : A,
  errors~ : Errors = All,
  disable_checks~ : Bool = false,
) -> Json raise SchemaError {
  self.enc(value, Ctx::make(errors, Ignore, disable_checks))
}

///|
/// Validate an already-typed value `A` against the schema's invariants and checks, raising
/// `SchemaError` on failure.
pub fn[A] Schema::validate(
  self : Schema[A],
  value : A,
  errors~ : Errors = All,
) -> Unit raise SchemaError {
  self.val(value, Ctx::make(errors, Ignore, false))
}

///|
/// Assert that `input` conforms to this schema, raising `SchemaError` if decoding fails
/// (Effect `Schema.asserts`).
pub fn[A] Schema::asserts(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
) -> Unit raise SchemaError {
  ignore(self.decode_unknown(input, errors~, on_excess_property~))
}

///|
/// Nesting bound for JSON text parsed by `decode_json_string`, `Getter::parse_json`
/// and `Schema::from_json_string`: untrusted text nested deeper fails with a
/// syntax error instead of exhausting the (wasm) stack in the recursive parser.

///|
const SCHEMA_JSON_MAX_DEPTH : Int32 = 256

///|
/// Parse a JSON text string and decode it with this schema, raising `SchemaError` on either
/// syntax or schema failure. JSON nested more than 256 levels deep is
/// rejected as a syntax error.
pub fn[A] Schema::decode_json_string(
  self : Schema[A],
  text : String,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> A raise SchemaError {
  if json_nesting_exceeds(text, SCHEMA_JSON_MAX_DEPTH) {
    raise SchemaError(
      Encoding(
        actual=Some(Json::string(text)),
        issue=InvalidValue(
          actual=Some(Json::string(text)),
          message="JSON nested deeper than the maximum depth",
        ),
      ),
    )
  }
  let parsed = @json.parse(text) catch {
    e =>
      raise SchemaError(
        Encoding(
          actual=Some(Json::string(text)),
          issue=InvalidValue(
            actual=Some(Json::string(text)),
            message=e.to_string(),
          ),
        ),
      )
  }
  self.decode_unknown(parsed, errors~, on_excess_property~, disable_checks~)
}

///|
/// Encode a value of type `A` and serialize it to a JSON text string.
pub fn[A] Schema::encode_json_string(
  self : Schema[A],
  value : A,
  indent? : Int32,
  errors~ : Errors = All,
  disable_checks~ : Bool = false,
) -> String raise SchemaError {
  let j = self.encode(value, errors~, disable_checks~)
  match indent {
    Some(n) => j.stringify(indent=n)
    None => j.stringify()
  }
}

///|
/// Decode an unknown `Json` value into `A` at the type level, raising
/// `SchemaError` on failure (Effect `Schema.decodeUnknownSync` on a schema read
/// as a type, not through its JSON codec). Unlike `decode_unknown`, which runs
/// the JSON codec and lets `Schema::number()` accept the codec's non-finite
/// strings `"Infinity"`, `"-Infinity"` and `"NaN"`, number schemas reject those
/// strings here, as Effect's `Schema.Number` does.
pub fn[A] Schema::decode_type(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> A raise SchemaError {
  let ctx = Ctx::make(errors, on_excess_property, disable_checks)
  self.dec(input, { ..ctx, json_codec: false, })
}

///|
/// Non-raising variant of `decode_type` returning `Result[A, Issue]`.
pub fn[A] Schema::decode_type_result(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Result[A, Issue] {
  try
    self.decode_type(input, errors~, on_excess_property~, disable_checks~)
  catch {
    SchemaError(issue) => Err(issue)
  } noraise {
    v => Ok(v)
  }
}

///|
/// Non-raising variant of `decode_unknown` returning `Result[A, Issue]`
/// (Effect `Schema.decodeUnknownResult`).
pub fn[A] Schema::decode_unknown_result(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Result[A, Issue] {
  try
    self.decode_unknown(input, errors~, on_excess_property~, disable_checks~)
  catch {
    SchemaError(issue) => Err(issue)
  } noraise {
    v => Ok(v)
  }
}

///|
/// Non-raising variant of `decode` returning `Result[A, Issue]`
/// (Effect `Schema.decodeResult`).
pub fn[A] Schema::decode_result(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Result[A, Issue] {
  self.decode_unknown_result(
    input,
    errors~,
    on_excess_property~,
    disable_checks~,
  )
}

///|
/// Non-raising variant of `encode` returning `Result[Json, Issue]`
/// (Effect `Schema.encodeResult`).
#alias(encode_unknown_result)
pub fn[A] Schema::encode_result(
  self : Schema[A],
  value : A,
  errors~ : Errors = All,
  disable_checks~ : Bool = false,
) -> Result[Json, Issue] {
  try self.encode(value, errors~, disable_checks~) catch {
    SchemaError(issue) => Err(issue)
  } noraise {
    j => Ok(j)
  }
}

///|
/// Non-raising variant of `validate` returning `Result[Unit, Issue]`.
pub fn[A] Schema::validate_result(
  self : Schema[A],
  value : A,
  errors~ : Errors = All,
) -> Result[Unit, Issue] {
  try self.validate(value, errors~) catch {
    SchemaError(issue) => Err(issue)
  } noraise {
    _ => Ok(())
  }
}

///|
/// Non-raising variant of `decode_json_string` returning `Result[A, Issue]`.
pub fn[A] Schema::decode_json_string_result(
  self : Schema[A],
  text : String,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Result[A, Issue] {
  try
    self.decode_json_string(text, errors~, on_excess_property~, disable_checks~)
  catch {
    SchemaError(issue) => Err(issue)
  } noraise {
    v => Ok(v)
  }
}

///|
/// Non-raising variant of `encode_json_string` returning `Result[String, Issue]`.
pub fn[A] Schema::encode_json_string_result(
  self : Schema[A],
  value : A,
  indent? : Int32,
  errors~ : Errors = All,
  disable_checks~ : Bool = false,
) -> Result[String, Issue] {
  try self.encode_json_string(value, indent?, errors~, disable_checks~) catch {
    SchemaError(issue) => Err(issue)
  } noraise {
    s => Ok(s)
  }
}

///|
/// Decode `input` into `Some(value)` on success or `None` on failure
/// (Effect `Schema.decodeUnknownOption`).
pub fn[A] Schema::decode_unknown_option(
  self : Schema[A],
  input : Json,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> A? {
  try
    self.decode_unknown(
      input,
      errors=First,
      on_excess_property~,
      disable_checks~,
    )
  catch {
    _ => None
  } noraise {
    v => Some(v)
  }
}

///|
/// Decode `input` into `Some(value)` on success or `None` on failure
/// (Effect `Schema.decodeOption`).
pub fn[A] Schema::decode_option(
  self : Schema[A],
  input : Json,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> A? {
  self.decode_unknown_option(input, on_excess_property~, disable_checks~)
}

///|
/// Encode `value` into `Some(json)` on success or `None` on failure
/// (Effect `Schema.encodeOption`).
#alias(encode_unknown_option)
pub fn[A] Schema::encode_option(
  self : Schema[A],
  value : A,
  disable_checks~ : Bool = false,
) -> Json? {
  try self.encode(value, errors=First, disable_checks~) catch {
    _ => None
  } noraise {
    j => Some(j)
  }
}

///|
/// Decode `input` into a pure `@Concurrent.Exit[A, Issue]`
/// (Effect `Schema.decodeUnknownExit`).
pub fn[A] Schema::decode_unknown_exit(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> @Concurrent.Exit[A, Issue] {
  match
    self.decode_unknown_result(
      input,
      errors~,
      on_excess_property~,
      disable_checks~,
    ) {
    Ok(v) => @Concurrent.Exit::succeed(v)
    Err(issue) => @Concurrent.Exit::fail(issue)
  }
}

///|
/// Decode `input` into a pure `@Concurrent.Exit[A, Issue]`
/// (Effect `Schema.decodeExit`).
pub fn[A] Schema::decode_exit(
  self : Schema[A],
  input : Json,
  errors~ : Errors = All,
  on_excess_property~ : OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> @Concurrent.Exit[A, Issue] {
  self.decode_unknown_exit(input, errors~, on_excess_property~, disable_checks~)
}

///|
/// Encode `value` into a pure `@Concurrent.Exit[Json, Issue]`
/// (Effect `Schema.encodeExit`).
#alias(encode_unknown_exit)
pub fn[A] Schema::encode_exit(
  self : Schema[A],
  value : A,
  errors~ : Errors = All,
  disable_checks~ : Bool = false,
) -> @Concurrent.Exit[Json, Issue] {
  match self.encode_result(value, errors~, disable_checks~) {
    Ok(j) => @Concurrent.Exit::succeed(j)
    Err(issue) => @Concurrent.Exit::fail(issue)
  }
}

///|
/// Return `true` when `input` conforms to this schema without raising (Effect `Schema.is`).
pub fn[A] Schema::is_(
  self : Schema[A],
  input : Json,
  on_excess_property~ : OnExcessProperty = Ignore,
) -> Bool {
  self.decode_unknown_option(input, on_excess_property~) is Some(_)
}

///|
/// Return `true` when an already-typed value `A` passes all schema checks.
pub fn[A] Schema::is_valid(self : Schema[A], value : A) -> Bool {
  self.validate_result(value, errors=First) is Ok(_)
}
