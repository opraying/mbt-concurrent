/// - **Overlay**: raii-async — GraphQL server transports over `HttpRouter`: GraphQL-over-HTTP (POST and GET, `application/graphql-response+json` and `application/json`), Server-Sent Events subscriptions (graphql-sse distinct connections) and the graphql-transport-ws WebSocket protocol.

///|
/// The `graphql-transport-ws` WebSocket subprotocol name.
pub const GRAPHQL_TRANSPORT_WS_PROTOCOL : String = "graphql-transport-ws"

///|
/// The GraphQL-over-HTTP response media type.
pub const GRAPHQL_RESPONSE_MEDIA_TYPE : String = "application/graphql-response+json"

///|
/// A GraphQL endpoint: schema, request options and per-request context.

///|
let graphql_default_max_body_size : Int64 = 1_048_576L

///|
pub struct GraphQLServer {
  schema : GraphQLSchema
  options : RequestOptions
  root_value : Json
  priv context : async (@Http.HttpServerRequest) -> @Layer.Context
  priv on_connect : async (Json, @Http.HttpServerRequest) -> Bool
  /// How long a WebSocket client may take to send `connection_init`.
  connection_init_timeout_ms : Int32
  /// Maximum HTTP POST request body size in bytes (default 1 MiB).
  max_body_size : Int64
}

///|
/// A GraphQL endpoint. `options` defaults to safe limits with resolver
/// error masking on; `context` builds the resolver context of each HTTP
/// request (and of each WebSocket connection, from its upgrade request);
/// `on_connect` receives the `connection_init` payload of WebSocket
/// clients and returns false to reject them (close 4403).
pub fn GraphQLServer::make(
  schema : GraphQLSchema,
  options~ : RequestOptions = RequestOptions::make(mask_errors=true),
  root_value~ : Json = Json::null(),
  context~ : async (@Http.HttpServerRequest) -> @Layer.Context = _ => {
    @Layer.Context::empty()
  },
  on_connect~ : async (Json, @Http.HttpServerRequest) -> Bool = (_, _) => true,
  connection_init_timeout_ms~ : Int32 = 3000,
  max_body_size~ : Int64 = graphql_default_max_body_size,
) -> GraphQLServer {
  {
    schema,
    options,
    root_value,
    context,
    on_connect,
    connection_init_timeout_ms,
    max_body_size,
  }
}

///|
/// A GraphQL request as sent over HTTP or WebSocket.
pub(all) struct GraphQLRequestBody {
  query : String
  operation_name : String?
  variables : Map[String, Json]
  extensions : Map[String, Json]
}

///|
/// Parse a request body object (`query`, `operationName`, `variables`,
/// `extensions`), with the GraphQL-over-HTTP rules for each member.
pub fn GraphQLRequestBody::from_json(
  json : Json,
) -> GraphQLRequestBody raise GraphQLException {
  guard json is Object(m) else {
    raise gql_error("The request body must be a JSON object.")
  }
  guard m.get("query") is Some(String(query)) else {
    raise gql_error("The \"query\" member must be a string.")
  }
  let operation_name = match m.get("operationName") {
    None | Some(Null) => None
    Some(String(s)) => Some(s)
    Some(_) => raise gql_error("The \"operationName\" member must be a string.")
  }
  let variables = match m.get("variables") {
    None | Some(Null) => Map([])
    Some(Object(v)) => v
    Some(_) => raise gql_error("The \"variables\" member must be an object.")
  }
  let extensions = match m.get("extensions") {
    None | Some(Null) => Map([])
    Some(Object(v)) => v
    Some(_) => raise gql_error("The \"extensions\" member must be an object.")
  }
  { query, operation_name, variables, extensions, }
}

///|
priv enum ResponseKind {
  GraphQLResponse
  PlainJson
  EventStream
}

///|
fn media_types(accept : String) -> Array[(String, Double)] {
  let out = []
  for part in accept.split(",") {
    let pieces = part
      .split(";")
      .map(p => p.trim().to_owned().to_lower())
      .collect()
    guard pieces.get(0) is Some(media) && media != "" else { continue }
    let mut q = 1.0
    for i in 1..<pieces.length() {
      if pieces[i].has_prefix("q=") {
        q = match
          (@json.parse(
            pieces[i].unsafe_substring(start=2, end=pieces[i].length()),
          ) catch {
            _ => Json::number(1.0)
          }) {
          Number(d, ..) => d
          _ => 1.0
        }
      }
    }
    if q > 0.0 {
      out.push((media, q))
    }
  }
  out
}

///|
/// Negotiate the response media type from an Accept header.
fn negotiate(accept : String?) -> ResponseKind? {
  guard accept is Some(a) && a.trim() != "" else {
    return Some(GraphQLResponse)
  }
  let types = media_types(a)
  let mut best : (ResponseKind, Double)? = None
  let consider = (kind : ResponseKind, q : Double) => {
    match best {
      Some((_, bq)) if bq >= q => ()
      _ => best = Some((kind, q))
    }
  }
  for t in types {
    match t.0 {
      "application/graphql-response+json" | "application/*" | "*/*" =>
        consider(GraphQLResponse, t.1)
      _ => ()
    }
  }
  for t in types {
    match t.0 {
      "application/json" => consider(PlainJson, t.1)
      "text/event-stream" => consider(EventStream, t.1)
      _ => ()
    }
  }
  best.map(b => b.0)
}

///|
fn error_body(message : String) -> Json {
  { "errors": [{ "message": Json::string(message) }] }
}

///|
fn json_response(
  kind : ResponseKind,
  body : Json,
  status : Int32,
  headers~ : ArrayView[(String, String)] = [],
) -> @Http.HttpServerResponse {
  let content_type = match kind {
    PlainJson => "application/json; charset=utf-8"
    _ => GRAPHQL_RESPONSE_MEDIA_TYPE + "; charset=utf-8"
  }
  @Http.HttpServerResponse::text(
    body.stringify(),
    status~,
    content_type~,
    headers=@Http.Headers::from_input(headers),
  )
}

///|
fn media_type_of(content_type : String?) -> String {
  match content_type {
    None => ""
    Some(c) =>
      match c.split(";").next() {
        Some(m) => m.trim().to_owned().to_lower()
        None => ""
      }
  }
}

///|
fn sse_event(event : String, data : String) -> Bytes {
  @utf8.encode("event: \{event}\ndata: \{data}\n\n")
}

///|
/// Read a GraphQL request from an HTTP request (body for POST, query
/// parameters for GET). `Err` carries the status and message of a
/// malformed request.
fn gql_parse_content_length(content_length : String?) -> Int64? {
  match content_length {
    None => None
    Some(raw) => {
      let s = raw.trim().to_owned()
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
async fn read_http_request(
  req : @Http.HttpServerRequest,
  max_body_size : Int64,
) -> @Concurrent.Outcome[
  Result[GraphQLRequestBody, (Int32, String)],
  @Http.HttpServerError,
] noraise {
  match req.http_method {
    Get => {
      let params = req.url_params()
      guard params.get_first("query") is Some(query) else {
        return Success(Err((400, "Missing query parameter.")))
      }
      let parse_param = (name : String) => {
        match params.get_first(name) {
          None => Ok(Map([]))
          Some(s) =>
            match (@json.parse(s) catch { _ => Json::string("\u{0}") }) {
              Object(m) => Ok(m)
              Null => Ok(Map([]))
              _ =>
                Err((400, "The \"\{name}\" parameter must be a JSON object."))
            }
        }
      }
      let variables = match parse_param("variables") {
        Ok(v) => v
        Err(e) => return Success(Err(e))
      }
      let extensions = match parse_param("extensions") {
        Ok(v) => v
        Err(e) => return Success(Err(e))
      }
      Success(
        Ok({
          query,
          operation_name: params.get_first("operationName").filter(s => s != ""),
          variables,
          extensions,
        }),
      )
    }
    Post => {
      let media = media_type_of(req.headers.get("content-type"))
      if media != "application/json" &&
        media != "application/graphql-response+json" {
        return Success(
          Err(
            (
              415,
              "Unsupported Content-Type \"\{media}\"; send application/json.",
            ),
          ),
        )
      }
      match gql_parse_content_length(req.headers.get("content-length")) {
        Some(declared) if declared > max_body_size =>
          return Success(
            Err((413, "The request body exceeds the maximum allowed size.")),
          )
        _ => ()
      }
      let buf = Buffer()
      let mut total : Int64 = 0L
      let mut too_large = false
      let read_out = req
        .stream()
        .run_for_each_while(chunk => {
          let len = chunk.length().to_int64()
          if max_body_size < 0L || len > max_body_size - total {
            too_large = true
            return Success(false)
          }
          buf.write_bytesview(chunk)
          total += len
          Success(true)
        })
      if too_large {
        return Success(
          Err((413, "The request body exceeds the maximum allowed size.")),
        )
      }
      match read_out {
        Success(_) => ()
        Failure(_) | FailureWithCleanup(_, _) =>
          return Success(Err((400, "The request body could not be read.")))
        Interrupted(reason) => return Interrupted(reason)
        InterruptedWithCleanup(reason, cleanup) =>
          return InterruptedWithCleanup(reason, cleanup)
        Defect(d) => return Defect(d)
      }
      let text = @utf8.decode(buf.to_bytes()) catch {
        _ => return Success(Err((400, "The request body is not valid UTF-8.")))
      }
      let json = @json.parse(text) catch {
        _ => return Success(Err((400, "The request body is not valid JSON.")))
      }
      Success(
        try GraphQLRequestBody::from_json(json) catch {
          GraphQLException(e) => Err((400, e.message))
        } noraise {
          body => Ok(body)
        },
      )
    }
    _ => Success(Err((405, "GraphQL accepts only GET and POST requests.")))
  }
}

///|
/// Serve one GraphQL-over-HTTP request. Request errors (syntax, validation,
/// limits, variables) answer 400 with `application/graphql-response+json`
/// and 200 with legacy `application/json`; executed operations answer 200.
/// Mutations over GET answer 405. Subscriptions (and any operation whose
/// client accepts only `text/event-stream`) stream graphql-sse events.
pub async fn GraphQLServer::handle(
  self : GraphQLServer,
  req : @Http.HttpServerRequest,
) -> @Concurrent.Outcome[@Http.HttpServerResponse, @Http.HttpServerError] noraise {
  if req.http_method != Get && req.http_method != Post {
    return Success(
      json_response(
        GraphQLResponse,
        error_body("GraphQL accepts only GET and POST requests."),
        405,
        headers=[("allow", "GET, POST")],
      ),
    )
  }
  guard negotiate(req.headers.get("accept")) is Some(kind) else {
    return Success(
      json_response(
        GraphQLResponse,
        error_body(
          "None of the accepted media types is supported; accept application/graphql-response+json, application/json or text/event-stream.",
        ),
        406,
      ),
    )
  }
  let body = match read_http_request(req, self.max_body_size) {
    Success(Ok(b)) => b
    Success(Err((status, message))) => {
      let headers = if status == 405 { [("allow", "GET, POST")] } else { [] }
      return Success(
        json_response(
          if kind is EventStream {
            GraphQLResponse
          } else {
            kind
          },
          error_body(message),
          status,
          headers~,
        ),
      )
    }
    Interrupted(reason) => return Interrupted(reason)
    InterruptedWithCleanup(reason, cleanup) =>
      return InterruptedWithCleanup(reason, cleanup)
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Defect(d) => return Defect(d)
  }
  Success(self.respond(req, kind, body)) catch {
    err =>
      if @async.is_being_cancelled() {
        Interrupted(@Concurrent.CancelReason::UserRequested("cancelled"))
      } else {
        ignore(err)
        Success(
          json_response(
            GraphQLResponse,
            error_body("Internal server error."),
            500,
          ),
        )
      }
  }
}

///|
async fn GraphQLServer::respond(
  self : GraphQLServer,
  req : @Http.HttpServerRequest,
  kind : ResponseKind,
  body : GraphQLRequestBody,
) -> @Http.HttpServerResponse {
  let request_error_status = if kind is PlainJson { 200 } else { 400 }
  let document = match
    self.schema.prepare(
      body.query,
      operation_name?=body.operation_name,
      variables=body.variables,
      options=self.options,
    ) {
    Ok(d) => d
    Err(errors) =>
      return json_response(
        if kind is EventStream {
          GraphQLResponse
        } else {
          kind
        },
        ExecutionResult::make(errors~).to_json(),
        request_error_status,
      )
  }
  let operation = select_operation(document, body.operation_name)
  if req.http_method == Get && operation is Some({ operation: Mutation, .. }) {
    return json_response(
      if kind is EventStream {
        GraphQLResponse
      } else {
        kind
      },
      error_body("Mutations can only be sent with POST."),
      405,
      headers=[("allow", "POST")],
    )
  }
  let context = (self.context)(req)
  let is_subscription = operation is Some({ operation: Subscription, .. })
  if kind is EventStream {
    return self.event_stream(document, body, context, is_subscription)
  }
  if is_subscription {
    return json_response(
      kind,
      error_body(
        "Subscriptions need Accept: text/event-stream or the graphql-transport-ws WebSocket protocol.",
      ),
      request_error_status,
    )
  }
  let result = execute(
    self.schema,
    document,
    root_value=self.root_value,
    context~,
    variables=body.variables,
    operation_name?=body.operation_name,
    options=self.options.execution,
  )
  let status = if result.data is None { request_error_status } else { 200 }
  json_response(kind, result.to_json(), status)
}

///|
fn select_operation(
  document : DocumentNode,
  name : String?,
) -> OperationDefinitionNode? {
  let ops = document.operations()
  match name {
    Some(n) => ops.iter().find_first(o => o.name is Some(on) && on.value == n)
    None => if ops.length() == 1 { Some(ops[0]) } else { None }
  }
}

///|
async fn GraphQLServer::event_stream(
  self : GraphQLServer,
  document : DocumentNode,
  body : GraphQLRequestBody,
  context : @Layer.Context,
  is_subscription : Bool,
) -> @Http.HttpServerResponse {
  let complete = sse_event("complete", "")
  let events : @Stream.Stream[Bytes, @Http.HttpBodyError] = if is_subscription {
    match
      subscribe(
        self.schema,
        document,
        root_value=self.root_value,
        context~,
        variables=body.variables,
        operation_name?=body.operation_name,
        options=self.options.execution,
      ) {
      Failed(r) =>
        @Stream.Stream::from_iter(
          [sse_event("next", r.to_json().stringify()), complete].iter(),
        )
      Events(stream) =>
        stream
        .map(r => sse_event("next", r.to_json().stringify()))
        .catch_all(e => {
          @Stream.Stream::succeed(
            sse_event(
              "next",
              ExecutionResult::make(errors=[e]).to_json().stringify(),
            ),
          )
        })
        .concat(@Stream.Stream::succeed(complete))
    }
  } else {
    let result = execute(
      self.schema,
      document,
      root_value=self.root_value,
      context~,
      variables=body.variables,
      operation_name?=body.operation_name,
      options=self.options.execution,
    )
    @Stream.Stream::from_iter(
      [sse_event("next", result.to_json().stringify()), complete].iter(),
    )
  }
  @Http.HttpServerResponse::stream(
    events,
    content_type="text/event-stream",
    headers=@Http.Headers::from_input([
      ("cache-control", "no-cache"),
      ("connection", "keep-alive"),
    ]),
  )
}

///|
/// Mount the endpoint on `router` at `path` (default `/graphql`): POST
/// and GET requests over HTTP, and graphql-transport-ws WebSocket upgrades on
/// GET (`check_origin` vets the upgrade's Origin header, a CSRF guard for
/// browser clients). Other methods answer 405.
pub fn GraphQLServer::mount(
  server : GraphQLServer,
  router : @Http.HttpRouter,
  path~ : String = "/graphql",
  check_origin? : (String?) -> Bool,
) -> @Http.HttpRouter {
  let handler : @Http.HttpApp = req => {
    if req.is_websocket_upgrade() {
      match
        req.upgrade(protocols=[GRAPHQL_TRANSPORT_WS_PROTOCOL], check_origin?) {
        Success(conn) => {
          server.serve_websocket(conn, req)
          Success(@Http.HttpServerResponse::empty())
        }
        other => other.map(_ => @Http.HttpServerResponse::empty())
      }
    } else {
      server.handle(req)
    }
  }
  router.all(path, handler)
}

// ---------------------------------------------------------------------------
// graphql-transport-ws server.

///|
priv suberror WsClose {
  WsClose(Int32, String)
}

///|
fn ws_message(json : Json) -> String {
  json.stringify()
}

///|
/// Run the graphql-transport-ws protocol on an accepted WebSocket until it
/// closes: `connection_init` / `connection_ack` (within
/// `connection_init_timeout_ms`, else close 4408), `ping` / `pong`,
/// `subscribe` streaming `next` messages then `complete`, `error` for
/// request errors, and client `complete` cancelling an operation. Protocol
/// violations close the socket with the protocol's codes (4400, 4401, 4403,
/// 4406, 4409, 4429). Unless `require_protocol` is false, a connection
/// that did not negotiate `graphql-transport-ws` is closed with 4406.
pub async fn GraphQLServer::serve_websocket(
  self : GraphQLServer,
  conn : @Net.WebSocketConn,
  req : @Http.HttpServerRequest,
  require_protocol~ : Bool = true,
) -> Unit {
  if require_protocol && conn.protocol() != Some(GRAPHQL_TRANSPORT_WS_PROTOCOL) {
    conn.send_close(code=4406, reason="Subprotocol not acceptable") |> ignore
    return
  }
  let context = (self.context)(req) catch {
    _ => {
      conn.send_close(code=4500, reason="Internal server error") |> ignore
      return
    }
  }
  let state = { acknowledged: false, init_received: false, }
  let operations : Map[String, @async.Task[Unit]] = Map([])
  let send = async fn(json : Json) {
    conn.send_text(ws_message(json)) |> ignore
  }
  let result = try
    @async.with_task_group(group => {
      // Close when connection_init does not arrive in time.
      let timer = group.spawn(() => {
        @async.sleep(self.connection_init_timeout_ms)
        if !state.init_received {
          raise WsClose(4408, "Connection initialisation timeout")
        }
      })
      while true {
        let message = match conn.recv() {
          Success(Some(m)) => m
          _ => break
        }
        guard message is Text(text) else {
          raise WsClose(4400, "Invalid message received")
        }
        let json = @json.parse(text) catch {
          _ => raise WsClose(4400, "Invalid message received")
        }
        guard json is Object(m) && m.get("type") is Some(String(kind)) else {
          raise WsClose(4400, "Invalid message received")
        }
        match kind {
          "connection_init" => {
            if state.init_received {
              raise WsClose(4429, "Too many initialisation requests")
            }
            state.init_received = true
            timer.cancel()
            let payload = m.get("payload").unwrap_or(Json::null())
            if !(payload is (Null | Object(_))) {
              raise WsClose(4400, "Invalid message received")
            }
            if !(self.on_connect)(payload, req) {
              raise WsClose(4403, "Forbidden")
            }
            state.acknowledged = true
            send({ "type": "connection_ack" })
          }
          "ping" => {
            let pong : Map[String, Json] = { "type": "pong" }
            if m.get("payload") is Some(p) && !(p is Null) {
              pong["payload"] = p
            }
            send(Json::object(pong))
          }
          "pong" => ()
          "subscribe" => {
            if !state.acknowledged {
              raise WsClose(4401, "Unauthorized")
            }
            guard m.get("id") is Some(String(id)) && id != "" else {
              raise WsClose(4400, "Invalid message received")
            }
            let body = GraphQLRequestBody::from_json(
              m.get("payload").unwrap_or(Json::null()),
            ) catch {
              _ => raise WsClose(4400, "Invalid message received")
            }
            if operations.contains(id) {
              raise WsClose(4409, "Subscriber for \{id} already exists")
            }
            let task = group.spawn(() => {
              defer operations.remove(id)
              self.run_ws_operation(id, body, context, send)
            })
            operations[id] = task
          }
          "complete" =>
            if m.get("id") is Some(String(id)) {
              match operations.get(id) {
                Some(task) => {
                  operations.remove(id)
                  task.cancel()
                }
                None => ()
              }
            }
          _ => raise WsClose(4400, "Invalid message received")
        }
      }
      group.return_immediately()
    })
  catch {
    WsClose(code, reason) => Some((code, reason))
    _ => None
  } noraise {
    _ => None
  }
  if result is Some((code, reason)) {
    conn.send_close(code~, reason~) |> ignore
  }
}

///|
priv struct WsState {
  mut acknowledged : Bool
  mut init_received : Bool
}

///|
async fn GraphQLServer::run_ws_operation(
  self : GraphQLServer,
  id : String,
  body : GraphQLRequestBody,
  context : @Layer.Context,
  send : async (Json) -> Unit,
) -> Unit {
  let document = match
    self.schema.prepare(
      body.query,
      operation_name?=body.operation_name,
      variables=body.variables,
      options=self.options,
    ) {
    Ok(d) => d
    Err(errors) => {
      send({
        "type": "error",
        "id": Json::string(id),
        "payload": Json::array(errors.map(e => e.to_json())),
      })
      return
    }
  }
  let next = async fn(r : ExecutionResult) {
    send({ "type": "next", "id": Json::string(id), "payload": r.to_json() })
  }
  match select_operation(document, body.operation_name) {
    Some({ operation: Subscription, .. }) =>
      match
        subscribe(
          self.schema,
          document,
          root_value=self.root_value,
          context~,
          variables=body.variables,
          operation_name?=body.operation_name,
          options=self.options.execution,
        ) {
        Failed(r) => {
          send({
            "type": "error",
            "id": Json::string(id),
            "payload": Json::array(r.errors.map(e => e.to_json())),
          })
          return
        }
        Events(stream) => {
          let outcome = stream.run_for_each(r => {
            next(r) catch {
              _ => ()
            }
            Success(())
          })
          if outcome is Failure(e) {
            next(ExecutionResult::make(errors=[e]))
          }
        }
      }
    _ => {
      let result = execute(
        self.schema,
        document,
        root_value=self.root_value,
        context~,
        variables=body.variables,
        operation_name?=body.operation_name,
        options=self.options.execution,
      )
      if result.data is None {
        send({
          "type": "error",
          "id": Json::string(id),
          "payload": Json::array(result.errors.map(e => e.to_json())),
        })
        return
      }
      next(result)
    }
  }
  send({ "type": "complete", "id": Json::string(id) })
}
