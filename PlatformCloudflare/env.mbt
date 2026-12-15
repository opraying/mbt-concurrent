///|
/// Cloudflare Worker `env` binding container (`vars`, D1, R2, KV, Service Bindings, DO, Queues).
#warnings("-struct_never_constructed")
pub struct CfEnv {
  priv raw : RawEnv
}

///|
/// Cloudflare Worker `ctx` (`ExecutionContext`) with background task scheduling (`wait_until`).
#warnings("-struct_never_constructed")
pub struct CfExecutionContext {
  priv raw : RawCtx
}

///|
/// Edge request geolocation and TLS metadata (`request.cf`).
#derive(Eq, @debug.Debug)
pub(all) struct CfRequestMeta {
  colo : String?
  country : String?
  asn : Int32?
  city : String?
  region : String?
  timezone : String?
  http_protocol : String?
  tls_version : String?
}

///|
/// Empty request metadata placeholder when `request.cf` is absent.
pub fn CfRequestMeta::empty() -> CfRequestMeta {
  {
    colo: None,
    country: None,
    asn: None,
    city: None,
    region: None,
    timezone: None,
    http_protocol: None,
    tls_version: None,
  }
}

///|
/// Reads a plaintext environment variable from `env[name]`, ignoring non-string bindings.
pub fn CfEnv::get_var(self : CfEnv, name : String) -> String? {
  raw_env_get_var(self.raw, name)
}

///|
/// Extracts all plaintext string environment variables from `env`.
pub fn CfEnv::vars(self : CfEnv) -> Map[String, String] {
  raw_env_vars(self.raw)
}

///|
/// Resolves a D1 database binding handle (`env[name]`) and bridges it to `@SqlD1.D1Handle`.
pub fn CfEnv::d1(
  self : CfEnv,
  name~ : String = "DB",
) -> @SqlD1.D1Handle raise CfError {
  raw_env_take_d1(self.raw, name)
}

///|
/// Resolves a D1 database binding and constructs a ready-to-use `@SqlD1.D1Client`.
pub fn CfEnv::d1_client(
  self : CfEnv,
  name~ : String = "DB",
  config? : @SqlD1.D1Config,
) -> @SqlD1.D1Client raise CfError {
  let handle = self.d1(name~)
  let cfg = match config {
    Some(c) => c
    None => @SqlD1.D1Config::make(database_name=name)
  }
  @SqlD1.D1Client::make(handle, config=cfg)
}

///|
/// Resolves an R2 bucket binding (`env[name]`).
pub fn CfEnv::r2(self : CfEnv, name : String) -> R2Bucket raise CfError {
  { raw: raw_env_get_r2(self.raw, name), name, }
}

///|
/// Resolves a Workers KV namespace binding (`env[name]`).
pub fn CfEnv::kv(self : CfEnv, name : String) -> KvNamespace raise CfError {
  { raw: raw_env_get_kv(self.raw, name), name, }
}

///|
/// Resolves a Service Binding (`env[name]`) exposing `fetch()`.
pub fn CfEnv::service(self : CfEnv, name : String) -> CfFetcher raise CfError {
  { raw: raw_env_get_fetcher(self.raw, name), name, }
}

///|
/// Resolves the Cloudflare Static Assets binding (default `"ASSETS"`).
pub fn CfEnv::assets(
  self : CfEnv,
  name~ : String = "ASSETS",
) -> CfFetcher raise CfError {
  self.service(name)
}

///|
/// Resolves a Durable Object namespace binding (`env[name]`).
pub fn CfEnv::durable_object(
  self : CfEnv,
  name : String,
) -> CfDurableObjectNamespace raise CfError {
  { raw: raw_env_get_do_namespace(self.raw, name), name, }
}

///|
/// Resolves a Cloudflare Queues producer binding (`env[name]`).
pub fn CfEnv::queue(self : CfEnv, name : String) -> CfQueue raise CfError {
  { raw: raw_env_get_queue(self.raw, name), name, }
}

///|
/// Extends the Worker execution lifetime until `task` settles without blocking the response.
pub fn CfExecutionContext::wait_until(
  self : CfExecutionContext,
  task : async () -> Unit noraise,
) -> Unit {
  raw_ctx_wait_until(self.raw, task)
}

///|
/// Instructs Cloudflare to fail open to the origin server if an uncaught error escapes.
pub fn CfExecutionContext::pass_through_on_exception(
  self : CfExecutionContext,
) -> Unit {
  raw_ctx_pass_through(self.raw)
}
