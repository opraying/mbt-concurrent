///|
#warnings("-struct_never_constructed")
priv struct RawFetcher {
  _unit : Unit
}

///|
fn raw_env_get_fetcher(
  _env : RawEnv,
  _name : String,
) -> RawFetcher raise CfError {
  raise cf_unsupported("CfEnv::service")
}

///|
#warnings("-unused_async")
async fn raw_fetcher_http_request(
  _fetcher : RawFetcher,
  req : @Http.HttpClientRequest,
) -> @Concurrent.Outcome[@Http.HttpClientResponse, @Http.HttpClientError] noraise {
  Failure(
    @Http.HttpClientError::TransportError(
      method_=req.http_method,
      url=req.url_string(),
      description="Cloudflare CfFetcher requires target=js",
    ),
  )
}

///|
#warnings("-unused_async")
async fn raw_fetcher_forward_server_req(
  _fetcher : RawFetcher,
  _binding_name : String,
  _req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, CfError] noraise {
  Failure(cf_unsupported("CfFetcher::forward_request"))
}
