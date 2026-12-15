///|
/// Typed error hierarchy for Cloudflare Workers bindings, runtime adapters, and Access auth.
#derive(Eq, @debug.Debug)
pub(all) suberror CfError {
  Unsupported(op~ : String, message~ : String)
  BindingNotFound(name~ : String)
  BindingError(binding~ : String, message~ : String)
  R2Error(message~ : String)
  KvError(message~ : String)
  CacheError(message~ : String)
  JwtError(message~ : String)
  DurableObjectError(message~ : String)
  QueueError(message~ : String)
  HttpError(message~ : String)
}

///|
/// Returns a concise human-readable description of `CfError`.
pub fn CfError::message(self : CfError) -> String {
  match self {
    Unsupported(op~, message~) => "unsupported (" + op + "): " + message
    BindingNotFound(name~) => "Cloudflare binding not found: " + name
    BindingError(binding~, message~) =>
      "Cloudflare binding '" + binding + "' error: " + message
    R2Error(message~) => "R2 error: " + message
    KvError(message~) => "KV error: " + message
    CacheError(message~) => "Cache API error: " + message
    JwtError(message~) => "CF Access JWT error: " + message
    DurableObjectError(message~) => "Durable Object error: " + message
    QueueError(message~) => "Queue error: " + message
    HttpError(message~) => "HTTP bridge error: " + message
  }
}

///|
/// Returns the string description of `CfError`.
pub fn CfError::to_string(self : CfError) -> String {
  self.message()
}

///|
pub impl Show for CfError with fn output(self, logger) {
  logger.write_string(self.message())
}
