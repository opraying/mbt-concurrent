///|
#warnings("-struct_never_constructed")
priv struct RawQueue {
  _unit : Unit
}

///|
fn raw_env_get_queue(_env : RawEnv, _name : String) -> RawQueue raise CfError {
  raise cf_unsupported("CfEnv::queue")
}

///|
#warnings("-unused_async")
async fn raw_queue_send(
  _q : RawQueue,
  _body : @json.Json,
  _content_type : String,
  _delay_seconds : Int32?,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("CfQueue::send"))
}

///|
#warnings("-unused_async")
async fn raw_queue_send_bytes(
  _q : RawQueue,
  _data : Bytes,
  _delay_seconds : Int32?,
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("CfQueue::send_bytes"))
}

///|
#warnings("-unused_async")
async fn raw_queue_send_batch(
  _q : RawQueue,
  _items : ArrayView[CfQueueSendItem],
) -> @Concurrent.Outcome[Unit, CfError] noraise {
  Failure(cf_unsupported("CfQueue::send_batch"))
}
