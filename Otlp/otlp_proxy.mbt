/// - **Overlay**: raii-async — OTLP/HTTP reverse proxy mounting `/v1/{traces,logs,metrics}` routes onto an `@Http.HttpRouter` (Effect `observability/OtlpProxy`).

///|
/// OTLP telemetry signal handled by `OtlpProxy` (Effect `OtlpProxy.Signal`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum OtlpSignal {
  /// Trace spans signal (`/v1/traces`).
  Traces
  /// Log records signal (`/v1/logs`).
  Logs
  /// Metrics signal (`/v1/metrics`).
  Metrics
}

///|
/// Return the lowercase wire path name for this signal (`"traces"`, `"logs"`,
/// or `"metrics"`).
pub fn OtlpSignal::as_str(self : OtlpSignal) -> String {
  match self {
    Traces => "traces"
    Logs => "logs"
    Metrics => "metrics"
  }
}

///|
fn OtlpSignal::env_key(self : OtlpSignal) -> String {
  match self {
    Traces => "TRACES"
    Logs => "LOGS"
    Metrics => "METRICS"
  }
}

///|
/// Format an `OtlpSignal` for display/debugging.
pub fn OtlpSignal::output(self : OtlpSignal, logger : &Logger) -> Unit {
  logger.write_string(self.as_str())
}

///|
pub impl Show for OtlpSignal with fn output(self, logger) {
  self.output(logger)
}

///|
/// OTLP/HTTP reverse proxy namespace for mounting browser-facing OTLP routes
/// onto an `@Http.HttpRouter` and forwarding payloads to an OpenTelemetry
/// Collector or vendor endpoint (Effect `observability/OtlpProxy`).
pub(all) struct OtlpProxy {}

///|
let otlp_proxy_default_max_body_size : Int64 = 10L * 1024L * 1024L

///|
fn otlp_proxy_is_supported_content_type(content_type : String?) -> Bool {
  match content_type {
    None => false
    Some(raw) => {
      let media = match raw.split_once(";") {
        Some((head, _)) => otlp_trim(head.to_owned()).to_lower()
        None => otlp_trim(raw).to_lower()
      }
      media == "application/json" || media == "application/x-protobuf"
    }
  }
}

///|
fn otlp_proxy_parse_content_length(content_length : String?) -> Int64? {
  match content_length {
    None => None
    Some(raw) => {
      let s = otlp_trim(raw)
      if s.is_empty() {
        return None
      }
      let mut acc : Int64 = 0L
      let max_div_10 : Int64 = 922337203685477580L
      for ch in s {
        let code = ch.to_int()
        if code < '0'.to_int() || code > '9'.to_int() {
          return None
        }
        let digit = (code - '0'.to_int()).to_int64()
        if acc > max_div_10 || (acc == max_div_10 && digit > 7L) {
          acc = 9223372036854775807L
        } else {
          acc = acc * 10L + digit
        }
      }
      Some(acc)
    }
  }
}

///|
fn otlp_proxy_to_server_response(
  response : @Http.HttpClientResponse,
  body : Bytes,
) -> @Http.HttpServerResponse {
  let mut headers = @Http.Headers::empty()
  match response.headers.get("retry-after") {
    Some(ra) => headers = headers.set("retry-after", ra)
    None => ()
  }
  if body.length() == 0 {
    @Http.HttpServerResponse::empty(status=response.status, headers~)
  } else {
    match response.headers.get("content-type") {
      Some(ct) => {
        headers = headers.set("content-type", ct)
        @Http.HttpServerResponse::uint8_array(
          body,
          status=response.status,
          headers~,
          content_type=ct,
        )
      }
      None =>
        @Http.HttpServerResponse::uint8_array(
          body,
          status=response.status,
          headers~,
        )
    }
  }
}

///|
let otlp_proxy_default_max_response_body_size : Int64 = 10L * 1024L * 1024L

///|
fn make_otlp_proxy_handler(
  client : @Http.HttpClient,
  target_url : String,
  configured_headers : @Http.Headers,
  max_body_size : Int64,
  max_response_body_size : Int64,
  timeout : @Concurrent.Duration,
  clock : @Async.AsyncClock,
) -> @Http.HttpApp {
  async fn(request) {
    let raw_content_type = match request.headers.get("content-type") {
      Some(ct) if otlp_proxy_is_supported_content_type(Some(ct)) => ct
      _ => return Success(@Http.HttpServerResponse::empty(status=415))
    }
    match
      otlp_proxy_parse_content_length(request.headers.get("content-length")) {
      Some(declared) if declared > max_body_size =>
        return Success(@Http.HttpServerResponse::empty(status=413))
      _ => ()
    }
    let req_buf = Buffer()
    let mut req_total : Int64 = 0L
    let mut req_too_large = false
    let req_read = request
      .stream()
      .run_for_each_while(chunk => {
        let len = chunk.length().to_int64()
        if max_body_size < 0L || len > max_body_size - req_total {
          req_too_large = true
          return Success(false)
        }
        req_buf.write_bytesview(chunk)
        req_total += len
        Success(true)
      })
    if req_too_large {
      return Success(@Http.HttpServerResponse::empty(status=413))
    }
    let body_bytes = match req_read {
      Success(_) => req_buf.to_bytes()
      Failure(err) | FailureWithCleanup(err, _) =>
        return Success(err.to_response())
      Interrupted(reason) => return Interrupted(reason)
      InterruptedWithCleanup(reason, cleanup) =>
        return InterruptedWithCleanup(reason, cleanup)
      Defect(d) => return Defect(d)
    }
    let mut outbound = @Http.HttpClientRequest::post(target_url).body_uint8_array(
      body_bytes,
      content_type=raw_content_type,
    )
    match request.headers.get("content-encoding") {
      Some(enc) => outbound = outbound.set_header("content-encoding", enc)
      None => ()
    }
    outbound = outbound.set_header("accept-encoding", "identity")
    if !configured_headers.is_empty() {
      outbound = outbound.update_headers(h => h.merge(configured_headers))
    }
    let result : @Concurrent.Outcome[
      @Http.HttpServerResponse,
      @Http.HttpClientError,
    ] = clock.timeout_outcome(timeout, () => {
      match client.execute(outbound) {
        Success(response) => {
          match
            otlp_proxy_parse_content_length(
              response.headers.get("content-length"),
            ) {
            Some(declared) if declared > max_response_body_size =>
              return Failure(
                @Http.HttpClientError::TransportError(
                  method_=Post,
                  url=target_url,
                  description="OTLP upstream response exceeds max_response_body_size",
                ),
              )
            _ => ()
          }
          let resp_buf = Buffer()
          let mut resp_total : Int64 = 0L
          let mut resp_too_large = false
          let resp_read = response
            .stream()
            .run_for_each_while(chunk => {
              let len = chunk.length().to_int64()
              if max_response_body_size < 0L ||
                len > max_response_body_size - resp_total {
                resp_too_large = true
                return Success(false)
              }
              resp_buf.write_bytesview(chunk)
              resp_total += len
              Success(true)
            })
          if resp_too_large {
            return Failure(
              @Http.HttpClientError::TransportError(
                method_=Post,
                url=target_url,
                description="OTLP upstream response exceeds max_response_body_size",
              ),
            )
          }
          match resp_read {
            Success(_) =>
              Success(
                otlp_proxy_to_server_response(response, resp_buf.to_bytes()),
              )
            Failure(err) => Failure(err)
            FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
            Interrupted(r) => Interrupted(r)
            InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
            Defect(d) => Defect(d)
          }
        }
        Failure(err) => Failure(err)
        FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    })
    match result {
      Success(resp) => Success(resp)
      Interrupted(TimedOut(_)) | InterruptedWithCleanup(TimedOut(_), _) =>
        Success(@Http.HttpServerResponse::empty(status=504))
      Failure(_) | FailureWithCleanup(_, _) | Defect(_) =>
        Success(@Http.HttpServerResponse::empty(status=502))
      Interrupted(reason) => Interrupted(reason)
      InterruptedWithCleanup(reason, cleanup) =>
        InterruptedWithCleanup(reason, cleanup)
    }
  }
}

///|
fn otlp_proxy_route_path(prefix : String?, signal : OtlpSignal) -> String {
  let base_path = "/v1/\{signal.as_str()}"
  match prefix {
    Some(p) => @Http.HttpRouter::prefix_route(p, base_path)
    None => base_path
  }
}

///|
fn otlp_proxy_resolve_signal_url(
  base_url : String?,
  override_url : String?,
  signal : OtlpSignal,
) -> String? {
  match override_url {
    Some(u) => Some(u)
    None =>
      match base_url {
        Some(base) =>
          Some(otlp_append_signal_path(base, "/v1/\{signal.as_str()}"))
        None => None
      }
  }
}

///|
/// Build an `@Http.HttpRouter` mounting `POST /v1/{traces,logs,metrics}` (or
/// `<prefix>/v1/...` when `prefix` is supplied) for every configured OTLP signal
/// (Effect `OtlpProxy.make`).
///
/// - Per-signal URLs (`traces_url`, `logs_url`, `metrics_url`) override `url`.
/// - Validates `content-type` (`application/json` or `application/x-protobuf`,
///   ignoring parameters, case-insensitive) returning `415` otherwise.
/// - Enforces `max_body_size` (default 10 MiB) on both declared `content-length`
///   and actual buffered body length, returning `413` when exceeded.
/// - Forwards raw body bytes with `content-type`, optional `content-encoding`,
///   `accept-encoding: identity`, and configured `headers` (applied last).
/// - Enforces `timeout` (default `10s`) via `clock`, returning `504` on timeout
///   and `502` on upstream client error or defect.
/// - Returns upstream status, optional `retry-after`, optional `content-type`,
///   and body bytes (empty response when 0 bytes).
pub fn OtlpProxy::make(
  client : @Http.HttpClient,
  url? : String,
  traces_url? : String,
  logs_url? : String,
  metrics_url? : String,
  prefix? : String,
  headers? : ArrayView[(String, String)],
  max_body_size? : Int64,
  max_response_body_size? : Int64,
  timeout? : @Concurrent.Duration,
  clock? : @Async.AsyncClock,
) -> @Http.HttpRouter {
  let configured_headers = match headers {
    Some(h) => @Http.Headers::from_input(h)
    None => @Http.Headers::empty()
  }
  let limit = max_body_size.unwrap_or(otlp_proxy_default_max_body_size)
  let resp_limit = max_response_body_size.unwrap_or(
    otlp_proxy_default_max_response_body_size,
  )
  let effective_timeout = timeout.unwrap_or(@Concurrent.Duration::seconds(10L))
  let effective_clock = clock.unwrap_or(@Async.AsyncClock::live())
  let mut router = @Http.HttpRouter::empty()
  let entries : Array[(OtlpSignal, String?)] = [
    (Traces, otlp_proxy_resolve_signal_url(url, traces_url, Traces)),
    (Logs, otlp_proxy_resolve_signal_url(url, logs_url, Logs)),
    (Metrics, otlp_proxy_resolve_signal_url(url, metrics_url, Metrics)),
  ]
  for entry in entries {
    let (signal, maybe_url) = entry
    match maybe_url {
      None => ()
      Some(target_url) => {
        let route_path = otlp_proxy_route_path(prefix, signal)
        let handler = make_otlp_proxy_handler(
          client, target_url, configured_headers, limit, resp_limit, effective_timeout,
          effective_clock,
        )
        router = router.post(route_path, handler)
      }
    }
  }
  router
}

///|
/// Create a `@Layer.Layer` that resolves `@Http.HttpClient` from `client_tag`,
/// mounts OTLP proxy routes onto any existing `@Http.HttpRouter` under
/// `router_tag` (or a fresh router if absent), and provides the resulting router
/// under `router_tag` (Effect `OtlpProxy.layer`).
pub fn OtlpProxy::layer(
  router_tag~ : @Layer.ServiceTag[@Http.HttpRouter],
  client_tag~ : @Layer.ServiceTag[@Http.HttpClient],
  url? : String,
  traces_url? : String,
  logs_url? : String,
  metrics_url? : String,
  prefix? : String,
  headers? : ArrayView[(String, String)],
  max_body_size? : Int64,
  max_response_body_size? : Int64,
  timeout? : @Concurrent.Duration,
  clock? : @Async.AsyncClock,
) -> @Layer.Layer[@Http.HttpClientError] {
  let owned_headers : Array[(String, String)]? = match headers {
    Some(h) => {
      let arr : Array[(String, String)] = []
      for pair in h {
        arr.push(pair)
      }
      Some(arr)
    }
    None => None
  }
  @Layer.Layer::from_context((input, _scope) => {
    let client = match input.get(client_tag) {
      Some(c) => c
      None =>
        return @Concurrent.Outcome::Failure(
          @Http.HttpClientError::TransportError(
            method_=Post,
            url=url.unwrap_or(""),
            description="OtlpProxy::layer requires HttpClient in Context",
          ),
        )
    }
    let proxy_router = match owned_headers {
      Some(hdrs) =>
        OtlpProxy::make(
          client,
          url?,
          traces_url?,
          logs_url?,
          metrics_url?,
          prefix?,
          headers=hdrs[:],
          max_body_size?,
          max_response_body_size?,
          timeout?,
          clock?,
        )
      None =>
        OtlpProxy::make(
          client,
          url?,
          traces_url?,
          logs_url?,
          metrics_url?,
          prefix?,
          max_body_size?,
          max_response_body_size?,
          timeout?,
          clock?,
        )
    }
    let merged = match input.get(router_tag) {
      Some(existing) => existing.concat(proxy_router)
      None => proxy_router
    }
    @Concurrent.Outcome::Success(@Layer.Context::make(router_tag, merged))
  })
}

///|
fn otlp_proxy_env_timeout(
  provider : @Config.ConfigProvider,
  key : String,
) -> Result[@Concurrent.Duration?, @Config.ConfigError] {
  match otlp_cfg_int_opt(provider, key) {
    Err(err) => Err(err)
    Ok(None) => Ok(None)
    Ok(Some(ms)) =>
      if ms < 0 {
        Err(
          @Config.ConfigError::InvalidData(
            [key],
            "\{key} must be a non-negative integer in milliseconds",
          ),
        )
      } else {
        Ok(Some(@Concurrent.Duration::millis(ms.to_int64())))
      }
  }
}

///|
/// Create a `@Layer.Layer` that mounts OTLP proxy routes driven by OpenTelemetry
/// environment variables from `provider` (Effect `OtlpProxy.layerFromConfig`).
///
/// Reads:
/// - `OTEL_EXPORTER_OTLP_ENDPOINT` and per-signal overrides
///   `OTEL_EXPORTER_OTLP_{TRACES,LOGS,METRICS}_ENDPOINT`
/// - `OTEL_EXPORTER_OTLP_HEADERS` (`k1=v1,k2=v2`) and per-signal overrides
///   `OTEL_EXPORTER_OTLP_{TRACES,LOGS,METRICS}_HEADERS`
/// - `OTEL_EXPORTER_OTLP_TIMEOUT` (ms) and per-signal overrides
///   `OTEL_EXPORTER_OTLP_{TRACES,LOGS,METRICS}_TIMEOUT`
pub fn OtlpProxy::layer_from_config(
  provider : @Config.ConfigProvider,
  router_tag~ : @Layer.ServiceTag[@Http.HttpRouter],
  client_tag~ : @Layer.ServiceTag[@Http.HttpClient],
  prefix? : String,
  max_body_size? : Int64,
  max_response_body_size? : Int64,
  clock? : @Async.AsyncClock,
) -> @Layer.Layer[@Config.ConfigError] {
  @Layer.Layer::from_context((input, _scope) => {
    let client = match input.get(client_tag) {
      Some(c) => c
      None =>
        return @Concurrent.Outcome::Defect({
          message: "OtlpProxy::layer_from_config requires HttpClient in Context",
          location: "OtlpProxy::layer_from_config",
        })
    }
    let base_timeout = match
      otlp_proxy_env_timeout(provider, "OTEL_EXPORTER_OTLP_TIMEOUT") {
      Ok(v) => v
      Err(err) => return @Concurrent.Outcome::Failure(err)
    }
    let limit = max_body_size.unwrap_or(otlp_proxy_default_max_body_size)
    let resp_limit = max_response_body_size.unwrap_or(
      otlp_proxy_default_max_response_body_size,
    )
    let effective_clock = clock.unwrap_or(@Async.AsyncClock::live())
    let mut proxy_router = @Http.HttpRouter::empty()
    let signals : Array[OtlpSignal] = [Traces, Logs, Metrics]
    for signal in signals {
      let env_signal = signal.env_key()
      let endpoint = match otlp_env_endpoint(provider, env_signal) {
        Ok(v) => v
        Err(err) => return @Concurrent.Outcome::Failure(err)
      }
      match endpoint {
        None => ()
        Some(target_url) => {
          let signal_headers = match otlp_env_headers(provider, env_signal) {
            Ok(Some(h)) => h
            Ok(None) => @Http.Headers::empty()
            Err(err) => return @Concurrent.Outcome::Failure(err)
          }
          let signal_timeout = match
            otlp_proxy_env_timeout(
              provider,
              "OTEL_EXPORTER_OTLP_\{env_signal}_TIMEOUT",
            ) {
            Ok(Some(d)) => d
            Ok(None) =>
              base_timeout.unwrap_or(@Concurrent.Duration::seconds(10L))
            Err(err) => return @Concurrent.Outcome::Failure(err)
          }
          let route_path = otlp_proxy_route_path(prefix, signal)
          let handler = make_otlp_proxy_handler(
            client, target_url, signal_headers, limit, resp_limit, signal_timeout,
            effective_clock,
          )
          proxy_router = proxy_router.post(route_path, handler)
        }
      }
    }
    let merged = match input.get(router_tag) {
      Some(existing) => existing.concat(proxy_router)
      None => proxy_router
    }
    @Concurrent.Outcome::Success(@Layer.Context::make(router_tag, merged))
  })
}
