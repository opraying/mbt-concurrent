///|
#warnings("-struct_never_constructed")
priv struct RawDoId {
  _unit : Unit
}

///|
#warnings("-struct_never_constructed")
priv struct RawDoNamespace {
  _unit : Unit
}

///|
#warnings("-struct_never_constructed")
priv struct RawDoStub {
  _unit : Unit
}

///|
#warnings("-struct_never_constructed")
priv struct RawDoState {
  _unit : Unit
}

///|
#warnings("-struct_never_constructed")
priv struct RawWs {
  _unit : Unit
}

///|
fn raw_env_get_do_namespace(
  _env : RawEnv,
  _name : String,
) -> RawDoNamespace raise CfError {
  raise cf_unsupported("CfEnv::durable_object")
}

///|
fn raw_do_id_from_name(
  _ns : RawDoNamespace,
  _name : String,
) -> CfDurableObjectId raise CfError {
  raise cf_unsupported("CfDurableObjectNamespace::id_from_name")
}

///|
fn raw_do_id_from_string(
  _ns : RawDoNamespace,
  _hex : String,
) -> CfDurableObjectId raise CfError {
  raise cf_unsupported("CfDurableObjectNamespace::id_from_string")
}

///|
fn raw_do_new_unique_id(
  _ns : RawDoNamespace,
) -> CfDurableObjectId raise CfError {
  raise cf_unsupported("CfDurableObjectNamespace::new_unique_id")
}

///|
fn raw_do_get_stub(
  _ns : RawDoNamespace,
  id : CfDurableObjectId,
) -> RawDoStub raise CfError {
  ignore(id.raw)
  raise cf_unsupported("CfDurableObjectNamespace::get_stub")
}

///|
#warnings("-unused_async")
async fn raw_do_stub_http_request(
  _stub : RawDoStub,
  req : @Http.HttpClientRequest,
) -> @Concurrent.Outcome[@Http.HttpClientResponse, @Http.HttpClientError] noraise {
  Failure(
    @Http.HttpClientError::TransportError(
      method_=req.http_method,
      url=req.url_string(),
      description="DurableObjectStub requires target=js",
    ),
  )
}

///|
#warnings("-unused_async")
async fn raw_do_stub_fetch(
  _stub : RawDoStub,
  _req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, CfError] noraise {
  Failure(cf_unsupported("CfDurableObjectStub::fetch"))
}

///|
fn raw_do_state_take_bridge(_id : Int32) -> RawDoState {
  { _unit: (), }
}

///|
fn raw_do_state_id(_state : RawDoState) -> CfDurableObjectId raise CfError {
  raise cf_unsupported("CfDurableObjectState::id")
}

///|
fn raw_do_state_sql(_state : RawDoState) -> @SqlD1.DoSqliteHandle raise CfError {
  raise cf_unsupported("CfDurableObjectState::sql")
}

///|
#warnings("-unused_async")
async fn raw_do_get_alarm(
  _state : RawDoState,
) -> @Concurrent.Outcome[Int64?, CfError] noraise {
  Failure(cf_unsupported("CfDurableObjectState::storage_get_alarm"))
}

///|
#warnings("-unused_async")
async fn raw_do_set_alarm(
  _state : RawDoState,
  _ms : Int64,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("CfDurableObjectState::storage_set_alarm"))
}

///|
#warnings("-unused_async")
async fn raw_do_delete_alarm(
  _state : RawDoState,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("CfDurableObjectState::storage_delete_alarm"))
}

///|
fn raw_do_accept_ws(
  _state : RawDoState,
  _ws : RawWs,
  _tags : ArrayView[String],
) -> Unit raise CfError {
  raise cf_unsupported("CfDurableObjectState::accept_websocket")
}

///|
fn raw_do_get_websockets(_state : RawDoState, _tag : String?) -> Array[RawWs] {
  []
}

///|
fn raw_ws_take_bridge(_id : Int32) -> RawWs {
  { _unit: (), }
}

///|
fn raw_ws_send_text(
  _ws : RawWs,
  _text : String,
) -> @Concurrent.Outcome[Unit, CfError] {
  Failure(cf_unsupported("CfHibernatedWebSocket::send_text"))
}

///|
fn raw_ws_send_bytes(
  _ws : RawWs,
  _data : Bytes,
) -> @Concurrent.Outcome[Unit, CfError] {
  Failure(cf_unsupported("CfHibernatedWebSocket::send_bytes"))
}

///|
fn raw_ws_close(
  _ws : RawWs,
  _code : Int32,
  _reason : String,
) -> @Concurrent.Outcome[Unit, CfError] {
  Failure(cf_unsupported("CfHibernatedWebSocket::close"))
}

///|
fn raw_ws_serialize_attachment(
  _ws : RawWs,
  _value : @json.Json,
) -> Unit raise CfError {
  raise cf_unsupported("CfHibernatedWebSocket::serialize_attachment")
}

///|
fn raw_ws_deserialize_attachment(_ws : RawWs) -> @json.Json? {
  None
}
