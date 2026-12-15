///|
/// Cloudflare `Fetcher` binding (`env.BACKEND` Service Binding or `env.ASSETS` static asset fetcher).
#warnings("-struct_never_constructed")
pub struct CfFetcher {
  priv raw : RawFetcher
  name : String
}

///|
/// Wraps this Service Binding into a standard `@Http.HttpClient` for RPC/fetch reuse.
pub fn CfFetcher::http_client(self : CfFetcher) -> @Http.HttpClient {
  @Http.HttpClient::make(async fn(req, _scope) noraise {
    raw_fetcher_http_request(self.raw, req)
  })
}

///|
/// Provides `@Http.HttpClient::tag()` backed by this `CfFetcher`.
pub fn[E] CfFetcher::http_client_layer(self : CfFetcher) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(@Http.HttpClient::tag(), self.http_client())
}

///|
/// Forwards an incoming `@Http.HttpServerRequest` (e.g. to `env.ASSETS` or an upstream service)
/// and converts the resulting Web `Response` into an `@Http.HttpServerResponse`.
pub async fn CfFetcher::forward_request(
  self : CfFetcher,
  req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, CfError] noraise {
  raw_fetcher_forward_server_req(self.raw, self.name, req)
}
