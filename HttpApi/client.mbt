/// - **Overlay**: higher-order — Typed HttpApiClient encoding endpoint requests and decoding typed Success/Err responses via @Schema.

///|
/// Typed error returned by `HttpApiClient` calls.
#derive(Eq, @debug.Debug)
pub(all) enum HttpApiClientError[Err] {
  ApiError(status~ : Int32, error~ : Err)
  DecodeError(status~ : Int32, error~ : HttpApiDecodeError)
  EncodeError(HttpApiDecodeError)
  TransportError(@Http.HttpClientError)
  UnexpectedStatus(status~ : Int32, body~ : String)
}

///|
/// HTTP status code associated with this client error, if a response was received.
pub fn[Err] HttpApiClientError::status(
  self : HttpApiClientError[Err],
) -> Int32? {
  match self {
    ApiError(status~, ..)
    | DecodeError(status~, ..)
    | UnexpectedStatus(status~, ..) => Some(status)
    TransportError(err) => err.status()
    EncodeError(_) => None
  }
}

///|
/// Human-readable summary of this `HttpApiClientError`.
pub fn[Err : @debug.Debug] HttpApiClientError::message(
  self : HttpApiClientError[Err],
) -> String {
  match self {
    ApiError(status~, error~) =>
      "ApiError(\{status}): \{@debug.to_string(error)}"
    DecodeError(status~, error~) => "DecodeError(\{status}): \{error}"
    EncodeError(error) => "EncodeError: \{error}"
    TransportError(err) => "TransportError: \{err.message()}"
    UnexpectedStatus(status~, body~) => "UnexpectedStatus(\{status}): \{body}"
  }
}

///|
pub impl[Err : @debug.Debug] Show for HttpApiClientError[Err] with fn output(
  self,
  logger,
) {
  logger.write_string(self.message())
}

///|
/// Typed HTTP API client backed by an `HttpApi` contract and an `@Http.HttpClient`
/// (Effect `HttpApiClient`).
pub struct HttpApiClient {
  priv api : HttpApi
  priv http_client : @Http.HttpClient
  priv base_url : String
  priv transform_request : ((@Http.HttpClientRequest) -> @Http.HttpClientRequest)?
}

///|
/// Create an `HttpApiClient` executing against `http_client` and `base_url`.
#alias(make_client)
#alias(make_with)
pub fn HttpApiClient::make(
  api : HttpApi,
  http_client : @Http.HttpClient,
  base_url~ : String = "http://localhost:3000",
) -> HttpApiClient {
  let clean_base = if base_url.length() > 1 && base_url.has_suffix("/") {
    slice_str(base_url, 0, base_url.length() - 1)
  } else {
    base_url
  }
  { api, http_client, base_url: clean_base, transform_request: None, }
}

///|
/// Underlying `@Http.HttpClient` used for transport.
pub fn HttpApiClient::http_client(self : HttpApiClient) -> @Http.HttpClient {
  self.http_client
}

///|
/// Configured base URL for outgoing requests.
pub fn HttpApiClient::base_url(self : HttpApiClient) -> String {
  self.base_url
}

///|
/// Attach an outgoing `@Http.HttpClientRequest` transformer to this client.
pub fn HttpApiClient::with_request_transform(
  self : HttpApiClient,
  transform : (@Http.HttpClientRequest) -> @Http.HttpClientRequest,
) -> HttpApiClient {
  let combined : (@Http.HttpClientRequest) -> @Http.HttpClientRequest = match
    self.transform_request {
    Some(prev) => req => transform(prev(req))
    None => transform
  }
  { ..self, transform_request: Some(combined), }
}

///|
/// Return `request` with `credential` encoded according to `security`
/// (Effect `HttpApiClient.securityEncode`; see
/// `HttpApiSecurity::encode_security` for the encoding rules).
///
/// Use it in a client middleware (`HttpApiMiddleware::layer_client`,
/// `HttpClient::map_request`) to skip authentication or refresh a token
/// before encoding it; `HttpApiMiddleware::layer_client_security` sets a
/// credential on every request.
pub fn HttpApiClient::security_encode(
  request : @Http.HttpClientRequest,
  security : HttpApiSecurity,
  credential : SecurityCredential,
) -> @Http.HttpClientRequest {
  security.encode_security(request, credential)
}

///|
/// Attach credentials for an `HttpApiSecurity` scheme to every outgoing request.
pub fn HttpApiClient::with_security(
  self : HttpApiClient,
  scheme : HttpApiSecurity,
  credential : SecurityCredential,
) -> HttpApiClient {
  self.with_request_transform(req => scheme.encode_security(req, credential))
}

///|
/// Attach an `Authorization: Bearer <token>` header to every outgoing request.
pub fn HttpApiClient::with_bearer_token(
  self : HttpApiClient,
  token : String,
) -> HttpApiClient {
  self.with_security(
    HttpApiSecurity::bearer(),
    SecurityCredential::token(token),
  )
}

///|
/// Attach an `Authorization: Basic ...` header to every outgoing request.
pub fn HttpApiClient::with_basic_auth(
  self : HttpApiClient,
  username : String,
  password : String,
) -> HttpApiClient {
  self.with_security(
    HttpApiSecurity::basic(),
    SecurityCredential::basic(username, password),
  )
}

///|
/// Attach an API key credential according to `scheme` (header, query, or cookie).
pub fn HttpApiClient::with_api_key(
  self : HttpApiClient,
  scheme : HttpApiSecurity,
  key : String,
) -> HttpApiClient {
  self.with_security(scheme, SecurityCredential::token(key))
}

///|
fn HttpApiClient::resolve_path_and_middlewares(
  self : HttpApiClient,
  endpoint_name : String,
  fallback_path : String,
  fallback_middlewares : Array[HttpApiMiddleware],
  group_id : String?,
) -> (String, Array[HttpApiMiddleware]) {
  let mws : Array[HttpApiMiddleware] = []
  for m in self.api.middlewares() {
    mws.push(m)
  }
  match self.api.resolve_endpoint_meta(endpoint_name, group_id) {
    Some((group, ep_spec)) => {
      for m in group.middlewares() {
        mws.push(m)
      }
      for m in ep_spec.middlewares {
        mws.push(m)
      }
      (ep_spec.path, mws)
    }
    None => {
      for m in fallback_middlewares {
        mws.push(m)
      }
      (fallback_path, mws)
    }
  }
}

///|
fn encode_query_to_url_params(
  value : @json.Json,
) -> Result[@Http.UrlParams, HttpApiDecodeError] {
  match value {
    Object(obj) => {
      let pairs : Array[(String, String)] = []
      for k, v in obj {
        match v {
          Null => ()
          Array(items) =>
            for item in items {
              if json_scalar_to_string(item) is Some(s) {
                pairs.push((k, s))
              }
            }
          other =>
            if json_scalar_to_string(other) is Some(s) {
              pairs.push((k, s))
            }
        }
      }
      Ok(@Http.UrlParams::make(pairs[:]))
    }
    Null => Ok(@Http.UrlParams::empty())
    _ =>
      Err(
        HttpApiDecodeError::new(
          Query,
          "url_params schema must encode to a JSON object",
        ),
      )
  }
}

///|
fn encode_headers_to_http(
  value : @json.Json,
) -> Result[@Http.Headers, HttpApiDecodeError] {
  match value {
    Object(obj) => {
      let pairs : Array[(String, String)] = []
      for k, v in obj {
        if json_scalar_to_string(v) is Some(s) {
          pairs.push((k, s))
        }
      }
      Ok(@Http.Headers::from_input(pairs[:]))
    }
    Null => Ok(@Http.Headers::empty())
    _ =>
      Err(
        HttpApiDecodeError::new(
          Headers,
          "headers schema must encode to a JSON object",
        ),
      )
  }
}

///|
/// Construct the full request URL for `endpoint` with encoded path and query
/// parameters (Effect `HttpApiClient.urlBuilder`).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::url_builder(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  group_id? : String,
) -> Result[String, HttpApiDecodeError] {
  let (resolved_path, _mws) = self.resolve_path_and_middlewares(
    endpoint.name,
    endpoint.path,
    endpoint.middlewares,
    group_id,
  )
  let concrete_path = if endpoint.has_path {
    match endpoint.path_schema.encode_result(path) {
      Ok(encoded) =>
        match
          substitute_path_params(
            resolved_path,
            encoded,
            names?=closed_object_property_names(
              endpoint.path_schema.to_json_schema_document(
                on_excess_property=Reject,
              ),
            ),
          ) {
          Ok(p) => p
          Err(err) => return Err(err)
        }
      Err(issue) => return Err(HttpApiDecodeError::from_issue(Path, issue))
    }
  } else {
    normalize_api_path(resolved_path)
  }
  let query_str = if endpoint.has_url_params {
    match endpoint.url_params_schema.encode_result(url_params) {
      Ok(encoded) =>
        match encode_query_to_url_params(encoded) {
          Ok(up) => up.to_string()
          Err(err) => return Err(err)
        }
      Err(issue) => return Err(HttpApiDecodeError::from_issue(Query, issue))
    }
  } else {
    ""
  }
  let full = "\{self.base_url}\{concrete_path}"
  if query_str.is_empty() {
    Ok(full)
  } else {
    Ok("\{full}?\{query_str}")
  }
}

///|
/// Encode typed endpoint inputs into an `@Http.HttpClientRequest`.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::build_request(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload~ : Payload,
  extra_headers? : @Http.Headers,
  group_id? : String,
) -> Result[@Http.HttpClientRequest, HttpApiDecodeError] {
  let (resolved_path, mws) = self.resolve_path_and_middlewares(
    endpoint.name,
    endpoint.path,
    endpoint.middlewares,
    group_id,
  )
  let concrete_path = if endpoint.has_path {
    match endpoint.path_schema.encode_result(path) {
      Ok(encoded) =>
        match
          substitute_path_params(
            resolved_path,
            encoded,
            names?=closed_object_property_names(
              endpoint.path_schema.to_json_schema_document(
                on_excess_property=Reject,
              ),
            ),
          ) {
          Ok(p) => p
          Err(err) => return Err(err)
        }
      Err(issue) => return Err(HttpApiDecodeError::from_issue(Path, issue))
    }
  } else {
    normalize_api_path(resolved_path)
  }
  let url_params_val = if endpoint.has_url_params {
    match endpoint.url_params_schema.encode_result(url_params) {
      Ok(encoded) =>
        match encode_query_to_url_params(encoded) {
          Ok(up) => up
          Err(err) => return Err(err)
        }
      Err(issue) => return Err(HttpApiDecodeError::from_issue(Query, issue))
    }
  } else {
    @Http.UrlParams::empty()
  }
  let mut req_headers = if endpoint.has_headers {
    match endpoint.headers_schema.encode_result(headers) {
      Ok(encoded) =>
        match encode_headers_to_http(encoded) {
          Ok(h) => h
          Err(err) => return Err(err)
        }
      Err(issue) => return Err(HttpApiDecodeError::from_issue(Headers, issue))
    }
  } else {
    @Http.Headers::empty()
  }
  if extra_headers is Some(extra) {
    req_headers = req_headers.merge(extra)
  }
  // A body-less method (GET, HEAD, OPTIONS, TRACE) sends its payload as URL
  // parameters ahead of the query (Effect HttpApiClient).
  let mut url_params_val = url_params_val
  let body = if endpoint.has_payload && endpoint.http_method.has_body() {
    match endpoint.payload_schema.encode_body(payload) {
      Ok(b) => b
      Err(issue) => return Err(HttpApiDecodeError::from_issue(Payload, issue))
    }
  } else if endpoint.has_payload {
    match endpoint.payload_schema.schema().encode_result(payload) {
      Ok(encoded) =>
        match encode_query_to_url_params(encoded) {
          Ok(up) => url_params_val = up.append_all(url_params_val.to_array()[:])
          Err(err) => return Err({ ..err, location: Payload, })
        }
      Err(issue) => return Err(HttpApiDecodeError::from_issue(Payload, issue))
    }
    @Http.HttpBody::empty()
  } else {
    @Http.HttpBody::empty()
  }
  let mut req = @Http.HttpClientRequest::make(
    endpoint.http_method,
    "\{self.base_url}\{concrete_path}",
    headers=req_headers,
    url_params=url_params_val,
    body~,
  ).with_url_template(normalize_api_path(resolved_path), path=concrete_path)
  for mw in mws {
    req = mw.apply_client(req)
  }
  if self.transform_request is Some(t) {
    req = t(req)
  }
  Ok(req)
}

///|
fn HttpApiClient::resolve_runtime_error_context(
  self : HttpApiClient,
  endpoint_name : String,
  endpoint_parse_options : SlotParseOptions?,
  group_id : String?,
) -> (SlotParseOptions, Array[ErasedErrorCodec]) {
  let mut opts = self.api.get_slot_parse_options()
  let codecs : Array[ErasedErrorCodec] = []
  for c in self.api.error_codecs() {
    codecs.push(c)
  }
  if self.api.resolve_endpoint_meta(endpoint_name, group_id)
    is Some((group, ep_spec)) {
    if group.get_parse_options() is Some(g_opts) {
      opts = g_opts
    }
    if ep_spec.parse_options is Some(e_opts) {
      opts = e_opts
    }
    for c in group.error_codecs() {
      codecs.push(c)
    }
  }
  if endpoint_parse_options is Some(ep_opts) {
    opts = ep_opts
  }
  (opts, codecs)
}

///|
fn[Path, Query, Headers, Payload, Success, Err] decode_error_response_internal(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  response : @Http.HttpClientResponse,
  raw_bytes : Bytes,
  parse_options : SlotParseOptions,
  fallback_codecs : ArrayView[ErasedErrorCodec],
) -> HttpApiClientError[Err] {
  let st = response.status
  let mut matched_typed_err : HttpApiDecodeError? = None
  // 1. Dispatch to matching typed per-status codecs on the endpoint
  let mut i = endpoint.typed_error_codecs.length() - 1
  while i >= 0 {
    let (code, codec) = endpoint.typed_error_codecs[i]
    if code == st {
      match
        decode_client_response_schema(
          codec,
          raw_bytes,
          response.headers,
          parse_options,
        ) {
        Ok(err_val) => return ApiError(status=st, error=err_val)
        Err(derr) =>
          if matched_typed_err is None {
            matched_typed_err = Some(derr)
          }
      }
    }
    i -= 1
  }
  // 2. For endpoints with a custom multi-status error schema (status_of), try error_schema
  if matched_typed_err is None && endpoint.has_custom_error {
    if decode_client_response_schema(
        endpoint.error_schema,
        raw_bytes,
        response.headers,
        parse_options,
      )
      is Ok(err_val) {
      return ApiError(status=st, error=err_val)
    }
  }
  // 3. Try endpoint status_error_codecs, then group/API fallback_codecs matching status
  let mut matched_erased_err : HttpApiDecodeError? = None
  let try_erased = fn(codec : ErasedErrorCodec) -> HttpApiClientError[Err]? {
    match
      codec.decode_response(raw_bytes, response.headers, options=parse_options) {
      Ok(decoded_json) => {
        if endpoint.error_schema
          .schema()
          .decode_result(
            decoded_json,
            errors=parse_options.errors,
            on_excess_property=parse_options.on_excess_property,
          )
          is Ok(err_val) {
          return Some(ApiError(status=st, error=err_val))
        }
        if endpoint.erased_error_adapter is Some(adapt) {
          if adapt(st, decoded_json) is Some(err_val) {
            return Some(ApiError(status=st, error=err_val))
          }
        }
        Some(UnexpectedStatus(status=st, body=decoded_json.stringify()))
      }
      Err(derr) => {
        if matched_erased_err is None {
          matched_erased_err = Some(derr)
        }
        None
      }
    }
  }
  let mut j = endpoint.status_error_codecs.length() - 1
  while j >= 0 {
    let codec = endpoint.status_error_codecs[j]
    if codec.status == st {
      if try_erased(codec) is Some(res) {
        return res
      }
    }
    j -= 1
  }
  let mut k = fallback_codecs.length() - 1
  while k >= 0 {
    let codec = fallback_codecs[k]
    if codec.status == st {
      if try_erased(codec) is Some(res) {
        return res
      }
    }
    k -= 1
  }
  // 4. Default error_schema fallback (e.g. HttpApiError)
  if !endpoint.has_custom_error {
    if decode_client_response_schema(
        endpoint.error_schema,
        raw_bytes,
        response.headers,
        parse_options,
      )
      is Ok(err_val) {
      return ApiError(status=st, error=err_val)
    }
  }
  // 5. Check structured HttpApiDecodeError JSON payload
  let text = @utf8.decode(raw_bytes) catch { _ => "" }
  if !text.is_empty() {
    let parsed : @json.Json? = Some(@json.parse(text)) catch { _ => None }
    if parsed is Some(j) {
      if HttpApiDecodeError::from_json(j) is Some(derr) {
        return DecodeError(status=st, error=derr)
      }
    }
  }
  if matched_typed_err is Some(derr) {
    return DecodeError(status=st, error=derr)
  }
  if matched_erased_err is Some(derr) {
    return DecodeError(status=st, error=derr)
  }
  UnexpectedStatus(status=st, body=text)
}

///|
/// Client-side response decoding for one `HttpApiSchema` (Effect `HttpApiClient`
/// response decoding): JSON bodies decode with `errors=First`, an empty body is
/// decoded as `null` unless the schema is void, invalid JSON reports
/// "Expected a valid JSON string", and schema issues use Effect's multi-line
/// default formatter. Custom `decode_response_raw` schemas and non-JSON
/// encodings keep their existing decoding.
fn[A] decode_client_response_schema(
  schema : HttpApiSchema[A],
  bytes : Bytes,
  headers : @Http.Headers,
  options : SlotParseOptions,
) -> Result[A, HttpApiDecodeError] {
  if schema.decode_response_raw is Some(_) {
    return schema.decode_response_parts(bytes, headers, options~)
  }
  match schema.encoding {
    Json(_) => {
      let body = match decode_client_json_body(schema.schema, bytes, options) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      if schema.headers_schema is Some(hs) {
        match
          hs.decode_result(
            headers_to_json(headers),
            errors=options.errors,
            on_excess_property=options.on_excess_property,
          ) {
          Ok(_) => ()
          Err(issue) =>
            return Err(HttpApiDecodeError::from_issue(ResponseHeaders, issue))
        }
      }
      Ok(body)
    }
    _ => schema.decode_response_parts(bytes, headers, options~)
  }
}

///|
/// Copy of an `Issue` tree with every recorded input removed, so Effect's default
/// formatter renders it as with `reportInput: false` ("Expected string" instead
/// of "Expected string, got 1").
fn strip_issue_input(node : @Schema.Issue) -> @Schema.Issue {
  match node {
    InvalidType(expected~, ..) => InvalidType(expected~, actual=None)
    InvalidValue(message~, ..) => InvalidValue(actual=None, message~)
    MissingKey => MissingKey
    UnexpectedKey(actual~) => UnexpectedKey(actual~)
    Forbidden(message~) => Forbidden(message~)
    Filter(expected~, issue=inner, ..) =>
      Filter(actual=None, expected~, issue=strip_issue_input(inner))
    Encoding(issue=inner, ..) =>
      Encoding(actual=None, issue=strip_issue_input(inner))
    Pointer(path~, issue=inner) =>
      Pointer(path~, issue=strip_issue_input(inner))
    Composite(expected~, issues=items, ..) => {
      let mapped : Array[@Schema.Issue] = []
      for item in items {
        mapped.push(strip_issue_input(item))
      }
      Composite(expected~, actual=None, issues=mapped)
    }
    AnyOf(expected~, issues=items, ..) => {
      let mapped : Array[@Schema.Issue] = []
      for item in items {
        mapped.push(strip_issue_input(item))
      }
      AnyOf(expected~, actual=None, issues=mapped)
    }
    OneOf(expected~, successes~, ..) =>
      OneOf(expected~, actual=None, successes~)
  }
}

///|
fn[A] decode_client_json_body(
  schema : @Schema.Schema[A],
  bytes : Bytes,
  options : SlotParseOptions,
) -> Result[A, HttpApiDecodeError] {
  let text = @utf8.decode(bytes) catch {
    _ => return Err(HttpApiDecodeError::new(Body, "invalid UTF-8 in JSON body"))
  }
  let input : @json.Json = if text.is_empty() {
    @json.Json::null()
  } else {
    let parsed : @json.Json? = Some(@json.parse(text)) catch { _ => None }
    match parsed {
      Some(j) => j
      None =>
        return Err(
          HttpApiDecodeError::new(Body, "Expected a valid JSON string"),
        )
    }
  }
  match
    schema.decode_result(
      input,
      errors=First,
      on_excess_property=options.on_excess_property,
    ) {
    Ok(v) => Ok(v)
    Err(issue) =>
      Err(HttpApiDecodeError::new(Body, strip_issue_input(issue).format()))
  }
}

///|
async fn[Path, Query, Headers, Payload, Success, Err] decode_response_internal(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  response : @Http.HttpClientResponse,
  parse_options : SlotParseOptions,
  fallback_codecs : ArrayView[ErasedErrorCodec],
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  let raw_bytes = match response.bytes() {
    Success(b) => b
    Failure(err) | FailureWithCleanup(err, _) =>
      return Failure(TransportError(err))
    Defect(d) => return Defect(d)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
  }
  let st = response.status
  if st >= 200 && st < 300 {
    let mut declared = false
    for spec in endpoint.success_specs {
      if spec.status == st {
        declared = true
      }
    }
    if !declared {
      let text = @utf8.decode(raw_bytes) catch { _ => "" }
      return Failure(UnexpectedStatus(status=st, body=text))
    }
    match
      decode_client_response_schema(
        endpoint.success_schema,
        raw_bytes,
        response.headers,
        parse_options,
      ) {
      Ok(val) => Success(val)
      Err(derr) => Failure(DecodeError(status=st, error=derr))
    }
  } else {
    Failure(
      decode_error_response_internal(
        endpoint, response, raw_bytes, parse_options, fallback_codecs,
      ),
    )
  }
}

///|
/// Decode an `@Http.HttpClientResponse` according to `endpoint`'s success and
/// error schemas (Effect `HttpApiClient.decodeResponse`).
pub async fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::decode_response(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  response : @Http.HttpClientResponse,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  decode_response_internal(
    endpoint,
    response,
    endpoint.parse_options.unwrap_or(SlotParseOptions::default()),
    [],
  )
}

///|
/// Extract and validate response headers declared via `HttpApiSchema::with_headers`
/// on `endpoint`'s success schema.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::decode_response_headers(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  response : @Http.HttpClientResponse,
  options~ : SlotParseOptions = SlotParseOptions::default(),
) -> Result[Map[String, String], HttpApiDecodeError] {
  match endpoint.success_schema.headers_schema() {
    Some(hs) =>
      match
        hs.decode_result(
          headers_to_json(response.headers),
          errors=options.errors,
          on_excess_property=options.on_excess_property,
        ) {
        Ok(hdrs) => Ok(hdrs)
        Err(issue) =>
          Err(HttpApiDecodeError::from_issue(ResponseHeaders, issue))
      }
    None => {
      let out : Map[String, String] = Map([])
      for entry in response.headers.to_array() {
        out[to_lower_ascii(entry.0)] = entry.1
      }
      Ok(out)
    }
  }
}

///|
async fn[Path, Query, Headers, Payload, Success, Err] decode_stream_response_internal(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  response : @Http.HttpClientResponse,
  parse_options : SlotParseOptions,
  fallback_codecs : ArrayView[ErasedErrorCodec],
) -> @Concurrent.Outcome[
  @Stream.Stream[Success, HttpApiClientError[Err]],
  HttpApiClientError[Err],
] noraise {
  let st = response.status
  if st < 200 || st >= 300 {
    let raw_bytes = match response.bytes() {
      Success(b) => b
      Failure(err) | FailureWithCleanup(err, _) =>
        return Failure(TransportError(err))
      Defect(d) => return Defect(d)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    }
    return Failure(
      decode_error_response_internal(
        endpoint, response, raw_bytes, parse_options, fallback_codecs,
      ),
    )
  }
  if endpoint.success_schema.headers_schema() is Some(hs) {
    match
      hs.decode_result(
        headers_to_json(response.headers),
        errors=parse_options.errors,
        on_excess_property=parse_options.on_excess_property,
      ) {
      Ok(_) => ()
      Err(issue) =>
        return Failure(
          DecodeError(
            status=st,
            error=HttpApiDecodeError::from_issue(ResponseHeaders, issue),
          ),
        )
    }
  }
  let sschema = endpoint.success_schema
  match sschema.get_response_encoding() {
    StreamSse(_) =>
      Success(
        sschema.decode_sse_stream(
          response.stream(),
          error_schema=endpoint.error_schema.schema(),
          options=parse_options,
        ),
      )
    StreamNdjson(_) =>
      Success(
        sschema.decode_ndjson_stream(response.stream(), options=parse_options),
      )
    StreamUint8Array(_) => {
      let ct = response.headers.get("content-type")
      let decoded = @Stream.Stream::from_pull((scope, group) => {
        let up = response
          .stream()
          .map_error(e => HttpApiClientError::TransportError(e))
          .to_pull(scope, group)
        @Stream.Pull::new(() => {
          match up.next() {
            Emit(chunks) => {
              let out : Array[Success] = []
              for chunk in chunks {
                match
                  sschema.decode_body_with_options(
                    chunk,
                    content_type?=ct,
                    options=parse_options,
                  ) {
                  Ok(val) => out.push(val)
                  Err(issue) =>
                    return @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(
                        HttpApiClientError::DecodeError(
                          status=st,
                          error=HttpApiDecodeError::from_issue(Body, issue),
                        ),
                      ),
                    )
                }
              }
              @Stream.PullStep::Emit(out)
            }
            End => @Stream.PullStep::End
            Halt(cause) => @Stream.PullStep::Halt(cause)
          }
        })
      })
      Success(decoded)
    }
    _ =>
      match
        decode_response_internal(
          endpoint, response, parse_options, fallback_codecs,
        ) {
        Success(val) => Success(@Stream.Stream::succeed(val))
        Failure(err) => Failure(err)
        FailureWithCleanup(err, c) => FailureWithCleanup(err, c)
        Defect(d) => Defect(d)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      }
  }
}

///|
/// Decode a streaming `@Http.HttpClientResponse` into a typed
/// `@Stream.Stream[Success, HttpApiClientError[Err]]` according to `endpoint`'s
/// streaming encoding (`StreamSse`, `StreamNdjson`, `StreamUint8Array`).
pub async fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::decode_stream_response(
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  response : @Http.HttpClientResponse,
) -> @Concurrent.Outcome[
  @Stream.Stream[Success, HttpApiClientError[Err]],
  HttpApiClientError[Err],
] noraise {
  decode_stream_response_internal(
    endpoint,
    response,
    endpoint.parse_options.unwrap_or(SlotParseOptions::default()),
    [],
  )
}

///|
/// Execute a typed `HttpApiEndpoint` with full path, query, headers, and payload inputs.
pub async fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::call(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload~ : Payload,
  extra_headers? : @Http.Headers,
  group_id? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  let req = match
    self.build_request(
      endpoint,
      path~,
      url_params~,
      headers~,
      payload~,
      extra_headers?,
      group_id?,
    ) {
    Ok(r) => r
    Err(err) => return Failure(EncodeError(err))
  }
  let (parse_options, fallback_codecs) = self.resolve_runtime_error_context(
    endpoint.name,
    endpoint.parse_options,
    group_id,
  )
  match self.http_client.execute(req, scope?) {
    Success(resp) =>
      decode_response_internal(
        endpoint,
        resp,
        parse_options,
        fallback_codecs[:],
      )
    Failure(err) | FailureWithCleanup(err, _) => Failure(TransportError(err))
    Defect(d) => Defect(d)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
  }
}

///|
/// Execute a streaming `HttpApiEndpoint` and return a typed response stream
/// (`StreamSse` with `effect/http-api/stream/failure` error decoding,
/// `StreamNdjson`, or `StreamUint8Array`).
pub async fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::call_stream(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload~ : Payload,
  extra_headers? : @Http.Headers,
  group_id? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[
  @Stream.Stream[Success, HttpApiClientError[Err]],
  HttpApiClientError[Err],
] noraise {
  let req = match
    self.build_request(
      endpoint,
      path~,
      url_params~,
      headers~,
      payload~,
      extra_headers?,
      group_id?,
    ) {
    Ok(r) => r
    Err(err) => return Failure(EncodeError(err))
  }
  let (parse_options, fallback_codecs) = self.resolve_runtime_error_context(
    endpoint.name,
    endpoint.parse_options,
    group_id,
  )
  match self.http_client.execute(req, scope?) {
    Success(resp) =>
      decode_stream_response_internal(
        endpoint,
        resp,
        parse_options,
        fallback_codecs[:],
      )
    Failure(err) | FailureWithCleanup(err, _) => Failure(TransportError(err))
    Defect(d) => Defect(d)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
  }
}

///|
/// Execute a streaming `HttpApiEndpoint` requiring no path, query, header, or body inputs.
pub async fn[Success, Err] HttpApiClient::call_stream_empty(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Unit, Unit, Unit, Unit, Success, Err],
  extra_headers? : @Http.Headers,
  group_id? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[
  @Stream.Stream[Success, HttpApiClientError[Err]],
  HttpApiClientError[Err],
] noraise {
  self.call_stream(
    endpoint,
    path=(),
    url_params=(),
    headers=(),
    payload=(),
    extra_headers?,
    group_id?,
    scope?,
  )
}

///|
/// Execute an endpoint sending a streaming request payload (`StreamNdjson` or
/// `StreamUint8Array`) and decoding the buffered response.
pub async fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::call_with_payload_stream(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload_stream~ : @Stream.Stream[Payload, HttpApiDecodeError],
  extra_headers? : @Http.Headers,
  group_id? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  let (resolved_path, mws) = self.resolve_path_and_middlewares(
    endpoint.name,
    endpoint.path,
    endpoint.middlewares,
    group_id,
  )
  let concrete_path = if endpoint.has_path {
    match endpoint.path_schema.encode_result(path) {
      Ok(encoded) =>
        match
          substitute_path_params(
            resolved_path,
            encoded,
            names?=closed_object_property_names(
              endpoint.path_schema.to_json_schema_document(
                on_excess_property=Reject,
              ),
            ),
          ) {
          Ok(p) => p
          Err(err) => return Failure(EncodeError(err))
        }
      Err(issue) =>
        return Failure(EncodeError(HttpApiDecodeError::from_issue(Path, issue)))
    }
  } else {
    normalize_api_path(resolved_path)
  }
  let url_params_val = if endpoint.has_url_params {
    match endpoint.url_params_schema.encode_result(url_params) {
      Ok(encoded) =>
        match encode_query_to_url_params(encoded) {
          Ok(up) => up
          Err(err) => return Failure(EncodeError(err))
        }
      Err(issue) =>
        return Failure(
          EncodeError(HttpApiDecodeError::from_issue(Query, issue)),
        )
    }
  } else {
    @Http.UrlParams::empty()
  }
  let mut req_headers = if endpoint.has_headers {
    match endpoint.headers_schema.encode_result(headers) {
      Ok(encoded) =>
        match encode_headers_to_http(encoded) {
          Ok(h) => h
          Err(err) => return Failure(EncodeError(err))
        }
      Err(issue) =>
        return Failure(
          EncodeError(HttpApiDecodeError::from_issue(Headers, issue)),
        )
    }
  } else {
    @Http.Headers::empty()
  }
  if extra_headers is Some(extra) {
    req_headers = req_headers.merge(extra)
  }
  let body = match endpoint.payload_schema.get_payload_encoding() {
    StreamNdjson(content_type~) =>
      @Http.HttpBody::stream(
        endpoint.payload_schema.encode_ndjson_stream(payload_stream),
        content_type~,
      )
    StreamUint8Array(content_type~) =>
      @Http.HttpBody::stream(
        encode_generic_item_stream(endpoint.payload_schema, payload_stream),
        content_type~,
      )
    other => {
      let ct = other.content_type().unwrap_or("application/octet-stream")
      @Http.HttpBody::stream(
        encode_generic_item_stream(endpoint.payload_schema, payload_stream),
        content_type=ct,
      )
    }
  }
  let mut req = @Http.HttpClientRequest::make(
    endpoint.http_method,
    "\{self.base_url}\{concrete_path}",
    headers=req_headers,
    url_params=url_params_val,
    body~,
  ).with_url_template(normalize_api_path(resolved_path), path=concrete_path)
  for mw in mws {
    req = mw.apply_client(req)
  }
  if self.transform_request is Some(t) {
    req = t(req)
  }
  let (parse_options, fallback_codecs) = self.resolve_runtime_error_context(
    endpoint.name,
    endpoint.parse_options,
    group_id,
  )
  match self.http_client.execute(req, scope?) {
    Success(resp) =>
      decode_response_internal(
        endpoint,
        resp,
        parse_options,
        fallback_codecs[:],
      )
    Failure(err) | FailureWithCleanup(err, _) => Failure(TransportError(err))
    Defect(d) => Defect(d)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
  }
}

///|
/// Execute an endpoint that requires no path, query, header, or body inputs.
pub async fn[Success, Err] HttpApiClient::call_empty(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Unit, Unit, Unit, Unit, Success, Err],
  extra_headers? : @Http.Headers,
  group_id? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  self.call(
    endpoint,
    path=(),
    url_params=(),
    headers=(),
    payload=(),
    extra_headers?,
    group_id?,
    scope?,
  )
}

///|
/// Execute an endpoint taking only path parameters.
pub async fn[Path, Success, Err] HttpApiClient::call_with_path(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Path, Unit, Unit, Unit, Success, Err],
  path : Path,
  extra_headers? : @Http.Headers,
  group_id? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  self.call(
    endpoint,
    path~,
    url_params=(),
    headers=(),
    payload=(),
    extra_headers?,
    group_id?,
    scope?,
  )
}

///|
/// Execute an endpoint taking only a request payload.
pub async fn[Payload, Success, Err] HttpApiClient::call_with_payload(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Unit, Unit, Unit, Payload, Success, Err],
  payload : Payload,
  extra_headers? : @Http.Headers,
  group_id? : String,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  self.call(
    endpoint,
    path=(),
    url_params=(),
    headers=(),
    payload~,
    extra_headers?,
    group_id?,
    scope?,
  )
}

///|
/// Pre-bound typed handle for repeatedly calling a single `HttpApiEndpoint`
/// (Effect `HttpApiClient.endpoint`).
pub struct EndpointClient[Path, Query, Headers, Payload, Success, Err] {
  priv client : HttpApiClient
  priv endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err]
  priv group_id : String?
}

///|
/// Bind an `HttpApiEndpoint` to this client for repeated typed calls.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiClient::endpoint(
  self : HttpApiClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  group_id? : String,
) -> EndpointClient[Path, Query, Headers, Payload, Success, Err] {
  { client: self, endpoint, group_id, }
}

///|
/// Execute the bound endpoint.
pub async fn[Path, Query, Headers, Payload, Success, Err] EndpointClient::call(
  self : EndpointClient[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload~ : Payload,
  extra_headers? : @Http.Headers,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  self.client.call(
    self.endpoint,
    path~,
    url_params~,
    headers~,
    payload~,
    extra_headers?,
    group_id?=self.group_id,
    scope?,
  )
}

///|
/// Execute the bound endpoint and decode its streaming response.
pub async fn[Path, Query, Headers, Payload, Success, Err] EndpointClient::call_stream(
  self : EndpointClient[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload~ : Payload,
  extra_headers? : @Http.Headers,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[
  @Stream.Stream[Success, HttpApiClientError[Err]],
  HttpApiClientError[Err],
] noraise {
  self.client.call_stream(
    self.endpoint,
    path~,
    url_params~,
    headers~,
    payload~,
    extra_headers?,
    group_id?=self.group_id,
    scope?,
  )
}

///|
/// Scoped client bound to a specific `HttpApiGroup` identifier
/// (Effect `HttpApiClient.group`).
pub struct GroupClient {
  priv client : HttpApiClient
  priv group_id : String
}

///|
/// Scope this client to endpoints belonging to `group_id`.
pub fn HttpApiClient::group(
  self : HttpApiClient,
  group_id : String,
) -> GroupClient {
  { client: self, group_id, }
}

///|
/// Build a client for a single `group` without a full `HttpApi` (Effect
/// `HttpApiClient.group` / `fromGroup`): the group is wrapped in a fresh
/// `HttpApi` named after its identifier, so only the group's own prefix,
/// endpoints and error schemas apply (API-level prefixes and errors of a larger
/// API that also contains the group are not known here).
///
/// `transform_client` rewrites the transport before it is used (Effect
/// `transformClient`), e.g. to add retries or default headers.
pub fn HttpApiClient::from_group(
  group : HttpApiGroup,
  http_client : @Http.HttpClient,
  base_url~ : String = "http://localhost:3000",
  transform_client? : (@Http.HttpClient) -> @Http.HttpClient,
) -> GroupClient {
  let transport = match transform_client {
    Some(f) => f(http_client)
    None => http_client
  }
  let id = group.identifier()
  HttpApiClient::make(HttpApi::make(id).add(group), transport, base_url~).group(
    id,
  )
}

///|
/// Execute an endpoint within the bound group.
pub async fn[Path, Query, Headers, Payload, Success, Err] GroupClient::call(
  self : GroupClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload~ : Payload,
  extra_headers? : @Http.Headers,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[Success, HttpApiClientError[Err]] noraise {
  self.client.call(
    endpoint,
    path~,
    url_params~,
    headers~,
    payload~,
    extra_headers?,
    group_id=self.group_id,
    scope?,
  )
}

///|
/// Execute a streaming endpoint within the bound group.
pub async fn[Path, Query, Headers, Payload, Success, Err] GroupClient::call_stream(
  self : GroupClient,
  endpoint : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
  path~ : Path,
  url_params~ : Query,
  headers~ : Headers,
  payload~ : Payload,
  extra_headers? : @Http.Headers,
  scope? : @Async.AsyncScope,
) -> @Concurrent.Outcome[
  @Stream.Stream[Success, HttpApiClientError[Err]],
  HttpApiClientError[Err],
] noraise {
  self.client.call_stream(
    endpoint,
    path~,
    url_params~,
    headers~,
    payload~,
    extra_headers?,
    group_id=self.group_id,
    scope?,
  )
}
