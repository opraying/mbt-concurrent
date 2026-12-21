/// - **Overlay**: builder-values — Schema-typed unary and streaming RPC procedure definitions, wrappers, and annotations.

///|
/// Wrapper carrying RPC server execution options (`fork` for concurrent handler
/// execution, `uninterruptible` to mask client cancellation) (Effect `Rpc.Wrapper`).
#derive(Eq, @debug.Debug)
pub struct RpcWrapper[A] {
  value : A
  fork : Bool
  uninterruptible : Bool
}

///|
/// Schema-typed RPC procedure definition (Effect `Rpc.Rpc`), supporting both
/// unary (`Rpc::make`) and streaming (`Rpc::make_stream`) procedures.
pub struct Rpc[Req, Res, Err] {
  tag : String
  payload_schema : @Schema.Schema[Req]
  success_schema : @Schema.Schema[Res]
  error_schema : @Schema.Schema[Err]
  defect_schema : @Schema.Schema[@Concurrent.Defect]?
  is_stream : Bool
  middlewares : Array[RpcMiddleware]
  annotations : @Layer.Context
}

///|
/// Type-erased RPC procedure descriptor stored inside an `RpcGroup` and inspected
/// by `RpcServer` and `OpenRpc`.
pub struct RpcDef {
  tag : String
  is_stream : Bool
  payload_json_schema : () -> @Schema.JsonSchemaDocument
  success_json_schema : () -> @Schema.JsonSchemaDocument
  error_json_schema : () -> @Schema.JsonSchemaDocument
  middlewares : Array[RpcMiddleware]
  annotations : @Layer.Context
  priv payload_layout : () -> @Encoding.BinaryLayout
  priv success_layout : () -> @Encoding.BinaryLayout
  priv defect_layout : () -> @Encoding.BinaryLayout
}

///|
/// Return a copy of this `RpcDef` with `prefix` prepended to its tag.
pub fn RpcDef::prefix(self : RpcDef, prefix : String) -> RpcDef {
  { ..self, tag: prefix + self.tag, }
}

///|
/// Return a copy of this `RpcDef` with `mw` appended to its middleware stack.
pub fn RpcDef::middleware(self : RpcDef, mw : RpcMiddleware) -> RpcDef {
  let mws = self.middlewares.copy()
  mws.push(mw)
  { ..self, middlewares: mws, }
}

///|
/// Return a copy of this `RpcDef` with an annotation added to its context.
pub fn[S] RpcDef::annotate(
  self : RpcDef,
  tag : @Layer.ServiceTag[S],
  value : S,
) -> RpcDef {
  { ..self, annotations: self.annotations.add(tag, value), }
}

///|
/// Return a copy of this `RpcDef` with merged annotations.
pub fn RpcDef::annotate_merge(self : RpcDef, extra : @Layer.Context) -> RpcDef {
  { ..self, annotations: self.annotations.merge(extra), }
}

///|
/// Define a unary `@Schema`-typed RPC procedure (Effect `Rpc.make`).
pub fn[Req, Res, Err] Rpc::make(
  tag : String,
  payload~ : @Schema.Schema[Req],
  success~ : @Schema.Schema[Res],
  error~ : @Schema.Schema[Err],
  defect? : @Schema.Schema[@Concurrent.Defect],
) -> Rpc[Req, Res, Err] {
  {
    tag,
    payload_schema: payload,
    success_schema: success,
    error_schema: error,
    defect_schema: defect,
    is_stream: false,
    middlewares: [],
    annotations: @Layer.Context::empty(),
  }
}

///|
/// Define a streaming `@Schema`-typed RPC procedure returning `@Stream.Stream[Res, Err]`.
pub fn[Req, Res, Err] Rpc::make_stream(
  tag : String,
  payload~ : @Schema.Schema[Req],
  success~ : @Schema.Schema[Res],
  error~ : @Schema.Schema[Err],
  defect? : @Schema.Schema[@Concurrent.Defect],
) -> Rpc[Req, Res, Err] {
  {
    tag,
    payload_schema: payload,
    success_schema: success,
    error_schema: error,
    defect_schema: defect,
    is_stream: true,
    middlewares: [],
    annotations: @Layer.Context::empty(),
  }
}

///|
/// Define a streaming RPC procedure from a `StreamSchema[Res, Err]` marker.
pub fn[Req, Res, Err] Rpc::from_stream_schema(
  tag : String,
  payload~ : @Schema.Schema[Req],
  stream~ : StreamSchema[Res, Err],
  defect? : @Schema.Schema[@Concurrent.Defect],
) -> Rpc[Req, Res, Err] {
  Rpc::make_stream(
    tag,
    payload~,
    success=stream.success,
    error=stream.error,
    defect?,
  )
}

///|
/// Define an RPC procedure from an explicit `RpcResultSchema[Res, Err]`
/// distinguishing unary vs streaming responses (Effect `Rpc.custom`).
pub fn[Req, Res, Err] Rpc::custom(
  tag : String,
  payload~ : @Schema.Schema[Req],
  result~ : RpcResultSchema[Res, Err],
  defect? : @Schema.Schema[@Concurrent.Defect],
) -> Rpc[Req, Res, Err] {
  match result {
    Unary(success, error) => Rpc::make(tag, payload~, success~, error~, defect?)
    Streaming(stream) =>
      Rpc::from_stream_schema(tag, payload~, stream~, defect?)
  }
}

///|
/// Return a copy of this RPC configured with a custom `@Concurrent.Defect`
/// wire schema used by `exit_schema`, `RpcServer`, and `RpcClient`.
pub fn[Req, Res, Err] Rpc::with_defect_schema(
  self : Rpc[Req, Res, Err],
  defect : @Schema.Schema[@Concurrent.Defect],
) -> Rpc[Req, Res, Err] {
  { ..self, defect_schema: Some(defect), }
}

///|
/// Returns `true` when `self` is a streaming RPC procedure.
pub fn[Req, Res, Err] Rpc::is_streaming(self : Rpc[Req, Res, Err]) -> Bool {
  self.is_stream
}

///|
/// Return a copy of this RPC with `prefix` prepended to its tag.
pub fn[Req, Res, Err] Rpc::prefix(
  self : Rpc[Req, Res, Err],
  prefix : String,
) -> Rpc[Req, Res, Err] {
  { ..self, tag: prefix + self.tag, }
}

///|
/// Attach a server `RpcMiddleware` to this RPC procedure.
pub fn[Req, Res, Err] Rpc::middleware(
  self : Rpc[Req, Res, Err],
  mw : RpcMiddleware,
) -> Rpc[Req, Res, Err] {
  let mws = self.middlewares.copy()
  mws.push(mw)
  { ..self, middlewares: mws, }
}

///|
/// Attach a typed annotation value to this RPC procedure.
pub fn[Req, Res, Err, S] Rpc::annotate(
  self : Rpc[Req, Res, Err],
  tag : @Layer.ServiceTag[S],
  value : S,
) -> Rpc[Req, Res, Err] {
  { ..self, annotations: self.annotations.add(tag, value), }
}

///|
/// Merge a `@Layer.Context` of annotations into this RPC procedure.
pub fn[Req, Res, Err] Rpc::annotate_merge(
  self : Rpc[Req, Res, Err],
  extra : @Layer.Context,
) -> Rpc[Req, Res, Err] {
  { ..self, annotations: self.annotations.merge(extra), }
}

///|
/// Erase the `Req`/`Res`/`Err` type parameters into an `RpcDef` suitable for
/// storing in an `RpcGroup` or generating OpenRPC documentation.
pub fn[Req, Res, Err] Rpc::to_def(self : Rpc[Req, Res, Err]) -> RpcDef {
  let payload_s = self.payload_schema
  let success_s = self.success_schema
  let error_s = self.error_schema
  let defect_s = self.defect_schema
  {
    tag: self.tag,
    is_stream: self.is_stream,
    payload_json_schema: () => {
      payload_s.to_json_schema_document(on_excess_property=Reject)
    },
    success_json_schema: () => {
      success_s.to_json_schema_document(on_excess_property=Reject)
    },
    error_json_schema: () => {
      error_s.to_json_schema_document(on_excess_property=Reject)
    },
    middlewares: self.middlewares.copy(),
    annotations: self.annotations,
    payload_layout: () => @Encoding.BinaryLayout::from_schema(payload_s),
    success_layout: () => @Encoding.BinaryLayout::from_schema(success_s),
    defect_layout: () => {
      match defect_s {
        Some(ds) => @Encoding.BinaryLayout::from_schema(ds)
        None => @Encoding.BinaryLayout::json()
      }
    },
  }
}

///|
/// Build a `@Schema.Schema` encoding and decoding `@Concurrent.Exit[Res, Err]`
/// in Effect-v4 `ExitEncoded` wire format (Effect `Rpc.exitSchema`).
pub fn[Req, Res, Err] Rpc::exit_schema(
  self : Rpc[Req, Res, Err],
) -> @Schema.Schema[@Concurrent.Exit[Res, Err]] {
  let success_s = self.success_schema
  let error_s = self.error_schema
  let defect_s = self.defect_schema
  @Schema.Schema::declare_(
    expected="RpcExit",
    decode=fn(raw : Json) -> @Concurrent.Exit[Res, Err] raise {
      match ExitEncoded::from_json(raw) {
        Err(msg) => fail(msg)
        Ok(Hole(_)) => fail("RpcExit: undecoded binary exit")
        Ok(Success(v)) => @Concurrent.Exit::succeed(success_s.decode(v))
        Ok(Failure(entries)) => {
          let reasons : Array[@Concurrent.Reason[Err]] = []
          for entry in entries {
            match entry {
              Fail(e_json) => reasons.push(Fail(error_s.decode(e_json)))
              Die(d_json) =>
                match defect_s {
                  Some(ds) => reasons.push(Die(ds.decode(d_json)))
                  None =>
                    reasons.push(
                      Die({
                        message: json_to_message(d_json),
                        location: "Rpc::exit_schema",
                      }),
                    )
                }
              Interrupt(_) =>
                reasons.push(Interrupt(UserRequested("RemoteInterrupted")))
            }
          }
          @Concurrent.Exit::fail_cause({ reasons, })
        }
      }
    },
    encode=fn(exit : @Concurrent.Exit[Res, Err]) -> Json raise {
      match exit {
        ExitSuccess(v) => ExitEncoded::Success(success_s.encode(v)).to_json()
        ExitFailure(cause) => {
          let entries : Array[CauseEntryEncoded] = []
          for r in cause.reasons {
            match r {
              Fail(e) => entries.push(Fail(error_s.encode(e)))
              Die(d) =>
                match defect_s {
                  Some(ds) => entries.push(Die(ds.encode(d)))
                  None => entries.push(Die(Json::string(d.to_string())))
                }
              Interrupt(_) => entries.push(Interrupt(None))
              Cleanup(cf) => entries.push(Die(Json::string(cf.to_string())))
            }
          }
          ExitEncoded::Failure(entries).to_json()
        }
      }
    },
  )
}

///|
fn json_to_message(j : Json) -> String {
  match j {
    String(s) => s
    other => other.stringify()
  }
}

///|
/// Returns `true` when `wrapper` carries non-default execution flags (`fork` or
/// `uninterruptible`) (Effect `Rpc.isWrapper`).
pub fn[A] Rpc::is_wrapper(wrapper : RpcWrapper[A]) -> Bool {
  wrapper.fork || wrapper.uninterruptible
}

///|
/// Wrap a handler result with explicit server execution options (`fork` and/or
/// `uninterruptible`) (Effect `Rpc.wrap`).
pub fn[A] Rpc::wrap(
  value : A,
  fork~ : Bool = false,
  uninterruptible~ : Bool = false,
) -> RpcWrapper[A] {
  { value, fork, uninterruptible, }
}

///|
/// Unwrap the inner value of an `RpcWrapper[A]` (Effect `Rpc.unwrap`).
pub fn[A] Rpc::unwrap(wrapper : RpcWrapper[A]) -> A {
  wrapper.value
}

///|
/// Map the value inside an `RpcWrapper[A]` while preserving `fork` and
/// `uninterruptible` options (Effect `Rpc.wrapMap`).
pub fn[A, B] Rpc::wrap_map(
  wrapper : RpcWrapper[A],
  f : (A) -> B,
) -> RpcWrapper[B] {
  {
    value: f(wrapper.value),
    fork: wrapper.fork,
    uninterruptible: wrapper.uninterruptible,
  }
}

///|
/// Wrap a handler value to request concurrent (`fork`) execution on the server
/// (Effect `Rpc.fork`).
pub fn[A] Rpc::fork(value : A) -> RpcWrapper[A] {
  { value, fork: true, uninterruptible: false, }
}

///|
/// Wrap a handler value to request uninterruptible execution on the server
/// (Effect `Rpc.uninterruptible`).
pub fn[A] Rpc::uninterruptible(value : A) -> RpcWrapper[A] {
  { value, fork: false, uninterruptible: true, }
}
