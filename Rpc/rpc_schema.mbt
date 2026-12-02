/// - **Overlay**: builder-values — RPC stream schema markers and client-abort interruption annotations.

///|
/// Schema marker for RPC streaming responses, holding the element success schema
/// and stream error schema used to encode and decode stream chunks (Effect `RpcSchema.Stream`).
pub struct StreamSchema[A, E] {
  success : @Schema.Schema[A]
  error : @Schema.Schema[E]
}

///|
/// Construct a `StreamSchema[A, E]` from element success and stream error schemas.
pub fn[A, E] StreamSchema::make(
  success~ : @Schema.Schema[A],
  error~ : @Schema.Schema[E],
) -> StreamSchema[A, E] {
  { success, error, }
}

///|
/// Access the element success schema of this stream schema.
pub fn[A, E] StreamSchema::success_schema(
  self : StreamSchema[A, E],
) -> @Schema.Schema[A] {
  self.success
}

///|
/// Access the stream error schema of this stream schema.
pub fn[A, E] StreamSchema::error_schema(
  self : StreamSchema[A, E],
) -> @Schema.Schema[E] {
  self.error
}

///|
/// Result schema descriptor distinguishing unary RPC responses from streaming
/// RPC responses.
pub(all) enum RpcResultSchema[A, E] {
  Unary(@Schema.Schema[A], @Schema.Schema[E])
  Streaming(StreamSchema[A, E])
}

///|
/// Namespace marker for `RpcSchema` constructors, guards, and client-abort
/// annotations (Effect `RpcSchema`).
pub(all) struct RpcSchema {}

///|
/// Create a `StreamSchema[A, E]` marker for streaming RPC responses.
pub fn[A, E] RpcSchema::stream(
  success~ : @Schema.Schema[A],
  error~ : @Schema.Schema[E],
) -> StreamSchema[A, E] {
  { success, error, }
}

///|
/// Create a `Streaming` `RpcResultSchema[A, E]` marker.
pub fn[A, E] RpcSchema::stream_schema(
  success~ : @Schema.Schema[A],
  error~ : @Schema.Schema[E],
) -> RpcResultSchema[A, E] {
  Streaming({ success, error, })
}

///|
/// Returns `true` when `schema` represents an RPC streaming response.
pub fn[A, E] RpcSchema::is_stream_schema(
  schema : RpcResultSchema[A, E],
) -> Bool {
  schema is Streaming(_)
}

///|
/// Extract the element success and error `StreamSchema` if `schema` is a stream schema.
pub fn[A, E] RpcSchema::get_stream_schemas(
  schema : RpcResultSchema[A, E],
) -> StreamSchema[A, E]? {
  match schema {
    Streaming(s) => Some(s)
    Unary(_, _) => None
  }
}

///|
let client_abort_service_tag : @Layer.ServiceTag[Bool] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcSchema/ClientAbort",
)

///|
/// Service tag marking interruptions that originated from a remote RPC client abort.
pub fn RpcSchema::client_abort_tag() -> @Layer.ServiceTag[Bool] {
  client_abort_service_tag
}

///|
/// Canonical `CancelReason` used when a remote RPC client aborts an in-flight request.
pub fn RpcSchema::client_abort_reason() -> @Concurrent.CancelReason {
  UserRequested("ClientAbort")
}
