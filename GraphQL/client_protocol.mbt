/// - **Overlay**: raii-async — Client transports (Effect `GraphQLProtocol`): GraphQL-over-HTTP (POST or GET queries, response classification), graphql-sse subscriptions, graphql-transport-ws over `WebSocketConn`, and an in-process schema transport.

///|
/// A request as a transport sends it (Effect `GraphQLRequest`).
pub(all) struct GraphQLRequest {
  kind : OperationType
  query : String
  operation_name : String
  variables : Json
  extensions : Map[String, Json]?
  headers : @Http.Headers
  url_params : @Http.UrlParams
  /// Send queries with POST even when the transport prefers GET (set for
  /// batched documents, which can be long).
  force_post : Bool
}

///|
/// A request.
pub fn GraphQLRequest::make(
  kind : OperationType,
  query : String,
  operation_name : String,
  variables~ : Json = Json::object(Map([])),
  extensions? : Map[String, Json],
  headers~ : @Http.Headers = @Http.Headers::empty(),
  url_params~ : @Http.UrlParams = @Http.UrlParams::empty(),
  force_post~ : Bool = false,
) -> GraphQLRequest {
  {
    kind,
    query,
    operation_name,
    variables,
    extensions,
    headers,
    url_params,
    force_post,
  }
}

///|
/// The JSON body of a request: `query`, `operationName`, `variables`,
/// `extensions`.
pub fn GraphQLRequest::to_json(self : GraphQLRequest) -> Json {
  let m : Map[String, Json] = {
    "query": Json::string(self.query),
    "operationName": Json::string(self.operation_name),
    "variables": self.variables,
  }
  if self.extensions is Some(e) {
    m["extensions"] = Json::object(e)
  }
  Json::object(m)
}

///|
/// A transport answer: the response body with HTTP metadata when present.
#derive(Eq, @debug.Debug)
pub(all) struct ProtocolResponse {
  body : Json
  status : Int32?
  headers : Array[(String, String)]
}

///|
/// A GraphQL transport (Effect `GraphQLProtocol`): one result per request
/// and a stream of results per subscription.
pub struct GraphQLProtocol {
  priv execute_fn : async (GraphQLRequest) -> @Concurrent.Outcome[
    ProtocolResponse,
    TransportError,
  ]
  priv subscribe_fn : (GraphQLRequest) -> @Stream.Stream[
    ProtocolResponse,
    TransportError,
  ]
}

///|
/// A transport from its two functions.
pub fn GraphQLProtocol::make(
  execute~ : async (GraphQLRequest) -> @Concurrent.Outcome[
    ProtocolResponse,
    TransportError,
  ],
  subscribe~ : (GraphQLRequest) -> @Stream.Stream[
    ProtocolResponse,
    TransportError,
  ],
) -> GraphQLProtocol {
  { execute_fn: execute, subscribe_fn: subscribe, }
}

///|
/// Send a request and wait for its result.
pub async fn GraphQLProtocol::execute(
  self : GraphQLProtocol,
  request : GraphQLRequest,
) -> @Concurrent.Outcome[ProtocolResponse, TransportError] noraise {
  (self.execute_fn)(request) catch {
    err =>
      Failure(
        TransportError::make(
          "The GraphQL transport failed: \{error_message(err)}",
        ),
      )
  }
}

///|
/// Start a subscription.
pub fn GraphQLProtocol::subscribe(
  self : GraphQLProtocol,
  request : GraphQLRequest,
) -> @Stream.Stream[ProtocolResponse, TransportError] {
  (self.subscribe_fn)(request)
}

///|
let graphql_protocol_tag : @Layer.ServiceTag[GraphQLProtocol] = @Layer.ServiceTag::new(
  "effect/graphql/GraphQLProtocol",
)

///|
/// The service tag of `GraphQLProtocol`.
pub fn GraphQLProtocol::tag() -> @Layer.ServiceTag[GraphQLProtocol] {
  graphql_protocol_tag
}

///|
/// A layer providing `protocol` under `GraphQLProtocol::tag()` (Effect
/// `GraphQLProtocol.layerHttp` / `layerWebSocket` with a built transport).
pub fn[E] GraphQLProtocol::layer(protocol : GraphQLProtocol) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(graphql_protocol_tag, protocol)
}

///|
/// This transport with subscriptions sent over `subscriptions` instead
/// (e.g. HTTP queries with WebSocket subscriptions).
pub fn GraphQLProtocol::with_subscriptions(
  self : GraphQLProtocol,
  subscriptions : GraphQLProtocol,
) -> GraphQLProtocol {
  { execute_fn: self.execute_fn, subscribe_fn: subscriptions.subscribe_fn, }
}

// ---------------------------------------------------------------------------
// HTTP

///|
/// How the HTTP transport sends queries.
pub(all) enum QueryMethod {
  Post
  Get
}

///|
fn is_json_object(j : Json) -> Bool {
  j is Object(_)
}

///|
/// Whether a body looks like a GraphQL response: an object with `data`
/// (null or an object) or `errors` (a list).
fn is_graphql_body(body : Json) -> Bool {
  guard body is Object(m) else { return false }
  if !(m.contains("data") || m.contains("errors")) {
    return false
  }
  if m.get("errors") is Some(e) && !(e is Array(_)) {
    return false
  }
  match m.get("data") {
    None | Some(Null) => true
    Some(d) => is_json_object(d)
  }
}

///|
fn transport_of_http_error(
  err : @Http.HttpClientError,
  now_ms : Int64,
) -> TransportError {
  match err {
    StatusCodeError(status~, headers~, ..) =>
      TransportError::make(
        err.message(),
        status~,
        headers=headers.to_array(),
        retry_after?=parse_retry_after(headers.get("retry-after"), now_ms),
      )
    _ => TransportError::make(err.message(), status?=err.status())
  }
}

///|
fn content_type_of(response : @Http.HttpClientResponse) -> String {
  response.headers.get("content-type").unwrap_or("").to_lower()
}

///|
async fn read_answer(
  response : @Http.HttpClientResponse,
  now_ms : Int64,
) -> Result[ProtocolResponse, TransportError] {
  let content_type = content_type_of(response)
  let answer = (body : Json) => {
    Ok({
      body,
      status: Some(response.status),
      headers: response.headers.to_array(),
    })
  }
  let status_failure = () => {
    try {
      response.filter_status_ok() |> ignore
      None
    } catch {
      err => Some(transport_of_http_error(err, now_ms))
    }
  }
  if content_type.contains(GRAPHQL_RESPONSE_MEDIA_TYPE) ||
    content_type.contains("application/json") {
    let body = match response.json() {
      Success(b) => b
      Failure(err) => {
        if status_failure() is Some(e) {
          return Err(e)
        }
        return Err(transport_of_http_error(err, now_ms))
      }
      _ =>
        return Err(TransportError::make("The response body could not be read"))
    }
    if content_type.contains(GRAPHQL_RESPONSE_MEDIA_TYPE) ||
      is_graphql_body(body) {
      return answer(body)
    }
    if status_failure() is Some(e) {
      return Err(e)
    }
    return answer(body)
  }
  if status_failure() is Some(e) {
    return Err(e)
  }
  let received = if content_type == "" {
    "no Content-Type"
  } else {
    "Content-Type \{content_type}"
  }
  Err(
    TransportError::make(
      "Expected a GraphQL response, received \{received}",
      status=response.status,
      headers=response.headers.to_array(),
    ),
  )
}

///|
let graphql_get_params : Array[String] = [
  "query", "operationName", "variables", "extensions",
]

///|
fn http_request(
  url : String,
  request : GraphQLRequest,
  accept : String,
  get : Bool,
) -> @Http.HttpClientRequest {
  let headers = request.headers.set("accept", accept)
  if !get {
    return @Http.HttpClientRequest::post(
      url,
      headers~,
      url_params=request.url_params,
    ).body_json(request.to_json())
  }
  let (without_hash, hash) = match url.find("#") {
    Some(i) =>
      (
        url.unsafe_substring(start=0, end=i),
        Some(url.unsafe_substring(start=i + 1, end=url.length())),
      )
    None => (url, None)
  }
  let (base, query) = match without_hash.find("?") {
    Some(i) =>
      (
        without_hash.unsafe_substring(start=0, end=i),
        without_hash.unsafe_substring(start=i + 1, end=without_hash.length()),
      )
    None => (without_hash, "")
  }
  let params = @Http.UrlParams::from_string(query).to_array()
  params.append(request.url_params.to_array())
  let kept = params.filter(p => !graphql_get_params.contains(p.0))
  kept.push(("query", request.query))
  kept.push(("operationName", request.operation_name))
  kept.push(("variables", request.variables.stringify()))
  if request.extensions is Some(e) {
    kept.push(("extensions", Json::object(e).stringify()))
  }
  @Http.HttpClientRequest::make(
    Get,
    base,
    headers~,
    url_params=@Http.UrlParams::make(kept),
    hash?,
  )
}

///|
/// Decode UTF-8 chunks that may split characters: returns the decoded
/// text of the complete prefix and keeps the rest pending.
priv struct Utf8Chunks {
  mut pending : Bytes
}

///|
fn Utf8Chunks::feed(self : Utf8Chunks, chunk : Bytes) -> String {
  let all = if self.pending.length() == 0 {
    chunk
  } else {
    let b = Buffer()
    b.write_bytesview(self.pending)
    b.write_bytesview(chunk)
    b.to_bytes()
  }
  // Find the end of the last complete character.
  let n = all.length()
  let mut cut = n
  let mut i = n - 1
  let mut back = 0
  while i >= 0 && back < 4 {
    let c = all[i].to_int()
    if c < 0x80 {
      break
    }
    if c >= 0xC0 {
      let need = if c >= 0xF0 { 4 } else if c >= 0xE0 { 3 } else { 2 }
      if n - i < need {
        cut = i
      }
      break
    }
    i -= 1
    back += 1
  }
  self.pending = all[cut:n].to_owned()
  @utf8.decode_lossy(all[0:cut])
}

///|
/// The graphql-sse events of a response: `next` payloads until
/// `complete`; a stream that ends without `complete` fails.
fn sse_results(
  response : @Http.HttpClientResponse,
) -> @Stream.Stream[ProtocolResponse, TransportError] {
  let headers = response.headers.to_array()
  @Stream.Stream::callback(emitter => {
    let mut retry_after : @Concurrent.Duration? = None
    let mut complete = false
    let events : Array[@Encoding.SseEvent] = []
    let parser = @Encoding.Sse::make_parser(
      event => {
        match event {
          Retry(r) => retry_after = Some(r.duration)
          Event(e) => events.push(e)
        }
      },
      dispatch_empty_named_events=true,
    )
    let text = Utf8Chunks::{ pending: b"", }
    let mut failure : TransportError? = None
    let outcome = response
      .stream()
      .run_for_each_while(chunk => {
        if parser.feed(text.feed(chunk)) is Some(err) {
          failure = Some(TransportError::make(err.message()))
          return Success(false)
        }
        let batch = events.copy()
        events.clear()
        for event in batch {
          match event.event {
            "complete" => {
              complete = true
              return Success(false)
            }
            "next" => {
              let body = @json.parse(event.data) catch {
                err => {
                  failure = Some(
                    TransportError::make(
                      "Invalid graphql-sse next event: \{error_message(err)}",
                    ),
                  )
                  return Success(false)
                }
              }
              if !emitter.emit({ body, status: None, headers, }) {
                return Success(false)
              }
            }
            _ => ()
          }
        }
        Success(true)
      })
    if failure is Some(f) {
      emitter.fail(f)
      return
    }
    if outcome is Failure(err) {
      emitter.fail(
        TransportError::make(
          "The graphql-sse stream failed: \{err.message()}",
          retry_after?,
        ),
      )
      return
    }
    if !complete && !emitter.is_cancelled() {
      emitter.fail(
        TransportError::make(
          "The graphql-sse stream ended without a complete event",
          retry_after?,
        ),
      )
    }
  })
}

///|
fn[A] outcome_failure_message(
  o : @Concurrent.Outcome[A, @Http.HttpClientError],
) -> String {
  match o {
    Interrupted(_) | InterruptedWithCleanup(_, _) => "interrupted"
    Defect(d) => d.message
    _ => "failed"
  }
}

///|
/// GraphQL over HTTP through `client` (Effect `GraphQLProtocol.makeHttp`).
/// Requests accept `application/graphql-response+json` and
/// `application/json`; queries go over GET when `query_method` is
/// `Get`; subscriptions POST with `Accept: text/event-stream` and read
/// graphql-sse events (use `with_subscriptions` for WebSocket).
/// `clock` dates `retry-after` headers.
pub fn GraphQLProtocol::http(
  client : @Http.HttpClient,
  url : String,
  query_method~ : QueryMethod = Post,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> GraphQLProtocol {
  let execute = async fn(
    request : GraphQLRequest,
  ) -> @Concurrent.Outcome[ProtocolResponse, TransportError] {
    let get = query_method is Get &&
      request.kind is Query &&
      !request.force_post
    let req = http_request(
      url,
      request,
      "\{GRAPHQL_RESPONSE_MEDIA_TYPE}, application/json",
      get,
    )
    match client.execute(req) {
      Success(response) =>
        match read_answer(response, clock.now_ms()) {
          Ok(a) => Success(a)
          Err(e) => Failure(e)
        }
      Failure(err) => Failure(transport_of_http_error(err, clock.now_ms()))
      other =>
        Failure(
          TransportError::make(
            "The HTTP request \{outcome_failure_message(other)}",
          ),
        )
    }
  }
  let subscribe = (request : GraphQLRequest) => {
    @Stream.Stream::unwrap(() => {
      let req = http_request(url, request, "text/event-stream", false)
      match client.execute(req) {
        Success(response) => {
          let ct = content_type_of(response)
          if ct.contains("text/event-stream") &&
            response.status >= 200 &&
            response.status < 300 {
            Success(sse_results(response))
          } else {
            match read_answer(response, clock.now_ms()) {
              Ok(a) => Success(@Stream.Stream::succeed(a))
              Err(e) => Failure(e)
            }
          }
        }
        Failure(err) => Failure(transport_of_http_error(err, clock.now_ms()))
        other =>
          Failure(
            TransportError::make(
              "The HTTP request \{outcome_failure_message(other)}",
            ),
          )
      }
    })
  }
  { execute_fn: execute, subscribe_fn: subscribe, }
}

// ---------------------------------------------------------------------------
// In-process

///|
/// A transport that runs requests against `schema` in-process, with the
/// same request checks as `GraphQLServer` (limits, validation) but no
/// HTTP: useful for tests and embedded use.
pub fn GraphQLProtocol::from_schema(
  schema : GraphQLSchema,
  options~ : RequestOptions = RequestOptions::make(),
  root_value~ : Json = Json::null(),
  context~ : @Layer.Context = @Layer.Context::empty(),
) -> GraphQLProtocol {
  let run = async fn(
    request : GraphQLRequest,
  ) -> Result[ExecutionResult, @Stream.Stream[ExecutionResult, GraphQLError]] {
    let variables = match request.variables {
      Object(m) => m
      _ => Map([])
    }
    let document = match
      schema.prepare(
        request.query,
        operation_name=request.operation_name,
        variables~,
        options~,
      ) {
      Ok(d) => d
      Err(errors) => return Ok(ExecutionResult::make(errors~))
    }
    if select_operation(document, Some(request.operation_name))
      is Some({ operation: Subscription, .. }) {
      match
        subscribe(
          schema,
          document,
          root_value~,
          context~,
          variables~,
          operation_name=request.operation_name,
          options=options.execution,
        ) {
        Failed(r) => Ok(r)
        Events(s) => Err(s)
      }
    } else {
      Ok(
        execute(
          schema,
          document,
          root_value~,
          context~,
          variables~,
          operation_name=request.operation_name,
          options=options.execution,
        ),
      )
    }
  }
  let respond = (r : ExecutionResult) => {
    body: r.to_json(),
    status: None,
    headers: [],
  }
  let exec = async fn(
    request : GraphQLRequest,
  ) -> @Concurrent.Outcome[ProtocolResponse, TransportError] {
    match run(request) {
      Ok(r) => Success(respond(r))
      Err(_) =>
        Failure(
          TransportError::make(
            "Subscriptions must be started with subscribe",
            fatal=true,
          ),
        )
    }
  }
  let sub = (request : GraphQLRequest) => {
    @Stream.Stream::unwrap(() => {
      match
        (run(request) catch {
          err => return Failure(TransportError::make(error_message(err)))
        }) {
        Ok(r) => Success(@Stream.Stream::succeed(respond(r)))
        Err(s) =>
          Success(
            s
            .map(respond)
            .catch_all(e => {
              @Stream.Stream::succeed(
                respond(ExecutionResult::make(errors=[e])),
              )
            }),
          )
      }
    })
  }
  { execute_fn: exec, subscribe_fn: sub, }
}
