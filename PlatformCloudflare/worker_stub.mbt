///|
fn raw_serve_fetch(
  _global_name : String,
  _max_body_bytes : Int64,
  _handler : async (
    @Http.HttpServerRequest,
    CfEnv,
    CfExecutionContext,
    CfRequestMeta,
  ) -> @Http.HttpServerResponse noraise,
) -> Unit {
  ()
}

///|
fn raw_serve_scheduled(
  _global_name : String,
  _handler : async (CfScheduledEvent, CfEnv, CfExecutionContext) -> Unit noraise,
) -> Unit {
  ()
}

///|
fn raw_serve_queue(
  _global_name : String,
  _handler : async (CfMessageBatch, CfEnv, CfExecutionContext) -> Unit noraise,
) -> Unit {
  ()
}
