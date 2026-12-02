/// - **Overlay**: raii-async — Effect v4 `ChannelSchema` bidirectional schema adapters bridging `Channel` / `Stream` and `@Schema.Schema`.

///|
/// Unified error emitted by `ChannelSchema` adapters, distinguishing upstream
/// channel failures from `@Schema.Issue` validation or encoding errors.
#derive(Eq)
pub(all) enum ChannelSchemaError[E] {
  Upstream(E)
  Schema(@Schema.Issue)
}

///|
pub impl[E : @debug.Debug] @debug.Debug for ChannelSchemaError[E] with fn to_repr(
  self,
) {
  match self {
    Upstream(e) => @debug.Repr::ctor("Upstream", [(None, @debug.Repr(e))])
    Schema(issue) => @debug.Repr::ctor("Schema", [(None, @debug.Repr(issue))])
  }
}

///|
pub impl[E : @debug.Debug] Show for ChannelSchemaError[E] with fn output(
  self,
  logger,
) {
  match self {
    Upstream(e) => {
      logger.write_string("Upstream(")
      logger.write_string(@debug.to_string(e))
      logger.write_string(")")
    }
    Schema(issue) => {
      logger.write_string("Schema(")
      logger.write_string(issue.format())
      logger.write_string(")")
    }
  }
}

///|
/// Return `true` if this error originated from a `@Schema.Issue`.
pub fn[E] ChannelSchemaError::is_schema(self : ChannelSchemaError[E]) -> Bool {
  self is Schema(_)
}

///|
/// Return `true` if this error originated from an upstream channel failure.
pub fn[E] ChannelSchemaError::is_upstream(self : ChannelSchemaError[E]) -> Bool {
  self is Upstream(_)
}

///|
/// Extract the underlying `@Schema.Issue` when this is `Schema(issue)`.
pub fn[E] ChannelSchemaError::issue(
  self : ChannelSchemaError[E],
) -> @Schema.Issue? {
  match self {
    Schema(issue) => Some(issue)
    Upstream(_) => None
  }
}

///|
/// Extract the upstream error value when this is `Upstream(err)`.
pub fn[E] ChannelSchemaError::upstream_error(
  self : ChannelSchemaError[E],
) -> E? {
  match self {
    Upstream(e) => Some(e)
    Schema(_) => None
  }
}

///|
/// Namespace for Effect v4 `ChannelSchema` channel boundary encoders, decoders,
/// and bidirectional duplex wrappers.
pub(all) struct ChannelSchema {}

///|
fn combine_chunk_issues(
  expected : String,
  issues : Array[@Schema.Issue],
) -> @Schema.Issue {
  if issues.length() == 1 {
    issues[0]
  } else {
    @Schema.Issue::Composite(
      expected="Array<\{expected}>",
      actual=None,
      issues~,
    )
  }
}

///|
/// Create a `Channel` that encodes chunks of typed values `A` into `@json.Json`
/// values using `schema`, surfacing encoding errors as `ChannelSchemaError::Schema`
/// and mapping upstream errors into `ChannelSchemaError::Upstream`.
pub fn[A, InErr, Done] ChannelSchema::encode(
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  disable_checks~ : Bool = false,
) -> Channel[@json.Json, A, ChannelSchemaError[InErr], InErr, Done, Done] {
  Channel::from_pull((_scope, _group, input) => {
    let halted : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[@json.Json, ChannelSchemaError[InErr], Done] noraise {
      if halted.val {
        return Halt(
          @Concurrent.Cause::die({
            message: "ChannelSchema::encode pulled after halt",
            location: "ChannelSchema::encode",
          }),
        )
      }
      for ;; {
        match input.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[@json.Json] = Array(capacity=chunk.length())
              let issues : Array[@Schema.Issue] = []
              for i in 0..<chunk.length() {
                match schema.encode_result(chunk[i], errors~, disable_checks~) {
                  Ok(encoded) => out.push(encoded)
                  Err(issue) => {
                    let indexed = issue.at([Index(i)])
                    match errors {
                      First => {
                        halted.val = true
                        return Halt(
                          @Concurrent.Cause::fail(
                            ChannelSchemaError::Schema(indexed),
                          ),
                        )
                      }
                      All => issues.push(indexed)
                    }
                  }
                }
              }
              if !issues.is_empty() {
                halted.val = true
                return Halt(
                  @Concurrent.Cause::fail(
                    ChannelSchemaError::Schema(
                      combine_chunk_issues(schema.expected(), issues),
                    ),
                  ),
                )
              }
              return Emit(out)
            }
          Done(d) => return Done(d)
          Halt(cause) => {
            halted.val = true
            return Halt(cause.map_error(e => ChannelSchemaError::Upstream(e)))
          }
        }
      }
    }
  })
}

///|
/// Create a `Channel` that encodes typed values `A` into untyped `@json.Json`
/// values using `schema` (Effect v4 `ChannelSchema.encodeUnknown` parity).
pub fn[A, InErr, Done] ChannelSchema::encode_unknown(
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  disable_checks~ : Bool = false,
) -> Channel[@json.Json, A, ChannelSchemaError[InErr], InErr, Done, Done] {
  ChannelSchema::encode(schema, errors~, disable_checks~)
}

///|
/// Create a `Channel` that decodes chunks of `@json.Json` values into typed `A`
/// values using `schema`, accumulating `@Schema.Issue` errors per chunk when
/// `errors=All` (default) or halting on the first error when `errors=First`.
pub fn[A, InErr, Done] ChannelSchema::decode(
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Channel[A, @json.Json, ChannelSchemaError[InErr], InErr, Done, Done] {
  Channel::from_pull((_scope, _group, input) => {
    let halted : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[A, ChannelSchemaError[InErr], Done] noraise {
      if halted.val {
        return Halt(
          @Concurrent.Cause::die({
            message: "ChannelSchema::decode pulled after halt",
            location: "ChannelSchema::decode",
          }),
        )
      }
      for ;; {
        match input.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[A] = Array(capacity=chunk.length())
              let issues : Array[@Schema.Issue] = []
              for i in 0..<chunk.length() {
                match
                  schema.decode_result(
                    chunk[i],
                    errors~,
                    on_excess_property~,
                    disable_checks~,
                  ) {
                  Ok(decoded) => out.push(decoded)
                  Err(issue) => {
                    let indexed = issue.at([Index(i)])
                    match errors {
                      First => {
                        halted.val = true
                        return Halt(
                          @Concurrent.Cause::fail(
                            ChannelSchemaError::Schema(indexed),
                          ),
                        )
                      }
                      All => issues.push(indexed)
                    }
                  }
                }
              }
              if !issues.is_empty() {
                halted.val = true
                return Halt(
                  @Concurrent.Cause::fail(
                    ChannelSchemaError::Schema(
                      combine_chunk_issues(schema.expected(), issues),
                    ),
                  ),
                )
              }
              return Emit(out)
            }
          Done(d) => return Done(d)
          Halt(cause) => {
            halted.val = true
            return Halt(cause.map_error(e => ChannelSchemaError::Upstream(e)))
          }
        }
      }
    }
  })
}

///|
/// Create a `Channel` that decodes unknown `@json.Json` chunks into typed `A`
/// values using `schema` (Effect v4 `ChannelSchema.decodeUnknown` parity).
pub fn[A, InErr, Done] ChannelSchema::decode_unknown(
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Channel[A, @json.Json, ChannelSchemaError[InErr], InErr, Done, Done] {
  ChannelSchema::decode(schema, errors~, on_excess_property~, disable_checks~)
}

///|
/// Wrap a bidirectional encoded `Channel` so callers provide typed `In` inputs
/// (encoded via `input_schema`) and consume typed `Out` outputs (decoded via
/// `output_schema`), surfacing schema errors as `ChannelSchemaError::Schema`.
pub fn[In, Out, OutErr, InErr, OutDone, InDone] ChannelSchema::duplex(
  inner : Channel[
    @json.Json,
    @json.Json,
    OutErr,
    ChannelSchemaError[InErr],
    OutDone,
    InDone,
  ],
  input_schema~ : @Schema.Schema[In],
  output_schema~ : @Schema.Schema[Out],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Channel[Out, In, ChannelSchemaError[OutErr], InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let input_schema_issue : Ref[@Schema.Issue?] = { val: None, }
    let enc_ch = ChannelSchema::encode(input_schema, errors~, disable_checks~)
    let tracked_enc : Channel[
      @json.Json,
      In,
      ChannelSchemaError[InErr],
      InErr,
      InDone,
      InDone,
    ] = Channel::from_pull((enc_scope, enc_group, enc_in) => {
      let enc_pull = enc_ch.to_pull(enc_scope, enc_group, enc_in)
      async fn() -> ChannelStep[@json.Json, ChannelSchemaError[InErr], InDone] noraise {
        let step = enc_pull()
        match step {
          Halt(cause) => {
            let found : Result[
              ChannelSchemaError[InErr],
              @Concurrent.Cause[Unit],
            ] = cause.find_error()
            match found {
              Ok(Schema(issue)) => input_schema_issue.val = Some(issue)
              _ => ()
            }
          }
          _ => ()
        }
        step
      }
    })
    let dec_ch : Channel[
      Out,
      @json.Json,
      ChannelSchemaError[OutErr],
      OutErr,
      OutDone,
      OutDone,
    ] = ChannelSchema::decode(
      output_schema,
      errors~,
      on_excess_property~,
      disable_checks~,
    )
    let pull = tracked_enc
      .pipe_to(inner)
      .pipe_to(dec_ch)
      .to_pull(scope, group, input)
    async fn() -> ChannelStep[Out, ChannelSchemaError[OutErr], OutDone] noraise {
      match pull() {
        Halt(cause) =>
          match input_schema_issue.val {
            Some(issue) => {
              input_schema_issue.val = None
              Halt(
                cause.map_error(err => {
                  match err {
                    Schema(out_issue) => ChannelSchemaError::Schema(out_issue)
                    Upstream(_) => ChannelSchemaError::Schema(issue)
                  }
                }),
              )
            }
            None => Halt(cause)
          }
        step => step
      }
    }
  })
}

///|
/// Wrap a bidirectional untyped-JSON `Channel` with `input_schema` encoding and
/// `output_schema` decoding (Effect v4 `ChannelSchema.duplexUnknown` parity).
pub fn[In, Out, OutErr, InErr, OutDone, InDone] ChannelSchema::duplex_unknown(
  inner : Channel[
    @json.Json,
    @json.Json,
    OutErr,
    ChannelSchemaError[InErr],
    OutDone,
    InDone,
  ],
  input_schema~ : @Schema.Schema[In],
  output_schema~ : @Schema.Schema[Out],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Channel[Out, In, ChannelSchemaError[OutErr], InErr, OutDone, InDone] {
  ChannelSchema::duplex(
    inner,
    input_schema~,
    output_schema~,
    errors~,
    on_excess_property~,
    disable_checks~,
  )
}

///|
/// Decode every `@json.Json` element in `self` with `schema`, mapping any
/// `@Schema.Issue` failure into the stream error channel via `on_error`.
pub fn[A, E] Stream::decode_schema(
  self : Stream[@json.Json, E],
  schema : @Schema.Schema[A],
  on_error~ : (@Schema.Issue) -> E,
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
  disable_checks~ : Bool = false,
) -> Stream[A, E] {
  let ch : Channel[A, @json.Json, E, E, Unit, Unit] = ChannelSchema::decode(
    schema,
    errors~,
    on_excess_property~,
    disable_checks~,
  ).map_error(err => {
    match err {
      Upstream(e) => e
      Schema(issue) => on_error(issue)
    }
  })
  self.pipe_through_channel(ch)
}

///|
/// Encode every typed element `A` in `self` into `@json.Json` using `schema`,
/// mapping any `@Schema.Issue` failure into the stream error channel via `on_error`.
pub fn[A, E] Stream::encode_schema(
  self : Stream[A, E],
  schema : @Schema.Schema[A],
  on_error~ : (@Schema.Issue) -> E,
  errors~ : @Schema.Errors = All,
  disable_checks~ : Bool = false,
) -> Stream[@json.Json, E] {
  let ch : Channel[@json.Json, A, E, E, Unit, Unit] = ChannelSchema::encode(
    schema,
    errors~,
    disable_checks~,
  ).map_error(err => {
    match err {
      Upstream(e) => e
      Schema(issue) => on_error(issue)
    }
  })
  self.pipe_through_channel(ch)
}
