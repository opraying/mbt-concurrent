///|
/// Cloudflare Cron Trigger event payload passed to `scheduled(event, env, ctx)`.
#warnings("-struct_never_constructed")
pub struct CfScheduledEvent {
  cron : String
  scheduled_time_ms : Int64
  priv no_retry_fn : () -> Unit
}

///|
/// Marks this Cron trigger execution so Cloudflare will not retry on failure (`event.noRetry()`).
pub fn CfScheduledEvent::no_retry(self : CfScheduledEvent) -> Unit {
  (self.no_retry_fn)()
}

///|
/// Cloudflare Workers entrypoint registration helper bridging `fetch`, `scheduled`, and `queue` handlers.
pub(all) struct CfWorker {}

///|
/// Registers the Worker `fetch(request, env, ctx)` handler under `global_name` (default `"__mbt_cf_fetch"`).
/// Enforces `max_body_bytes` (default 10 MiB, returning HTTP 413), rejects unrecognized HTTP methods with 405,
/// handles null-body statuses (101/204/205/304), and streams `StreamBody` via backpressured `ReadableStream`.
pub fn CfWorker::serve_fetch(
  global_name~ : String = "__mbt_cf_fetch",
  max_body_bytes~ : Int64 = 10_485_760L,
  handler : async (
    @Http.HttpServerRequest,
    CfEnv,
    CfExecutionContext,
    CfRequestMeta,
  ) -> @Http.HttpServerResponse noraise,
) -> Unit {
  raw_serve_fetch(global_name, max_body_bytes, handler)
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
