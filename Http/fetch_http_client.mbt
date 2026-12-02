/// - **Overlay**: raii-async — Live HTTP client layer alias matching Effect FetchHttpClient.

///|
/// Fetch-style HTTP client layer namespace (Effect FetchHttpClient).
pub(all) struct FetchHttpClient {}

///|
/// Layer providing the live HTTP client under `HttpClient::tag()`
/// (Effect FetchHttpClient.layer).
pub fn[E] FetchHttpClient::layer(headers? : Headers) -> @Layer.Layer[E] {
  HttpClient::layer_live(headers?)
}
