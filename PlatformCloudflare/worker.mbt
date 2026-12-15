///|
/// Cloudflare Cron Trigger event payload passed to `scheduled(event, env, ctx)`.
#derive(Eq, @debug.Debug)
#warnings("-struct_never_constructed")
pub(all) struct CfScheduledEvent {
  cron : String
  scheduled_time_ms : Int64
  no_retry : Bool
}

///|
/// Cloudflare Workers entrypoint registration helper bridging `fetch`, `scheduled`, and `queue` handlers.
pub(all) struct CfWorker {}

///|
/// Registers the Worker `fetch(request, env, ctx)` handler under `global_name` (default `"__mbt_cf_fetch"`).
/// Converts incoming Web `Request` + `request.cf` metadata into `@Http.HttpServerRequest` and streams
/// `@Http.HttpBody::StreamBody` responses cleanly as Web `ReadableStream`s.
pub fn CfWorker::serve_fetch(
  global_name~ : String = "__mbt_cf_fetch",
  handler : async (
    @Http.HttpServerRequest,
    CfEnv,
    CfExecutionContext,
    CfRequestMeta,
  ) -> @Http.HttpServerResponse noraise,
) -> Unit {
  raw_serve_fetch(global_name, handler)
}

///|
/// Registers the Worker `scheduled(event, env, ctx)` handler under `global_name` (default `"__mbt_cf_scheduled"`).
pub fn CfWorker::serve_scheduled(
  global_name~ : String = "__mbt_cf_scheduled",
  handler : async (CfScheduledEvent, CfEnv, CfExecutionContext) -> Unit noraise,
) -> Unit {
  raw_serve_scheduled(global_name, handler)
}

///|
/// Registers the Worker `queue(batch, env, ctx)` handler under `global_name` (default `"__mbt_cf_queue"`).
pub fn CfWorker::serve_queue(
  global_name~ : String = "__mbt_cf_queue",
  handler : async (CfMessageBatch, CfEnv, CfExecutionContext) -> Unit noraise,
) -> Unit {
  raw_serve_queue(global_name, handler)
}

///|
/// Builds a synchronous wall `@Concurrent.Clock` using `@Async.AsyncClock::live()`.
pub fn CfWorker::clock() -> @Concurrent.Clock {
  @Async.AsyncClock::live().as_clock()
}
