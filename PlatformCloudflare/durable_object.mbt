///|
/// Cloudflare Durable Object identifier (`env.DO.idFromName(...)` / `newUniqueId()`).
#warnings("-struct_never_constructed")
pub struct CfDurableObjectId {
  priv raw : RawDoId
  hex : String
  name : String?
}

///|
/// Returns the hexadecimal string representation of this Durable Object ID.
pub fn CfDurableObjectId::to_string(self : CfDurableObjectId) -> String {
  self.hex
}

///|
/// Returns the original string name if constructed with `id_from_name`.
pub fn CfDurableObjectId::name(self : CfDurableObjectId) -> String? {
  self.name
}

///|
/// Cloudflare Durable Object namespace binding (`env.ROOMS`).
#warnings("-struct_never_constructed")
pub struct CfDurableObjectNamespace {
  priv raw : RawDoNamespace
  name : String
}

///|
/// Derives a deterministic `CfDurableObjectId` from a human-readable `name`.
pub fn CfDurableObjectNamespace::id_from_name(
  self : CfDurableObjectNamespace,
  name : String,
) -> CfDurableObjectId raise CfError {
  raw_do_id_from_name(self.raw, name)
}

///|
/// Parses a 64-character hex string into a `CfDurableObjectId`.
pub fn CfDurableObjectNamespace::id_from_string(
  self : CfDurableObjectNamespace,
  id_hex : String,
) -> CfDurableObjectId raise CfError {
  raw_do_id_from_string(self.raw, id_hex)
}

///|
/// Allocates a new globally unique `CfDurableObjectId`.
pub fn CfDurableObjectNamespace::new_unique_id(
  self : CfDurableObjectNamespace,
) -> CfDurableObjectId raise CfError {
  raw_do_new_unique_id(self.raw)
}

///|
/// Obtains an RPC/fetch stub targeting the Durable Object identified by `id`.
pub fn CfDurableObjectNamespace::get_stub(
  self : CfDurableObjectNamespace,
  id : CfDurableObjectId,
) -> CfDurableObjectStub raise CfError {
  { raw: raw_do_get_stub(self.raw, id), id, }
}

///|
/// RPC stub referencing a single Durable Object instance.
#warnings("-struct_never_constructed")
pub struct CfDurableObjectStub {
  priv raw : RawDoStub
  id : CfDurableObjectId
}

///|
/// Returns the `CfDurableObjectId` targeted by this stub.
pub fn CfDurableObjectStub::id(self : CfDurableObjectStub) -> CfDurableObjectId {
  self.id
}

///|
/// Wraps this Durable Object stub as a standard `@Http.HttpClient`.
pub fn CfDurableObjectStub::http_client(
  self : CfDurableObjectStub,
) -> @Http.HttpClient {
  @Http.HttpClient::make(async fn(req, _scope) noraise {
    raw_do_stub_http_request(self.raw, req)
  })
}

///|
/// Dispatches an `@Http.HttpServerRequest` directly to this Durable Object stub.
pub async fn CfDurableObjectStub::fetch(
  self : CfDurableObjectStub,
  req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, CfError] noraise {
  raw_do_stub_fetch(self.raw, req)
}

///|
/// Inside-object state handle (`ctx` in Durable Object constructor/fetch/alarm/websocket callbacks).
#warnings("-struct_never_constructed")
pub struct CfDurableObjectState {
  priv raw : RawDoState
}

///|
/// WebSocket managed by the Cloudflare WebSocket Hibernation API (`ctx.acceptWebSocket`).
#warnings("-struct_never_constructed")
pub struct CfHibernatedWebSocket {
  priv raw : RawWs
}

///|
/// Pops a Durable Object `ctx` stashed on `globalThis.__mbtCfBridge` under `id`.
pub fn CfDurableObjectState::from_handle_id(id : Int32) -> CfDurableObjectState {
  { raw: raw_do_state_take_bridge(id), }
}

///|
/// Returns the ID of the running Durable Object instance.
pub fn CfDurableObjectState::id(
  self : CfDurableObjectState,
) -> CfDurableObjectId raise CfError {
  raw_do_state_id(self.raw)
}

///|
/// Exposes `ctx.storage.sql` as `@SqlD1.DoSqliteHandle`.
pub fn CfDurableObjectState::sql(
  self : CfDurableObjectState,
) -> @SqlD1.DoSqliteHandle raise CfError {
  raw_do_state_sql(self.raw)
}

///|
/// Builds a `@SqlD1.DoSqliteClient` over `ctx.storage.sql`.
pub fn CfDurableObjectState::sql_client(
  self : CfDurableObjectState,
  config? : @SqlD1.DoSqliteConfig,
) -> @SqlD1.DoSqliteClient raise CfError {
  let handle = self.sql()
  let cfg = match config {
    Some(c) => c
    None => @SqlD1.DoSqliteConfig::make()
  }
  @SqlD1.DoSqliteClient::make(handle, config=cfg)
}

///|
/// Reads the currently scheduled Durable Object alarm timestamp in epoch milliseconds, if any.
pub async fn CfDurableObjectState::storage_get_alarm(
  self : CfDurableObjectState,
) -> @Concurrent.Outcome[Int64?, CfError] noraise {
  raw_do_get_alarm(self.raw)
}

///|
/// Schedules (or reschedules) the Durable Object alarm at `scheduled_time_ms` (epoch ms).
pub async fn CfDurableObjectState::storage_set_alarm(
  self : CfDurableObjectState,
  scheduled_time_ms : Int64,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_do_set_alarm(self.raw, scheduled_time_ms)
}

///|
/// Cancels any pending Durable Object alarm.
pub async fn CfDurableObjectState::storage_delete_alarm(
  self : CfDurableObjectState,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  raw_do_delete_alarm(self.raw)
}

///|
/// Accepts `ws` for Durable Object WebSocket Hibernation with optional lookup `tags`.
pub fn CfDurableObjectState::accept_websocket(
  self : CfDurableObjectState,
  ws : CfHibernatedWebSocket,
  tags~ : ArrayView[String] = [],
) -> Unit raise CfError {
  raw_do_accept_ws(self.raw, ws.raw, tags)
}

///|
/// Returns active hibernated WebSockets, optionally filtered by `tag`.
pub fn CfDurableObjectState::get_websockets(
  self : CfDurableObjectState,
  tag? : String,
) -> Array[CfHibernatedWebSocket] {
  raw_do_get_websockets(self.raw, tag).map(raw => { raw, })
}

///|
/// Pops a WebSocket instance stashed on `globalThis.__mbtCfBridge` under `id`.
pub fn CfHibernatedWebSocket::from_handle_id(
  id : Int32,
) -> CfHibernatedWebSocket {
  { raw: raw_ws_take_bridge(id), }
}

///|
/// Sends a UTF-8 text frame over a hibernated WebSocket.
pub fn CfHibernatedWebSocket::send_text(
  self : CfHibernatedWebSocket,
  text : String,
) -> @Concurrent.Outcome[Unit, CfError] {
  raw_ws_send_text(self.raw, text)
}

///|
/// Sends a binary frame over a hibernated WebSocket.
pub fn CfHibernatedWebSocket::send_bytes(
  self : CfHibernatedWebSocket,
  data : Bytes,
) -> @Concurrent.Outcome[Unit, CfError] {
  raw_ws_send_bytes(self.raw, data)
}

///|
/// Closes a hibernated WebSocket with status `code` and `reason`.
pub fn CfHibernatedWebSocket::close(
  self : CfHibernatedWebSocket,
  code~ : Int32 = 1000,
  reason~ : String = "",
) -> @Concurrent.Outcome[Unit, CfError] {
  raw_ws_close(self.raw, code, reason)
}

///|
/// Attaches persistent JSON metadata surviving WebSocket hibernation (`serializeAttachment`).
pub fn CfHibernatedWebSocket::serialize_attachment(
  self : CfHibernatedWebSocket,
  value : @json.Json,
) -> Unit raise CfError {
  raw_ws_serialize_attachment(self.raw, value)
}

///|
/// Reads previously attached JSON metadata across hibernation wakeups (`deserializeAttachment`).
pub fn CfHibernatedWebSocket::deserialize_attachment(
  self : CfHibernatedWebSocket,
) -> @json.Json? {
  raw_ws_deserialize_attachment(self.raw)
}
